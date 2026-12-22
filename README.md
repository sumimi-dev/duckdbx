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
```

The DuckDB version comes from **your** `Cargo.lock`, so the package and your
bindings cannot drift apart. The bytes that arrive are checked against the
hash the release says they have; a package that does not match is not taken.

### 2. Say to link it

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

That is the whole thing. Without the `bundled` feature, the `duckdb` crate
links the library that is already on the machine: it reads `DUCKDB_LIB_DIR`
and says `-lduckdb_static`. The `duckdbx` crate adds what that crate cannot
say:

- **The whole archive** — the registration of the statically linked
  extensions lives inside the library and nothing references it, so the
  linker has to be told to keep it.
- **The C++ runtime** — `cc` adds it when it compiles the C++ sources; a
  library that was compiled elsewhere needs it named.
- **The order** — which decides when the static initializers run.
- **The version, the extensions and a stamp** — so that a program can ask
  what it actually linked.

### Three rules

- **`DUCKDB_LIB_DIR` has to be set before `cargo` starts.** The bindings
  crate reads it in its own build script, and a build script cannot set an
  environment variable for another crate's build script — that is a rule of
  cargo, not of this project. So the fetch comes first, the build second.
- **The crate has to be _used_.** The link instructions travel with its rlib,
  and **a library that is not linked carries nothing** — a program that
  depends on `duckdbx` and never mentions it gets a link error with missing
  symbols from the engine. One line is enough:

  ```rust
  // The version of the engine that is really linked.
  println!("{}", duckdbx::version());
  ```

  This is not a style rule: it is how the instructions reach the binary.
- **After `cargo update`, fetch again.** The package is the DuckDB of one
  version and the bindings are for one version. The `duckdbx` crate checks
  the two against each other and stops the build when they differ.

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
duckdb.h                                  the header
version.txt                               the DuckDB version it was compiled from
features.txt                              the extensions that are compiled in
link.txt                                  what a program has to link
link-search.txt                           the directories inside the package to look in
```

The whole contract is in [docs/package-format.md](docs/package-format.md).

## The checks

Every package goes through seven steps before it is published:

1. the files are all there
2. a C probe **links**
3. a C probe **runs**
4. a Rust probe **links**
5. a Rust probe **runs**, with the network taken away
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
| `crates/duckdbx` | the link instructions |
| `crates/duckdbx-cli` | the tool that takes a package (`duckdbx fetch`) |
| `crates/engine` | the build of the DuckDB that is packaged — it is not a default member, because building it compiles DuckDB |

## Licence

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
