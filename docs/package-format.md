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
      "checklist": { "done": 7, "of": 7 }
    }
  }
}
```

- **`sha256`** is the hash of the bytes that were uploaded. The consumer
  checks the bytes it took against it; a package that does not match is not
  the one that was published, whatever it says inside.
- **`checklist`** is what the seven steps said about it. `7 of 7` is a package
  that was checked on a machine of the target; a smaller number means the
  rest was done on the machine that built it. The two steps that *run* the
  engine (`c-run`, `rust-run`) are the ones a builder for another target
  cannot do.

## What is inside

| file | what it is |
|---|---|
| `libduckdb_static.a` | the engine. On Windows it is `duckdb_static.lib` |
| `libduckdb_static_extension_autoregister.a` | the registration of the statically linked extensions — it goes in **whole** |
| `deps/libduckdbx_cxxcompat.a` | the one symbol macOS 15 does not have — it goes in **whole** (macOS only) |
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

A package says two archives, and three on macOS:

```
duckdb_static_extension_autoregister:whole
duckdb_static:static
duckdbx_cxxcompat:whole
```

**The order on the link line is not the order of the file.** The registration
of the statically linked extensions is a static initializer, and it touches
DuckDB's own globals ⇒ ⇒ ⇒ so it has to run **after** them ⇒ ⇒ ⇒ and after
the library it registers into is there ⇒ ⇒ ⇒ ⇒ the library first, the
registration last.

⇒ **The archives that go in whole come last on the link line**, whatever the
file says. The `duckdbx` crate does that: it puts the ordinary libraries
first and the whole ones after them.

### The one symbol macOS 15 does not have

**The engine asks for a symbol the older macOS does not have.** The engine is
compiled with a libc++ that is not Apple's own — the package is built with
zig, and zig carries LLVM's headers — and that libc++ says the runtime has
`std::__1::__hash_memory` ⇒ ⇒ ⇒ and macOS 15's runtime does not have it ⇒ ⇒ ⇒
(libc++ grew it in LLVM 21, and Apple's runtime got it in macOS 26) ⇒ ⇒ ⇒
and a program that links this package dies before its first line there.

⇒ **So the package carries the symbol** ⇒ ⇒ ⇒ in `deps/`, next to the
archives that travel with it ⇒ ⇒ ⇒ and the link line says it goes in whole,
because nothing names it: the engine's own object files are what ask for it.

⇒ **It is libc++'s own hash** ⇒ ⇒ ⇒ — the same algorithm the runtime's copy
computes ⇒ ⇒ ⇒ so a program on macOS 26 hashes what it would have hashed
without the package's copy ⇒ ⇒ ⇒ and the archive is a few kilobytes.

### A C program

**The `duckdbx` crate is the Rust way to read `link.txt`.** A C program has
to read it itself, and one thing in it is not a plain `-l`: the registration
has to go in **whole**, because nothing references it.

| platform | the registration | the engine |
|---|---|---|
| macOS | `-Wl,-force_load,<pkg>/libduckdb_static_extension_autoregister.a` | `<pkg>/libduckdb_static.a` |
| Linux | `-Wl,--whole-archive <pkg>/libduckdb_static_extension_autoregister.a -Wl,--no-whole-archive` | `<pkg>/libduckdb_static.a` |
| Windows | `/WHOLEARCHIVE:libduckdb_static_extension_autoregister.lib` | `libduckdb_static.lib` |

⇒ **And the C++ runtime** — the engine is C++, and the runtime is not in the
package: `-lc++` on macOS (`-lstdc++` on Linux with GCC). A C program that
links the two archives without it fails with undefined symbols. The runtime
the engine was compiled against is the one the machine has — so a program
built against this package needs a macOS whose C++ runtime has the symbols
the engine asks for (see issue #3), and the package carries the one symbol
that macOS 15 is missing.

⇒ **Without the whole-archive part the registration is dropped** — the
linker pulls a member out of an archive only when something asks for it,
and nothing asks for the registration ⇒ ⇒ ⇒ and then the engine has no
extension registered, and a program that loads one is told:

```
IO Error: Loading external extensions is not supported: this build does not
link the loadable_extensions library
```

⇒ That message is about the **link**, not about the file: the ability is in
the engine, and the registration is what turns it on.

### The extensions the engine can load

**The engine can load an extension from a file** — the ability to open a
shared library and call into it. It is in the engine, and the registration
above is what puts it to work.

⇒ **The file's name decides which extension it is**: DuckDB looks for the
entry point `<name>_duckdb_cpp_init`, so `httpfs.duckdb_extension` is the
httpfs extension and `something.duckdb_extension` is not (the error says
`did not contain the expected entrypoint function`).

⇒ **An unsigned extension needs `allow_unsigned_extensions`** when the
database is opened — a later `SET` is refused. The official extensions are
signed, so they load without it.

⇒ The package's own check loads one: the packager takes the official
`httpfs` extension (where the network is) and both probes load it from the
disk (where there is none).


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
