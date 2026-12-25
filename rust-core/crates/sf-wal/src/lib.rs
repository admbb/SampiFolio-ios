//! Append-only binary CRDT-WAL storage engine (`.sfwal` + `.sfsnap`).
//!
//! Guarantees zero main-thread stutter, crash-safe torn-tail truncation,
//! and conflict-free multi-device merge via `(lamport_clock, device_id, op_id)`.

pub mod compactor;
pub mod crc32c;
pub mod format;
pub mod merge;
pub mod reader;
pub mod writer;

// A writer owns the path until its worker has drained and closed. Recovery
// and snapshot replacement fail fast instead of racing an append or rename.
use std::{
    collections::HashSet,
    path::{Path, PathBuf},
    sync::{Mutex, OnceLock},
};
static BUSY: OnceLock<Mutex<HashSet<PathBuf>>> = OnceLock::new();

pub struct PathLease(PathBuf);

impl PathLease {
    pub fn canonical_key(path: &Path) -> Result<PathBuf, String> {
        if path.exists() {
            path.canonicalize().map_err(|e| e.to_string())
        } else {
            let absolute = std::path::absolute(path).map_err(|e| e.to_string())?;
            let parent = absolute.parent().ok_or("missing WAL parent")?;
            let canon_parent = if parent.exists() {
                parent.canonicalize().map_err(|e| e.to_string())?
            } else {
                parent.to_path_buf()
            };
            Ok(canon_parent.join(absolute.file_name().ok_or("missing WAL name")?))
        }
    }

    pub fn same_target(a: &Path, b: &Path) -> bool {
        match (Self::canonical_key(a), Self::canonical_key(b)) {
            (Ok(ka), Ok(kb)) => ka == kb,
            _ => a == b,
        }
    }

    pub fn acquire(path: &Path) -> Result<Self, String> {
        let key = Self::canonical_key(path)?;
        let mut busy = BUSY
            .get_or_init(Default::default)
            .lock()
            .map_err(|_| "WAL registry unavailable")?;
        if !busy.insert(key.clone()) {
            return Err("WAL already in use".into());
        }
        Ok(Self(key))
    }

    pub fn matches(&self, path: &Path) -> bool {
        Self::canonical_key(path).is_ok_and(|k| k == self.0)
    }
}

impl Drop for PathLease {
    fn drop(&mut self) {
        if let Some(mut busy) = BUSY.get().and_then(|paths| paths.lock().ok()) {
            busy.remove(&self.0);
        }
    }
}
