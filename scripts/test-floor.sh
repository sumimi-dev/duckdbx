#!/usr/bin/env bash
# **The floor check** — the package, on the oldest macOS we support.
#
# **Why this is a machine of its own** — a package that links on the machine
# that built it says nothing about the machine that runs it ⇒ ⇒ ⇒ and the
# floor is the machine that matters: macOS 15.7 ⇒ ⇒ ⇒ and there is one: a
# virtual machine (tart) on this Mac ⇒ ⇒ ⇒ so the check can be run here, by
# hand, with the release in reach.
#
# **What it does**
#
#   1. unpacks the package
#   2. builds the two probes — the C one and the Rust one, the way a product
#      links them
#   3. puts them in the virtual machine and runs them there
#   4. writes the record — the two steps that only the floor machine can do
#
#     scripts/test-floor.sh <package.tar.xz> [target]
#
# **The machine** — `tart`, and a virtual machine named `test-box`:
#
#     FLOOR_VM=test-box FLOOR_HOST=192.168.64.1
#
# **Starting it** — the machine is stopped when it is not in use, so this
# script does not start it:
#
#     tart run test-box --no-graphics
#
# **`--no-graphics`** — the machine is headless: nothing looks at its
# screen, and the window is the only thing the flag turns off ⇒ ⇒ ⇒ ⇒⇒⇒
# **⇒ the floor check is a headless machine** ⇒⇒⇒.
#
# **The target** — the machine's own, or the other architecture of this
# platform (Rosetta runs that one).
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

tarball="${1:?usage: test-floor.sh <package.tar.xz> [target]}"
target="${2:-$(uname -m)-apple-darwin}"
[[ "$target" == "arm64" ]] && target="aarch64-apple-darwin"
[[ "$target" == "x86_64" ]] && target="x86_64-apple-darwin"

vm="${FLOOR_VM:-test-box}"
host="${FLOOR_HOST:-192.168.64.1}"
# **The port** — one that is free right now: the machine may have another
# server on the usual one, and the guest would fetch that one instead.
port="${FLOOR_PORT:-$(python3 - <<'PY'
import socket
sock = socket.socket()
sock.bind(("127.0.0.1", 0))
print(sock.getsockname()[1])
sock.close()
PY
)}"

work="$(mktemp -d)"
server=""
cleanup() {
  [[ -n "$server" ]] && kill "$server" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

failures=0
ok() { echo "ok   $1"; }
bad() {
  echo "FAIL $1" >&2
  failures=$((failures + 1))
}

echo "=== the floor check"
echo "  the package: $tarball"
echo "  the target:  $target"
echo "  the machine: $vm"

if ! command -v tart >/dev/null 2>&1; then
  echo "tart is not here — the floor machine cannot be reached" >&2
  exit 1
fi

# **The package** — unpacked.
pkg="$work/pkg"
mkdir -p "$pkg"
tar xJf "$tarball" -C "$pkg"
echo "  the package is unpacked"

# **The architecture** — the other one of this platform runs under Rosetta.
arch_flags=()
runner=""
if [[ "$target" != "$(uname -m)-apple-darwin" ]]; then
  case "$target" in
    x86_64-apple-darwin)
      arch_flags=(-arch x86_64)
      runner="arch -x86_64"
      ;;
    aarch64-apple-darwin)
      arch_flags=(-arch arm64)
      ;;
  esac
fi

# **The C probe** — it links the package the way the recipe says, and it is
# the same program the checklist runs (`scripts/probe.c`).
flags=() load=()
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  case "$line" in
    *:whole)
      name="${line%:whole}"
      file="$pkg/lib${name}.a"
      [[ -f "$file" ]] || file="$pkg/deps/lib${name}.a"
      load+=("-Wl,-force_load,$file")
      ;;
    *:static) flags+=("-l${line%:static}") ;;
    *) flags+=("-l$line") ;;
  esac
done < "$pkg/link.txt"

if cc "${arch_flags[@]+"${arch_flags[@]}"}" "$repo/scripts/probe.c" -I"$pkg" -o "$work/verify" \
  -L"$pkg" -L"$pkg/deps" "${load[@]}" "${flags[@]}" -lc++ 2> "$work/c.log"; then
  ok "the C probe links"
else
  bad "the C probe does not link"
  tail -20 "$work/c.log" | sed 's/^/    /' >&2
fi

# **The Rust probe** — the product's side: a program that links the package
# through the crate, the way a product does.
probe_target=()
if [[ "$target" != "$(uname -m)-apple-darwin" ]]; then
  probe_target=(--target "$target")
fi
if DUCKDB_LIB_DIR="$pkg" DUCKDB_STATIC=1 \
    cargo build --release --quiet --manifest-path "$repo/scripts/package-probe/Cargo.toml" \
    "${probe_target[@]+"${probe_target[@]}"}" --target-dir "$work/probe-target" > "$work/rust.log" 2>&1; then
  ok "the Rust probe links the way a product does"
else
  bad "the Rust probe does not link"
  tail -20 "$work/rust.log" | sed 's/^/    /' >&2
fi

# **The binaries** — the guest takes them from the machine that has them: the
# transport is a web server on this machine, and the guest fetches.
probe_bin="$work/probe-target/$target/release/package-probe"
[[ -f "$probe_bin" ]] || probe_bin="$work/probe-target/release/package-probe"
cp "$probe_bin" "$work/package-probe"
# **The two small files** — the probe reads the package's own claim about
# itself (its version and what is compiled in) and compares it with what the
# library says.
cp "$pkg/version.txt" "$pkg/features.txt" "$work/"

python3 -m http.server "$port" --directory "$work" >/dev/null 2>&1 &
server=$!
sleep 1

# **The floor machine** — what it is, and the two runs.
version="$(tart exec "$vm" /bin/sh -c 'sw_vers -productVersion; sw_vers -buildVersion' 2>/dev/null | tr '\n' ' ' || true)"
echo "  the floor machine says: ${version:-nothing}"

guest_script="mkdir -p /tmp/floor && cd /tmp/floor && curl -sf -o verify http://$host:$port/verify && curl -sf -o package-probe http://$host:$port/package-probe && curl -sf -o version.txt http://$host:$port/version.txt && curl -sf -o features.txt http://$host:$port/features.txt && chmod +x verify package-probe && ./verify && PROBE_PACKAGE_DIR=/tmp/floor ./package-probe"

if tart exec "$vm" /bin/sh -c "$guest_script" > "$work/guest.log" 2>&1; then
  ok "the C probe runs on the floor machine"
  ok "the Rust probe runs on the floor machine"
  sed 's/^/    /' "$work/guest.log" | tail -6
else
  bad "the probes do not run on the floor machine"
  sed 's/^/    /' "$work/guest.log" | tail -20 >&2
fi

# **The record** — the two steps, and the machine that did them.
record="$repo/out/floor-$target.json"
mkdir -p "$repo/out"
cat > "$record" <<JSON
{
  "target": "$target",
  "machine": "$vm",
  "floor": "${version:-unknown}",
  "steps": [
    {"step": "c-run", "status": "$([[ $failures -eq 0 ]] && echo pass || echo fail)"},
    {"step": "rust-run", "status": "$([[ $failures -eq 0 ]] && echo pass || echo fail)"}
  ]
}
JSON
echo "  the record: $record"

if [[ $failures -ne 0 ]]; then
  echo "$failures of the steps failed"
  exit 1
fi
echo "the package runs on the floor machine"
