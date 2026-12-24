//! Link the DuckDB that `duckdbx` compiled and published.
//!
//! **The link instructions.** The crate holds no code of its own — what it
//! holds is the *link instructions* for a DuckDB that somebody else compiled,
//! so that a program can link it instead of compiling the amalgamation.
//!
//! Compiling DuckDB is 91% to 95% of a build (measured: 11.5 to 20.8 minutes
//! per target in a release CI, 2m24s on a 16-core Mac). Linking a library
//! somebody else compiled is seconds.
//!
//! **Where the library is.** The `prebuilt` feature says "link the library in
//! `DUCKDB_LIB_DIR`". The directory is the one `duckdbx fetch` staged, or one
//! you staged yourself:
//!
//! ```sh
//! export DUCKDB_LIB_DIR="$(duckdbx fetch --target x86_64-unknown-linux-gnu)"
//! ```
//!
//! **The instructions live in a build script rather than in the crates that
//! use DuckDB**, because cargo hands a build script's `rustc-link-lib` to the
//! package's **library** target only — an example or a test that uses DuckDB
//! directly would not get them. As a dependency, the instructions travel with
//! the rlib and reach every target that links it.
//!
//! **What this crate adds to what the `duckdb` crate already does.** The
//! `duckdb` crate, without its `bundled` feature, links a DuckDB that is
//! already on the machine: it reads `DUCKDB_LIB_DIR` and says
//! `-lduckdb_static`. That is the switch. What it cannot say is in here:
//!
//! - **The whole archive.** The registration of the statically linked
//!   extensions lives inside the library and nothing references it, so the
//!   linker has to be told to keep it.
//! - **The C++ runtime.** `cc` adds it when it compiles the C++ sources; a
//!   library that was compiled elsewhere needs it named.
//! - **The order**, which decides when the static initializers run.
//! - **The version, the extensions and the stamp**, so that a program can ask
//!   what it actually linked.

/// **The bindings** — re-exported, so that a program can use DuckDB through
/// this crate alone.
///
/// **The version is fixed here**: the bindings are for one DuckDB version,
/// and the package has to be that version ⇒ ⇒ ⇒ so a program that depends
/// on this crate cannot end up with a package and bindings that disagree.
pub use duckdb;

/// **The bindings, at the root of this crate** — so that a program can use
/// DuckDB through this crate alone, under the name it already uses:
///
/// ```toml
/// [dependencies]
/// duckdb = { package = "duckdbx", version = "0.1", features = ["prebuilt"] }
/// ```
///
/// ```rust
/// use duckdb::Connection;   // the same line as before
/// ```
///
/// **Why it is here.** The link instructions travel with this crate's rlib,
/// so a program that mentions the bindings through **this** crate gets them
/// — and a program that reaches for the bindings crate directly does not,
/// because it never links this one. Making this crate *be* the bindings
/// turns "using DuckDB" and "linking the engine" into one act, and then the
/// failure that comes from the split (a link error with missing symbols
/// from the C++ runtime) cannot happen.
pub use duckdb::*;

/// The directory the prebuilt lives in.
#[cfg(feature = "prebuilt")]
pub const LIB_DIR: &str = env!("DUCKDB_LIB_DIR");

/// The DuckDB version the prebuilt was compiled from.
///
/// The build script reads it out of the file next to the library, so a
/// program can check that the library and the extensions it ships are the
/// same DuckDB.
#[cfg(feature = "prebuilt")]
pub fn version() -> &'static str {
    env!("DUCKDB_VERSION")
}

/// The extensions that are compiled into the prebuilt, separated by commas.
///
/// `parquet` and `json` are the ones that matter: they are what reads a
/// Parquet file and a JSON file without downloading anything at runtime.
#[cfg(feature = "prebuilt")]
pub fn features() -> &'static str {
    env!("DUCKDB_FEATURES")
}

/// A stamp of the files the library came from.
///
/// **Why it is here.** Cargo watches the *instructions* the build script
/// gives, and two different libraries can be linked the same way ⇒ ⇒ ⇒ so the
/// program would keep the old one ⇒ ⇒ ⇒. The stamp goes into the crate, and
/// then into everything that links it ⇒ ⇒ ⇒.
#[cfg(feature = "prebuilt")]
pub const LIB_STAMP: &str = env!("DUCKDB_LIB_STAMP");
