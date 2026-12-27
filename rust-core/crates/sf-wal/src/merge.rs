//! Deterministic conflict-free CRDT log merge (LWW-Element-Set with tombstone preservation).

use std::collections::BTreeMap;

use sf_protocol::crdt::OpId;

use crate::format::{decode_element_id_from_payload, WalRecord, OP_FLAG_TOMBSTONE};

#[derive(Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Debug)]
pub struct ElementKey {
    pub page_id: [u8; 16],
    pub element_id: String,
}

/// Commutative, associative, and idempotent CRDT state folded from one or more `.sfwal` streams.
#[derive(Default, Debug)]
pub struct CrdtWalState {
    latest: BTreeMap<ElementKey, (OpId, WalRecord)>,
    max_clock: u64,
}

impl CrdtWalState {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn max_clock(&self) -> u64 {
        self.max_clock
    }

    pub fn len(&self) -> usize {
        self.latest.len()
    }

    pub fn is_empty(&self) -> bool {
        self.latest.is_empty()
    }

    /// Returns the winning `OpId` currently stored for `key`, if any.
    pub fn latest_op_id(&self, key: &ElementKey) -> Option<OpId> {
        self.latest.get(key).map(|(op, _)| *op)
    }

    /// Merges a single `WalRecord`. Returns `true` if it became the new winning state.
    pub fn apply(&mut self, rec: WalRecord) -> bool {
        if rec.validate_frame().is_err() {
            return false;
        }
        let element_id = match decode_element_id_from_payload(&rec.payload) {
            Ok(id) => id,
            Err(_) => return false,
        };
        self.max_clock = self.max_clock.max(rec.header.op_id.clock);
        let key = ElementKey {
            page_id: rec.header.page_id,
            element_id,
        };
        match self.latest.get(&key) {
            Some((existing_op, _)) if *existing_op >= rec.header.op_id => false,
            _ => {
                let op = rec.header.op_id;
                self.latest.insert(key, (op, rec));
                true
            }
        }
    }

    pub fn merge_records(&mut self, records: impl IntoIterator<Item = WalRecord>) -> usize {
        let mut applied = 0usize;
        for r in records {
            if self.apply(r) {
                applied += 1;
            }
        }
        applied
    }

    /// Returns all live (non-tombstoned) winning records.
    pub fn live_records(&self) -> impl Iterator<Item = &WalRecord> {
        self.latest
            .values()
            .filter(|(_, r)| r.header.flags & OP_FLAG_TOMBSTONE == 0)
            .map(|(_, r)| r)
    }

    /// Returns all winning records including tombstones (for compaction/snapshots).
    pub fn all_records(&self) -> impl Iterator<Item = &WalRecord> {
        self.latest.values().map(|(_, r)| r)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::format::{
        decode_stroke_payload, encode_stroke_payload, encode_tombstone_payload, OpHeader,
        WalFileHeader, ENCODING_RAW, ENCODING_ZIGZAG_STROKE, OP_KIND_ADD_STROKE,
        OP_KIND_ERASE_TOMBSTONE,
    };
    use crate::reader::recover_wal;
    use crate::writer::AsyncWalWriter;
    use sf_protocol::crdt::DeviceId;
    use sf_protocol::model::{InkStroke, PenNibStyle, StrokePoint, ToolType};

    fn sample_stroke(id: &str, x: f32) -> InkStroke {
        InkStroke {
            id: id.into(),
            tool: ToolType::Pen,
            color_argb: 0xFF112233,
            width: 3.0,
            alpha: 255,
            points: vec![
                StrokePoint::new(x, 10.0, 0.5, 0.0),
                StrokePoint::new(x + 12.5, 25.25, 0.75, 0.1),
            ],
            nib_style: PenNibStyle::Fountain,
            dashed: false,
            filled: false,
            double_arrow: false,
            version: 0,
            version_nonce: 0,
            is_deleted: false,
            layer_id: 0,
        }
    }

    #[test]
    fn malformed_keys_do_not_replace_page_metadata() {
        use crate::format::{encode_page_payload, OP_KIND_UPSERT_PAGE, RESERVED_PAGE_ELEMENT_ID};
        let mut state = CrdtWalState::new();
        let mut record = WalRecord {
            header: OpHeader {
                op_id: OpId::new(1, DeviceId::from_seed("page"), 1),
                target_op_id: 0,
                page_id: [2; 16],
                op_kind: OP_KIND_UPSERT_PAGE,
                payload_encoding: ENCODING_RAW,
                flags: 0,
            },
            payload: encode_page_payload("pg", 1, 90, 0),
        };
        assert!(state.apply(record.clone()));
        record.header.op_id.clock = 2;
        record.payload[10] = b'x';
        assert!(!state.apply(record.clone()));
        record.header.op_kind = OP_KIND_ADD_STROKE;
        record.payload =
            encode_stroke_payload(&sample_stroke(RESERVED_PAGE_ELEMENT_ID, 2.0), 0).unwrap();
        assert!(!state.apply(record));
        assert_eq!(state.max_clock(), 1);
        assert_eq!(state.len(), 1);
    }

    #[test]
    fn incomplete_stroke_does_not_displace_winner_or_advance_clock() {
        let mut state = CrdtWalState::new();
        let mut record = WalRecord {
            header: OpHeader {
                op_id: OpId::new(1, DeviceId::from_seed("test"), 0),
                target_op_id: 0,
                page_id: [1; 16],
                op_kind: OP_KIND_ADD_STROKE,
                payload_encoding: ENCODING_ZIGZAG_STROKE,
                flags: 0,
            },
            payload: encode_stroke_payload(&sample_stroke("origin", 0.0), 10).unwrap(),
        };
        assert!(state.apply(record.clone()));
        record.header.op_id.clock = 2;
        record.payload.pop();
        assert!(!state.apply(record));
        assert_eq!(state.max_clock(), 1);
        assert_eq!(state.len(), 1);
    }

    #[test]
    fn wal_append_torn_tail_recovery_and_crdt_merge() {
        let dir = std::env::temp_dir().join(format!("sf_wal_test_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let wal_path = dir.join("device_a.sfwal");
        let nb_id = [7u8; 16];
        let page_id = [1u8; 16];
        let dev_a = DeviceId::from_seed("ipad-a");
        let dev_b = DeviceId::from_seed("android-b");

        let s1 = sample_stroke("stroke-1", 10.0);
        let r1 = WalRecord {
            header: OpHeader {
                op_id: OpId::new(1, dev_a, 1),
                target_op_id: 0,
                page_id,
                op_kind: OP_KIND_ADD_STROKE,
                payload_encoding: ENCODING_ZIGZAG_STROKE,
                flags: 0,
            },
            payload: encode_stroke_payload(&s1, 1000).unwrap(),
        };
        let r2 = WalRecord {
            header: OpHeader {
                op_id: OpId::new(2, dev_a, 2),
                target_op_id: 0,
                page_id,
                op_kind: OP_KIND_ERASE_TOMBSTONE,
                payload_encoding: ENCODING_RAW,
                flags: OP_FLAG_TOMBSTONE,
            },
            payload: encode_tombstone_payload("stroke-2", 1001),
        };

        {
            let writer = AsyncWalWriter::open(
                &wal_path,
                WalFileHeader {
                    notebook_id: nb_id,
                    created_at_ms: 999,
                    base_clock: 0,
                    flags: 0,
                },
            )
            .unwrap();
            writer.append_async(r1.clone()).unwrap();
            writer.append_async(r2.clone()).unwrap();
            writer.flush().unwrap();
        }

        // Simulate crash with a half-written trailing frame.
        {
            use std::io::Write;
            let mut f = std::fs::OpenOptions::new()
                .append(true)
                .open(&wal_path)
                .unwrap();
            f.write_all(&[0x55, 0x00, 0x00, 0x00, 0xde, 0xad, 0xbe])
                .unwrap();
        }

        let report = recover_wal(&wal_path, true).unwrap();
        assert_eq!(report.records.len(), 2);
        assert_eq!(report.truncated_tail_bytes, 7);
        let (_, decoded_s1) = decode_stroke_payload(&report.records[0].payload).unwrap();
        assert_eq!(decoded_s1.id, "stroke-1");
        assert!((decoded_s1.points[1].y - 25.25).abs() < 0.02);

        // Concurrent remote op from device B with lower clock loses to tombstone on stroke-2.
        let r2_old = WalRecord {
            header: OpHeader {
                op_id: OpId::new(1, dev_b, 1),
                target_op_id: 0,
                page_id,
                op_kind: OP_KIND_ADD_STROKE,
                payload_encoding: ENCODING_ZIGZAG_STROKE,
                flags: 0,
            },
            payload: encode_stroke_payload(&sample_stroke("stroke-2", 50.0), 1000).unwrap(),
        };

        // Merge in two different orders -> identical live set!
        let mut ab = CrdtWalState::new();
        ab.merge_records(vec![r1.clone(), r2.clone(), r2_old.clone()]);
        ab.merge_records(vec![r1.clone()]); // idempotent duplicate

        let mut ba = CrdtWalState::new();
        ba.merge_records(vec![r2_old, r2, r1]);

        let live_ab: Vec<_> = ab.live_records().cloned().collect();
        let live_ba: Vec<_> = ba.live_records().cloned().collect();
        assert_eq!(live_ab, live_ba);
        assert_eq!(live_ab.len(), 1);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn stroke_payload_rejects_extreme_values() {
        let mut stroke = sample_stroke("bad", 0.0);
        stroke.points = vec![StrokePoint::new(1_000_001.0, 0.0, 0.5, 0.0)];
        assert!(encode_stroke_payload(&stroke, 0).is_err());

        let mut stroke = sample_stroke("bad", 0.0);
        stroke.width = f32::NAN;
        assert!(encode_stroke_payload(&stroke, 0).is_err());

        // Craft raw wire payloads with out-of-range quantized pressure (1100) and tilt (7000)
        // since `encode_stroke_payload` now clamps finite values to protect the WAL.
        let craft_point_payload = |qx: i64, qy: i64, qp: i64, qt: i64| {
            let zz = |n: i64| ((n << 1) ^ (n >> 63)) as u64;
            let push_varint = |mut v: u64, out: &mut Vec<u8>| {
                while v >= 0x80 {
                    out.push(((v as u8) & 0x7f) | 0x80);
                    v >>= 7;
                }
                out.push(v as u8);
            };
            let mut payload = vec![0u8; 8]; // timestamp
            payload.extend_from_slice(&3u16.to_le_bytes()); // id len
            payload.extend_from_slice(b"bad"); // id
            payload.extend_from_slice(&[0, 0, 255, 0]); // tool/nib/alpha/flags
            payload.extend_from_slice(&0u32.to_le_bytes()); // color
            payload.extend_from_slice(&1.0f32.to_le_bytes()); // width
            payload.extend_from_slice(&0i32.to_le_bytes()); // layer
            push_varint(1, &mut payload); // point count
            push_varint(zz(qx), &mut payload);
            push_varint(zz(qy), &mut payload);
            push_varint(zz(qp), &mut payload);
            push_varint(zz(qt), &mut payload);
            payload
        };
        assert!(decode_stroke_payload(&craft_point_payload(0, 0, 1100, 0)).is_err());
        assert!(decode_stroke_payload(&craft_point_payload(0, 0, 500, 7000)).is_err());
    }

    #[test]
    fn crafted_oversized_stroke_point_count_is_rejected() {
        let mut payload = vec![0u8; 8]; // timestamp
        payload.extend_from_slice(&1u16.to_le_bytes()); // id len
        payload.push(b'x'); // id
        payload.extend_from_slice(&[0, 0, 255, 0]); // tool/nib/alpha/flags
        payload.extend_from_slice(&0u32.to_le_bytes()); // color
        payload.extend_from_slice(&1.0f32.to_le_bytes()); // width
        payload.extend_from_slice(&0i32.to_le_bytes()); // layer
                                                        // varint encoding of 200_000 (> MAX_POINTS_PER_STROKE = 100_000)
        payload.extend_from_slice(&[0xc0, 0x9a, 0x0c]);
        assert!(decode_stroke_payload(&payload).is_err());
    }
}
