//! Non-blocking background WAL writer thread performing batched sequential appends
//! with sticky error reporting so silent data loss cannot happen (H1 fix).

use std::fs::{File, OpenOptions};
use std::io::Write;
use std::path::Path;
use std::sync::mpsc::{self, Sender};
use std::thread::{self, JoinHandle};

use crate::format::{WalFileHeader, WalRecord};

enum WriterMsg {
    Append(WalRecord),
    Flush(mpsc::Sender<Result<(), String>>),
    Shutdown,
}

pub struct AsyncWalWriter {
    tx: Sender<WriterMsg>,
    handle: Option<JoinHandle<()>>,
}

impl AsyncWalWriter {
    /// Opens or creates an append-only `.sfwal` file and spawns the dedicated I/O thread.
    pub fn open(path: &Path, header: WalFileHeader) -> Result<Self, String> {
        let existed = path.exists() && path.metadata().map(|m| m.len() > 0).unwrap_or(false);
        if let Some(parent) = path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| format!("create WAL dir failed: {e}"))?;
            }
        }
        let mut file: File = OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)
            .map_err(|e| format!("open WAL for append failed: {e}"))?;
        if !existed {
            let hdr_bytes = header.encode();
            file.write_all(&hdr_bytes)
                .map_err(|e| format!("write WAL header failed: {e}"))?;
            file.sync_data()
                .map_err(|e| format!("sync WAL header failed: {e}"))?;
        }

        let (tx, rx) = mpsc::channel::<WriterMsg>();
        let handle = thread::Builder::new()
            .name("sf-wal-writer".into())
            .spawn(move || {
                let mut batch = Vec::with_capacity(16 * 1024);
                let mut last_err: Option<String> = None;

                while let Ok(msg) = rx.recv() {
                    match msg {
                        WriterMsg::Append(rec) => {
                            batch.extend_from_slice(&rec.encode_frame());
                            // Coalesce immediately available appends into one write syscall.
                            while let Ok(extra) = rx.try_recv() {
                                match extra {
                                    WriterMsg::Append(r) => {
                                        batch.extend_from_slice(&r.encode_frame());
                                    }
                                    WriterMsg::Flush(ack) => {
                                        let res = flush_with_sticky_err(
                                            &mut file,
                                            &mut batch,
                                            &mut last_err,
                                        );
                                        let _ = ack.send(res);
                                        break;
                                    }
                                    WriterMsg::Shutdown => {
                                        let _ = flush_with_sticky_err(
                                            &mut file,
                                            &mut batch,
                                            &mut last_err,
                                        );
                                        return;
                                    }
                                }
                            }
                            if !batch.is_empty() {
                                if let Err(e) = file.write_all(&batch) {
                                    last_err = Some(format!("WAL write failed: {e}"));
                                }
                                batch.clear();
                            }
                        }
                        WriterMsg::Flush(ack) => {
                            let res = flush_with_sticky_err(&mut file, &mut batch, &mut last_err);
                            let _ = ack.send(res);
                        }
                        WriterMsg::Shutdown => {
                            let _ = flush_with_sticky_err(&mut file, &mut batch, &mut last_err);
                            return;
                        }
                    }
                }
            })
            .map_err(|e| format!("spawn WAL writer thread failed: {e}"))?;

        Ok(Self {
            tx,
            handle: Some(handle),
        })
    }

    /// Enqueues a record for asynchronous append (never blocks on disk I/O).
    #[inline]
    pub fn append_async(&self, record: WalRecord) -> Result<(), String> {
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

fn flush_with_sticky_err(
    file: &mut File,
    batch: &mut Vec<u8>,
    last_err: &mut Option<String>,
) -> Result<(), String> {
    if !batch.is_empty() {
        if let Err(e) = file.write_all(batch) {
            *last_err = Some(format!("WAL write failed: {e}"));
        }
        batch.clear();
    }
    if let Err(e) = file.sync_data() {
        *last_err = Some(format!("WAL sync_data failed: {e}"));
    }
    match last_err.as_ref() {
        Some(err) => Err(err.clone()),
        None => Ok(()),
    }
}
