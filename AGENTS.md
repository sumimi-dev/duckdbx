# Working on duckdbx

**The rules of this repository.** They are the ones that were paid for.

## What this repository is

The layer **below** DuckDB's users: the engine, compiled once per target,
checked, and published. `dudb` and `sumimi` sit on top of it; so does
anybody else who builds on DuckDB.

**A package is a promise.** Somebody's program links these bytes. When it
does not work, it is not their bug.

## The seven steps

Every package is checked before it is published:

1. the files are all there
2. a C probe **links**
3. a C probe **runs**
4. a Rust probe **links**
5. a Rust probe **runs**, with the network taken away
6. the archive is in the format the platform's linker reads
7. **the product that links this package is small enough**

**Step 7 is the one that matters.** The probe is the product's side: a small
program plus the engine. Its compressed size is the **floor** of what a
product that links this package will be. The limit is in
`scripts/size-limits.tsv` — **Windows 25 MB, the rest 20 MB** — and
**over the line is a build failure**, not a note.

**The probe is built in release.** A debug program is not what a product
ships, and the difference is not cosmetic: MSVC folds identical code
(`/OPT:ICF`) in a release link, and with the prebuilt DuckDB two functions
end up at one address and the process dies in `DBConfig`'s constructor. **A
debug probe never sees that crash** ⇒ ⇒ ⇒ so the probe is built the way a
product is built ⇒ ⇒ ⇒ and it is the product's crash that the checklist
catches.

**Skipped is not passed.** A machine that cannot run the target's binaries
does 1, 2, 4, 6 and 7; 3 and 5 are done on a machine of the target. The summary
says how many of the seven were done.

## The rule

> **编译的产物就地测试，达不到要求，就是失败。**

The engine is compiled, and **immediately** a product is compiled with it, and
**that product is measured**. Not the package — the product.

**A number that is only written down is a to-do, and a to-do is not a gate.**
Every size that has ever been written down instead of gated has come back as
a problem: the Windows engine was 68 MB before anyone asked what a product
made of it would weigh.

**And the ladder**: duckdbx fails ⇒ dudb is not next ⇒ sumimi is not next.

**The exit code says what happened**: `0` all of them passed, `1` one failed,
`2` some of them were not done on this machine. A step that is skipped must
never be written down as a step that passed — that is how a green Apple job
became a package nobody had checked.

## The link order

The package holds two archives: the engine, and the registration of the
statically linked extensions (nothing references it, so it goes in whole).
**The registration needs the engine** ⇒ ⇒ ⇒ and archives are
order-sensitive ⇒ ⇒ ⇒ so the engine has to be on the link line first.

⇒ **The `duckdbx` crate depends on the bindings.** With the two crates as
siblings, cargo decides the order by its own rules and it is not the same
order every time — the link failed on five of six CI targets and worked on
the sixth ⇒ ⇒ ⇒. As a dependency, the order is the dependency's order ⇒
⇒ ⇒ and the engine is always first ⇒ ⇒ ⇒.

⇒ **It fixes the version as well**: the bindings are pinned to one DuckDB
version, so cargo cannot resolve to a different one than the package has.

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

## The upgrade

**This repository is the layer the upgrade starts in** ⇒ ⇒ ⇒ it is the one
that compiles the engine and publishes it ⇒ ⇒ ⇒ and the two consumers move
after it ⇒ ⇒ ⇒.

| # | what | why |
|---|---|---|
| 1 | **the DuckDB version in two places** — `crates/duckdbx/Cargo.toml` (the crate that links) and `crates/engine/Cargo.toml` (the crate that compiles) | they have to be the same ⇒ ⇒ ⇒ and the build script checks the package against the lock file's version |
| 2 | **compile once per target and publish** — the tag is the DuckDB version (`duckdb-2.0.1`) | the consumers find the package by that tag ⇒ ⇒ ⇒ and a release with half the targets is a release nobody can use |
| 3 | **the consumers update their dependency** — `cargo update -p duckdbx` | **a git dependency is pinned to a commit ⇒ ⇒ ⇒ so a new version here does not arrive there until they say so** |
| 4 | **the consumers fetch again** — `duckdbx fetch` | the package on the disk is one DuckDB version and the bindings are another ⇒ ⇒ ⇒ and the build stops with the message that says what to do |
| 5 | **the six products are measured** | the limit is on the compressed product ⇒ ⇒ ⇒ 20 MB (Windows 25 MB) ⇒ ⇒ ⇒ |

**The drill walks all five on one machine** ⇒ ⇒ ⇒
`scripts/test-upgrade-drill.sh` ⇒ ⇒ ⇒ — it compiles the engine, packages it,
**serves it from that machine** (`DUCKDBX_RELEASE_BASE` is the door the tool
that takes a package knocks on) ⇒ ⇒ ⇒ takes it in `dudb` and in `sumimi`
⇒ ⇒ ⇒ links it, runs it, and measures it ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ ⇒.

⇒ ⇒ ⇒ **and the guard** ⇒ ⇒ ⇒ a package that is not the DuckDB the lock file
says **stops the build** ⇒ ⇒ ⇒ — that is the check that catches a forgotten
`duckdbx fetch` ⇒ ⇒ ⇒.

⇒ ⇒ ⇒ **the ladder** ⇒ ⇒ ⇒ this repository is green ⇒ ⇒ ⇒ `dudb` moves
⇒ ⇒ ⇒ `sumimi` moves ⇒ ⇒ ⇒.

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

## The tests

| | what it proves |
|---|---|
| `scripts/test-link-plan.sh` | the link plan is complete and has no duplicate |
| `scripts/test-msvc-path.sh` | the MSVC tools are found in a PATH |
| `scripts/test-size-limits.sh` | every target has a size limit |
| `scripts/test-fetch.sh` | the tool takes a package and checks it |
| `scripts/test-end-to-end.sh` | **a downstream program, from the package to the query** |
| `scripts/test-corpus.sh` | **the engine reads the real data** — the corpus (8 sites, 7,344,377 rows, the sumimi schema v20) and its manifest: the engine's numbers and the manifest's numbers have to be the same numbers |
| `scripts/test-consumer-contract.sh` | **the shapes a consumer can have** — the recommended shape links (and so does its example), the two-crate shape fails in the way the README says, the two environment variables are the ones the rules name, and a package of another DuckDB stops the build |
| `scripts/test-upgrade-drill.sh` | **the whole circle on one machine** — the three repositories agree, the engine is compiled here and served from here, `dudb` and `sumimi` take it, link it, run it, and are measured |
| `scripts/test-extension-load.sh` | **the package can load an extension** — the ability to open a shared library and call into it, which is in the engine and the registration turns on |
| `scripts/test-features.sh` | **the crate's features** — what it passes through to the bindings, and that it does not pass through when it is not asked to |
| `scripts/test-capabilities.sh` | **the engine's surface** — 159 capabilities, each with the answer the engine gave when the answers were written |

**The end-to-end test is the one that matters.** Everything else tests a
piece; that one walks the whole road a downstream program walks — fetch →
link → run → read a Parquet file and a JSON file — and it also checks that
**a package with the wrong version stops the build**.

**The capability test is the one that says the engine in the package is the
engine it claims to be.** The size of a package says nothing about that; the
answers do. The answers were written by the engine itself (the one built from
source, in the same DuckDB version) ⇒ ⇒ ⇒ so a package that is broken, or
is not the DuckDB it claims to be, answers something else ⇒ ⇒ ⇒.

⇒ **Not every answer is a contract.** The *count* of the installed
extensions is a property of the build (the cross build could not compile the
ones that need a C++ library — the x86_64 Apple package knows 4, the arm64
one 8) ⇒ ⇒ ⇒ and the contract is the three that are loaded.

**The corpus test is the one that says the engine is real.** Everything else
can be true of an engine that reads toy data. The corpus is a real umami
snapshot — 8 sites, 7,344,377 rows, 162 MB, the sumimi schema v20 — and its
manifest says how many rows every file has ⇒ ⇒ ⇒ so the test is an account:
the engine's numbers and the manifest's numbers have to be the same numbers.

**The corpus is a secret to fetch**: the ciphertext is on a public release
(`sumimi-gotest`, tag `corpus-v1`), the key is in the private `testdata`
repository and comes in as `SUMIMI_CORPUS_KEY` ⇒ ⇒ ⇒ **without it the job
fails** ⇒ ⇒ ⇒ a corpus check that quietly does not happen is not a check.

**It found a real thing the first time it ran**: a consumer that depends on
the `duckdbx` crate and never *mentions* it gets a link error with missing
symbols from the engine. The instructions travel with the rlib, and a library
that is not linked carries nothing. ⇒ **The README says it, and the test
pins it.**

**The gap this repository still has.** The end-to-end test's consumer is one
program that depends on this crate. Two shapes of a real consumer are not
covered:

- **the consumer depends on the bindings crate** (`duckdb` from crates.io)
  and not on this one ⇒ ⇒ ⇒ the engine is found (the bindings crate links
  it) and the C++ runtime is not named (only this crate names it) ⇒ ⇒ ⇒ the
  link fails with missing `std::__1::…` symbols ⇒ ⇒ ⇒
- **the consumer's example** — an example that uses DuckDB and not the
  package's library does not link this crate ⇒ ⇒ ⇒ the same failure ⇒ ⇒ ⇒

⇒ **the README says how to avoid both** (depend on this crate *as* the
bindings, so that using DuckDB and linking the engine are one act) ⇒ ⇒ ⇒
⇒ **a test that pins those two shapes does not exist yet** ⇒ ⇒ ⇒
⇒ **it was found downstream**: `sumimi` has 85 examples, 28 of which use the
bindings crate directly, and those 28 did not link (mneme#450) ⇒ ⇒ ⇒

## Before you push

- The link plan's test passes (`./scripts/test-link-plan.sh`).
- The size limits' test passes (`./scripts/test-size-limits.sh`).
- The MSVC tools are found in a PATH (`./scripts/test-msvc-path.sh`).
- The tool takes a package (`./scripts/test-fetch.sh`).
- A downstream program can use a package (`./scripts/test-end-to-end.sh <package> <target>`).
- Every shape of a consumer behaves as documented
  (`./scripts/test-consumer-contract.sh <package-dir>`).
- The package can load an extension
  (`./scripts/test-extension-load.sh <package-dir>`).
- The features are what the manifest says
  (`./scripts/test-features.sh <package-dir>`).
- The three repositories still agree, and the circle works
  (`./scripts/test-upgrade-drill.sh`) — **it compiles the engine, so it is
  slow** ⇒ ⇒ ⇒ and it is the drill that says an upgrade is whole.
- The crates build and their tests pass (`cargo test --workspace`).
- The scripts parse (`bash -n scripts/*.sh`).
- A change to the format is a change to `docs/package-format.md` in the same
  commit: the format is a contract with people who are not in this
  repository.
