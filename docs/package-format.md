# The package format

**What a package holds, and what a program has to do with it.**

A package is a tarball compressed with xz. Its name says the DuckDB version
and the target:

```
duckdb-<version>-<target>.tar.xz
```

It is published on a release whose tag is the DuckDB version:

```
https://github.com/sumimi-dev/duckdbx/releases/download/duckdb-<version>/
```

Next to the packages there is one more file:

```
duckdb-<version>-manifest.json
```

## The manifest

```json
{
  "duckdb_version": "2.0.1",
  "tag": "duckdb-2.0.1",
  "commit": "…",
  "targets": {
    "x86_64-unknown-linux-gnu": {
      "asset": "duckdb-2.0.1-x86_64-unknown-linux-gnu.tar.xz",
      "sha256": "…",
      "size": 20971520,
      "checklist": { "done": 6, "of": 6 }
    }
  }
}
```

- **`sha256`** is the hash of the bytes that were uploaded. The consumer
  checks the bytes it took against it; a package that does not match is not
  the one that was published, whatever it says inside.
- **`checklist`** is what the six steps said about it. `6 of 6` is a package
  that was checked on a machine of the target; a smaller number means the
  rest was done on the machine that built it.

## What is inside

| file | what it is |
|---|---|
| `libduckdb_static.a` | the engine. On Windows it is `duckdb_static.lib` |
| `libduckdb_static_extension_autoregister.a` | the registration of the statically linked extensions — it goes in **whole** |
| `duckdb.h` | the header the engine was built with |
| `version.txt` | the DuckDB version it was compiled from — `2.0.1` |
| `features.txt` | the extensions that are compiled in, one per line |
| `link.txt` | what a program has to link, and in what order |
| `link-search.txt` | the directories inside the package to look in |

### `link.txt`

One line per library:

| line | what it means |
|---|---|
| `name` | the platform's own library (`rstrtmgr` on Windows) |
| `name:static` | the archive that travels with the package, linked the ordinary way |
| `name:whole` | the archive, members and all — the linker drops what nothing references |
| `framework:Name` | a framework (macOS) |

A package says two archives:

```
duckdb_static_extension_autoregister:whole
duckdb_static:static
```

**The order on the link line is not the order of the file.** The registration
of the statically linked extensions is a static initializer, and it touches
DuckDB's own globals ⇒ ⇒ ⇒ so it has to run **after** them ⇒ ⇒ ⇒ and after
the library it registers into is there ⇒ ⇒ ⇒ ⇒ the library first, the
registration last.

⇒ **The archives that go in whole come last on the link line**, whatever the
file says. The `duckdbx` crate does that: it puts the ordinary libraries
first and the whole ones after them.


### `features.txt`

The extensions that are compiled into the engine. `parquet` and `json` are
what read a Parquet file and a JSON file without downloading anything at
runtime.

## The rules of the format

1. **The registration is an archive of its own, and it goes in whole.** The
   linker pulls a member out of an archive only when something asks for it,
   and nothing asks for the registration of the statically linked extensions
   (`core_functions` lives in it) ⇒ ⇒ ⇒ so it has to be forced in ⇒ ⇒ ⇒ and
   the forced-in member's own references have to resolve ⇒ ⇒ ⇒ so it is
   linked **after** the library it registers into.
2. **The archive is in the format the platform's linker reads.** Apple's
   linker refuses GNU's archive format (`archive member '//' not a mach-o
   file`); GNU's refuses Apple's (`unknown cpu architecture`).
3. **The directory that holds the package carries its fingerprint.** The same
   DuckDB version can be published again with different bytes — that is what
   happened to the macOS packages when the archive format was fixed — and a
   build that watches a fixed name would keep the old library inside its
   rlib. The consumer's directory is named after the hash of the bytes.
4. **The package and the bindings are the same DuckDB.** The version is
   encoded in the `libduckdb-sys` version (`1.20001.0` is DuckDB `2.0.1`), and
   the consumer's build script stops when the package and the lock file
   disagree.
