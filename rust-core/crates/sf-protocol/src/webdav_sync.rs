//! WebDAV incremental WAL & Android `WebDavBackupManager` compatible path helpers.

use crate::crdt::DeviceId;
use crate::mathnote_v2::is_safe_id;

pub fn manifest_remote_path(notebook_id: &str) -> Option<String> {
    if !is_safe_id(notebook_id) {
        return None;
    }
    Some(format!("notebooks/{notebook_id}/manifest.json"))
}

pub fn blob_remote_path(sha256_hex: &str) -> Option<String> {
    if sha256_hex.len() != 64 || !sha256_hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    Some(format!("blobs/{}", sha256_hex.to_ascii_lowercase()))
}

/// Per-device append-only WAL segment path enabling conflict-free WebDAV multi-device sync.
pub fn wal_segment_remote_path(notebook_id: &str, device_id: DeviceId) -> Option<String> {
    if !is_safe_id(notebook_id) {
        return None;
    }
    Some(format!(
        "notebooks/{notebook_id}/wal/{}.sfwal",
        device_id.to_hex()
    ))
}
