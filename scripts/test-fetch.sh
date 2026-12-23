#!/usr/bin/env bash
# **The tool that takes a package** — the test.
#
# It downloads the package, checks the bytes against the hash the release
# says they have, and unpacks them into a directory that carries the
# fingerprint of those bytes. The test serves a release from the machine and
# checks all three of those.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$repo/scripts/lib-msvc-path.sh"
cli="$repo/target/debug/duckdbx"

failures=0
ok() { echo "ok   $1"; }
bad() {
  echo "FAIL $1"
  failures=$((failures + 1))
}

# **The hash of a file.**
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -c1-64
  else
    shasum -a 256 "$1" | cut -c1-64
  fi
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# **The release** — the manifest and one package, as the publish job writes
# them.
release="$work/release"
mkdir -p "$release"
package="$work/package"
mkdir -p "$package"
echo "2.0.1" > "$package/version.txt"
printf 'core_functions\nparquet\njson\n' > "$package/features.txt"
printf 'duckdb_static_extension_autoregister:whole\nduckdb_static:static\n' > "$package/link.txt"
# **The library** — bigger than the 10 MB the library that reads a response
# allows by default: a package is 13 MB to 70 MB, and the tool has to be
# told that.
head -c 12000000 /dev/urandom > "$package/libduckdb_static.a"
tar cJf "$release/duckdb-2.0.1-x86_64-unknown-linux-gnu.tar.xz" -C "$package" .

digest="$(sha256_of "$release/duckdb-2.0.1-x86_64-unknown-linux-gnu.tar.xz")"
cat > "$release/duckdb-2.0.1-manifest.json" <<JSON
{
  "duckdb_version": "2.0.1",
  "tag": "duckdb-2.0.1",
  "targets": {
    "x86_64-unknown-linux-gnu": {
      "asset": "duckdb-2.0.1-x86_64-unknown-linux-gnu.tar.xz",
      "sha256": "$digest",
      "size": 1,
      "checklist": { "done": 6, "of": 6 }
    }
  }
}
JSON

# **A program that wants the package** — a lock file that says which
# DuckDB it links.
consumer="$work/consumer"
mkdir -p "$consumer"
cat > "$consumer/Cargo.lock" <<'LOCK'
version = 3

[[package]]
name = "libduckdb-sys"
version = "1.20001.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
LOCK

# **The server** — the release, served from the machine.
python3 -m http.server 8731 --directory "$release" >/dev/null 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; rm -rf "$work"' EXIT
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
env $cross_env cargo build --manifest-path "$(cargo_path "$repo/crates/duckdbx-cli/Cargo.toml")" --quiet || {
  echo "FAIL the tool does not build"
  exit 1
}

export DUCKDBX_RELEASE_BASE="http://127.0.0.1:8731"

# **The fetch** — the directory it prints has to hold the package.
staged="$(cd "$consumer" && "$cli" fetch --target x86_64-unknown-linux-gnu 2>/dev/null || true)"
if [[ -f "$staged/version.txt" && -f "$staged/libduckdb_static.a" ]]; then
  ok "the package is unpacked where the tool says"
else
  bad "the package is unpacked where the tool says (got: '$staged')"
fi

if [[ "$(cat "$staged/version.txt" 2>/dev/null)" == "2.0.1" ]]; then
  ok "the package says which DuckDB it is"
else
  bad "the package says which DuckDB it is"
fi

# **The directory carries the fingerprint** — the same version can be
# published again with different bytes, and a build that watches a fixed
# name keeps the old library.
if [[ "$staged" == *"-${digest:0:12}" ]]; then
  ok "the directory carries the fingerprint of the bytes"
else
  bad "the directory carries the fingerprint of the bytes (got: '$staged')"
fi

# **Bytes that do not match the manifest are not taken.**
printf 'not the package' > "$release/duckdb-2.0.1-x86_64-unknown-linux-gnu.tar.xz"
rm -rf "$consumer/target"
out="$(cd "$consumer" && "$cli" fetch --target x86_64-unknown-linux-gnu 2>&1 || true)"
if [[ "$out" == *"does not match the manifest"* ]]; then
  ok "bytes that do not match the manifest are not taken"
else
  bad "bytes that do not match the manifest are not taken (said: $out)"
fi

# **A target the release does not hold.**
out="$(cd "$consumer" && "$cli" fetch --target aarch64-pc-windows-msvc 2>&1 || true)"
if [[ "$out" == *"does not hold a package"* ]]; then
  ok "a target the release does not hold is an error"
else
  bad "a target the release does not hold is an error (said: $out)"
fi

if [[ "$failures" != "0" ]]; then
  echo "$failures of the checks failed"
  exit 1
fi
echo "the tool takes a package"
