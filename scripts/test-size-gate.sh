#!/usr/bin/env bash
# **The size gate** — the test.
#
# A gate that has never been seen to fail is not a gate. This one makes the
# limit one byte and checks that the build stops — with the number and the
# limit in the message.
#
#   scripts/test-size-gate.sh <package.tar.xz>
set -euo pipefail

package="${1:?usage: test-size-gate.sh <package.tar.xz>}"
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

failures=0
ok() { echo "ok   $1"; }
bad() {
  echo "FAIL $1"
  failures=$((failures + 1))
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# **The check with a limit of one byte** — it has to stop.
set +e
DUCKDBX_SIZE_LIMIT=1 "$repo/scripts/harvest-duckdb.sh" out check "$package" > "$work/gate.log" 2>&1
rc=$?
set -e

if [[ "$rc" = "1" ]]; then
  ok "the build stops when the product is over the line"
else
  bad "the build stops when the product is over the line (exited $rc)"
fi

if grep -q "the product that links this package is" "$work/gate.log"; then
  ok "it says how big the product is and what the limit was"
else
  bad "it says how big the product is and what the limit was"
  tail -10 "$work/gate.log" | sed 's/^/    /'
fi

if grep -q '"step": "size", "status": "fail"' "$repo/out/checklist-"*.json 2>/dev/null; then
  ok "the record says which step failed"
else
  bad "the record says which step failed"
fi

if [[ "$failures" != "0" ]]; then
  echo "$failures of the checks failed"
  exit 1
fi
echo "the size gate stops the build"
