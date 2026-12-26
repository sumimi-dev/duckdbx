//! `duckdbx` — take the DuckDB that `duckdbx` compiled and published.
//!
//! ```sh
//! duckdbx fetch --target x86_64-unknown-linux-gnu
//! ```
//!
//! It prints the directory the package is in, and that directory is what
//! `DUCKDB_LIB_DIR` wants:
//!
//! ```sh
//! export DUCKDB_LIB_DIR="$(duckdbx fetch --target x86_64-unknown-linux-gnu)"
//! ```
//!
//! **Which package.** The DuckDB version comes from the lock file of the
//! program that is going to link it — the bindings are for one DuckDB
//! version, and the lock file says which one. So the package and the
//! bindings cannot drift apart.
//!
//! **The hash.** The release says what each package's bytes hash to, and the
//! bytes that arrive are checked against it. A package that does not match is
//! not taken.

use anyhow::{bail, Context, Result};
use duckdbx_cli::{fetch as take, latest_prerelease, lock_duckdb_version, repo_root, Options};
use std::path::PathBuf;

fn main() {
    if let Err(error) = run() {
        eprintln!("duckdbx: {error:#}");
        std::process::exit(1);
    }
}

fn run() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("fetch") => fetch(&args[1..]),
        Some("version") => {
            println!("duckdbx {}", env!("CARGO_PKG_VERSION"));
            Ok(())
        }
        Some("help") | Some("--help") | Some("-h") | None => {
            print_help();
            Ok(())
        }
        Some(other) => bail!("unknown command: {other}"),
    }
}

fn print_help() {
    println!(
        "duckdbx — the DuckDB that duckdbx compiled, published and checked.

  duckdbx fetch --target <triple> [--repo <dir>] [--export]
      Take the package for that target and print the directory it is in.
      The DuckDB version comes from the lock file in <dir>.
      With --export, print the two environment variables a build needs
      instead — the directory and the kind of library — so that the whole
      thing is one command:
          eval \"$(duckdbx fetch --target <triple> --export)\"

  duckdbx version
      The version of this tool."
    );
}

/// **Take the package for one target.**
fn fetch(args: &[String]) -> Result<()> {
    let mut target: Option<String> = None;
    let mut repo: Option<PathBuf> = None;
    let mut prerelease = false;
    let mut export = false;
    let mut index = 0;
    while index < args.len() {
        match args[index].as_str() {
            // **The channel of the prereleases** — the builds that the
            // main branch made, one per green run. A downstream that
            // links a prerelease is linked to **what the upstream is
            // now**, not to what it published last time.
            "--prerelease" => {
                prerelease = true;
                index += 1;
            }
            // **The environment, not the path** — a build needs two
            // things: where the package is, and that the library is the
            // static one. The second one is a flag, and a flag that the
            // build script of the bindings reads from the environment
            // before it runs — so it has to be set before the build starts.
            "--export" => {
                export = true;
                index += 1;
            }
            "--target" => {
                target = Some(
                    args.get(index + 1)
                        .cloned()
                        .context("--target needs a value")?,
                );
                index += 2;
            }
            "--repo" => {
                repo = Some(
                    args.get(index + 1)
                        .cloned()
                        .context("--repo needs a value")?
                        .into(),
                );
                index += 2;
            }
            other => bail!("unknown argument: {other}"),
        }
    }
    let target = target.context("--target is needed")?;
    let root = repo_root(repo.unwrap_or_else(|| PathBuf::from(".")))?;

    let version = lock_duckdb_version(&root)?;
    // **Where the packages are.** The release is on GitHub, tagged with the
    // DuckDB version. `DUCKDBX_RELEASE_BASE` says another place — a mirror,
    // or a test that serves the release from the machine.
    let base = match std::env::var("DUCKDBX_RELEASE_BASE") {
        Ok(base) => Some(base),
        Err(_) if prerelease => {
            // **The prerelease channel** — the newest build the main branch
            // made. Its tag carries the commit, so a downstream can say
            // exactly which upstream it links.
            let tag = latest_prerelease()?;
            Some(format!(
                "https://github.com/{}/releases/download/{tag}",
                duckdbx_cli::REPO
            ))
        }
        Err(_) => None,
    };

    let options = Options {
        target,
        version,
        base,
        cache: root.join("target/duckdbx"),
    };
    let dir = take(&options)?;
    if export {
        println!("export DUCKDB_LIB_DIR=\"{}\"", dir.display());
        println!("export DUCKDB_STATIC=1");
    } else {
        println!("{}", dir.display());
    }
    Ok(())
}
