//! Provenance-hash helpers used by the smart-skip cache.

use std::fs::File;
use std::io::{BufReader, Read};
use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use sha2::{Digest, Sha256};

use crate::{atomic_write::write_atomically, registry::Namespace};

// Bump when the display generation algorithm changes without a format change.
const DISPLAY_RECIPE_VERSION: u32 = 1;

// Bump when the checks for accepting a cached display change. This invalidates
// validation results without changing the asset format or forcing a rebuild.
const DISPLAY_VALIDATION_VERSION: u32 = 1;

/// The digest covers the whole file, including its input provenance.
pub(crate) struct ValidationStamp {
    path: PathBuf,
    contents: String,
}

impl ValidationStamp {
    pub(crate) fn new(output: &Path, bytes: impl Read) -> Result<Self> {
        let digest = sha256(bytes)?;
        Ok(Self {
            path: output.with_added_extension("validated"),
            contents: format!("v{DISPLAY_VALIDATION_VERSION} {digest}\n"),
        })
    }

    pub(crate) fn matches(&self) -> bool {
        std::fs::read(&self.path).is_ok_and(|bytes| bytes == self.contents.as_bytes())
    }

    pub(crate) fn save(&self) {
        // A read-only cache still permits full validation on every run.
        if let Err(error) = write_atomically(&self.path, self.contents.as_bytes()) {
            eprintln!("[geo_rasterizer] could not cache validation: {error:#}");
        }
    }
}

pub(crate) fn sha256(bytes: impl Read) -> Result<String> {
    let mut hasher = Sha256::new();
    hash_into(&mut hasher, bytes)?;
    Ok(hex_lower(&hasher.finalize()))
}

fn hex_lower(bytes: &[u8]) -> String {
    let mut s = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        use std::fmt::Write as _;
        let _ = write!(s, "{b:02x}");
    }
    s
}

fn hash_into(hasher: &mut Sha256, mut reader: impl Read) -> Result<()> {
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = reader.read(&mut buf)?;
        if n == 0 {
            return Ok(());
        }
        hasher.update(&buf[..n]);
    }
}

/// SHA-256 identifying the combined asset this run would produce:
/// the format and display recipe versions (4 LE bytes each), the raw bytes
/// of `geojson_path`, `admin1_path`,
/// every per-namespace file under `registry_dir` (in `Namespace::ALL` order),
/// `policy_path` and `admin2_inputs`, then the asset's `worldview_id`
/// (length-prefixed), in that order.
///
/// `worldview_id` is folded in (length-prefixed) so a bin retagged to a
/// different worldview rebuilds even if the geojson/registry are unchanged.
pub fn compute_provenance_hash(
    geojson_path: &Path,
    admin1_path: &Path,
    registry_dir: &Path,
    policy_path: &Path,
    admin2_inputs: &[PathBuf],
    worldview_id: &str,
) -> Result<[u8; 32]> {
    let mut hasher = Sha256::new();
    hasher.update(geo_data_format::GEO_DATA_VERSION.to_le_bytes());
    hasher.update(DISPLAY_RECIPE_VERSION.to_le_bytes());
    let registry_files = Namespace::ALL.map(|ns| registry_dir.join(ns.file_name()));
    let paths = [geojson_path, admin1_path]
        .into_iter()
        .chain(registry_files.iter().map(PathBuf::as_path))
        .chain([policy_path])
        .chain(admin2_inputs.iter().map(PathBuf::as_path));
    for path in paths {
        let file = File::open(path).with_context(|| format!("opening {}", path.display()))?;
        hash_into(&mut hasher, BufReader::new(file))?;
    }
    // Length-prefixed so the id boundary can't collide with the preceding data.
    hasher.update((worldview_id.len() as u32).to_le_bytes());
    hasher.update(worldview_id.as_bytes());
    let out = hasher.finalize();
    let mut hash = [0u8; 32];
    hash.copy_from_slice(&out);
    Ok(hash)
}
