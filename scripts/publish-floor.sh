#!/usr/bin/env bash
# **The floor record goes into the release.**
#
# **Why** — the two steps that only the floor machine can do (the C probe and
# the Rust probe running) are done on the Mac that has the virtual machine,
# not on the machine that builds the package ⇒ ⇒ ⇒ and the manifest on the
# release says how many of the seven steps a package went through ⇒ ⇒ ⇒ so
# the record of the floor machine has to reach it ⇒ ⇒ ⇒.
#
# **What it does**
#
#   1. takes the release's manifest
#   2. puts the two steps of the floor machine into it — the ones the build
#      machine could not do
#   3. puts the floor record on the release as well, so the two can be
#      compared by hand
#
#     scripts/publish-floor.sh <target> [version]
#
# **The record** — `out/floor-<target>.json`, written by `test-floor.sh`.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

target="${1:?usage: publish-floor.sh <target> [version]}"
version="${2:-}"

if [[ -z "$version" ]]; then
  # **The version** — the tag of the release that has the package.
  version="$(gh release list --repo sumimi-dev/duckdbx --limit 20 \
    | awk '/duckdb-/ {print $1; exit}' | sed -E 's/^duckdb-//')"
fi
if [[ -z "$version" ]]; then
  echo "the version is not known — say it: publish-floor.sh <target> <version>" >&2
  exit 1
fi
tag="duckdb-$version"

record="$repo/out/floor-$target.json"
if [[ ! -f "$record" ]]; then
  echo "there is no floor record at $record — run scripts/test-floor.sh first" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "=== the floor record goes into the release"
echo "  the target:  $target"
echo "  the release: $tag"

# **The manifest** — the one that is on the release now.
gh release download "$tag" --repo sumimi-dev/duckdbx --pattern '*manifest.json' --dir "$work" >/dev/null
manifest="$(find "$work" -name '*manifest.json' | head -1)"
if [[ -z "$manifest" ]]; then
  echo "the release has no manifest" >&2
  exit 1
fi

# **The patch** — the two steps the build machine could not do, and the
# count that goes with them.
python3 - "$manifest" "$record" "$target" <<'PY'
import json
import sys

manifest_path, record_path, target = sys.argv[1], sys.argv[2], sys.argv[3]

with open(manifest_path) as fh:
    manifest = json.load(fh)
with open(record_path) as fh:
    record = json.load(fh)

floor = {step["step"]: step["status"] for step in record.get("steps", [])}
if not floor:
    raise SystemExit("the floor record has no steps")

entry = manifest.get("targets", {}).get(target)
if entry is None:
    raise SystemExit(f"the manifest does not name {target}")

# **The count** — the build machine did what it could, and the floor machine
# did the two steps it could not. The manifest carries the count, not the
# steps, so the two are added up here.
checklist = entry.setdefault("checklist", {"done": 0, "of": 7})
passed = sum(1 for status in floor.values() if status == "pass")
done = checklist.get("done", 0) + passed
total = checklist.get("of", 7)
if done > total:
    raise SystemExit(f"the manifest says {checklist} and the floor adds {passed}")
checklist["done"] = done
checklist["of"] = total

# **Who did what** — the manifest says how many steps a package went through;
# this says which machine did the last two, and which machine it was.
entry["floor"] = {
    "machine": record.get("machine", ""),
    "version": record.get("floor", ""),
    "steps": record.get("steps", []),
}

with open(manifest_path, "w") as fh:
    json.dump(manifest, fh, indent=2)
    fh.write("\n")

print(f"  {target}: {entry['checklist']['done']} of {entry['checklist']['of']}")
PY

# **Onto the release** — the manifest is replaced, and the record goes with it.
gh release upload "$tag" "$manifest" --repo sumimi-dev/duckdbx --clobber >/dev/null
gh release upload "$tag" "$record" --repo sumimi-dev/duckdbx --clobber >/dev/null

echo "  the manifest and the record are on the release"
