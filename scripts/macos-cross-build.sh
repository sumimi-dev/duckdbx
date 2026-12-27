#!/bin/sh
# Build a macOS binary from a Linux machine.
#
# **Why** — the macOS runners are scarce: one waited thirteen hours for one,
# and a release that waits for that is a release that happens next week.
#
# **What this needs** — a Linux box with zig and cargo-zigbuild, and nothing
# from Apple: zig carries the macOS headers and `libSystem.tbd`, and
# `scripts/macos-frameworks` carries the three framework stubs the binary
# links (they are written by `scripts/macos-frameworks/make-stubs.py` — not
# one byte of Apple's SDK is in this repository).
#
# **What this cannot do** — run what it builds. The result has to be checked
# on a Mac.
#
#     scripts/macos-cross-build.sh <apple target> <build dir> [cargo arguments]
#
# **The build dir** — where the product is built ⇒ ⇒ ⇒ **⇒ ⇒ ⇒ this script
# lives in the repository that owns the tooling** (this one) ⇒ ⇒ ⇒ **⇒ ⇒ ⇒
# not in the one that owns the product** ⇒ ⇒ ⇒ ⇒⇒⇒ **⇒ ⇒ ⇒ so the two are
# told apart** ⇒⇒⇒.
#
# **The cargo arguments** — which product, and with what features ⇒ ⇒ ⇒
# (`--bin dudb`, or `-p sumimi --bin sumimi --no-default-features --features
# duckdb-prebuilt,tls`) ⇒ ⇒ ⇒ ⇒⇒⇒ **⇒ ⇒ ⇒ one script for every consumer**
# ⇒⇒⇒ ⇒⇒⇒ **⇒ ⇒ ⇒ and one copy of the wrappers and the stubs** ⇒⇒⇒.
set -eu

TARGET="${1:?usage: macos-cross-build.sh <apple target> <build dir> [cargo arguments]}"
shift
BUILD="${1:?usage: macos-cross-build.sh <apple target> <build dir> [cargo arguments]}"
shift

# **The tooling's own directory** — the wrappers and the framework stubs are
# here ⇒ ⇒ ⇒ and they are here because this repository is the one that owns
# the engine ⇒⇒⇒.
SCRIPTS="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
STUBS="$SCRIPTS/macos-frameworks"

case "$TARGET" in
  aarch64-apple-darwin | x86_64-apple-darwin) ;;
  *) echo "not an Apple target: $TARGET" >&2; exit 1 ;;
esac

# The linker has to find the frameworks and the Objective-C runtime in our
# stubs (`-F` for the frameworks, `-L` and `-lobjc` for the runtime).
#
# **The build machine's paths are not in the binary** — the panic locations
# carry the source path, and that path is the build machine's home
# directory.
export RUSTFLAGS="${RUSTFLAGS:-} -C link-arg=-F$STUBS -C link-arg=-L$STUBS -C link-arg=-lobjc --remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}/registry=/cargo --remap-path-prefix=$BUILD=/src"

# **The C++ half needs its own** — the compiler writes the source path into
# the assert messages, and that path is the build machine's home directory.
export CFLAGS="${CFLAGS:-} -ffile-prefix-map=$BUILD=."
export CXXFLAGS="${CXXFLAGS:-} -ffile-prefix-map=$BUILD=."

# The linker wrapper: zig's driver splits a `-Wl,` list on commas, and rustc
# hands it `-Wl,-force_load <archive>` and `-Wl,-dead_strip`.
TRIPLE="$(echo "$TARGET" | tr '[:lower:]-' '[:upper:]_')"

# **Only this target's linker** — the wrapper refuses to guess when two
# architectures are set up at once.
OTHER=""
case "$TARGET" in
  aarch64-apple-darwin) OTHER=X86_64_APPLE_DARWIN ;;
  x86_64-apple-darwin) OTHER=AARCH64_APPLE_DARWIN ;;
esac
UNSET=""
[ -n "$OTHER" ] && UNSET="-u CARGO_TARGET_${OTHER}_LINKER"

# The compilers: the `cc` crate passes the target the way Apple's clang wants
# it (`--target=arm64-apple-macosx`) and zig does not parse that. Both
# spellings of the variable are set, because `cargo-zigbuild` sets one of them
# itself and the `cc` crate looks those up before `CC_TARGET` — and `sh` will
# not export a name with a dash in it, so `env` carries them.
DASHED="$(echo "$TARGET" | tr '[:upper:]' '[:lower:]')"
UNDERSCORED="$(echo "$DASHED" | tr '-' '_')"

cd "$BUILD"
exec env $UNSET \
  "CC_${DASHED}=$SCRIPTS/zig-macos-cc.py" \
  "CC_${UNDERSCORED}=$SCRIPTS/zig-macos-cc.py" \
  "CXX_${DASHED}=$SCRIPTS/zig-macos-cxx.py" \
  "CXX_${UNDERSCORED}=$SCRIPTS/zig-macos-cxx.py" \
  "CC_TARGET=$SCRIPTS/zig-macos-cc.py" \
  "CXX_TARGET=$SCRIPTS/zig-macos-cxx.py" \
  "CARGO_TARGET_${TRIPLE}_LINKER=$SCRIPTS/zig-macos-linker.py" \
  "ZIG_LINK_TARGET=$TARGET" \
  cargo zigbuild --release --target "$TARGET" "$@"
