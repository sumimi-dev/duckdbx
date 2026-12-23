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
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// **Where the packages are.**
const REPO: &str = "sumimi-dev/duckdbx";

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

  duckdbx fetch --target <triple> [--repo <dir>]
      Take the package for that target and print the directory it is in.
      The DuckDB version comes from the lock file in <dir>.

  duckdbx version
      The version of this tool."
    );
}

/// **Take the package for one target.**
fn fetch(args: &[String]) -> Result<()> {
    let mut target: Option<String> = None;
    let mut repo: Option<PathBuf> = None;
    let mut prerelease = false;
    let mut index = 0;
    while index < args.len() {
        match args[index].as_str() {
            "--prerelease" => {
                // **The channel of the prereleases** — the builds that the
                // main branch made, one per green run. A downstream that
                // links a prerelease is linked to **what the upstream is
                // now**, not to what it published last time.
                prerelease = true;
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
        Ok(base) => base,
        Err(_) if prerelease => {
            // **The prerelease channel** — the newest build the main branch
            // made. A downstream that links this one is linked to what the
            // upstream is **now**.
            let tag = latest_prerelease()?;
            format!("https://github.com/{REPO}/releases/download/{tag}")
        }
        Err(_) => format!("https://github.com/{REPO}/releases/download/duckdb-{version}"),
    };

    // **The manifest** — what the release says it holds.
    let manifest_url = format!("{base}/duckdb-{version}-manifest.json");
    let manifest_text = get(&manifest_url)
        .with_context(|| format!("the manifest is not there: {manifest_url}"))?;
    let manifest: serde_json::Value = serde_json::from_slice(&manifest_text)
        .context("the manifest is not JSON")?;
    let entry = manifest
        .get("targets")
        .and_then(|targets| targets.get(&target))
        .with_context(|| format!("the release does not hold a package for {target}"))?;
    let expected = entry
        .get("sha256")
        .and_then(|value| value.as_str())
        .context("the manifest does not say the hash of the package")?
        .to_string();

    // **The checklist** — what the release said about it.
    if let Some(check) = entry.get("checklist") {
        let done = check.get("done").and_then(|value| value.as_i64()).unwrap_or(0);
        let of = check.get("of").and_then(|value| value.as_i64()).unwrap_or(6);
        if done != of {
            eprintln!(
                "the checklist of this package was {done} of {of} — the rest was done on the machine of the target"
            );
        }
    }

    // **The bytes** — from the cache when they are the right ones.
    let cache = root.join("target/duckdbx-cache");
    std::fs::create_dir_all(&cache)?;
    let archive = cache.join(format!("duckdb-{version}-{target}.tar.xz"));
    if !archive.is_file() || sha256_of(&archive)? != expected {
        let url = format!("{base}/duckdb-{version}-{target}.tar.xz");
        eprintln!("fetching {url}");
        let bytes = get(&url).with_context(|| format!("the package is not there: {url}"))?;
        let actual = sha256_of_bytes(&bytes);
        if actual != expected {
            bail!(
                "the package does not match the manifest — it is not the one that was published \
                 (the manifest says {expected}, these bytes are {actual})"
            );
        }
        std::fs::write(&archive, &bytes)?;
    }

    // **The directory carries the package's fingerprint** — the same version
    // can be published again with different bytes (that is what happened to
    // the macOS packages when the archive format was fixed), and the crate
    // that links the library watches the **directory**, not the file inside
    // it ⇒ ⇒ ⇒ so with a fixed name it would keep the old library inside
    // its rlib ⇒ ⇒ ⇒ and the program would link the DuckDB of the last
    // build ⇒ ⇒ ⇒.
    let stamp = &expected[..12];
    let dir = root.join(format!("target/duckdbx/{version}-{stamp}"));
    if dir.is_dir() {
        std::fs::remove_dir_all(&dir)?;
    }
    std::fs::create_dir_all(&dir)?;
    unpack(&archive, &dir)?;

    // **The package says which DuckDB it is** — and it has to be the one the
    // lock file asked for.
    let found = std::fs::read_to_string(dir.join("version.txt"))
        .map(|text| text.trim().to_string())
        .unwrap_or_else(|_| "none".to_string());
    if found != version {
        std::fs::remove_dir_all(&dir)?;
        bail!("the prebuilt is DuckDB {found}, but this build wants {version}");
    }

    eprintln!("the prebuilt DuckDB {version} for {target} is in {}", dir.display());
    println!("{}", dir.display());
    Ok(())
}

/// **The newest prerelease** — the build the main branch made, one per green
/// run. Its tag carries the commit, so a downstream can say exactly which
/// upstream it links.
fn latest_prerelease() -> Result<String> {
    let url = format!("https://api.github.com/repos/{REPO}/releases?per_page=30");
    let text = get(&url).context("the releases of the upstream cannot be read")?;
    let releases: serde_json::Value =
        serde_json::from_slice(&text).context("the releases are not JSON")?;
    let list = releases
        .as_array()
        .context("the releases are not a list")?;
    for release in list {
        if release["prerelease"].as_bool() == Some(true) {
            if let Some(tag) = release["tag_name"].as_str() {
                return Ok(tag.to_string());
            }
        }
    }
    bail!("the upstream has no prerelease yet — nothing has been published from its main branch")
}

/// **The root of the program that is going to link the package** — the
/// directory that holds the lock file.
fn repo_root(start: PathBuf) -> Result<PathBuf> {
    let mut dir = start
        .canonicalize()
        .with_context(|| format!("{} is not there", start.display()))?;
    loop {
        if dir.join("Cargo.lock").is_file() {
            return Ok(dir);
        }
        if !dir.pop() {
            bail!(
                "there is no Cargo.lock above {} — the lock file says which DuckDB this build links",
                start.display()
            );
        }
    }
}

/// **The DuckDB version the lock file says.**
///
/// The `libduckdb-sys` version encodes it: `1.20001.0` is DuckDB `2.0.1`.
fn lock_duckdb_version(root: &Path) -> Result<String> {
    let lock = std::fs::read_to_string(root.join("Cargo.lock")).context("the lock file is not there")?;
    let encoded = libduckdb_sys_version(&lock)
        .context("the lock file does not say which libduckdb-sys this is")?;
    let middle: u32 = encoded
        .split('.')
        .nth(1)
        .context("the libduckdb-sys version does not have the DuckDB version in it")?
        .parse()
        .context("the libduckdb-sys version does not have a number in it")?;
    Ok(format!(
        "{}.{}.{}",
        middle / 10000,
        (middle % 10000) / 100,
        middle % 100
    ))
}

/// **The version of `libduckdb-sys` in a lock file.**
fn libduckdb_sys_version(lock: &str) -> Option<String> {
    let mut lines = lock.lines().map(str::trim);
    while let Some(line) = lines.next() {
        if line != "name = \"libduckdb-sys\"" {
            continue;
        }
        let version = lines.next()?;
        let value = version.strip_prefix("version = \"")?;
        return Some(value.trim_end_matches('"').to_string());
    }
    None
}

/// **How large a response may be.** The packages are 13 MB to 70 MB, and the
/// library that reads a response refuses anything over 10 MB unless it is
/// told otherwise — so the tool that takes a package has to say it.
const MAX_BODY_SIZE: u64 = 512 * 1024 * 1024;

/// **The bytes of a URL.**
fn get(url: &str) -> Result<Vec<u8>> {
    let config = ureq::Agent::config_builder()
        .timeout_global(Some(Duration::from_secs(300)))
        .build();
    let agent = config.new_agent();
    // **The token, when there is one** — GitHub's API does not answer the
    // releases of a repository without one (a 403 or a 404 that says
    // nothing) ⇒ ⇒ ⇒ and a consumer that only knows the public web page
    // would see no packages at all ⇒ ⇒ ⇒.
    let token = std::env::var("GITHUB_TOKEN").or_else(|_| std::env::var("GH_TOKEN")).ok();
    // **The network cuts transfers** — a package is 13 MB to 70 MB, and a
    // connection that ends in the middle says "unexpected end of file"
    // ⇒ ⇒ ⇒. So the read is tried again ⇒ ⇒ ⇒ (and the hash check below
    // is what says the bytes are the right ones ⇒ ⇒ ⇒).
    let mut last_error = String::new();
    let mut response = None;
    for attempt in 1..=5u64 {
        let mut request = agent.get(url);
        if let Some(token) = &token {
            request = request.header("Authorization", &format!("Bearer {token}"));
        }
        match request.call() {
            Ok(answer) => {
                response = Some(answer);
                break;
            }
            Err(error) => {
                last_error = error.to_string();
                if attempt < 5 {
                    std::thread::sleep(std::time::Duration::from_secs(attempt * 2));
                }
            }
        }
    }
    let mut response = match response {
        Some(response) => response,
        None => return Err(anyhow::anyhow!("cannot reach {url}: {last_error}")),
    };
    if !response.status().is_success() {
        bail!("{url} says {}", response.status());
    }
    response
        .body_mut()
        .with_config()
        .limit(MAX_BODY_SIZE)
        .read_to_vec()
        .with_context(|| format!("cannot read {url}"))
}

/// **The hash of a file.**
fn sha256_of(path: &Path) -> Result<String> {
    let bytes = std::fs::read(path).with_context(|| format!("cannot read {}", path.display()))?;
    Ok(sha256_of_bytes(&bytes))
}

/// **The hash of bytes.**
fn sha256_of_bytes(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    format!("{:x}", hasher.finalize())
}

/// **Unpack a package** — it is a tarball that is compressed with xz.
fn unpack(archive: &Path, dir: &Path) -> Result<()> {
    let file = std::fs::File::open(archive).context("cannot open the package")?;
    let decoder = xz2::read::XzDecoder::new(file);
    tar::Archive::new(decoder)
        .unpack(dir)
        .context("cannot unpack the package")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_lock_file_says_which_duckdb() {
        let lock = r#"
version = 3

[[package]]
name = "libduckdb-sys"
version = "1.20001.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
"#;
        assert_eq!(
            libduckdb_sys_version(lock).as_deref(),
            Some("1.20001.0")
        );
    }

    #[test]
    fn a_lock_file_without_it_says_nothing() {
        let lock = r#"
version = 3

[[package]]
name = "duckdb"
version = "1.20001.0"
"#;
        assert_eq!(libduckdb_sys_version(lock), None);
    }

    #[test]
    fn the_duckdb_version_is_in_the_crate_version() {
        // **1.20001.0 is DuckDB 2.0.1** — the number after the dot is the
        // DuckDB version written in one piece.
        let middle: u32 = "1.20001.0".split('.').nth(1).unwrap().parse().unwrap();
        assert_eq!(middle / 10000, 2);
        assert_eq!((middle % 10000) / 100, 0);
        assert_eq!(middle % 100, 1);
    }
}
