//! Crash-safe sequential `.sfwal` reader with automatic torn-tail truncation
//! and explicit mid-file corruption reporting (M4 fix).

use std::fs::OpenOptions;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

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
        let mut backup_path = path.as_os_str().to_os_string();
        backup_path.push(".corrupt-backup");
        let mut backup = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&backup_path)
            .map_err(|e| format!("create WAL backup failed: {e}"))?;
        let mut original = OpenOptions::new()
            .read(true)
            .open(path)
            .map_err(|e| format!("open WAL backup source failed: {e}"))?;
        std::io::copy(&mut original, &mut backup)
            .map_err(|e| format!("copy WAL backup failed: {e}"))?;
        backup
            .sync_all()
            .map_err(|e| format!("sync WAL backup failed: {e}"))?;
        file.set_len(offset)
            .map_err(|e| format!("truncate torn WAL tail failed: {e}"))?;
        let _ = file.sync_data();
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
