#!/usr/bin/env bash
# **The crate's features** — the test.
#
#   scripts/test-features.sh [<package-dir>] [--with-bundled]
#
# **What it proves.** The crate carries the link instructions, and it passes
# the bindings' features through: `bundled` (compile the amalgamation here),
# `parquet`, `json` (the two extensions the amalgamation build can link in),
# `chrono` and `uuid` (the types the bindings carry).
#
# **Two things are checked, and one of them is a failure.**
#
# 1. **The feature reaches the bindings.** `cargo tree` says which features
#    the bindings crate was built with, and that is what "passed through"
#    means: the feature is on the crate that carries the types.
# 2. **The same program without the feature does not compile.** Otherwise
#    "the feature is passed through" is a claim about the manifest, not
#    about what the build does — and the feature that is *not* passed
#    through is the one that breaks a consumer.
#
# **No linking here.** What is being checked is which features the
# bindings are built with, and that is answered without an engine (and
# without the platform differences of one: the archive's name and the
# linker's words are not the same on every machine).
#
# **The slow ones** (`bundled`, `parquet`, `json`) compile DuckDB's
# amalgamation — 2m24s on a 16-core Mac, 11.5 to 20.8 minutes on a runner —
# so they are behind `--with-bundled`.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
slow="no"
package_dir=""
for argument in "$@"; do
  case "$argument" in
    --with-bundled) slow="yes" ;;
    -*) echo "unknown argument: $argument" >&2; exit 2 ;;
    *) package_dir="$argument" ;;
  esac
done

# **The package** — the one a program links. Without it there is nothing to
# link against, and the test would be about the linker, not about the
# features.
if [[ -z "$package_dir" ]]; then
  echo "usage: test-features.sh <package-dir> [--with-bundled]"
  echo "  (the directory duckdbx fetch staged — it holds libduckdb_static.a)"
  exit 1
fi
# **The absolute path** — the build script of the crate opens the file, and
# it does that from its own directory ⇒ ⇒ ⇒ so a relative path is resolved
# against the wrong place ⇒ ⇒ ⇒ (measured: "the prebuilt DuckDB is not
# there: package/libduckdb_static.a").
package_dir="$(cd "$package_dir" && pwd)"
if [[ ! -f "$package_dir/libduckdb_static.a" && ! -f "$package_dir/duckdb_static.lib" ]]; then
  echo "the package is not there: $package_dir" >&2
  exit 1
fi
# **The path cargo reads** — on Windows that is a Windows path.
package_env="$package_dir"
if command -v cygpath >/dev/null 2>&1; then
  package_env="$(cygpath -w "$package_dir")"
fi
export DUCKDB_LIB_DIR="$package_env"
export DUCKDB_STATIC=1

work="$(mktemp -d)"
cleanup() { rm -rf "$work" 2>/dev/null || true; }
trap cleanup EXIT

failures=0
ok() { echo "ok   $1"; }
bad() {
  echo "FAIL $1"
  failures=$((failures + 1))
}

# **A program** — a workspace of its own, with the crate under the name the
# code uses.
program() {
  local name="$1" features="$2" source="$3"
  local dir="$work/$name"
  mkdir -p "$dir/src"
  {
    echo "[package]"
    echo "name = \"$name\""
    echo "version = \"0.0.0\""
    echo "edition = \"2021\""
    echo
    echo "[dependencies]"
    if [[ -n "$features" ]]; then
      echo "duckdb = { package = \"duckdbx\", path = \"$repo/crates/duckdbx\", features = [$features] }"
    else
      echo "duckdb = { package = \"duckdbx\", path = \"$repo/crates/duckdbx\", features = [\"prebuilt\"] }"
    fi
    echo "chrono = \"0.4\""
    echo "uuid = { version = \"1\", features = [\"v4\"] }"
    echo
    echo "[workspace]"
  } > "$dir/Cargo.toml"
  printf '%s\n' "$source" > "$dir/src/main.rs"
  printf '%s\n' "$dir"
}

# **The program with the types** — a `chrono` value and a `uuid` value, both
# put into a table. Without the features the bindings do not carry the
# conversions, so the program does not compile.
source_with_types() {
  cat <<'RUST'
fn main() {
    let connection = duckdb::Connection::open_in_memory().expect("the database opens");
    let now = chrono::Utc::now();
    let id = uuid::Uuid::new_v4();
    connection
        .execute_batch("CREATE TABLE events (moment TIMESTAMP, ident UUID)")
        .expect("the table is made");
    connection
        .execute("INSERT INTO events (moment, ident) VALUES (?, ?)", duckdb::params![now, id])
        .expect("the values go in");
    let count: i64 = connection
        .query_row("SELECT count(*) FROM events", [], |row| row.get(0))
        .expect("the count comes back");
    println!("{count} events, with a timestamp and a uuid");
}
RUST
}

# **The program without the types** — the same, and it must not compile
# without the features.
source_needing_types() {
  cat <<'RUST'
fn main() {
    let connection = duckdb::Connection::open_in_memory().expect("the database opens");
    let now = chrono::Utc::now();
    let id = uuid::Uuid::new_v4();
    connection
        .execute("INSERT INTO events (moment, ident) VALUES (?, ?)", duckdb::params![now, id])
        .expect("the values go in");
}
RUST
}

# **1. The features are passed through** — the bindings are built with
# them, and a program that uses the types compiles.
dir="$(program with-types '"prebuilt", "chrono", "uuid"' "$(source_with_types)")"
if cargo tree --quiet --manifest-path "$dir/Cargo.toml" -e features \
    > "$work/tree.log" 2>&1 && grep -q 'duckdb feature "chrono"' "$work/tree.log" \
    && grep -q 'duckdb feature "uuid"' "$work/tree.log"; then
  ok "chrono and uuid come through the crate"
  grep 'duckdb feature' "$work/tree.log" | sed 's/^/    /' | head -4
else
  bad "chrono and uuid come through the crate"
  sed 's/^/    /' "$work/tree.log" | tail -15
fi

if cargo check --quiet --manifest-path "$dir/Cargo.toml" > "$work/with-types.log" 2>&1; then
  ok "a program that uses the types compiles"
else
  bad "a program that uses the types compiles"
  sed 's/^/    /' "$work/with-types.log" | tail -15
fi

# **2. Without the features the program does not compile** — otherwise the
# check above proves nothing.
dir="$(program without-types '' "$(source_needing_types)")"
if cargo check --quiet --manifest-path "$dir/Cargo.toml" > "$work/without-types.log" 2>&1; then
  bad "without the features the same program does not compile"
else
  ok "without the features the same program does not compile"
fi

# **3. The slow ones** — the amalgamation, compiled here.
if [[ "$slow" = "yes" ]]; then
  dir="$(program with-bundled '"bundled", "parquet", "json"' "$(source_with_types)")"
  if cargo check --quiet --manifest-path "$dir/Cargo.toml" > "$work/bundled.log" 2>&1; then
    ok "bundled, parquet and json build here"
  else
    bad "bundled, parquet and json build here"
    sed 's/^/    /' "$work/bundled.log" | tail -20
  fi
fi

echo
if [[ "$failures" -gt 0 ]]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "the features are what the manifest says"
