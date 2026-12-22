#!/usr/bin/env bash
# **The size limits** — the test.
#
# **Every target has a limit.** A target that is not in the table is one we
# cannot make a promise about, and the build has to say so.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
table="$repo/scripts/size-limits.tsv"
plan="$repo/scripts/link-plan.tsv"

failures=0
ok() { echo "ok   $1"; }
bad() {
  echo "FAIL $1"
  failures=$((failures + 1))
}

[[ -f "$table" ]] || {
  echo "FAIL there is no size limit table"
  exit 1
}

# **Every target in the link plan has a limit.** The plan has a row per
# target *and host*, so each target is only asked about once.
seen=""
while IFS=$'\t' read -r target _host _compiler _flags _archive; do
  [[ -z "$target" || "$target" == \#* ]] && continue
  case " $seen " in *" $target "*) continue ;; esac
  seen="$seen $target"
  limit="$(awk -F'\t' -v want="$target" '$1 == want { print $2 }' "$table")"
  if [[ -z "$limit" ]]; then
    bad "$target has a size limit"
  else
    ok "$target has a size limit ($limit bytes)"
  fi
done < "$plan"

# **No target is in the table twice.**
dupes="$(awk -F'\t' '!/^#/ && $1 != "" { print $1 }' "$table" | sort | uniq -d)"
if [[ -n "$dupes" ]]; then
  bad "no target is in the table twice ($dupes)"
else
  ok "no target is in the table twice"
fi

# **The limits are numbers, and they are not zero.**
while IFS=$'\t' read -r target limit; do
  [[ -z "$target" || "$target" == \#* ]] && continue
  if [[ ! "$limit" =~ ^[0-9]+$ ]] || [[ "$limit" -le 0 ]]; then
    bad "$target has a limit that is a number ($limit)"
  else
    ok "$target has a limit that is a number ($limit)"
  fi
done < "$table"

if [[ "$failures" != "0" ]]; then
  echo "$failures of the checks failed"
  exit 1
fi
echo "the size limits are right"
