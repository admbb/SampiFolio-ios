//! Append-only binary CRDT-WAL storage engine (`.sfwal` + `.sfsnap`).
//!
//! Guarantees zero main-thread stutter, crash-safe torn-tail truncation,
//! and conflict-free multi-device merge via `(lamport_clock, device_id, op_id)`.

pub mod compactor;
pub mod crc32c;
pub mod format;
pub mod merge;
pub mod reader;
pub mod writer;
