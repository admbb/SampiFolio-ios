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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_preserve_device_identity_and_reject_unsafe_components() {
        let id = DeviceId([0xab; 16]);
        assert_eq!(
            manifest_remote_path("book_1-A").as_deref(),
            Some("notebooks/book_1-A/manifest.json")
        );
        assert_eq!(
            wal_segment_remote_path("book", id).unwrap(),
            format!("notebooks/book/wal/{}.sfwal", "ab".repeat(16))
        );
        assert_eq!(
            blob_remote_path(&"AB".repeat(32)).unwrap(),
            format!("blobs/{}", "ab".repeat(32))
        );
        for bad in ["", "../book", "book/a", "%2F", &"a".repeat(129)] {
            assert!(manifest_remote_path(bad).is_none());
            assert!(wal_segment_remote_path(bad, id).is_none());
        }
        assert!(blob_remote_path(&"g".repeat(64)).is_none());
        assert!(blob_remote_path(&"a".repeat(63)).is_none());
    }
}
