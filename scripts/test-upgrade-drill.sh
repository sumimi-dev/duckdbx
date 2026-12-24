#!/usr/bin/env bash
# **The upgrade drill** — the three repositories, and the circle between them.
#
#   scripts/test-upgrade-drill.sh [options]
#
# **Why it exists.** The three repositories are a ladder: `duckdbx` compiles
# and publishes the engine, `dudb` and `sumimi` link it. An upgrade touches
# all three, and every one of the steps has a way of going wrong that only
# shows up later:
#
# - the lock files say one DuckDB and the published package is another ⇒ ⇒ ⇒
#   the program links a library whose ABI is not the one the bindings were
#   made for ⇒ ⇒ ⇒ and it crashes in a way that looks like a bug in the
#   program;
# - a **git** dependency is pinned to a commit ⇒ ⇒ ⇒ so a change in the
#   layer above does not reach the consumers until `cargo update` says so;
# - a package that was taken before the update is the one that is still on
#   the disk ⇒ ⇒ ⇒ and the build stops — which is right, but only if the
#   message says what to do.
#
# **The drill walks the whole circle on one machine**, without publishing
# anything:
#
#   1. **the three agree** — the DuckDB version is the same in the layer 0
#      that publishes it and in the two lock files that link it;
#   2. **the circle** — the engine is compiled here, packaged, served from
#      this machine, taken by both consumers, linked, run, and measured;
#   3. **the stops** — the shapes of a consumer, the two environment
#      variables, and the guard against a package of another DuckDB.
#
# **The exit code says what happened**: `0` everything that was asked for
# passed, `1` something failed, `2` something was not done on this machine.
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
siblings="$(dirname "$repo")"

usage() {
  cat <<'USAGE'
usage: test-upgrade-drill.sh [options]

  --phase <all|agree|circle|stops>   what to do (default: all)
  --dudb <dir>                        the dudb repository (default: a sibling)
  --sumimi <dir>                      the sumimi repository (default: a sibling)
  --no-patch                          do not point the consumers at the layer 0 on
                                       this machine — they use their own
                                       dependency (the published one)
  --keep                              keep the working directory
  --no-network                        do not ask GitHub anything
USAGE
}

phase="all"
dudb_src=""
sumimi_src=""
patch="1"
keep="0"
network="1"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --phase) phase="${2:?--phase needs a value}"; shift 2 ;;
    --dudb) dudb_src="${2:?--dudb needs a value}"; shift 2 ;;
    --sumimi) sumimi_src="${2:?--sumimi needs a value}"; shift 2 ;;
    --no-patch) patch="0"; shift ;;
    --keep) keep="1"; shift ;;
    --no-network) network="0"; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ -n "$dudb_src" ]] || dudb_src="$siblings/dudb"
[[ -n "$sumimi_src" ]] || sumimi_src="$siblings/sumimi"

passed=0
failed=0
skipped=0
ok() { printf '  ok    %s\n' "$1"; passed=$((passed + 1)); }
bad() { printf '  FAIL  %s\n' "$1" >&2; failed=$((failed + 1)); }
not_done() { printf '  --    %s\n' "$1"; skipped=$((skipped + 1)); }
note() { printf '        %s\n' "$1"; }
head_of() { printf '\n== %s ==\n' "$1"; }

work="$(mktemp -d)"
cleanup() {
  if [[ "$keep" = "1" ]]; then
    echo "the working directory is kept: $work"
  else
    # **The removal can fail** — a file that is still open on Windows
    # ("Device or resource busy") ⇒ ⇒ ⇒ and the exit code of the drill is
    # the answer, not the state of the temporary directory ⇒ ⇒ ⇒.
    rm -rf "$work" 2>/dev/null || true
  fi
  return 0
}
trap cleanup EXIT

# **The host** — the target the drill builds for.
host="$(rustc -vV | awk '/^host:/{print $2}')"

# **Python** — the drill writes the manifest with it and serves the packages
# from it. On a Windows runner the command is `python`, not `python3`.
python_bin="$(command -v python3 || command -v python || true)"

# **The path cargo reads** — cargo reads a path in the form of the machine it
# runs on, and a POSIX path is not one Windows can open ("D:\a\...").
layer0_path="$repo/crates/duckdbx"
if command -v cygpath >/dev/null 2>&1; then
  layer0_path="$(cygpath -w "$layer0_path")"
fi

# **MSVC's tools first on the PATH** — Git Bash has its own `link` (the
# coreutils one) and it comes first ⇒ ⇒ ⇒ so cargo calls it instead of
# MSVC's ⇒ ⇒ ⇒ and the link fails with "link.exe returned an unexpected
# error" ⇒ ⇒ ⇒.
#
# **This is the same trap the packager and the contract test have** ⇒ ⇒ ⇒
# and the drill found it again on the Windows runner ⇒ ⇒ ⇒ ⇒⇒⇒ **⇒ a trap
# that is only written down is a trap that comes back** ⇒ ⇒ ⇒.
. "$repo/scripts/lib-msvc-path.sh"
msvc_first_on_path
msvc_linker_for "$(rustc -vV | awk '/^host:/{print $2}')"

# --------------------------------------------------------------------------
# **The version** — the one thing all three repositories have to agree on.
#
# The bindings encode the DuckDB version in their own version: `1.20001.0`
# is DuckDB `2.0.1` — the middle number is the DuckDB version in one piece.
# --------------------------------------------------------------------------

decode_duckdb() {
  local encoded="$1" middle
  middle="${encoded#*.}"
  middle="${middle%%.*}"
  printf '%d.%d.%d\n' "$((middle / 10000))" "$(((middle % 10000) / 100))" "$((middle % 100))"
}

# **The version a lock file says** — the `libduckdb-sys` entry.
lock_duckdb_version() {
  local lock="$1"
  awk '
    /^name = "libduckdb-sys"$/ { getline; sub(/^version = "/, ""); sub(/"$/, ""); print; exit }
  ' "$lock"
}

# **The version the layer 0 pins** — the bindings it links against.
pinned_duckdb_version() {
  local manifest="$1"
  sed -nE 's/^duckdb = \{ version = "=([0-9.]+)".*/\1/p' "$manifest" | head -1
}

# --------------------------------------------------------------------------
# **1. The three agree.**
# --------------------------------------------------------------------------

phase_agree() {
  head_of "the three repositories agree"

  local layer0_pin engine_pin dudb_lock sumimi_lock
  layer0_pin="$(pinned_duckdb_version "$repo/crates/duckdbx/Cargo.toml")"
  engine_pin="$(pinned_duckdb_version "$repo/crates/engine/Cargo.toml")"

  if [[ -z "$layer0_pin" ]]; then
    bad "the layer 0 pins a DuckDB version"
    return
  fi
  local version
  version="$(decode_duckdb "$layer0_pin")"
  ok "the layer 0 pins libduckdb-sys $layer0_pin (DuckDB $version)"

  if [[ "$layer0_pin" = "$engine_pin" ]]; then
    ok "the crate that links and the crate that compiles pin the same version"
  else
    bad "the crate that links and the crate that compiles pin the same version ($layer0_pin against $engine_pin)"
  fi

  for pair in "dudb:$dudb_src" "sumimi:$sumimi_src"; do
    local name="${pair%%:*}" dir="${pair#*:}"
    if [[ ! -f "$dir/Cargo.lock" ]]; then
      not_done "$name's lock file is not there ($dir)"
      continue
    fi
    local locked
    locked="$(lock_duckdb_version "$dir/Cargo.lock")"
    if [[ "$locked" = "$layer0_pin" ]]; then
      ok "$name's lock file says the same DuckDB ($locked)"
    else
      bad "$name's lock file says the same DuckDB ($locked against $layer0_pin)"
    fi
  done

  # **The check that says the three agree is itself checked** — a check that
  # cannot fail is not a check.
  #
  # **A lock file that says another DuckDB** ⇒ ⇒ ⇒ the check has to say so
  # ⇒ ⇒ ⇒ and that is the thing to prove here, with a lock file that is
  # doctored on purpose ⇒ ⇒ ⇒.
  if [[ -f "$dudb_src/Cargo.lock" ]]; then
    local doctored="$work/a-lock-file-of-another-duckdb.lock"
    sed 's/^version = "1\.20001\.0"$/version = "1.99999.0"/' "$dudb_src/Cargo.lock" > "$doctored"
    if [[ "$(lock_duckdb_version "$doctored")" = "$layer0_pin" ]]; then
      bad "a lock file of another DuckDB is caught"
    else
      ok "a lock file of another DuckDB is caught"
    fi
  fi

  # **The release** — the packages for that version have to be there, all six
  # of them, or a consumer on one of the platforms has nothing to take.
  #
  # **A network that is not there is not a failure** ⇒ ⇒ ⇒ it is a check that
  # could not be made ⇒ ⇒ ⇒ and it is counted as one ⇒ ⇒ ⇒ (the exit code
  # says what happened: `2` means some of it was not done here) ⇒ ⇒ ⇒ ⇒⇒⇒
  # **⇒ a check that cannot be made must not look like a check that failed**
  # ⇒⇒⇒.
  if [[ "$network" = "0" ]]; then
    not_done "the release for DuckDB $version holds the six targets (no network)"
  else
    local manifest="$work/release-manifest.json" status
    status="$(curl -sSL --http1.1 --retry 3 --retry-all-errors --connect-timeout 30 --max-time 120 \
      -w '%{http_code}' -o "$manifest" \
      "https://github.com/sumimi-dev/duckdbx/releases/download/duckdb-$version/duckdb-$version-manifest.json" 2>/dev/null || echo 000)"
    if [[ "$status" = "200" ]]; then
      local count
      count="$("$python_bin" -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["targets"]))' "$manifest")"
      if [[ "$count" = "6" ]]; then
        ok "the release for DuckDB $version holds the six targets"
      else
        bad "the release for DuckDB $version holds the six targets (it holds $count)"
      fi
    elif [[ "$status" = "404" ]]; then
      bad "the release for DuckDB $version holds the six targets (there is no such release)"
    else
      not_done "the release for DuckDB $version holds the six targets (the network said $status)"
    fi
  fi

  # **The drift** — the layer 0 the consumers' lock files pin, and how far it
  # is behind this one. It is not a failure: a git dependency is pinned to a
  # commit, and the consumers move when they say so.
  for pair in "dudb:$dudb_src" "sumimi:$sumimi_src"; do
    local name="${pair%%:*}" dir="${pair#*:}"
    [[ -f "$dir/Cargo.lock" ]] || continue
    local commit source
    source="$(awk '
      /^name = "duckdbx"$/ { getline; getline; sub(/^source = "/, ""); sub(/"$/, ""); print; exit }
    ' "$dir/Cargo.lock")"
    [[ -n "$source" ]] || continue
    if [[ "$source" == git+* ]]; then
      commit="${source##*#}"
    else
      # **From crates.io** — then the lock file says the version, and the
      # drift is a version number rather than a commit.
      ok "$name takes the layer 0 from crates.io ($source)"
      continue
    fi
    # **The commit has to be here** — a shallow clone does not have it, and
    # GitHub lets a commit be fetched by its own name.
    if ! git -C "$repo" cat-file -e "${commit}^{commit}" 2>/dev/null; then
      git -C "$repo" fetch --quiet --depth 1 origin "$commit" 2>/dev/null || true
    fi
    if git -C "$repo" cat-file -e "${commit}^{commit}" 2>/dev/null; then
      local behind
      behind="$(git -C "$repo" rev-list --count "$commit..HEAD" 2>/dev/null || echo "?")"
      ok "$name pins the layer 0 at ${commit:0:7} ($behind commit(s) behind this one)"
      if [[ "$behind" != "0" && "$behind" != "?" ]]; then
        note "a change in the layer above does not reach $name until it says so: cargo update -p duckdbx"
      fi
    else
      bad "$name pins the layer 0 at ${commit:0:7} (the commit is not here)"
    fi
  done
}

# --------------------------------------------------------------------------
# **2. The circle** — the engine is compiled here, and both consumers link
# it.
# --------------------------------------------------------------------------

# **The release this machine serves** — the packages and the manifest, in the
# shape the tool that takes a package expects.
#
#   <base>/duckdb-<version>-manifest.json
#   <base>/duckdb-<version>-<target>.tar.xz
serve_release() {
  local out="$1" version="$2"
  "$python_bin" - "$out" "$version" <<'PY'
import hashlib, json, os, sys

out, version = sys.argv[1], sys.argv[2]
targets = {}
for name in sorted(os.listdir(out)):
    if not name.endswith(".tar.xz"):
        continue
    path = os.path.join(out, name)
    with open(path, "rb") as fh:
        digest = hashlib.sha256(fh.read()).hexdigest()
    one = name[len(f"duckdb-{version}-"):-len(".tar.xz")]
    record = os.path.join(out, f"checklist-{one}.json")
    checklist = {"done": 0, "of": 7}
    if os.path.isfile(record):
        with open(record) as fh:
            data = json.load(fh)
        checklist = {"done": data.get("done", 0), "of": data.get("of", 7)}
    targets[one] = {
        "asset": name,
        "sha256": digest,
        "size": os.path.getsize(path),
        "checklist": checklist,
        "product_bytes": 0,
        "product_limit": 0,
        "capabilities": {},
        "corpus": {},
    }
print(json.dumps({
    "duckdb_version": version,
    "tag": f"duckdb-{version}",
    "commit": "local",
    "targets": targets,
}, indent=2, sort_keys=True))
PY
}

# **A consumer takes the package, links it, runs it, and is measured.**
#
#   drill_consumer <name> <repository> <feature-flags> <run-command...>
drill_consumer() {
  local name="$1" src="$2" flags="$3"
  shift 3
  local dir="$work/$name"

  # **The repository** — a worktree's `.git` is a file, not a directory, so
  # the check is for the file or the directory.
  if [[ ! -e "$src/.git" || ! -f "$src/Cargo.toml" ]]; then
    not_done "$name is not there ($src)"
    return
  fi

  echo "  --- $name"
  if ! git clone --quiet "$src" "$dir" 2>/dev/null; then
    bad "$name is cloned"
    return
  fi

  # **The layer 0 on this machine** — a patch, so that the consumer links
  # what is here and not what the lock file pinned. This is the shape of an
  # upgrade: the layer above changed, and the consumer has to say so.
  #
  # **Which patch** — the shape of the patch follows where the consumer
  # takes the layer 0 from: a git one, or crates.io.
  #
  # **Without the patch** — the consumer uses its own dependency ⇒ ⇒ ⇒ the
  # published one ⇒ ⇒ ⇒ and that is the other half of the drill: the crate
  # that people will actually depend on ⇒ ⇒ ⇒.
  if [[ "$patch" = "1" ]]; then
    local patch_for="[patch.\"https://github.com/sumimi-dev/duckdbx\"]"
    local source
    source="$(awk '
      /^name = "duckdbx"$/ { getline; getline; sub(/^source = "/, ""); sub(/"$/, ""); print; exit }
    ' "$dir/Cargo.lock" 2>/dev/null || true)"
    if [[ "$source" != git+* ]]; then
      patch_for="[patch.crates-io]"
    fi
    cat >> "$dir/Cargo.toml" <<EOF

# **The drill** — the layer 0 on this machine.
$patch_for
duckdbx = { path = '$layer0_path' }
EOF
  fi

  # **The lock file has to move** — a git dependency is pinned to a commit,
  # and a patch is a change of source ⇒ ⇒ ⇒ so without this the consumer
  # links the old layer 0 and the drill proves nothing.
  if [[ "$patch" = "1" ]]; then
    if (cd "$dir" && cargo update -p duckdbx >"$work/$name-update.log" 2>&1); then
      ok "$name's lock file moved to the layer 0 on this machine"
    else
      bad "$name's lock file moved to the layer 0 on this machine"
      sed -n '1,10p' "$work/$name-update.log"
      return
    fi
  else
    if (cd "$dir" && cargo fetch >"$work/$name-update.log" 2>&1); then
      ok "$name took its own layer 0 (the published one)"
    else
      bad "$name took its own layer 0 (the published one)"
      sed -n '1,10p' "$work/$name-update.log"
      return
    fi
  fi

  # **Take the package** — from this machine, not from GitHub.
  local staged
  staged="$(cd "$dir" && DUCKDBX_RELEASE_BASE="$base" "$fetch" fetch --target "$host" 2>"$work/$name-fetch.log" | tail -1)"
  if [[ -n "$staged" && -d "$staged" ]]; then
    ok "$name took the package from this machine"
  else
    bad "$name took the package from this machine"
    sed -n '1,10p' "$work/$name-fetch.log"
    return
  fi

  # **Link it** — the two environment variables, or the linker says what is
  # missing.
  local build_log="$work/$name-build.log"
  if (cd "$dir" && env DUCKDB_LIB_DIR="$staged" DUCKDB_STATIC=1 \
        cargo build --release $flags --target-dir "$dir/target") >"$build_log" 2>&1; then
    ok "$name links the package"
  else
    bad "$name links the package"
    sed -n '1,20p' "$build_log"
    return
  fi

  # **Run it** — the product, not a probe.
  #
  # **The name on Windows** — the executable is `dudb.exe` there, and the
  # extension is part of the file's name ⇒ ⇒ ⇒ (and a measurement of a file
  # that is not there is **zero bytes**, which is under every limit ⇒ ⇒ ⇒ ⇒⇒⇒
  # **⇒ a check that measures nothing must not pass** ⇒⇒⇒).
  local binary="$dir/target/release/$name"
  if [[ "$host" == *windows* ]]; then
    binary="$binary.exe"
  fi
  if [[ ! -f "$binary" ]]; then
    bad "$name has a binary ($binary)"
    return
  fi
  if (cd "$dir" && "$binary" "$@") >"$work/$name-run.log" 2>&1; then
    ok "$name runs"
    note "$(head -1 "$work/$name-run.log")"
  else
    bad "$name runs"
    sed -n '1,10p' "$work/$name-run.log"
  fi

  # **How big** — the compressed size, which is what the limit is about.
  local limit size
  limit="$(awk -F'\t' -v want="$host" '!/^#/ && $1 == want { print $2 }' "$repo/scripts/size-limits.tsv")"
  size="$(xz -6 -c "$binary" | wc -c | tr -d ' ')"
  if [[ "$size" = "0" ]]; then
    bad "$name is measured (the compressed size is zero — nothing was measured)"
    return
  fi
  if [[ -n "$limit" && "$size" -le "$limit" ]]; then
    ok "$name is $size bytes compressed (the limit is $limit)"
  else
    bad "$name is $size bytes compressed (the limit is ${limit:-none})"
  fi
}

phase_circle() {
  head_of "the circle"

  # **Python writes the manifest and serves the packages** — without it the
  # circle cannot be walked on this machine.
  if [[ -z "$python_bin" ]]; then
    not_done "the circle (there is no python on this machine)"
    return
  fi

  local out="$work/release"
  mkdir -p "$out"

  # **The engine** — compiled here, once, and packaged. This is the slow
  # part: 2m24s on a 16-core Mac, 11.5 to 20.8 minutes on a runner.
  echo "  --- the engine, compiled here"
  local rc=0
  "$repo/scripts/harvest-duckdb.sh" "$out" cc >"$work/harvest.log" 2>&1 || rc=$?
  if [[ "$rc" = "0" || "$rc" = "2" ]]; then
    ok "the engine was compiled and packaged"
    if [[ "$rc" = "2" ]]; then
      note "the checklist was not complete on this machine — the steps that need the target were not done"
    fi
  else
    bad "the engine was compiled and packaged"
    tail -20 "$work/harvest.log"
    return
  fi

  local version
  version="$(decode_duckdb "$(pinned_duckdb_version "$repo/crates/duckdbx/Cargo.toml")")"

  # **The manifest** — what the release would say.
  serve_release "$out" "$version" > "$out/duckdb-$version-manifest.json"

  # **The server** — the packages, served from this machine.
  local port
  port="$("$python_bin" -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
  base="http://127.0.0.1:$port"
  (cd "$out" && exec "$python_bin" -m http.server "$port" --bind 127.0.0.1 >"$work/server.log" 2>&1) &
  server_pid=$!
  # **Give it a moment** — the first request must not arrive before it is
  # listening.
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if curl -fsS --max-time 2 "$base/duckdb-$version-manifest.json" -o /dev/null 2>/dev/null; then
      break
    fi
    sleep 0.3
  done
  trap 'kill "$server_pid" 2>/dev/null; wait "$server_pid" 2>/dev/null; cleanup' EXIT

  # **The tool that takes a package** — built here, not installed.
  if (cd "$repo" && cargo build --release -p duckdbx-cli >"$work/cli-build.log" 2>&1); then
    ok "the tool that takes a package was built"
  else
    bad "the tool that takes a package was built"
    tail -10 "$work/cli-build.log"
    return
  fi
  fetch="$repo/target/release/duckdbx"

  drill_consumer "dudb" "$dudb_src" \
    "--no-default-features --features duckdb-prebuilt" \
    --json sql "SELECT 1 AS one"

  drill_consumer "sumimi" "$sumimi_src" \
    "-p sumimi --bin sumimi --no-default-features --features duckdb-prebuilt,tls" \
    --version
}

# --------------------------------------------------------------------------
# **3. The stops** — the shapes of a consumer, and the guards.
# --------------------------------------------------------------------------

phase_stops() {
  head_of "the stops"

  local package="$work/staged"
  if [[ ! -d "$package" ]]; then
    # **The package** — the one the circle made, or the published one.
    #
    # The circle's package is here when the drill ran both phases; on its own
    # this phase takes the published package, because that is the one a
    # consumer gets.
    mkdir -p "$package"
    local tarball
    tarball="$(ls "$work"/release/duckdb-*.tar.xz 2>/dev/null | head -1)"
    if [[ -n "$tarball" ]]; then
      tar -xJf "$tarball" -C "$package"
    else
      local version
      version="$(decode_duckdb "$(pinned_duckdb_version "$repo/crates/duckdbx/Cargo.toml")")"
      if [[ "$network" = "0" ]]; then
        not_done "the shapes of a consumer (no package and no network)"
        return
      fi
      tarball="$work/published.tar.xz"
      if ! curl -fsSL --http1.1 --retry 3 --retry-all-errors --connect-timeout 30 --max-time 900 \
        "https://github.com/sumimi-dev/duckdbx/releases/download/duckdb-$version/duckdb-$version-$host.tar.xz" \
        -o "$tarball" 2>/dev/null; then
        not_done "the shapes of a consumer (the published package is not there)"
        return
      fi
      tar -xJf "$tarball" -C "$package"
    fi
  fi

  # **The shapes** — the way a consumer may depend on this crate, and what
  # each shape does. The sixth check is the guard against a package of
  # another DuckDB.
  if "$repo/scripts/test-consumer-contract.sh" "$package"; then
    ok "every shape of a consumer behaves the way the README says"
  else
    bad "every shape of a consumer behaves the way the README says"
  fi
}

# --------------------------------------------------------------------------

case "$phase" in
  all)
    phase_agree
    phase_circle
    phase_stops
    ;;
  agree) phase_agree ;;
  circle) phase_circle ;;
  stops) phase_stops ;;
  *)
    echo "unknown phase: $phase" >&2
    usage >&2
    exit 2
    ;;
esac

echo
printf 'the drill: %d ok, %d failed, %d not done on this machine\n' \
  "$passed" "$failed" "$skipped"

if [[ "$failed" -gt 0 ]]; then
  exit 1
fi
if [[ "$skipped" -gt 0 ]]; then
  exit 2
fi
exit 0
