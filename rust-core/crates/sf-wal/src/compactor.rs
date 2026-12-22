//! Binary snapshot compactor (`.sfsnap`) for fast cold start of 100k-stroke notebooks.

use std::fs::File;
use std::io::Write;
use std::path::Path;

use crate::format::{WalFileHeader, WalRecord};
use crate::merge::CrdtWalState;
use crate::reader::recover_wal;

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
    let mut file = File::create(&tmp).map_err(|e| format!("create tmp snapshot failed: {e}"))?;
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
        file.write_all(&rec.encode_frame())
            .map_err(|e| format!("write snapshot record failed: {e}"))?;
        count += 1;
    }
    file.sync_all()
        .map_err(|e| format!("sync snapshot failed: {e}"))?;
    drop(file);
    std::fs::rename(&tmp, path).map_err(|e| format!("atomic rename snapshot failed: {e}"))?;
    Ok(count)
}

/// Loads a `.sfsnap` snapshot into a `CrdtWalState`.
pub fn load_snapshot(path: &Path) -> Result<(WalFileHeader, Vec<WalRecord>), String> {
    let report = recover_wal(path, false)?;
    Ok((report.header, report.records))
}
