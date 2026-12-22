#!/usr/bin/env bash
# **The MSVC tools in a PATH** — the test.
#
# The Windows legs of the packaging are the ones this machine cannot run, so
# the part of them that can be run here is run here: the PATH on Windows is
# not a POSIX path, and reading it wrong means the tools are never found.
#
# What broke it: the list was split on `:` (a Windows list is separated by
# `;`, and a `:` is the drive letter's colon) and the entries were read with
# a `for` over `$(...)` (which cuts "Program Files" in half). The tools were
# on the PATH the whole time.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$repo/scripts/lib-msvc-path.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0
ok() { echo "ok   $1"; }
bad() {
  echo "FAIL $1"
  failures=$((failures + 1))
}

# **The tools** — a directory with both of them, one with only one of them.
tools="$work/Program Files/Microsoft Visual Studio/18/Enterprise/VC/Tools/MSVC/14.52.37025/bin/HostARM64/ARM64"
mkdir -p "$tools"
: > "$tools/link.exe"
: > "$tools/lib.exe"
half="$work/only-link"
mkdir -p "$half"
: > "$half/link.exe"

# **A Windows PATH** — `;` between the entries, and a space in one of them.
found="$(msvc_dir_in_path "$tools;/c/other;$half" || true)"
if [[ "$found" == "$tools" ]]; then
  ok "the tools are found in a Windows PATH"
else
  bad "the tools are found in a Windows PATH (found: '$found')"
fi

# **A POSIX PATH** — the same list, `:` between the entries.
found="$(msvc_dir_in_path "$tools:/c/other:$half" || true)"
if [[ "$found" == "$tools" ]]; then
  ok "the tools are found in a POSIX PATH"
else
  bad "the tools are found in a POSIX PATH (found: '$found')"
fi

# **A PATH with no tools** — nothing is found, and it says so.
if msvc_dir_in_path "$half:/c/other" >/dev/null 2>&1; then
  bad "a PATH without the tools finds nothing"
else
  ok "a PATH without the tools finds nothing"
fi

# **A directory with only one of them** — that is not the tools' directory.
found="$(msvc_dir_in_path "$half" || true)"
if [[ -z "$found" ]]; then
  ok "a directory with only link.exe is not the tools' directory"
else
  bad "a directory with only link.exe is not the tools' directory (found: '$found')"
fi

# **The first match wins** — the runner's tools come first.
other="$work/second"
mkdir -p "$other"
: > "$other/link.exe"
: > "$other/lib.exe"
found="$(msvc_dir_in_path "$tools;$other" || true)"
if [[ "$found" == "$tools" ]]; then
  ok "the first match wins"
else
  bad "the first match wins (found: '$found')"
fi

if [[ "$failures" != "0" ]]; then
  echo "$failures of the checks failed"
  exit 1
fi
echo "the MSVC tools in a PATH are found"
