#!/usr/bin/env bash
# **Building for another platform** — the wrappers, the linker, and the
# framework stubs.
#
# The Apple targets are cross-built on a Linux machine: zig carries the macOS
# headers, `libSystem.tbd` and its own libc++, and the wrappers in
# `scripts/` are what make the `cc` crate and the linker speak to it.
#
# **A program that links a package needs the framework stubs too** — the
# package's `link.txt` says `framework:...` for the ones the engine needs
# (the certificates, the proxy settings), and Apple's linker has to be told
# where our stubs are.
#
#   cross_setup_for <target> <repo>
#
# **It sets the variables in the caller's shell** — a command substitution
# would take the exports with it, and the linker would not be told ⇒ ⇒ ⇒
# (and then the machine's own `cc` links the package ⇒ ⇒ ⇒ and the Apple
# archive is not one it reads ⇒ ⇒ ⇒).
cross_setup_for() {
  local want_target="$1"
  local repo="$2"
  local dashed underscored triple
  dashed="$(echo "$want_target" | tr '[:upper:]' '[:lower:]')"
  underscored="$(echo "$dashed" | tr '-' '_')"
  triple="$(echo "$want_target" | tr '[:lower:]-' '[:upper:]_')"

  export "CC_${underscored}=$repo/scripts/zig-macos-cc.py"
  export "CXX_${underscored}=$repo/scripts/zig-macos-cxx.py"
  export "CC_TARGET=$repo/scripts/zig-macos-cc.py"
  export "CXX_TARGET=$repo/scripts/zig-macos-cxx.py"
  export "CARGO_TARGET_${triple}_LINKER=$repo/scripts/zig-macos-linker.py"
  export "ZIG_LINK_TARGET=$want_target"

  # **The framework stubs** — the linker has to find them, and the
  # Objective-C runtime with them.
  local stubs="$repo/scripts/macos-frameworks"
  export RUSTFLAGS="${RUSTFLAGS:-} -C link-arg=-F$stubs -C link-arg=-L$stubs -C link-arg=-lobjc"

  # **The name with a dash in it** — bash cannot export that, so `env`
  # carries it. (The `cc` crate looks those up before `CC_TARGET`.)
  CROSS_DASHED_ENV="CC_${dashed}=$repo/scripts/zig-macos-cc.py CXX_${dashed}=$repo/scripts/zig-macos-cxx.py"
}
