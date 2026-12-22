#!/usr/bin/env bash
# **Can this machine run the target's program?** — and how.
#
# The packages for the Apple targets are cross-built on a Linux machine (the
# macOS runners are scarce), so a test that *runs* the program has to know
# that it cannot ⇒ ⇒ ⇒ and say so ⇒ ⇒ ⇒ rather than fail for the wrong
# reason ⇒ ⇒ ⇒.

# **The machine** — its target triple, the way the targets are named.
#
# **The triple, not "linux-x86_64"**: the targets are
# `x86_64-unknown-linux-gnu`, and a name that is not the triple never
# equals one ⇒ ⇒ ⇒ and the "run" step would be skipped everywhere ⇒ ⇒ ⇒
# and the job would be green without having run anything ⇒ ⇒ ⇒.
host_identity() {
  rustc -vV 2>/dev/null | awk '/^host:/{print $2}'
}

# **The runner for a target** — the command that runs a program built for
# it, or nothing when this machine cannot run it.
runner_for() {
  local want_target="$1"
  local host
  host="$(host_identity)"
  if [[ "$want_target" == "$host" ]]; then
    echo ""
    return 0
  fi
  # **The other architecture of this platform** — Rosetta runs it.
  if [[ "$host" == *apple-darwin && "$want_target" == *apple-darwin ]]; then
    case "$want_target" in
      x86_64-apple-darwin) echo "arch -x86_64" ;;
      aarch64-apple-darwin) echo "arch -arm64" ;;
    esac
    return 0
  fi
  return 1
}
