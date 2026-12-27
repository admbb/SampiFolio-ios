//! Binary wire encoding for `.sfwal` file header, 64-byte `OpHeader`,
//! and ZigZag delta-quantized stroke point compression.

use sf_protocol::crdt::{DeviceId, OpId};
use sf_protocol::model::{InkStroke, PenNibStyle, StrokePoint, ToolType};

use crate::crc32c::crc32c;

pub const WAL_MAGIC: [u8; 4] = *b"SFWL";
pub const WAL_FORMAT_VERSION: u32 = 1;
pub const WAL_HEADER_SIZE: usize = 64;
pub const OP_HEADER_SIZE: usize = 64;
pub const MAX_FRAME_LEN: usize = 16 * 1024 * 1024;

pub const OP_KIND_ADD_STROKE: u16 = 1;
pub const OP_KIND_ERASE_TOMBSTONE: u16 = 2;
pub const OP_KIND_SPLIT_STROKE: u16 = 3;
pub const OP_KIND_UPSERT_FORMULA: u16 = 4;
pub const OP_KIND_UPSERT_TEXT: u16 = 5;
pub const OP_KIND_UPSERT_IMAGE: u16 = 6;
pub const OP_KIND_UPSERT_GRAPH: u16 = 7;
pub const OP_KIND_UPSERT_GEOGEBRA: u16 = 8;
pub const OP_KIND_UPSERT_TAPE: u16 = 9;
pub const OP_KIND_TRANSFORM_ELEMENTS: u16 = 10;
pub const OP_KIND_UPSERT_PAGE: u16 = 11;
pub const OP_KIND_DELETE_PAGE: u16 = 12;
pub const OP_KIND_REORDER_PAGES: u16 = 13;
pub const OP_KIND_UPDATE_PAPER: u16 = 14;
pub const OP_KIND_UPDATE_NOTEBOOK_META: u16 = 15;

pub const ENCODING_RAW: u16 = 0;
pub const ENCODING_ZIGZAG_STROKE: u16 = 1;
pub const OP_FLAG_TOMBSTONE: u32 = 1 << 0;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct WalFileHeader {
    pub notebook_id: [u8; 16],
    pub created_at_ms: i64,
    pub base_clock: u64,
    pub flags: u32,
}

impl WalFileHeader {
    pub fn encode(&self) -> [u8; WAL_HEADER_SIZE] {
        let mut buf = [0u8; WAL_HEADER_SIZE];
        buf[0..4].copy_from_slice(&WAL_MAGIC);
        buf[4..8].copy_from_slice(&WAL_FORMAT_VERSION.to_le_bytes());
        buf[8..24].copy_from_slice(&self.notebook_id);
        buf[24..32].copy_from_slice(&self.created_at_ms.to_le_bytes());
        buf[32..40].copy_from_slice(&self.base_clock.to_le_bytes());
        buf[40..44].copy_from_slice(&self.flags.to_le_bytes());
        let sum = crc32c(&buf[0..60]);
        buf[60..64].copy_from_slice(&sum.to_le_bytes());
        buf
    }

    pub fn decode(buf: &[u8]) -> Result<Self, String> {
        if buf.len() < WAL_HEADER_SIZE {
            return Err("truncated WAL header".into());
        }
        if buf[0..4] != WAL_MAGIC {
            return Err("invalid WAL magic".into());
        }
        let ver = u32::from_le_bytes(buf[4..8].try_into().unwrap());
        if ver != WAL_FORMAT_VERSION {
            return Err(format!("unsupported WAL version {ver}"));
        }
        let expected = u32::from_le_bytes(buf[60..64].try_into().unwrap());
        if crc32c(&buf[0..60]) != expected {
            return Err("WAL header CRC32C mismatch".into());
        }
        let mut notebook_id = [0u8; 16];
        notebook_id.copy_from_slice(&buf[8..24]);
        Ok(Self {
            notebook_id,
            created_at_ms: i64::from_le_bytes(buf[24..32].try_into().unwrap()),
            base_clock: u64::from_le_bytes(buf[32..40].try_into().unwrap()),
            flags: u32::from_le_bytes(buf[40..44].try_into().unwrap()),
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct OpHeader {
    pub op_id: OpId,
    pub target_op_id: u64,
    pub page_id: [u8; 16],
    pub op_kind: u16,
    pub payload_encoding: u16,
    pub flags: u32,
}

impl OpHeader {
    pub fn encode(&self) -> [u8; OP_HEADER_SIZE] {
        let mut buf = [0u8; OP_HEADER_SIZE];
        buf[0..16].copy_from_slice(&self.op_id.device_id.0);
        buf[16..24].copy_from_slice(&self.op_id.clock.to_le_bytes());
        buf[24..32].copy_from_slice(&self.op_id.seq.to_le_bytes());
        buf[32..40].copy_from_slice(&self.target_op_id.to_le_bytes());
        buf[40..56].copy_from_slice(&self.page_id);
        buf[56..58].copy_from_slice(&self.op_kind.to_le_bytes());
        buf[58..60].copy_from_slice(&self.payload_encoding.to_le_bytes());
        buf[60..64].copy_from_slice(&self.flags.to_le_bytes());
        buf
    }

    pub fn decode(buf: &[u8]) -> Result<Self, String> {
        if buf.len() < OP_HEADER_SIZE {
            return Err("truncated OpHeader".into());
        }
        let mut dev = [0u8; 16];
        dev.copy_from_slice(&buf[0..16]);
        let clock = u64::from_le_bytes(buf[16..24].try_into().unwrap());
        let seq = u64::from_le_bytes(buf[24..32].try_into().unwrap());
        let target_op_id = u64::from_le_bytes(buf[32..40].try_into().unwrap());
        let mut page_id = [0u8; 16];
        page_id.copy_from_slice(&buf[40..56]);
        let op_kind = u16::from_le_bytes(buf[56..58].try_into().unwrap());
        let payload_encoding = u16::from_le_bytes(buf[58..60].try_into().unwrap());
        let flags = u32::from_le_bytes(buf[60..64].try_into().unwrap());
        Ok(Self {
            op_id: OpId::new(clock, DeviceId::from_bytes(dev), seq),
            target_op_id,
            page_id,
            op_kind,
            payload_encoding,
            flags,
        })
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WalRecord {
    pub header: OpHeader,
    pub payload: Vec<u8>,
}

impl WalRecord {
    pub(crate) fn validate_frame(&self) -> Result<(), String> {
        if self.payload.len() > MAX_FRAME_LEN - OP_HEADER_SIZE {
            return Err("WAL frame exceeds size limit".into());
        }
        let key = element_id(&self.payload)?;
        match self.header.op_kind {
            OP_KIND_UPSERT_PAGE | OP_KIND_DELETE_PAGE if key != RESERVED_PAGE_ELEMENT_ID => {
                return Err("invalid page metadata key".into());
            }
            OP_KIND_UPDATE_NOTEBOOK_META if key != RESERVED_DOC_ELEMENT_ID => {
                return Err("invalid document metadata key".into());
            }
            OP_KIND_ADD_STROKE if key.starts_with('$') => {
                return Err("reserved stroke key".into());
            }
            OP_KIND_ADD_STROKE if self.header.flags & OP_FLAG_TOMBSTONE == 0 => {
                decode_stroke_payload(&self.payload)?;
            }
            OP_KIND_UPSERT_PAGE if self.header.flags & OP_FLAG_TOMBSTONE == 0 => {
                decode_page_payload(&self.payload)?;
            }
            OP_KIND_UPDATE_NOTEBOOK_META if self.header.flags & OP_FLAG_TOMBSTONE == 0 => {
                decode_notebook_meta_payload(&self.payload)?;
            }
            _ if self.header.payload_encoding == ENCODING_ZIGZAG_STROKE => {
                decode_stroke_payload(&self.payload)?;
            }
            _ => {}
        }
        Ok(())
    }

    pub fn encode_frame(&self) -> Vec<u8> {
        let mut out = Vec::new();
        self.append_frame(&mut out);
        out
    }

    pub(crate) fn append_frame(&self, out: &mut Vec<u8>) {
        let start = out.len();
        let frame_len = OP_HEADER_SIZE + self.payload.len();
        out.reserve(8 + frame_len);
        out.extend_from_slice(&(frame_len as u32).to_le_bytes());
        let hdr = self.header.encode();
        out.extend_from_slice(&[0; 4]);
        out.extend_from_slice(&hdr);
        out.extend_from_slice(&self.payload);
        let sum = crc32c(&out[start + 8..]);
        out[start + 4..start + 8].copy_from_slice(&sum.to_le_bytes());
    }
}

fn write_varint_u64(mut v: u64, out: &mut Vec<u8>) {
    while v >= 0x80 {
        out.push(((v as u8) & 0x7f) | 0x80);
        v >>= 7;
    }
    out.push(v as u8);
}

fn read_varint_u64(data: &[u8], pos: &mut usize) -> Result<u64, String> {
    let mut result = 0u64;
    let mut shift = 0u32;
    loop {
        let byte = *data.get(*pos).ok_or("truncated varint")?;
        *pos += 1;
        if shift == 63 && byte & 0x7e != 0 {
            return Err("varint overflow".into());
        }
        result |= ((byte & 0x7f) as u64) << shift;
        if byte & 0x80 == 0 {
            return Ok(result);
        }
        shift += 7;
        if shift >= 64 {
            return Err("varint overflow".into());
        }
    }
}

#[inline]
fn zigzag_encode(n: i64) -> u64 {
    ((n << 1) ^ (n >> 63)) as u64
}

#[inline]
fn zigzag_decode(z: u64) -> i64 {
    ((z >> 1) as i64) ^ -((z & 1) as i64)
}

const MAX_WAL_COORD_PT: f64 = 1_000_000.0;
const MAX_POINTS_PER_STROKE: usize = 100_000;
const MAX_WIDTH: f32 = 100_000.0;

#[inline]
fn quantize_wal_coord(v: f32) -> Result<i64, String> {
    let f = f64::from(v);
    if !f.is_finite() || f.abs() > MAX_WAL_COORD_PT {
        return Err("invalid stroke coordinate in WAL encode".into());
    }
    Ok((f * 100.0).round() as i64)
}

/// Encodes an `InkStroke` payload using quantized ZigZag delta compression (0.01 world-unit precision).
pub fn encode_stroke_payload(stroke: &InkStroke, timestamp_ms: i64) -> Result<Vec<u8>, String> {
    if stroke.points.len() > MAX_POINTS_PER_STROKE
        || !stroke.width.is_finite()
        || stroke.width <= 0.0
        || stroke.width > MAX_WIDTH
        || stroke
            .points
            .iter()
            .any(|p| !(0.0..=200_000.0).contains(&p.half_width))
    {
        return Err("stroke exceeds WAL limits".into());
    }
    let mut out = Vec::with_capacity(64 + stroke.points.len() * 6);
    out.extend_from_slice(&timestamp_ms.to_le_bytes());
    let id_bytes = stroke.id.as_bytes();
    let id_len = u16::try_from(id_bytes.len())
        .map_err(|_| String::from("stroke id exceeds u16::MAX bytes"))?;
    out.extend_from_slice(&id_len.to_le_bytes());
    out.extend_from_slice(id_bytes);
    out.push(stroke.tool as u8);
    out.push(stroke.nib_style as u8);
    out.push(stroke.alpha);
    let mut style_flags = 0u8;
    if stroke.dashed {
        style_flags |= 1;
    }
    if stroke.filled {
        style_flags |= 2;
    }
    if stroke.double_arrow {
        style_flags |= 4;
    }
    // Older readers stop after the four original coordinate streams.
    let has_radii = stroke.points.iter().any(|p| p.half_width > 0.0);
    if has_radii {
        style_flags |= 8;
    }
    out.push(style_flags);
    out.extend_from_slice(&stroke.color_argb.to_le_bytes());
    out.extend_from_slice(&stroke.width.to_le_bytes());
    out.extend_from_slice(&stroke.layer_id.to_le_bytes());
    write_varint_u64(stroke.points.len() as u64, &mut out);

    let (mut px, mut py, mut pp, mut pt) = (0i64, 0i64, 0i64, 0i64);
    for p in &stroke.points {
        let qx = quantize_wal_coord(p.x)?;
        let qy = quantize_wal_coord(p.y)?;
        let qp = if p.pressure.is_finite() {
            (p.pressure * 1000.0).round().clamp(0.0, 1000.0) as i64
        } else {
            500
        };
        let qt = if p.tilt.is_finite() {
            (p.tilt * 1000.0).round().clamp(-6284.0, 6284.0) as i64
        } else {
            0
        };
        let dx = qx
            .checked_sub(px)
            .ok_or_else(|| String::from("WAL x delta overflow"))?;
        let dy = qy
            .checked_sub(py)
            .ok_or_else(|| String::from("WAL y delta overflow"))?;
        let dp = qp
            .checked_sub(pp)
            .ok_or_else(|| String::from("WAL pressure delta overflow"))?;
        let dt = qt
            .checked_sub(pt)
            .ok_or_else(|| String::from("WAL tilt delta overflow"))?;
        write_varint_u64(zigzag_encode(dx), &mut out);
        write_varint_u64(zigzag_encode(dy), &mut out);
        write_varint_u64(zigzag_encode(dp), &mut out);
        write_varint_u64(zigzag_encode(dt), &mut out);
        px = qx;
        py = qy;
        pp = qp;
        pt = qt;
    }
    if has_radii {
        for p in &stroke.points {
            out.extend_from_slice(&p.half_width.to_le_bytes());
        }
    }
    Ok(out)
}

pub fn decode_stroke_payload(data: &[u8]) -> Result<(i64, InkStroke), String> {
    if data.len() < 10 {
        return Err("truncated stroke payload".into());
    }
    let timestamp_ms = i64::from_le_bytes(data[0..8].try_into().unwrap());
    let id_len = u16::from_le_bytes(data[8..10].try_into().unwrap()) as usize;
    let mut pos = 10;
    if pos + id_len + 16 > data.len() {
        return Err("truncated stroke header".into());
    }
    let id = core::str::from_utf8(&data[pos..pos + id_len])
        .map_err(|_| "invalid stroke id utf8")?
        .to_string();
    pos += id_len;
    let tool = ToolType::from_u8(data[pos]);
    let nib_style = PenNibStyle::from_u8(data[pos + 1]);
    let alpha = data[pos + 2];
    let style_flags = data[pos + 3];
    pos += 4;
    let color_argb = u32::from_le_bytes(data[pos..pos + 4].try_into().unwrap());
    let width = f32::from_le_bytes(data[pos + 4..pos + 8].try_into().unwrap());
    if !width.is_finite() || width <= 0.0 || width > MAX_WIDTH {
        return Err("invalid stroke width".into());
    }
    let layer_id = i32::from_le_bytes(data[pos + 8..pos + 12].try_into().unwrap());
    pos += 12;

    let count = usize::try_from(read_varint_u64(data, &mut pos)?)
        .map_err(|_| "stroke point count overflow")?;
    if count > MAX_POINTS_PER_STROKE {
        return Err("stroke point count exceeds limit".into());
    }
    let minimum_bytes = if style_flags & 8 != 0 { 8 } else { 4 };
    if count > (data.len() - pos) / minimum_bytes {
        return Err("truncated stroke points".into());
    }
    // Cap initial allocation to prevent memory amplification from crafted WAL frames (M5 fix).
    let mut points = Vec::with_capacity(count.min(4096));
    let (mut qx, mut qy, mut qp, mut qt) = (0i64, 0i64, 0i64, 0i64);
    for _ in 0..count {
        qx = qx
            .checked_add(zigzag_decode(read_varint_u64(data, &mut pos)?))
            .ok_or("stroke delta overflow")?;
        qy = qy
            .checked_add(zigzag_decode(read_varint_u64(data, &mut pos)?))
            .ok_or("stroke delta overflow")?;
        qp = qp
            .checked_add(zigzag_decode(read_varint_u64(data, &mut pos)?))
            .ok_or("stroke delta overflow")?;
        qt = qt
            .checked_add(zigzag_decode(read_varint_u64(data, &mut pos)?))
            .ok_or("stroke delta overflow")?;
        if !(-100_000_000..=100_000_000).contains(&qx)
            || !(-100_000_000..=100_000_000).contains(&qy)
            || !(0..=1000).contains(&qp)
            || !(-6284..=6284).contains(&qt)
        {
            return Err("stroke point out of range".into());
        }
        points.push(StrokePoint::new(
            qx as f32 * 0.01,
            qy as f32 * 0.01,
            qp as f32 * 0.001,
            qt as f32 * 0.001,
        ));
    }

    if style_flags & 8 != 0 {
        let radii = data
            .get(pos..)
            .filter(|r| r.len() == count * 4)
            .ok_or("invalid radius table")?;
        for (point, bytes) in points.iter_mut().zip(radii.as_chunks::<4>().0) {
            let radius = f32::from_le_bytes(*bytes);
            if !(0.0..=200_000.0).contains(&radius) {
                return Err("invalid nib radius".into());
            }
            point.half_width = radius;
        }
    }
    Ok((
        timestamp_ms,
        InkStroke {
            id,
            tool,
            color_argb,
            width,
            alpha,
            points,
            nib_style,
            dashed: style_flags & 1 != 0,
            filled: style_flags & 2 != 0,
            double_arrow: style_flags & 4 != 0,
            version: 0,
            version_nonce: 0,
            is_deleted: false,
            layer_id,
        },
    ))
}

pub fn encode_tombstone_payload(element_id: &str, timestamp_ms: i64) -> Vec<u8> {
    let bytes = element_id.as_bytes();
    // Preserve the infallible API but never wrap a wire length onto another CRDT key.
    let Ok(len) = u16::try_from(bytes.len()) else {
        return Vec::new();
    };
    let mut out = Vec::with_capacity(10 + bytes.len());
    out.extend_from_slice(&timestamp_ms.to_le_bytes());
    out.extend_from_slice(&len.to_le_bytes());
    out.extend_from_slice(bytes);
    out
}

pub fn decode_element_id_from_payload(payload: &[u8]) -> Result<String, String> {
    element_id(payload).map(str::to_owned)
}

fn element_id(payload: &[u8]) -> Result<&str, String> {
    if payload.len() < 10 {
        return Err("truncated payload".into());
    }
    let id_len = u16::from_le_bytes(payload[8..10].try_into().unwrap()) as usize;
    if id_len == 0 || payload.len() < 10 + id_len {
        return Err("truncated element id".into());
    }
    core::str::from_utf8(&payload[10..10 + id_len]).map_err(|_| "invalid element id utf8".into())
}

/// Reserved CRDT `element_id` for document-level metadata ops (`OP_KIND_UPDATE_NOTEBOOK_META`, N7 fix).
pub const RESERVED_DOC_ELEMENT_ID: &str = "$doc";

/// Encodes document-level metadata (`paper_theme`, `canvas_mode`).
/// Wire layout: `[i64 ts_ms][u16 key_len=4]["$doc"][u8 paper_theme][u8 canvas_mode]`
pub fn encode_notebook_meta_payload(
    paper_theme: u8,
    canvas_mode: u8,
    timestamp_ms: i64,
) -> Vec<u8> {
    let key = RESERVED_DOC_ELEMENT_ID.as_bytes();
    let mut out = Vec::with_capacity(12 + key.len());
    out.extend_from_slice(&timestamp_ms.to_le_bytes());
    out.extend_from_slice(&(key.len() as u16).to_le_bytes());
    out.extend_from_slice(key);
    out.push(paper_theme);
    out.push(canvas_mode);
    out
}

pub fn decode_notebook_meta_payload(payload: &[u8]) -> Result<(i64, u8, u8), String> {
    if payload.len() < 12 {
        return Err("truncated notebook meta payload".into());
    }
    let timestamp_ms = i64::from_le_bytes(payload[0..8].try_into().unwrap());
    let key_len = u16::from_le_bytes(payload[8..10].try_into().unwrap()) as usize;
    let pos = 10 + key_len;
    if payload.len() < pos + 2 {
        return Err("truncated notebook meta body".into());
    }
    Ok((timestamp_ms, payload[pos], payload[pos + 1]))
}

/// Reserved CRDT `element_id` for page-level metadata ops (`$` is forbidden in user `is_safe_id`).
pub const RESERVED_PAGE_ELEMENT_ID: &str = "$page";

/// Encodes a page metadata record (`OP_KIND_UPSERT_PAGE`) so empty pages survive crash recovery (N4 + N4b fix).
/// Wire layout: `[i64 ts_ms][u16 key_len=5]["$page"][u16 page_id_len][page_id_utf8][u8 paper_style][u8 opacity]`
pub fn encode_page_payload(
    page_id: &str,
    paper_style: u8,
    paper_opacity: u8,
    timestamp_ms: i64,
) -> Vec<u8> {
    let key = RESERVED_PAGE_ELEMENT_ID.as_bytes();
    let id_bytes = page_id.as_bytes();
    let Ok(len) = u16::try_from(id_bytes.len()) else {
        return Vec::new();
    };
    let mut out = Vec::with_capacity(14 + key.len() + id_bytes.len());
    out.extend_from_slice(&timestamp_ms.to_le_bytes());
    out.extend_from_slice(&(key.len() as u16).to_le_bytes());
    out.extend_from_slice(key);
    out.extend_from_slice(&len.to_le_bytes());
    out.extend_from_slice(id_bytes);
    out.push(paper_style);
    out.push(paper_opacity.min(100));
    out
}

pub fn decode_page_payload(payload: &[u8]) -> Result<(i64, String, u8, u8), String> {
    if payload.len() < 12 {
        return Err("truncated page payload".into());
    }
    let timestamp_ms = i64::from_le_bytes(payload[0..8].try_into().unwrap());
    let key_len = u16::from_le_bytes(payload[8..10].try_into().unwrap()) as usize;
    let mut pos = 10;
    if payload.len() < pos + key_len + 2 {
        return Err("truncated page key".into());
    }
    pos += key_len;
    let id_len = u16::from_le_bytes(payload[pos..pos + 2].try_into().unwrap()) as usize;
    pos += 2;
    if payload.len() < pos + id_len + 2 {
        return Err("truncated page id".into());
    }
    let id = core::str::from_utf8(&payload[pos..pos + id_len])
        .map(String::from)
        .map_err(|_| "invalid page id utf8")?;
    pos += id_len;
    let paper_style = payload[pos];
    let paper_opacity = payload[pos + 1].min(100);
    Ok((timestamp_ms, id, paper_style, paper_opacity))
}

#[cfg(test)]
mod radius_tests {
    use super::*;
    #[test]
    fn length_overflow_cannot_alias_a_shorter_element() {
        let oversized = "a".repeat(65537);
        assert!(decode_element_id_from_payload(&encode_tombstone_payload(&oversized, 0)).is_err());
        assert!(decode_page_payload(&encode_page_payload(&oversized, 1, 100, 0)).is_err());
        let boundary = "z".repeat(65535);
        assert_eq!(
            decode_element_id_from_payload(&encode_tombstone_payload(&boundary, 1)).unwrap(),
            boundary
        );
        assert_eq!(
            decode_page_payload(&encode_page_payload(&boundary, 1, 100, 1))
                .unwrap()
                .1,
            boundary
        );
    }

    #[test]
    fn radius_extension_is_optional_bounded_and_round_trips() {
        let mut stroke = InkStroke {
            id: "ink".into(),
            tool: ToolType::Pen,
            color_argb: 0xff000000,
            width: 3.0,
            alpha: 255,
            points: vec![StrokePoint::new(2.0, 4.0, 0.5, 1.0)],
            nib_style: PenNibStyle::Calligraphy,
            dashed: false,
            filled: false,
            double_arrow: false,
            version: 0,
            version_nonce: 0,
            is_deleted: false,
            layer_id: 0,
        };
        let old = encode_stroke_payload(&stroke, 0).unwrap();
        assert_eq!(
            decode_stroke_payload(&old).unwrap().1.points[0].half_width,
            0.0
        );
        stroke.points[0].half_width = 1.234;
        let mut raw = encode_stroke_payload(&stroke, 0).unwrap();
        assert_eq!(raw.len(), old.len() + 4);
        assert_eq!(
            decode_stroke_payload(&raw).unwrap().1.points[0].half_width,
            1.234
        );
        raw.truncate(raw.len() - 4);
        assert!(decode_stroke_payload(&raw).is_err());
        raw.extend_from_slice(&f32::NAN.to_le_bytes());
        assert!(decode_stroke_payload(&raw).is_err());
    }

    #[test]
    fn pressure_quantization_clamps_nan_and_out_of_range() {
        let stroke = InkStroke {
            id: "nan".into(),
            tool: ToolType::Pen,
            color_argb: 0xff000000,
            width: 3.0,
            alpha: 255,
            points: vec![
                StrokePoint::new(1.0, 2.0, f32::NAN, f32::NAN),
                StrokePoint::new(3.0, 4.0, -2.0, 99.0),
                StrokePoint::new(5.0, 6.0, 4.0, -99.0),
            ],
            nib_style: PenNibStyle::Fountain,
            dashed: false,
            filled: false,
            double_arrow: false,
            version: 0,
            version_nonce: 0,
            is_deleted: false,
            layer_id: 0,
        };
        let encoded = encode_stroke_payload(&stroke, 0).unwrap();
        let (_, decoded) = decode_stroke_payload(&encoded).unwrap();
        assert!((decoded.points[0].pressure - 0.5).abs() < 1e-3);
        assert!((decoded.points[1].pressure - 0.0).abs() < 1e-3);
        assert!((decoded.points[2].pressure - 1.0).abs() < 1e-3);
    }

    #[test]
    fn rejects_oversized_id_nan_and_extreme_coords() {
        let mut long_id_stroke = InkStroke {
            id: "a".repeat(70_000),
            tool: ToolType::Pen,
            color_argb: 0xff000000,
            width: 3.0,
            alpha: 255,
            points: vec![StrokePoint::new(1.0, 2.0, 0.5, 0.0)],
            nib_style: PenNibStyle::Fountain,
            dashed: false,
            filled: false,
            double_arrow: false,
            version: 0,
            version_nonce: 0,
            is_deleted: false,
            layer_id: 0,
        };
        assert!(encode_stroke_payload(&long_id_stroke, 0).is_err());

        long_id_stroke.id = "nan-coord".into();
        long_id_stroke.points = vec![StrokePoint::new(f32::NAN, 1.0, 0.5, 0.0)];
        assert!(encode_stroke_payload(&long_id_stroke, 0).is_err());

        // Opposite huge finite coordinates must fail without i64 overflow/panic.
        long_id_stroke.id = "extreme".into();
        long_id_stroke.points = vec![
            StrokePoint::new(-1.0e30, 1.0e30, 0.5, 0.0),
            StrokePoint::new(1.0e30, -1.0e30, 0.5, 0.0),
        ];
        assert!(encode_stroke_payload(&long_id_stroke, 0).is_err());

        // Boundary coordinates within decoder range must round-trip cleanly.
        long_id_stroke.points = vec![
            StrokePoint::new(-1_000_000.0, 1_000_000.0, 0.5, 0.0),
            StrokePoint::new(1_000_000.0, -1_000_000.0, 0.5, 0.0),
        ];
        let encoded_ok = encode_stroke_payload(&long_id_stroke, 0).unwrap();
        let (_, decoded_ok) = decode_stroke_payload(&encoded_ok).unwrap();
        assert_eq!(decoded_ok.points.len(), 2);
        assert!((decoded_ok.points[0].x - (-1_000_000.0)).abs() < 0.02);
        assert!((decoded_ok.points[1].y - (-1_000_000.0)).abs() < 0.02);
    }
}
