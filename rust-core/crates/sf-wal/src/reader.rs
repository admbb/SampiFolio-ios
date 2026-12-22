//! Crash-safe sequential `.sfwal` reader with automatic torn-tail truncation recovery.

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
    pub max_clock: u64,
}

/// Reads all valid records from `path`, gracefully ignoring & optionally truncating a torn tail.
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
    let mut prefix = [0u8; 8];

    while offset + 8 <= file_len {
        file.seek(SeekFrom::Start(offset))
            .map_err(|e| format!("seek failed: {e}"))?;
        if file.read_exact(&mut prefix).is_err() {
            break;
        }
        let frame_len = u32::from_le_bytes(prefix[0..4].try_into().unwrap()) as usize;
        let expected_crc = u32::from_le_bytes(prefix[4..8].try_into().unwrap());
        if !(OP_HEADER_SIZE..=MAX_FRAME_LEN).contains(&frame_len) {
            break;
        }
        if offset + 8 + frame_len as u64 > file_len {
            break;
        }
        let mut body = vec![0u8; frame_len];
        if file.read_exact(&mut body).is_err() {
            break;
        }
        if crc32c(&body) != expected_crc {
            break;
        }
        let op_hdr = match OpHeader::decode(&body[..OP_HEADER_SIZE]) {
            Ok(h) => h,
            Err(_) => break,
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

    let truncated_tail_bytes = file_len.saturating_sub(offset);
    if truncate_corrupt_tail && truncated_tail_bytes > 0 {
        file.set_len(offset)
            .map_err(|e| format!("truncate torn WAL tail failed: {e}"))?;
        let _ = file.sync_data();
    }

    Ok(RecoveryReport {
        header,
        records,
        valid_bytes: offset,
        truncated_tail_bytes,
        max_clock,
    })
}
