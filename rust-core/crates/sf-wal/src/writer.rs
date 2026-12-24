//! Non-blocking background WAL writer thread performing batched sequential appends
//! with sticky error reporting and poison latching so silent data loss or writing
//! onto a torn tail cannot happen.

use std::fs::{File, OpenOptions};
use std::io::Write;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Sender};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};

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
    tx: Sender<WriterMsg>,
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
        }

        Self::spawn_with_file(file)
    }

    fn spawn_with_file(mut file: File) -> Result<Self, String> {
        let poisoned = Arc::new(AtomicBool::new(false));
        let last_err = Arc::new(Mutex::new(None));
        let thread_poisoned = Arc::clone(&poisoned);
        let thread_err = Arc::clone(&last_err);

        let (tx, rx) = mpsc::channel::<WriterMsg>();
        let handle = thread::Builder::new()
            .name("sf-wal-writer".into())
            .spawn(move || {
                let mut batch = Vec::with_capacity(16 * 1024);
                let mut local_err: Option<String> = None;

                while let Ok(msg) = rx.recv() {
                    match msg {
                        WriterMsg::Append(rec) => {
                            if thread_poisoned.load(Ordering::Acquire) {
                                continue;
                            }
                            batch.extend_from_slice(&rec.encode_frame());
                            // Coalesce immediately available appends into one write syscall.
                            while let Ok(extra) = rx.try_recv() {
                                match extra {
                                    WriterMsg::Append(r) => {
                                        if !thread_poisoned.load(Ordering::Acquire) {
                                            batch.extend_from_slice(&r.encode_frame());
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
        if self.poisoned.load(Ordering::Acquire) {
            return Err(self
                .last_error()
                .unwrap_or_else(|| String::from("WAL writer poisoned")));
        }
        self.tx
            .send(WriterMsg::Append(record))
            .map_err(|_| String::from("WAL writer channel closed"))
    }

    /// Flushes and fsyncs all previously enqueued records, surfacing any earlier write error.
    pub fn flush(&self) -> Result<(), String> {
        let (ack_tx, ack_rx) = mpsc::channel();
        self.tx
            .send(WriterMsg::Flush(ack_tx))
            .map_err(|_| String::from("WAL writer channel closed"))?;
        ack_rx
            .recv()
            .map_err(|_| String::from("WAL flush ack dropped"))?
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
}
