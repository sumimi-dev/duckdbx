#!/usr/bin/env bash
# **Can this machine run the target's program?** — and how.
#
# The packages for the Apple targets are cross-built on a Linux machine (the
# macOS runners are scarce), so a test that *runs* the program has to know
# that it cannot ⇒ ⇒ ⇒ and say so ⇒ ⇒ ⇒ rather than fail for the wrong
# reason ⇒ ⇒ ⇒.

# **The machine** — its platform and its architecture, the way the link plan
# writes them down.
host_identity() {
  local os arch
  case "$(uname -s)" in
    Darwin) os="macos" ;;
    Linux) os="linux" ;;
    MINGW*|MSYS*|CYGWIN*) os="windows" ;;
    *) os="unknown" ;;
  esac
  case "$(uname -m)" in
    arm64|aarch64) arch="aarch64" ;;
    x86_64|amd64) arch="x86_64" ;;
    *) arch="$(uname -m)" ;;
  esac
  echo "$os-$arch"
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
  if [[ "$host" == macos-* && "$want_target" == *apple-darwin ]]; then
    case "$want_target" in
      x86_64-apple-darwin) echo "arch -x86_64" ;;
      aarch64-apple-darwin) echo "arch -arm64" ;;
    esac
    return 0
  fi
  return 1
}
