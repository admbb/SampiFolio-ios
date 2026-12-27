//! Crash-safe sequential `.sfwal` reader with automatic torn-tail truncation
//! and explicit mid-file corruption reporting (M4 fix).

use std::fs::{File, OpenOptions};
use std::io::{BufReader, ErrorKind, Read, Seek};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::crc32c::crc32c;
use crate::format::{
    OpHeader, WalFileHeader, WalRecord, MAX_FRAME_LEN, OP_HEADER_SIZE, WAL_HEADER_SIZE,
};

pub struct StreamRecoveryMeta {
    pub header: WalFileHeader,
    pub record_count: usize,
    pub valid_bytes: u64,
    pub truncated_tail_bytes: u64,
    pub corrupted_offset: Option<u64>,
    pub corrupted_reason: Option<String>,
    pub max_clock: u64,
}

pub struct RecoveryReport {
    pub header: WalFileHeader,
    pub records: Vec<WalRecord>,
    pub valid_bytes: u64,
    pub truncated_tail_bytes: u64,
    pub corrupted_offset: Option<u64>,
    pub corrupted_reason: Option<String>,
    pub max_clock: u64,
}

// A damaged length in the middle of a WAL can also claim to extend beyond EOF.
// Never truncate across a recognisable later frame. Bound the work on ambiguous data.
fn check_torn_body(tail: &[u8]) -> Result<(), String> {
    let remaining = tail.len();
    let mut budget = 4 * MAX_FRAME_LEN;
    for start in 0..remaining.saturating_sub(7 + OP_HEADER_SIZE) {
        let prefix = &tail[start..start + 8];
        let len = u32::from_le_bytes(prefix[..4].try_into().unwrap()) as usize;
        if !(OP_HEADER_SIZE..=remaining - start - 8).contains(&len) {
            continue;
        }
        budget = budget
            .checked_sub(len)
            .ok_or("ambiguous WAL tail; original preserved")?;
        let crc = u32::from_le_bytes(prefix[4..].try_into().unwrap());
        if crc32c(&tail[start + 8..start + 8 + len]) == crc {
            return Err("valid WAL frame after broken length; original preserved".into());
        }
    }
    Ok(())
}

/// Streams valid WAL records one by one without retaining superseded history in a `Vec<WalRecord>` (`P1-09`).
pub fn replay_wal_streaming<F>(
    path: &Path,
    truncate_corrupt_tail: bool,
    on_record: F,
) -> Result<StreamRecoveryMeta, String>
where
    F: FnMut(WalRecord) -> Result<(), String>,
{
    let _lease = if truncate_corrupt_tail {
        Some(crate::PathLease::acquire(path)?)
    } else {
        None
    };
    replay_wal_inner(path, truncate_corrupt_tail, on_record)
}

/// Streaming WAL replay when the caller already holds the exclusive `PathLease` for `path`.
pub fn replay_wal_streaming_with_lease<F>(
    path: &Path,
    lease: &crate::PathLease,
    on_record: F,
) -> Result<StreamRecoveryMeta, String>
where
    F: FnMut(WalRecord) -> Result<(), String>,
{
    if !lease.matches(path) {
        return Err("WAL lease does not match target path".into());
    }
    replay_wal_inner(path, true, on_record)
}

/// Reads all valid records from `path`, gracefully handling & optionally truncating a torn tail.
pub fn recover_wal(path: &Path, truncate_corrupt_tail: bool) -> Result<RecoveryReport, String> {
    let mut records = Vec::new();
    let meta = replay_wal_streaming(path, truncate_corrupt_tail, |rec| {
        records.push(rec);
        Ok(())
    })?;
    Ok(RecoveryReport {
        header: meta.header,
        records,
        valid_bytes: meta.valid_bytes,
        truncated_tail_bytes: meta.truncated_tail_bytes,
        corrupted_offset: meta.corrupted_offset,
        corrupted_reason: meta.corrupted_reason,
        max_clock: meta.max_clock,
    })
}

/// Truncating recovery when the caller already holds the exclusive `PathLease` for `path`.
pub fn recover_wal_with_lease(
    path: &Path,
    lease: &crate::PathLease,
) -> Result<RecoveryReport, String> {
    let mut records = Vec::new();
    let meta = replay_wal_streaming_with_lease(path, lease, |rec| {
        records.push(rec);
        Ok(())
    })?;
    Ok(RecoveryReport {
        header: meta.header,
        records,
        valid_bytes: meta.valid_bytes,
        truncated_tail_bytes: meta.truncated_tail_bytes,
        corrupted_offset: meta.corrupted_offset,
        corrupted_reason: meta.corrupted_reason,
        max_clock: meta.max_clock,
    })
}

fn replay_wal_inner<F>(
    path: &Path,
    truncate_corrupt_tail: bool,
    mut on_record: F,
) -> Result<StreamRecoveryMeta, String>
where
    F: FnMut(WalRecord) -> Result<(), String>,
{
    let mut file = OpenOptions::new()
        .read(true)
        .write(truncate_corrupt_tail)
        .open(path)
        .map_err(|e| format!("open WAL failed: {e}"))?;

    let file_len = file
        .metadata()
        .map_err(|e| format!("stat WAL failed: {e}"))?
        .len();

    let mut input = BufReader::with_capacity(128 * 1024, &file);
    let mut hdr_buf = [0u8; WAL_HEADER_SIZE];
    input
        .read_exact(&mut hdr_buf)
        .map_err(|e| format!("read WAL header failed: {e}"))?;
    let header = WalFileHeader::decode(&hdr_buf)?;

    let mut offset = WAL_HEADER_SIZE as u64;
    let mut record_count = 0usize;
    let mut max_clock = header.base_clock;
    let mut corrupted_offset = None;
    let mut corrupted_reason = None;
    let mut prefix = [0u8; 8];

    while offset + 8 <= file_len {
        input
            .read_exact(&mut prefix)
            .map_err(|e| format!("read WAL prefix at {offset}: {e}"))?;
        let frame_len = u32::from_le_bytes(prefix[0..4].try_into().unwrap()) as usize;
        let expected_crc = u32::from_le_bytes(prefix[4..8].try_into().unwrap());
        if !(OP_HEADER_SIZE..=MAX_FRAME_LEN).contains(&frame_len) {
            return Err(format!(
                "invalid frame length {frame_len} at {offset}; WAL preserved"
            ));
        }
        if offset + 8 + frame_len as u64 > file_len {
            let mut tail = vec![0; (file_len - offset - 8) as usize];
            input
                .read_exact(&mut tail)
                .map_err(|e| format!("read torn tail: {e}"))?;
            check_torn_body(&tail)?;
            corrupted_offset = Some(offset);
            corrupted_reason = Some("truncated trailing frame".into());
            break;
        }
        let mut body = vec![0u8; frame_len];
        input
            .read_exact(&mut body)
            .map_err(|e| format!("read WAL body at {offset}: {e}"))?;
        if crc32c(&body) != expected_crc {
            if offset + 8 + frame_len as u64 != file_len {
                return Err(format!("interior WAL CRC error at {offset}; WAL preserved"));
            }
            corrupted_offset = Some(offset);
            check_torn_body(&body)?;
            corrupted_reason = Some("frame CRC32C mismatch".into());
            break;
        }
        let op_hdr = OpHeader::decode(&body[..OP_HEADER_SIZE])
            .map_err(|e| format!("invalid WAL header at {offset}: {e}"))?;
        if op_hdr.op_id.clock > max_clock {
            max_clock = op_hdr.op_id.clock;
        }
        body.drain(..OP_HEADER_SIZE);
        on_record(WalRecord {
            header: op_hdr,
            payload: body,
        })?;
        record_count += 1;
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
        let copy_result = (|| -> Result<(), String> {
            // Read the exact handle that was scanned, even if the path is replaced.
            file.rewind().map_err(|e| e.to_string())?;
            let copied = std::io::copy(&mut file, &mut backup)
                .map_err(|e| format!("copy WAL backup failed: {e}"))?;
            if copied != file_len || file.metadata().map_err(|e| e.to_string())?.len() != file_len {
                return Err("WAL changed during recovery".into());
            }
            backup
                .sync_all()
                .map_err(|e| format!("sync WAL backup failed: {e}"))?;
            crate::writer::sync_dir(
                path.parent()
                    .filter(|p| !p.as_os_str().is_empty())
                    .unwrap_or(Path::new(".")),
            )
        })();
        drop(backup);
        if let Err(error) = copy_result {
            let _ = std::fs::remove_file(backup_path);
            return Err(error);
        }
        file.set_len(offset)
            .map_err(|e| format!("truncate torn WAL tail failed: {e}"))?;
        file.sync_all()
            .map_err(|e| format!("sync truncated WAL failed: {e}"))?;
        prune_corrupt_backups(path, &backup_path, 3);
    }

    Ok(StreamRecoveryMeta {
        header,
        record_count,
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
        let generated_suffix = name
            .strip_prefix(&prefix)
            .and_then(|s| s.strip_prefix('.'))
            .and_then(|s| s.split_once('-'))
            .is_some_and(|(time, seq)| {
                [time, seq]
                    .iter()
                    .all(|s| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit()))
            });
        if (name != prefix && !generated_suffix) || !entry.file_type().is_ok_and(|t| t.is_file()) {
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
    fn every_partial_frame_and_bad_tail_crc_preserve_the_prefix() {
        let path = std::env::temp_dir().join(format!("sf-wal-tail-{}.wal", std::process::id()));
        let mut bytes = WalFileHeader {
            notebook_id: [8; 16],
            created_at_ms: -1,
            base_clock: 1,
            flags: 0,
        }
        .encode()
        .to_vec();
        let mut rec = WalRecord {
            header: OpHeader {
                op_id: OpId::new(2, DeviceId::from_seed("tail"), 1),
                target_op_id: 0,
                page_id: [9; 16],
                op_kind: OP_KIND_ERASE_TOMBSTONE,
                payload_encoding: ENCODING_RAW,
                flags: OP_FLAG_TOMBSTONE,
            },
            payload: encode_tombstone_payload("a", 5),
        };
        bytes.extend(rec.encode_frame());
        let valid = bytes.len();
        rec.header.op_id.clock = 3;
        let mut tail = rec.encode_frame();
        for n in 1..tail.len() {
            bytes.truncate(valid);
            bytes.extend(&tail[..n]);
            std::fs::write(&path, &bytes).unwrap();
            let report = recover_wal(&path, false).unwrap();
            assert_eq!(report.valid_bytes, valid as u64);
            assert_eq!(report.max_clock, 2);
            assert_eq!(report.truncated_tail_bytes, n as u64);
            assert_eq!(std::fs::read(&path).unwrap(), bytes);
        }
        bytes.truncate(valid);
        tail[8] ^= 1;
        bytes.extend(tail);
        std::fs::write(&path, &bytes).unwrap();
        let report = recover_wal(&path, true).unwrap();
        assert_eq!(report.records.len(), 1);
        assert_eq!(std::fs::read(&path).unwrap(), bytes[..valid]);
        let backup = path.with_extension("wal.corrupt-backup");
        assert_eq!(std::fs::read(&backup).unwrap(), bytes);
        std::fs::remove_file(backup).unwrap();
        std::fs::remove_file(path).unwrap();
    }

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

        let damaged = dir.join("middle.wal");
        let mut bytes = hdr.encode().to_vec();
        let mut invalid = rec.encode_frame();
        invalid[4] ^= 1;
        bytes.extend(invalid);
        bytes.extend(rec.encode_frame());
        std::fs::write(&damaged, &bytes).unwrap();
        assert!(recover_wal(&damaged, true).is_err());
        assert_eq!(std::fs::read(&damaged).unwrap(), bytes);
        let mut wrong_length = bytes.clone();
        wrong_length[WAL_HEADER_SIZE..WAL_HEADER_SIZE + 4]
            .copy_from_slice(&(MAX_FRAME_LEN as u32).to_le_bytes());
        std::fs::write(&damaged, &wrong_length).unwrap();
        assert!(recover_wal(&damaged, true).is_err());
        assert_eq!(std::fs::read(&damaged).unwrap(), wrong_length);
        bytes.truncate(bytes.len() - rec.encode_frame().len());
        std::fs::write(&damaged, &bytes).unwrap();
        assert!(crate::compactor::load_snapshot(&damaged).is_err());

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

        let unrelated = dir.join("data.wal.corrupt-backup.notes");
        std::fs::write(&unrelated, b"keep").unwrap();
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
        assert_eq!(std::fs::read(&unrelated).unwrap(), b"keep");
        std::fs::remove_file(unrelated).unwrap();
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
