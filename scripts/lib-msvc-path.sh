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
