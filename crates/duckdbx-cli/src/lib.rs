//! **Take the DuckDB that `duckdbx` compiled and published.**
//!
//! **The package, checked.** The release says what each package's bytes hash
//! to, and the bytes that arrive are checked against it ⇒ ⇒ ⇒ a package that
//! does not match is not taken.
//!
//! **The version, not a guess.** The DuckDB version comes from the program
//! that is going to link the package — the bindings are for one DuckDB
//! version, and the lock file says which one ⇒ ⇒ ⇒ so the package and the
//! bindings cannot drift apart.
//!
//! **Where it is kept.** The archive and the unpacked package are in a cache
//! directory ⇒ ⇒ ⇒ and the directory carries the package's fingerprint ⇒ ⇒ ⇒
//! so the same version published again with different bytes does not leave the
//! old library inside a program that was built before.

use anyhow::{bail, Context, Result};
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// **Where the packages are.**
pub const REPO: &str = "sumimi-dev/duckdbx";

/// **What to take, and where to keep it.**
#[derive(Debug, Clone)]
pub struct Options {
    /// The target — the triple the package is for.
    pub target: String,
    /// The DuckDB version — `2.0.1`.
    pub version: String,
    /// **Where the release is** — `None` means the release that is tagged with
    /// the DuckDB version; `Some` is another place (a mirror, or a test that
    /// serves the release from the machine).
    pub base: Option<String>,
    /// **Where the archive and the unpacked package are kept.**
    pub cache: PathBuf,
}

/// **How large a response may be.** The packages are 13 MB to 70 MB, and the
/// library that reads a response refuses anything over 10 MB unless it is
/// told otherwise — so the tool that takes a package has to say it.
const MAX_BODY_SIZE: u64 = 512 * 1024 * 1024;

/// **Take the package and say where it is.**
pub fn fetch(options: &Options) -> Result<PathBuf> {
    let base = match &options.base {
        Some(base) => base.clone(),
        None => format!(
            "https://github.com/{REPO}/releases/download/duckdb-{}",
            options.version
        ),
    };

    // **The manifest** — what the release says it holds.
    let manifest_url = format!("{base}/duckdb-{}-manifest.json", options.version);
    let manifest_text = get(&manifest_url)
        .with_context(|| format!("the manifest is not there: {manifest_url}"))?;
    let manifest: serde_json::Value = serde_json::from_slice(&manifest_text)
        .context("the manifest is not JSON")?;
    let entry = manifest
        .get("targets")
        .and_then(|targets| targets.get(&options.target))
        .with_context(|| {
            format!(
                "the release does not hold a package for {}",
                options.target
            )
        })?;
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
    let cache = options.cache.join("archive");
    std::fs::create_dir_all(&cache)?;
    let archive = cache.join(format!("duckdb-{}-{}.tar.xz", options.version, options.target));
    if !archive.is_file() || sha256_of(&archive)? != expected {
        let url = format!("{base}/duckdb-{}-{}.tar.xz", options.version, options.target);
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
    let dir = options
        .cache
        .join(format!("{}-{}", options.version, stamp));
    if dir.is_dir() {
        std::fs::remove_dir_all(&dir)?;
    }
    std::fs::create_dir_all(&dir)?;
    unpack(&archive, &dir)?;

    // **The package says which DuckDB it is** — and it has to be the one the
    // program asked for.
    let found = std::fs::read_to_string(dir.join("version.txt"))
        .map(|text| text.trim().to_string())
        .unwrap_or_else(|_| "none".to_string());
    if found != options.version {
        std::fs::remove_dir_all(&dir)?;
        bail!(
            "the prebuilt is DuckDB {found}, but this build wants {}",
            options.version
        );
    }

    eprintln!(
        "the prebuilt DuckDB {} for {} is in {}",
        options.version,
        options.target,
        dir.display()
    );
    Ok(dir)
}

/// **The newest prerelease** — the build the main branch made, one per green
/// run. Its tag carries the commit, so a downstream can say exactly which
/// upstream it links.
pub fn latest_prerelease() -> Result<String> {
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
pub fn repo_root(start: PathBuf) -> Result<PathBuf> {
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
pub fn lock_duckdb_version(root: &Path) -> Result<String> {
    let lock = std::fs::read_to_string(root.join("Cargo.lock")).context("the lock file is not there")?;
    let encoded = libduckdb_sys_version(&lock)
        .context("the lock file does not say which libduckdb-sys this is")?;
    Ok(decode_duckdb_version(&encoded))
}

/// **The same three functions are in this crate's build script** ⇒ ⇒ ⇒ and
/// that is not an oversight ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ **⇒ ⇒ ⇒ a build script cannot use
/// the code of a crate that depends on it** ⇒ ⇒ ⇒ (the tool depends on the
/// library ⇒ ⇒ ⇒ so the library's build script cannot depend on the tool
/// ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ **⇒ ⇒ ⇒ cargo would have a cycle** ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ **⇒ ⇒ ⇒
/// so the reading of the lock file is written twice** ⇒ ⇒ ⇒ ⇒ ⇒ ⇒ **⇒ ⇒ ⇒
/// and the two must agree** ⇒ ⇒ ⇒ (the build script refuses a package whose
/// version is not the one the lock file says) ⇒⇒⇒.
/// **The DuckDB version a `libduckdb-sys` version stands for.**
///
/// `1.20001.0` ⇒ `2.0.1`: the number after the dot is the DuckDB version
/// written in one piece — `20001` is `2.0.1`.
pub fn decode_duckdb_version(encoded: &str) -> String {
    let middle: u32 = encoded.split('.').nth(1).unwrap_or("0").parse().unwrap_or(0);
    format!("{}.{}.{}", middle / 10000, (middle % 10000) / 100, middle % 100)
}

/// **The version of `libduckdb-sys` in a lock file.**
///
/// The lock file says it in the order cargo writes it: the name, then the
/// version.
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
        assert_eq!(decode_duckdb_version("1.20001.0"), "2.0.1");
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
}
