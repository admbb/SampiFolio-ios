//! Thin C-ABI static library bridging Swift/UIKit/Metal 3 to the zero-ARC Rust core.
//!
//! Safety discipline:
//! - Every `#[no_mangle] extern "C"` entry point validates non-null pointers.
//! - Shared `MTLBuffer` pointers registered via `sf_engine_bind_shared_buffers` are written
//!   directly in place (zero copy, zero ARC, zero malloc on the 120Hz render path).

#![allow(clippy::missing_safety_doc)]

use core::ffi::{c_char, CStr};
use core::mem::size_of;
use core::ptr;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::ffi::CString;
use std::fmt::Write as _;
use std::path::Path;

use sf_ink::curve_fit::ActiveStrokeBuffer;
use sf_ink::filter::OneEuroFilter2D;
use sf_ink::live_ribbon::write_live_stroke_ribbon;
use sf_ink::nib::BrushParams;
use sf_ink::ring_buffer::{
    LockFreeInputRing, RawInputSample, SAMPLE_FLAG_ESTIMATED_PATCH, SAMPLE_FLAG_IS_PREDICTED,
    SAMPLE_PHASE_BEGAN, SAMPLE_PHASE_CANCELLED, SAMPLE_PHASE_ENDED, SAMPLE_PHASE_HOVER,
    SAMPLE_PHASE_MOVED,
};
use sf_ink::spatial_index::SpatialIndex;
use sf_ink::undo::{UndoEntry, UndoStack};
use sf_protocol::crdt::{string_id_to_bytes16, DeviceId, LamportGenerator};
use sf_protocol::mathnote_v2::{export_mathnote_v2, import_mathnote_v2};
use sf_protocol::model::{
    argb_to_rgba_f32, CanvasMode, InkStroke, NotebookDoc, PaperStyle, PaperTheme, PenNibStyle,
    PencilGrade, ToolType,
};
use sf_scene::encoder::{encode_tile_scene, write_scene_into_shared_buffers};
use sf_scene::gpu_types::{
    GpuCubicSegment, GpuStyleRecord, GpuTileDescriptor, LiveStrokeVertex, LAYER_STATIC_INK,
    TILE_SIZE_PX,
};
use sf_scene::paper_gen::{A4_LOGICAL_HEIGHT, A4_LOGICAL_WIDTH};
use sf_scene::tile_manager::{select_lod, SparseTileManager, TileKey};
use sf_wal::format::{
    decode_element_id_from_payload, decode_notebook_meta_payload, decode_page_payload,
    decode_stroke_payload, encode_notebook_meta_payload, encode_page_payload,
    encode_stroke_payload, encode_tombstone_payload, OpHeader, WalFileHeader, WalRecord,
    ENCODING_RAW, ENCODING_ZIGZAG_STROKE, OP_FLAG_TOMBSTONE, OP_KIND_ADD_STROKE,
    OP_KIND_ERASE_TOMBSTONE, OP_KIND_UPDATE_NOTEBOOK_META, OP_KIND_UPSERT_PAGE,
};
use sf_wal::merge::CrdtWalState;
use sf_wal::reader::recover_wal;
use sf_wal::writer::AsyncWalWriter;

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct SFEngineConfig {
    pub device_id: [u8; 16],
    pub tile_pool_capacity: u32,
    pub max_live_vertices: u32,
    pub max_compute_cubics: u32,
    pub max_compute_styles: u32,
}
const _: () = assert!(size_of::<SFEngineConfig>() == 32);

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct SFSharedBuffers {
    pub live_vertex_ptr: *mut LiveStrokeVertex,
    pub live_vertex_cap: u32,
    pub _pad0: u32,
    pub cubic_ptr: *mut GpuCubicSegment,
    pub cubic_cap: u32,
    pub _pad1: u32,
    pub style_ptr: *mut GpuStyleRecord,
    pub style_cap: u32,
    pub _pad2: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct SFFrameRequest {
    pub viewport_w: f32,
    pub viewport_h: f32,
    pub camera_offset_x: f32,
    pub camera_offset_y: f32,
    pub camera_scale: f32,
    pub content_scale: f32,
    pub page_index: u32,
    pub timestamp_ns: u64,
}
const _: () = assert!(size_of::<SFFrameRequest>() == 40);

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct SFFrameOutput {
    pub live_vertex_count: u32,
    pub active_stroke_in_flight: u8,
    pub hover_visible: u8,
    pub has_pending_bake: u8,
    pub _pad: u8,
    pub hover_x: f32,
    pub hover_y: f32,
    pub hover_altitude: f32,
    pub target_lod: i32,
    pub total_strokes: u32,
    pub lamport_clock: u64,
}
const _: () = assert!(size_of::<SFFrameOutput>() == 40);

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct SFBakeBatchOutput {
    pub cubic_count: u32,
    pub style_count: u32,
    pub slot_index: u32,
    pub lod_level: i32,
    pub tile_world_origin: [f32; 2],
    pub tile_world_extent: f32,
    pub lod_scale: f32,
    pub page_color: [f32; 4],
    pub rule_color: [f32; 4],
    pub page_index: u32,
    pub tile_x: i32,
    pub tile_y: i32,
    pub truncated_cubics: u32,
    pub has_work: u8,
    pub _pad: [u8; 3],
}

#[repr(C)]
pub struct SFBytesResult {
    pub ptr: *mut u8,
    pub len: usize,
}

#[repr(C)]
pub struct SFStringResult {
    pub ptr: *mut c_char,
    pub ok: bool,
}

pub struct SFEngine {
    input_ring: LockFreeInputRing,
    drain_scratch: Vec<RawInputSample>,
    filter: OneEuroFilter2D,
    active_stroke: ActiveStrokeBuffer,
    brush: BrushParams,
    hover_visible: bool,
    hover_x: f32,
    hover_y: f32,
    hover_altitude: f32,
    active_in_flight: bool,
    doc: NotebookDoc,
    stroke_index_map: HashMap<u64, usize>,
    stroke_id_to_spatial: HashMap<String, u64>,
    next_spatial_id: u64,
    spatial_index: SpatialIndex,
    live_stroke_count: u32,
    tile_manager: SparseTileManager,
    undo_stack: UndoStack,
    lamport: LamportGenerator,
    crdt_state: CrdtWalState,
    wal_writer: Option<AsyncWalWriter>,
    shared: SFSharedBuffers,
    current_page_index: usize,
    indexed_page_index: usize,
    pending_bake_key: Option<TileKey>,
}

impl SFEngine {
    fn new(cfg: SFEngineConfig) -> Self {
        let device_id = DeviceId::from_bytes(cfg.device_id);
        let tile_cap = cfg.tile_pool_capacity.max(32);
        Self {
            input_ring: LockFreeInputRing::new(),
            drain_scratch: Vec::with_capacity(512),
            filter: OneEuroFilter2D::default(),
            active_stroke: ActiveStrokeBuffer::new(),
            brush: BrushParams::default(),
            hover_visible: false,
            hover_x: 0.0,
            hover_y: 0.0,
            hover_altitude: core::f32::consts::FRAC_PI_2,
            active_in_flight: false,
            doc: NotebookDoc::new("default-notebook", "数学讲义"),
            stroke_index_map: HashMap::new(),
            stroke_id_to_spatial: HashMap::new(),
            next_spatial_id: 1,
            spatial_index: SpatialIndex::new(),
            live_stroke_count: 0,
            tile_manager: SparseTileManager::new(tile_cap),
            undo_stack: UndoStack::new(),
            lamport: LamportGenerator::new(device_id, 0, 0),
            crdt_state: CrdtWalState::new(),
            wal_writer: None,
            shared: SFSharedBuffers {
                live_vertex_ptr: ptr::null_mut(),
                live_vertex_cap: 0,
                _pad0: 0,
                cubic_ptr: ptr::null_mut(),
                cubic_cap: 0,
                _pad1: 0,
                style_ptr: ptr::null_mut(),
                style_cap: 0,
                _pad2: 0,
            },
            current_page_index: 0,
            indexed_page_index: 0,
            pending_bake_key: None,
        }
    }

    fn current_page_mut(&mut self) -> &mut sf_protocol::model::NotePage {
        if self.doc.pages.is_empty() {
            self.doc
                .pages
                .push(sf_protocol::model::NotePage::new("page-0"));
        }
        let idx = self.current_page_index.min(self.doc.pages.len() - 1);
        self.current_page_index = idx;
        &mut self.doc.pages[idx]
    }

    fn rebuild_spatial_index(&mut self) {
        self.spatial_index.clear();
        self.stroke_index_map.clear();
        self.stroke_id_to_spatial.clear();
        self.next_spatial_id = 1;
        let mut live_count = 0u32;
        let idx = self
            .current_page_index
            .min(self.doc.pages.len().saturating_sub(1));
        if let Some(page) = self.doc.pages.get(idx) {
            for (pos, stroke) in page.strokes.iter().enumerate() {
                if !stroke.is_deleted {
                    live_count = live_count.saturating_add(1);
                    if let Some(aabb) = stroke.aabb() {
                        let sid = self.next_spatial_id;
                        self.next_spatial_id += 1;
                        self.spatial_index.insert(sid, aabb);
                        self.stroke_index_map.insert(sid, pos);
                        self.stroke_id_to_spatial.insert(stroke.id.clone(), sid);
                    }
                }
            }
        }
        self.live_stroke_count = live_count;
        self.indexed_page_index = idx;
    }

    /// Rebuilds every page's metadata and strokes grouped by `rec.header.page_id` so multi-page
    /// notebooks (including empty pages) NEVER collapse or disappear on WAL recovery (C1 + N4 + N4b).
    fn rebuild_pages_from_crdt(&mut self) {
        let mut page_lookup: HashMap<[u8; 16], usize> = HashMap::new();
        for (idx, page) in self.doc.pages.iter_mut().enumerate() {
            page.strokes.clear();
            page_lookup.insert(string_id_to_bytes16(&page.id), idx);
        }

        let mut grouped: BTreeMap<[u8; 16], Vec<InkStroke>> = BTreeMap::new();
        for rec in self.crdt_state.live_records() {
            match rec.header.op_kind {
                OP_KIND_UPDATE_NOTEBOOK_META => {
                    if let Ok((_, theme_u8, mode_u8)) = decode_notebook_meta_payload(&rec.payload) {
                        self.doc.paper_theme = PaperTheme::from_u8(theme_u8);
                        self.doc.mode = if mode_u8 == 1 {
                            CanvasMode::Infinite
                        } else {
                            CanvasMode::A4Paged
                        };
                    }
                }
                OP_KIND_UPSERT_PAGE => {
                    if let Ok((_, page_id_str, style_u8, opacity)) =
                        decode_page_payload(&rec.payload)
                    {
                        let pid = rec.header.page_id;
                        if let Some(&idx) = page_lookup.get(&pid) {
                            self.doc.pages[idx].paper_style = PaperStyle::from_u8(style_u8);
                            self.doc.pages[idx].paper_options.opacity = opacity;
                        } else {
                            let new_idx = self.doc.pages.len();
                            let mut np = sf_protocol::model::NotePage::new(page_id_str);
                            np.paper_style = PaperStyle::from_u8(style_u8);
                            np.paper_options.opacity = opacity;
                            self.doc.pages.push(np);
                            page_lookup.insert(pid, new_idx);
                        }
                    }
                }
                OP_KIND_ADD_STROKE => {
                    if let Ok((_, stroke)) = decode_stroke_payload(&rec.payload) {
                        grouped.entry(rec.header.page_id).or_default().push(stroke);
                    }
                }
                OP_KIND_ERASE_TOMBSTONE => {
                    let _ = decode_element_id_from_payload(&rec.payload);
                }
                _ => {}
            }
        }

        let mut dirty_pages = HashSet::new();
        for (pid, strokes) in grouped {
            let target_idx = if let Some(&idx) = page_lookup.get(&pid) {
                idx
            } else {
                // 32-char lowercase hex passes `is_safe_id` and round-trips through `string_id_to_bytes16`.
                let hex_id = DeviceId::from_bytes(pid).to_hex();
                let new_idx = self.doc.pages.len();
                self.doc
                    .pages
                    .push(sf_protocol::model::NotePage::new(hex_id));
                page_lookup.insert(pid, new_idx);
                new_idx
            };
            self.doc.pages[target_idx].strokes = strokes;
            dirty_pages.insert(target_idx);
        }

        self.rebuild_spatial_index();
        for page_idx in dirty_pages {
            self.tile_manager.invalidate_world_rect(
                page_idx as u32,
                [0.0, 0.0, A4_LOGICAL_WIDTH, A4_LOGICAL_HEIGHT],
            );
        }
        self.tile_manager.invalidate_world_rect(
            self.current_page_index as u32,
            [0.0, 0.0, A4_LOGICAL_WIDTH, A4_LOGICAL_HEIGHT],
        );
    }

    fn page_index_by_id(&self, page_id: &str) -> Option<usize> {
        self.doc.pages.iter().position(|p| p.id == page_id)
    }

    fn record_page_op(&mut self, page_id_str: &str, paper_style: u8, opacity: u8, ts_ms: i64) {
        let op = self.lamport.tick();
        let rec = WalRecord {
            header: OpHeader {
                op_id: op,
                target_op_id: 0,
                page_id: string_id_to_bytes16(page_id_str),
                op_kind: OP_KIND_UPSERT_PAGE,
                payload_encoding: ENCODING_RAW,
                flags: 0,
            },
            payload: encode_page_payload(page_id_str, paper_style, opacity.min(100), ts_ms),
        };
        self.crdt_state.apply(rec.clone());
        if let Some(writer) = &self.wal_writer {
            let _ = writer.append_async(rec);
        }
    }

    fn record_stroke_op(&mut self, page_id_str: &str, stroke: &mut InkStroke, ts_ms: i64) {
        let op = self.lamport.tick();
        let (version, nonce) = op.to_collab_stamp();
        stroke.version = version;
        stroke.version_nonce = nonce;
        let rec = WalRecord {
            header: OpHeader {
                op_id: op,
                target_op_id: 0,
                page_id: string_id_to_bytes16(page_id_str),
                op_kind: OP_KIND_ADD_STROKE,
                payload_encoding: ENCODING_ZIGZAG_STROKE,
                flags: 0,
            },
            payload: encode_stroke_payload(stroke, ts_ms),
        };
        self.crdt_state.apply(rec.clone());
        if let Some(writer) = &self.wal_writer {
            let _ = writer.append_async(rec);
        }
    }

    fn record_tombstone_op(&mut self, page_id_str: &str, element_id: &str, ts_ms: i64) {
        let op = self.lamport.tick();
        let rec = WalRecord {
            header: OpHeader {
                op_id: op,
                target_op_id: 0,
                page_id: string_id_to_bytes16(page_id_str),
                op_kind: OP_KIND_ERASE_TOMBSTONE,
                payload_encoding: ENCODING_RAW,
                flags: OP_FLAG_TOMBSTONE,
            },
            payload: encode_tombstone_payload(element_id, ts_ms),
        };
        self.crdt_state.apply(rec.clone());
        if let Some(writer) = &self.wal_writer {
            let _ = writer.append_async(rec);
        }
    }

    fn commit_active_stroke(&mut self, timestamp_ns: u64) {
        let pts = self.active_stroke.finalize_points();
        self.active_in_flight = false;
        self.filter.reset();
        if pts.is_empty() {
            return;
        }
        let op = self.lamport.tick();
        let (version, nonce) = op.to_collab_stamp();
        let mut stroke_id = String::with_capacity(32);
        let _ = write!(&mut stroke_id, "st-{}-{}", op.clock, op.seq);
        let stroke = InkStroke {
            id: stroke_id.clone(),
            tool: self.brush.tool,
            color_argb: self.brush.color_argb,
            width: self.brush.base_width,
            alpha: (self.brush.alpha.clamp(0.0, 1.0) * 255.0).round() as u8,
            points: pts,
            nib_style: self.brush.nib_style,
            dashed: false,
            filled: false,
            double_arrow: false,
            version,
            version_nonce: nonce,
            is_deleted: false,
            layer_id: 0,
        };
        let aabb = stroke.aabb();
        let page_id_str = self.current_page_mut().id.clone();
        let page_idx = self.current_page_index;
        let ts_ms = (timestamp_ns / 1_000_000) as i64;
        // P6 fix: encode WAL payload BEFORE moving `stroke` into `p.strokes` (no points clone).
        let rec = WalRecord {
            header: OpHeader {
                op_id: op,
                target_op_id: 0,
                page_id: string_id_to_bytes16(&page_id_str),
                op_kind: OP_KIND_ADD_STROKE,
                payload_encoding: ENCODING_ZIGZAG_STROKE,
                flags: 0,
            },
            payload: encode_stroke_payload(&stroke, ts_ms),
        };
        let pos = {
            let p = self.current_page_mut();
            let pos = p.strokes.len();
            p.strokes.push(stroke);
            pos
        };
        self.live_stroke_count = self.live_stroke_count.saturating_add(1);
        if let Some(b) = aabb {
            let sid = self.next_spatial_id;
            self.next_spatial_id += 1;
            self.spatial_index.insert(sid, b);
            self.stroke_index_map.insert(sid, pos);
            self.stroke_id_to_spatial.insert(stroke_id.clone(), sid);
            self.tile_manager.invalidate_world_rect(page_idx as u32, b);
        }
        self.undo_stack.push(UndoEntry::AddStroke {
            page_id: page_id_str,
            stroke_id,
        });
        self.crdt_state.apply(rec.clone());
        if let Some(writer) = &self.wal_writer {
            let _ = writer.append_async(rec);
        }
    }
}

fn cstr_to_str<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(ptr).to_str().ok() }
}

fn ok_string(s: String) -> SFStringResult {
    match CString::new(s) {
        Ok(cs) => SFStringResult {
            ptr: cs.into_raw(),
            ok: true,
        },
        Err(_) => SFStringResult {
            ptr: ptr::null_mut(),
            ok: false,
        },
    }
}

fn err_string(msg: &str) -> SFStringResult {
    match CString::new(msg) {
        Ok(cs) => SFStringResult {
            ptr: cs.into_raw(),
            ok: false,
        },
        Err(_) => SFStringResult {
            ptr: ptr::null_mut(),
            ok: false,
        },
    }
}

// ============================================================================
// Lifecycle & Unified Memory Zero-Copy Binding
// ============================================================================

#[no_mangle]
pub extern "C" fn sf_engine_create(config: SFEngineConfig) -> *mut SFEngine {
    Box::into_raw(Box::new(SFEngine::new(config)))
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_destroy(engine: *mut SFEngine) {
    if !engine.is_null() {
        drop(Box::from_raw(engine));
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_bind_shared_buffers(
    engine: *mut SFEngine,
    buffers: SFSharedBuffers,
) {
    if let Some(eng) = engine.as_mut() {
        eng.shared = buffers;
    }
}

// ============================================================================
// Lock-Free SPSC Ring Buffer Input
// ============================================================================

#[no_mangle]
pub unsafe extern "C" fn sf_input_push_sample(
    engine: *mut SFEngine,
    sample: RawInputSample,
) -> bool {
    match engine.as_ref() {
        Some(eng) => eng.input_ring.try_push(sample),
        None => false,
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_input_dropped_count(engine: *const SFEngine) -> u64 {
    match engine.as_ref() {
        Some(eng) => eng.input_ring.dropped_samples() as u64,
        None => 0,
    }
}

// ============================================================================
// Tool / Paper / Theme / Undo / Redo Controls
// ============================================================================

#[no_mangle]
pub unsafe extern "C" fn sf_engine_set_brush(
    engine: *mut SFEngine,
    tool: u8,
    nib_style: u8,
    color_argb: u32,
    width: f32,
    alpha: f32,
) {
    if let Some(eng) = engine.as_mut() {
        eng.brush = BrushParams {
            tool: ToolType::from_u8(tool),
            nib_style: PenNibStyle::from_u8(nib_style),
            pencil_grade: PencilGrade::Hb,
            color_argb,
            base_width: width.clamp(0.5, 80.0),
            alpha: alpha.clamp(0.05, 1.0),
        };
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_set_paper(
    engine: *mut SFEngine,
    paper_style: u8,
    paper_theme: u8,
    opacity: u8,
) {
    if let Some(eng) = engine.as_mut() {
        eng.doc.paper_theme = PaperTheme::from_u8(paper_theme);
        let page_idx = eng.current_page_index;
        let clamped_opacity = opacity.min(100);
        let page_id_str = {
            let page = eng.current_page_mut();
            page.paper_style = PaperStyle::from_u8(paper_style);
            page.paper_options.opacity = clamped_opacity;
            page.id.clone()
        };
        // N5 + N7 fix: persist both page style/opacity AND document-level paper_theme.
        eng.record_page_op(&page_id_str, paper_style, clamped_opacity, 0);
        let theme_op = eng.lamport.tick();
        let meta_rec = WalRecord {
            header: OpHeader {
                op_id: theme_op,
                target_op_id: 0,
                page_id: [0u8; 16],
                op_kind: OP_KIND_UPDATE_NOTEBOOK_META,
                payload_encoding: ENCODING_RAW,
                flags: 0,
            },
            payload: encode_notebook_meta_payload(paper_theme, eng.doc.mode as u8, 0),
        };
        eng.crdt_state.apply(meta_rec.clone());
        if let Some(writer) = &eng.wal_writer {
            let _ = writer.append_async(meta_rec);
        }
        eng.tile_manager.invalidate_world_rect(
            page_idx as u32,
            [0.0, 0.0, A4_LOGICAL_WIDTH, A4_LOGICAL_HEIGHT],
        );
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_add_page(
    engine: *mut SFEngine,
    page_id_utf8: *const c_char,
    paper_style: u8,
    opacity: u8,
) -> i32 {
    let (Some(eng), Some(page_id_str)) = (engine.as_mut(), cstr_to_str(page_id_utf8)) else {
        return -1;
    };
    if !sf_protocol::mathnote_v2::is_safe_id(page_id_str) {
        return -1;
    }
    let clamped_opacity = opacity.min(100);
    // N6 fix: deduplicate by page_id — update existing page instead of appending a duplicate.
    let idx = if let Some(existing_idx) = eng.page_index_by_id(page_id_str) {
        eng.doc.pages[existing_idx].paper_style = PaperStyle::from_u8(paper_style);
        eng.doc.pages[existing_idx].paper_options.opacity = clamped_opacity;
        existing_idx
    } else {
        let new_idx = eng.doc.pages.len();
        let mut page = sf_protocol::model::NotePage::new(page_id_str);
        page.paper_style = PaperStyle::from_u8(paper_style);
        page.paper_options.opacity = clamped_opacity;
        eng.doc.pages.push(page);
        new_idx
    };

    eng.record_page_op(page_id_str, paper_style, clamped_opacity, 0);
    eng.tile_manager
        .invalidate_world_rect(idx as u32, [0.0, 0.0, A4_LOGICAL_WIDTH, A4_LOGICAL_HEIGHT]);
    idx as i32
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_undo(engine: *mut SFEngine) -> bool {
    let Some(eng) = engine.as_mut() else {
        return false;
    };
    let Some(entry) = eng.undo_stack.pop_undo() else {
        return false;
    };
    match entry {
        UndoEntry::AddStroke { page_id, stroke_id } => {
            let Some(page_idx) = eng.page_index_by_id(&page_id) else {
                return false;
            };
            let mut dirty = None;
            let mut changed = false;
            for s in &mut eng.doc.pages[page_idx].strokes {
                if s.id == stroke_id && !s.is_deleted {
                    s.is_deleted = true;
                    dirty = s.aabb();
                    changed = true;
                    break;
                }
            }
            if changed && page_idx == eng.indexed_page_index {
                eng.live_stroke_count = eng.live_stroke_count.saturating_sub(1);
                if let Some(sid) = eng.stroke_id_to_spatial.remove(&stroke_id) {
                    eng.spatial_index.remove(sid);
                    eng.stroke_index_map.remove(&sid);
                }
            }
            if let Some(aabb) = dirty {
                eng.tile_manager
                    .invalidate_world_rect(page_idx as u32, aabb);
            }
            eng.record_tombstone_op(&page_id, &stroke_id, 0);
            true
        }
        UndoEntry::EraseStroke { page_id, stroke_id } => {
            let Some(page_idx) = eng.page_index_by_id(&page_id) else {
                return false;
            };
            let mut restored = None;
            for (pos, s) in eng.doc.pages[page_idx].strokes.iter_mut().enumerate() {
                if s.id == stroke_id && s.is_deleted {
                    s.is_deleted = false;
                    restored = Some((pos, s.aabb(), s.clone()));
                    break;
                }
            }
            if let Some((pos, dirty, mut stroke_copy)) = restored {
                if page_idx == eng.indexed_page_index {
                    eng.live_stroke_count = eng.live_stroke_count.saturating_add(1);
                    if let Some(aabb) = dirty {
                        let sid = eng.next_spatial_id;
                        eng.next_spatial_id += 1;
                        eng.spatial_index.insert(sid, aabb);
                        eng.stroke_index_map.insert(sid, pos);
                        eng.stroke_id_to_spatial.insert(stroke_id.clone(), sid);
                    }
                }
                if let Some(aabb) = dirty {
                    eng.tile_manager
                        .invalidate_world_rect(page_idx as u32, aabb);
                }
                eng.record_stroke_op(&page_id, &mut stroke_copy, 0);
            }
            true
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_redo(engine: *mut SFEngine) -> bool {
    let Some(eng) = engine.as_mut() else {
        return false;
    };
    let Some(entry) = eng.undo_stack.pop_redo() else {
        return false;
    };
    match entry {
        UndoEntry::AddStroke { page_id, stroke_id } => {
            // N2 + N2b fix: resolve origin page by `page_id` and persist resurrection with higher OpId.
            let Some(page_idx) = eng.page_index_by_id(&page_id) else {
                return false;
            };
            let mut restored = None;
            for (pos, s) in eng.doc.pages[page_idx].strokes.iter_mut().enumerate() {
                if s.id == stroke_id && s.is_deleted {
                    s.is_deleted = false;
                    restored = Some((pos, s.aabb(), s.clone()));
                    break;
                }
            }
            if let Some((pos, dirty, mut stroke_copy)) = restored {
                if page_idx == eng.indexed_page_index {
                    eng.live_stroke_count = eng.live_stroke_count.saturating_add(1);
                    if let Some(aabb) = dirty {
                        let sid = eng.next_spatial_id;
                        eng.next_spatial_id += 1;
                        eng.spatial_index.insert(sid, aabb);
                        eng.stroke_index_map.insert(sid, pos);
                        eng.stroke_id_to_spatial.insert(stroke_id.clone(), sid);
                    }
                }
                if let Some(aabb) = dirty {
                    eng.tile_manager
                        .invalidate_world_rect(page_idx as u32, aabb);
                }
                eng.record_stroke_op(&page_id, &mut stroke_copy, 0);
            }
            true
        }
        UndoEntry::EraseStroke { page_id, stroke_id } => {
            // N2 + N2b fix: resolve origin page by `page_id` and persist re-erase tombstone.
            let Some(page_idx) = eng.page_index_by_id(&page_id) else {
                return false;
            };
            let mut dirty = None;
            let mut changed = false;
            for s in &mut eng.doc.pages[page_idx].strokes {
                if s.id == stroke_id && !s.is_deleted {
                    s.is_deleted = true;
                    dirty = s.aabb();
                    changed = true;
                    break;
                }
            }
            if changed && page_idx == eng.indexed_page_index {
                eng.live_stroke_count = eng.live_stroke_count.saturating_sub(1);
                if let Some(sid) = eng.stroke_id_to_spatial.remove(&stroke_id) {
                    eng.spatial_index.remove(sid);
                    eng.stroke_index_map.remove(&sid);
                }
            }
            if let Some(aabb) = dirty {
                eng.tile_manager
                    .invalidate_world_rect(page_idx as u32, aabb);
            }
            eng.record_tombstone_op(&page_id, &stroke_id, 0);
            true
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_trim_tile_pool(engine: *mut SFEngine, target_count: u32) -> u32 {
    match engine.as_mut() {
        Some(eng) => eng.tile_manager.trim_to(target_count as usize).len() as u32,
        None => 0,
    }
}

// ============================================================================
// 120Hz Frame Step & Asynchronous Tile Bake Scheduling
// ============================================================================

#[no_mangle]
pub unsafe extern "C" fn sf_engine_step_frame(
    engine: *mut SFEngine,
    req: SFFrameRequest,
) -> SFFrameOutput {
    let Some(eng) = engine.as_mut() else {
        return SFFrameOutput::default();
    };
    eng.tile_manager.begin_frame();
    let requested_page = (req.page_index as usize).min(eng.doc.pages.len().saturating_sub(1));
    eng.current_page_index = requested_page;
    if eng.indexed_page_index != requested_page {
        eng.rebuild_spatial_index();
    }

    // 1. Drain all samples from the lock-free SPSC ring buffer.
    eng.drain_scratch.clear();
    eng.input_ring.drain_into(&mut eng.drain_scratch, 512);
    let samples = core::mem::take(&mut eng.drain_scratch);
    for s in &samples {
        if s.flags & SAMPLE_FLAG_ESTIMATED_PATCH != 0 {
            eng.active_stroke.apply_estimated_patch(*s);
            continue;
        }
        if s.phase == SAMPLE_PHASE_HOVER {
            eng.hover_visible = true;
            eng.hover_x = s.x;
            eng.hover_y = s.y;
            eng.hover_altitude = s.altitude;
            continue;
        }
        eng.hover_visible = false;
        let is_pred = s.flags & SAMPLE_FLAG_IS_PREDICTED != 0;
        match s.phase {
            SAMPLE_PHASE_BEGAN => {
                eng.filter.reset();
                let (fx, fy) = eng.filter.filter(s.x, s.y, s.timestamp_ns);
                let mut filtered = *s;
                filtered.x = fx;
                filtered.y = fy;
                eng.active_stroke.begin(filtered);
                eng.active_in_flight = true;
            }
            SAMPLE_PHASE_MOVED => {
                if !eng.active_in_flight {
                    continue;
                }
                if is_pred {
                    eng.active_stroke.push_predicted(*s);
                } else {
                    let (fx, fy) = eng.filter.filter(s.x, s.y, s.timestamp_ns);
                    let mut filtered = *s;
                    filtered.x = fx;
                    filtered.y = fy;
                    eng.active_stroke.push_real(filtered);
                }
            }
            SAMPLE_PHASE_ENDED => {
                if eng.active_in_flight {
                    eng.commit_active_stroke(s.timestamp_ns);
                }
            }
            SAMPLE_PHASE_CANCELLED => {
                eng.active_stroke.clear();
                eng.active_in_flight = false;
                eng.filter.reset();
            }
            _ => {}
        }
    }
    eng.drain_scratch = samples;

    // 2. Zero-copy write Layer A live stroke vertices directly into shared MTLBuffer.
    let live_vertex_count = if eng.active_in_flight {
        write_live_stroke_ribbon(
            &eng.active_stroke,
            eng.brush,
            eng.shared.live_vertex_ptr,
            eng.shared.live_vertex_cap as usize,
        ) as u32
    } else {
        0
    };

    // 3. Determine visible tiles & schedule missing/dirty static-ink tile bakes.
    let eff_scale = (req.camera_scale * req.content_scale).max(0.25);
    let target_lod = select_lod(eff_scale);
    let inv_s = if req.camera_scale > 0.001 {
        1.0 / req.camera_scale
    } else {
        1.0
    };
    let wx0 = (-req.camera_offset_x) * inv_s;
    let wy0 = (-req.camera_offset_y) * inv_s;
    let wx1 = wx0 + req.viewport_w * inv_s;
    let wy1 = wy0 + req.viewport_h * inv_s;

    let visible = eng.tile_manager.visible_tiles(
        eng.current_page_index as u32,
        LAYER_STATIC_INK,
        [wx0, wy0, wx1, wy1],
        target_lod,
    );
    for key in visible {
        let slot = eng.tile_manager.acquire_slot(key);
        if !slot.ready {
            eng.tile_manager.enqueue_dirty(key);
        }
    }
    if eng.pending_bake_key.is_none() {
        eng.pending_bake_key = eng.tile_manager.pop_dirty();
    }

    // P1 fix: O(1) cached live stroke count instead of scanning 100k strokes at 120Hz.
    let stroke_count = eng.live_stroke_count;

    SFFrameOutput {
        live_vertex_count,
        active_stroke_in_flight: u8::from(eng.active_in_flight),
        hover_visible: u8::from(eng.hover_visible),
        has_pending_bake: u8::from(eng.pending_bake_key.is_some()),
        _pad: 0,
        hover_x: eng.hover_x,
        hover_y: eng.hover_y,
        hover_altitude: eng.hover_altitude,
        target_lod,
        total_strokes: stroke_count,
        lamport_clock: eng.lamport.current_clock(),
    }
}

/// Encodes the next dirty 512×512 tile directly into the shared Compute MTLBuffers.
#[no_mangle]
pub unsafe extern "C" fn sf_engine_prepare_next_bake(engine: *mut SFEngine) -> SFBakeBatchOutput {
    let Some(eng) = engine.as_mut() else {
        return SFBakeBatchOutput::default();
    };
    let key = match eng
        .pending_bake_key
        .take()
        .or_else(|| eng.tile_manager.pop_dirty())
    {
        Some(k) => k,
        None => return SFBakeBatchOutput::default(),
    };
    let slot = eng.tile_manager.acquire_slot(key);
    let origin = key.world_origin();
    let extent = TileKey::world_extent(key.lod_level);
    let bounds = [origin[0], origin[1], origin[0] + extent, origin[1] + extent];

    let Some(page) = eng.doc.pages.get(key.page_index as usize) else {
        return SFBakeBatchOutput::default();
    };
    let mut query_hits = Vec::new();
    eng.spatial_index.query(bounds, &mut query_hits);
    let mut strokes: Vec<&InkStroke> = Vec::with_capacity(query_hits.len());
    for sid in query_hits {
        if let Some(&pos) = eng.stroke_index_map.get(&sid) {
            if let Some(st) = page.strokes.get(pos) {
                if !st.is_deleted {
                    strokes.push(st);
                }
            }
        }
    }

    let scene = encode_tile_scene(
        page.paper_style,
        page.paper_options,
        eng.doc.paper_theme,
        bounds,
        &strokes,
        eng.shared.cubic_cap as usize,
    );
    let (cubic_count, style_count) = write_scene_into_shared_buffers(
        &scene,
        eng.shared.cubic_ptr,
        eng.shared.cubic_cap as usize,
        eng.shared.style_ptr,
        eng.shared.style_cap as usize,
    );
    let (_, page_argb, rule_argb, _) = eng.doc.paper_theme.colors_argb();

    SFBakeBatchOutput {
        cubic_count: cubic_count as u32,
        style_count: style_count as u32,
        slot_index: slot.slot_index,
        lod_level: key.lod_level,
        tile_world_origin: origin,
        tile_world_extent: extent,
        lod_scale: TileKey::lod_scale(key.lod_level),
        page_color: argb_to_rgba_f32(page_argb),
        rule_color: argb_to_rgba_f32(rule_argb),
        page_index: key.page_index,
        tile_x: key.tile_x,
        tile_y: key.tile_y,
        truncated_cubics: scene.truncated_cubics.min(u32::MAX as usize) as u32,
        has_work: 1,
        _pad: [0; 3],
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_mark_tile_ready(
    engine: *mut SFEngine,
    page_index: u32,
    layer_kind: u32,
    lod_level: i32,
    tile_x: i32,
    tile_y: i32,
) {
    if let Some(eng) = engine.as_mut() {
        eng.tile_manager.mark_ready(TileKey {
            page_index,
            layer_kind,
            lod_level,
            tile_x,
            tile_y,
        });
    }
}

/// Fills `out_tiles` with ready visible tiles (using coarse-LOD fallback when needed).
#[no_mangle]
pub unsafe extern "C" fn sf_engine_collect_visible_tiles(
    engine: *const SFEngine,
    page_index: u32,
    layer_kind: u32,
    min_x: f32,
    min_y: f32,
    max_x: f32,
    max_y: f32,
    target_lod: i32,
    out_tiles: *mut GpuTileDescriptor,
    out_cap: u32,
) -> u32 {
    let Some(eng) = engine.as_ref() else {
        return 0;
    };
    if out_tiles.is_null() || out_cap == 0 {
        return 0;
    }
    let keys = eng.tile_manager.visible_tiles(
        page_index,
        layer_kind,
        [min_x, min_y, max_x, max_y],
        target_lod,
    );
    let mut emitted = HashSet::new();
    let mut count = 0u32;
    for k in keys {
        if count >= out_cap {
            break;
        }
        if let Some((rk, slot)) = eng.tile_manager.resolve_with_fallback(k) {
            if !emitted.insert(rk) {
                continue;
            }
            *out_tiles.add(count as usize) = GpuTileDescriptor {
                world_origin: rk.world_origin(),
                world_extent: TileKey::world_extent(rk.lod_level),
                lod_scale: TileKey::lod_scale(rk.lod_level),
                slot_index: slot.slot_index,
                layer_kind: rk.layer_kind,
                segment_offset: 0,
                segment_count: 0,
            };
            count += 1;
        }
    }
    count
}

// ============================================================================
// CRDT-WAL Persistence & Android `.mathnote` v2 Bridge
// ============================================================================

#[no_mangle]
pub unsafe extern "C" fn sf_wal_open(
    engine: *mut SFEngine,
    path: *const c_char,
    notebook_id_utf8: *const c_char,
) -> bool {
    let (Some(eng), Some(path_str), Some(nb_str)) = (
        engine.as_mut(),
        cstr_to_str(path),
        cstr_to_str(notebook_id_utf8),
    ) else {
        return false;
    };
    let wal_path = Path::new(path_str);
    let nb_bytes = string_id_to_bytes16(nb_str);

    if wal_path.exists() {
        if let Ok(report) = recover_wal(wal_path, true) {
            eng.lamport.observe(report.max_clock);
            eng.crdt_state.merge_records(report.records);
            eng.rebuild_pages_from_crdt();
        }
    }

    let hdr = WalFileHeader {
        notebook_id: nb_bytes,
        created_at_ms: 0,
        base_clock: eng.lamport.current_clock(),
        flags: 0,
    };
    match AsyncWalWriter::open(wal_path, hdr) {
        Ok(w) => {
            eng.wal_writer = Some(w);
            true
        }
        Err(_) => false,
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_wal_flush(engine: *mut SFEngine) -> bool {
    match engine.as_ref().and_then(|e| e.wal_writer.as_ref()) {
        Some(w) => w.flush().is_ok(),
        None => true,
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_wal_merge_file(engine: *mut SFEngine, path: *const c_char) -> u32 {
    let (Some(eng), Some(path_str)) = (engine.as_mut(), cstr_to_str(path)) else {
        return 0;
    };
    let Ok(report) = recover_wal(Path::new(path_str), false) else {
        return 0;
    };
    eng.lamport.observe(report.max_clock);
    let applied = eng.crdt_state.merge_records(report.records);
    if applied > 0 {
        eng.rebuild_pages_from_crdt();
    }
    applied as u32
}

#[no_mangle]
pub unsafe extern "C" fn sf_export_mathnote_v2(engine: *const SFEngine) -> SFStringResult {
    let Some(eng) = engine.as_ref() else {
        return err_string("null engine");
    };
    ok_string(export_mathnote_v2(&eng.doc))
}

#[no_mangle]
pub unsafe extern "C" fn sf_import_mathnote_v2(
    engine: *mut SFEngine,
    json_utf8: *const c_char,
) -> bool {
    let (Some(eng), Some(raw)) = (engine.as_mut(), cstr_to_str(json_utf8)) else {
        return false;
    };
    let Ok(doc) = import_mathnote_v2(raw) else {
        return false;
    };
    eng.doc = doc;
    eng.current_page_index = eng.doc.active_page_index;
    eng.rebuild_spatial_index();
    eng.tile_manager.invalidate_world_rect(
        eng.current_page_index as u32,
        [0.0, 0.0, A4_LOGICAL_WIDTH, A4_LOGICAL_HEIGHT],
    );
    true
}

// ============================================================================
// Math Engine FFI (`sf-math` ported from Android sampifolio_core v3.1.0)
// ============================================================================

#[no_mangle]
pub unsafe extern "C" fn sf_math_calculate(
    expr_utf8: *const c_char,
    op: i32,
    a: f64,
    b: f64,
) -> SFStringResult {
    let Some(expr) = cstr_to_str(expr_utf8) else {
        return err_string("invalid utf8 expression");
    };
    match sf_math::calculate(expr, op, a, b) {
        Ok(res) => ok_string(res),
        Err(e) => err_string(&e),
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_math_latex_to_geogebra(latex_utf8: *const c_char) -> SFStringResult {
    let Some(latex) = cstr_to_str(latex_utf8) else {
        return err_string("invalid utf8 latex");
    };
    match sf_math::latex_to_geogebra_commands(latex) {
        Ok(cmds) => ok_string(cmds.join("\n")),
        Err(e) => err_string(&e),
    }
}

#[no_mangle]
pub extern "C" fn sf_core_version() -> *const c_char {
    c"SampiFolioCore 0.1.0 (Rust zero-copy / Metal 3 / CRDT-WAL)".as_ptr()
}

#[no_mangle]
pub extern "C" fn sf_tile_size_px() -> u32 {
    TILE_SIZE_PX
}

#[no_mangle]
pub unsafe extern "C" fn sf_string_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_bytes_free(res: SFBytesResult) {
    if !res.ptr.is_null() && res.len > 0 {
        drop(Vec::from_raw_parts(res.ptr, res.len, res.len));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ffi_end_to_end_ring_buffer_bake_and_wal() {
        let cfg = SFEngineConfig {
            device_id: [0x11; 16],
            tile_pool_capacity: 64,
            max_live_vertices: 1024,
            max_compute_cubics: 2048,
            max_compute_styles: 256,
        };
        let eng = sf_engine_create(cfg);
        let mut live_verts = vec![LiveStrokeVertex::default(); 256];
        let mut cubics = vec![GpuCubicSegment::default(); 2048];
        let mut styles = vec![GpuStyleRecord::default(); 256];

        unsafe {
            sf_engine_bind_shared_buffers(
                eng,
                SFSharedBuffers {
                    live_vertex_ptr: live_verts.as_mut_ptr(),
                    live_vertex_cap: live_verts.len() as u32,
                    _pad0: 0,
                    cubic_ptr: cubics.as_mut_ptr(),
                    cubic_cap: cubics.len() as u32,
                    _pad1: 0,
                    style_ptr: styles.as_mut_ptr(),
                    style_cap: styles.len() as u32,
                    _pad2: 0,
                },
            );

            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 100.0,
                    y: 120.0,
                    force: 0.6,
                    phase: SAMPLE_PHASE_BEGAN,
                    timestamp_ns: 1_000_000,
                    ..Default::default()
                }
            ));
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 140.0,
                    y: 150.0,
                    force: 0.8,
                    phase: SAMPLE_PHASE_MOVED,
                    timestamp_ns: 5_000_000,
                    ..Default::default()
                }
            ));
            let out1 = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 1024.0,
                    viewport_h: 768.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    ..Default::default()
                },
            );
            assert_eq!(out1.active_stroke_in_flight, 1);
            assert_eq!(out1.live_vertex_count, 4);

            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 180.0,
                    y: 190.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_ENDED,
                    timestamp_ns: 10_000_000,
                    ..Default::default()
                }
            ));
            let out2 = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 1024.0,
                    viewport_h: 768.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    ..Default::default()
                },
            );
            assert_eq!(out2.active_stroke_in_flight, 0);
            assert_eq!(out2.total_strokes, 1);
            assert_eq!(out2.has_pending_bake, 1);

            let bake = sf_engine_prepare_next_bake(eng);
            assert_eq!(bake.has_work, 1);
            assert!(bake.cubic_count > 0);
            sf_engine_mark_tile_ready(
                eng,
                bake.page_index,
                LAYER_STATIC_INK,
                bake.lod_level,
                bake.tile_x,
                bake.tile_y,
            );

            let math_res = sf_math_calculate(c"x^3".as_ptr(), 3, 0.0, 0.0);
            assert!(math_res.ok);
            assert_eq!(CStr::from_ptr(math_res.ptr).to_str().unwrap(), "3*x^2");
            sf_string_free(math_res.ptr);

            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn ffi_wal_recovery_preserves_multi_page_ownership() {
        let dir = std::env::temp_dir().join(format!("sf_ffi_multipage_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let wal_file = dir.join("multi.sfwal");
        let wal_c = CString::new(wal_file.to_str().unwrap()).unwrap();

        let cfg = SFEngineConfig {
            device_id: [0x22; 16],
            tile_pool_capacity: 64,
            max_live_vertices: 256,
            max_compute_cubics: 512,
            max_compute_styles: 64,
        };

        // Session 1: write strokes to page 0, page 1, and page 2.
        unsafe {
            let eng = sf_engine_create(cfg);
            assert!(sf_wal_open(eng, wal_c.as_ptr(), c"nb-multi".as_ptr()));
            (*eng)
                .doc
                .pages
                .push(sf_protocol::model::NotePage::new("page-1"));
            (*eng)
                .doc
                .pages
                .push(sf_protocol::model::NotePage::new("page-2"));

            for page_idx in 0u32..3 {
                (*eng).current_page_index = page_idx as usize;
                assert!(sf_input_push_sample(
                    eng,
                    RawInputSample {
                        x: 20.0 + page_idx as f32 * 50.0,
                        y: 30.0,
                        force: 0.6,
                        phase: SAMPLE_PHASE_BEGAN,
                        timestamp_ns: (page_idx as u64 + 1) * 1_000_000,
                        ..Default::default()
                    }
                ));
                assert!(sf_input_push_sample(
                    eng,
                    RawInputSample {
                        x: 80.0 + page_idx as f32 * 50.0,
                        y: 90.0,
                        force: 0.7,
                        phase: SAMPLE_PHASE_ENDED,
                        timestamp_ns: (page_idx as u64 + 1) * 2_000_000,
                        ..Default::default()
                    }
                ));
                let _ = sf_engine_step_frame(
                    eng,
                    SFFrameRequest {
                        viewport_w: 800.0,
                        viewport_h: 600.0,
                        camera_scale: 1.0,
                        content_scale: 2.0,
                        page_index: page_idx,
                        ..Default::default()
                    },
                );
            }
            assert!(sf_wal_flush(eng));
            sf_engine_destroy(eng);
        }

        // Session 2: reopen from scratch and verify 3 separate pages with 1 stroke each.
        unsafe {
            let eng2 = sf_engine_create(cfg);
            assert!(sf_wal_open(eng2, wal_c.as_ptr(), c"nb-multi".as_ptr()));
            assert_eq!((*eng2).doc.pages.len(), 3);
            for (idx, p) in (*eng2).doc.pages.iter().enumerate() {
                assert_eq!(
                    p.strokes.len(),
                    1,
                    "page {idx} should retain exactly 1 stroke"
                );
            }
            sf_engine_destroy(eng2);
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn ffi_undo_redo_multipage_and_empty_page_persist_across_wal() {
        let dir = std::env::temp_dir().join(format!("sf_ffi_n2n4_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let wal_file = dir.join("n2n4.sfwal");
        let wal_c = CString::new(wal_file.to_str().unwrap()).unwrap();

        let cfg = SFEngineConfig {
            device_id: [0x33; 16],
            tile_pool_capacity: 64,
            max_live_vertices: 256,
            max_compute_cubics: 512,
            max_compute_styles: 64,
        };

        unsafe {
            let eng = sf_engine_create(cfg);
            assert!(sf_wal_open(eng, wal_c.as_ptr(), c"nb-n2n4".as_ptr()));
            // N4: create an empty page with Engineering style (5) and opacity 90.
            let empty_idx = sf_engine_add_page(eng, c"empty-page-1".as_ptr(), 5, 90);
            assert_eq!(empty_idx, 1);
            // N6: re-adding the same page_id updates in place instead of creating a duplicate page.
            let dup_idx = sf_engine_add_page(eng, c"empty-page-1".as_ptr(), 5, 85);
            assert_eq!(dup_idx, 1);
            assert_eq!((&*eng).doc.pages.len(), 2);

            // N5 + N7: change page 0 paper style to Polar (8), theme to BlackboardGreen (4), opacity 70.
            (*eng).current_page_index = 0;
            sf_engine_set_paper(eng, 8, 4, 70);

            // Helper stroke on page 0 -> undo -> redo (should persist after reopen).
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 10.0,
                    y: 20.0,
                    force: 0.6,
                    phase: SAMPLE_PHASE_BEGAN,
                    timestamp_ns: 1_000_000,
                    ..Default::default()
                }
            ));
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 50.0,
                    y: 60.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_ENDED,
                    timestamp_ns: 2_000_000,
                    ..Default::default()
                }
            ));
            let _ = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 800.0,
                    viewport_h: 600.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    page_index: 0,
                    ..Default::default()
                },
            );
            assert!(sf_engine_undo(eng));
            assert_eq!((&*eng).live_stroke_count, 0);
            assert_eq!((&*eng).spatial_index.len(), 0);
            assert!(sf_engine_redo(eng));
            assert_eq!((&*eng).live_stroke_count, 1);
            assert_eq!((&*eng).spatial_index.len(), 1);

            // N2b: draw a second stroke on page 0, switch to page 1, then undo -> deletes on page 0!
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 120.0,
                    y: 120.0,
                    force: 0.6,
                    phase: SAMPLE_PHASE_BEGAN,
                    timestamp_ns: 3_000_000,
                    ..Default::default()
                }
            ));
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 160.0,
                    y: 160.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_ENDED,
                    timestamp_ns: 4_000_000,
                    ..Default::default()
                }
            ));
            let _ = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 800.0,
                    viewport_h: 600.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    page_index: 0,
                    ..Default::default()
                },
            );
            let _ = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 800.0,
                    viewport_h: 600.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    page_index: 1,
                    ..Default::default()
                },
            );
            assert!(sf_engine_undo(eng));
            assert!(sf_wal_flush(eng));
            sf_engine_destroy(eng);

            // Reopen and verify:
            // - page 0 has ONLY the first (redone) stroke; second stroke stayed tombstoned
            // - empty page 1 preserved with Engineering style and 0 strokes
            let eng2 = sf_engine_create(cfg);
            assert!(sf_wal_open(eng2, wal_c.as_ptr(), c"nb-n2n4".as_ptr()));
            let e2 = &*eng2;
            assert_eq!(e2.doc.paper_theme, PaperTheme::BlackboardGreen);
            assert_eq!(e2.doc.pages.len(), 2);
            assert_eq!(e2.doc.pages[0].paper_style, PaperStyle::Polar);
            assert_eq!(e2.doc.pages[0].paper_options.opacity, 70);
            assert_eq!(e2.doc.pages[0].strokes.len(), 1);
            assert_eq!(e2.live_stroke_count, 1);
            assert_eq!(e2.spatial_index.len(), 1);
            assert_eq!(e2.doc.pages[1].id, "empty-page-1");
            assert_eq!(e2.doc.pages[1].paper_style, PaperStyle::Engineering);
            assert_eq!(e2.doc.pages[1].paper_options.opacity, 85);
            assert_eq!(e2.doc.pages[1].strokes.len(), 0);
            // Empty undo stack on fresh session.
            assert!(!sf_engine_undo(eng2));
            sf_engine_destroy(eng2);
        }

        let _ = std::fs::remove_dir_all(&dir);
    }
}
