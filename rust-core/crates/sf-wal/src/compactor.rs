//! Binary snapshot compactor (`.sfsnap`) for fast cold start of 100k-stroke notebooks.

use std::fs::File;
use std::io::Write;
use std::path::Path;

use crate::format::{WalFileHeader, WalRecord};
use crate::merge::CrdtWalState;
use crate::reader::recover_wal;
use crate::writer::sync_dir;

/// Writes a compacted `.sfsnap` containing only winning CRDT records (including tombstones).
pub fn write_compacted_snapshot(
    path: &Path,
    notebook_id: [u8; 16],
    created_at_ms: i64,
    state: &CrdtWalState,
) -> Result<usize, String> {
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("create snapshot dir failed: {e}"))?;
        }
    }
    let tmp = path.with_extension("sfsnap.tmp");
    let write_res: Result<usize, String> = (|| {
        let mut file =
            File::create(&tmp).map_err(|e| format!("create tmp snapshot failed: {e}"))?;
        let header = WalFileHeader {
            notebook_id,
            created_at_ms,
            base_clock: state.max_clock(),
            flags: 1, // bit0 = compacted snapshot
        };
        file.write_all(&header.encode())
            .map_err(|e| format!("write snapshot header failed: {e}"))?;
        let mut count = 0usize;
        for rec in state.all_records() {
            rec.validate_frame()?;
            file.write_all(&rec.encode_frame())
                .map_err(|e| format!("write snapshot record failed: {e}"))?;
            count += 1;
        }
        file.sync_all()
            .map_err(|e| format!("sync snapshot failed: {e}"))?;
        Ok(count)
    })();
    let count = match write_res {
        Ok(c) => c,
        Err(err) => {
            let _ = std::fs::remove_file(&tmp);
            return Err(err);
        }
    };
    if let Err(e) = std::fs::rename(&tmp, path) {
        let _ = std::fs::remove_file(&tmp);
        return Err(format!("atomic rename snapshot failed: {e}"));
    }
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            sync_dir(parent)?;
        }
    }
    Ok(count)
}

/// Loads a `.sfsnap` snapshot into a `CrdtWalState`.
pub fn load_snapshot(path: &Path) -> Result<(WalFileHeader, Vec<WalRecord>), String> {
    let report = recover_wal(path, false)?;
    if let Some(offset) = report.corrupted_offset {
        return Err(format!("incomplete snapshot at byte {offset}"));
    }
    Ok((report.header, report.records))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    #[test]
    fn failed_snapshot_rename_cleans_tmp_file() {
        let dir = std::env::temp_dir().join(format!(
            "sf_snap_clean_{}_{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        // Create a directory at the target snapshot path so atomic rename fails cross-platform.
        let target = dir.join("doc.sfsnap");
        std::fs::create_dir_all(&target).unwrap();
        let tmp = target.with_extension("sfsnap.tmp");

        let state = CrdtWalState::new();
        assert!(write_compacted_snapshot(&target, [1; 16], 0, &state).is_err());
        assert!(
            !tmp.exists(),
            "tmp snapshot file must be cleaned on failure"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }
}
