//! Non-blocking background WAL writer thread performing batched sequential appends
//! with sticky error reporting and poison latching so silent data loss or writing
//! onto a torn tail cannot happen.

use std::fs::{File, OpenOptions};
use std::io::Write;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{self, SyncSender};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use crate::format::{WalFileHeader, WalRecord};

enum WriterMsg {
    Append(WalRecord),
    Flush(mpsc::Sender<Result<(), String>>),
    Shutdown,
}

#[cfg(unix)]
pub(crate) fn sync_dir(dir: &Path) -> Result<(), String> {
    let dir_file = File::open(dir).map_err(|e| format!("open WAL dir for sync failed: {e}"))?;
    dir_file
        .sync_all()
        .map_err(|e| format!("sync WAL dir failed: {e}"))
}

#[cfg(not(unix))]
pub(crate) fn sync_dir(_dir: &Path) -> Result<(), String> {
    Ok(())
}

pub struct AsyncWalWriter {
    tx: SyncSender<WriterMsg>,
    queued_bytes: Arc<AtomicUsize>,
    lease: Option<crate::PathLease>,
    rejected: Mutex<std::collections::BTreeSet<sf_protocol::crdt::OpId>>,
    handle: Option<JoinHandle<()>>,
    poisoned: Arc<AtomicBool>,
    last_err: Arc<Mutex<Option<String>>>,
}

impl AsyncWalWriter {
    /// Opens or creates an append-only `.sfwal` file and spawns the dedicated I/O thread.
    pub fn open(path: &Path, header: WalFileHeader) -> Result<Self, String> {
        if let Some(parent) = path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| format!("create WAL dir failed: {e}"))?;
            }
        }
        let lease = crate::PathLease::acquire(path)?;
        Self::open_with_lease(path, header, lease)
    }

    /// Opens or creates an append-only `.sfwal` file under an already-acquired `PathLease`.
    pub fn open_with_lease(
        path: &Path,
        header: WalFileHeader,
        lease: crate::PathLease,
    ) -> Result<Self, String> {
        if let Some(parent) = path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| format!("create WAL dir failed: {e}"))?;
            }
        }
        if !lease.matches(path) {
            return Err("WAL lease does not match open target".into());
        }
        let mut file: File = OpenOptions::new()
            .create(true)
            .read(true)
            .append(true)
            .open(path)
            .map_err(|e| format!("open WAL for append failed: {e}"))?;
        let is_empty = file
            .metadata()
            .map_err(|e| format!("stat WAL file failed: {e}"))?
            .len()
            == 0;
        if is_empty {
            let hdr_bytes = header.encode();
            file.write_all(&hdr_bytes)
                .map_err(|e| format!("write WAL header failed: {e}"))?;
            file.sync_data()
                .map_err(|e| format!("sync WAL header failed: {e}"))?;
            if let Some(parent) = path.parent() {
                if !parent.as_os_str().is_empty() {
                    sync_dir(parent)?;
                }
            }
        } else {
            // Opening must never silently append behind a damaged tail, or repair
            // an unrelated notebook. Destructive recovery is an explicit operation.
            let meta = crate::reader::replay_wal_streaming(path, false, |_| Ok(()))?;
            if meta.header.notebook_id != header.notebook_id || meta.corrupted_offset.is_some() {
                return Err("WAL identity mismatch or incomplete tail; original preserved".into());
            }
        }

        let mut writer = Self::spawn_with_file(file)?;
        writer.lease = Some(lease);
        Ok(writer)
    }

    /// Drains and joins the background writer thread, returning its `PathLease` without
    /// releasing exclusive ownership of the path (used across atomic compaction rotation).
    pub fn close_keep_lease(mut self) -> Option<crate::PathLease> {
        let _ = self.tx.send(WriterMsg::Shutdown);
        if let Some(h) = self.handle.take() {
            let _ = h.join();
        }
        self.lease.take()
    }

    pub fn spawn_with_file(mut file: File) -> Result<Self, String> {
        let poisoned = Arc::new(AtomicBool::new(false));
        let last_err = Arc::new(Mutex::new(None));
        let thread_poisoned = Arc::clone(&poisoned);
        let thread_err = Arc::clone(&last_err);

        let (tx, rx) = mpsc::sync_channel::<WriterMsg>(4096);
        let queued_bytes = Arc::new(AtomicUsize::new(0));
        let pending = queued_bytes.clone();
        let handle = thread::Builder::new()
            .name("sf-wal-writer".into())
            .spawn(move || {
                let mut batch = Vec::with_capacity(16 * 1024);
                let mut local_err: Option<String> = None;

                let mut deadline: Option<Instant> = None;
                loop {
                    let msg = if let Some(end) = deadline {
                        let remaining = end.saturating_duration_since(Instant::now());
                        if remaining.is_zero() {
                            let _ = flush_with_sticky_err(
                                &mut file,
                                &mut batch,
                                &mut local_err,
                                &thread_poisoned,
                                &thread_err,
                            );
                            deadline = None;
                            continue;
                        }
                        match rx.recv_timeout(remaining) {
                            Ok(msg) => msg,
                            Err(mpsc::RecvTimeoutError::Timeout) => continue,
                            Err(mpsc::RecvTimeoutError::Disconnected) => break,
                        }
                    } else if let Ok(msg) = rx.recv() {
                        msg
                    } else {
                        break;
                    };
                    match msg {
                        WriterMsg::Append(rec) => {
                            pending.fetch_sub(rec.payload.len(), Ordering::Relaxed);
                            if thread_poisoned.load(Ordering::Acquire) {
                                continue;
                            }
                            rec.append_frame(&mut batch);
                            // Coalesce immediately available appends into one write syscall.
                            while batch.len() < 512 * 1024 {
                                let Ok(extra) = rx.try_recv() else { break };
                                match extra {
                                    WriterMsg::Append(r) => {
                                        pending.fetch_sub(r.payload.len(), Ordering::Relaxed);
                                        if !thread_poisoned.load(Ordering::Acquire) {
                                            r.append_frame(&mut batch);
                                        }
                                    }
                                    WriterMsg::Flush(ack) => {
                                        let res = flush_with_sticky_err(
                                            &mut file,
                                            &mut batch,
                                            &mut local_err,
                                            &thread_poisoned,
                                            &thread_err,
                                        );
                                        deadline = None;
                                        let _ = ack.send(res);
                                        break;
                                    }
                                    WriterMsg::Shutdown => {
                                        let _ = flush_with_sticky_err(
                                            &mut file,
                                            &mut batch,
                                            &mut local_err,
                                            &thread_poisoned,
                                            &thread_err,
                                        );
                                        return;
                                    }
                                }
                            }
                            if !batch.is_empty() {
                                if thread_poisoned.load(Ordering::Acquire) {
                                    batch.clear();
                                    continue;
                                }
                                deadline.get_or_insert_with(|| {
                                    Instant::now() + Duration::from_millis(250)
                                });
                                if let Err(e) = file.write_all(&batch) {
                                    mark_poisoned(
                                        &thread_poisoned,
                                        &thread_err,
                                        &mut local_err,
                                        format!("WAL write failed: {e}"),
                                    );
                                }
                                batch.clear();
                            }
                        }
                        WriterMsg::Flush(ack) => {
                            let res = flush_with_sticky_err(
                                &mut file,
                                &mut batch,
                                &mut local_err,
                                &thread_poisoned,
                                &thread_err,
                            );
                            deadline = None;
                            let _ = ack.send(res);
                        }
                        WriterMsg::Shutdown => {
                            let _ = flush_with_sticky_err(
                                &mut file,
                                &mut batch,
                                &mut local_err,
                                &thread_poisoned,
                                &thread_err,
                            );
                            return;
                        }
                    }
                }
            })
            .map_err(|e| format!("spawn WAL writer thread failed: {e}"))?;

        Ok(Self {
            tx,
            queued_bytes,
            lease: None,
            rejected: Mutex::new(Default::default()),
            handle: Some(handle),
            poisoned,
            last_err,
        })
    }

    pub fn is_poisoned(&self) -> bool {
        self.poisoned.load(Ordering::Acquire)
    }

    pub fn last_error(&self) -> Option<String> {
        self.last_err.lock().ok().and_then(|g| g.clone())
    }

    /// Enqueues a record for asynchronous append (never blocks on disk I/O).
    #[inline]
    pub fn append_async(&self, record: WalRecord) -> Result<(), String> {
        let mut missing = self
            .rejected
            .lock()
            .map_err(|_| "WAL rejection state unavailable")?;
        let id = record.header.op_id;
        let result = self.try_append(record);
        if result.is_err() {
            missing.insert(id);
        } else {
            missing.remove(&id);
        }
        result
    }

    /// Enqueues a record transactionally: if rejected (poisoned, frame invalid, >32 MiB queued,
    /// or channel full), returns `Err` without latching an unresolved gap in `rejected`, because
    /// the caller aborts the corresponding in-memory state mutation.
    #[inline]
    pub fn append_transactional(&self, record: WalRecord) -> Result<(), String> {
        self.try_append(record)
    }

    fn try_append(&self, record: WalRecord) -> Result<(), String> {
        if self.poisoned.load(Ordering::Acquire) {
            return Err(self
                .last_error()
                .unwrap_or_else(|| String::from("WAL writer poisoned")));
        }
        record.validate_frame()?;
        let bytes = record.payload.len();
        let mut pending = self.queued_bytes.load(Ordering::Relaxed);
        loop {
            if pending + bytes > 32 * 1024 * 1024 {
                return Err("WAL pending bytes limit reached".into());
            }
            match self.queued_bytes.compare_exchange_weak(
                pending,
                pending + bytes,
                Ordering::Relaxed,
                Ordering::Relaxed,
            ) {
                Ok(_) => break,
                Err(current) => pending = current,
            }
        }
        self.tx.try_send(WriterMsg::Append(record)).map_err(|e| {
            self.queued_bytes.fetch_sub(bytes, Ordering::Relaxed);
            format!("WAL append rejected: {e}")
        })
    }

    /// Flushes and fsyncs all previously enqueued records, surfacing any earlier write error.
    pub fn flush(&self) -> Result<(), String> {
        let missing = self
            .rejected
            .lock()
            .map_err(|_| "WAL rejection state unavailable")?;
        let (ack_tx, ack_rx) = mpsc::channel();
        self.tx
            .send(WriterMsg::Flush(ack_tx))
            .map_err(|_| String::from("WAL writer channel closed"))?;
        let has_gap = !missing.is_empty();
        drop(missing);
        ack_rx
            .recv()
            .map_err(|_| String::from("WAL flush ack dropped"))??;
        if has_gap {
            return Err("WAL contains unresolved rejected operations".into());
        }
        Ok(())
    }
}

impl Drop for AsyncWalWriter {
    fn drop(&mut self) {
        let _ = self.tx.send(WriterMsg::Shutdown);
        if let Some(h) = self.handle.take() {
            let _ = h.join();
        }
    }
}

fn mark_poisoned(
    poisoned: &AtomicBool,
    shared_err: &Mutex<Option<String>>,
    local_err: &mut Option<String>,
    msg: String,
) {
    if local_err.is_none() {
        *local_err = Some(msg.clone());
    }
    if let Ok(mut guard) = shared_err.lock() {
        if guard.is_none() {
            *guard = Some(msg);
        }
    }
    poisoned.store(true, Ordering::Release);
}

fn flush_with_sticky_err(
    file: &mut File,
    batch: &mut Vec<u8>,
    local_err: &mut Option<String>,
    poisoned: &AtomicBool,
    shared_err: &Mutex<Option<String>>,
) -> Result<(), String> {
    if poisoned.load(Ordering::Acquire) {
        batch.clear();
        return Err(local_err
            .clone()
            .unwrap_or_else(|| String::from("WAL writer poisoned")));
    }
    if !batch.is_empty() {
        if let Err(e) = file.write_all(batch) {
            mark_poisoned(
                poisoned,
                shared_err,
                local_err,
                format!("WAL write failed: {e}"),
            );
            batch.clear();
            return Err(local_err.clone().unwrap_or_default());
        }
        batch.clear();
    }
    if let Err(e) = file.sync_data() {
        mark_poisoned(
            poisoned,
            shared_err,
            local_err,
            format!("WAL sync_data failed: {e}"),
        );
        return Err(local_err.clone().unwrap_or_default());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::format::{
        encode_tombstone_payload, OpHeader, ENCODING_RAW, OP_FLAG_TOMBSTONE,
        OP_KIND_ERASE_TOMBSTONE,
    };
    use sf_protocol::crdt::{DeviceId, OpId};
    use std::time::{SystemTime, UNIX_EPOCH};

    fn sample_record(clock: u64) -> WalRecord {
        WalRecord {
            header: OpHeader {
                op_id: OpId::new(clock, DeviceId::from_bytes([1; 16]), 0),
                target_op_id: 0,
                page_id: [2; 16],
                op_kind: OP_KIND_ERASE_TOMBSTONE,
                payload_encoding: ENCODING_RAW,
                flags: OP_FLAG_TOMBSTONE,
            },
            payload: encode_tombstone_payload("s1", clock as i64),
        }
    }

    #[test]
    fn reopen_rejects_foreign_or_damaged_files_without_modifying_them() {
        let path = std::env::temp_dir().join(format!("sf-reopen-{}.wal", std::process::id()));
        let hdr = WalFileHeader {
            notebook_id: [2; 16],
            created_at_ms: 0,
            base_clock: 0,
            flags: 0,
        };
        let mut bytes = hdr.encode().to_vec();
        bytes.extend(sample_record(1).encode_frame());
        std::fs::write(&path, &bytes).unwrap();
        assert!(AsyncWalWriter::open(
            &path,
            WalFileHeader {
                notebook_id: [3; 16],
                ..hdr
            }
        )
        .is_err());
        assert_eq!(std::fs::read(&path).unwrap(), bytes);
        for bad in [vec![1, 2], [bytes.as_slice(), &[8, 9]].concat(), {
            let mut v = bytes.clone();
            v[70] ^= 1;
            v
        }] {
            std::fs::write(&path, &bad).unwrap();
            assert!(AsyncWalWriter::open(&path, hdr).is_err());
            assert_eq!(std::fs::read(&path).unwrap(), bad);
        }
        std::fs::write(&path, &bytes).unwrap();
        let writer = AsyncWalWriter::open(&path, hdr).unwrap();
        writer.append_transactional(sample_record(2)).unwrap();
        writer.flush().unwrap();
        drop(writer);
        bytes.extend(sample_record(2).encode_frame());
        assert_eq!(std::fs::read(&path).unwrap(), bytes);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn rejected_append_is_reported_without_discarding_queued_records() {
        let path = std::env::temp_dir().join(format!(
            "sf-queue-{}-{}.wal",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let writer = AsyncWalWriter::open(
            &path,
            WalFileHeader {
                notebook_id: [4; 16],
                created_at_ms: 0,
                base_clock: 0,
                flags: 0,
            },
        )
        .unwrap();
        assert!(crate::reader::recover_wal(&path, true).is_err());
        writer.append_async(sample_record(1)).unwrap();
        let mut oversized = sample_record(2);
        oversized.payload.resize(crate::format::MAX_FRAME_LEN, 0);
        assert!(writer.append_async(oversized).is_err());
        assert!(writer.flush().is_err());
        assert!(writer.flush().is_err());
        writer.append_async(sample_record(2)).unwrap();
        writer.flush().unwrap();
        drop(writer);
        let recovered = crate::reader::recover_wal(&path, false).unwrap();
        assert_eq!(recovered.records.len(), 2);
        assert_eq!(recovered.max_clock, 2);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn write_failure_latches_poisoned_and_stops_appending() {
        let dir = std::env::temp_dir().join(format!(
            "sf_wal_poison_{}_{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let wal_path = dir.join("readonly.sfwal");
        std::fs::write(&wal_path, b"seed").unwrap();
        let initial_len = wal_path.metadata().unwrap().len();

        let ro_file = File::open(&wal_path).unwrap();
        let writer = AsyncWalWriter::spawn_with_file(ro_file).unwrap();
        assert!(!writer.is_poisoned());

        assert!(writer.append_async(sample_record(1)).is_ok());
        let flush_err = writer.flush();
        assert!(flush_err.is_err());
        assert!(writer.is_poisoned());
        assert!(writer.last_error().is_some());

        // Subsequent appends must fail immediately and never grow the file.
        assert!(writer.append_async(sample_record(2)).is_err());
        assert!(writer.flush().is_err());
        drop(writer);
        assert_eq!(wal_path.metadata().unwrap().len(), initial_len);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn concurrent_append_blocks_truncating_recovery_and_preserves_all_records() {
        let path = std::env::temp_dir().join(format!(
            "sf-wal-r05-{}-{}.wal",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let hdr = WalFileHeader {
            notebook_id: [9; 16],
            created_at_ms: 0,
            base_clock: 0,
            flags: 0,
        };
        let writer = Arc::new(AsyncWalWriter::open(&path, hdr).unwrap());
        // Second writer on the same path must also be rejected while lease is active.
        assert!(AsyncWalWriter::open(&path, hdr).is_err());

        let writer_bg = Arc::clone(&writer);
        let path_bg = path.clone();
        let append_handle = thread::spawn(move || {
            for clock in 1..=64 {
                writer_bg.append_async(sample_record(clock)).unwrap();
            }
        });
        let recover_handle = thread::spawn(move || {
            for _ in 0..16 {
                assert!(crate::reader::recover_wal(&path_bg, true).is_err());
            }
        });
        append_handle.join().unwrap();
        recover_handle.join().unwrap();
        writer.flush().unwrap();
        drop(writer);

        // Conversely, holding a recovery lease blocks opening a new writer.
        let held = crate::PathLease::acquire(&path).unwrap();
        assert!(AsyncWalWriter::open(&path, hdr).is_err());
        let report = crate::reader::recover_wal_with_lease(&path, &held).unwrap();
        assert_eq!(report.records.len(), 64);
        assert_eq!(report.max_clock, 64);
        drop(held);

        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn transactional_append_rejection_does_not_poison_future_flush() {
        let path = std::env::temp_dir().join(format!(
            "sf-wal-tx-{}-{}.wal",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let hdr = WalFileHeader {
            notebook_id: [11; 16],
            created_at_ms: 0,
            base_clock: 0,
            flags: 0,
        };
        let writer = AsyncWalWriter::open(&path, hdr).unwrap();
        let mut oversized = sample_record(1);
        oversized.payload.resize(crate::format::MAX_FRAME_LEN, 0);
        assert!(writer.append_transactional(oversized).is_err());
        writer.flush().unwrap();

        // Simulate queued byte limit exceeded (>32 MiB).
        writer
            .queued_bytes
            .store(32 * 1024 * 1024, Ordering::Relaxed);
        assert!(writer.append_transactional(sample_record(2)).is_err());
        writer.queued_bytes.store(0, Ordering::Relaxed);
        writer.flush().unwrap();

        writer.append_transactional(sample_record(3)).unwrap();
        writer.flush().unwrap();
        drop(writer);

        let recovered = crate::reader::recover_wal(&path, false).unwrap();
        assert_eq!(recovered.records.len(), 1);
        assert_eq!(recovered.max_clock, 3);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn transactional_append_fails_when_writer_poisoned() {
        let dir = std::env::temp_dir().join(format!(
            "sf_wal_tx_poison_{}_{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let wal_path = dir.join("readonly.sfwal");
        std::fs::write(&wal_path, b"seed").unwrap();
        let ro_file = File::open(&wal_path).unwrap();
        let writer = AsyncWalWriter::spawn_with_file(ro_file).unwrap();

        assert!(writer.append_transactional(sample_record(1)).is_ok());
        assert!(writer.flush().is_err());
        assert!(writer.is_poisoned());
        assert!(writer.append_transactional(sample_record(2)).is_err());
        drop(writer);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
