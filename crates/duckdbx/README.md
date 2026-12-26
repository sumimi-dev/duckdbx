# duckdbx

**The DuckDB that is compiled once and published — for anybody who builds on
top of DuckDB.**

Compiling DuckDB's amalgamation is 91% to 95% of a build (measured: 11.5 to
20.8 minutes per target in a release CI, 2m24s on a 16-core Mac). This crate
is the other half of that: it says **how to link a DuckDB somebody else
compiled**, so that a program links the engine in seconds.

The packages themselves — the archives, the header, the manifest — are
published by [the repository](https://github.com/sumimi-dev/duckdbx), once
per target, checked before they are published.

## Use it

### 1. Take the package

```sh
cargo install duckdbx-cli
eval "$(duckdbx fetch --target "$(rustc -vV | sed -n 's/^host: //p')" --export)"
```

**The two variables, and why they have to be set before `cargo` starts.** The
bindings crate reads them in its own build script, and a build script cannot
set an environment variable for another crate's build script ⇒ ⇒ ⇒ so they
come from the shell, and `--export` prints them in the form the shell takes:
the directory the package is in, and `DUCKDB_STATIC=1` (the bindings crate
asks for a *dynamic* DuckDB unless it is told to ask for the static one — and
a dynamic one is not in the package. Without it: `ld: library 'duckdb' not
found`).

The DuckDB version comes from **your** `Cargo.lock`, so the package and your
bindings cannot drift apart. The bytes that arrive are checked against the
hash the release says they have; a package that does not match is not taken.

### 2. Depend on it, under the name your code already uses

```toml
[dependencies]
duckdb = { package = "duckdbx", version = "0.1", features = ["prebuilt"] }
```

**Your code does not change**: `use duckdb::Connection;` is still the line to
write, because this crate re-exports the bindings at its root.

**Why this shape.** The link instructions travel with this crate's rlib. A
target that mentions DuckDB through it links it — so the whole archive, the
C++ runtime and the order all arrive with it. A target that depends on this
crate and never mentions it gets a link error with missing symbols from the
engine: a library that is not linked carries nothing.

### 3. Build

```sh
cargo build --release
```

## The rules

- **`DUCKDB_LIB_DIR` and `DUCKDB_STATIC` have to be set before `cargo`
  starts.** The bindings crate reads them in its own build script, and a build
  script cannot set an environment variable for another crate's build script
  ⇒ ⇒ ⇒ so they come from the shell ⇒ ⇒ ⇒ (`duckdbx fetch --export` prints
  them).
- **`DUCKDB_STATIC=1` has to be set too**, for the same reason: without it
  the bindings crate asks the linker for a *dynamic* DuckDB, which is not in
  the package.
- **After `cargo update`, fetch again.** The package is the DuckDB of one
  version and the bindings are for one version; this crate checks the two
  against each other and stops the build when they differ.

## When the link fails

| the error | what it means | what to do |
|---|---|---|
| `ld: library 'duckdb' not found` | the bindings crate asked for a **dynamic** DuckDB | set `DUCKDB_STATIC=1` |
| `Undefined symbols … "std::__1::…"` (macOS) · `undefined symbol: operator new` (Linux, Windows) | the **C++ runtime** is not named — the target does not link this crate | depend on it as the bindings, or mention it in that target (`use duckdbx as _;`) |
| `ld: symbol(s) not found … vtable for duckdb::…` | the same thing, from the engine's own C++ side | the same |
| `error: the two DuckDB builds are exclusive` | `bundled` and `prebuilt` are on at once | turn one of them off |
| `the prebuilt DuckDB is X, but this build's lock file says Y` | the package and the bindings are not the same DuckDB | fetch the package again |

## The repository

The full README — the package format, the tests, the targets, and the link
plan — is at [github.com/sumimi-dev/duckdbx](https://github.com/sumimi-dev/duckdbx).

## Licence

Apache-2.0.
