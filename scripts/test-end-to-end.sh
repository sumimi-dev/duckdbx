#!/usr/bin/env bash
# **The end-to-end test** — a consumer, from the package to the query.
#
# Everything else in this repository tests a piece. This one tests the whole
# road a downstream program walks:
#
#   duckdbx fetch → the package → the link instructions → a program that
#   links them → a query that reads a Parquet file and a JSON file
#
# **It is the test that says "a downstream program really can use this".**
# A package that only a C program can link is not a package; a package that
# links but whose engine cannot read a Parquet file is not a package either.
#
#   scripts/test-end-to-end.sh <package.tar.xz> <target>
#
# The package is served from this machine, so the test does not need the
# release to be there — and so that the test can serve a **wrong** package
# and check that the version gate stops the build.
set -euo pipefail

package="${1:?usage: test-end-to-end.sh <package.tar.xz>}"
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# **Whether this machine can run the target's program.**
. "$repo/scripts/lib-runner.sh"
. "$repo/scripts/lib-msvc-path.sh"

# **The hash of a file** — the two tools that have it.
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -c1-64
  else
    shasum -a 256 "$1" | cut -c1-64
  fi
}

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

# **The release, served from this machine** — the manifest and the package,
# the way the publish job writes them.
release="$work/release"
mkdir -p "$release"
cp "$package" "$release/"
name="$(basename "$package")"
version="$(echo "$name" | sed -E 's/^duckdb-([0-9]+\.[0-9]+\.[0-9]+)-.*\.tar\.xz$/\1/')"
if [[ "$version" = "$name" ]]; then
  echo "the package name does not say the version: $name"
  exit 1
fi
# **The target** — it is in the name, after the version.
target="$(echo "$name" | sed -E 's/^duckdb-[0-9]+\.[0-9]+\.[0-9]+-(.*)\.tar\.xz$/\1/')"
if [[ "$target" = "$name" ]]; then
  echo "the package name does not say the target: $name"
  exit 1
fi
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

python3 -m http.server 8732 --directory "$release" >/dev/null 2>&1 &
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

# **The tool** — it has to be built.
env $cross_env cargo build --quiet --manifest-path "$(cargo_path "$repo/crates/duckdbx-cli/Cargo.toml")" || {
  echo "FAIL the tool does not build"
  exit 1
}
cli="$repo/target/debug/duckdbx"

# **The consumer** — a program that links the package, the way a product does.
consumer="$work/consumer"
mkdir -p "$consumer/src"
# **The crate's path** — cargo reads it in the form of the machine it runs
# on, and a POSIX path is not one Windows can open ("C:\d\a\...").
crate_path="$(cargo_path "$repo/crates/duckdbx")"

cat > "$consumer/Cargo.toml" <<TOML
[package]
name = "duckdbx-consumer"
version = "0.0.0"
edition = "2021"

[dependencies]
# **Without `bundled`** — that feature is what compiles the amalgamation.
duckdb = { version = "=1.20001.0", default-features = false }
# **The link instructions.**
# **A literal string** — the path on Windows is "D:\a\...", and in a
# basic string the backslash starts an escape.
duckdbx = { path = '$crate_path', features = ["prebuilt"] }

[workspace]
TOML
cat > "$consumer/src/main.rs" <<'RUST'
//! A program that links the package and uses what is inside it.

use std::error::Error;

fn main() -> Result<(), Box<dyn Error>> {
    // **The crate has to be used** — the link instructions travel with its
    // rlib, and a library that is not linked carries nothing. Without this
    // line the build fails with missing symbols from the engine.
    println!("the package is {}", duckdbx::version());

    let connection = duckdb::Connection::open_in_memory()?;

    // **The version** — the engine that is really inside.
    let version: String = connection.query_row("SELECT version()", [], |row| row.get(0))?;
    println!("duckdb {version}");

    // **Parquet** — the extension has to be inside the library, not fetched.
    let parquet = std::env::temp_dir().join("duckdbx-consumer.parquet");
    connection.execute(
        "COPY (SELECT 42 AS answer) TO ? (FORMAT PARQUET)",
        [parquet.to_string_lossy().as_ref()],
    )?;
    let answer: i64 =
        connection.query_row("SELECT answer FROM read_parquet(?)", [parquet.to_string_lossy().as_ref()], |row| row.get(0))?;
    println!("parquet {answer}");

    // **JSON** — the other extension that has to be inside.
    let json = std::env::temp_dir().join("duckdbx-consumer.json");
    std::fs::write(&json, "{\"answer\": 42}")?;
    let from_json: i64 = connection.query_row(
        "SELECT answer FROM read_json_auto(?)",
        [json.to_string_lossy().as_ref()],
        |row| row.get(0),
    )?;
    println!("json {from_json}");

    Ok(())
}
RUST
# **The lock file the tool reads** — the DuckDB version comes from it.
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

# **The fetch** — the tool takes the package and says where it is.
export DUCKDBX_RELEASE_BASE="http://127.0.0.1:8732"
staged="$(cd "$consumer" && "$cli" fetch --target "$target" 2>"$work/fetch.log" | tail -1 || true)"
if [[ -f "$staged/version.txt" ]]; then
  ok "the tool takes the package"
else
  bad "the tool takes the package (said: $(cat "$work/fetch.log"))"
  echo "$failures of the checks failed"
  exit 1
fi

# **The build** — the program links the package the way a product does.
#
# **For the target, not for this machine** — the engine in the package is
# for the target, and a program for another platform cannot link it (the
# Apple archive is not one GNU's linker reads).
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
binary="$work/consumer-target/$target/release/duckdbx-consumer"
if [[ ! -f "$binary" ]]; then
  binary="$work/consumer-target/release/duckdbx-consumer"
fi

# **The run** — and what it can do.
#
# **Only where this machine can run it.** The Apple packages are cross-built
# on a Linux machine, and a program for another platform cannot run here ⇒
# ⇒ ⇒ so the run is done on a machine of the target (a Mac) ⇒ ⇒ ⇒.
can_run="no"
runner=""
if runner_for "$target"; then
  can_run="yes"
fi
if [[ "$can_run" == "no" ]]; then
  echo "--   the program is not run here — this machine cannot run a $target program"
  echo "    (the link is checked; the run is done on a machine of the target)"
else
  out="$(cd "$consumer" && $runner "$binary" 2>&1 || true)"
  if printf '%s' "$out" | grep -q "duckdb v"; then
    ok "the program runs and the engine is real"
  else
    bad "the program runs and the engine is real (said: $out)"
  fi
  if printf '%s' "$out" | grep -q "parquet 42"; then
    ok "the Parquet extension is inside the library"
  else
    bad "the Parquet extension is inside the library (said: $out)"
  fi
  if printf '%s' "$out" | grep -q "json 42"; then
    ok "the JSON extension is inside the library"
  else
    bad "the JSON extension is inside the library (said: $out)"
  fi
fi

# **The trap** — a consumer that adds the crate and does not *use* it gets a
# link error, because the instructions travel with the rlib and a library
# that is not linked carries nothing. Downstream has to know this, so it is
# pinned here.
sed -i.bak 's/^    println!("the package is .*duckdbx::version());$/    \/\/ the crate is not used/' "$consumer/src/main.rs"
# **Its own build directory** — the package is staged under the consumer's
# `target/`, and that must not be deleted.
if ( cd "$consumer" && DUCKDB_LIB_DIR="$staged" DUCKDB_STATIC=1 \
      env $cross_env cargo build --release --quiet --target "$target" \
      --target-dir "$work/unused-target" >"$work/unused.log" 2>&1 ); then
  bad "a consumer that does not use the crate fails to link"
else
  ok "a consumer that does not use the crate fails to link"
fi
sed -i.bak2 's|^    // the crate is not used$|    println!("the package is {}", duckdbx::version());|' "$consumer/src/main.rs"
rm -f "$consumer/src/main.rs.bak" "$consumer/src/main.rs.bak2"

# **The version gate** — a package that is not the DuckDB this build links
# must stop the build, not be linked.
echo "0.0.0" > "$staged/version.txt"
if ( cd "$consumer" && DUCKDB_LIB_DIR="$staged" DUCKDB_STATIC=1 \
      env $cross_env cargo build --release --quiet --target "$target" \
      --target-dir "$work/gate-target" >"$work/gate.log" 2>&1 ); then
  bad "a package with the wrong version stops the build"
else
  if grep -q "the prebuilt DuckDB is" "$work/gate.log"; then
    ok "a package with the wrong version stops the build"
  else
    bad "a package with the wrong version stops the build (said: $(tail -3 "$work/gate.log"))"
  fi
fi

if [[ "$failures" != "0" ]]; then
  echo "$failures of the checks failed"
  exit 1
fi
echo "a downstream program can use this"
