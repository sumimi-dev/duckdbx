# duckdbx-cli

The tool that takes a package: it fetches the DuckDB that
[duckdbx](https://github.com/sumimi-dev/duckdbx) compiled and published, checks
it, and says where it is.

```sh
cargo install duckdbx-cli
```

The binary is called `duckdbx`.

## Use

```sh
export DUCKDB_LIB_DIR="$(duckdbx fetch --target x86_64-unknown-linux-gnu)"
export DUCKDB_STATIC=1
cargo build --release
```

**Both variables are needed**, and each one that is missing has its own error:
`DUCKDB_LIB_DIR` is where the package is, and `DUCKDB_STATIC=1` says that the
engine is linked statically — without it the bindings look for a shared
library.

`duckdbx fetch` prints the directory and nothing else, so it can be used in a
command substitution. What it does before that:

- reads the DuckDB version out of the **lock file** of the repository it is
  run in (that is the version the build wants, and the package has to be it);
- downloads the package for the target from the release
  [DuckDB 2.0.1](https://github.com/sumimi-dev/duckdbx/releases/tag/duckdb-2.0.1);
- checks the bytes against the checksum in the manifest that came with the
  release, and stops if they are not the published ones;
- unpacks it into `target/duckdbx/<version>-<fingerprint>`.

The directory carries the package's **fingerprint**, so a package that is
published again with different bytes does not leave the old library behind.

### The flags

| flag | what it does |
| --- | --- |
| `--target <triple>` | the package to fetch; it is needed |
| `--repo <dir>` | the repository whose lock file says which DuckDB is wanted; the working directory by default |
| `--prerelease` | take the newest pre-release instead of the latest release |

**`DUCKDBX_RELEASE_BASE`** says where the releases are: a mirror, or a machine
that serves the release itself (that is what the upgrade drill does).

`duckdbx version` says the version of this tool.

## The packages

They are on the release
[DuckDB 2.0.1](https://github.com/sumimi-dev/duckdbx/releases/tag/duckdb-2.0.1),
one per target, with a manifest that says what is in them and how big they are.

The package holds the engine, the registration of the statically linked
extensions (which goes into the link line whole), and the header file the
program needs.

**When the link fails**, the table of what every linker says is in
[duckdbx's README](https://github.com/sumimi-dev/duckdbx#when-the-link-fails).

## Licence

Apache-2.0.
