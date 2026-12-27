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
    let _lease = crate::PathLease::acquire(path)?;
    static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
    let mut name = path.as_os_str().to_owned();
    name.push(format!(
        ".{}.{}.tmp",
        std::process::id(),
        NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    ));
    let tmp = std::path::PathBuf::from(name);
    let file = File::create_new(&tmp).map_err(|e| format!("create tmp snapshot failed: {e}"))?;
    let write_res: Result<usize, String> = (move || {
        let mut file = std::io::BufWriter::with_capacity(128 * 1024, file);
        let header = WalFileHeader {
            notebook_id,
            created_at_ms,
            base_clock: state.max_clock(),
            flags: 1, // bit0 = compacted snapshot
        };
        file.write_all(&header.encode())
            .map_err(|e| format!("write snapshot header failed: {e}"))?;
        let mut count = 0usize;
        let mut frame = Vec::new();
        for rec in state.all_records() {
            rec.validate_frame()?;
            frame.clear();
            rec.append_frame(&mut frame);
            file.write_all(&frame)
                .map_err(|e| format!("write snapshot record failed: {e}"))?;
            count += 1;
        }
        file.flush()
            .map_err(|e| format!("flush snapshot failed: {e}"))?;
        file.get_ref()
            .sync_all()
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
    fn v1_snapshot_fixture_rewrites_byte_for_byte_including_tombstone() {
        // Frozen little-endian header, prefix and tombstone. CRCs independently
        // calculated with the bitwise Castagnoli polynomial, not encode_frame.
        let hex = concat!(
            "5346574c0100000007070707070707070707070707070707d6ffffffffffffff",
            "7b000000000000000100000000000000000000000000000000000000c512dbe1",
            "4d00000005d0c26f030303030303030303030303030303037b00000000000000",
            "0500000000000000000000000000000004040404040404040404040404040404",
            "02000000010000000c000000000000000300616263"
        );
        let fixture: Vec<_> = (0..hex.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&hex[i..i + 2], 16).unwrap())
            .collect();
        let path = std::env::temp_dir().join(format!("sf-v1-{}.sfsnap", std::process::id()));
        std::fs::write(&path, &fixture).unwrap();
        let (header, records) = load_snapshot(&path).unwrap();
        assert_eq!(header.base_clock, 123);
        assert_eq!(header.created_at_ms, -42);
        let mut state = CrdtWalState::new();
        assert_eq!(state.merge_records(records), 1);
        assert_eq!(state.live_records().count(), 0);
        write_compacted_snapshot(&path, [7; 16], -42, &state).unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), fixture);
        std::fs::remove_file(path).unwrap();
    }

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

        let state = CrdtWalState::new();
        assert!(write_compacted_snapshot(&target, [1; 16], 0, &state).is_err());
        let leftover_tmps: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| e.file_name().to_string_lossy().ends_with(".tmp"))
            .collect();
        assert!(
            leftover_tmps.is_empty(),
            "unique tmp snapshot file must be cleaned on failure, found {:?}",
            leftover_tmps
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn concurrent_snapshot_compaction_never_corrupts_or_leaks_tmp() {
        use crate::format::{
            encode_tombstone_payload, OpHeader, ENCODING_RAW, OP_FLAG_TOMBSTONE,
            OP_KIND_ERASE_TOMBSTONE,
        };
        use sf_protocol::crdt::{DeviceId, OpId};
        use std::sync::{Arc, Barrier};

        let dir = std::env::temp_dir().join(format!(
            "sf_snap_r06_{}_{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let target = dir.join("doc.sfsnap");

        let mut state = CrdtWalState::new();
        for clock in 1..=32u64 {
            state.apply(WalRecord {
                header: OpHeader {
                    op_id: OpId::new(clock, DeviceId::from_bytes([3; 16]), 0),
                    target_op_id: 0,
                    page_id: [5; 16],
                    op_kind: OP_KIND_ERASE_TOMBSTONE,
                    payload_encoding: ENCODING_RAW,
                    flags: OP_FLAG_TOMBSTONE,
                },
                payload: encode_tombstone_payload(&format!("s-{clock}"), clock as i64),
            });
        }
        let shared_state = Arc::new(state);
        let barrier = Arc::new(Barrier::new(4));
        let mut handles = Vec::new();
        for _ in 0..4 {
            let t = target.clone();
            let st = Arc::clone(&shared_state);
            let b = Arc::clone(&barrier);
            handles.push(std::thread::spawn(move || {
                b.wait();
                write_compacted_snapshot(&t, [8; 16], 1234, &st)
            }));
        }
        let mut successes = 0usize;
        for h in handles {
            if let Ok(count) = h.join().unwrap() {
                assert_eq!(count, 32);
                successes += 1;
            }
        }
        assert!(successes >= 1, "at least one compaction must succeed");
        let (hdr, records) = load_snapshot(&target).unwrap();
        assert_eq!(hdr.notebook_id, [8; 16]);
        assert_eq!(hdr.base_clock, 32);
        assert_eq!(records.len(), 32);
        let leftover_tmps: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| e.file_name().to_string_lossy().ends_with(".tmp"))
            .collect();
        assert!(leftover_tmps.is_empty());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
