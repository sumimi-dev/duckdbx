#!/usr/bin/env bash
# **The capabilities** — the test.
#
# The size of a package says nothing about whether the engine in it works.
# **This is the test that says**: a program links the package, runs the
# engine's surface — the types, the functions, the joins, the windows, the
# CTEs, the transactions, the indexes, the macros, the files, the extensions
# that are inside the library, and the errors — and every answer has to be
# the answer the engine gave when the answers were written.
#
#   scripts/test-capabilities.sh <package.tar.xz> <target>
#
# **The answers were written by the engine itself** — the one built from
# source, in the same DuckDB version (`scripts/capability-probe` with the
# `bundled` feature). A package that is broken, or is not the DuckDB it
# claims to be, answers something else and says so here.
set -euo pipefail

package="${1:?usage: test-capabilities.sh <package.tar.xz> <target>}"
target="${2:?usage: test-capabilities.sh <package.tar.xz> <target>}"
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$repo/scripts/lib-runner.sh"
. "$repo/scripts/lib-msvc-path.sh"

work="$(mktemp -d)"
server=""
cleanup() {
  [[ -n "$server" ]] && kill "$server" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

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

# **The release, served from this machine** — the tool takes the package from
# the same place a consumer takes it from.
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
python3 -m http.server 8734 --directory "$release" >/dev/null 2>&1 &
server=$!
sleep 1

# **The tool that takes a package**.
env $cross_env cargo build --quiet --manifest-path "$(cargo_path "$repo/crates/duckdbx-cli/Cargo.toml")" || {
  echo "FAIL the tool does not build"
  exit 1
}
cli="$repo/target/debug/duckdbx"

# **A consumer** — the probe links the package the way a product does.
consumer="$work/consumer"
mkdir -p "$consumer/src"
# **The crate's path** — cargo reads it in the form of the machine it runs
# on, and a POSIX path is not one Windows can open ("C:\d\a\...").
crate_path="$(cargo_path "$repo/crates/duckdbx")"

cat > "$consumer/Cargo.toml" <<TOML
[package]
name = "duckdbx-capability-consumer"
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
//! The capability probe, linked against the package.
fn main() {
    // **The crate has to be used** — the link instructions travel with its
    // rlib, and a library that is not linked carries nothing.
    println!("the package is {}", duckdbx::version());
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
export DUCKDBX_RELEASE_BASE="http://127.0.0.1:8734"
staged="$(cd "$consumer" && "$cli" fetch --target "$target" 2>"$work/fetch.log" | tail -1 || true)"
if [[ ! -f "$staged/version.txt" ]]; then
  echo "FAIL the tool takes the package (said: $(cat "$work/fetch.log"))"
  exit 1
fi
echo "ok   the tool takes the package"

# **The probe** — built against the package, so that the engine it asks is
# the engine in the package.
echo "building the probe against the package"
# **For the target, not for this machine** — the engine in the package is
# for the target, and a probe for another architecture cannot link it.
if ! ( cd "$consumer" && DUCKDB_LIB_DIR="$staged" DUCKDB_STATIC=1 \
      env $cross_env cargo build --release --quiet --target "$target" \
      --target-dir "$work/probe-target" \
      --manifest-path "$(cargo_path "$repo/scripts/capability-probe/Cargo.toml")" \
      --features prebuilt >"$work/build.log" 2>&1 ); then
  echo "FAIL the probe does not build against the package"
  tail -20 "$work/build.log" | sed 's/^/    /'
  exit 1
fi
probe="$work/probe-target/$target/release/capability-probe"
if [[ ! -f "$probe" ]]; then
  probe="$work/probe-target/release/capability-probe"
fi
if [[ ! -f "$probe" ]]; then
  echo "FAIL there is no probe to run"
  exit 1
fi
echo "ok   the probe links the package"

# **The capabilities** — the run.
can_run="no"
runner=""
if runner_for "$target"; then
  can_run="yes"
fi
if [[ "$can_run" == "no" ]]; then
  echo "--   the capabilities are not run here — this machine cannot run a $target program"
  echo "    (they are run on a machine of the target)"
  exit 0
fi

# **The runner may be empty** — on the machine's own target the program
# runs as it is.
# **The record** — the manifest carries it, so the package says what it was
# checked with, and not only that a package exists.
mkdir -p out
if $runner "$probe" --check "$repo/tests/capabilities.txt" | tee "$work/capabilities.log"; then
  total="$(grep -oE '[0-9]+ of [0-9]+ capabilities' "$work/capabilities.log" | tail -1 | cut -d' ' -f1)"
  checked="$(grep -oE '[0-9]+ of [0-9]+ capabilities' "$work/capabilities.log" | tail -1 | cut -d' ' -f3)"
  cat > "out/capabilities-$target.json" <<JSON
{
  "capabilities": ${checked:-0},
  "of": ${total:-0},
  "failed": 0
}
JSON
  echo "ok   the engine answered every capability as it should"
else
  cat > "out/capabilities-$target.json" <<JSON
{
  "capabilities": 0,
  "of": ${total:-0},
  "failed": 1
}
JSON
  echo "FAIL the engine did not answer every capability as it should"
  exit 1
fi
