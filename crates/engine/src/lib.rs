//! The build of the DuckDB that `duckdbx` packages.
//!
//! **This crate holds nothing.** It exists so that the `duckdb` crate — with
//! its `bundled` feature — compiles the amalgamation and the two extensions,
//! and so that the lock file of this repository says which DuckDB version
//! the package is.
//!
//! **It is not a default member of the workspace.** Building it compiles
//! DuckDB, which takes minutes; the checks that do not need a package must
//! not pay for it. The packager asks for it by name.
//!
//! **The DuckDB version is the dependency's** (`duckdb = "=1.20001.0"`) ⇒ ⇒ ⇒
//! so there is no version to keep here ⇒ ⇒ ⇒ and a second place to keep it
//! is a second place to forget it ⇒⇒⇒.
