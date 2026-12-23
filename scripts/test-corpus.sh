#!/usr/bin/env bash
# **The real data** — the test.
#
# Everything else in this repository proves that the package links and that a
# query works. **This one proves the engine reads real data**: the corpus is
# a real umami snapshot — 8 sites, 7,344,377 rows, 162 MB, the sumimi schema
# v20 — and its manifest says how many rows every file has.
#
# So the test is an account: the engine's numbers and the manifest's numbers
# have to be the same numbers.
#
#   scripts/test-corpus.sh <package.tar.xz> <target>
#
# **Where the corpus comes from.**
# - `SUMIMI_CORPUS_DIR` — a corpus that is already here (the private repo
#   has it in the clear).
# - otherwise the `sumimi-gotest corpus` command fetches it — the encrypted
#   corpus is on a public release, and the key comes from
#   `SUMIMI_CORPUS_KEY`.
# - **Without a key and without a directory it stops.** A corpus check that
#   quietly does not happen is not a check.
set -euo pipefail

package="${1:?usage: test-corpus.sh <package.tar.xz> <target>}"
target="${2:?usage: test-corpus.sh <package.tar.xz> <target>}"
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# **Whether this machine can run the target's program.**
. "$repo/scripts/lib-runner.sh"
. "$repo/scripts/lib-msvc-path.sh"

failures=0
ok() { echo "ok   $1"; }
bad() {
  echo "FAIL $1"
  failures=$((failures + 1))
}

work="$(mktemp -d)"
server=""
cleanup() {
  [[ -n "$server" ]] && kill "$server" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

# **The corpus** — where it is, and where it came from.
corpus_dir="${SUMIMI_CORPUS_DIR:-}"
if [[ -z "$corpus_dir" ]]; then
  if [[ -z "${SUMIMI_CORPUS_KEY:-}" ]]; then
    echo "there is no corpus: SUMIMI_CORPUS_DIR is not set and SUMIMI_CORPUS_KEY is not either" >&2
    echo "  (the corpus is the real data; a check that quietly does not happen is not a check)" >&2
    exit 1
  fi
  echo "fetching the corpus"
  if ! command -v sumimi-gotest >/dev/null 2>&1; then
    # **From main, not from a release** — the `corpus` command is newer
    # than the last tag (v0.3.6), and a tool without it prints its usage
    # and stops.
    go install github.com/sumimi-dev/sumimi-gotest/cmd/sumimi-gotest@main
    # **The path in this machine's form** — `go env GOPATH` is a Windows
    # path there, and the shell cannot use one on its PATH.
    gopath="$(go env GOPATH)"
    if command -v cygpath >/dev/null 2>&1; then
      gopath="$(cygpath -u "$gopath")"
    fi
    export PATH="$PATH:$gopath/bin"
  fi
  sumimi-gotest corpus --out "$work/corpus"
  corpus_dir="$work/corpus/v1"
fi
if [[ ! -f "$corpus_dir/manifest.json" ]]; then
  echo "there is no manifest in $corpus_dir" >&2
  exit 1
fi
echo "the corpus: $corpus_dir"

# **The release, served from this machine** — so that the tool takes a
# package from the same place a consumer takes it from.
release="$work/release"
mkdir -p "$release"
cp "$package" "$release/"
name="$(basename "$package")"
version="$(echo "$name" | sed -E 's/^duckdb-([0-9]+\.[0-9]+\.[0-9]+)-.*\.tar\.xz$/\1/')"
if [[ "$version" = "$name" ]]; then
  echo "the package name does not say the version: $name"
  exit 1
fi
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -c1-64
  else
    shasum -a 256 "$1" | cut -c1-64
  fi
}
digest="$(sha256_of "$release/$name")"
cat > "$release/duckdb-$version-manifest.json" <<JSON
{
  "duckdb_version": "$version",
  "tag": "duckdb-$version",
  "targets": {
    "$target": {
      "asset": "$name",
      "sha256": "$digest",
      "size": 1,
      "checklist": { "done": 7, "of": 7 }
    }
  }
}
JSON
python3 -m http.server 8733 --directory "$release" >/dev/null 2>&1 &
server=$!
sleep 1

# **MSVC's tools first** — Git Bash's own `link` would be called instead,
# and the linker is told where MSVC's is.
# **A path cargo reads on this machine** — a POSIX path is not one Windows
# can open ("C:\d\a\...").
cargo_path() {
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -w "$1"
  else
    echo "$1"
  fi
}

msvc_first_on_path
msvc_linker_for "${target:-x86_64-pc-windows-msvc}"

# **Building for another platform** — the zig wrappers, and the framework
# stubs. A program that links an Apple package on a Linux machine needs
# them: the package's link.txt says framework:..., and Apple's linker has to
# find our stubs.
. "$repo/scripts/lib-cross.sh"
cross_env=""
if [ -n "${target:-}" ] && [ "$target" != "$(rustc -vV | awk '/^host:/{print $2}')" ]; then
  # **In this shell** — a command substitution would take the exports with
  # it, and the linker would not be told.
  cross_setup_for "$target" "$repo"
  cross_env="$CROSS_DASHED_ENV"
fi

# **The tool**.
env $cross_env cargo build --quiet --manifest-path "$(cargo_path "$repo/crates/duckdbx-cli/Cargo.toml")" || {
  echo "FAIL the tool does not build"
  exit 1
}
cli="$repo/target/debug/duckdbx"

# **The consumer** — a program that reads the corpus with the package.
consumer="$work/consumer"
mkdir -p "$consumer/src"
# **The crate's path** — cargo reads it in the form of the machine it runs
# on, and a POSIX path is not one Windows can open ("C:\d\a\...").
crate_path="$(cargo_path "$repo/crates/duckdbx")"

cat > "$consumer/Cargo.toml" <<TOML
[package]
name = "duckdbx-corpus"
version = "0.0.0"
edition = "2021"

[dependencies]
duckdb = { version = "=1.20001.0", default-features = false }
# **A literal string** — the path on Windows is "D:\a\...", and in a
# basic string the backslash starts an escape.
duckdbx = { path = '$crate_path', features = ["prebuilt"] }

[workspace]
TOML
cat > "$consumer/src/main.rs" <<'RUST'
//! Reads the corpus with the package, and accounts for it against the
//! manifest: the engine's numbers and the manifest's numbers have to be the
//! same numbers.

use std::error::Error;

fn main() -> Result<(), Box<dyn Error>> {
    // **The crate has to be used** — the link instructions travel with its
    // rlib, and a library that is not linked carries nothing.
    println!("the package is {}", duckdbx::version());

    let root = std::env::args().nth(1).expect("the corpus directory");
    let manifest: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(format!("{root}/manifest.json"))?)?;

    let connection = duckdb::Connection::open_in_memory()?;
    let mut total: i64 = 0;

    for site in manifest["sites"].as_array().expect("the sites") {
        let file = site["file"].as_str().expect("the file");
        let rows = site["rows"].as_i64().expect("the rows");
        let name = site["name"].as_str().unwrap_or("");

        // **The engine reads the file** — the Parquet extension has to be
        // inside the library, not fetched at run time.
        let count: i64 = connection.query_row(
            "SELECT count(*) FROM read_parquet(?)",
            [format!("{root}/{file}")],
            |row| row.get(0),
        )?;
        println!("{name}: {count} rows (the manifest says {rows})");
        if count != rows {
            return Err(format!("{name}: the engine read {count} rows, the manifest says {rows}").into());
        }
        total += count;
    }

    // **The total** — the manifest's own total.
    let expected = manifest["totals"]["rows"].as_i64().expect("the total");
    println!("the total: {total} rows (the manifest says {expected})");
    if total != expected {
        return Err(format!("the engine read {total} rows, the manifest says {expected}").into());
    }

    // **A query over the real data** — not a count: the columns are the
    // sumimi schema, and the engine has to make sense of them.
    let file = manifest["sites"][0]["file"].as_str().expect("the file");
    let (days, visits): (i64, i64) = connection.query_row(
        "SELECT count(DISTINCT date_trunc('day', created_at)) AS days, \
                count(DISTINCT visit_id) AS visits \
         FROM read_parquet(?)",
        [format!("{root}/{file}")],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    println!("the first site: {days} days, {visits} visits");
    if days == 0 || visits == 0 {
        return Err("the query over the real data says there is nothing in it".into());
    }

    Ok(())
}
RUST
cat > "$consumer/Cargo.toml" <<TOML
[package]
name = "duckdbx-corpus"
version = "0.0.0"
edition = "2021"

[dependencies]
duckdb = { version = "=1.20001.0", default-features = false }
# **A literal string** — the path on Windows is "D:\a\...", and in a
# basic string the backslash starts an escape.
duckdbx = { path = '$crate_path', features = ["prebuilt"] }
serde_json = "1"

[workspace]
TOML
cat > "$consumer/build.rs" <<'RUST'
//! **The flag the final link needs on Windows.**
//!
//! MSVC folds identical code (`/OPT:ICF`) in a release link, and with the
//! prebuilt DuckDB two functions end up at one address ⇒ ⇒ ⇒ and the engine
//! dies in `DBTransactionManager` ⇒ ⇒ ⇒.
//!
//! **It has to be said here**, in the build script of the package that owns
//! the binary ⇒ ⇒ ⇒ a dependency's link-arg never reaches the binary's
//! link ⇒ ⇒ ⇒.
fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        println!("cargo:rustc-link-arg=/OPT:NOICF");
    }
}
RUST
cat > "$consumer/Cargo.lock" <<'LOCK'
version = 3

[[package]]
name = "libduckdb-sys"
version = "1.20001.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
LOCK

# **The fetch** — the tool takes the package.
export DUCKDBX_RELEASE_BASE="http://127.0.0.1:8733"
staged="$(cd "$consumer" && "$cli" fetch --target "$target" 2>"$work/fetch.log" | tail -1 || true)"
if [[ ! -f "$staged/version.txt" ]]; then
  bad "the tool takes the package (said: $(cat "$work/fetch.log"))"
  echo "$failures of the checks failed"
  exit 1
fi
ok "the tool takes the package"

# **The build** — the program links the package.
if ( cd "$consumer" && DUCKDB_LIB_DIR="$staged" DUCKDB_STATIC=1 \
      env $cross_env cargo build --release --quiet --target "$target" \
      --target-dir "$work/consumer-target" >"$work/build.log" 2>&1 ); then
  ok "a program links the package"
else
  bad "a program links the package"
  tail -20 "$work/build.log" | sed 's/^/    /'
  echo "$failures of the checks failed"
  exit 1
fi

# **The run** — the real data, and the account with the manifest.
#
# **Only where this machine can run it** (the Apple packages are cross-built
# on a Linux machine ⇒ ⇒ ⇒ the run happens on a Mac ⇒ ⇒ ⇒).
can_run="no"
runner=""
if runner_for "$target"; then
  can_run="yes"
fi
if [[ "$can_run" == "no" ]]; then
  echo "--   the program is not run here — this machine cannot run a $target program"
  echo "    (the link is checked; the run is done on a machine of the target)"
elif out="$(cd "$consumer" && $runner "$work/consumer-target/$target/release/duckdbx-corpus" "$corpus_dir" 2>&1)"; then
  ok "the engine reads the real data, and the numbers are the manifest's"
  printf '%s\n' "$out" | sed 's/^/    /'
  # **The record** — the manifest carries it.
  rows="$(printf '%s\n' "$out" | grep -oE 'the total: [0-9]+ rows' | tail -1 | grep -oE '[0-9]+')"
  # **The sites** — one line each, and not the total.
  sites="$(printf '%s\n' "$out" | grep -E 'rows \(the manifest says' | grep -vc 'the total')"
  mkdir -p out
  cat > "out/corpus-$target.json" <<JSON
{
  "sites": ${sites:-0},
  "rows": ${rows:-0},
  "failed": 0
}
JSON
else
  bad "the engine reads the real data, and the numbers are the manifest's"
  printf '%s\n' "$out" | sed 's/^/    /' | tail -20
fi

if [[ "$failures" != "0" ]]; then
  echo "$failures of the checks failed"
  exit 1
fi
echo "the engine reads the real data"
