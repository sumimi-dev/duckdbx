#!/usr/bin/env bash
# **The consumer-contract test** — the shapes a downstream program can have.
#
# The end-to-end test has one consumer: a program that depends on this crate
# **and mentions it**. That is the shape the README's second example uses,
# and the shape every test in this repository has used so far.
#
# **A real consumer has more shapes than that**, and two of them used to fail
# in a way nobody could read:
#
# - the consumer depends on the **bindings crate** (`duckdb` from crates.io)
#   and not on this one ⇒ ⇒ ⇒ the engine is found and the C++ runtime is not
#   named ⇒ ⇒ ⇒ the link fails with missing `std::__1::…` symbols ⇒ ⇒ ⇒
# - the consumer's **example** uses DuckDB and not the package's library ⇒ ⇒ ⇒
#   it does not link this crate ⇒ ⇒ ⇒ the same failure ⇒ ⇒ ⇒
#
# It was found downstream, in `sumimi` (mneme#450): 28 of its 88 examples
# did not link.
#
# This test pins every shape, and **what each one is supposed to do**:
#
#   1. the recommended shape links, runs, and its example links too
#   2. two crates and no mention of this one fails with the C++ runtime missing
#   3. two crates and a mention of this one links
#   4. without `DUCKDB_STATIC` the build stops with the linker's own words
#   5. without `DUCKDB_LIB_DIR` the build stops and names the variable
#   6. a package that is not the DuckDB the lock file says stops the build
#
#   scripts/test-consumer-contract.sh [<package-dir>]
#
# The package directory is the one `duckdbx fetch` staged. Without it the
# test cannot run — and it says so.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
package_dir="${1:-${DUCKDB_LIB_DIR:-}}"
if [[ -z "$package_dir" ]]; then
  echo "usage: test-consumer-contract.sh <package-dir>"
  echo "  (the directory duckdbx fetch staged — it holds libduckdb_static.a)"
  exit 1
fi
# **The package's path in the form of the shell** — on Windows it arrives as
# `D:\a\...` and the shell that reads it is Git Bash, which wants
# `/d/a/...`.
package_shell="$package_dir"
if command -v cygpath >/dev/null 2>&1; then
  package_shell="$(cygpath -u "$package_dir")"
fi
if [[ ! -f "$package_shell/libduckdb_static.a" && ! -f "$package_shell/duckdb_static.lib" ]]; then
  echo "the package is not there: $package_dir"
  exit 1
fi

failures=0
ok() { echo "ok   $1"; }
bad() {
  echo "FAIL $1"
  failures=$((failures + 1))
}

work="$(mktemp -d)"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

# **MSVC's tools first** — Git Bash's own `link.exe` (the coreutils one)
# comes first on the PATH, and cargo asks for "link.exe" by name ⇒ ⇒ ⇒ so
# without this the link is done by the wrong program and says "extra
# operand" ⇒ ⇒ ⇒. (Same trap, same fix, as the end-to-end test.)
. "$repo/scripts/lib-msvc-path.sh"
msvc_first_on_path
msvc_linker_for "$(rustc -vV | awk '/^host:/{print $2}')"

# **The crate's path** — cargo reads it in the form of the machine it runs
# on, and a POSIX path is not one Windows can open ("D:\a\...").
crate_path="$repo/crates/duckdbx"
# **The package's path** — the same, and the build script of this crate
# opens it.
package_env="$package_dir"
if command -v cygpath >/dev/null 2>&1; then
  crate_path="$(cygpath -w "$crate_path")"
  package_env="$(cygpath -w "$package_dir")"
fi

# **The target directory** — shared, so the five consumers do not compile the
# bindings five times.
target_dir="$work/target"

# **A consumer** — a package with one program and one example, in the shape
# the caller asked for.
#
#   consumer <name> <dependency-block> <program> <example>
consumer() {
  local name="$1" deps="$2" program="$3" example="$4"
  local dir="$work/$name"
  mkdir -p "$dir/src" "$dir/examples"
  cat > "$dir/Cargo.toml" <<TOML
[package]
name = "$name"
version = "0.0.0"
edition = "2021"

[dependencies]
$deps

[workspace]
TOML
  printf '%s\n' "$program" > "$dir/src/main.rs"
  printf '%s\n' "$example" > "$dir/examples/probe.rs"
  echo "$dir"
}

# **The program** — one query, and the answer printed.
program_that_answers() {
  cat <<'RUST'
fn main() {
    let connection = duckdb::Connection::open_in_memory().unwrap();
    let answer: i64 = connection
        .query_row("SELECT 42", [], |row| row.get(0))
        .unwrap();
    println!("the answer is {answer}");
}
RUST
}

# **The example** — the same thing, in `examples/probe.rs`.
example_that_answers() {
  cat <<'RUST'
fn main() {
    let connection = duckdb::Connection::open_in_memory().unwrap();
    let answer: i64 = connection
        .query_row("SELECT 7", [], |row| row.get(0))
        .unwrap();
    println!("the example says {answer}");
}
RUST
}

# **The same program, with this crate mentioned** — one line is enough, and
# the line is the whole difference between linking and not linking.
program_that_mentions_this_crate() {
  cat <<'RUST'
fn main() {
    // **This crate has to be used** — the link instructions travel with its
    // rlib, and a library that is not linked carries nothing.
    println!("the package is {}", duckdbx::version());

    let connection = duckdb::Connection::open_in_memory().unwrap();
    let answer: i64 = connection
        .query_row("SELECT 42", [], |row| row.get(0))
        .unwrap();
    println!("the answer is {answer}");
}
RUST
}

example_that_mentions_this_crate() {
  cat <<'RUST'
fn main() {
    let _ = duckdbx::version();

    let connection = duckdb::Connection::open_in_memory().unwrap();
    let answer: i64 = connection
        .query_row("SELECT 7", [], |row| row.get(0))
        .unwrap();
    println!("the example says {answer}");
}
RUST
}

# **The dependencies of the two shapes.**
#
# The recommended one: this crate under the name the code already uses.
deps_recommended="# **This crate under the name the code already uses.**
duckdb = { package = \"duckdbx\", path = '$crate_path', features = [\"prebuilt\"] }"

# The other one: the bindings crate and this crate beside it.
deps_two_crates="# **The bindings crate** — and this crate beside it.
duckdb = { version = \"=1.20001.0\", default-features = false }
duckdbx = { path = '$crate_path', features = [\"prebuilt\"] }"

# **Build a consumer** — the output goes to `$work/last-build.log`.
build_consumer() {
  local dir="$1"
  shift
  (cd "$dir" && env DUCKDB_LIB_DIR="$package_env" "$@" \
    cargo build --quiet --target-dir "$target_dir") \
    >"$work/last-build.log" 2>&1
}

# **Run a consumer** — the same environment, the same target directory.
run_consumer() {
  local dir="$1"
  shift
  # **The environment first, then the arguments** — `env NAME=VALUE cargo
  # --example probe` would read `--example` as a command to run.
  local envs=() args=()
  args=()
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == "--" ]]; then
      shift
      args=("$@")
      break
    fi
    envs+=("$1")
    shift
  done
  (cd "$dir" && env DUCKDB_LIB_DIR="$package_env" ${envs[@]+"${envs[@]}"} \
    cargo run --quiet --target-dir "$target_dir" ${args[@]+"${args[@]}"}) \
    >"$work/last-run.log" 2>&1
}

# --------------------------------------------------------------------------
# **1. The recommended shape** — this crate *is* the bindings.
# --------------------------------------------------------------------------

dir="$(consumer recommended "$deps_recommended" \
  "$(program_that_answers)" "$(example_that_answers)")"

if build_consumer "$dir" DUCKDB_STATIC=1; then
  ok "the recommended shape links"
else
  bad "the recommended shape links"
  sed -n '1,20p' "$work/last-build.log"
fi

if run_consumer "$dir" DUCKDB_STATIC=1; then
  ok "the recommended shape runs"
else
  bad "the recommended shape runs"
  sed -n '1,20p' "$work/last-run.log"
fi

# **The example** — this is the shape that was broken downstream: an example
# that uses DuckDB and not the package's library. With this shape there is
# nothing to say about the library, because the crate the example uses *is*
# the one that carries the instructions.
if run_consumer "$dir" DUCKDB_STATIC=1 -- --example probe; then
  ok "the recommended shape links an example that does not use the package's library"
else
  bad "the recommended shape links an example that does not use the package's library"
  sed -n '1,20p' "$work/last-run.log"
fi

# --------------------------------------------------------------------------
# **2. Two crates, and the consumer never mentions this one** — the shape
# that fails, and the way it fails is part of the contract (the README says
# what it is).
# --------------------------------------------------------------------------

dir="$(consumer two-crates "$deps_two_crates" \
  "$(program_that_answers)" "$(example_that_answers)")"

if build_consumer "$dir" DUCKDB_STATIC=1; then
  bad "two crates without mentioning this one fails to link"
else
  # **Each linker says it in its own words** — Apple's ld64, GNU's ld and
  # rust-lld, and MSVC's link.exe.
  # **MSVC has its own words too** — "unresolved external symbol" with the
  # LNK number, and the mangled name of the missing function.
  if grep -qE "std::__1::|operator new|_Znwm|undefined reference to .std::|unresolved external symbol|LNK2019|LNK1120|\?what@" "$work/last-build.log"; then
    ok "two crates without mentioning this one fails with the C++ runtime missing"
  else
    bad "two crates without mentioning this one fails with the C++ runtime missing"
    sed -n '1,20p' "$work/last-build.log"
  fi
fi

# --------------------------------------------------------------------------
# **3. Two crates, and the consumer mentions this one** — the shape the
# README's second example uses. It has to work.
# --------------------------------------------------------------------------

dir="$(consumer two-crates-used "$deps_two_crates" \
  "$(program_that_mentions_this_crate)" "$(example_that_mentions_this_crate)")"

if build_consumer "$dir" DUCKDB_STATIC=1; then
  ok "two crates with this one mentioned links"
else
  bad "two crates with this one mentioned links"
  sed -n '1,20p' "$work/last-build.log"
fi

# --------------------------------------------------------------------------
# **4. `DUCKDB_STATIC` is not set** — the bindings crate asks for a dynamic
# DuckDB, which is not in the package. The error has to say that.
# --------------------------------------------------------------------------

dir="$(consumer no-static "$deps_recommended" \
  "$(program_that_answers)" "$(example_that_answers)")"

if build_consumer "$dir" DUCKDB_STATIC=0; then
  bad "without DUCKDB_STATIC the build stops"
else
  # **The linker says it in its own words** — Apple's ld64, GNU's ld and
  # rust-lld, and MSVC's link.exe each have their own.
  if grep -qE "library 'duckdb' not found|unable to find library -lduckdb|cannot find -lduckdb|cannot open input file .duckdb.lib" "$work/last-build.log"; then
    ok "without DUCKDB_STATIC the build stops with \"library 'duckdb' not found\""
  else
    bad "without DUCKDB_STATIC the build stops with \"library 'duckdb' not found\""
    sed -n '1,20p' "$work/last-build.log"
  fi
fi

# --------------------------------------------------------------------------
# **5. `DUCKDB_LIB_DIR` is not set** — the build script of this crate stops
# and says which variable is missing.
# --------------------------------------------------------------------------

dir="$(consumer no-dir "$deps_recommended" \
  "$(program_that_answers)" "$(example_that_answers)")"

if (cd "$dir" && env -u DUCKDB_LIB_DIR DUCKDB_STATIC=1 \
      cargo build --quiet --target-dir "$target_dir") \
  >"$work/last-build.log" 2>&1; then
  bad "without DUCKDB_LIB_DIR the build stops"
else
  if grep -q "DUCKDB_LIB_DIR is not set" "$work/last-build.log"; then
    ok "without DUCKDB_LIB_DIR the build stops and names the variable"
  else
    bad "without DUCKDB_LIB_DIR the build stops and names the variable"
    sed -n '1,20p' "$work/last-build.log"
  fi
fi

# --------------------------------------------------------------------------
# **6. The package is not the DuckDB this build's lock file says** — the
# guard that stops a stale package from being linked.
#
# **Why it matters.** The bindings are for one DuckDB version and the
# package is another one ⇒ ⇒ ⇒ the program links a library whose ABI is not
# the one the bindings were made for ⇒ ⇒ ⇒ and it crashes in a way that
# looks like a bug in the program ⇒ ⇒ ⇒ so the build stops instead.
#
# **This is the check that catches a forgotten `duckdbx fetch`** — after a
# `cargo update` the lock file says a new DuckDB and the package on the disk
# is the old one.
# --------------------------------------------------------------------------

wrong="$work/a-package-of-another-duckdb"
cp -R "$package_shell" "$wrong"
# **The version it claims** — another DuckDB than the lock file says.
printf '2.0.0\n' > "$wrong/version.txt"
wrong_env="$wrong"
if command -v cygpath >/dev/null 2>&1; then
  wrong_env="$(cygpath -w "$wrong")"
fi

dir="$(consumer another-duckdb "$deps_recommended" \
  "$(program_that_answers)" "$(example_that_answers)")"

if (cd "$dir" && env DUCKDB_LIB_DIR="$wrong_env" DUCKDB_STATIC=1 \
      cargo build --quiet --target-dir "$target_dir") \
  >"$work/last-build.log" 2>&1; then
  bad "a package that is not the DuckDB the lock file says stops the build"
else
  if grep -q "the prebuilt DuckDB is 2.0.0" "$work/last-build.log"; then
    ok "a package that is not the DuckDB the lock file says stops the build"
  else
    bad "a package that is not the DuckDB the lock file says stops the build"
    sed -n '1,20p' "$work/last-build.log"
  fi
fi

echo
if [[ "$failures" -gt 0 ]]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "every shape behaves the way the README says"
