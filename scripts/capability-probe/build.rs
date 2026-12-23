//! **The flag the final link needs on Windows.**
//!
//! MSVC folds identical code (`/OPT:ICF`) in a release link, and with the
//! prebuilt DuckDB two functions end up at one address ⇒ ⇒ ⇒ and the engine
//! dies in `DBTransactionManager` with "should only be created together
//! with a DuckCatalog" ⇒ ⇒ ⇒.
//!
//! **It has to be said here**, in the build script of the package that owns
//! the binary ⇒ ⇒ ⇒ a dependency's `cargo:rustc-link-arg` never reaches the
//! binary's link ⇒ ⇒ ⇒ (measured: `/OPT:REF` appeared 53 times on the
//! link line and `/OPT:NOREF` not once) ⇒ ⇒ ⇒.

fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        println!("cargo:rustc-link-arg=/OPT:NOICF");
    }
}
