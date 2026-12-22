# Working on duckdbx

**The rules of this repository.** They are the ones that were paid for.

## What this repository is

The layer **below** DuckDB's users: the engine, compiled once per target,
checked, and published. `dudb` and `sumimi` sit on top of it; so does
anybody else who builds on DuckDB.

**A package is a promise.** Somebody's program links these bytes. When it
does not work, it is not their bug.

## The six steps

Every package is checked before it is published:

1. the files are all there
2. a C probe **links**
3. a C probe **runs**
4. a Rust probe **links**
5. a Rust probe **runs**, with the network taken away
6. the archive is in the format the platform's linker reads

**Skipped is not passed.** A machine that cannot run the target's binaries
does 1, 2, 4 and 6; 3 and 5 are done on a machine of the target. The summary
says how many of the six were done.

**The exit code says what happened**: `0` all of them passed, `1` one failed,
`2` some of them were not done on this machine. A step that is skipped must
never be written down as a step that passed — that is how a green Apple job
became a package nobody had checked.

## The link plan

`scripts/link-plan.tsv` says which linker a **target** needs on a **host**:

```
<target>	<host>	<compiler>	<flags>	<archive>
```

- A combination that is not in the table is an **error**. Never fall back to
  the host's own compiler: that is how a macOS package ended up being linked
  with gcc (`cc: error: unrecognized command-line option '-framework'`).
- The Apple targets on a Linux host are built with **zig** — it carries the
  macOS headers, `libSystem.tbd` and its own libc++.
- The archive has to be in the format the *target's* linker reads: GNU's
  archiver writes a format Apple's linker refuses, and Apple's writes one
  GNU's refuses.
- `scripts/test-link-plan.sh` is the test of the table. It is fast and it
  needs no build — keep it that way.

## The release

- **All six targets or none.** A release with half the targets is a release
  nobody can use, and the consumer cannot tell which build an asset is from.
- **The manifest** is written from the bytes that were uploaded, so the hash
  and the asset cannot drift apart.
- **An asset the manifest does not name is removed.** It is an asset nobody
  can account for.
- The release is a **draft until it is filled**: the upload is not atomic,
  and a half-written release is a broken one.

## The crates

- `crates/duckdbx` — the link instructions. They live in a **build script**,
  because cargo hands a build script's `rustc-link-lib` to the package's
  library target only; as a dependency the instructions travel with the rlib
  and reach every target that links it.
- `crates/duckdbx-cli` — the tool that takes a package. It must not depend
  on the `duckdb` crate: the tool has to install and run without a DuckDB on
  the machine.
- `crates/engine` — the build of the DuckDB that is packaged. It is **not a
  default member** of the workspace: building it compiles DuckDB, and the
  checks that do not need a package must not pay for it.

## Before you push

- The link plan's test passes (`./scripts/test-link-plan.sh`).
- The crates build and their tests pass (`cargo test --workspace`).
- The scripts parse (`bash -n scripts/*.sh`).
- A change to the format is a change to `docs/package-format.md` in the same
  commit: the format is a contract with people who are not in this
  repository.
