//! Non-blocking background WAL writer thread performing batched sequential appends.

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
            let _ = file.sync_data();
        }

        let (tx, rx) = mpsc::channel::<WriterMsg>();
        let handle = thread::Builder::new()
            .name("sf-wal-writer".into())
            .spawn(move || {
                let mut batch = Vec::with_capacity(16 * 1024);
                while let Ok(msg) = rx.recv() {
                    match msg {
                        WriterMsg::Append(rec) => {
                            batch.extend_from_slice(&rec.encode_frame());
                            // Coalesce immediately available queued ops into one write syscall.
                            while let Ok(extra) = rx.try_recv() {
                                match extra {
                                    WriterMsg::Append(r) => {
                                        batch.extend_from_slice(&r.encode_frame());
                                    }
                                    WriterMsg::Flush(ack) => {
                                        let res = write_and_sync(&mut file, &mut batch);
                                        let _ = ack.send(res);
                                    }
                                    WriterMsg::Shutdown => {
                                        let _ = write_and_sync(&mut file, &mut batch);
                                        return;
                                    }
                                }
                            }
                            let _ = file.write_all(&batch);
                            batch.clear();
                        }
                        WriterMsg::Flush(ack) => {
                            let res = write_and_sync(&mut file, &mut batch);
                            let _ = ack.send(res);
                        }
                        WriterMsg::Shutdown => {
                            let _ = write_and_sync(&mut file, &mut batch);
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
            .map_err(|_| "WAL writer channel closed".into())
    }

    /// Flushes and fsyncs all previously enqueued records.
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

fn write_and_sync(file: &mut File, batch: &mut Vec<u8>) -> Result<(), String> {
    if !batch.is_empty() {
        file.write_all(batch)
            .map_err(|e| format!("WAL write failed: {e}"))?;
        batch.clear();
    }
    file.sync_data()
        .map_err(|e| format!("WAL sync_data failed: {e}"))
}
