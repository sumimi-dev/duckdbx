#!/usr/bin/env bash
# **The MSVC tools in a PATH** — the directory that has both `link.exe` and
# `lib.exe`, or nothing.
#
# It is a library of its own so that it can be **tested**: the Windows legs
# of the packaging are the ones this machine cannot run, and a function that
# cannot be run here is a function that is not tested.
#
# **The PATH on Windows is not a POSIX path.** The entries are separated by
# `;` (a `:` is a drive letter's colon, and splitting on it cuts
# `C:\Program Files\...` into pieces), they are written with backslashes,
# and they have spaces in them ⇒ ⇒ ⇒ so the list is split on both
# separators ⇒ ⇒ ⇒ the backslashes become slashes ⇒ ⇒ ⇒ (the shell has to
# be able to stat the file) ⇒ ⇒ ⇒ and the entries are read one by one ⇒
# ⇒ ⇒ (a `for` over `$(...)` cuts "Program Files" in half) ⇒ ⇒ ⇒.
#
# **The first match wins** — the runner puts the tools it set up on the
# PATH, and that is where the build's own `cl.exe` came from.

msvc_dir_in_path() {
  local path_value="$1"
  local entry
  while IFS= read -r entry; do
    [[ -z "$entry" ]] && continue
    entry="${entry//\\//}"
    if [[ -f "$entry/link.exe" && -f "$entry/lib.exe" ]]; then
      printf '%s\n' "$entry"
      return 0
    fi
  done < <(printf '%s' "$path_value" | tr ':;' '\n')
  return 1
}

# **MSVC's tools first on the PATH.** Git Bash has its own `link` (the
# coreutils one) and it comes first ⇒ ⇒ ⇒ so anything that links a Rust
# binary with cargo calls it instead of MSVC's ⇒ ⇒ ⇒ ("extra operand")
# ⇒ ⇒ ⇒. Putting the tools that the build used first is the way around it.
msvc_first_on_path() {
  local msvc
  msvc="$(msvc_dir_in_path "$PATH")" || return 0
  [[ -n "$msvc" ]] || return 0
  case ":$PATH:" in
    *":$msvc:"*) return 0 ;;
  esac
  PATH="$msvc:$PATH"
  export PATH
}

# **The linker for a target** — cargo asks for "link.exe" by name, and Git
# Bash's own `link` (the coreutils one) comes first on the PATH ⇒ ⇒ ⇒ so
# the linker is told where MSVC's is ⇒ ⇒ ⇒ (this is what the packager
# does for the packages themselves).
msvc_linker_for() {
  local want_target="$1"
  local msvc triple
  msvc="$(msvc_dir_in_path "$PATH")" || return 0
  [[ -n "$msvc" ]] || return 0
  triple="$(echo "$want_target" | tr '[:lower:]-' '[:upper:]_')"
  export "CARGO_TARGET_${triple}_LINKER=$msvc/link.exe"
}
