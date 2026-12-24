#!/usr/bin/env bash
# **The package can load an extension.**
#
#   scripts/test-extension-load.sh <package-dir>
#
# **What it proves.** The engine can open a shared library and call into it.
# That ability is in the engine, and the **registration** is what turns it
# on — so a program that links the registration the ordinary way loses it,
# and DuckDB says:
#
#   IO Error: Loading external extensions is not supported: this build does
#   not link the loadable_extensions library
#
# **Why this is its own script.** The packager's probes prove it for the
# package it has just built. This one takes **any** package — the one on the
# release, for instance — and proves the same thing about it, so a published
# package can be checked without building it again.
#
# **How.** The official `httpfs` extension is fetched (it is signed, so it
# loads without a setting that has to be given when the database opens), and
# the Rust probe loads it **from the disk** — with the network taken away,
# so that what works is the file and not a download.
#
# **The file's name decides what it is**: DuckDB looks for the entry point
# `<name>_duckdb_cpp_init`, so the file has to be named after the extension
# it holds.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
package_dir="${1:?usage: test-extension-load.sh <package-dir>}"
package_dir="$(cd "$package_dir" && pwd)"

if [[ ! -f "$package_dir/version.txt" ]]; then
  echo "the package is not there: $package_dir" >&2
  exit 1
fi

version="$(tr -d '\r\n' < "$package_dir/version.txt")"
host="$(rustc -vV | awk '/^host:/{print $2}')"

# **The platform the extension repository names** — DuckDB's own names, not
# the target triples.
platform=""
case "$host" in
  aarch64-apple-darwin) platform="osx_arm64" ;;
  x86_64-apple-darwin) platform="osx_amd64" ;;
  aarch64-unknown-linux-gnu) platform="linux_arm64" ;;
  x86_64-unknown-linux-gnu) platform="linux_amd64" ;;
  aarch64-pc-windows-msvc) platform="windows_arm64" ;;
  x86_64-pc-windows-msvc) platform="windows_amd64" ;;
esac
if [[ -z "$platform" ]]; then
  echo "there is no extension for this machine ($host)" >&2
  exit 1
fi

work="$(mktemp -d)"
cleanup() { rm -rf "$work" 2>/dev/null || true; }
trap cleanup EXIT

url="http://extensions.duckdb.org/v$version/$platform/httpfs.duckdb_extension.gz"
echo "the extension: $url"
if ! curl -fsSL --http1.1 --retry 3 --retry-all-errors --connect-timeout 30 --max-time 600 \
  "$url" -o "$work/httpfs.duckdb_extension.gz"; then
  echo "the extension repository did not answer" >&2
  exit 1
fi
gunzip -f "$work/httpfs.duckdb_extension.gz"
echo "the extension is $(wc -c < "$work/httpfs.duckdb_extension" | tr -d ' ') bytes"

# **The probe** — the same one the packager uses: it links the package the
# way a product does. **The two environment variables** — the directory of
# the package, and the one that says the library is the static one.
#
# **The path in the form of the machine** — the build script opens the file,
# and on Windows that is a Windows path (`cygpath`).
package_env="$package_dir"
if command -v cygpath >/dev/null 2>&1; then
  package_env="$(cygpath -w "$package_dir")"
fi
DUCKDB_LIB_DIR="$package_env" DUCKDB_STATIC=1 \
  cargo build --release --quiet --manifest-path "$repo/scripts/package-probe/Cargo.toml" \
  --target-dir "$work/probe-target"

probe="$work/probe-target/release/package-probe"
if [[ "$host" == *windows* ]]; then
  probe="$work/probe-target/release/package-probe.exe"
fi

# **It runs in the directory that holds the extension** — the probe looks
# for it by name.
(
  cd "$work"
  PROBE_PACKAGE_DIR="$package_dir" "$probe"
) 2>&1 | tee "$work/probe.log"

if ! grep -q "the extension from the file loaded" "$work/probe.log"; then
  echo "the extension from the file did not load" >&2
  exit 1
fi

echo "the package can load an extension"
