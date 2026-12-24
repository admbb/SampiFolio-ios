//! Crash-safe sequential `.sfwal` reader with automatic torn-tail truncation
//! and explicit mid-file corruption reporting (M4 fix).

use std::fs::{File, OpenOptions};
use std::io::{ErrorKind, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::crc32c::crc32c;
use crate::format::{
    OpHeader, WalFileHeader, WalRecord, MAX_FRAME_LEN, OP_HEADER_SIZE, WAL_HEADER_SIZE,
};

pub struct RecoveryReport {
    pub header: WalFileHeader,
    pub records: Vec<WalRecord>,
    pub valid_bytes: u64,
    pub truncated_tail_bytes: u64,
    pub corrupted_offset: Option<u64>,
    pub corrupted_reason: Option<String>,
    pub max_clock: u64,
}

/// Reads all valid records from `path`, gracefully handling & optionally truncating a torn tail.
pub fn recover_wal(path: &Path, truncate_corrupt_tail: bool) -> Result<RecoveryReport, String> {
    let mut file = OpenOptions::new()
        .read(true)
        .write(truncate_corrupt_tail)
        .open(path)
        .map_err(|e| format!("open WAL failed: {e}"))?;

    let file_len = file
        .metadata()
        .map_err(|e| format!("stat WAL failed: {e}"))?
        .len();

    let mut hdr_buf = [0u8; WAL_HEADER_SIZE];
    file.read_exact(&mut hdr_buf)
        .map_err(|e| format!("read WAL header failed: {e}"))?;
    let header = WalFileHeader::decode(&hdr_buf)?;

    let mut offset = WAL_HEADER_SIZE as u64;
    let mut records = Vec::new();
    let mut max_clock = header.base_clock;
    let mut corrupted_offset = None;
    let mut corrupted_reason = None;
    let mut prefix = [0u8; 8];

    while offset + 8 <= file_len {
        file.seek(SeekFrom::Start(offset))
            .map_err(|e| format!("seek failed: {e}"))?;
        if file.read_exact(&mut prefix).is_err() {
            corrupted_offset = Some(offset);
            corrupted_reason = Some("short frame prefix read".into());
            break;
        }
        let frame_len = u32::from_le_bytes(prefix[0..4].try_into().unwrap()) as usize;
        let expected_crc = u32::from_le_bytes(prefix[4..8].try_into().unwrap());
        if !(OP_HEADER_SIZE..=MAX_FRAME_LEN).contains(&frame_len) {
            corrupted_offset = Some(offset);
            corrupted_reason = Some(format!("invalid frame length {frame_len}"));
            break;
        }
        if offset + 8 + frame_len as u64 > file_len {
            corrupted_offset = Some(offset);
            corrupted_reason = Some("truncated trailing frame".into());
            break;
        }
        let mut body = vec![0u8; frame_len];
        if file.read_exact(&mut body).is_err() {
            corrupted_offset = Some(offset);
            corrupted_reason = Some("short frame body read".into());
            break;
        }
        if crc32c(&body) != expected_crc {
            corrupted_offset = Some(offset);
            corrupted_reason = Some("frame CRC32C mismatch".into());
            break;
        }
        let op_hdr = match OpHeader::decode(&body[..OP_HEADER_SIZE]) {
            Ok(h) => h,
            Err(e) => {
                corrupted_offset = Some(offset);
                corrupted_reason = Some(e);
                break;
            }
        };
        if op_hdr.op_id.clock > max_clock {
            max_clock = op_hdr.op_id.clock;
        }
        records.push(WalRecord {
            header: op_hdr,
            payload: body[OP_HEADER_SIZE..].to_vec(),
        });
        offset += 8 + frame_len as u64;
    }

    if offset < file_len && corrupted_offset.is_none() {
        corrupted_offset = Some(offset);
        corrupted_reason = Some("incomplete trailing header bytes".into());
    }

    let truncated_tail_bytes = file_len.saturating_sub(offset);
    if truncate_corrupt_tail && truncated_tail_bytes > 0 {
        // Preserve the complete original before any destructive recovery.
        // Keep `<wal>.corrupt-backup` for the first recovery; fall back to unique
        // timestamp/sequence suffixes so repeated torn-tail crashes never wedge recovery.
        let (backup_path, mut backup) = open_unique_corrupt_backup(path)?;
        let mut original = OpenOptions::new()
            .read(true)
            .open(path)
            .map_err(|e| format!("open WAL backup source failed: {e}"))?;
        std::io::copy(&mut original, &mut backup)
            .map_err(|e| format!("copy WAL backup failed: {e}"))?;
        backup
            .sync_all()
            .map_err(|e| format!("sync WAL backup failed: {e}"))?;
        drop(backup);
        drop(original);
        prune_corrupt_backups(path, &backup_path, 3);
        file.set_len(offset)
            .map_err(|e| format!("truncate torn WAL tail failed: {e}"))?;
        file.sync_data()
            .map_err(|e| format!("sync truncated WAL failed: {e}"))?;
    }

    Ok(RecoveryReport {
        header,
        records,
        valid_bytes: offset,
        truncated_tail_bytes,
        corrupted_offset,
        corrupted_reason,
        max_clock,
    })
}

fn open_unique_corrupt_backup(path: &Path) -> Result<(PathBuf, File), String> {
    let mut base = path.as_os_str().to_os_string();
    base.push(".corrupt-backup");
    let primary = PathBuf::from(&base);
    match OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&primary)
    {
        Ok(file) => return Ok((primary, file)),
        Err(e) if e.kind() == ErrorKind::AlreadyExists => {}
        Err(e) => return Err(format!("create WAL backup failed: {e}")),
    }
    let ts_ms = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);
    for seq in 0..1024u32 {
        let mut candidate_os = base.clone();
        candidate_os.push(format!(".{ts_ms}-{seq}"));
        let candidate = PathBuf::from(candidate_os);
        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate)
        {
            Ok(file) => return Ok((candidate, file)),
            Err(e) if e.kind() == ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(format!("create WAL backup failed: {e}")),
        }
    }
    Err("create WAL backup failed: too many backup name collisions".into())
}

fn prune_corrupt_backups(wal_path: &Path, keep_newest: &Path, max_keep: usize) {
    let Some(parent) = wal_path.parent() else {
        return;
    };
    let Some(file_name) = wal_path.file_name().and_then(|s| s.to_str()) else {
        return;
    };
    let prefix = format!("{file_name}.corrupt-backup");
    let Ok(entries) = std::fs::read_dir(parent) else {
        return;
    };
    let mut others: Vec<(SystemTime, String, PathBuf)> = Vec::new();
    for entry in entries.flatten() {
        let candidate = entry.path();
        if candidate == keep_newest {
            continue;
        }
        let name = entry.file_name().to_string_lossy().into_owned();
        if !name.starts_with(&prefix) {
            continue;
        }
        let mtime = entry
            .metadata()
            .and_then(|m| m.modified())
            .unwrap_or(UNIX_EPOCH);
        others.push((mtime, name, candidate));
    }
    let keep_others = max_keep.saturating_sub(1);
    if others.len() <= keep_others {
        return;
    }
    // Sort newest first; always preserve `keep_newest` regardless of filesystem mtime granularity.
    others.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| b.1.cmp(&a.1)));
    for (_, _, old_path) in others.into_iter().skip(keep_others) {
        let _ = std::fs::remove_file(old_path);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::format::{
        encode_tombstone_payload, OpHeader, ENCODING_RAW, OP_FLAG_TOMBSTONE,
        OP_KIND_ERASE_TOMBSTONE,
    };
    use sf_protocol::crdt::{DeviceId, OpId};
    use std::io::Write;

    #[test]
    fn repeated_torn_tail_recovery_creates_unique_backups() {
        let dir = std::env::temp_dir().join(format!(
            "sf_wal_repeat_recover_{}_{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let wal_path = dir.join("data.wal");
        let hdr = WalFileHeader {
            notebook_id: [7; 16],
            created_at_ms: 1,
            base_clock: 0,
            flags: 0,
        };
        let rec = WalRecord {
            header: OpHeader {
                op_id: OpId::new(1, DeviceId::from_bytes([1; 16]), 0),
                target_op_id: 0,
                page_id: [2; 16],
                op_kind: OP_KIND_ERASE_TOMBSTONE,
                payload_encoding: ENCODING_RAW,
                flags: OP_FLAG_TOMBSTONE,
            },
            payload: encode_tombstone_payload("s1", 10),
        };
        let mut f = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .open(&wal_path)
            .unwrap();
        f.write_all(&hdr.encode()).unwrap();
        f.write_all(&rec.encode_frame()).unwrap();
        f.flush().unwrap();
        drop(f);
        let valid_len = wal_path.metadata().unwrap().len();

        // First torn tail -> creates `<wal>.corrupt-backup`.
        OpenOptions::new()
            .append(true)
            .open(&wal_path)
            .unwrap()
            .write_all(&[9, 8, 7])
            .unwrap();
        let r1 = recover_wal(&wal_path, true).unwrap();
        assert_eq!(r1.truncated_tail_bytes, 3);
        assert_eq!(wal_path.metadata().unwrap().len(), valid_len);
        assert!(dir.join("data.wal.corrupt-backup").exists());

        // Second torn tail -> must succeed with a unique suffixed backup.
        OpenOptions::new()
            .append(true)
            .open(&wal_path)
            .unwrap()
            .write_all(&[6, 5, 4, 3])
            .unwrap();
        let r2 = recover_wal(&wal_path, true).unwrap();
        assert_eq!(r2.truncated_tail_bytes, 4);
        assert_eq!(wal_path.metadata().unwrap().len(), valid_len);
        let backups: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| {
                e.file_name()
                    .to_string_lossy()
                    .starts_with("data.wal.corrupt-backup")
            })
            .collect();
        assert_eq!(backups.len(), 2);

        // Recover 3 more times (5 total) -> backup count must stay capped at 3.
        for extra in 0..3u8 {
            OpenOptions::new()
                .append(true)
                .open(&wal_path)
                .unwrap()
                .write_all(&[1, 2, extra])
                .unwrap();
            let r = recover_wal(&wal_path, true).unwrap();
            assert_eq!(r.truncated_tail_bytes, 3);
            assert_eq!(wal_path.metadata().unwrap().len(), valid_len);
        }
        let backups_after: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| {
                e.file_name()
                    .to_string_lossy()
                    .starts_with("data.wal.corrupt-backup")
            })
            .collect();
        assert!(
            backups_after.len() <= 3,
            "expected <= 3 backups, got {}",
            backups_after.len()
        );

        let _ = std::fs::remove_dir_all(&dir);
    }
}
