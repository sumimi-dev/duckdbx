# duckdbx

**The DuckDB that is compiled once and published — for anybody who builds on
top of DuckDB.**

DuckDB is the engine. Compiling it is 91% to 95% of a build (measured: 11.5 to
20.8 minutes per target in a release CI, 2m24s on a 16-core Mac). This
repository compiles it **once per target**, checks the result, and publishes it
— so that a program links the engine in seconds.

The package holds DuckDB 2.0.1 with the **parquet** and **json** extensions
compiled in.

## Use it

### 1. Take the package

```sh
cargo install duckdbx-cli
export DUCKDB_LIB_DIR="$(duckdbx fetch --target x86_64-unknown-linux-gnu)"
# **And this one.** The bindings crate asks for a *dynamic* DuckDB unless it
# is told to ask for the static one — and a dynamic one is not in the
# package. Without it: `ld: library 'duckdb' not found`.
export DUCKDB_STATIC=1
```

The DuckDB version comes from **your** `Cargo.lock`, so the package and your
bindings cannot drift apart. The bytes that arrive are checked against the
hash the release says they have; a package that does not match is not taken.

**The tool takes the *release*; the *prerelease* is one flag away.**
`duckdbx fetch --prerelease` takes the build the main branch made instead
— which is what a downstream wants when it wants to know what the upstream
is *now* rather than what it published last time.

### 2. Say to link it

```toml
[dependencies]
# **The recommended shape** — the crate that carries the link instructions
# *is* the bindings, under the name your code already uses.
duckdb = { package = "duckdbx", version = "0.1", features = ["prebuilt"] }
```

**Your code does not change**: `use duckdb::Connection;` is still the line to
write, because this crate re-exports the bindings at its root.

**The crate is on crates.io** — `duckdbx 0.1.0`, published from the tag
`crate-v0.1.0` — and the dependency above is the whole of it. The **tool** is
there too, as `duckdbx-cli` (the same tag publishes both). A **git**
dependency is pinned to a commit, so the lock file says a SHA and a new
version does not arrive until somebody says so; **a version dependency says
how far behind it is** ⇒ ⇒ ⇒ and that is the difference that matters when
the DuckDB version moves.

**Why this shape.** The link instructions travel with this crate's rlib. A
target that mentions DuckDB through it links it — so the whole archive, the
C++ runtime and the order all arrive with it. The features of the bindings
are passed through: `bundled` (compile the amalgamation here instead of
linking the published one), `parquet`, `chrono`, `uuid`.

**The other shape — two crates side by side:**

```toml
[dependencies]
# **Without `bundled`** — that feature is what compiles the amalgamation.
duckdb = { version = "1", default-features = false }
# **The link instructions** for the package.
duckdbx = { version = "0.1", features = ["prebuilt"] }
```

**The `duckdbx` crate depends on the bindings**, and that is not decoration:
the package holds two archives — the engine and the registration of the
statically linked extensions — and the registration needs the engine ⇒ ⇒ ⇒
archives are order-sensitive ⇒ ⇒ ⇒ so the engine has to be on the link line
first ⇒ ⇒ ⇒. As two siblings, cargo decides the order by its own rules and
it is not the same order every time (the link failed on five of six CI
targets and worked on the sixth) ⇒ ⇒ ⇒. As a dependency, the order is the
dependency's order ⇒ ⇒ ⇒ and the engine is always first ⇒ ⇒ ⇒.

**It fixes the version too**: the bindings are pinned to one DuckDB version,
and the package has to be that version ⇒ ⇒ ⇒ so cargo cannot resolve to a
different one ⇒ ⇒ ⇒.

### 3. Build

```sh
cargo build --release
```

That is the whole thing. The bindings crate links the library that is already
on the machine: it reads `DUCKDB_LIB_DIR`, it reads `DUCKDB_STATIC`, and it
says `-lduckdb_static`. The `duckdbx` crate adds what that crate cannot
say:

- **The whole archive** — the registration of the statically linked
  extensions lives inside the library and nothing references it, so the
  linker has to be told to keep it.
- **The C++ runtime** — `cc` adds it when it compiles the C++ sources; a
  library that was compiled elsewhere needs it named.
- **The order** — which decides when the static initializers run.
- **The version, the extensions and a stamp** — so that a program can ask
  what it actually linked.

### The rules

- **`DUCKDB_LIB_DIR` has to be set before `cargo` starts.** The bindings
  crate reads it in its own build script, and a build script cannot set an
  environment variable for another crate's build script — that is a rule of
  cargo, not of this project. So the fetch comes first, the build second.
- **`DUCKDB_STATIC=1` has to be set too.** The same crate reads it, and
  without it that crate asks the linker for a *dynamic* DuckDB
  (`-lduckdb`) — which is not in the package. The link fails with
  `ld: library 'duckdb' not found`.
- **The crate has to be _used_.** The link instructions travel with its rlib,
  and **a library that is not linked carries nothing** — a program that
  depends on `duckdbx` and never mentions it gets a link error with missing
  symbols from the engine. One line is enough:

  ```rust
  // The version of the engine that is really linked.
  println!("{}", duckdbx::version());
  ```

  With the recommended shape (this crate *is* the bindings) that line is not
  needed: `use duckdb::Connection;` links this crate already.

  This is not a style rule: it is how the instructions reach the binary.
- **After `cargo update`, fetch again.** The package is the DuckDB of one
  version and the bindings are for one version. The `duckdbx` crate checks
  the two against each other and stops the build when they differ.

## The shapes of a consumer

A cargo package has more than one kind of build target, and **they do not
get the link instructions the same way**:

| target | what it is | does it link the package's library? |
|---|---|---|
| the library (`src/lib.rs`) | the crate other packages use | — it is the one |
| an **example** (`examples/*.rs`) | its own crate with its own `main`; `cargo run --example <name>` | **only if the example mentions it** |
| an **integration test** (`tests/*.rs`) | its own crate; `cargo test` | **always** — cargo links the library into it |

⇒ ⇒ ⇒ **⇒ the rule, measured: a target gets the link instructions of a
crate when it actually *uses* that crate** ⇒ ⇒ ⇒
⇒ ⇒ ⇒ **⇒ a library that sits on the link line unused carries nothing** ⇒ ⇒ ⇒

⇒ ⇒ ⇒ **⇒ so with the two-crate shape, an example that says only
`use duckdb::…` links the bindings but not `duckdbx`** ⇒ ⇒ ⇒
⇒ ⇒ ⇒ **⇒ and the link fails with the symbols of the C++ runtime missing**
⇒ ⇒ ⇒

⇒ ⇒ ⇒ **⇒ the recommended shape does not have this gap: the crate that
carries the instructions *is* the bindings, so every target that uses DuckDB
links it** ⇒ ⇒ ⇒

⇒ ⇒ ⇒ **⇒ and the same is true for a build script's own instructions: they
reach the library of their package, not its examples and its tests**
(`cargo:rustc-link-lib` — while `cargo:rustc-link-search` and
`cargo:rustc-link-arg` reach every target of the package) ⇒ ⇒ ⇒

## When the link fails

| the error | what it means | what to do |
|---|---|---|
| `ld: library 'duckdb' not found` | the bindings crate asked for a **dynamic** DuckDB | set `DUCKDB_STATIC=1` |
| `Undefined symbols … "std::__1::…" ` (macOS) · `undefined symbol: operator new` (Linux, Windows) | the **C++ runtime** is not named — the target does not link `duckdbx` | use the recommended shape, or mention `duckdbx` in that target (`use duckdbx as _;`) |
| `ld: symbol(s) not found … vtable for duckdb::…` | same thing, from the engine's own C++ side | the same |
| `error: the two DuckDB builds are exclusive` | `bundled` and `prebuilt` are on at once | turn one of them off |

⇒ ⇒ ⇒ **⇒ the first two are the two halves of one mistake: the engine was
found, and the runtime that goes with it was not named** ⇒ ⇒ ⇒

## Upgrading the DuckDB

**This repository is the layer an upgrade starts in** — it compiles the engine
and publishes it; `dudb` and `sumimi` link it.

| # | what | why |
|---|---|---|
| 1 | **the version in two places** — `crates/duckdbx/Cargo.toml` (the crate that links) and `crates/engine/Cargo.toml` (the crate that compiles) | they have to be the same DuckDB, and the build script checks the package against the lock file's version |
| 2 | **compile once per target and publish** — the tag is the DuckDB version (`duckdb-2.0.1`) | a release with half the targets is a release nobody can use |
| 3 | **the consumers update their dependency** — `cargo update -p duckdbx` | a git dependency is pinned to a commit, so a new version here does not arrive there until they say so |
| 4 | **the consumers fetch again** — `duckdbx fetch` | the package on the disk is one DuckDB version and the bindings are another, and the build stops with the message that says what to do |
| 5 | **the six products are measured** | the limit is on the compressed product: 20 MB (Windows 25 MB) |

**The drill walks all five on one machine**, without publishing anything:
`scripts/test-upgrade-drill.sh`. It compiles the engine, packages it, serves
it **from that machine**, takes it in `dudb` and in `sumimi`, links it, runs
it, and measures it — and it checks the guard: a package that is not the
DuckDB the lock file says stops the build.

```sh
scripts/test-upgrade-drill.sh                  # all three phases
scripts/test-upgrade-drill.sh --phase agree    # the fast one: the three agree
```

**It runs on both runners too** (`.github/workflows/drill.yml`: `ubuntu-latest`
and `windows-latest`, and once a day) — because a drill that only ever ran on
one platform is a drill that has not met one platform.

**Measured, 2026-12-25**: the drill on this Mac, on a Linux runner and on a
Windows runner — and it found five things on the way (the `link.exe` that
Git Bash puts in front of MSVC's, a size measurement that came out as zero
bytes and passed anyway, a relative path that the build script resolved
against its own directory, a Windows job that died copying the library with
no message at all, and an anonymous client that GitHub's rate limit turned
into a "the manifest is not there"). ⇒ **⇒ a test that cannot fail is not a
test, and a drill that only runs on one platform has not met the others.**

## The tests

The repository's tests are the reason a downstream program can use this:

| | what it proves |
|---|---|
| `scripts/test-link-plan.sh` | every target has a linker on every host, and an unknown one is an error |
| `scripts/test-msvc-path.sh` | the MSVC tools are found in a PATH — a Windows list is not a POSIX list |
| `scripts/test-size-limits.sh` | every target has a size limit, and the limits are numbers |
| `scripts/test-fetch.sh` | the tool takes a package, checks it against the manifest, and unpacks it where it says |
| `scripts/test-end-to-end.sh` | **a downstream program, from the package to the query**: fetch → link → run → read a Parquet file and a JSON file — and that a package with the wrong version stops the build |
| `scripts/test-corpus.sh` | **the engine reads the real data** — the corpus (a real umami snapshot: 8 sites, 7,344,377 rows, the sumimi schema v20) accounted against its manifest |
| `scripts/test-consumer-contract.sh` | **the shapes a consumer can have** — the recommended shape links (and so does its example), the two-crate shape fails in the way this README says, the two environment variables are the ones the rules name, and a package that is not the DuckDB the lock file says stops the build |
| `scripts/test-upgrade-drill.sh` | **the whole circle on one machine** — the three repositories agree, the engine is compiled here and served from here, `dudb` and `sumimi` take it, link it, run it, and are measured |
| `scripts/test-extension-load.sh` | **the package can load an extension** — the official one is fetched and loaded from the disk, with the network taken away |
| `scripts/test-features.sh` | **the crate's features** — `chrono` and `uuid` come through to the bindings, and the same program does not compile without them |
| `scripts/test-capabilities.sh` | **the engine's surface** — 159 capabilities (the types, the functions, the joins, the windows, the CTEs, the transactions, the indexes, the macros, the files, the extensions, the errors), each with the answer the engine itself gave |
| the seven steps | the package is whole, it links (C and Rust), it runs, its archive is in the platform's format, and **the product that links it is small enough** |

**The end-to-end test is the one that says "a downstream program really can
use this".** It runs on every target the packages are built for.

**The capability test is the one that says the engine in the package is the
engine it claims to be**: 159 queries — the types, the functions, the joins,
the windows, the CTEs, the transactions, the indexes, the macros, the files
(Parquet, JSON, CSV), the extensions that are inside the library, and the
errors — and every answer has to be the answer the engine gave when the
answers were written (by the engine itself, built from source, in the same
DuckDB version).

**The drill is the one that says an upgrade works** — not that a package
links, but that the whole circle does: the engine compiled here, served from
here, taken by both consumers, linked, run, and measured. It runs on this
machine and on both runners, because each platform has its own way of
breaking.

## The targets

| target | built on |
|---|---|
| `x86_64-unknown-linux-gnu` | `ubuntu-latest` |
| `aarch64-unknown-linux-gnu` | `ubuntu-24.04-arm` |
| `aarch64-apple-darwin` | `ubuntu-latest`, with zig |
| `x86_64-apple-darwin` | `ubuntu-latest`, with zig |
| `x86_64-pc-windows-msvc` | `windows-latest` |
| `aarch64-pc-windows-msvc` | `windows-11-arm` |

The compiler is the platform's own: the library has to match the platform the
official extensions are built with (libc++ on macOS, libstdc++ on Linux, MSVC
on Windows), or an extension that loads will crash the process.

## What a package holds

```
libduckdb_static.a                        the engine (duckdb_static.lib on Windows)
libduckdb_static_extension_autoregister.a the registration of the statically
                                          linked extensions — it goes in whole
deps/libduckdbx_cxxcompat.a               the one symbol macOS 15 does not have
                                          (macOS only) — it goes in whole
duckdb.h                                  the header
version.txt                               the DuckDB version it was compiled from
features.txt                              the extensions that are compiled in
link.txt                                  what a program has to link
link-search.txt                           the directories inside the package to look in
```

The whole contract is in [docs/package-format.md](docs/package-format.md).

**The package carries the one symbol macOS 15 does not have** — the engine is
compiled with a libc++ that is not Apple's own, and that one asks for
`std::__1::__hash_memory`, which macOS 15's runtime does not have (it arrived
in macOS 26) ⇒ ⇒ ⇒ and a program that links this package would die before its
first line there ⇒ ⇒ ⇒ so the symbol travels with the package, in `deps/`.

**The engine can load an extension from a file** — the ability to open a
shared library and call into it. It is in the engine, and the registration
above is what turns it on: a program that links the registration the
ordinary way loses it, and DuckDB says the build does not link the
loadable_extensions library. **A C program has to link it in whole**; the
recipe is in the package format document.

## The checks

Every package goes through seven steps before it is published:

1. the files are all there
2. a C probe **links**
3. a C probe **runs** — and it loads an extension from a file
4. a Rust probe **links**
5. a Rust probe **runs**, with the network taken away — and it loads the
   same extension from the file
6. the archive is in the format the platform's linker reads
7. **the product that links this package is small enough**

**The seventh step is the one that matters.** The probe is the product's
side: a small program plus the engine. Its compressed size is the **floor**
of what a program that links this package will weigh — and the limit is a
**build failure**, not a note: **25 MB on Windows, 20 MB elsewhere**
(`scripts/size-limits.tsv`).

The probe is built in **release**: MSVC folds identical code (`/OPT:ICF`) in
a release link, and with this DuckDB two functions end up at one address and
the process dies at startup. A debug probe never sees that.

**Skipped is not passed.** A machine that cannot run the target's binaries
does steps 1, 2, 4, 6 and 7; the other two are done on a machine of the
target. The summary says how many of the seven were done, and the exit code
says what happened: `0` all of them passed, `1` one failed, `2` some of them
were not done here.

**A release holds all six targets or none.** A release whose assets are half
the targets is a release nobody can use, and the consumer cannot tell which
build an asset is from. The manifest says which is which.

## This repository

| | |
|---|---|
| `scripts/harvest-duckdb.sh` | compile DuckDB, package it, check it |
| `scripts/link-plan.tsv` | which linker a target needs on which host |
| `scripts/test-link-plan.sh` | the link plan's own test (fast, no build) |
| `scripts/size-limits.tsv` | how big a product that links a package may be |
| `scripts/test-size-limits.sh` | the size limits' own test (fast, no build) |
| `scripts/package-probe/` | the Rust side of the check: link a package and ask it what is inside |
| `scripts/test-upgrade-drill.sh` | the whole upgrade on one machine: the three agree, the engine is compiled here and served from here, both consumers take it, and it is measured |
| `scripts/test-extension-load.sh` | the package can load an extension — the official one, loaded from the disk, with the network taken away |
| `scripts/test-features.sh` | the crate's features: what it passes through to the bindings, and that it does not pass through when it is not asked to |
| `crates/duckdbx` | the link instructions — published on crates.io as `duckdbx` |
| `crates/duckdbx-cli` | the tool that takes a package (`duckdbx fetch`) — published on crates.io as `duckdbx-cli` |
| `crates/engine` | the build of the DuckDB that is packaged — it is not a default member, because building it compiles DuckDB |

## Licence

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
