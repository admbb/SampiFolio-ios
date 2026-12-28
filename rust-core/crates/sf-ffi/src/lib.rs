//! Thin C-ABI static library bridging Swift/UIKit/Metal 3 to the zero-ARC Rust core.
//!
//! Safety discipline:
//! - Every `#[no_mangle] extern "C"` entry point validates non-null pointers.
//! - Shared `MTLBuffer` pointers registered via `sf_engine_bind_shared_buffers` are written
//!   directly in place (zero copy, zero ARC, zero malloc on the 120Hz render path).

#![allow(clippy::missing_safety_doc)]
#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

use core::ffi::{c_char, CStr};
use core::mem::size_of;
use core::ptr;
use std::cell::RefCell;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::ffi::CString;
use std::fmt::Write as _;
use std::path::Path;

use sf_ink::curve_fit::{ActivePoint, ActiveStrokeBuffer};
use sf_ink::eraser::{split_with_extent, stroke_hits_capsule, stroke_hits_circle};
use sf_ink::filter::OneEuroFilter2D;
use sf_ink::geometry::geometry_paths;
use sf_ink::lasso::{polygon_aabb, stroke_selected_by_lasso};
use sf_ink::live_ribbon::{write_multi_stroke_ribbon_with_feel, PolylineRibbon};
use sf_ink::nib::{BrushParams, SFInkFeelConfig, BALLPOINT_DEFAULT_FEEL, FOUNTAIN_DEFAULT_FEEL};
use sf_ink::ring_buffer::{
    LockFreeInputRing, RawInputSample, SAMPLE_FLAG_ESTIMATED_PATCH, SAMPLE_FLAG_IS_PREDICTED,
    SAMPLE_PHASE_BEGAN, SAMPLE_PHASE_CANCELLED, SAMPLE_PHASE_ENDED, SAMPLE_PHASE_HOVER,
    SAMPLE_PHASE_MOVED,
};
use sf_ink::spatial_index::SpatialIndex;
use sf_ink::undo::{UndoEntry, UndoStack};
use sf_protocol::crdt::{string_id_to_bytes16, DeviceId, LamportGenerator};
use sf_protocol::mathnote_v2::{export_mathnote_v2, import_for_workspace};
use sf_protocol::model::{
    argb_to_rgba_f32, CanvasMode, EraserMode, InkStroke, NotebookDoc, PaperStyle, PaperTheme,
    PenNibStyle, PencilGrade, StrokePoint, ToolType,
};
use sf_scene::encoder::{encode_tile_scene, write_scene_into_shared_buffers};
use sf_scene::gpu_types::{
    GpuCubicSegment, GpuStyleRecord, GpuTileDescriptor, LiveStrokeVertex, LAYER_STATIC_INK,
    STYLE_FLAG_DASHED, STYLE_FLAG_ROUND_CAP, TILE_SIZE_PX,
};
use sf_scene::paper_gen::{A4_LOGICAL_HEIGHT, A4_LOGICAL_WIDTH};
use sf_scene::tile_manager::{select_lod, SparseTileManager, TileKey};
use sf_wal::compactor::write_compacted_snapshot;
use sf_wal::format::{
    decode_element_id_from_payload, decode_notebook_meta_payload, decode_page_payload,
    decode_stroke_payload, encode_notebook_meta_payload, encode_page_payload,
    encode_stroke_payload, encode_tombstone_payload, OpHeader, WalFileHeader, WalRecord,
    ENCODING_RAW, ENCODING_ZIGZAG_STROKE, OP_FLAG_TOMBSTONE, OP_KIND_ADD_STROKE,
    OP_KIND_DELETE_PAGE, OP_KIND_ERASE_TOMBSTONE, OP_KIND_REORDER_PAGES,
    OP_KIND_UPDATE_NOTEBOOK_META, OP_KIND_UPSERT_PAGE, OP_KIND_UPSERT_TEXT,
};
use sf_wal::merge::CrdtWalState;
use sf_wal::reader::{recover_wal, replay_wal_streaming, replay_wal_streaming_with_lease};
use sf_wal::writer::AsyncWalWriter;
use sf_wal::PathLease;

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
#[derive(Clone, Copy, Debug, Default)]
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

const _: () = assert!(size_of::<SFSharedBuffers>() == 48);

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
    pub eraser_active: u8,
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

const _: () = assert!(size_of::<SFBakeBatchOutput>() == 84);
const _: () = assert!(size_of::<SFBytesResult>() == 16);
const _: () = assert!(size_of::<SFStringResult>() == 16);

// "st-", 32 hex digits, two separators and two decimal u64 values.
const STROKE_ID_CAPACITY: usize = 3 + 32 + 2 + 2 * 20;

// Same coordinate envelope as WAL quantization and mathnote v2 imports.
const MAX_WORLD_COORD: f32 = 1_000_000.;
// The laser retains 1.2 seconds of samples. Freehand lasso points are spaced by 4 units.
const MAX_LASER_POINTS: usize = 2048;
const MAX_LASSO_POINTS: usize = 8192;
const _: () = assert!(MAX_LASSO_POINTS >= 5); // Closed rectangle
fn in_world(x: f32, y: f32) -> bool {
    x.abs() <= MAX_WORLD_COORD && y.abs() <= MAX_WORLD_COORD
}

// Validate every selected point before changing any of them. A failed
// encode after mutating memory would leave the WAL and spatial index behind.
fn transform_fits<'a>(
    strokes: impl Iterator<Item = &'a InkStroke>,
    dx: f32,
    dy: f32,
    scale: f32,
    ax: f32,
    ay: f32,
) -> bool {
    strokes
        .flat_map(|st| &st.points)
        .all(|p| in_world(ax + (p.x - ax) * scale + dx, ay + (p.y - ay) * scale + dy))
}

struct PendingBakeStroke {
    inserted: u64,
    stroke_id: String,
    page_index: u32,
    aabb: [f32; 4],
}

struct SelectionTransformPreview {
    page_index: usize,
    originals: Vec<(usize, InkStroke)>,
    ids: HashSet<String>,
    dx: f32,
    dy: f32,
    scale: f32,
    anchor_x: f32,
    anchor_y: f32,
}

struct PreparedWal {
    path: std::path::PathBuf,
    source_len: u64,
    header: WalFileHeader,
}
impl Drop for PreparedWal {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.path);
    }
}

// The worker owns only immutable records and a private file. Rotation remains
// serialized with append/flush on the owner, after checking the source revision.
fn prepare_compaction(
    path: std::path::PathBuf,
    source_len: u64,
    header: WalFileHeader,
    records: Vec<WalRecord>,
) -> Option<PreparedWal> {
    use std::io::Write;
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&path)
        .ok()?;
    let result = PreparedWal {
        path,
        source_len,
        header,
    };
    let ok = (|| -> std::io::Result<()> {
        file.write_all(&header.encode())?;
        for record in records {
            file.write_all(&record.encode_frame())?;
        }
        file.sync_all()
    })();
    drop(file);
    ok.ok()?;
    let report = recover_wal(&result.path, false).ok()?;
    (report.corrupted_offset.is_none() && report.header == header).then_some(result)
}

#[derive(Default)]
struct PrecisionEraserSession {
    // Only the suffix belongs to this gesture. Reuse holes when recutting a fragment.
    base: usize,
    originals: Vec<usize>,
    free: Vec<usize>,
}
pub struct SFEngine {
    precision: Option<PrecisionEraserSession>,
    eraser_pos: Option<(f32, f32)>,
    erase_hits: Vec<u64>,
    erase_dirty: Option<[f32; 4]>,
    document_token: u64,
    input_ring: LockFreeInputRing,
    drain_scratch: Vec<RawInputSample>,
    filter: OneEuroFilter2D,
    active_stroke: ActiveStrokeBuffer,
    brush: BrushParams,
    ballpoint_feel: SFInkFeelConfig,
    fountain_feel: SFInkFeelConfig,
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
    secondary_index: SpatialIndex,
    secondary_revision: Option<(usize, u64)>,
    live_stroke_count: u32,
    tile_manager: SparseTileManager,
    undo_stack: UndoStack,
    lamport: LamportGenerator,
    crdt_state: CrdtWalState,
    wal_writer: Option<AsyncWalWriter>,
    wal_path: Option<std::path::PathBuf>,
    compaction: Option<std::thread::JoinHandle<Option<PreparedWal>>>,
    wal_error_count: u64,
    last_wal_error: Option<String>,
    owner_thread: std::thread::ThreadId,
    compact_retry_bytes: u64,
    shared: SFSharedBuffers,
    current_page_index: usize,
    indexed_page_index: usize,
    pending_bake_key: Option<TileKey>,
    // Zero-blink pen-up: committed strokes kept in Layer A until all overlapping tiles finish baking.
    pending_bake_strokes: Vec<PendingBakeStroke>,
    bake_query_hits: Vec<u64>,
    bake_index_scratch: Vec<usize>,
    query_seen_scratch: HashSet<u64>,
    visible_tiles_scratch: RefCell<Vec<TileKey>>,
    hit_scratch: Vec<u64>,

    live_draws: Vec<GpuTileDescriptor>,
    clip_keys: Vec<TileKey>,
    // Geometry tool drag endpoints
    drag_start: Option<ActivePoint>,
    drag_current: Option<ActivePoint>,
    // Eraser per-gesture dedup
    eraser_touched_ids: HashSet<String>,
    // Lasso selection state
    lasso_mode: u8, // 0 = freehand lasso, 1 = rectangle marquee
    lasso_rect_origin: Option<(f32, f32)>,
    lasso_polygon: Vec<(f32, f32)>,
    selected_stroke_ids: HashSet<String>,
    selection_preview: Option<SelectionTransformPreview>,
    // Ephemeral Laser pointer trail (timestamp_ns, x, y)
    laser_trail: Vec<(u64, f32, f32)>,
    view_bounds: [f32; 4],
    view_lod: i32,
    last_frame_ns: u64,
}

impl SFEngine {
    fn push_laser_point(&mut self, point: (u64, f32, f32)) {
        if self.laser_trail.len() == MAX_LASER_POINTS {
            self.laser_trail.remove(0);
        }
        self.laser_trail.push(point);
    }

    fn push_lasso_point(&mut self, point: (f32, f32)) {
        if self.lasso_polygon.len() < MAX_LASSO_POINTS {
            self.lasso_polygon.push(point);
        }
    }

    fn new(cfg: SFEngineConfig) -> Self {
        let device_id = DeviceId::from_bytes(cfg.device_id);
        let tile_cap = cfg.tile_pool_capacity.max(32);
        Self {
            document_token: sf_scene::tile_manager::next_generation(),
            input_ring: LockFreeInputRing::new(),
            drain_scratch: Vec::with_capacity(512),
            filter: OneEuroFilter2D::default(),
            active_stroke: ActiveStrokeBuffer::new(),
            brush: BrushParams::default(),
            ballpoint_feel: BALLPOINT_DEFAULT_FEEL,
            fountain_feel: FOUNTAIN_DEFAULT_FEEL,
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
            secondary_index: SpatialIndex::new(),
            secondary_revision: None,
            live_stroke_count: 0,
            tile_manager: SparseTileManager::new(tile_cap),
            undo_stack: UndoStack::new(),
            lamport: LamportGenerator::new(device_id, 0, 0),
            crdt_state: CrdtWalState::new(),
            wal_writer: None,
            wal_path: None,
            compaction: None,
            wal_error_count: 0,
            last_wal_error: None,
            owner_thread: std::thread::current().id(),
            compact_retry_bytes: 8 * 1024 * 1024,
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
            pending_bake_strokes: Vec::new(),
            bake_query_hits: Vec::new(),
            bake_index_scratch: Vec::new(),
            query_seen_scratch: HashSet::with_capacity(64),
            visible_tiles_scratch: RefCell::new(Vec::with_capacity(64)),
            hit_scratch: Vec::with_capacity(64),

            live_draws: Vec::with_capacity(64),
            clip_keys: Vec::with_capacity(64),
            drag_start: None,
            drag_current: None,
            eraser_touched_ids: HashSet::new(),
            precision: None,
            eraser_pos: None,
            erase_hits: Vec::new(),
            erase_dirty: None,
            lasso_mode: 0,
            lasso_rect_origin: None,
            lasso_polygon: Vec::with_capacity(MAX_LASSO_POINTS),
            selected_stroke_ids: HashSet::new(),
            selection_preview: None,
            laser_trail: Vec::with_capacity(MAX_LASER_POINTS),
            view_bounds: [0.; 4],
            view_lod: 0,
            last_frame_ns: 0,
        }
    }

    #[inline]
    fn assert_owner_thread(&self) {
        debug_assert_eq!(
            self.owner_thread,
            std::thread::current().id(),
            "SFEngine non-input FFI must run on owner thread"
        );
    }

    fn record_wal_error(&mut self, err: String) {
        self.wal_error_count = self.wal_error_count.saturating_add(1);
        self.last_wal_error = Some(err);
    }

    fn append_wal_checked(&mut self, rec: WalRecord) {
        if let Some(writer) = self.wal_writer.as_ref() {
            if let Err(err) = writer.append_async(rec) {
                self.record_wal_error(err);
            }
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

    fn prepare_secondary_index(&mut self, index: usize) {
        let revision = (index, self.lamport.current_clock());
        if index == self.indexed_page_index || self.secondary_revision == Some(revision) {
            return;
        }
        self.secondary_index.clear();
        if let Some(page) = self.doc.pages.get(index) {
            for (pos, st) in page.strokes.iter().enumerate() {
                if !st.is_deleted {
                    if let Some(bounds) = st.aabb() {
                        self.secondary_index.insert(pos as u64, bounds);
                    }
                }
            }
        }
        self.secondary_revision = Some(revision);
    }

    fn rebuild_spatial_index(&mut self) {
        self.secondary_revision = None;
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
        self.doc.active_page_index = idx;
        self.indexed_page_index = idx;
    }

    /// Rebuilds every page's metadata and strokes grouped by `rec.header.page_id` so multi-page
    /// notebooks (including empty pages) NEVER collapse or disappear on WAL recovery (C1 + N4 + N4b).
    fn rebuild_pages_from_crdt(&mut self) {
        let active_id = self
            .doc
            .pages
            .get(self.current_page_index)
            .map(|p| p.id.clone());
        let mut page_lookup: HashMap<[u8; 16], usize> = HashMap::new();

        let deleted_pages: HashSet<[u8; 16]> = self
            .crdt_state
            .all_records()
            .filter(|r| r.header.op_kind == OP_KIND_DELETE_PAGE)
            .map(|r| r.header.page_id)
            .collect();
        self.doc
            .pages
            .retain(|p| !deleted_pages.contains(&string_id_to_bytes16(&p.id)));
        for (i, p) in self.doc.pages.iter_mut().enumerate() {
            p.strokes.clear();
            page_lookup.insert(string_id_to_bytes16(&p.id), i);
        }
        let mut page_order: Option<Vec<String>> = None;
        let mut explicit_pages = HashSet::new();
        let mut overlays: HashMap<[u8; 16], String> = HashMap::new();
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
                OP_KIND_REORDER_PAGES => {
                    if decode_element_id_from_payload(&rec.payload).ok().as_deref()
                        == Some("$order")
                    {
                        if let Some(raw) = rec
                            .payload
                            .get(16..)
                            .and_then(|p| core::str::from_utf8(p).ok())
                        {
                            let ids: Vec<String> = raw
                                .split("\n")
                                .filter(|id| sf_protocol::mathnote_v2::is_safe_id(id))
                                .map(str::to_owned)
                                .collect();
                            if !ids.is_empty() && ids.len() <= MAX_ORDER_PAGES {
                                page_order = Some(ids);
                            }
                        }
                    }
                }
                OP_KIND_UPSERT_PAGE => {
                    explicit_pages.insert(rec.header.page_id);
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
                OP_KIND_UPSERT_TEXT
                    if decode_element_id_from_payload(&rec.payload).ok().as_deref()
                        == Some("$overlay") =>
                {
                    if let Some(raw) = rec
                        .payload
                        .get(18..)
                        .and_then(|v| core::str::from_utf8(v).ok())
                    {
                        if sf_protocol::json::parse(raw).is_ok() {
                            overlays.insert(rec.header.page_id, raw.to_owned());
                        }
                    }
                }
                OP_KIND_ADD_STROKE => {
                    if deleted_pages.contains(&rec.header.page_id) {
                        continue;
                    }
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

        if let Some(order) = page_order {
            let ordered_ids: HashSet<[u8; 16]> =
                order.iter().map(|id| string_id_to_bytes16(id)).collect();
            // A fresh engine's implicit page-0 is a placeholder when it is absent from
            // the explicit order and has never received page metadata or content.
            self.doc.pages.retain(|p| {
                p.id != "page-0"
                    || ordered_ids.contains(&string_id_to_bytes16(&p.id))
                    || explicit_pages.contains(&string_id_to_bytes16(&p.id))
                    || !p.strokes.is_empty()
                    || overlays.contains_key(&string_id_to_bytes16(&p.id))
            });
            for id in &order {
                let pid = string_id_to_bytes16(id);
                if !deleted_pages.contains(&pid) && !page_lookup.contains_key(&pid) {
                    page_lookup.insert(pid, self.doc.pages.len());
                    self.doc.pages.push(sf_protocol::model::NotePage::new(id));
                }
            }
            let rank: HashMap<[u8; 16], usize> = order
                .iter()
                .enumerate()
                .map(|(i, id)| (string_id_to_bytes16(id), i))
                .collect();
            self.doc.pages.sort_by_key(|p| {
                (
                    rank.get(&string_id_to_bytes16(&p.id))
                        .copied()
                        .unwrap_or(usize::MAX),
                    p.id.clone(),
                )
            });
        }
        if let Some(index) = active_id.and_then(|id| self.page_index_by_id(&id)) {
            self.current_page_index = index;
        } else {
            self.reset_gesture();
            self.laser_trail.clear();
            self.discard_input();
            self.current_page_index = 0;
        }
        self.clear_selection();
        if self.doc.pages.is_empty() {
            self.doc
                .pages
                .push(sf_protocol::model::NotePage::new("page-0"));
            self.current_page_index = 0;
        }
        self.current_page_index = self.current_page_index.min(self.doc.pages.len() - 1);
        for page in &mut self.doc.pages {
            if let Some(raw) = overlays.get(&string_id_to_bytes16(&page.id)) {
                page.overlay_json = raw.clone();
                page.bookmarked = sf_protocol::json::parse(raw)
                    .ok()
                    .and_then(|v| v.get("bookmarked").and_then(|x| x.as_bool()))
                    .unwrap_or(false);
            }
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
        self.append_wal_checked(rec);
    }

    fn record_page_order(&mut self) {
        // Merged legacy documents may already exceed the wire limit. Never emit a partial order.
        if self.doc.pages.len() > MAX_ORDER_PAGES {
            return;
        }
        let mut payload = encode_tombstone_payload("$order", 0);
        payload.extend_from_slice(
            self.doc
                .pages
                .iter()
                .map(|p| p.id.as_str())
                .collect::<Vec<_>>()
                .join("\n")
                .as_bytes(),
        );
        let rec = WalRecord {
            header: OpHeader {
                op_id: self.lamport.tick(),
                target_op_id: 0,
                page_id: [0; 16],
                op_kind: OP_KIND_REORDER_PAGES,
                payload_encoding: ENCODING_RAW,
                flags: 0,
            },
            payload,
        };
        self.crdt_state.apply(rec.clone());
        self.append_wal_checked(rec);
    }

    fn record_overlay(&mut self, page_id: &str, raw: &str) {
        let _ = self.try_record_overlay(page_id, raw);
    }

    fn try_record_overlay(&mut self, page_id: &str, raw: &str) -> Result<(), String> {
        let mut payload = encode_tombstone_payload("$overlay", 0);
        payload.extend_from_slice(raw.as_bytes());
        let rec = WalRecord {
            header: OpHeader {
                op_id: self.lamport.tick(),
                target_op_id: 0,
                page_id: string_id_to_bytes16(page_id),
                op_kind: OP_KIND_UPSERT_TEXT,
                payload_encoding: ENCODING_RAW,
                flags: 0,
            },
            payload,
        };
        if let Some(writer) = self.wal_writer.as_ref() {
            if let Err(err) = writer.append_transactional(rec.clone()) {
                self.record_wal_error(err.clone());
                return Err(err);
            }
        }
        self.crdt_state.apply(rec);
        Ok(())
    }

    fn record_stroke_op(
        &mut self,
        page_id_str: &str,
        stroke: &mut InkStroke,
        ts_ms: i64,
    ) -> (i64, i32) {
        let op = self.lamport.tick();
        let (version, nonce) = op.to_collab_stamp();
        stroke.version = version;
        stroke.version_nonce = nonce;
        let payload = match encode_stroke_payload(stroke, ts_ms) {
            Ok(p) => p,
            Err(err) => {
                self.record_wal_error(err);
                return (version, nonce);
            }
        };
        let rec = WalRecord {
            header: OpHeader {
                op_id: op,
                target_op_id: 0,
                page_id: string_id_to_bytes16(page_id_str),
                op_kind: OP_KIND_ADD_STROKE,
                payload_encoding: ENCODING_ZIGZAG_STROKE,
                flags: 0,
            },
            payload,
        };
        self.crdt_state.apply(rec.clone());
        self.append_wal_checked(rec);
        (version, nonce)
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
        self.append_wal_checked(rec);
    }

    fn persist_new_stroke(&mut self, pts: Vec<StrokePoint>, timestamp_ns: u64, push_undo: bool) {
        if pts.is_empty() {
            return;
        }
        let op = self.lamport.tick();
        let (version, nonce) = op.to_collab_stamp();
        let mut stroke_id = String::with_capacity(STROKE_ID_CAPACITY);
        let _ = write!(
            &mut stroke_id,
            "st-{}-{}-{}",
            op.device_id.to_hex(),
            op.clock,
            op.seq
        );
        let stroke = InkStroke {
            id: stroke_id.clone(),
            tool: self.brush.tool,
            color_argb: self.brush.color_argb,
            width: self.brush.base_width,
            alpha: (self.brush.alpha.clamp(0.0, 1.0)
                * 255.0
                * if self.brush.tool == ToolType::Pencil {
                    self.brush.pencil_grade.alpha()
                } else {
                    1.0
                })
            .round() as u8,
            points: pts,
            nib_style: self.brush.nib_style,
            dashed: self.brush.dashed,
            filled: self.brush.filled,
            double_arrow: self.brush.double_arrow,
            version,
            version_nonce: nonce,
            is_deleted: false,
            layer_id: 0,
        };
        let aabb = stroke.aabb();
        let page_id_str = self.current_page_mut().id.clone();
        let page_idx = self.current_page_index;
        let ts_ms = (timestamp_ns / 1_000_000) as i64;
        let payload = match encode_stroke_payload(&stroke, ts_ms) {
            Ok(p) => p,
            Err(err) => {
                self.record_wal_error(err);
                return;
            }
        };
        let rec = WalRecord {
            header: OpHeader {
                op_id: op,
                target_op_id: 0,
                page_id: string_id_to_bytes16(&page_id_str),
                op_kind: OP_KIND_ADD_STROKE,
                payload_encoding: ENCODING_ZIGZAG_STROKE,
                flags: 0,
            },
            payload,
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
            let inserted = sf_scene::tile_manager::next_generation();
            self.tile_manager.invalidate_world_rect(page_idx as u32, b);

            self.pending_bake_strokes.push(PendingBakeStroke {
                inserted,
                stroke_id: stroke_id.clone(),
                page_index: page_idx as u32,
                aabb: b,
            });
        }
        if push_undo {
            self.undo_stack.push(UndoEntry::AddStroke {
                page_id: page_id_str,
                stroke_id,
            });
        }
        self.crdt_state.apply(rec.clone());
        self.append_wal_checked(rec);
    }

    fn apply_eraser_at(&mut self, x: f32, y: f32, timestamp_ns: u64) {
        let (a, b) = self.eraser_pos.replace((x, y)).unwrap_or((x, y));
        let radius = (self.brush.base_width * 0.5).clamp(3., 48.);
        let query = [
            a.min(x) - radius,
            b.min(y) - radius,
            a.max(x) + radius,
            b.max(y) + radius,
        ];
        let mut hits = std::mem::take(&mut self.erase_hits);
        self.spatial_index
            .query_with_scratch(query, &mut hits, &mut self.query_seen_scratch);
        let idx = self.current_page_index;
        for &sid in &hits {
            let Some(&pos) = self.stroke_index_map.get(&sid) else {
                continue;
            };
            let st = &mut self.doc.pages[idx].strokes[pos];
            if st.is_deleted {
                continue;
            }
            let (runs, max_half_width) = if self.precision.is_some() {
                let Some(runs) = split_with_extent(st, a, b, x, y, radius) else {
                    continue;
                };
                runs
            } else {
                if !stroke_hits_capsule(st, a, b, x, y, radius)
                    || !self.eraser_touched_ids.insert(st.id.clone())
                {
                    continue;
                }
                (vec![], 0.)
            };
            st.is_deleted = true;
            self.live_stroke_count = self.live_stroke_count.saturating_sub(1);
            self.spatial_index.remove(sid);
            self.stroke_index_map.remove(&sid);
            self.stroke_id_to_spatial.remove(&st.id);
            let Some(session) = self.precision.as_mut() else {
                let id = st.id.clone();
                if let Some(rect) = st.aabb() {
                    self.tile_manager.invalidate_world_rect(idx as u32, rect)
                }
                let page_id = self.doc.pages[idx].id.clone();
                self.undo_stack.push(UndoEntry::EraseStroke {
                    page_id: page_id.clone(),
                    stroke_id: id.clone(),
                });
                self.record_tombstone_op(&page_id, &id, (timestamp_ns / 1_000_000) as i64);
                continue;
            };
            // Allow for the centerline threshold, the visible round cap and filtered debris.
            let pad = 2. * max_half_width + 1.5;
            let rect = [
                query[0] - pad,
                query[1] - pad,
                query[2] + pad,
                query[3] + pad,
            ];
            let d = self.erase_dirty.get_or_insert(rect);
            *d = [
                d[0].min(rect[0]),
                d[1].min(rect[1]),
                d[2].max(rect[2]),
                d[3].max(rect[3]),
            ];
            if pos < session.base {
                session.originals.push(pos)
            } else {
                session.free.push(pos)
            }
            if runs.is_empty() {
                continue;
            }
            // Copy style without cloning the source point buffer.
            let points = std::mem::take(&mut st.points);
            let mut style = st.clone();
            st.points = points;
            style.is_deleted = false;
            for run in runs {
                let strokes = &mut self.doc.pages[idx].strokes;
                let dest = session.free.pop().unwrap_or(strokes.len());
                let mut frag = style.clone();
                frag.points = run;
                frag.id = format!(":erase:{dest}");
                let sid = self.next_spatial_id;
                self.next_spatial_id += 1;
                let Some(bounds) = frag.aabb() else { continue };
                self.spatial_index.insert(sid, bounds);
                self.stroke_index_map.insert(sid, dest);
                self.stroke_id_to_spatial.insert(frag.id.clone(), sid);
                if dest == strokes.len() {
                    strokes.push(frag)
                } else {
                    strokes[dest] = frag
                }
                self.live_stroke_count += 1;
            }
        }
        self.erase_hits = hits;
    }
    fn end_erase(&mut self, cancel: bool, ts_ms: i64) {
        if self.eraser_pos.take().is_none() {
            return;
        }
        self.eraser_touched_ids.clear();
        let Some(session) = self.precision.take() else {
            self.undo_stack.finish_group();
            return;
        };
        if session.originals.is_empty() {
            return;
        }
        let page_idx = self.current_page_index;
        let page = &mut self.doc.pages[page_idx];
        let fragments = page.strokes.split_off(session.base);
        // Only touch indices owned by this gesture, even on a very large page.
        for f in fragments.iter().filter(|f| !f.is_deleted) {
            if let Some(id) = self.stroke_id_to_spatial.remove(&f.id) {
                self.stroke_index_map.remove(&id);
                self.spatial_index.remove(id);
            }
            self.live_stroke_count = self.live_stroke_count.saturating_sub(1);
        }
        self.secondary_revision = None;
        if cancel {
            for i in session.originals {
                let st = &mut page.strokes[i];
                st.is_deleted = false;
                self.live_stroke_count += 1;
                if let Some(rect) = st.aabb() {
                    let sid = self.next_spatial_id;
                    self.next_spatial_id += 1;
                    self.spatial_index.insert(sid, rect);
                    self.stroke_index_map.insert(sid, i);
                    self.stroke_id_to_spatial.insert(st.id.clone(), sid);
                    self.tile_manager
                        .invalidate_world_rect(page_idx as u32, rect)
                }
            }
        } else {
            let page_id_str = page.id.clone();
            self.undo_stack.begin_group();
            for i in session.originals {
                let id = self.doc.pages[page_idx].strokes[i].id.clone();
                self.undo_stack.push(UndoEntry::EraseStroke {
                    page_id: page_id_str.clone(),
                    stroke_id: id.clone(),
                });
                self.record_tombstone_op(&page_id_str, &id, ts_ms);
            }
            for mut frag in fragments.into_iter().filter(|f| !f.is_deleted) {
                let op = self.lamport.tick();
                let (version, nonce) = op.to_collab_stamp();
                let mut new_id = String::with_capacity(STROKE_ID_CAPACITY);
                let _ = write!(
                    &mut new_id,
                    "st-{}-{}-{}",
                    op.device_id.to_hex(),
                    op.clock,
                    op.seq
                );
                frag.id = new_id.clone();
                frag.version = version;
                frag.version_nonce = nonce;
                frag.is_deleted = false;

                let payload = match encode_stroke_payload(&frag, ts_ms) {
                    Ok(p) => p,
                    Err(err) => {
                        self.record_wal_error(err);
                        continue;
                    }
                };
                let rec = WalRecord {
                    header: OpHeader {
                        op_id: op,
                        target_op_id: 0,
                        page_id: string_id_to_bytes16(&page_id_str),
                        op_kind: OP_KIND_ADD_STROKE,
                        payload_encoding: ENCODING_ZIGZAG_STROKE,
                        flags: 0,
                    },
                    payload,
                };
                let sid = self.next_spatial_id;
                self.next_spatial_id += 1;
                let Some(bounds) = frag.aabb() else { continue };
                self.spatial_index.insert(sid, bounds);
                self.stroke_index_map
                    .insert(sid, self.doc.pages[page_idx].strokes.len());
                self.stroke_id_to_spatial.insert(new_id.clone(), sid);
                self.live_stroke_count += 1;
                self.doc.pages[page_idx].strokes.push(frag);
                self.undo_stack.push(UndoEntry::AddStroke {
                    page_id: page_id_str.clone(),
                    stroke_id: new_id.clone(),
                });

                self.crdt_state.apply(rec.clone());
                self.append_wal_checked(rec);
            }
            self.undo_stack.finish_group();
        }
    }

    fn discard_input(&mut self) {
        // SAFETY: only the owner thread consumes this engine's input ring.
        unsafe { while self.input_ring.try_pop_spsc().is_some() {} }
    }

    fn reset_gesture(&mut self) {
        self.end_erase(true, 0);
        self.active_stroke.clear();
        self.active_in_flight = false;
        self.drag_start = None;
        self.drag_current = None;
        self.hover_visible = false;
        self.lasso_polygon.clear();
        self.lasso_rect_origin = None;
        self.filter.reset();
    }

    fn clear_selection(&mut self) {
        if let Some(preview) = self.selection_preview.take() {
            for (_, orig) in &preview.originals {
                if let Some(b) = orig.aabb() {
                    self.tile_manager
                        .invalidate_world_rect(preview.page_index as u32, b);
                }
            }
        }
        self.selected_stroke_ids.clear();
        self.lasso_polygon.clear();
        self.lasso_rect_origin = None;
    }

    fn switch_page(&mut self, index: usize) {
        self.reset_gesture();
        self.clear_selection();
        self.laser_trail.clear();
        self.current_page_index = index;
        self.pending_bake_key = None;
        // Off-page dirty slots keep their dirty bit and are scheduled on demand.
        self.tile_manager.clear_dirty();
        self.pending_bake_strokes.clear();
        self.rebuild_spatial_index();
    }

    fn active_feel(&self) -> SFInkFeelConfig {
        match self.brush.nib_style {
            PenNibStyle::Ballpoint => self.ballpoint_feel,
            _ => self.fountain_feel,
        }
    }

    fn commit_active_stroke(&mut self, timestamp_ns: u64) {
        let feel = self.active_feel();
        let pts = self
            .active_stroke
            .finalize_with_brush_and_feel(self.brush, feel);
        self.active_in_flight = false;
        self.filter.reset();
        self.persist_new_stroke(pts, timestamp_ns, true);
    }
}

/// # Safety
/// A non-null pointer must refer to a readable, NUL-terminated C string
/// that remains live and immutable for the entire returned borrow.
unsafe fn cstr_to_str<'a>(ptr: *const c_char) -> Option<&'a str> {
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

// Reject foreign handles before constructing references, including in release.
thread_local! {
    static OWNED: RefCell<HashSet<*const SFEngine>> = RefCell::new(HashSet::new());
}
unsafe fn owned_mut<'a>(p: *mut SFEngine) -> Option<&'a mut SFEngine> {
    if OWNED.with(|set| set.borrow().contains(&p.cast_const())) {
        p.as_mut()
    } else {
        None
    }
}
unsafe fn owned_ref<'a>(p: *const SFEngine) -> Option<&'a SFEngine> {
    if OWNED.with(|set| set.borrow().contains(&p)) {
        p.as_ref()
    } else {
        None
    }
}

#[no_mangle]
pub extern "C" fn sf_engine_create(config: SFEngineConfig) -> *mut SFEngine {
    let p = Box::into_raw(Box::new(SFEngine::new(config)));
    OWNED.with(|set| set.borrow_mut().insert(p.cast_const()));
    p
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_destroy(engine: *mut SFEngine) {
    if OWNED.with(|set| set.borrow_mut().remove(&engine.cast_const())) {
        drop(Box::from_raw(engine));
    }
}

#[inline]
fn sanitize_buffer<T>(ptr: &mut *mut T, cap: &mut u32) {
    let max_elems = (isize::MAX as usize) / core::mem::size_of::<T>().max(1);
    if ptr.is_null()
        || !ptr.is_aligned()
        || *cap == 0
        || (*cap as usize) > max_elems
        || ptr
            .addr()
            .checked_add(*cap as usize * size_of::<T>())
            .is_none()
    {
        *ptr = core::ptr::null_mut();
        *cap = 0;
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_bind_shared_buffers(
    engine: *mut SFEngine,
    mut buffers: SFSharedBuffers,
) {
    if let Some(eng) = owned_mut(engine) {
        eng.assert_owner_thread();
        sanitize_buffer(&mut buffers.live_vertex_ptr, &mut buffers.live_vertex_cap);
        sanitize_buffer(&mut buffers.cubic_ptr, &mut buffers.cubic_cap);
        sanitize_buffer(&mut buffers.style_ptr, &mut buffers.style_cap);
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
    if !in_world(sample.x, sample.y)
        || ![
            sample.force,
            sample.altitude,
            sample.azimuth_x,
            sample.azimuth_y,
        ]
        .iter()
        .all(|v| v.is_finite())
    {
        return false;
    }
    match owned_ref(engine) {
        Some(eng) => eng.input_ring.try_push_control_aware(sample),
        None => false,
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_input_dropped_count(engine: *const SFEngine) -> u64 {
    match owned_ref(engine) {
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
    sf_engine_set_brush_ex(
        engine, tool, nib_style, 1, 0, color_argb, width, alpha, false, false, false,
    );
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn sf_engine_set_brush_ex(
    engine: *mut SFEngine,
    tool: u8,
    nib_style: u8,
    pencil_grade: u8,
    eraser_mode: u8,
    color_argb: u32,
    width: f32,
    alpha: f32,
    dashed: bool,
    filled: bool,
    double_arrow: bool,
) {
    sf_engine_flush_input(engine);
    if let Some(eng) = owned_mut(engine) {
        let grade = match pencil_grade {
            0 => PencilGrade::H2,
            2 => PencilGrade::B2,
            3 => PencilGrade::B4,
            _ => PencilGrade::Hb,
        };
        let emode = if eraser_mode == 1 {
            EraserMode::Precision
        } else {
            EraserMode::Stroke
        };
        if ToolType::from_u8(tool) != eng.brush.tool || emode != eng.brush.eraser_mode {
            eng.reset_gesture();
        }
        eng.brush = BrushParams {
            tool: ToolType::from_u8(tool),
            nib_style: PenNibStyle::from_u8(nib_style),
            pencil_grade: grade,
            eraser_mode: emode,
            color_argb,
            base_width: if width.is_finite() {
                width.clamp(
                    0.5,
                    if ToolType::from_u8(tool) == ToolType::Eraser {
                        96.
                    } else {
                        80.
                    },
                )
            } else {
                3.
            },
            alpha: if alpha.is_finite() {
                alpha.clamp(0.05, 1.)
            } else {
                1.
            },
            dashed,
            filled,
            double_arrow,
        };
        let feel = eng.active_feel();
        eng.filter.update_params(
            feel.one_euro_min_cutoff,
            feel.one_euro_beta,
            feel.one_euro_d_cutoff,
        );
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_get_feel_config(
    engine: *const SFEngine,
    nib_style: u8,
) -> SFInkFeelConfig {
    let nib = PenNibStyle::from_u8(nib_style);
    match owned_ref(engine) {
        Some(eng) => match nib {
            PenNibStyle::Ballpoint => eng.ballpoint_feel,
            _ => eng.fountain_feel,
        },
        None => SFInkFeelConfig::default_for_nib(nib),
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_set_feel_config(
    engine: *mut SFEngine,
    nib_style: u8,
    config: SFInkFeelConfig,
) {
    let Some(eng) = owned_mut(engine) else {
        return;
    };
    eng.assert_owner_thread();
    let clean = config.sanitized();
    let nib = PenNibStyle::from_u8(nib_style);
    match nib {
        PenNibStyle::Ballpoint => eng.ballpoint_feel = clean,
        _ => eng.fountain_feel = clean,
    }
    let active_matches = eng.brush.tool == ToolType::Pen
        && matches!(
            (eng.brush.nib_style, nib),
            (PenNibStyle::Ballpoint, PenNibStyle::Ballpoint)
                | (PenNibStyle::Fountain, PenNibStyle::Fountain)
                | (PenNibStyle::Calligraphy, PenNibStyle::Fountain)
        );
    if active_matches {
        eng.filter.update_params(
            clean.one_euro_min_cutoff,
            clean.one_euro_beta,
            clean.one_euro_d_cutoff,
        );
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_reset_feel_config(
    engine: *mut SFEngine,
    nib_style: u8,
) -> SFInkFeelConfig {
    let nib = PenNibStyle::from_u8(nib_style);
    let def = SFInkFeelConfig::default_for_nib(nib);
    sf_engine_set_feel_config(engine, nib_style, def);
    def
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_paper_theme(engine: *const SFEngine) -> u8 {
    owned_ref(engine).map_or(0, |e| e.doc.paper_theme as u8)
}
#[no_mangle]
pub unsafe extern "C" fn sf_engine_canvas_mode(engine: *const SFEngine) -> u8 {
    owned_ref(engine).map_or(0, |e| e.doc.mode as u8)
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_set_canvas_mode(engine: *mut SFEngine, canvas_mode: u8) {
    if let Some(eng) = owned_mut(engine) {
        eng.doc.mode = if canvas_mode == 1 {
            CanvasMode::Infinite
        } else {
            CanvasMode::A4Paged
        };
        let meta_op = eng.lamport.tick();
        let meta_rec = WalRecord {
            header: OpHeader {
                op_id: meta_op,
                target_op_id: 0,
                page_id: [0u8; 16],
                op_kind: OP_KIND_UPDATE_NOTEBOOK_META,
                payload_encoding: ENCODING_RAW,
                flags: 0,
            },
            payload: encode_notebook_meta_payload(eng.doc.paper_theme as u8, eng.doc.mode as u8, 0),
        };
        eng.crdt_state.apply(meta_rec.clone());
        eng.append_wal_checked(meta_rec);
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_set_paper(
    engine: *mut SFEngine,
    paper_style: u8,
    paper_theme: u8,
    opacity: u8,
) {
    if let Some(eng) = owned_mut(engine) {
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
        eng.append_wal_checked(meta_rec);
        eng.tile_manager.invalidate_world_rect(
            page_idx as u32,
            [0.0, 0.0, A4_LOGICAL_WIDTH, A4_LOGICAL_HEIGHT],
        );
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_set_page_paper(
    engine: *mut SFEngine,
    page_index: u32,
    paper_style: u8,
    opacity: u8,
) -> bool {
    let Some(eng) = owned_mut(engine) else {
        return false;
    };
    let idx = page_index as usize;
    let Some(page) = eng.doc.pages.get_mut(idx) else {
        return false;
    };
    let clamped_opacity = opacity.min(100);
    page.paper_style = PaperStyle::from_u8(paper_style);
    page.paper_options.opacity = clamped_opacity;
    let page_id_str = page.id.clone();
    eng.record_page_op(&page_id_str, paper_style, clamped_opacity, 0);
    eng.tile_manager
        .invalidate_world_rect(page_index, [0.0, 0.0, A4_LOGICAL_WIDTH, A4_LOGICAL_HEIGHT]);
    true
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_add_page(
    engine: *mut SFEngine,
    page_id_utf8: *const c_char,
    paper_style: u8,
    opacity: u8,
) -> i32 {
    let (Some(eng), Some(page_id_str)) = (owned_mut(engine), cstr_to_str(page_id_utf8)) else {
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
        if new_idx >= MAX_ORDER_PAGES {
            return -1;
        }
        let mut page = sf_protocol::model::NotePage::new(page_id_str);
        page.paper_style = PaperStyle::from_u8(paper_style);
        page.paper_options.opacity = clamped_opacity;
        eng.doc.pages.push(page);
        new_idx
    };

    eng.record_page_op(page_id_str, paper_style, clamped_opacity, 0);
    eng.record_page_order();
    eng.tile_manager
        .invalidate_world_rect(idx as u32, [0.0, 0.0, A4_LOGICAL_WIDTH, A4_LOGICAL_HEIGHT]);
    idx as i32
}

const MAX_ORDER_PAGES: usize = 2000;

fn copied_stroke_id(page: &str, suffix: &str) -> String {
    // Safe page IDs are ASCII. Stroke identity is scoped to the page.
    format!("{}-{suffix}", &page[..page.len().min(127 - suffix.len())])
}

#[test]
fn copied_ids_fit_wire_format() {
    let page = "a".repeat(128);
    let id = copied_stroke_id(&page, &usize::MAX.to_string());
    assert!(sf_protocol::mathnote_v2::is_safe_id(&id));
    assert_ne!(id, copied_stroke_id(&page, "1"));
}

/// Duplicate a page with a caller-supplied unique page ID; returns its index or -1.
#[no_mangle]
pub unsafe extern "C" fn sf_engine_duplicate_page(
    engine: *mut SFEngine,
    source: u32,
    new_id: *const c_char,
) -> i32 {
    let (Some(eng), Some(id)) = (owned_mut(engine), cstr_to_str(new_id)) else {
        return -1;
    };
    eng.end_erase(true, 0);
    if eng.doc.pages.len() >= MAX_ORDER_PAGES
        || !sf_protocol::mathnote_v2::is_safe_id(id)
        || eng.page_index_by_id(id).is_some()
    {
        return -1;
    }
    let Some(mut page) = eng.doc.pages.get(source as usize).cloned() else {
        return -1;
    };
    page.id = id.to_owned();
    eng.record_page_op(id, page.paper_style as u8, page.paper_options.opacity, 0);
    eng.record_overlay(id, &page.overlay_json);
    for (i, stroke) in page
        .strokes
        .iter_mut()
        .filter(|s| !s.is_deleted)
        .enumerate()
    {
        stroke.id = copied_stroke_id(id, &i.to_string());
        eng.record_stroke_op(id, stroke, 0);
    }
    page.strokes.retain(|s| !s.is_deleted);
    let idx = eng.doc.pages.len();
    eng.doc.pages.push(page);
    eng.record_page_order();
    idx as i32
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_set_page_overlay(
    engine: *mut SFEngine,
    index: u32,
    json: *const c_char,
) -> bool {
    let (Some(eng), Some(raw)) = (owned_mut(engine), cstr_to_str(json)) else {
        return false;
    };
    if raw.len() > 1024 * 1024 {
        return false;
    }
    let Ok(parsed) = sf_protocol::json::parse(raw) else {
        return false;
    };
    let bookmarked = parsed
        .get("bookmarked")
        .and_then(|x| x.as_bool())
        .unwrap_or(false);
    let Some(id) = eng.doc.pages.get(index as usize).map(|p| p.id.clone()) else {
        return false;
    };
    if eng.try_record_overlay(&id, raw).is_err() {
        return false;
    }
    if let Some(page) = eng.doc.pages.get_mut(index as usize) {
        page.overlay_json = raw.to_owned();
        page.bookmarked = bookmarked;
        true
    } else {
        false
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_page_bookmarked(engine: *const SFEngine, index: u32) -> bool {
    owned_ref(engine)
        .and_then(|e| e.doc.pages.get(index as usize))
        .is_some_and(|p| p.bookmarked)
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_hide_hover(engine: *mut SFEngine) {
    if let Some(eng) = owned_mut(engine) {
        eng.hover_visible = false;
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_page_overlay(
    engine: *const SFEngine,
    index: u32,
) -> SFStringResult {
    match owned_ref(engine).and_then(|e| e.doc.pages.get(index as usize)) {
        Some(p) => ok_string(p.overlay_json.clone()),
        None => err_string("invalid page"),
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_page_id(engine: *const SFEngine, index: u32) -> SFStringResult {
    match owned_ref(engine).and_then(|e| e.doc.pages.get(index as usize)) {
        Some(p) => ok_string(p.id.clone()),
        None => err_string("invalid page"),
    }
}

/// Reorders a page from `from_index` to `to_index`, keeping the active logical page selected
/// and appending a durable `$order` WAL record (V15 §23.3).
#[no_mangle]
pub unsafe extern "C" fn sf_engine_move_page(
    engine: *mut SFEngine,
    from_index: u32,
    to_index: u32,
) -> bool {
    let Some(eng) = owned_mut(engine) else {
        return false;
    };
    eng.end_erase(true, 0);
    let len = eng.doc.pages.len();
    let from = from_index as usize;
    let to = to_index as usize;
    if from >= len || to >= len {
        return false;
    }
    if from == to {
        return true;
    }
    let active_id = eng
        .doc
        .pages
        .get(eng.current_page_index)
        .map(|p| p.id.clone());
    eng.clear_selection();
    let page = eng.doc.pages.remove(from);
    eng.doc.pages.insert(to, page);
    if let Some(id) = active_id {
        if let Some(new_idx) = eng.doc.pages.iter().position(|p| p.id == id) {
            eng.current_page_index = new_idx;
        }
    }
    eng.record_page_order();
    eng.document_token = sf_scene::tile_manager::next_generation();
    eng.tile_manager = SparseTileManager::new(eng.tile_manager.capacity());
    eng.pending_bake_key = None;
    eng.pending_bake_strokes.clear();
    eng.rebuild_spatial_index();
    true
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_page_count(engine: *const SFEngine) -> u32 {
    owned_ref(engine)
        .map(|e| e.doc.pages.len() as u32)
        .unwrap_or(0)
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_delete_page(engine: *mut SFEngine, page_index: u32) -> bool {
    let Some(eng) = owned_mut(engine) else {
        return false;
    };
    eng.end_erase(true, 0);
    let idx = page_index as usize;
    if eng.doc.pages.len() <= 1 || idx >= eng.doc.pages.len() {
        return false;
    }
    if idx == eng.current_page_index {
        eng.reset_gesture();
        eng.laser_trail.clear();
        eng.discard_input();
    }
    let page_id = eng.doc.pages[idx].id.clone();
    let op = eng.lamport.tick();
    let rec = WalRecord {
        header: OpHeader {
            op_id: op,
            target_op_id: 0,
            page_id: string_id_to_bytes16(&page_id),
            op_kind: OP_KIND_DELETE_PAGE,
            payload_encoding: ENCODING_RAW,
            flags: OP_FLAG_TOMBSTONE,
        },
        payload: encode_tombstone_payload("$page", 0),
    };
    eng.crdt_state.apply(rec.clone());
    eng.append_wal_checked(rec);
    eng.doc.pages.remove(idx);
    eng.record_page_order();
    eng.document_token = sf_scene::tile_manager::next_generation();
    eng.tile_manager = SparseTileManager::new(eng.tile_manager.capacity());
    eng.pending_bake_key = None;
    eng.pending_bake_strokes.clear();
    eng.selected_stroke_ids.clear();
    eng.selection_preview = None;
    eng.lasso_polygon.clear();
    eng.lasso_rect_origin = None;
    eng.undo_stack = UndoStack::new();
    if idx < eng.current_page_index {
        eng.current_page_index -= 1;
    }
    if eng.current_page_index >= eng.doc.pages.len() {
        eng.current_page_index = eng.doc.pages.len() - 1;
    }
    eng.rebuild_spatial_index();
    true
}

/// Deletes a page strictly by stable `page_id` (refuses the last remaining page).
#[no_mangle]
pub unsafe extern "C" fn sf_engine_delete_page_by_id(
    engine: *mut SFEngine,
    page_id_utf8: *const c_char,
) -> bool {
    let (Some(eng), Some(page_id)) = (owned_ref(engine), cstr_to_str(page_id_utf8)) else {
        return false;
    };
    let Some(idx) = eng.page_index_by_id(page_id) else {
        return false;
    };
    sf_engine_delete_page(engine, idx as u32)
}

/// Exports a self-contained JSON snapshot of the page identified by `page_id` for 30-day Trash recovery.
#[no_mangle]
pub unsafe extern "C" fn sf_engine_export_page_snapshot(
    engine: *const SFEngine,
    page_id_utf8: *const c_char,
) -> SFStringResult {
    use sf_protocol::json::JsonValue;
    use std::collections::BTreeMap;
    let (Some(eng), Some(page_id)) = (owned_ref(engine), cstr_to_str(page_id_utf8)) else {
        return err_string("invalid engine or page_id");
    };
    let Some(idx) = eng.page_index_by_id(page_id) else {
        return err_string("page not found");
    };
    let page = &eng.doc.pages[idx];
    if idx == eng.current_page_index && eng.precision.is_some() {
        return err_string("eraser gesture in progress");
    }
    let prev_id = if idx > 0 {
        JsonValue::String(eng.doc.pages[idx - 1].id.clone())
    } else {
        JsonValue::Null
    };
    let next_id = if idx + 1 < eng.doc.pages.len() {
        JsonValue::String(eng.doc.pages[idx + 1].id.clone())
    } else {
        JsonValue::Null
    };

    let mut strokes_arr = Vec::new();
    for s in page.strokes.iter().filter(|s| !s.is_deleted) {
        let mut smap = BTreeMap::new();
        smap.insert("id".into(), JsonValue::String(s.id.clone()));
        smap.insert("tool".into(), JsonValue::Number(s.tool as u8 as f64));
        smap.insert(
            "nibStyle".into(),
            JsonValue::Number(s.nib_style as u8 as f64),
        );
        smap.insert("colorARGB".into(), JsonValue::Number(s.color_argb as f64));
        smap.insert("width".into(), JsonValue::Number(s.width as f64));
        smap.insert("alpha".into(), JsonValue::Number(s.alpha as f64));
        smap.insert("dashed".into(), JsonValue::Bool(s.dashed));
        smap.insert("filled".into(), JsonValue::Bool(s.filled));
        smap.insert("doubleArrow".into(), JsonValue::Bool(s.double_arrow));
        smap.insert("layerId".into(), JsonValue::Number(s.layer_id as f64));
        let pts = s
            .points
            .iter()
            .map(|p| {
                JsonValue::Array(vec![
                    JsonValue::Number(p.x as f64),
                    JsonValue::Number(p.y as f64),
                    JsonValue::Number(p.pressure as f64),
                    JsonValue::Number(p.tilt as f64),
                    JsonValue::Number(p.half_width as f64),
                ])
            })
            .collect();
        smap.insert("points".into(), JsonValue::Array(pts));
        strokes_arr.push(JsonValue::Object(smap));
    }

    let mut root = BTreeMap::new();
    root.insert("schemaVersion".into(), JsonValue::Number(1.0));
    root.insert("notebookId".into(), JsonValue::String(eng.doc.id.clone()));
    root.insert("pageId".into(), JsonValue::String(page.id.clone()));
    root.insert(
        "paperStyle".into(),
        JsonValue::Number(page.paper_style as u8 as f64),
    );
    root.insert(
        "paperOpacity".into(),
        JsonValue::Number(page.paper_options.opacity as f64),
    );
    root.insert("bookmarked".into(), JsonValue::Bool(page.bookmarked));
    root.insert(
        "overlayJson".into(),
        JsonValue::String(page.overlay_json.clone()),
    );
    root.insert("prevPageId".into(), prev_id);
    root.insert("nextPageId".into(), next_id);
    root.insert("originalIndex".into(), JsonValue::Number(idx as f64));
    root.insert("strokes".into(), JsonValue::Array(strokes_arr));
    ok_string(JsonValue::Object(root).to_json_string())
}

/// Restores a page from a V30 snapshot JSON using strictly greater WAL `OpId`s so old
/// `OP_KIND_DELETE_PAGE` tombstones never swallow the restored page on reopen or CRDT merge.
#[no_mangle]
pub unsafe extern "C" fn sf_engine_restore_page_snapshot(
    engine: *mut SFEngine,
    snapshot_json: *const c_char,
    prev_page_id_utf8: *const c_char,
    next_page_id_utf8: *const c_char,
    fallback_index: u32,
    force_new_page_id: bool,
) -> i32 {
    let (Some(eng), Some(raw_json)) = (owned_mut(engine), cstr_to_str(snapshot_json)) else {
        return -1;
    };
    eng.end_erase(true, 0);
    let Ok(val) = sf_protocol::json::parse(raw_json) else {
        return -1;
    };
    let Some(obj) = val.as_object() else {
        return -1;
    };
    let Some(orig_id) = obj.get("pageId").and_then(|v| v.as_str()) else {
        return -1;
    };
    let paper_style = obj
        .get("paperStyle")
        .and_then(|v| v.as_i64())
        .unwrap_or(PaperStyle::Grid as i64)
        .clamp(0, 255) as u8;
    let paper_opacity = obj
        .get("paperOpacity")
        .and_then(|v| v.as_i64())
        .unwrap_or(100)
        .clamp(0, 100) as u8;
    let bookmarked = obj
        .get("bookmarked")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let overlay_json = obj
        .get("overlayJson")
        .and_then(|v| v.as_str())
        .unwrap_or("{}");

    if eng.doc.pages.len() >= MAX_ORDER_PAGES {
        return -1;
    }
    let needs_new_id = force_new_page_id
        || !sf_protocol::mathnote_v2::is_safe_id(orig_id)
        || eng.page_index_by_id(orig_id).is_some();
    let target_id = if needs_new_id {
        let prefix: String = orig_id
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-')
            .take(64)
            .collect();
        let base = if prefix.is_empty() {
            "page".to_string()
        } else {
            prefix
        };
        let mut candidate = format!("{}-restored-{}", base, eng.lamport.current_clock() + 1);
        let mut suffix = 2u32;
        while eng.page_index_by_id(&candidate).is_some() {
            candidate = format!(
                "{}-restored-{}-{}",
                base,
                eng.lamport.current_clock() + 1,
                suffix
            );
            suffix += 1;
        }
        candidate
    } else {
        orig_id.to_string()
    };

    let prev_id = cstr_to_str(prev_page_id_utf8).filter(|s| !s.is_empty());
    let next_id = cstr_to_str(next_page_id_utf8).filter(|s| !s.is_empty());
    let insert_idx = if let Some(pid) = prev_id.and_then(|id| eng.page_index_by_id(id)) {
        pid + 1
    } else if let Some(nid) = next_id.and_then(|id| eng.page_index_by_id(id)) {
        nid
    } else {
        (fallback_index as usize).min(eng.doc.pages.len())
    };

    let mut page = sf_protocol::model::NotePage::new(&target_id);
    page.paper_style = PaperStyle::from_u8(paper_style);
    page.paper_options.opacity = paper_opacity;
    page.bookmarked = bookmarked;
    page.overlay_json = overlay_json.to_string();

    if !overlay_json.is_empty() && sf_protocol::json::parse(overlay_json).is_err() {
        return -1;
    }
    if let Some(arr) = obj.get("strokes").and_then(|v| v.as_array()) {
        let mut ids = HashSet::new();
        for (i, sv) in arr.iter().enumerate() {
            let Some(so) = sv.as_object() else { continue };
            let raw_sid = so.get("id").and_then(|v| v.as_str()).unwrap_or("s");
            let sid = if needs_new_id || !sf_protocol::mathnote_v2::is_safe_id(raw_sid) {
                copied_stroke_id(&target_id, &format!("s{i}"))
            } else {
                raw_sid.to_string()
            };
            let tool_u8 = so
                .get("tool")
                .and_then(|v| v.as_i64())
                .unwrap_or(0)
                .clamp(0, 255) as u8;
            let nib_u8 = so
                .get("nibStyle")
                .and_then(|v| v.as_i64())
                .unwrap_or(0)
                .clamp(0, 255) as u8;
            let color_argb = so
                .get("colorARGB")
                .and_then(|v| v.as_f64())
                .unwrap_or(0xFF0F172Au32 as f64)
                .clamp(0.0, u32::MAX as f64) as u32;
            let width = so.get("width").and_then(|v| v.as_f64()).unwrap_or(3.0) as f32;
            if !width.is_finite() || width <= 0.0 || width > 100_000. || !ids.insert(sid.clone()) {
                return -1;
            }
            let alpha = so
                .get("alpha")
                .and_then(|v| v.as_i64())
                .unwrap_or(255)
                .clamp(0, 255) as u8;
            let dashed = so.get("dashed").and_then(|v| v.as_bool()).unwrap_or(false);
            let filled = so.get("filled").and_then(|v| v.as_bool()).unwrap_or(false);
            let double_arrow = so
                .get("doubleArrow")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let layer_id = so
                .get("layerId")
                .and_then(|v| v.as_i64())
                .unwrap_or(0)
                .clamp(i32::MIN as i64, i32::MAX as i64) as i32;
            let mut pts = Vec::new();
            if let Some(parr) = so.get("points").and_then(|v| v.as_array()) {
                if parr.len() > sf_protocol::mathnote_v2::MAX_POINTS_PER_STROKE {
                    return -1;
                }
                for pv in parr {
                    if let Some(nums) = pv.as_array() {
                        if nums.len() >= 4 {
                            let x = nums[0].as_f64().unwrap_or(0.0) as f32;
                            let y = nums[1].as_f64().unwrap_or(0.0) as f32;
                            let pressure = nums[2].as_f64().unwrap_or(0.5) as f32;
                            let tilt = nums[3].as_f64().unwrap_or(0.0) as f32;
                            let half_width =
                                nums.get(4).and_then(|v| v.as_f64()).unwrap_or(0.0) as f32;
                            if !in_world(x, y)
                                || !pressure.is_finite()
                                || !tilt.is_finite()
                                || !(0.0..=200_000.0).contains(&half_width)
                            {
                                return -1;
                            }
                            pts.push(sf_protocol::model::StrokePoint {
                                x,
                                y,
                                pressure,
                                tilt,
                                half_width,
                            });
                        }
                    }
                }
            }
            page.strokes.push(InkStroke {
                id: sid,
                tool: sf_protocol::model::ToolType::from_u8(tool_u8),
                color_argb,
                width,
                alpha,
                points: pts,
                nib_style: sf_protocol::model::PenNibStyle::from_u8(nib_u8),
                dashed,
                filled,
                double_arrow,
                version: 0,
                version_nonce: 0,
                is_deleted: false,
                layer_id,
            });
        }
    }

    // Emit fresh strictly-greater WAL ops so restore always beats prior DELETE_PAGE tombstone.
    eng.record_page_op(&target_id, paper_style, paper_opacity, 0);
    if !overlay_json.is_empty() && overlay_json != "{}" {
        eng.record_overlay(&target_id, overlay_json);
    }
    for stroke in &mut page.strokes {
        eng.record_stroke_op(&target_id, stroke, 0);
    }
    eng.clear_selection();
    if insert_idx <= eng.current_page_index {
        eng.current_page_index += 1;
    }
    eng.doc.pages.insert(insert_idx, page);
    eng.record_page_order();
    eng.document_token = sf_scene::tile_manager::next_generation();
    eng.tile_manager = SparseTileManager::new(eng.tile_manager.capacity());
    eng.pending_bake_key = None;
    eng.pending_bake_strokes.clear();
    eng.rebuild_spatial_index();
    insert_idx as i32
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_page_paper_info(
    engine: *const SFEngine,
    page_index: u32,
    out_style: *mut u8,
    out_opacity: *mut u8,
) -> bool {
    let Some(eng) = owned_ref(engine) else {
        return false;
    };
    let Some(page) = eng.doc.pages.get(page_index as usize) else {
        return false;
    };
    if !out_style.is_null() {
        *out_style = page.paper_style as u8;
    }
    if !out_opacity.is_null() {
        *out_opacity = page.paper_options.opacity;
    }
    true
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_selection_bounds(
    engine: *const SFEngine,
    out_bounds: *mut f32,
) -> u32 {
    let Some(eng) = owned_ref(engine) else {
        return 0;
    };
    if eng.selected_stroke_ids.is_empty() {
        return 0;
    }
    let Some(page) = eng.doc.pages.get(eng.current_page_index) else {
        return 0;
    };
    let mut min_x = f32::INFINITY;
    let mut min_y = f32::INFINITY;
    let mut max_x = f32::NEG_INFINITY;
    let mut max_y = f32::NEG_INFINITY;
    let mut count = 0u32;
    for st in &page.strokes {
        if st.is_deleted || !eng.selected_stroke_ids.contains(&st.id) {
            continue;
        }
        if let Some(b) = st.aabb() {
            min_x = min_x.min(b[0]);
            min_y = min_y.min(b[1]);
            max_x = max_x.max(b[2]);
            max_y = max_y.max(b[3]);
            count += 1;
        }
    }
    if count > 0 && !out_bounds.is_null() && out_bounds.is_aligned() {
        *out_bounds.add(0) = min_x;
        *out_bounds.add(1) = min_y;
        *out_bounds.add(2) = max_x;
        *out_bounds.add(3) = max_y;
    }
    count
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_translate_selection(
    engine: *mut SFEngine,
    dx: f32,
    dy: f32,
) -> u32 {
    let Some(eng) = owned_mut(engine) else {
        return 0;
    };
    eng.end_erase(true, 0);
    eng.assert_owner_thread();
    if eng.selected_stroke_ids.is_empty() || !dx.is_finite() || !dy.is_finite() {
        return 0;
    }
    let page_id_str = eng.current_page_mut().id.clone();
    let page_idx = eng.current_page_index;
    let Some(page) = eng.doc.pages.get_mut(page_idx) else {
        return 0;
    };
    let ts_ms = (eng.last_frame_ns / 1_000_000) as i64;
    struct MovedStroke {
        idx: usize,
        stroke: InkStroke,
        old_aabb: Option<[f32; 4]>,
        new_aabb: Option<[f32; 4]>,
    }
    if !transform_fits(
        page.strokes
            .iter()
            .filter(|st| !st.is_deleted && eng.selected_stroke_ids.contains(&st.id)),
        dx,
        dy,
        1.,
        0.,
        0.,
    ) {
        return 0;
    }
    let mut moved: Vec<MovedStroke> = Vec::new();
    for (idx, st) in page.strokes.iter_mut().enumerate() {
        if st.is_deleted || !eng.selected_stroke_ids.contains(&st.id) {
            continue;
        }
        let old_aabb = st.aabb();
        for p in &mut st.points {
            p.x += dx;
            p.y += dy;
        }
        let new_aabb = st.aabb();
        moved.push(MovedStroke {
            idx,
            stroke: st.clone(),
            old_aabb,
            new_aabb,
        });
    }
    let count = moved.len() as u32;
    let moved_ids: Vec<String> = moved.iter().map(|m| m.stroke.id.clone()).collect();
    for mut item in moved {
        if let Some(b) = item.old_aabb {
            eng.tile_manager.invalidate_world_rect(page_idx as u32, b);
        }
        if let Some(b) = item.new_aabb {
            eng.tile_manager.invalidate_world_rect(page_idx as u32, b);
        }
        let (ver, nonce) = eng.record_stroke_op(&page_id_str, &mut item.stroke, ts_ms);
        if let Some(mem) = eng
            .doc
            .pages
            .get_mut(page_idx)
            .and_then(|p| p.strokes.get_mut(item.idx))
        {
            mem.version = ver;
            mem.version_nonce = nonce;
        }
    }
    if count > 0 {
        eng.undo_stack.push(UndoEntry::Translate {
            page_id: page_id_str,
            ids: moved_ids,
            dx_bits: dx.to_bits(),
            dy_bits: dy.to_bits(),
        });
        eng.rebuild_spatial_index();
    }
    count
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_scale_selection(engine: *mut SFEngine, factor: f32) -> u32 {
    let Some(eng) = owned_mut(engine) else {
        return 0;
    };
    eng.end_erase(true, 0);
    eng.assert_owner_thread();
    if eng.selected_stroke_ids.is_empty() || !factor.is_finite() || factor <= 0.0 {
        return 0;
    }
    let clamped = factor.clamp(0.1, 10.0);
    if (clamped - 1.0).abs() < 1e-4 {
        return 0;
    }
    let page_id_str = eng.current_page_mut().id.clone();
    let page_idx = eng.current_page_index;
    let Some(page) = eng.doc.pages.get(page_idx) else {
        return 0;
    };
    let mut min_x = f32::INFINITY;
    let mut min_y = f32::INFINITY;
    let mut max_x = f32::NEG_INFINITY;
    let mut max_y = f32::NEG_INFINITY;
    for st in &page.strokes {
        if st.is_deleted || !eng.selected_stroke_ids.contains(&st.id) {
            continue;
        }
        if let Some([ax0, ay0, ax1, ay1]) = st.aabb() {
            min_x = min_x.min(ax0);
            min_y = min_y.min(ay0);
            max_x = max_x.max(ax1);
            max_y = max_y.max(ay1);
        }
    }
    if !min_x.is_finite() || !max_x.is_finite() {
        return 0;
    }
    let cx = (min_x + max_x) * 0.5;
    let cy = (min_y + max_y) * 0.5;
    let ts_ms = (eng.last_frame_ns / 1_000_000) as i64;
    struct ScaledStroke {
        idx: usize,
        old: Option<[f32; 4]>,
        new: Option<[f32; 4]>,
        stroke: InkStroke,
    }
    if !transform_fits(
        page.strokes
            .iter()
            .filter(|st| !st.is_deleted && eng.selected_stroke_ids.contains(&st.id)),
        0.,
        0.,
        clamped,
        cx,
        cy,
    ) {
        return 0;
    }
    let mut scaled: Vec<ScaledStroke> = Vec::new();
    let Some(page_mut) = eng.doc.pages.get_mut(page_idx) else {
        return 0;
    };
    for (idx, st) in page_mut.strokes.iter_mut().enumerate() {
        if st.is_deleted || !eng.selected_stroke_ids.contains(&st.id) {
            continue;
        }
        let old = st.aabb();
        for p in &mut st.points {
            p.x = cx + (p.x - cx) * clamped;
            p.y = cy + (p.y - cy) * clamped;
            if p.half_width > 0.0 {
                p.half_width = (p.half_width * clamped).clamp(0.1, 200_000.0);
            }
        }
        st.width = (st.width * clamped).clamp(0.2, 200.0);
        scaled.push(ScaledStroke {
            idx,
            old,
            new: st.aabb(),
            stroke: st.clone(),
        });
    }
    let count = scaled.len() as u32;
    let ids: Vec<String> = scaled.iter().map(|s| s.stroke.id.clone()).collect();
    for mut item in scaled {
        for b in [item.old, item.new].into_iter().flatten() {
            eng.tile_manager.invalidate_world_rect(page_idx as u32, b);
        }
        let (ver, nonce) = eng.record_stroke_op(&page_id_str, &mut item.stroke, ts_ms);
        if let Some(mem) = eng
            .doc
            .pages
            .get_mut(page_idx)
            .and_then(|p| p.strokes.get_mut(item.idx))
        {
            mem.version = ver;
            mem.version_nonce = nonce;
        }
    }
    if count > 0 {
        eng.undo_stack.push(UndoEntry::Scale {
            page_id: page_id_str,
            ids,
            cx_bits: cx.to_bits(),
            cy_bits: cy.to_bits(),
            factor_bits: clamped.to_bits(),
        });
        eng.rebuild_spatial_index();
    }
    count
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_duplicate_selection(
    engine: *mut SFEngine,
    dx: f32,
    dy: f32,
) -> u32 {
    let Some(eng) = owned_mut(engine) else {
        return 0;
    };
    eng.end_erase(true, 0);
    eng.assert_owner_thread();
    if eng.selected_stroke_ids.is_empty() || !dx.is_finite() || !dy.is_finite() {
        return 0;
    }
    let page_id_str = eng.current_page_mut().id.clone();
    let page_idx = eng.current_page_index;
    let Some(page) = eng.doc.pages.get(page_idx) else {
        return 0;
    };
    let ts_ms = (eng.last_frame_ns / 1_000_000) as i64;
    let originals: Vec<InkStroke> = page
        .strokes
        .iter()
        .filter(|st| !st.is_deleted && eng.selected_stroke_ids.contains(&st.id))
        .cloned()
        .collect();
    if originals.is_empty() || !transform_fits(originals.iter(), dx, dy, 1., 0., 0.) {
        return 0;
    }
    let mut new_ids = HashSet::with_capacity(originals.len());
    eng.undo_stack.begin_group();
    for mut st in originals {
        let op = eng.lamport.tick();
        let (version, nonce) = op.to_collab_stamp();
        let mut new_id = String::with_capacity(STROKE_ID_CAPACITY);
        let _ = write!(
            &mut new_id,
            "st-{}-{}-{}",
            op.device_id.to_hex(),
            op.clock,
            op.seq
        );
        st.id = new_id.clone();
        st.version = version;
        st.version_nonce = nonce;
        st.is_deleted = false;
        for p in &mut st.points {
            p.x += dx;
            p.y += dy;
        }
        let aabb = st.aabb();
        eng.record_stroke_op(&page_id_str, &mut st, ts_ms);
        if let Some(page_mut) = eng.doc.pages.get_mut(page_idx) {
            page_mut.strokes.push(st);
        }
        eng.live_stroke_count = eng.live_stroke_count.saturating_add(1);
        if let Some(b) = aabb {
            eng.tile_manager.invalidate_world_rect(page_idx as u32, b);
        }
        eng.undo_stack.push(UndoEntry::AddStroke {
            page_id: page_id_str.clone(),
            stroke_id: new_id.clone(),
        });
        new_ids.insert(new_id);
    }
    eng.undo_stack.finish_group();
    let count = new_ids.len() as u32;
    eng.selected_stroke_ids = new_ids;
    eng.rebuild_spatial_index();
    count
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_delete_selection(engine: *mut SFEngine) -> u32 {
    let Some(eng) = owned_mut(engine) else {
        return 0;
    };
    eng.end_erase(true, 0);
    eng.assert_owner_thread();
    if eng.selected_stroke_ids.is_empty() {
        return 0;
    }
    let page_id_str = eng.current_page_mut().id.clone();
    let page_idx = eng.current_page_index;
    let ts_ms = (eng.last_frame_ns / 1_000_000) as i64;
    let ids: Vec<String> = eng.selected_stroke_ids.drain().collect();
    let mut count = 0u32;
    eng.undo_stack.begin_group();
    for id in ids {
        let mut dirty = None;
        if let Some(page) = eng.doc.pages.get_mut(page_idx) {
            for st in &mut page.strokes {
                if st.id == id && !st.is_deleted {
                    st.is_deleted = true;
                    dirty = st.aabb();
                    count += 1;
                    break;
                }
            }
        }
        if let Some(b) = dirty {
            eng.live_stroke_count = eng.live_stroke_count.saturating_sub(1);
            if let Some(sid) = eng.stroke_id_to_spatial.remove(&id) {
                eng.spatial_index.remove(sid);
                eng.stroke_index_map.remove(&sid);
            }
            eng.tile_manager.invalidate_world_rect(page_idx as u32, b);
            eng.undo_stack.push(UndoEntry::EraseStroke {
                page_id: page_id_str.clone(),
                stroke_id: id.clone(),
            });
            eng.record_tombstone_op(&page_id_str, &id, ts_ms);
        }
    }
    eng.undo_stack.finish_group();
    count
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_set_lasso_mode(engine: *mut SFEngine, mode: u8) {
    if let Some(eng) = owned_mut(engine) {
        eng.lasso_mode = if mode == 1 { 1 } else { 0 };
        eng.lasso_rect_origin = None;
        eng.lasso_polygon.clear();
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_begin_selection_transform(engine: *mut SFEngine) -> u32 {
    let Some(eng) = owned_mut(engine) else {
        return 0;
    };
    if let Some(ref existing) = eng.selection_preview {
        return existing.originals.len() as u32;
    }
    if eng.selected_stroke_ids.is_empty() {
        return 0;
    }
    let page_idx = eng.current_page_index;
    let Some(page) = eng.doc.pages.get(page_idx) else {
        return 0;
    };
    let mut originals = Vec::new();
    let mut ids = HashSet::new();
    let mut aabbs = Vec::new();
    for (pos, st) in page.strokes.iter().enumerate() {
        if st.is_deleted || !eng.selected_stroke_ids.contains(&st.id) {
            continue;
        }
        ids.insert(st.id.clone());
        if let Some(b) = st.aabb() {
            aabbs.push(b);
        }
        originals.push((pos, st.clone()));
    }
    if originals.is_empty() {
        return 0;
    }
    for b in aabbs {
        eng.tile_manager.invalidate_world_rect(page_idx as u32, b);
    }
    let count = originals.len() as u32;
    eng.selection_preview = Some(SelectionTransformPreview {
        page_index: page_idx,
        originals,
        ids,
        dx: 0.0,
        dy: 0.0,
        scale: 1.0,
        anchor_x: 0.0,
        anchor_y: 0.0,
    });
    count
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_preview_selection_transform(
    engine: *mut SFEngine,
    dx: f32,
    dy: f32,
    scale: f32,
    anchor_x: f32,
    anchor_y: f32,
) -> u32 {
    let Some(eng) = owned_mut(engine) else {
        return 0;
    };
    if !dx.is_finite()
        || !dy.is_finite()
        || !scale.is_finite()
        || scale <= 0.0
        || !anchor_x.is_finite()
        || !anchor_y.is_finite()
    {
        return 0;
    }
    let Some(preview) = eng.selection_preview.as_mut() else {
        return 0;
    };
    if !transform_fits(
        preview.originals.iter().map(|(_, st)| st),
        dx,
        dy,
        scale.clamp(0.1, 10.),
        anchor_x,
        anchor_y,
    ) {
        return 0;
    }
    preview.dx = dx;
    preview.dy = dy;
    preview.scale = scale.clamp(0.1, 10.0);
    preview.anchor_x = anchor_x;
    preview.anchor_y = anchor_y;
    preview.originals.len() as u32
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_commit_selection_transform(
    engine: *mut SFEngine,
    cancel: bool,
) -> u32 {
    let Some(eng) = owned_mut(engine) else {
        return 0;
    };
    let Some(preview) = eng.selection_preview.take() else {
        return 0;
    };
    let page_idx = preview.page_index;
    let dx = preview.dx;
    let dy = preview.dy;
    let scale = preview.scale.clamp(0.1, 10.0);
    let ax = preview.anchor_x;
    let ay = preview.anchor_y;

    let is_noop = dx.abs() < 1e-4 && dy.abs() < 1e-4 && (scale - 1.0).abs() < 1e-4;
    if cancel || is_noop {
        for (_, orig) in &preview.originals {
            if let Some(b) = orig.aabb() {
                eng.tile_manager.invalidate_world_rect(page_idx as u32, b);
            }
        }
        return if cancel {
            preview.originals.len() as u32
        } else {
            0
        };
    }

    let Some(page_id_str) = eng.doc.pages.get(page_idx).map(|p| p.id.clone()) else {
        return 0;
    };
    let ts_ms = (eng.last_frame_ns / 1_000_000) as i64;
    type CommittedStroke = (Option<usize>, InkStroke, Option<[f32; 4]>, Option<[f32; 4]>);
    let mut committed: Vec<CommittedStroke> = Vec::new();
    for (pos, orig) in preview.originals {
        let mut resolved_idx: Option<usize> = None;
        let target = eng.doc.pages.get_mut(page_idx).and_then(|page| {
            if page
                .strokes
                .get(pos)
                .is_some_and(|st| st.id == orig.id && !st.is_deleted)
            {
                resolved_idx = Some(pos);
                page.strokes.get_mut(pos)
            } else if let Some(found_pos) = page
                .strokes
                .iter()
                .position(|st| st.id == orig.id && !st.is_deleted)
            {
                resolved_idx = Some(found_pos);
                page.strokes.get_mut(found_pos)
            } else {
                None
            }
        });
        let Some(st) = target else {
            continue;
        };
        let old_aabb = orig.aabb();
        *st = orig;
        for p in &mut st.points {
            p.x = ax + (p.x - ax) * scale + dx;
            p.y = ay + (p.y - ay) * scale + dy;
            if p.half_width > 0.0 {
                p.half_width = (p.half_width * scale).clamp(0.1, 200_000.0);
            }
        }
        st.width = (st.width * scale).clamp(0.2, 200.0);
        let new_aabb = st.aabb();
        committed.push((resolved_idx, st.clone(), old_aabb, new_aabb));
    }
    let count = committed.len() as u32;
    let ids: Vec<String> = committed
        .iter()
        .map(|(_, st, _, _)| st.id.clone())
        .collect();
    for (resolved_idx, mut st, old_aabb, new_aabb) in committed {
        if let Some(b) = old_aabb {
            eng.tile_manager.invalidate_world_rect(page_idx as u32, b);
        }
        if let Some(b) = new_aabb {
            eng.tile_manager.invalidate_world_rect(page_idx as u32, b);
        }
        let (ver, nonce) = eng.record_stroke_op(&page_id_str, &mut st, ts_ms);
        if let Some(mem_idx) = resolved_idx {
            if let Some(mem) = eng.doc.pages[page_idx].strokes.get_mut(mem_idx) {
                mem.version = ver;
                mem.version_nonce = nonce;
            }
        }
    }
    if count > 0 {
        let did_scale = (scale - 1.0).abs() >= 1e-4;
        let did_move = dx.abs() >= 1e-4 || dy.abs() >= 1e-4;
        let entry = match (did_scale, did_move) {
            (true, true) => UndoEntry::Batch(vec![
                UndoEntry::Scale {
                    page_id: page_id_str.clone(),
                    ids: ids.clone(),
                    cx_bits: ax.to_bits(),
                    cy_bits: ay.to_bits(),
                    factor_bits: scale.to_bits(),
                },
                UndoEntry::Translate {
                    page_id: page_id_str,
                    ids,
                    dx_bits: dx.to_bits(),
                    dy_bits: dy.to_bits(),
                },
            ]),
            (true, false) => UndoEntry::Scale {
                page_id: page_id_str,
                ids,
                cx_bits: ax.to_bits(),
                cy_bits: ay.to_bits(),
                factor_bits: scale.to_bits(),
            },
            _ => UndoEntry::Translate {
                page_id: page_id_str,
                ids,
                dx_bits: dx.to_bits(),
                dy_bits: dy.to_bits(),
            },
        };
        eng.undo_stack.push(entry);
        eng.rebuild_spatial_index();
    }
    count
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_clear_selection(engine: *mut SFEngine) {
    if let Some(eng) = owned_mut(engine) {
        eng.clear_selection();
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_clear_page(engine: *mut SFEngine) -> u32 {
    let Some(eng) = owned_mut(engine) else {
        return 0;
    };
    eng.assert_owner_thread();
    let page_idx = eng.current_page_index;
    if page_idx >= eng.doc.pages.len() {
        return 0;
    }

    eng.reset_gesture();
    eng.clear_selection();
    eng.laser_trail.clear();
    eng.discard_input();
    eng.document_token = sf_scene::tile_manager::next_generation();
    eng.tile_manager.clear_page(page_idx as u32);
    if eng
        .pending_bake_key
        .is_some_and(|k| k.page_index == page_idx as u32)
    {
        eng.pending_bake_key = None;
    }
    eng.pending_bake_strokes
        .retain(|item| item.page_index != page_idx as u32);

    // Single O(N) pass to soft-delete all live strokes on the current page.
    let mut cleared = Vec::new();
    for st in &mut eng.doc.pages[page_idx].strokes {
        if !st.is_deleted {
            st.is_deleted = true;
            cleared.push(st.id.clone());
        }
    }
    if cleared.is_empty() {
        return 0;
    }

    let page_id_str = eng.doc.pages[page_idx].id.clone();
    let ts_ms = (eng.last_frame_ns / 1_000_000) as i64;
    let is_indexed = page_idx == eng.indexed_page_index;
    let count = cleared.len() as u32;

    // Single atomic undo group + spatial/tile invalidation + WAL tombstones.
    eng.undo_stack.begin_group();
    for id in cleared {
        if is_indexed {
            eng.live_stroke_count = eng.live_stroke_count.saturating_sub(1);
            if let Some(sid) = eng.stroke_id_to_spatial.remove(&id) {
                eng.spatial_index.remove(sid);
                eng.stroke_index_map.remove(&sid);
            }
        }
        eng.undo_stack.push(UndoEntry::EraseStroke {
            page_id: page_id_str.clone(),
            stroke_id: id.clone(),
        });
        eng.record_tombstone_op(&page_id_str, &id, ts_ms);
    }
    eng.undo_stack.finish_group();
    count
}

fn apply_translation_history(
    eng: &mut SFEngine,
    page_id: &str,
    ids: &[String],
    dx: f32,
    dy: f32,
) -> bool {
    let Some(idx) = eng.page_index_by_id(page_id) else {
        return false;
    };
    let ids: HashSet<&String> = ids.iter().collect();
    let mut changes = Vec::new();
    for (pos, st) in eng.doc.pages[idx].strokes.iter_mut().enumerate() {
        if !st.is_deleted && ids.contains(&st.id) {
            let old = st.aabb();
            for p in &mut st.points {
                p.x += dx;
                p.y += dy;
            }
            changes.push((pos, old, st.aabb(), st.clone()));
        }
    }
    for (pos, old, new, mut st) in changes {
        for b in [old, new].into_iter().flatten() {
            eng.tile_manager.invalidate_world_rect(idx as u32, b);
        }
        let (ver, nonce) = eng.record_stroke_op(page_id, &mut st, 0);
        if let Some(mem) = eng.doc.pages[idx].strokes.get_mut(pos) {
            mem.version = ver;
            mem.version_nonce = nonce;
        }
    }
    eng.rebuild_spatial_index();
    true
}

fn apply_scale_history(
    eng: &mut SFEngine,
    page_id: &str,
    ids: &[String],
    cx: f32,
    cy: f32,
    factor: f32,
) -> bool {
    let Some(idx) = eng.page_index_by_id(page_id) else {
        return false;
    };
    if !factor.is_finite() || factor <= 0.0 {
        return false;
    }
    let ids: HashSet<&String> = ids.iter().collect();
    let mut changes = Vec::new();
    for (pos, st) in eng.doc.pages[idx].strokes.iter_mut().enumerate() {
        if !st.is_deleted && ids.contains(&st.id) {
            let old = st.aabb();
            for p in &mut st.points {
                p.x = cx + (p.x - cx) * factor;
                p.y = cy + (p.y - cy) * factor;
                if p.half_width > 0.0 {
                    p.half_width = (p.half_width * factor).clamp(0.1, 200_000.0);
                }
            }
            st.width = (st.width * factor).clamp(0.2, 200.0);
            changes.push((pos, old, st.aabb(), st.clone()));
        }
    }
    for (pos, old, new, mut st) in changes {
        for b in [old, new].into_iter().flatten() {
            eng.tile_manager.invalidate_world_rect(idx as u32, b);
        }
        let (ver, nonce) = eng.record_stroke_op(page_id, &mut st, 0);
        if let Some(mem) = eng.doc.pages[idx].strokes.get_mut(pos) {
            mem.version = ver;
            mem.version_nonce = nonce;
        }
    }
    eng.rebuild_spatial_index();
    true
}

/// Subdivides a straight polygon edge with near-corner anchor points so Catmull-Rom
/// interpolation in baked tiles keeps snapped corners crisp without duplicate points.
fn subdivide_polygon_edge(out: &mut Vec<StrokePoint>, a: StrokePoint, b: StrokePoint) {
    if out.is_empty() {
        out.push(a);
    }
    let dx = b.x - a.x;
    let dy = b.y - a.y;
    let dist = dx.hypot(dy);
    if !dist.is_finite() || dist <= 1e-4 {
        return;
    }
    let n = ((dist / 16.0).ceil() as usize).clamp(4, 32);
    let eps = 0.02_f32.min(1.0 / (n as f32 * 2.0));
    let pressure = (a.pressure + b.pressure) * 0.5;
    let mut push_t = |t: f32| {
        out.push(StrokePoint::new(a.x + dx * t, a.y + dy * t, pressure, 0.0));
    };
    push_t(eps);
    for i in 1..n {
        push_t((i as f32) / (n as f32));
    }
    push_t(1.0 - eps);
    out.push(b);
}

/// Attempts Hold-to-Snap geometric recognition on the currently active freehand stroke.
/// Returns `0` if not recognized (active stroke preserved), `1` = line, `2` = rect, `3` = oval.
#[no_mangle]
pub unsafe extern "C" fn sf_engine_snap_active_stroke(
    engine: *mut SFEngine,
    timestamp_ns: u64,
) -> u8 {
    let Some(eng) = owned_mut(engine) else {
        return 0;
    };
    if !eng.active_in_flight {
        return 0;
    }
    if !matches!(
        eng.brush.tool,
        ToolType::Pen | ToolType::Pencil | ToolType::Highlighter
    ) {
        return 0;
    }
    let raw_pts: Vec<StrokePoint> = eng
        .active_stroke
        .real_points
        .iter()
        .map(|p| p.to_stroke_point())
        .collect();
    let Some(shape) = sf_ink::smart_shape::recognize_shape(&raw_pts) else {
        return 0;
    };
    let hw = sf_ink::nib::compute_half_width(
        eng.brush,
        0.5,
        core::f32::consts::FRAC_PI_2,
        1.0,
        0.0,
        1.0,
        0.0,
    )
    .max(0.6);
    let (mut snapped, code): (Vec<StrokePoint>, u8) = match shape {
        sf_ink::smart_shape::RecognizedShape::Line(a, b) => (
            sf_ink::geometry::synthesize_geometry(ToolType::Line, a.x, a.y, b.x, b.y, false),
            1,
        ),
        sf_ink::smart_shape::RecognizedShape::Rect(bounds) => (
            sf_ink::geometry::synthesize_geometry(
                ToolType::Rect,
                bounds[0],
                bounds[1],
                bounds[2],
                bounds[3],
                false,
            ),
            2,
        ),
        sf_ink::smart_shape::RecognizedShape::Oval(bounds) => (
            sf_ink::geometry::synthesize_geometry(
                ToolType::Oval,
                bounds[0],
                bounds[1],
                bounds[2],
                bounds[3],
                false,
            ),
            3,
        ),
        sf_ink::smart_shape::RecognizedShape::Triangle(verts) => {
            let mut pts = Vec::with_capacity(48);
            subdivide_polygon_edge(&mut pts, verts[0], verts[1]);
            subdivide_polygon_edge(&mut pts, verts[1], verts[2]);
            subdivide_polygon_edge(&mut pts, verts[2], verts[0]);
            (pts, 4)
        }
        sf_ink::smart_shape::RecognizedShape::Circle(bounds) => (
            sf_ink::geometry::synthesize_geometry(
                ToolType::Oval,
                bounds[0],
                bounds[1],
                bounds[2],
                bounds[3],
                false,
            ),
            5,
        ),
        sf_ink::smart_shape::RecognizedShape::Square(bounds) => (
            sf_ink::geometry::synthesize_geometry(
                ToolType::Rect,
                bounds[0],
                bounds[1],
                bounds[2],
                bounds[3],
                false,
            ),
            6,
        ),
    };
    for p in &mut snapped {
        p.half_width = hw;
    }
    if snapped.len() < 2 {
        return 0;
    }
    eng.active_stroke.clear();
    eng.active_in_flight = false;
    eng.filter.reset();
    eng.persist_new_stroke(snapped, timestamp_ns, true);
    code
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_undo_push_seq(engine: *const SFEngine) -> u64 {
    owned_ref(engine).map_or(0, |eng| eng.undo_stack.push_seq())
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_can_undo(engine: *const SFEngine) -> bool {
    owned_ref(engine).is_some_and(|eng| eng.undo_stack.can_undo())
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_can_redo(engine: *const SFEngine) -> bool {
    owned_ref(engine).is_some_and(|eng| eng.undo_stack.can_redo())
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_undo(engine: *mut SFEngine) -> bool {
    let Some(eng) = owned_mut(engine) else {
        return false;
    };
    eng.end_erase(true, 0);
    eng.assert_owner_thread();
    let Some(entry) = eng.undo_stack.pop_undo() else {
        return false;
    };
    apply_undo_entry(eng, entry)
}

fn apply_undo_entry(eng: &mut SFEngine, entry: UndoEntry) -> bool {
    match entry {
        UndoEntry::Batch(entries) => {
            let mut ok = true;
            for item in entries.into_iter().rev() {
                ok &= apply_undo_entry(eng, item);
            }
            ok
        }
        UndoEntry::Translate {
            page_id,
            ids,
            dx_bits,
            dy_bits,
        } => apply_translation_history(
            eng,
            &page_id,
            &ids,
            -f32::from_bits(dx_bits),
            -f32::from_bits(dy_bits),
        ),
        UndoEntry::Scale {
            page_id,
            ids,
            cx_bits,
            cy_bits,
            factor_bits,
        } => apply_scale_history(
            eng,
            &page_id,
            &ids,
            f32::from_bits(cx_bits),
            f32::from_bits(cy_bits),
            1.0 / f32::from_bits(factor_bits),
        ),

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
                let (version, nonce) = eng.record_stroke_op(&page_id, &mut stroke_copy, 0);
                let restored = &mut eng.doc.pages[page_idx].strokes[pos];
                restored.version = version;
                restored.version_nonce = nonce;
            }
            true
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_redo(engine: *mut SFEngine) -> bool {
    let Some(eng) = owned_mut(engine) else {
        return false;
    };
    eng.end_erase(true, 0);
    eng.assert_owner_thread();
    let Some(entry) = eng.undo_stack.pop_redo() else {
        return false;
    };
    apply_redo_entry(eng, entry)
}

fn apply_redo_entry(eng: &mut SFEngine, entry: UndoEntry) -> bool {
    match entry {
        UndoEntry::Batch(entries) => {
            let mut ok = true;
            for item in entries.into_iter() {
                ok &= apply_redo_entry(eng, item);
            }
            ok
        }
        UndoEntry::Translate {
            page_id,
            ids,
            dx_bits,
            dy_bits,
        } => apply_translation_history(
            eng,
            &page_id,
            &ids,
            f32::from_bits(dx_bits),
            f32::from_bits(dy_bits),
        ),
        UndoEntry::Scale {
            page_id,
            ids,
            cx_bits,
            cy_bits,
            factor_bits,
        } => apply_scale_history(
            eng,
            &page_id,
            &ids,
            f32::from_bits(cx_bits),
            f32::from_bits(cy_bits),
            f32::from_bits(factor_bits),
        ),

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
                let (version, nonce) = eng.record_stroke_op(&page_id, &mut stroke_copy, 0);
                let restored = &mut eng.doc.pages[page_idx].strokes[pos];
                restored.version = version;
                restored.version_nonce = nonce;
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
pub unsafe extern "C" fn sf_engine_invalidate_all_tiles(engine: *mut SFEngine) {
    if let Some(eng) = owned_mut(engine) {
        eng.document_token = sf_scene::tile_manager::next_generation();
        eng.tile_manager = SparseTileManager::new(eng.tile_manager.capacity());
        eng.pending_bake_key = None;
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_trim_outside_view(engine: *mut SFEngine) {
    if let Some(e) = owned_mut(engine) {
        e.tile_manager
            .trim_outside(e.current_page_index as u32, e.view_bounds);
        if e.pending_bake_key
            .is_some_and(|k| e.tile_manager.get(&k).is_none())
        {
            e.pending_bake_key = None;
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_contains_slot(engine: *const SFEngine, slot: u32) -> bool {
    owned_ref(engine).is_some_and(|e| e.tile_manager.contains_slot(slot))
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_trim_tile_pool(engine: *mut SFEngine, target_count: u32) -> u32 {
    match owned_mut(engine) {
        Some(eng) => eng.tile_manager.trim_to(target_count as usize).len() as u32,
        None => 0,
    }
}

// ============================================================================
// 120Hz Frame Step & Asynchronous Tile Bake Scheduling
// ============================================================================

fn prepare_view(eng: &mut SFEngine, req: SFFrameRequest, interactive: bool) -> (i32, bool) {
    // 3. True sparse static-ink tiles: only allocate & bake tiles containing ≥ 1 live stroke.
    let eff_scale = (req.camera_scale * req.content_scale).max(0.25);
    let target_lod = select_lod(eff_scale);
    let inv_s = if req.camera_scale > 0.001 {
        1.0 / req.camera_scale
    } else {
        1.0
    };
    let mut wx0 = (-req.camera_offset_x) * inv_s;
    let mut wy0 = (-req.camera_offset_y) * inv_s;
    let mut wx1 = wx0 + req.viewport_w * inv_s;
    let mut wy1 = wy0 + req.viewport_h * inv_s;
    if eng.doc.mode == CanvasMode::A4Paged {
        wx0 = wx0.max(0.0);
        wy0 = wy0.max(0.0);
        wx1 = wx1.min(A4_LOGICAL_WIDTH);
        wy1 = wy1.min(A4_LOGICAL_HEIGHT);
    }

    if interactive {
        eng.view_bounds = [wx0, wy0, wx1, wy1];
        eng.view_lod = target_lod;
    }
    eng.prepare_secondary_index(req.page_index as usize);
    let mut waiting = false;
    let mut required_slots = 0;
    if wx1 >= wx0 && wy1 >= wy0 {
        let mut visible = std::mem::take(eng.visible_tiles_scratch.get_mut());
        eng.tile_manager.fill_visible_tiles(
            req.page_index,
            LAYER_STATIC_INK,
            [wx0, wy0, wx1, wy1],
            target_lod,
            &mut visible,
        );
        // Empty enumeration for a non-empty view means the coordinate/budget guard
        // rejected the request. An export must not report that as a blank page.
        if !interactive && visible.is_empty() {
            waiting = true;
        }
        for &key in &visible {
            let origin = key.world_origin();
            let extent = TileKey::world_extent(key.lod_level);
            let index = if req.page_index as usize == eng.indexed_page_index {
                &eng.spatial_index
            } else {
                &eng.secondary_index
            };
            let has_ink =
                index.intersects([origin[0], origin[1], origin[0] + extent, origin[1] + extent]);
            if !has_ink {
                // Only re-bake an empty tile if it previously held stale ink.
                if let Some(slot) = eng.tile_manager.get(&key) {
                    waiting |= slot.in_flight || slot.needs_bake();
                    if slot.needs_bake() {
                        eng.tile_manager.enqueue_dirty(key);
                    }
                }
                continue;
            }
            required_slots += 1;
            let slot = eng.tile_manager.acquire_slot(key);
            waiting |= slot.in_flight || slot.needs_bake();
            if slot.needs_bake() {
                eng.tile_manager.enqueue_dirty(key);
            }
        }
        *eng.visible_tiles_scratch.get_mut() = visible;
    }
    if eng.pending_bake_key.is_none() {
        eng.pending_bake_key = eng.tile_manager.pop_dirty();
    }

    (
        target_lod,
        waiting || required_slots > eng.tile_manager.capacity(),
    )
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_document_token(engine: *const SFEngine) -> u64 {
    owned_ref(engine).map_or(0, |eng| eng.document_token)
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_prepare_view(
    engine: *mut SFEngine,
    req: SFFrameRequest,
) -> SFFrameOutput {
    let Some(eng) = owned_mut(engine) else {
        return SFFrameOutput::default();
    };
    if req.page_index as usize >= eng.doc.pages.len() {
        return SFFrameOutput {
            has_pending_bake: 1,
            ..Default::default()
        };
    }
    let (target_lod, waiting) = prepare_view(eng, req, false);
    SFFrameOutput {
        target_lod,
        has_pending_bake: waiting.into(),
        ..Default::default()
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_project_frame(
    engine: *mut SFEngine,
    req: SFFrameRequest,
) -> SFFrameOutput {
    render_frame(engine, req, false)
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_step_frame(
    engine: *mut SFEngine,
    req: SFFrameRequest,
) -> SFFrameOutput {
    render_frame(engine, req, true)
}

unsafe fn drain_input(eng: &mut SFEngine) {
    // 1. Drain all samples from the lock-free SPSC ring buffer.
    eng.drain_scratch.clear();
    // SAFETY: display updates and explicit transitions share the owner thread.
    eng.input_ring.drain_into_spsc(&mut eng.drain_scratch, 512);
    let samples = core::mem::take(&mut eng.drain_scratch);
    let tool = eng.brush.tool;
    // 3-stage wet-ink filter isolation: predicted samples only ever run on a value-copied
    // `pred_filter` so `eng.filter` and `real_points` remain bit-exact unaffected.
    let mut pred_filter: Option<OneEuroFilter2D> = None;
    for s in &samples {
        if s.flags & SAMPLE_FLAG_ESTIMATED_PATCH != 0 {
            if tool.is_handwriting() {
                eng.active_stroke.apply_estimated_patch(*s);
            }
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

        if tool == ToolType::Laser {
            if !is_pred && matches!(s.phase, SAMPLE_PHASE_BEGAN | SAMPLE_PHASE_MOVED) {
                eng.push_laser_point((s.timestamp_ns, s.x, s.y));
            }
            continue;
        }

        if tool == ToolType::Eraser {
            if !is_pred {
                match s.phase {
                    SAMPLE_PHASE_BEGAN => {
                        eng.end_erase(true, 0);
                        if eng.brush.eraser_mode == EraserMode::Precision {
                            eng.precision = Some(PrecisionEraserSession {
                                base: eng.current_page_mut().strokes.len(),
                                ..Default::default()
                            });
                        } else {
                            eng.undo_stack.begin_group()
                        }
                        eng.apply_eraser_at(s.x, s.y, s.timestamp_ns);
                    }
                    SAMPLE_PHASE_MOVED | SAMPLE_PHASE_ENDED if eng.eraser_pos.is_some() => {
                        if eng.eraser_pos != Some((s.x, s.y)) {
                            eng.apply_eraser_at(s.x, s.y, s.timestamp_ns)
                        }
                        if s.phase == SAMPLE_PHASE_ENDED {
                            eng.end_erase(false, (s.timestamp_ns / 1_000_000) as i64)
                        }
                    }
                    SAMPLE_PHASE_CANCELLED => eng.end_erase(true, 0),
                    _ => {}
                }
            }
            continue;
        }

        if tool == ToolType::Lasso {
            if !is_pred {
                match s.phase {
                    SAMPLE_PHASE_BEGAN => {
                        eng.lasso_polygon.clear();
                        if eng.lasso_mode == 1 {
                            eng.lasso_rect_origin = Some((s.x, s.y));
                            eng.lasso_polygon.resize(5, (s.x, s.y));
                        } else {
                            eng.lasso_rect_origin = None;
                            eng.push_lasso_point((s.x, s.y));
                        }
                    }
                    SAMPLE_PHASE_MOVED | SAMPLE_PHASE_ENDED => {
                        if eng.lasso_mode == 1 {
                            if let Some((ox, oy)) = eng.lasso_rect_origin {
                                eng.lasso_polygon.clear();
                                eng.lasso_polygon.extend([
                                    (ox, oy),
                                    (s.x, oy),
                                    (s.x, s.y),
                                    (ox, s.y),
                                    (ox, oy),
                                ]);
                            }
                        } else if let Some(last) = eng.lasso_polygon.last() {
                            if (s.x - last.0).hypot(s.y - last.1) >= 4.0 {
                                eng.push_lasso_point((s.x, s.y));
                            }
                        } else {
                            eng.push_lasso_point((s.x, s.y));
                        }
                        if s.phase != SAMPLE_PHASE_ENDED {
                            continue;
                        }
                        eng.selected_stroke_ids.clear();
                        if let Some(poly_aabb) = polygon_aabb(&eng.lasso_polygon) {
                            eng.spatial_index.query_with_scratch(
                                poly_aabb,
                                &mut eng.hit_scratch,
                                &mut eng.query_seen_scratch,
                            );
                            let page_idx = eng.current_page_index;
                            for &sid in &eng.hit_scratch {
                                if let Some(&pos) = eng.stroke_index_map.get(&sid) {
                                    if let Some(st) = eng.doc.pages[page_idx].strokes.get(pos) {
                                        if st.is_deleted {
                                            continue;
                                        }
                                        let matched = if eng.lasso_mode == 1 {
                                            st.aabb().is_some_and(|a| {
                                                a[0] <= poly_aabb[2]
                                                    && a[2] >= poly_aabb[0]
                                                    && a[1] <= poly_aabb[3]
                                                    && a[3] >= poly_aabb[1]
                                            })
                                        } else {
                                            stroke_selected_by_lasso(st, &eng.lasso_polygon)
                                        };
                                        if matched {
                                            eng.selected_stroke_ids.insert(st.id.clone());
                                        }
                                    }
                                }
                            }
                        }
                        eng.lasso_polygon.clear();
                        eng.lasso_rect_origin = None;
                    }
                    SAMPLE_PHASE_CANCELLED => {
                        eng.lasso_polygon.clear();
                        eng.lasso_rect_origin = None;
                    }
                    _ => {}
                }
            }
            continue;
        }

        if tool.is_geometry() {
            if is_pred {
                continue;
            }
            match s.phase {
                SAMPLE_PHASE_BEGAN => {
                    let ap = ActivePoint::from_sample(*s);
                    eng.drag_start = Some(ap);
                    eng.drag_current = Some(ap);
                    eng.active_in_flight = true;
                }
                SAMPLE_PHASE_MOVED => {
                    if eng.drag_start.is_some() {
                        eng.drag_current = Some(ActivePoint::from_sample(*s));
                    }
                }
                SAMPLE_PHASE_ENDED => {
                    if let (Some(a), Some(b)) =
                        (eng.drag_start.take(), Some(ActivePoint::from_sample(*s)))
                    {
                        eng.drag_current = None;
                        eng.active_in_flight = false;
                        let pts = geometry_paths(tool, a.x, a.y, b.x, b.y, eng.brush.double_arrow);
                        if tool == ToolType::Axes {
                            eng.undo_stack.begin_group();
                        }
                        for path in pts {
                            eng.persist_new_stroke(path, s.timestamp_ns, true);
                        }
                        if tool == ToolType::Axes {
                            eng.undo_stack.finish_group();
                        }
                    }
                }
                SAMPLE_PHASE_CANCELLED => {
                    eng.drag_start = None;
                    eng.drag_current = None;
                    eng.active_in_flight = false;
                }
                _ => {}
            }
            continue;
        }

        if tool == ToolType::Pointer {
            if s.phase == SAMPLE_PHASE_BEGAN {
                eng.selected_stroke_ids.clear();
                if let Some(page) = eng.doc.pages.get(eng.current_page_index) {
                    eng.spatial_index.query_with_scratch(
                        [s.x - 8., s.y - 8., s.x + 8., s.y + 8.],
                        &mut eng.hit_scratch,
                        &mut eng.query_seen_scratch,
                    );
                    if let Some(st) = eng
                        .hit_scratch
                        .iter()
                        .filter_map(|id| eng.stroke_index_map.get(id))
                        .filter(|&&pos| stroke_hits_circle(&page.strokes[pos], s.x, s.y, 8.))
                        .max()
                        .map(|&pos| &page.strokes[pos])
                    {
                        eng.selected_stroke_ids.insert(st.id.clone());
                    }
                }
            }
            continue;
        }

        if !tool.is_handwriting() {
            continue;
        }

        match s.phase {
            SAMPLE_PHASE_BEGAN => {
                if is_pred {
                    continue;
                }
                pred_filter = None;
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
                    let pf = pred_filter.get_or_insert(eng.filter);
                    let (fx, fy) = pf.filter(s.x, s.y, s.timestamp_ns);
                    let mut filtered_pred = *s;
                    filtered_pred.x = fx;
                    filtered_pred.y = fy;
                    eng.active_stroke.push_predicted(filtered_pred);
                } else {
                    pred_filter = None;
                    let (fx, fy) = eng.filter.filter(s.x, s.y, s.timestamp_ns);
                    let mut filtered = *s;
                    filtered.x = fx;
                    filtered.y = fy;
                    eng.active_stroke.push_real(filtered);
                }
            }
            SAMPLE_PHASE_ENDED => {
                if is_pred {
                    continue;
                }
                pred_filter = None;
                if eng.active_in_flight {
                    let (fx, fy) = eng.filter.filter(s.x, s.y, s.timestamp_ns);
                    let mut filtered = *s;
                    filtered.x = fx;
                    filtered.y = fy;
                    eng.active_stroke.push_real(filtered);
                    eng.commit_active_stroke(s.timestamp_ns);
                }
            }
            SAMPLE_PHASE_CANCELLED => {
                if is_pred {
                    continue;
                }
                pred_filter = None;
                eng.active_stroke.clear();
                eng.active_in_flight = false;
                eng.filter.reset();
            }
            _ => {}
        }
    }
    if let Some(rect) = eng.erase_dirty.take() {
        eng.tile_manager
            .invalidate_world_rect(eng.current_page_index as u32, rect)
    }
    eng.drain_scratch = samples;
}

/// Finish queued input under its original page and brush before a UIKit transition.
#[no_mangle]
pub unsafe extern "C" fn sf_engine_flush_input(engine: *mut SFEngine) {
    if let Some(eng) = owned_mut(engine) {
        while !eng.input_ring.is_empty() {
            drain_input(eng);
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_activate_page(engine: *mut SFEngine, page: u32) {
    sf_engine_flush_input(engine);
    let Some(eng) = owned_mut(engine) else { return };
    let index = page as usize;
    if index >= eng.doc.pages.len() || eng.current_page_index == index {
        return;
    }
    eng.switch_page(index);
}

unsafe fn render_frame(
    engine: *mut SFEngine,
    mut req: SFFrameRequest,
    interactive: bool,
) -> SFFrameOutput {
    let Some(eng) = owned_mut(engine) else {
        return SFFrameOutput::default();
    };
    eng.assert_owner_thread();
    if interactive {
        eng.tile_manager.begin_frame();
        eng.last_frame_ns = req.timestamp_ns;
        let requested_page = (req.page_index as usize).min(eng.doc.pages.len().saturating_sub(1));
        req.page_index = requested_page as u32;
        if eng.current_page_index != requested_page {
            while !eng.input_ring.is_empty() {
                drain_input(eng);
            }
            eng.switch_page(requested_page);
        } else if eng.indexed_page_index != requested_page {
            eng.switch_page(requested_page);
        }

        // Prune laser points older than 1.2s.
        let laser_cutoff = req.timestamp_ns.saturating_sub(1_200_000_000);
        eng.laser_trail.retain(|(t, _, _)| *t >= laser_cutoff);
        drain_input(eng);
    } else if req.page_index as usize != eng.current_page_index {
        return SFFrameOutput::default();
    }

    // 2. Zero-copy write Layer A: pending-bake strokes + previews + active stroke + laser trail.
    if interactive {
        eng.pending_bake_strokes
            .retain(|s| eng.stroke_id_to_spatial.contains_key(&s.stroke_id));
    }
    let target_lod = if interactive {
        prepare_view(eng, req, true).0
    } else {
        eng.view_lod
    };
    let view = eng.view_bounds;
    let mut pending_refs = Vec::new();
    let mut preview_transformed: Vec<InkStroke> = Vec::new();
    if let Some(ref preview) = eng.selection_preview {
        if preview.page_index == eng.current_page_index {
            let s = preview.scale.clamp(0.1, 10.0);
            let ax = preview.anchor_x;
            let ay = preview.anchor_y;
            for (_, orig) in &preview.originals {
                let mut copy = orig.clone();
                for p in &mut copy.points {
                    p.x = ax + (p.x - ax) * s + preview.dx;
                    p.y = ay + (p.y - ay) * s + preview.dy;
                    if p.half_width > 0.0 {
                        p.half_width = (p.half_width * s).clamp(0.1, 200_000.0);
                    }
                }
                copy.width = (copy.width * s).clamp(0.2, 200.0);
                preview_transformed.push(copy);
            }
        }
    }
    for st in &preview_transformed {
        pending_refs.push(st);
    }

    let geo_preview_pts = match (eng.drag_start, eng.drag_current) {
        (Some(a), Some(b)) if eng.brush.tool.is_geometry() => {
            geometry_paths(eng.brush.tool, a.x, a.y, b.x, b.y, eng.brush.double_arrow)
        }
        _ => [Vec::new(), Vec::new()],
    };
    let lasso_preview_pts: Vec<StrokePoint> = eng
        .lasso_polygon
        .iter()
        .map(|&(x, y)| StrokePoint::new(x, y, 0.5, 1.0))
        .collect();
    let laser_pts: Vec<StrokePoint> = eng
        .laser_trail
        .iter()
        .map(|&(_, x, y)| StrokePoint::new(x, y, 0.9, 1.0))
        .collect();

    let mut extras: Vec<PolylineRibbon<'_>> = Vec::new();
    for path in geo_preview_pts.iter().filter(|path| !path.is_empty()) {
        let mut c = argb_to_rgba_f32(eng.brush.color_argb);
        c[3] *= eng.brush.alpha.clamp(0.0, 1.0);
        extras.push(PolylineRibbon {
            points: path,
            color: c,
            width: eng.brush.base_width,
            hardness: 1.0,
            flags: STYLE_FLAG_ROUND_CAP
                | if eng.brush.dashed {
                    STYLE_FLAG_DASHED
                } else {
                    0
                },
        });
    }
    if lasso_preview_pts.len() >= 2 {
        extras.push(PolylineRibbon {
            points: &lasso_preview_pts,
            color: [0.15, 0.45, 0.98, 0.75],
            width: 2.5,
            hardness: 0.95,
            flags: STYLE_FLAG_ROUND_CAP,
        });
    }
    if laser_pts.len() >= 2 {
        extras.push(PolylineRibbon {
            points: &laser_pts,
            color: [1.0, 0.16, 0.22, 0.90],
            width: 8.0,
            hardness: 0.45,
            flags: STYLE_FLAG_ROUND_CAP,
        });
    }

    let active_opt = if eng.active_in_flight && eng.brush.tool.is_handwriting() {
        Some((&eng.active_stroke, eng.brush))
    } else {
        None
    };

    // Keep the pen tip in its own range. Draw committed ribbons only where the
    // sampled texture (including a coarser parent) predates the stroke.
    eng.live_draws.clear();
    let dst = eng.shared.live_vertex_ptr;
    let cap = eng.shared.live_vertex_cap as usize;
    let mut written = 0;
    let feel = eng.active_feel();
    if !dst.is_null() {
        let foreground =
            write_multi_stroke_ribbon_with_feel(&pending_refs, active_opt, feel, &extras, dst, cap);
        written = foreground;
        if let Some(page) = eng.doc.pages.get(eng.current_page_index) {
            for item in &eng.pending_bake_strokes {
                if written + 4 > cap || item.page_index != req.page_index {
                    continue;
                }
                let Some(st) = eng
                    .stroke_id_to_spatial
                    .get(&item.stroke_id)
                    .and_then(|id| eng.stroke_index_map.get(id))
                    .and_then(|&pos| page.strokes.get(pos))
                else {
                    continue;
                };
                let clipped = [
                    item.aabb[0].max(view[0]),
                    item.aabb[1].max(view[1]),
                    item.aabb[2].min(view[2]),
                    item.aabb[3].min(view[3]),
                ];
                eng.tile_manager.fill_visible_tiles(
                    req.page_index,
                    LAYER_STATIC_INK,
                    clipped,
                    target_lod,
                    &mut eng.clip_keys,
                );
                let total = eng.clip_keys.len();
                eng.clip_keys.retain(|key| {
                    eng.tile_manager
                        .resolve_with_fallback(*key)
                        .is_none_or(|(_, slot)| slot.ready_generation < item.inserted)
                });
                if eng.clip_keys.is_empty() {
                    continue;
                }
                let n = write_multi_stroke_ribbon_with_feel(
                    &[st],
                    None,
                    feel,
                    &[],
                    dst.add(written),
                    cap - written,
                );
                let draw = GpuTileDescriptor {
                    segment_offset: written as u32,
                    segment_count: n as u32,
                    ..Default::default()
                };
                if total == eng.clip_keys.len() {
                    eng.live_draws.push(draw);
                } else {
                    for key in &eng.clip_keys {
                        eng.live_draws.push(GpuTileDescriptor {
                            world_origin: key.world_origin(),
                            world_extent: TileKey::world_extent(target_lod),
                            ..draw
                        });
                    }
                }
                written += n;
            }
        }
        if foreground > 0 {
            eng.live_draws.push(GpuTileDescriptor {
                segment_count: foreground as u32,
                ..Default::default()
            });
        }
    }
    let live_vertex_count = written as u32;

    // P1 fix: O(1) cached live stroke count instead of scanning 100k strokes at 120Hz.
    let stroke_count = eng.live_stroke_count;
    let keep_laser = !eng.laser_trail.is_empty();
    let keep_input = !eng.input_ring.is_empty();
    let keep_preview = eng.selection_preview.is_some();
    let has_pending_bake = eng.pending_bake_key.is_some() || eng.tile_manager.has_dirty();

    SFFrameOutput {
        live_vertex_count,
        active_stroke_in_flight: u8::from(
            eng.active_in_flight
                || keep_laser
                || !eng.lasso_polygon.is_empty()
                || keep_input
                || !eng.live_draws.is_empty()
                || keep_preview,
        ),
        hover_visible: u8::from(eng.hover_visible),
        has_pending_bake: u8::from(has_pending_bake),
        eraser_active: u8::from(eng.eraser_pos.is_some()),
        hover_x: eng.eraser_pos.map_or(eng.hover_x, |p| p.0),
        hover_y: eng.eraser_pos.map_or(eng.hover_y, |p| p.1),
        hover_altitude: eng.hover_altitude,
        target_lod,
        total_strokes: stroke_count,
        lamport_clock: eng.lamport.current_clock(),
    }
}

/// Borrowed only until the next frame step or engine destruction.
#[no_mangle]
pub unsafe extern "C" fn sf_engine_live_draws(
    engine: *const SFEngine,
    count: *mut u32,
) -> *const GpuTileDescriptor {
    if count.is_null() || !count.is_aligned() {
        return ptr::null();
    }
    *count = 0;
    let Some(eng) = owned_ref(engine) else {
        return ptr::null();
    };
    *count = eng.live_draws.len() as u32;
    eng.live_draws.as_ptr()
}

/// Encodes the next dirty 512×512 tile directly into the shared Compute MTLBuffers.
#[no_mangle]
pub unsafe extern "C" fn sf_engine_prepare_next_bake(engine: *mut SFEngine) -> SFBakeBatchOutput {
    let Some(eng) = owned_mut(engine) else {
        return SFBakeBatchOutput::default();
    };
    if let Some(pending) = eng.pending_bake_key {
        if eng.doc.pages.get(pending.page_index as usize).is_none() {
            return SFBakeBatchOutput::default();
        }
    }
    let key = match eng
        .pending_bake_key
        .take()
        .or_else(|| eng.tile_manager.pop_dirty())
    {
        Some(k) => k,
        None => return SFBakeBatchOutput::default(),
    };
    eng.prepare_secondary_index(key.page_index as usize);
    let Some(page) = eng.doc.pages.get(key.page_index as usize) else {
        return SFBakeBatchOutput::default();
    };
    let slot = eng.tile_manager.acquire_slot(key);
    eng.tile_manager.begin_bake(key);
    let origin = key.world_origin();
    let extent = TileKey::world_extent(key.lod_level);
    let bounds = [origin[0], origin[1], origin[0] + extent, origin[1] + extent];
    let excluded_preview_ids = eng
        .selection_preview
        .as_ref()
        .filter(|p| p.page_index == key.page_index as usize)
        .map(|p| &p.ids);
    let primary = key.page_index as usize == eng.indexed_page_index;
    let index = if primary {
        &eng.spatial_index
    } else {
        &eng.secondary_index
    };
    index.query_with_scratch(
        bounds,
        &mut eng.bake_query_hits,
        &mut eng.query_seen_scratch,
    );
    eng.bake_index_scratch.clear();
    for &sid in &eng.bake_query_hits {
        if primary {
            if let Some(&pos) = eng.stroke_index_map.get(&sid) {
                eng.bake_index_scratch.push(pos);
            }
        } else {
            eng.bake_index_scratch.push(sid as usize);
        }
    }
    eng.bake_index_scratch.sort_unstable();
    eng.bake_index_scratch.dedup();
    let strokes: Vec<&InkStroke> = eng
        .bake_index_scratch
        .iter()
        .filter_map(|&pos| {
            page.strokes.get(pos).filter(|st| {
                !st.is_deleted && excluded_preview_ids.is_none_or(|ids| !ids.contains(&st.id))
            })
        })
        .collect();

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
    let truncated = scene
        .truncated_cubics
        .saturating_add(scene.cubics.len().saturating_sub(cubic_count));
    // Reserve this exact key for a synchronous retry with larger shared storage.
    if truncated > 0 {
        eng.pending_bake_key = Some(key);
    }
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
        truncated_cubics: truncated.min(u32::MAX as usize) as u32,
        has_work: 1,
        _pad: [0; 3],
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_has_pending_bake(engine: *const SFEngine) -> bool {
    match owned_ref(engine) {
        Some(eng) => eng.pending_bake_key.is_some() || eng.tile_manager.has_dirty(),
        None => false,
    }
}

/// Returns the current generation counter for a tile slot (0 if absent/evicted),
/// optionally writing its current physical `slot_index` into `out_slot_index`.
#[no_mangle]
pub unsafe extern "C" fn sf_engine_tile_generation(
    engine: *const SFEngine,
    page_index: u32,
    layer_kind: u32,
    lod_level: i32,
    tile_x: i32,
    tile_y: i32,
    out_slot_index: *mut u32,
) -> u64 {
    let Some(eng) = owned_ref(engine) else {
        return 0;
    };
    let key = TileKey {
        page_index,
        layer_kind,
        lod_level,
        tile_x,
        tile_y,
    };
    match eng.tile_manager.tile_generation_and_slot(key) {
        Some((generation, slot_index)) => {
            if !out_slot_index.is_null() && out_slot_index.is_aligned() {
                *out_slot_index = slot_index;
            }
            generation
        }
        None => 0,
    }
}

/// Re-enqueues a tile for baking after a transient GPU texture allocation failure (B4 fix).
#[no_mangle]
pub unsafe extern "C" fn sf_engine_requeue_bake(
    engine: *mut SFEngine,
    page_index: u32,
    lod: i32,
    tile_x: i32,
    tile_y: i32,
) {
    let Some(eng) = owned_mut(engine) else {
        return;
    };
    if eng.doc.pages.get(page_index as usize).is_none()
        || !(sf_scene::tile_manager::MIN_LOD..=sf_scene::tile_manager::MAX_LOD).contains(&lod)
    {
        return;
    }
    let key = TileKey {
        page_index,
        layer_kind: LAYER_STATIC_INK,
        lod_level: lod,
        tile_x,
        tile_y,
    };
    if eng.pending_bake_key == Some(key) {
        eng.pending_bake_key = None;
    }
    eng.tile_manager.enqueue_dirty(key);
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_commit_tile_partial(
    engine: *mut SFEngine,
    page_index: u32,
    lod_level: i32,
    tile_x: i32,
    tile_y: i32,
    index: u32,
    version: u64,
) -> bool {
    let key = TileKey {
        page_index,
        layer_kind: LAYER_STATIC_INK,
        lod_level,
        tile_x,
        tile_y,
    };
    owned_mut(engine).is_some_and(|eng| {
        eng.tile_manager
            .advance_tile_ready_generation(key, index, version)
    })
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
    if let Some(eng) = owned_mut(engine) {
        let key = TileKey {
            page_index,
            layer_kind,
            lod_level,
            tile_x,
            tile_y,
        };
        eng.tile_manager.mark_ready(key);
        // Clear pending-bake Layer A strokes ONLY once EVERY overlapping tile at `lod_level`
        // has baked content and is no longer dirty (zero multi-tile blink).
        if !eng.pending_bake_strokes.is_empty() {
            if eng.view_lod != lod_level || page_index as usize != eng.current_page_index {
                return;
            }
            let view = eng.view_bounds;
            eng.pending_bake_strokes.retain(|item| {
                if item.page_index != page_index {
                    return true;
                }
                if !eng.stroke_id_to_spatial.contains_key(&item.stroke_id) {
                    return false;
                }
                let clipped = [
                    item.aabb[0].max(view[0]),
                    item.aabb[1].max(view[1]),
                    item.aabb[2].min(view[2]),
                    item.aabb[3].min(view[3]),
                ];
                eng.tile_manager.fill_visible_tiles(
                    page_index,
                    LAYER_STATIC_INK,
                    clipped,
                    lod_level,
                    &mut eng.clip_keys,
                );
                if eng.clip_keys.is_empty() {
                    return false;
                }
                let all_ready = eng.clip_keys.iter().all(|tk| {
                    eng.tile_manager
                        .get(tk)
                        .is_some_and(|s| s.has_baked_content && !s.dirty)
                });
                !all_ready
            });
        }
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
    let Some(eng) = owned_ref(engine) else {
        return 0;
    };
    if out_tiles.is_null()
        || !out_tiles.is_aligned()
        || out_cap == 0
        || !(-1..=4).contains(&target_lod)
    {
        return 0;
    }
    let mut keys = eng.visible_tiles_scratch.borrow_mut();
    eng.tile_manager.fill_visible_tiles(
        page_index,
        layer_kind,
        [min_x, min_y, max_x, max_y],
        target_lod,
        &mut keys,
    );
    let mut count = 0u32;
    for &k in keys.iter() {
        if count >= out_cap {
            break;
        }
        if let Some((rk, slot)) = eng.tile_manager.resolve_with_fallback(k) {
            // Encode child coordinates within the fallback parent, preserving the C layout.
            let factor = 1i32
                .checked_shl((k.lod_level - rk.lod_level) as u32)
                .unwrap_or(1);
            *out_tiles.add(count as usize) = GpuTileDescriptor {
                world_origin: k.world_origin(),
                world_extent: TileKey::world_extent(k.lod_level),
                lod_scale: TileKey::lod_scale(rk.lod_level),
                slot_index: slot.slot_index,
                layer_kind: rk.layer_kind,
                segment_offset: (k.tile_y.rem_euclid(factor) * factor + k.tile_x.rem_euclid(factor))
                    as u32,
                segment_count: factor as u32,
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
        owned_mut(engine),
        cstr_to_str(path),
        cstr_to_str(notebook_id_utf8),
    ) else {
        return false;
    };
    eng.end_erase(true, 0);
    let wal_path = Path::new(path_str);
    let nb_bytes = string_id_to_bytes16(nb_str);

    if let Some(w) = &eng.wal_writer {
        if w.flush().is_err() {
            return false;
        }
    }
    if let Some(parent) = wal_path.parent() {
        if !parent.as_os_str().is_empty() && std::fs::create_dir_all(parent).is_err() {
            return false;
        }
    }
    let reopening_same_path = eng
        .wal_path
        .as_deref()
        .is_some_and(|cur| PathLease::same_target(cur, wal_path));
    // Hold the writer lease through backup restoration, replay, stale file
    // cleanup and open. A failed second open must not touch the owner's files.
    let mut held_lease = if reopening_same_path && eng.wal_writer.is_some() {
        None
    } else {
        let Ok(lease) = PathLease::acquire(wal_path) else {
            return false;
        };
        Some(lease)
    };
    let mut backup = wal_path.as_os_str().to_os_string();
    backup.push(".precompact-backup");
    if !wal_path.exists()
        && Path::new(&backup).exists()
        && std::fs::copy(&backup, wal_path).is_err()
    {
        return false;
    }
    let cfg = SFEngineConfig {
        device_id: eng.lamport.device_id().0,
        tile_pool_capacity: eng.tile_manager.capacity(),
        max_live_vertices: 0,
        max_compute_cubics: 0,
        max_compute_styles: 0,
    };
    let mut fresh = SFEngine::new(cfg);
    fresh.doc.id = nb_str.to_owned();

    let stream_meta =
        if wal_path.exists() && wal_path.metadata().map(|m| m.len() > 0).unwrap_or(true) {
            let mut provisional = sf_wal::merge::CrdtWalState::new();
            match replay_wal_streaming(wal_path, false, |rec| {
                provisional.apply(rec);
                Ok(())
            }) {
                Ok(r) if r.header.notebook_id == nb_bytes && r.corrupted_offset.is_none() => {
                    if held_lease.is_none() {
                        if let Some(job) = eng.compaction.take() {
                            let _ = job.join();
                        }
                        held_lease = eng.wal_writer.take().and_then(|w| w.close_keep_lease());
                    }
                    fresh.crdt_state = provisional;
                    Some(r)
                }
                Ok(r)
                    if r.header.notebook_id == nb_bytes
                        && matches!(
                            r.corrupted_reason.as_deref(),
                            Some("truncated trailing frame" | "incomplete trailing header bytes")
                        ) =>
                {
                    if held_lease.is_none() {
                        if let Some(job) = eng.compaction.take() {
                            let _ = job.join();
                        }
                        held_lease = eng.wal_writer.take().and_then(|w| w.close_keep_lease());
                    }
                    let mut repaired_state = sf_wal::merge::CrdtWalState::new();
                    let repair_res = if let Some(ref lease) = held_lease {
                        replay_wal_streaming_with_lease(wal_path, lease, |rec| {
                            repaired_state.apply(rec);
                            Ok(())
                        })
                    } else {
                        replay_wal_streaming(wal_path, true, |rec| {
                            repaired_state.apply(rec);
                            Ok(())
                        })
                    };
                    match repair_res {
                        Ok(repaired) => {
                            fresh.crdt_state = repaired_state;
                            Some(repaired)
                        }
                        Err(_) => return false,
                    }
                }
                _ => return false,
            }
        } else {
            if held_lease.is_none() {
                if let Some(job) = eng.compaction.take() {
                    let _ = job.join();
                }
                held_lease = eng.wal_writer.take().and_then(|w| w.close_keep_lease());
            }
            None
        };
    // Reap only old, numeric worker files, never another live writer's current job.
    if let (Some(parent), Some(name)) = (
        wal_path.parent(),
        wal_path.file_name().and_then(|s| s.to_str()),
    ) {
        let prefix = format!("{name}.compact-");
        if let Ok(entries) = std::fs::read_dir(parent) {
            for entry in entries.flatten() {
                let file = entry.file_name();
                let Some((pid, job)) = file
                    .to_str()
                    .and_then(|s| s.strip_prefix(&prefix))
                    .and_then(|s| s.split_once('-'))
                else {
                    continue;
                };
                if pid.parse::<u32>().is_ok()
                    && job.parse::<u64>().is_ok()
                    && entry.metadata().is_ok_and(|m| {
                        m.is_file()
                            && m.modified()
                                .ok()
                                .and_then(|t| t.elapsed().ok())
                                .is_some_and(|age| age.as_secs() > 86400)
                    })
                {
                    let _ = std::fs::remove_file(entry.path());
                }
            }
        }
    }
    // Primary WAL is verified (or absent/empty); clean up any interrupted compaction temp file.
    let mut compact_tmp = wal_path.as_os_str().to_os_string();
    compact_tmp.push(".compact-tmp");
    if Path::new(&compact_tmp).exists() {
        if let Err(e) = std::fs::remove_file(&compact_tmp) {
            eprintln!(
                "sf_wal_open: failed to remove stale compact tmp {:?}: {e}",
                compact_tmp
            );
        }
    }
    let hdr = WalFileHeader {
        notebook_id: nb_bytes,
        created_at_ms: 0,
        base_clock: 0,
        flags: 0,
    };
    let open_res = match held_lease {
        Some(lease) => AsyncWalWriter::open_with_lease(wal_path, hdr, lease),
        None => AsyncWalWriter::open(wal_path, hdr),
    };
    let writer = match open_res {
        Ok(w) => w,
        Err(_) => return false,
    };
    if let Some(job) = eng.compaction.take() {
        let _ = job.join();
    }
    if let Some(meta) = stream_meta {
        fresh.lamport.observe(meta.max_clock);
        fresh.rebuild_pages_from_crdt();
    }
    fresh.wal_writer = Some(writer);
    fresh.wal_path = Some(wal_path.to_path_buf());
    *eng = fresh;
    true
}

#[no_mangle]
pub unsafe extern "C" fn sf_wal_flush_interactive(engine: *mut SFEngine) -> bool {
    flush_wal(engine, true)
}

#[no_mangle]
pub unsafe extern "C" fn sf_wal_flush(engine: *mut SFEngine) -> bool {
    flush_wal(engine, false)
}

unsafe fn flush_wal(engine: *mut SFEngine, background: bool) -> bool {
    let Some(eng) = owned_mut(engine) else {
        return false;
    };
    eng.assert_owner_thread();
    if eng.wal_path.is_some() && eng.wal_writer.is_none() {
        eng.record_wal_error(String::from("WAL writer unavailable"));
        return false;
    }
    if let Some(w) = &eng.wal_writer {
        if let Err(err) = w.flush() {
            eng.record_wal_error(err);
            return false;
        }
    }
    let Some(path) = eng.wal_path.clone() else {
        return true;
    };
    if path
        .metadata()
        .map(|m| m.len() < eng.compact_retry_bytes)
        .unwrap_or(true)
    {
        return true;
    }
    let mut tmp = path.as_os_str().to_os_string();
    tmp.push(".compact-tmp");
    let mut backup = path.as_os_str().to_os_string();
    backup.push(".precompact-backup");
    // Remove stale temp file from a previously interrupted compaction once the primary WAL is live.
    if Path::new(&tmp).exists() && std::fs::remove_file(&tmp).is_err() {
        eprintln!("sf_wal_flush: failed to remove stale compact tmp {:?}", tmp);
        return false;
    }
    let header = WalFileHeader {
        notebook_id: string_id_to_bytes16(&eng.doc.id),
        created_at_ms: 0,
        base_clock: eng.lamport.current_clock(),
        flags: 1,
    };
    let Ok(meta) = path.metadata() else {
        return false;
    };
    let old_len = meta.len();
    if background
        && eng
            .compaction
            .as_ref()
            .is_some_and(|job| !job.is_finished())
    {
        return true;
    }
    let ready = eng
        .compaction
        .take()
        .and_then(|job| job.join().ok().flatten())
        .filter(|r| {
            r.source_len == old_len && r.header == header && r.path.parent() == path.parent()
        });
    let prepared = if let Some(result) = ready {
        result
    } else {
        let records = eng.crdt_state.all_records().cloned().collect();
        if background {
            static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
            let id = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            let mut name = path.as_os_str().to_os_string();
            name.push(format!(".compact-{}-{id}", std::process::id()));
            eng.compaction = std::thread::Builder::new()
                .name("sf-wal-compact".into())
                .spawn(move || prepare_compaction(name.into(), old_len, header, records))
                .ok();
            // Durability depends on the completed writer flush, not optional compaction.
            return true;
        }
        let Some(result) = prepare_compaction(tmp.into(), old_len, header, records) else {
            return false;
        };
        result
    };
    let tmp = prepared.path.as_os_str().to_os_string();
    let compact_len = match Path::new(&tmp).metadata() {
        Ok(m) => m.len(),
        Err(_) => {
            let _ = std::fs::remove_file(&tmp);
            return false;
        }
    };
    // Require at least 25% space saving; do not archive an already compact large document.
    if compact_len >= old_len.saturating_sub(old_len / 4) {
        eng.compact_retry_bytes = old_len.saturating_add(1024 * 1024);
        return std::fs::remove_file(&tmp).is_ok();
    }
    // The current WAL and verified temporary file are intact before rotating the one backup.
    if Path::new(&backup).exists() && std::fs::remove_file(&backup).is_err() {
        return false;
    }
    // Close the writer OS handle before renames on Windows while keeping the PathLease locked.
    let held_lease = eng.wal_writer.take().and_then(|w| w.close_keep_lease());
    let reopen_with = |lease: Option<PathLease>| match lease {
        Some(l) => AsyncWalWriter::open_with_lease(&path, header, l).ok(),
        None => AsyncWalWriter::open(&path, header).ok(),
    };
    if let Err(e) = std::fs::rename(&path, &backup) {
        eprintln!(
            "sf_wal_flush: failed to rotate WAL to backup {:?}: {e}",
            backup
        );
        eng.wal_writer = reopen_with(held_lease);
        return false;
    }
    if let Err(rename_err) = std::fs::rename(&tmp, &path) {
        eprintln!(
            "sf_wal_flush: failed to install compacted WAL {:?} -> {:?}: {rename_err}",
            tmp, path
        );
        match std::fs::copy(&backup, &path) {
            Ok(_) => {
                eng.wal_writer = reopen_with(held_lease);
            }
            Err(copy_err) => {
                // Leave `eng.wal_writer` as `None` so subsequent `sf_wal_flush` calls continue
                // returning `false` instead of silently reporting durability success.
                eprintln!(
                    "sf_wal_flush: CRITICAL failed to restore WAL backup {:?} -> {:?}: {copy_err}; WAL durability halted until reopen",
                    backup, path
                );
            }
        }
        return false;
    }
    eng.wal_writer = reopen_with(held_lease);
    if eng.wal_writer.is_none() {
        eprintln!(
            "sf_wal_flush: compacted WAL installed at {:?} but writer reopen failed",
            path
        );
    }
    eng.compact_retry_bytes = (8 * 1024 * 1024).max(compact_len.saturating_add(1024 * 1024));
    eng.wal_writer.is_some()
}

fn validate_incoming_wal_record(rec: &WalRecord) -> Option<String> {
    if rec.header.op_id.clock >= 9_007_199_254_740_990 {
        return None;
    }
    let element = decode_element_id_from_payload(&rec.payload).ok()?;
    let valid = match rec.header.op_kind {
        OP_KIND_ADD_STROKE => {
            sf_protocol::mathnote_v2::is_safe_id(&element)
                && decode_stroke_payload(&rec.payload).is_ok()
        }
        OP_KIND_ERASE_TOMBSTONE => {
            sf_protocol::mathnote_v2::is_safe_id(&element)
                && rec.header.flags & OP_FLAG_TOMBSTONE != 0
        }
        OP_KIND_UPSERT_PAGE => {
            element == "$page"
                && decode_page_payload(&rec.payload).is_ok_and(|(_, id, _, _)| {
                    sf_protocol::mathnote_v2::is_safe_id(&id)
                        && rec.header.page_id == string_id_to_bytes16(&id)
                })
        }
        OP_KIND_DELETE_PAGE => element == "$page" && rec.header.flags & OP_FLAG_TOMBSTONE != 0,
        OP_KIND_UPDATE_NOTEBOOK_META => {
            element == sf_wal::format::RESERVED_DOC_ELEMENT_ID
                && decode_notebook_meta_payload(&rec.payload).is_ok()
        }
        OP_KIND_UPSERT_TEXT if element == "$overlay" => {
            rec.payload.get(18..).is_some_and(|bytes| {
                bytes.len() <= 1_048_576
                    && core::str::from_utf8(bytes).is_ok_and(|raw| {
                        sf_protocol::json::parse(raw).is_ok_and(|value| value.as_object().is_some())
                    })
            })
        }
        OP_KIND_REORDER_PAGES => {
            element == "$order"
                && rec.payload.get(16..).is_some_and(|bytes| {
                    bytes.len() <= 129 * MAX_ORDER_PAGES
                        && core::str::from_utf8(bytes).is_ok_and(|ids| {
                            ids.lines().count() <= MAX_ORDER_PAGES
                                && ids.lines().all(sf_protocol::mathnote_v2::is_safe_id)
                        })
                })
        }
        _ => false,
    };
    valid.then_some(element)
}

fn commit_staged_wal_winners(
    eng: &mut SFEngine,
    winners: std::collections::BTreeMap<sf_wal::merge::ElementKey, WalRecord>,
    max_clock: u64,
) -> u32 {
    if !winners.is_empty() {
        eng.end_erase(true, 0)
    }
    let mut to_apply: Vec<WalRecord> = Vec::with_capacity(winners.len());
    let mut append_failed = false;
    for (_, rec) in winners {
        if let Some(w) = &eng.wal_writer {
            if let Err(err) = w.append_async(rec.clone()) {
                eng.record_wal_error(err);
                append_failed = true;
                break;
            }
        }
        to_apply.push(rec);
    }

    let mut applied = 0u32;
    let mut applied_max_clock = 0u64;
    for rec in to_apply {
        let c = rec.header.op_id.clock;
        if eng.crdt_state.apply(rec) {
            applied = applied.saturating_add(1);
            applied_max_clock = applied_max_clock.max(c);
        }
    }
    if applied > 0 {
        eng.lamport.observe(if append_failed {
            applied_max_clock
        } else {
            max_clock
        });
        eng.document_token = sf_scene::tile_manager::next_generation();
        eng.tile_manager = SparseTileManager::new(eng.tile_manager.capacity());
        eng.pending_bake_key = None;
        eng.pending_bake_strokes.clear();
        eng.rebuild_pages_from_crdt();
    }
    applied
}

#[no_mangle]
pub unsafe extern "C" fn sf_wal_merge_file(engine: *mut SFEngine, path: *const c_char) -> u32 {
    let Some(eng) = owned_mut(engine) else {
        return 0;
    };
    eng.assert_owner_thread();
    let Some(path_str) = cstr_to_str(path) else {
        return 0;
    };
    let Ok(meta) = std::fs::metadata(path_str) else {
        return 0;
    };
    if meta.len() > 512 * 1024 * 1024 {
        return 0;
    }
    let expected_nb = string_id_to_bytes16(&eng.doc.id);
    let mut winners: std::collections::BTreeMap<sf_wal::merge::ElementKey, WalRecord> =
        std::collections::BTreeMap::new();
    let Ok(stream_meta) = replay_wal_streaming(Path::new(path_str), false, |rec| {
        let Some(elem_id) = validate_incoming_wal_record(&rec) else {
            return Err("invalid incoming WAL record".into());
        };
        let key = sf_wal::merge::ElementKey {
            page_id: rec.header.page_id,
            element_id: elem_id,
        };
        let beats_existing = eng
            .crdt_state
            .latest_op_id(&key)
            .is_none_or(|op| rec.header.op_id > op);
        if beats_existing
            && winners
                .get(&key)
                .is_none_or(|staged| rec.header.op_id > staged.header.op_id)
        {
            winners.insert(key, rec);
        }
        Ok(())
    }) else {
        return 0;
    };
    if stream_meta.corrupted_offset.is_some()
        || stream_meta.header.base_clock >= 9_007_199_254_740_990
        || stream_meta.header.notebook_id != expected_nb
    {
        return 0;
    }
    commit_staged_wal_winners(eng, winners, stream_meta.max_clock)
}

/// Monotonically changes after local operations and observed remote clocks.
#[no_mangle]
pub unsafe extern "C" fn sf_wal_revision(engine: *const SFEngine) -> u64 {
    owned_ref(engine).map_or(0, |e| e.lamport.current_clock())
}

fn wal_frame_len(record: &WalRecord) -> usize {
    // u32 body length, u32 CRC32C, OpHeader and payload.
    8 + sf_wal::format::OP_HEADER_SIZE + record.payload.len()
}

/// Returns required size; copies only when capacity is sufficient.
#[no_mangle]
pub unsafe extern "C" fn sf_wal_export_bytes(
    engine: *const SFEngine,
    out: *mut u8,
    capacity: usize,
) -> usize {
    let Some(eng) = owned_ref(engine) else {
        return 0;
    };
    let header = WalFileHeader {
        notebook_id: string_id_to_bytes16(&eng.doc.id),
        created_at_ms: 0,
        base_clock: eng.lamport.current_clock(),
        flags: 0,
    };
    // The sizing pass doesn't need a second copy of the whole document or CRCs.
    let required = eng
        .crdt_state
        .all_records()
        .fold(sf_wal::format::WAL_HEADER_SIZE, |len, rec| {
            len.saturating_add(wal_frame_len(rec))
        });
    if !out.is_null() && capacity >= required && required <= isize::MAX as usize {
        let hdr = header.encode();
        ptr::copy_nonoverlapping(hdr.as_ptr(), out, hdr.len());
        let mut offset = hdr.len();
        for rec in eng.crdt_state.all_records() {
            let frame = rec.encode_frame();
            if frame.len() > required - offset {
                return 0;
            }
            ptr::copy_nonoverlapping(frame.as_ptr(), out.add(offset), frame.len());
            offset += frame.len();
        }
    }
    required
}

/// Exports strictly local WAL records generated by `device_id` after `(after_clock, after_seq)`.
/// Remote-replayed records are excluded to prevent echo-back loops.
#[no_mangle]
pub unsafe extern "C" fn sf_wal_export_local_delta_bytes(
    engine: *const SFEngine,
    device_id: *const u8,
    after_clock: u64,
    after_seq: u64,
    out_last_clock: *mut u64,
    out_last_seq: *mut u64,
    out_record_count: *mut u32,
) -> SFBytesResult {
    if !out_last_clock.is_null() {
        out_last_clock.write_unaligned(after_clock);
    }
    if !out_last_seq.is_null() {
        out_last_seq.write_unaligned(after_seq);
    }
    if !out_record_count.is_null() {
        out_record_count.write_unaligned(0);
    }
    let (Some(eng), false) = (owned_ref(engine), device_id.is_null()) else {
        return SFBytesResult {
            ptr: core::ptr::null_mut(),
            len: 0,
        };
    };
    eng.assert_owner_thread();
    let dev = core::slice::from_raw_parts(device_id, 16);
    let mut delta: Vec<&WalRecord> = eng
        .crdt_state
        .all_records()
        .filter(|r| {
            r.header.op_id.device_id.0 == dev
                && (r.header.op_id.clock, r.header.op_id.seq) > (after_clock, after_seq)
        })
        .collect();
    delta.sort_by_key(|r| (r.header.op_id.clock, r.header.op_id.seq));
    if delta.is_empty() {
        return SFBytesResult {
            ptr: core::ptr::null_mut(),
            len: 0,
        };
    }
    // Cap each exported incremental batch at ~2 MiB raw WAL (always including >= 1 record)
    // so WebDAV incremental sync uploads bounded batches instead of a single unbounded buffer (`P1-09`).
    const MAX_DELTA_BATCH_WAL_BYTES: usize = 2 * 1024 * 1024;
    let mut count = 0;
    let mut payload_total = 0usize;
    let mut last_op = delta[0].header.op_id;
    for rec in &delta {
        let len = wal_frame_len(rec);
        if count > 0 && payload_total.saturating_add(len) > MAX_DELTA_BATCH_WAL_BYTES {
            break;
        }
        payload_total += len;
        last_op = rec.header.op_id;
        count += 1;
    }
    let header = WalFileHeader {
        notebook_id: string_id_to_bytes16(&eng.doc.id),
        created_at_ms: 0,
        base_clock: last_op.clock,
        flags: 0,
    };
    let mut bytes = Vec::with_capacity(sf_wal::format::WAL_HEADER_SIZE + payload_total);
    bytes.extend_from_slice(&header.encode());
    for rec in &delta[..count] {
        bytes.extend_from_slice(&rec.encode_frame());
    }
    if !out_last_clock.is_null() {
        out_last_clock.write_unaligned(last_op.clock);
    }
    if !out_last_seq.is_null() {
        out_last_seq.write_unaligned(last_op.seq);
    }
    if !out_record_count.is_null() {
        out_record_count.write_unaligned(count as u32);
    }
    let len = bytes.len();
    let ptr = Box::into_raw(bytes.into_boxed_slice()).cast::<u8>();
    SFBytesResult { ptr, len }
}

/// Validates a complete WAL buffer before merging and appending winning records.
#[no_mangle]
pub unsafe extern "C" fn sf_wal_merge_bytes(
    engine: *mut SFEngine,
    input: *const u8,
    len: usize,
) -> u32 {
    use sf_wal::format::{MAX_FRAME_LEN, OP_HEADER_SIZE, WAL_HEADER_SIZE};
    let Some(eng) = owned_mut(engine) else {
        return 0;
    };
    eng.assert_owner_thread();
    if input.is_null() || !(WAL_HEADER_SIZE..=64 * 1024 * 1024).contains(&len) {
        return 0;
    }
    let bytes = core::slice::from_raw_parts(input, len);
    let Ok(header) = WalFileHeader::decode(&bytes[..WAL_HEADER_SIZE]) else {
        return 0;
    };
    if header.base_clock >= 9_007_199_254_740_990
        || header.notebook_id != string_id_to_bytes16(&eng.doc.id)
    {
        return 0;
    }
    let mut pos = WAL_HEADER_SIZE;
    let mut winners: std::collections::BTreeMap<sf_wal::merge::ElementKey, WalRecord> =
        std::collections::BTreeMap::new();
    let mut max_clock = header.base_clock;
    while pos < len {
        if len - pos < 8 {
            return 0;
        }
        let Ok(n_arr) = bytes[pos..pos + 4].try_into() else {
            return 0;
        };
        let Ok(crc_arr) = bytes[pos + 4..pos + 8].try_into() else {
            return 0;
        };
        let n = u32::from_le_bytes(n_arr) as usize;
        let crc = u32::from_le_bytes(crc_arr);
        pos += 8;
        if !(OP_HEADER_SIZE..=MAX_FRAME_LEN).contains(&n) || n > len - pos {
            return 0;
        }
        let body = &bytes[pos..pos + n];
        if sf_wal::crc32c::crc32c(body) != crc {
            return 0;
        }
        let Ok(hdr) = OpHeader::decode(&body[..OP_HEADER_SIZE]) else {
            return 0;
        };
        let rec = WalRecord {
            header: hdr,
            payload: body[OP_HEADER_SIZE..].to_vec(),
        };
        let Some(element_id) = validate_incoming_wal_record(&rec) else {
            return 0;
        };
        max_clock = max_clock.max(rec.header.op_id.clock);
        let key = sf_wal::merge::ElementKey {
            page_id: rec.header.page_id,
            element_id,
        };
        let beats_existing = eng
            .crdt_state
            .latest_op_id(&key)
            .is_none_or(|op| rec.header.op_id > op);
        if beats_existing
            && winners
                .get(&key)
                .is_none_or(|staged| rec.header.op_id > staged.header.op_id)
        {
            winners.insert(key, rec);
        }
        pos += n;
    }
    commit_staged_wal_winners(eng, winners, max_clock)
}

/// Exports the winning CRDT state as a standalone WAL; never overwrites a file.
#[no_mangle]
pub unsafe extern "C" fn sf_wal_export_file(engine: *const SFEngine, path: *const c_char) -> bool {
    use std::io::Write;
    let (Some(eng), Some(path)) = (owned_ref(engine), cstr_to_str(path)) else {
        return false;
    };
    let mut f = match std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
    {
        Ok(f) => f,
        Err(_) => return false,
    };
    let header = WalFileHeader {
        notebook_id: string_id_to_bytes16(&eng.doc.id),
        created_at_ms: 0,
        base_clock: eng.lamport.current_clock(),
        flags: 0,
    };
    if f.write_all(&header.encode()).is_err() {
        return false;
    }
    for rec in eng.crdt_state.all_records() {
        if f.write_all(&rec.encode_frame()).is_err() {
            return false;
        }
    }
    f.sync_all().is_ok()
}

#[no_mangle]
pub unsafe extern "C" fn sf_export_mathnote_v2(engine: *const SFEngine) -> SFStringResult {
    let Some(eng) = owned_ref(engine) else {
        return err_string("null engine");
    };
    if let Some(session) = &eng.precision {
        let mut committed = eng.doc.clone();
        let page = &mut committed.pages[eng.current_page_index];
        page.strokes.truncate(session.base);
        for &i in &session.originals {
            page.strokes[i].is_deleted = false
        }
        return ok_string(export_mathnote_v2(&committed));
    }
    ok_string(export_mathnote_v2(&eng.doc))
}

#[no_mangle]
pub unsafe extern "C" fn sf_import_mathnote_v2(
    engine: *mut SFEngine,
    json_utf8: *const c_char,
) -> bool {
    let (Some(eng), Some(raw)) = (owned_mut(engine), cstr_to_str(json_utf8)) else {
        return false;
    };
    eng.assert_owner_thread();
    let Ok(doc) = import_for_workspace(raw) else {
        return false;
    };
    // Cancel provisional fragments before enumerating committed tombstones.
    // Otherwise a same-page import can resurrect the erased original on replay.
    eng.reset_gesture();
    eng.laser_trail.clear();
    eng.discard_input();
    for page in std::mem::take(&mut eng.doc.pages) {
        for stroke in page.strokes.iter().filter(|s| !s.is_deleted) {
            eng.record_tombstone_op(&page.id, &stroke.id, 0);
        }
        let rec = WalRecord {
            header: OpHeader {
                op_id: eng.lamport.tick(),
                target_op_id: 0,
                page_id: string_id_to_bytes16(&page.id),
                op_kind: OP_KIND_DELETE_PAGE,
                payload_encoding: ENCODING_RAW,
                flags: OP_FLAG_TOMBSTONE,
            },
            payload: encode_tombstone_payload("$page", 0),
        };
        eng.crdt_state.apply(rec.clone());
        eng.append_wal_checked(rec);
    }
    let mut doc = doc;
    // The open WAL owns notebook identity; imported content replaces its pages.
    doc.id = eng.doc.id.clone();
    for page in &mut doc.pages {
        eng.record_page_op(
            &page.id,
            page.paper_style as u8,
            page.paper_options.opacity,
            0,
        );
        eng.record_overlay(&page.id, &page.overlay_json);
        for stroke in page.strokes.iter_mut().filter(|s| !s.is_deleted) {
            eng.record_stroke_op(&page.id, stroke, 0);
        }
    }
    eng.doc = doc;
    eng.record_page_order();
    let rec = WalRecord {
        header: OpHeader {
            op_id: eng.lamport.tick(),
            target_op_id: 0,
            page_id: [0; 16],
            op_kind: OP_KIND_UPDATE_NOTEBOOK_META,
            payload_encoding: ENCODING_RAW,
            flags: 0,
        },
        payload: encode_notebook_meta_payload(eng.doc.paper_theme as u8, eng.doc.mode as u8, 0),
    };
    eng.crdt_state.apply(rec.clone());
    eng.append_wal_checked(rec);
    eng.document_token = sf_scene::tile_manager::next_generation();
    eng.tile_manager = SparseTileManager::new(eng.tile_manager.capacity());
    eng.pending_bake_key = None;
    eng.pending_bake_strokes.clear();
    eng.selected_stroke_ids.clear();
    eng.selection_preview = None;
    eng.lasso_polygon.clear();
    eng.lasso_rect_origin = None;
    eng.undo_stack = UndoStack::new();
    eng.current_page_index = eng
        .doc
        .active_page_index
        .min(eng.doc.pages.len().saturating_sub(1));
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
pub unsafe extern "C" fn sf_engine_wal_error_count(engine: *const SFEngine) -> u64 {
    let Some(eng) = owned_ref(engine) else {
        return 0;
    };
    eng.assert_owner_thread();
    let writer_poisoned = eng.wal_writer.as_ref().is_some_and(|w| w.is_poisoned());
    eng.wal_error_count.max(u64::from(writer_poisoned))
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_wal_last_error(engine: *const SFEngine) -> SFStringResult {
    let Some(eng) = owned_ref(engine) else {
        return SFStringResult {
            ptr: ptr::null_mut(),
            ok: false,
        };
    };
    eng.assert_owner_thread();
    let err = eng
        .last_wal_error
        .clone()
        .or_else(|| eng.wal_writer.as_ref().and_then(|w| w.last_error()));
    match err {
        Some(msg) => ok_string(msg),
        None => SFStringResult {
            ptr: ptr::null_mut(),
            ok: false,
        },
    }
}

#[no_mangle]
pub unsafe extern "C" fn sf_engine_wal_recover_snapshot(
    engine: *mut SFEngine,
    snapshot_path: *const c_char,
    new_wal_path: *const c_char,
) -> bool {
    let (Some(eng), Some(snap_str), Some(wal_str)) = (
        owned_mut(engine),
        cstr_to_str(snapshot_path),
        cstr_to_str(new_wal_path),
    ) else {
        return false;
    };
    eng.assert_owner_thread();
    if snap_str.is_empty()
        || wal_str.is_empty()
        || PathLease::same_target(Path::new(snap_str), Path::new(wal_str))
    {
        return false;
    }
    let notebook_id = string_id_to_bytes16(&eng.doc.id);
    if let Err(err) = write_compacted_snapshot(Path::new(snap_str), notebook_id, 0, &eng.crdt_state)
    {
        eng.record_wal_error(err);
        return false;
    }
    let header = WalFileHeader {
        notebook_id,
        created_at_ms: 0,
        base_clock: eng.lamport.current_clock(),
        flags: 0,
    };
    let target_wal = Path::new(wal_str);
    let same_wal = eng
        .wal_path
        .as_deref()
        .is_some_and(|cur| PathLease::same_target(cur, target_wal));
    if same_wal {
        if let Some(job) = eng.compaction.take() {
            let _ = job.join();
        }
    }
    let held_lease = if same_wal {
        eng.wal_writer.take().and_then(|w| w.close_keep_lease())
    } else {
        None
    };
    let open_res = match held_lease {
        Some(lease) => AsyncWalWriter::open_with_lease(target_wal, header, lease),
        None => AsyncWalWriter::open(target_wal, header),
    };
    let new_writer = match open_res {
        Ok(w) => w,
        Err(err) => {
            eng.record_wal_error(err);
            return false;
        }
    };
    if let Some(job) = eng.compaction.take() {
        let _ = job.join();
    }
    eng.wal_writer = Some(new_writer);
    eng.wal_path = Some(std::path::PathBuf::from(wal_str));
    eng.wal_error_count = 0;
    eng.last_wal_error = None;
    true
}

#[no_mangle]
pub unsafe extern "C" fn sf_bytes_free(res: SFBytesResult) {
    if !res.ptr.is_null() && res.len > 0 {
        let slice = core::ptr::slice_from_raw_parts_mut(res.ptr, res.len);
        drop(Box::from_raw(slice));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_engine() -> *mut SFEngine {
        sf_engine_create(SFEngineConfig {
            device_id: [91; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        })
    }

    #[test]
    fn input_trails_stay_within_initial_capacity() {
        unsafe {
            let e = test_engine();
            let eng = &mut *e;
            let laser_capacity = eng.laser_trail.capacity();
            let lasso_capacity = eng.lasso_polygon.capacity();
            for i in 0..=MAX_LASER_POINTS {
                eng.push_laser_point((i as u64, 0.0, 0.0));
            }
            for i in 0..=MAX_LASSO_POINTS {
                eng.push_lasso_point((i as f32, 0.0));
            }
            assert_eq!(eng.laser_trail.capacity(), laser_capacity);
            assert_eq!(eng.laser_trail.len(), MAX_LASER_POINTS);
            assert_eq!(eng.laser_trail[0].0, 1);
            assert_eq!(eng.lasso_polygon.capacity(), lasso_capacity);
            assert_eq!(eng.lasso_polygon.len(), MAX_LASSO_POINTS);
            sf_engine_destroy(e);
        }
    }

    #[test]
    fn packed_delta_cursor_and_full_export_preserve_wire_bytes() {
        unsafe {
            let e = test_engine();
            (*e).record_page_op("page-0", 2, 80, 1);
            let required = sf_wal_export_bytes(e, ptr::null_mut(), 0);
            let mut bytes = vec![0xa5; required + 1];
            assert_eq!(
                sf_wal_export_bytes(e, bytes.as_mut_ptr(), required - 1),
                required
            );
            assert!(bytes.iter().all(|b| *b == 0xa5));
            assert_eq!(
                sf_wal_export_bytes(e, bytes.as_mut_ptr(), required),
                required
            );
            assert_eq!(bytes[required], 0xa5);

            let mut packed = [0u64; 3];
            let start = packed.as_mut_ptr().cast::<u8>().add(1);
            let clock = start.cast::<u64>();
            let seq = start.add(8).cast::<u64>();
            let count = start.add(16).cast::<u32>();
            let delta =
                sf_wal_export_local_delta_bytes(e, [91; 16].as_ptr(), 0, 0, clock, seq, count);
            assert_eq!(count.read_unaligned(), 1);
            assert_eq!(clock.read_unaligned(), sf_wal_revision(e));
            assert_eq!(delta.len, required);
            assert_eq!(
                core::slice::from_raw_parts(delta.ptr, delta.len),
                &bytes[..required]
            );
            sf_bytes_free(delta);
            let next = sf_wal_export_local_delta_bytes(
                e,
                [91; 16].as_ptr(),
                clock.read_unaligned(),
                seq.read_unaligned(),
                clock,
                seq,
                count,
            );
            assert!(next.ptr.is_null());
            assert_eq!(count.read_unaligned(), 0);
            sf_engine_destroy(e);
        }
    }

    #[test]
    fn second_open_preserves_leased_compaction_file() {
        let dir = std::env::temp_dir().join(format!("sf_ffi_lease_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = CString::new(dir.join("live.sfwal").to_str().unwrap()).unwrap();
        let tmp = dir.join("live.sfwal.compact-tmp");
        unsafe {
            let a = test_engine();
            let b = test_engine();
            assert!(sf_wal_open(a, path.as_ptr(), c"lease".as_ptr()));
            std::fs::write(&tmp, b"in progress").unwrap();
            assert!(!sf_wal_open(b, path.as_ptr(), c"lease".as_ptr()));
            assert_eq!(std::fs::read(&tmp).unwrap(), b"in progress");
            sf_engine_destroy(a);
            assert!(sf_wal_open(b, path.as_ptr(), c"lease".as_ptr()));
            assert!(!tmp.exists());
            sf_engine_destroy(b);
        }
        std::fs::remove_file(dir.join("live.sfwal")).unwrap();
        std::fs::remove_dir(dir).unwrap();
    }

    #[test]
    fn import_during_precision_erase_never_replays_provisional_fragments() {
        unsafe {
            let e = test_engine();
            (*e).persist_new_stroke(
                vec![
                    StrokePoint::new(10., 20., 0.5, 1.),
                    StrokePoint::new(100., 20., 0.5, 1.),
                ],
                0,
                true,
            );
            sf_engine_set_brush_ex(
                e,
                ToolType::Eraser as u8,
                0,
                1,
                1,
                0,
                8.,
                1.,
                false,
                false,
                false,
            );
            assert!(sf_input_push_sample(
                e,
                RawInputSample {
                    x: 50.,
                    y: 20.,
                    phase: SAMPLE_PHASE_BEGAN,
                    ..Default::default()
                }
            ));
            sf_engine_flush_input(e);
            assert_eq!((*e).live_stroke_count, 2);
            let json = CString::new(export_mathnote_v2(&NotebookDoc::new(
                "default-notebook",
                "empty",
            )))
            .unwrap();
            assert!(sf_import_mathnote_v2(e, json.as_ptr()));
            assert_eq!((*e).live_stroke_count, 0);
            let mut bytes = vec![0; sf_wal_export_bytes(e, ptr::null_mut(), 0)];
            sf_wal_export_bytes(e, bytes.as_mut_ptr(), bytes.len());
            let other = test_engine();
            assert!(sf_wal_merge_bytes(other, bytes.as_ptr(), bytes.len()) > 0);
            assert_eq!((*other).live_stroke_count, 0);
            assert!((&*other).doc.pages[0].strokes.is_empty());
            sf_engine_destroy(other);
            sf_engine_destroy(e);
        }
    }

    #[test]
    fn transitions_keep_queued_ink_and_previews_on_the_origin_page() {
        unsafe {
            let e = test_engine();
            assert_eq!(sf_engine_add_page(e, c"second".as_ptr(), 0, 100), 1);
            for phase in [SAMPLE_PHASE_BEGAN, SAMPLE_PHASE_ENDED] {
                assert!(sf_input_push_sample(
                    e,
                    RawInputSample {
                        phase,
                        x: 5.,
                        y: 20.,
                        ..Default::default()
                    }
                ));
            }
            sf_engine_step_frame(
                e,
                SFFrameRequest {
                    page_index: 1,
                    ..Default::default()
                },
            );
            assert_eq!((&*e).doc.pages[0].strokes.len(), 1);
            assert_eq!((*e).doc.active_page_index, 1);
            assert_eq!((*e).live_stroke_count, 0);
            sf_engine_activate_page(e, 0);
            let id = (&*e).doc.pages[0].strokes[0].id.clone();
            (*e).selected_stroke_ids.insert(id);
            assert_eq!(sf_engine_begin_selection_transform(e), 1);
            assert!(sf_input_push_sample(
                e,
                RawInputSample {
                    phase: SAMPLE_PHASE_BEGAN,
                    ..Default::default()
                }
            ));
            sf_engine_activate_page(e, 1);
            assert!((*e).selected_stroke_ids.is_empty());
            assert!(!(*e).active_in_flight);
            assert_eq!(sf_engine_commit_selection_transform(e, false), 0);
            sf_engine_destroy(e);
        }
    }

    #[test]
    fn invalid_world_edits_do_not_change_memory_or_revision() {
        unsafe {
            let e = test_engine();
            assert!(!sf_input_push_sample(
                e,
                RawInputSample {
                    x: f32::MAX,
                    ..Default::default()
                }
            ));
            (*e).persist_new_stroke(
                vec![
                    StrokePoint::new(-900000., 20., 0.5, 1.),
                    StrokePoint::new(900000., 20., 0.5, 1.),
                ],
                0,
                true,
            );
            let original = (&*e).doc.pages[0].strokes.clone();
            (*e).selected_stroke_ids.insert(original[0].id.clone());
            let rev = sf_wal_revision(e);
            assert_eq!(sf_engine_translate_selection(e, 100001., 0.), 0);
            assert_eq!(sf_engine_duplicate_selection(e, 100001., 0.), 0);
            assert_eq!(sf_engine_scale_selection(e, 2.), 0);
            assert_eq!(sf_engine_begin_selection_transform(e), 1);
            assert_eq!(
                sf_engine_preview_selection_transform(e, 0., 0., 2., 0., 0.),
                0
            );
            assert_eq!(sf_engine_commit_selection_transform(e, false), 0);
            let bad =
                c"{\"pageId\":\"bad\",\"strokes\":[{\"id\":\"s\",\"points\":[[1000001,1,0.5,1]]}]}";
            assert_eq!(
                sf_engine_restore_page_snapshot(
                    e,
                    bad.as_ptr(),
                    ptr::null(),
                    ptr::null(),
                    0,
                    false
                ),
                -1
            );
            assert_eq!(sf_wal_revision(e), rev);
            assert_eq!((&*e).doc.pages[0].strokes, original);
            assert_eq!(sf_engine_page_count(e), 1);
            sf_engine_destroy(e);
        }
    }

    #[test]
    fn rectangle_lasso_uses_lift_position_and_resurrection_updates_version() {
        unsafe {
            let e = test_engine();
            (*e).persist_new_stroke(vec![StrokePoint::new(50., 50., 0.5, 1.)], 0, true);
            sf_engine_set_brush(e, ToolType::Lasso as u8, 0, 0, 2., 1.);
            sf_engine_set_lasso_mode(e, 1);
            for (phase, x) in [(SAMPLE_PHASE_BEGAN, 0.), (SAMPLE_PHASE_ENDED, 100.)] {
                assert!(sf_input_push_sample(
                    e,
                    RawInputSample {
                        phase,
                        x,
                        y: x,
                        ..Default::default()
                    }
                ));
            }
            sf_engine_flush_input(e);
            assert_eq!(sf_engine_delete_selection(e), 1);
            let deleted = sf_wal_revision(e);
            assert!(sf_engine_undo(e));
            let restored = (&*e).doc.pages[0].strokes[0].version as u64;
            assert!(restored > deleted);
            assert!(sf_engine_undo(e));
            assert!(sf_engine_redo(e));
            assert!((&*e).doc.pages[0].strokes[0].version as u64 > restored);
            sf_engine_destroy(e);
        }
    }

    #[test]
    fn zero_capacity_retry_and_invalid_requeue_are_safe() {
        unsafe {
            let e = test_engine();
            sf_engine_requeue_bake(e, 0, i32::MAX, 0, 0);
            assert!(!sf_engine_has_pending_bake(e));
            (*e).persist_new_stroke(vec![StrokePoint::new(10., 10., 0.5, 1.)], 0, true);
            sf_engine_requeue_bake(e, 0, 0, 0, 0);
            let first = sf_engine_prepare_next_bake(e);
            assert!(first.truncated_cubics > 0 && sf_engine_has_pending_bake(e));
            let mut cubic = GpuCubicSegment::default();
            let mut styles = [GpuStyleRecord::default(); 3];
            sf_engine_bind_shared_buffers(
                e,
                SFSharedBuffers {
                    cubic_ptr: &mut cubic,
                    cubic_cap: 1,
                    style_ptr: styles.as_mut_ptr(),
                    style_cap: 3,
                    ..Default::default()
                },
            );
            let retry = sf_engine_prepare_next_bake(e);
            assert_eq!(first.slot_index, retry.slot_index);
            assert_eq!((retry.cubic_count, retry.truncated_cubics), (1, 0));
            sf_engine_destroy(e);
        }
    }

    #[test]
    fn test_undo_push_seq_only_increments_on_real_commit() {
        unsafe {
            assert_eq!(sf_engine_undo_push_seq(std::ptr::null()), 0);
            let eng = sf_engine_create(SFEngineConfig {
                device_id: [42; 16],
                tile_pool_capacity: 32,
                max_live_vertices: 0,
                max_compute_cubics: 0,
                max_compute_styles: 0,
            });
            assert_eq!(sf_engine_undo_push_seq(eng), 0);
            (*eng).undo_stack.begin_group();
            (*eng).undo_stack.finish_group();
            assert_eq!(sf_engine_delete_selection(eng), 0);
            assert_eq!(sf_engine_undo_push_seq(eng), 0);
            sf_engine_set_brush(eng, 10, 0, 0xFF000000, 10.0, 1.0);
            for phase in [SAMPLE_PHASE_BEGAN, SAMPLE_PHASE_MOVED, SAMPLE_PHASE_ENDED] {
                assert!(sf_input_push_sample(
                    eng,
                    RawInputSample {
                        x: 20.0,
                        y: 20.0,
                        force: 0.7,
                        phase,
                        ..Default::default()
                    }
                ));
            }
            let _ = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 1024.0,
                    viewport_h: 768.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    ..Default::default()
                },
            );
            assert_eq!(sf_engine_undo_push_seq(eng), 0);
            sf_engine_set_brush(eng, 6, 0, 0xFF000000, 2.0, 1.0);
            for (phase, x) in [
                (SAMPLE_PHASE_BEGAN, 10.0),
                (SAMPLE_PHASE_MOVED, 100.0),
                (SAMPLE_PHASE_ENDED, 100.0),
            ] {
                assert!(sf_input_push_sample(
                    eng,
                    RawInputSample {
                        x,
                        y: x,
                        force: 0.7,
                        phase,
                        ..Default::default()
                    }
                ));
            }
            let _ = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 1024.0,
                    viewport_h: 768.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    ..Default::default()
                },
            );
            assert_eq!(sf_engine_undo_push_seq(eng), 1);
            assert!(sf_engine_undo(eng));
            assert!(sf_engine_redo(eng));
            assert_eq!(sf_engine_undo_push_seq(eng), 1);
            let stroke_id = (&*eng).doc.pages[0].strokes[0].id.clone();
            (*eng).selected_stroke_ids.insert(stroke_id);
            assert_eq!(sf_engine_delete_selection(eng), 1);
            assert_eq!(sf_engine_undo_push_seq(eng), 2);
            assert!(sf_engine_undo(eng));
            assert!(sf_engine_redo(eng));
            assert_eq!(sf_engine_undo_push_seq(eng), 2);
            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn remote_deletion_of_all_pages_preserves_a_usable_page() {
        let cfg = SFEngineConfig {
            device_id: [8; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        let mut e = SFEngine::new(cfg);
        let op = e.lamport.tick();
        e.crdt_state.apply(WalRecord {
            header: OpHeader {
                op_id: op,
                target_op_id: 0,
                page_id: string_id_to_bytes16("page-0"),
                op_kind: OP_KIND_DELETE_PAGE,
                payload_encoding: ENCODING_RAW,
                flags: OP_FLAG_TOMBSTONE,
            },
            payload: encode_tombstone_payload("$page", 0),
        });
        e.rebuild_pages_from_crdt();
        assert!(!e.doc.pages.is_empty());
        assert!(e.current_page_index < e.doc.pages.len());
    }

    #[test]
    fn page_limit_preserves_updates_and_rejects_insertions() {
        unsafe {
            let e = sf_engine_create(SFEngineConfig {
                device_id: [31; 16],
                tile_pool_capacity: 32,
                max_live_vertices: 0,
                max_compute_cubics: 0,
                max_compute_styles: 0,
            });
            for i in 1..MAX_ORDER_PAGES {
                let page = CString::new(format!("p{i}")).unwrap();
                assert_eq!(sf_engine_add_page(e, page.as_ptr(), 0, 100), i as i32);
            }
            assert_eq!(sf_engine_add_page(e, c"p1".as_ptr(), 1, 80), 1);
            assert_eq!(sf_engine_add_page(e, c"overflow".as_ptr(), 0, 100), -1);
            assert_eq!(sf_engine_duplicate_page(e, 1, c"copy".as_ptr()), -1);
            assert_eq!(
                sf_engine_restore_page_snapshot(
                    e,
                    cr#"{"pageId":"restored"}"#.as_ptr(),
                    std::ptr::null(),
                    std::ptr::null(),
                    0,
                    false
                ),
                -1
            );
            assert_eq!(sf_engine_page_count(e) as usize, MAX_ORDER_PAGES);
            sf_engine_destroy(e);
        }
    }

    #[test]
    fn page_order_and_imported_theme_survive_reopen() {
        let dir = std::env::temp_dir().join(format!("sf_order_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let p = CString::new(dir.join("o.wal").to_str().unwrap()).unwrap();
        let cfg = SFEngineConfig {
            device_id: [25; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, p.as_ptr(), c"book".as_ptr()));
            assert_eq!(sf_engine_add_page(e, c"z".as_ptr(), 0, 100), 1);
            assert_eq!(sf_engine_add_page(e, c"a".as_ptr(), 0, 100), 2);
            assert_eq!(sf_engine_duplicate_page(e, 1, c"m".as_ptr()), 3);
            assert!(sf_engine_delete_page(e, 0));
            assert_eq!(sf_engine_add_page(e, c"z".as_ptr(), 1, 80), 0);
            assert!(sf_wal_flush(e));
            sf_engine_destroy(e);
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, p.as_ptr(), c"book".as_ptr()));
            assert_eq!(
                (&*e)
                    .doc
                    .pages
                    .iter()
                    .map(|p| p.id.as_str())
                    .collect::<Vec<_>>(),
                vec!["z", "a", "m"]
            );
            // V15 §23.3: move page, track logical active page, reject out-of-bounds, recover WAL order.
            (&mut *e).current_page_index = 1; // "a"
            assert!(sf_engine_move_page(e, 2, 0)); // [m, z, a]
            assert_eq!((&*e).current_page_index, 2); // still points to "a"
            assert!(sf_engine_move_page(e, 1, 1)); // idempotent
            assert!(!sf_engine_move_page(e, 0, 9)); // out-of-bounds rejected
            assert!(!sf_engine_move_page(e, 9, 0));
            assert!(sf_wal_flush(e));
            sf_engine_destroy(e);
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, p.as_ptr(), c"book".as_ptr()));
            assert_eq!(
                (&*e)
                    .doc
                    .pages
                    .iter()
                    .map(|p| p.id.as_str())
                    .collect::<Vec<_>>(),
                vec!["m", "z", "a"]
            );
            let mut imported = NotebookDoc::new("other", "test");
            imported.pages = vec![
                sf_protocol::model::NotePage::new("p-z"),
                sf_protocol::model::NotePage::new("p-a"),
            ];
            imported.paper_theme = PaperTheme::BlackboardGreen;
            imported.mode = CanvasMode::Infinite;
            let json = CString::new(export_mathnote_v2(&imported)).unwrap();
            assert!(sf_import_mathnote_v2(e, json.as_ptr()));
            assert!(sf_wal_flush(e));
            sf_engine_destroy(e);
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, p.as_ptr(), c"book".as_ptr()));
            assert_eq!(
                (&*e)
                    .doc
                    .pages
                    .iter()
                    .map(|p| p.id.as_str())
                    .collect::<Vec<_>>(),
                vec!["p-z", "p-a"]
            );
            assert_eq!(sf_engine_paper_theme(e), PaperTheme::BlackboardGreen as u8);
            assert_eq!(sf_engine_canvas_mode(e), CanvasMode::Infinite as u8);
            sf_engine_destroy(e);
        }
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn torn_tail_is_backed_up_before_repair() {
        use std::io::Write;
        let dir = std::env::temp_dir().join(format!("sf_torn_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("data.wal");
        let cpath = CString::new(path.to_str().unwrap()).unwrap();
        let cfg = SFEngineConfig {
            device_id: [23; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, cpath.as_ptr(), c"torn".as_ptr()));
            assert!(sf_engine_set_page_overlay(
                e,
                0,
                c"{\"bookmarked\":true}".as_ptr()
            ));
            assert!(sf_wal_flush(e));
            sf_engine_destroy(e);
            std::fs::OpenOptions::new()
                .append(true)
                .open(&path)
                .unwrap()
                .write_all(&[1, 2, 3])
                .unwrap();
            let len = path.metadata().unwrap().len();
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, cpath.as_ptr(), c"torn".as_ptr()));
            assert!(sf_engine_page_bookmarked(e, 0));
            assert_eq!(
                dir.join("data.wal.corrupt-backup")
                    .metadata()
                    .unwrap()
                    .len(),
                len
            );
            assert_eq!(path.metadata().unwrap().len(), len - 3);
            sf_engine_destroy(e);
        }
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn fallback_children_use_disjoint_uv_regions() {
        unsafe {
            let e = sf_engine_create(SFEngineConfig {
                device_id: [3; 16],
                tile_pool_capacity: 32,
                max_live_vertices: 0,
                max_compute_cubics: 0,
                max_compute_styles: 0,
            });
            let parent = TileKey {
                page_index: 0,
                layer_kind: LAYER_STATIC_INK,
                lod_level: 0,
                tile_x: -1,
                tile_y: 0,
            };
            let mgr = &mut (*e).tile_manager;
            mgr.acquire_slot(parent);
            mgr.mark_ready(parent);
            let child = TileKey {
                lod_level: 1,
                tile_x: -2,
                ..parent
            };
            mgr.acquire_slot(child);
            mgr.mark_ready(child);
            let mut tiles = [GpuTileDescriptor::default(); 4];
            let count = sf_engine_collect_visible_tiles(
                e,
                0,
                LAYER_STATIC_INK,
                -512.,
                0.,
                -1.,
                511.,
                1,
                tiles.as_mut_ptr(),
                4,
            );
            assert_eq!(count, 4);
            assert!(tiles.iter().all(|t| t.world_extent == 256.));
            assert_eq!(tiles.iter().filter(|t| t.segment_count == 1).count(), 1);
            let mut parts: Vec<_> = tiles
                .iter()
                .filter(|t| t.segment_count == 2)
                .map(|t| t.segment_offset)
                .collect();
            parts.sort_unstable();
            assert_eq!(parts, [1, 2, 3]);
            sf_engine_destroy(e);
        }
    }

    #[test]
    fn dense_tile_retry_preserves_key_and_count() {
        unsafe {
            let e = sf_engine_create(SFEngineConfig {
                device_id: [5; 16],
                tile_pool_capacity: 32,
                max_live_vertices: 0,
                max_compute_cubics: 0,
                max_compute_styles: 0,
            });
            let mut cubics = vec![GpuCubicSegment::default(); 6000];
            let mut styles = vec![GpuStyleRecord::default(); 6002];
            let req = SFFrameRequest {
                viewport_w: 256.,
                viewport_h: 256.,
                camera_scale: 1.,
                content_scale: 1.,
                ..Default::default()
            };
            for i in 0..5000u64 {
                for phase in [SAMPLE_PHASE_BEGAN, SAMPLE_PHASE_ENDED] {
                    let sample = RawInputSample {
                        x: 32. + phase as f32,
                        y: 32.,
                        force: 0.6,
                        phase,
                        timestamp_ns: i * 10_000_000 + phase as u64 * 1_000_000,
                        ..Default::default()
                    };
                    assert!(sf_input_push_sample(e, sample));
                }
                if i % 200 == 199 {
                    sf_engine_flush_input(e);
                }
            }
            sf_engine_step_frame(e, req);
            let mut binding = SFSharedBuffers {
                cubic_ptr: cubics.as_mut_ptr(),
                cubic_cap: 32,
                style_ptr: styles.as_mut_ptr(),
                style_cap: 16,
                ..Default::default()
            };
            sf_engine_bind_shared_buffers(e, binding);
            let small = sf_engine_prepare_next_bake(e);
            assert!(small.truncated_cubics > 0);
            binding.cubic_cap = 6000;
            binding.style_cap = 6002;
            sf_engine_bind_shared_buffers(e, binding);
            let full = sf_engine_prepare_next_bake(e);
            assert_eq!(full.slot_index, small.slot_index);
            assert_eq!(full.truncated_cubics, 0);
            assert_eq!(full.style_count, 5002);
            assert_eq!(full.cubic_count, 5000);
            sf_engine_bind_shared_buffers(e, SFSharedBuffers::default());
            assert!((*e).shared.cubic_ptr.is_null());
            assert_eq!(sf_engine_clear_page(e), 5000);
            assert!((*e).tile_manager.is_empty());
            sf_engine_destroy(e);
        }
    }

    #[test]
    fn secondary_views_never_consume_input_or_change_pages() {
        unsafe {
            let e = sf_engine_create(SFEngineConfig {
                device_id: [27; 16],
                tile_pool_capacity: 32,
                max_live_vertices: 0,
                max_compute_cubics: 0,
                max_compute_styles: 0,
            });
            assert_eq!(sf_engine_add_page(e, c"second".as_ptr(), 0, 100), 1);
            let req = SFFrameRequest {
                viewport_w: 100.,
                viewport_h: 100.,
                camera_scale: 1.,
                content_scale: 1.,
                ..Default::default()
            };
            sf_engine_step_frame(e, req);
            assert!(sf_input_push_sample(
                e,
                RawInputSample {
                    phase: SAMPLE_PHASE_BEGAN,
                    x: 5.,
                    y: 5.,
                    ..Default::default()
                }
            ));
            sf_engine_prepare_view(
                e,
                SFFrameRequest {
                    page_index: 1,
                    ..req
                },
            );
            sf_engine_project_frame(e, req);
            assert_eq!((*e).current_page_index, 0);
            assert!(!(*e).input_ring.is_empty());
            assert!(!(*e).active_in_flight);
            sf_engine_step_frame(e, req);
            assert!((*e).active_in_flight);
            sf_input_push_sample(
                e,
                RawInputSample {
                    phase: SAMPLE_PHASE_ENDED,
                    ..Default::default()
                },
            );
            sf_engine_clear_page(e);
            assert!((*e).input_ring.is_empty());
            assert!(!(*e).active_in_flight);
            assert_eq!(sf_engine_step_frame(e, req).total_strokes, 0);
            sf_engine_destroy(e);
        }
    }

    #[test]
    fn owner_guard_rejects_foreign_and_destroyed_handles() {
        let e = sf_engine_create(SFEngineConfig {
            device_id: [27; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        });
        let addr = e as usize;
        std::thread::spawn(move || unsafe {
            let foreign = addr as *mut SFEngine;
            assert_eq!(sf_engine_page_count(foreign), 0);
            assert!(!sf_input_push_sample(foreign, RawInputSample::default()));
            sf_engine_destroy(foreign);
        })
        .join()
        .unwrap();
        unsafe {
            assert_eq!(sf_engine_page_count(e), 1);
            assert!(!sf_input_push_sample(
                e,
                RawInputSample {
                    x: f32::NAN,
                    ..Default::default()
                }
            ));
            sf_engine_set_brush_ex(
                e,
                0,
                0,
                0,
                0,
                0,
                f32::INFINITY,
                f32::NAN,
                false,
                false,
                false,
            );
            assert!((*e).brush.alpha.is_finite() && (*e).brush.base_width.is_finite());
            sf_engine_destroy(e);
            assert_eq!(sf_engine_page_count(e), 0);
        }
    }

    #[test]
    fn stale_background_compaction_cannot_replace_newer_edits() {
        let dir = std::env::temp_dir().join(format!("sf_async_compact_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = CString::new(dir.join("journal.wal").to_str().unwrap()).unwrap();
        let cfg = SFEngineConfig {
            device_id: [77; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, path.as_ptr(), c"background".as_ptr()));
            (*e).compact_retry_bytes = 1;
            for i in 0..10 {
                let raw = CString::new(format!("{{\"v\":{i}}}")).unwrap();
                assert!(sf_engine_set_page_overlay(e, 0, raw.as_ptr()));
            }
            assert!(sf_wal_flush_interactive(e));
            assert!((*e).compaction.is_some());
            assert!(sf_engine_set_page_overlay(e, 0, c"{\"v\":99}".as_ptr()));
            assert!(sf_wal_flush(e));
            sf_engine_destroy(e);
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, path.as_ptr(), c"background".as_ptr()));
            assert_eq!((&*e).doc.pages[0].overlay_json, "{\"v\":99}");
            sf_engine_destroy(e);
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn compact_wal_preserves_backup_and_reopens() {
        let dir = std::env::temp_dir().join(format!("sf_compact_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("data.wal");
        let cpath = CString::new(path.to_str().unwrap()).unwrap();
        let cfg = SFEngineConfig {
            device_id: [22; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, cpath.as_ptr(), c"compact".as_ptr()));
            for i in 0..10 {
                let json = CString::new(format!(
                    "{{\"v\":{},\"data\":\"{}\"}}",
                    i,
                    "a".repeat(900_000)
                ))
                .unwrap();
                assert!(sf_engine_set_page_overlay(e, 0, json.as_ptr()));
            }
            assert!(sf_wal_flush(e));
            assert!(path.metadata().unwrap().len() < 2_000_000);
            assert!(
                dir.join("data.wal.precompact-backup")
                    .metadata()
                    .unwrap()
                    .len()
                    > 8_000_000
            );
            sf_engine_destroy(e);
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, cpath.as_ptr(), c"compact".as_ptr()));
            assert!((&*e).doc.pages[0].overlay_json.starts_with("{\"v\":9"));
            sf_engine_destroy(e);
        }
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn notebook_isolation_overlay_duplicate_delete_and_merge_recover() {
        let dir = std::env::temp_dir().join(format!("sf_isolation_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = |s: &str| CString::new(dir.join(s).to_str().unwrap()).unwrap();
        let a = path("a.wal");
        let b = path("b.wal");
        let transfer = path("transfer.wal");
        let cfg = SFEngineConfig {
            device_id: [42; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, a.as_ptr(), c"book".as_ptr()));
            assert!(sf_engine_set_page_overlay(
                e,
                0,
                c"{\"items\":[1,2]}".as_ptr()
            ));
            assert_eq!(sf_engine_duplicate_page(e, 0, c"copy".as_ptr()), 1);
            assert!(sf_wal_flush(e));
            let need = sf_wal_export_bytes(e, core::ptr::null_mut(), 0);
            let mut bytes = vec![0u8; need];
            assert_eq!(
                sf_wal_export_bytes(e, bytes.as_mut_ptr(), bytes.len()),
                need
            );
            let revision = sf_wal_revision(e);
            assert_eq!(sf_wal_merge_bytes(e, bytes.as_ptr(), bytes.len()), 0);
            assert_eq!(sf_wal_revision(e), revision);
            let last = bytes.len() - 1;
            bytes[last] ^= 1;
            assert_eq!(sf_wal_merge_bytes(e, bytes.as_ptr(), bytes.len()), 0);
            assert_eq!(sf_wal_revision(e), revision);
            assert!(sf_wal_export_file(e, transfer.as_ptr()));
            assert!(sf_wal_open(e, b.as_ptr(), c"book".as_ptr()));
            assert_eq!((*e).doc.pages.len(), 1);
            assert_eq!((&(*e).doc.pages)[0].overlay_json, "{}");
            assert!(sf_wal_merge_file(e, transfer.as_ptr()) > 0);
            assert_eq!((*e).doc.pages.len(), 2);
            assert_eq!((&(*e).doc.pages)[1].overlay_json, r#"{"items":[1,2]}"#);
            assert!(sf_engine_delete_page(e, 1));
            assert!(sf_wal_flush(e));
            sf_engine_destroy(e);
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, b.as_ptr(), c"book".as_ptr()));
            assert_eq!((*e).doc.pages.len(), 1);
            assert_eq!((&(*e).doc.pages)[0].overlay_json, r#"{"items":[1,2]}"#);
            assert!(!sf_wal_open(e, a.as_ptr(), c"wrong-book".as_ptr()));
            assert_eq!((*e).doc.pages.len(), 1);
            sf_engine_destroy(e);
        }
        let _ = std::fs::remove_dir_all(dir);
    }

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
            // 2 points with cubic subdivision + start/end round caps -> even count >= 8
            assert!(out1.live_vertex_count >= 8 && out1.live_vertex_count.is_multiple_of(2));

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
            // Zero-blink handoff: committed stroke stays alive in Layer A until its tile finishes baking.
            assert_eq!(out2.active_stroke_in_flight, 1);
            assert!(out2.live_vertex_count > 0);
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
            assert!((&*eng).pending_bake_strokes.is_empty());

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

    #[test]
    fn ffi_sparse_tiles_and_all_15_tools() {
        let cfg = SFEngineConfig {
            device_id: [0x44; 16],
            tile_pool_capacity: 64,
            max_live_vertices: 2048,
            max_compute_cubics: 2048,
            max_compute_styles: 256,
        };
        let eng = sf_engine_create(cfg);
        let mut live_verts = vec![LiveStrokeVertex::default(); 2048];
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

            // Empty page must NOT allocate or bake any static-ink tiles!
            let empty_frame = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 1190.0,
                    viewport_h: 1684.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    ..Default::default()
                },
            );
            assert_eq!(empty_frame.has_pending_bake, 0);
            assert_eq!((&*eng).tile_manager.len(), 0);

            // Draw a geometry RECT (tool = 6) with dashed flag.
            sf_engine_set_brush_ex(eng, 6, 0, 1, 0, 0xFF2563EB, 3.0, 1.0, true, false, false);
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 100.0,
                    y: 100.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_BEGAN,
                    timestamp_ns: 1_000_000,
                    ..Default::default()
                }
            ));
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 200.0,
                    y: 200.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_MOVED,
                    timestamp_ns: 5_000_000,
                    ..Default::default()
                }
            ));
            let geo_preview = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 1024.0,
                    viewport_h: 768.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    ..Default::default()
                },
            );
            assert!(geo_preview.live_vertex_count > 4);
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 200.0,
                    y: 200.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_ENDED,
                    timestamp_ns: 10_000_000,
                    ..Default::default()
                }
            ));
            let after_geo = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 1024.0,
                    viewport_h: 768.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    ..Default::default()
                },
            );
            assert_eq!(after_geo.total_strokes, 1);
            assert_eq!(after_geo.has_pending_bake, 1);
            // Zero-blink pen-up: committed stroke remains in Layer A until tile ready.
            assert!(after_geo.live_vertex_count > 0);

            // Lasso select the rect (tool = 11), translate, check bounds, delete.
            sf_engine_set_brush(eng, 11, 0, 0xFF000000, 2.0, 1.0);
            for (i, &(x, y)) in [(50.0, 50.0), (260.0, 50.0), (260.0, 260.0), (50.0, 260.0)]
                .iter()
                .enumerate()
            {
                let phase = match i {
                    0 => SAMPLE_PHASE_BEGAN,
                    3 => SAMPLE_PHASE_ENDED,
                    _ => SAMPLE_PHASE_MOVED,
                };
                assert!(sf_input_push_sample(
                    eng,
                    RawInputSample {
                        x,
                        y,
                        phase,
                        timestamp_ns: 20_000_000 + i as u64 * 1_000_000,
                        ..Default::default()
                    }
                ));
            }
            let _ = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 1024.0,
                    viewport_h: 768.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    timestamp_ns: 25_000_000,
                    ..Default::default()
                },
            );
            let mut bounds = [0.0f32; 4];
            assert_eq!(sf_engine_selection_bounds(eng, bounds.as_mut_ptr()), 1);
            assert_eq!(sf_engine_translate_selection(eng, 50.0, 25.0), 1);
            let mut moved_bounds = [0.0f32; 4];
            assert_eq!(
                sf_engine_selection_bounds(eng, moved_bounds.as_mut_ptr()),
                1
            );
            assert!((moved_bounds[0] - (bounds[0] + 50.0)).abs() < 1e-3);
            assert!(sf_engine_undo(eng));
            let mut undone = [0.0; 4];
            sf_engine_selection_bounds(eng, undone.as_mut_ptr());
            assert!((undone[0] - bounds[0]).abs() < 1e-3);
            assert!(sf_engine_redo(eng));
            assert_eq!(sf_engine_delete_selection(eng), 1);
            assert_eq!((&*eng).live_stroke_count, 0);

            // Switch to Laser (tool = 3) -> ephemeral trail, zero persisted strokes.
            sf_engine_set_brush(eng, 3, 0, 0xFFFF0000, 4.0, 1.0);
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 10.0,
                    y: 10.0,
                    phase: SAMPLE_PHASE_BEGAN,
                    timestamp_ns: 100_000_000,
                    ..Default::default()
                }
            ));
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 90.0,
                    y: 90.0,
                    phase: SAMPLE_PHASE_MOVED,
                    timestamp_ns: 110_000_000,
                    ..Default::default()
                }
            ));
            let laser_out = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 1024.0,
                    viewport_h: 768.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    timestamp_ns: 120_000_000,
                    ..Default::default()
                },
            );
            assert!(laser_out.live_vertex_count >= 4);
            assert_eq!(laser_out.total_strokes, 0);

            // Canvas mode + page lifecycle helpers.
            sf_engine_set_canvas_mode(eng, 1);
            assert_eq!((&*eng).doc.mode, CanvasMode::Infinite);
            let p1 = sf_engine_add_page(eng, c"extra-page".as_ptr(), 2, 80);
            assert_eq!(p1, 1);
            assert_eq!(sf_engine_page_count(eng), 2);
            let mut st_u8 = 0u8;
            let mut op_u8 = 0u8;
            assert!(sf_engine_page_paper_info(eng, 1, &mut st_u8, &mut op_u8));
            assert_eq!(st_u8, 2);
            assert_eq!(op_u8, 80);
            assert!(sf_engine_delete_page(eng, 1));
            assert_eq!(sf_engine_page_count(eng), 1);

            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn ffi_multitile_pending_handoff_and_zero_white_flash() {
        let cfg = SFEngineConfig {
            device_id: [0x55; 16],
            tile_pool_capacity: 64,
            max_live_vertices: 2048,
            max_compute_cubics: 2048,
            max_compute_styles: 256,
        };
        let eng = sf_engine_create(cfg);
        let mut live_verts = vec![LiveStrokeVertex::default(); 2048];
        let mut cubics = vec![GpuCubicSegment::default(); 2048];
        let mut styles = vec![GpuStyleRecord::default(); 256];
        let mut visible_out = [GpuTileDescriptor::default(); 16];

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

            // Draw a stroke spanning two LOD 1 tiles (extent 256): x = 120 -> 380.
            // Include MOVED samples because `SAMPLE_PHASE_ENDED` commits accumulated points.
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 120.0,
                    y: 80.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_BEGAN,
                    timestamp_ns: 1_000_000,
                    ..Default::default()
                }
            ));
            for i in 1..=6 {
                assert!(sf_input_push_sample(
                    eng,
                    RawInputSample {
                        x: 120.0 + i as f32 * 50.0,
                        y: 80.0,
                        force: 0.7,
                        phase: SAMPLE_PHASE_MOVED,
                        timestamp_ns: 1_000_000 + i as u64 * 1_000_000,
                        ..Default::default()
                    }
                ));
            }
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 420.0,
                    y: 80.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_ENDED,
                    timestamp_ns: 8_000_000,
                    ..Default::default()
                }
            ));
            let frame1 = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 600.0,
                    viewport_h: 400.0,
                    camera_scale: 1.0,
                    content_scale: 2.0, // target_lod = 1 (extent = 256)
                    timestamp_ns: 10_000_000,
                    ..Default::default()
                },
            );
            assert_eq!(frame1.target_lod, 1);
            assert_eq!(frame1.has_pending_bake, 1);
            assert_eq!(frame1.active_stroke_in_flight, 1);
            assert!(sf_engine_has_pending_bake(eng));
            assert_eq!((&*eng).pending_bake_strokes.len(), 1);

            // Bake first tile only: stroke MUST remain in pending_bake_strokes!
            let b1 = sf_engine_prepare_next_bake(eng);
            assert_eq!(b1.has_work, 1);
            assert!(sf_engine_has_pending_bake(eng));
            sf_engine_mark_tile_ready(
                eng,
                b1.page_index,
                LAYER_STATIC_INK,
                b1.lod_level,
                b1.tile_x,
                b1.tile_y,
            );
            assert_eq!((&*eng).pending_bake_strokes.len(), 1);

            let slow = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 600.,
                    viewport_h: 400.,
                    camera_scale: 1.,
                    content_scale: 2.,
                    timestamp_ns: 11_000_000_000,
                    ..Default::default()
                },
            );
            assert!(
                slow.live_vertex_count > 0,
                "elapsed time is not proof of GPU completion"
            );
            let mut count = 0;
            let draws = sf_engine_live_draws(eng, &mut count);
            assert_eq!(count, 1);
            assert_eq!((*draws).world_extent, 256.);
            assert_ne!((*draws).world_origin[0], b1.tile_world_origin[0]);

            // Bake second tile: once BOTH overlapping tiles are ready, stroke hands off cleanly.
            let b2 = sf_engine_prepare_next_bake(eng);
            assert_eq!(b2.has_work, 1);
            sf_engine_mark_tile_ready(
                eng,
                b2.page_index,
                LAYER_STATIC_INK,
                b2.lod_level,
                b2.tile_x,
                b2.tile_y,
            );
            assert_eq!((&*eng).pending_bake_strokes.len(), 0);
            assert!(!sf_engine_has_pending_bake(eng));

            // Confirm both tiles are visible.
            let vis_before = sf_engine_collect_visible_tiles(
                eng,
                0,
                LAYER_STATIC_INK,
                0.0,
                0.0,
                600.0,
                400.0,
                1,
                visible_out.as_mut_ptr(),
                16,
            );
            assert_eq!(vis_before, 2);

            // Draw another stroke overlapping tile (0,0) -> invalidates tile (0,0).
            // Old baked content on tile (0,0) MUST still be returned by collect_visible_tiles (zero white flash)!
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 100.0,
                    y: 120.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_BEGAN,
                    timestamp_ns: 20_000_000,
                    ..Default::default()
                }
            ));
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 180.0,
                    y: 140.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_ENDED,
                    timestamp_ns: 25_000_000,
                    ..Default::default()
                }
            ));
            let _ = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 600.0,
                    viewport_h: 400.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    timestamp_ns: 30_000_000,
                    ..Default::default()
                },
            );
            assert!(sf_engine_has_pending_bake(eng));
            let vis_during_rebake = sf_engine_collect_visible_tiles(
                eng,
                0,
                LAYER_STATIC_INK,
                0.0,
                0.0,
                600.0,
                400.0,
                1,
                visible_out.as_mut_ptr(),
                16,
            );
            assert_eq!(vis_during_rebake, 2);

            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn ffi_precision_eraser_cancelled_restores_original() {
        let dir = std::env::temp_dir().join(format!("sf_cancel_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("test.sfwal");
        let path = CString::new(file.to_str().unwrap()).unwrap();
        unsafe {
            let e = sf_engine_create(SFEngineConfig {
                device_id: [5; 16],
                tile_pool_capacity: 64,
                max_live_vertices: 1024,
                max_compute_cubics: 1024,
                max_compute_styles: 128,
            });
            assert!(sf_wal_open(e, path.as_ptr(), c"cancel".as_ptr()));
            let send = |phase, x, t| {
                assert!(sf_input_push_sample(
                    e,
                    RawInputSample {
                        phase,
                        x,
                        y: 100.,
                        force: 0.7,
                        timestamp_ns: t,
                        ..Default::default()
                    }
                ));
                sf_engine_step_frame(
                    e,
                    SFFrameRequest {
                        viewport_w: 800.,
                        viewport_h: 600.,
                        camera_scale: 1.,
                        content_scale: 2.,
                        timestamp_ns: t,
                        ..Default::default()
                    },
                )
            };
            send(SAMPLE_PHASE_BEGAN, 100., 1_000_000);
            send(SAMPLE_PHASE_ENDED, 300., 10_000_000);
            sf_engine_set_brush_ex(e, 10, 0, 1, 1, 0xFF000000, 8., 1., false, false, false);
            let count = || {
                assert!(sf_wal_flush(e));
                recover_wal(&file, false).unwrap().records.len()
            };
            let before = count();
            let seq = sf_engine_undo_push_seq(e);
            let original = (&*e).doc.pages[0].strokes[0].id.clone();
            let out = send(SAMPLE_PHASE_BEGAN, 160., 20_000_000);
            assert_eq!(out.eraser_active, 1);
            assert_eq!(out.total_strokes, 2);
            assert_eq!(send(SAMPLE_PHASE_MOVED, 240., 21_000_000).hover_x, 240.);
            assert_eq!(count(), before);
            let out = send(SAMPLE_PHASE_CANCELLED, 240., 22_000_000);
            assert_eq!((out.eraser_active, out.total_strokes), (0, 1));
            assert_eq!((&*e).doc.pages[0].strokes.len(), 1);
            assert!((&*e).stroke_id_to_spatial.contains_key(&original));
            assert_eq!(sf_engine_undo_push_seq(e), seq);
            assert_eq!(count(), before);
            send(SAMPLE_PHASE_BEGAN, 100., 30_000_000);
            for i in 1..=20 {
                let out = send(
                    SAMPLE_PHASE_MOVED,
                    100. + i as f32 * 10.,
                    30_000_000 + i * 1_000_000,
                );
                assert_eq!(out.eraser_active, 1);
                if i == 20 {
                    assert_eq!(out.total_strokes, 0)
                }
            }
            assert_eq!(count(), before);
            assert_eq!(send(SAMPLE_PHASE_ENDED, 300., 51_000_000).eraser_active, 0);
            assert_eq!(count(), before + 1);
            assert!(sf_engine_undo(e));
            assert_eq!((&*e).live_stroke_count, 1);
            assert!(sf_engine_redo(e));
            assert_eq!((&*e).live_stroke_count, 0);
            sf_engine_destroy(e);
        }
        let _ = std::fs::remove_file(file);
        let _ = std::fs::remove_dir(dir);
    }

    #[test]
    fn ffi_eraser_stroke_and_precision_wal_undo_redo() {
        let dir = std::env::temp_dir().join(format!("sf_ffi_eraser_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let wal_file = dir.join("eraser.sfwal");
        let wal_c = CString::new(wal_file.to_str().unwrap()).unwrap();

        let cfg = SFEngineConfig {
            device_id: [0x66; 16],
            tile_pool_capacity: 64,
            max_live_vertices: 1024,
            max_compute_cubics: 1024,
            max_compute_styles: 128,
        };

        unsafe {
            let eng = sf_engine_create(cfg);
            assert!(sf_wal_open(eng, wal_c.as_ptr(), c"nb-eraser".as_ptr()));

            // Draw a horizontal stroke with multiple points for precision splitting.
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 100.0,
                    y: 100.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_BEGAN,
                    timestamp_ns: 1_000_000,
                    ..Default::default()
                }
            ));
            for i in 1..10 {
                assert!(sf_input_push_sample(
                    eng,
                    RawInputSample {
                        x: 100.0 + i as f32 * 15.0,
                        y: 100.0,
                        force: 0.7,
                        phase: SAMPLE_PHASE_MOVED,
                        timestamp_ns: 1_000_000 + i as u64 * 1_000_000,
                        ..Default::default()
                    }
                ));
            }
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 250.0,
                    y: 100.0,
                    force: 0.7,
                    phase: SAMPLE_PHASE_ENDED,
                    timestamp_ns: 12_000_000,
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
                    timestamp_ns: 15_000_000,
                    ..Default::default()
                },
            );
            assert_eq!((&*eng).live_stroke_count, 1);

            // EraserMode::Stroke (tool = 10, eraser_mode = 0): must erase stroke, never add eraser stroke.
            sf_engine_set_brush_ex(eng, 10, 0, 1, 0, 0xFF000000, 6.0, 1.0, false, false, false);
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 175.0,
                    y: 100.0,
                    phase: SAMPLE_PHASE_BEGAN,
                    timestamp_ns: 20_000_000,
                    ..Default::default()
                }
            ));
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 180.0,
                    y: 100.0,
                    phase: SAMPLE_PHASE_ENDED,
                    timestamp_ns: 25_000_000,
                    ..Default::default()
                }
            ));
            let erased_out = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 800.0,
                    viewport_h: 600.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    timestamp_ns: 30_000_000,
                    ..Default::default()
                },
            );
            assert_eq!(erased_out.total_strokes, 0);
            assert_eq!((&*eng).doc.pages[0].strokes.len(), 1);
            assert!((&*eng).doc.pages[0].strokes[0].is_deleted);

            // Undo brings the stroke back; precision eraser splits it into 2 surviving fragments.
            assert!(sf_engine_undo(eng));
            assert_eq!((&*eng).live_stroke_count, 1);

            sf_engine_set_brush_ex(eng, 10, 0, 1, 1, 0xFF000000, 4.0, 1.0, false, false, false);
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 175.0,
                    y: 100.0,
                    phase: SAMPLE_PHASE_BEGAN,
                    timestamp_ns: 40_000_000,
                    ..Default::default()
                }
            ));
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 175.0,
                    y: 100.0,
                    phase: SAMPLE_PHASE_ENDED,
                    timestamp_ns: 45_000_000,
                    ..Default::default()
                }
            ));
            let split_out = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 800.0,
                    viewport_h: 600.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    timestamp_ns: 50_000_000,
                    ..Default::default()
                },
            );
            assert_eq!(split_out.total_strokes, 2);
            assert_eq!(split_out.eraser_active, 0);
            assert!(sf_engine_undo(eng));
            assert_eq!((&*eng).live_stroke_count, 1);
            assert!(sf_engine_redo(eng));
            assert_eq!((&*eng).live_stroke_count, 2);
            assert!(sf_wal_flush(eng));
            sf_engine_destroy(eng);

            // Reopen from WAL and confirm 2 surviving split fragments persisted.
            let eng2 = sf_engine_create(cfg);
            assert!(sf_wal_open(eng2, wal_c.as_ptr(), c"nb-eraser".as_ptr()));
            assert_eq!((&*eng2).live_stroke_count, 2);
            sf_engine_destroy(eng2);
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn ffi_can_undo_redo_and_scale_duplicate_selection() {
        let dir = std::env::temp_dir().join(format!(
            "sf_sel_test_{}_{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let _ = std::fs::create_dir_all(&dir);
        let wal_path = dir.join("sel.sfwal");
        let wal_c = CString::new(wal_path.to_str().unwrap()).unwrap();
        let cfg = SFEngineConfig {
            device_id: [0x22; 16],
            tile_pool_capacity: 64,
            max_live_vertices: 8192,
            max_compute_cubics: 4096,
            max_compute_styles: 256,
        };

        unsafe {
            let eng = sf_engine_create(cfg);
            assert!(sf_wal_open(eng, wal_c.as_ptr(), c"nb-sel".as_ptr()));
            assert!(!sf_engine_can_undo(eng));
            assert!(!sf_engine_can_redo(eng));

            // Draw one stroke from (100, 100) to (200, 100)
            sf_engine_set_brush(eng, 0, 0, 0xFF000000, 4.0, 1.0);
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 100.0,
                    y: 100.0,
                    phase: SAMPLE_PHASE_BEGAN,
                    timestamp_ns: 1_000_000,
                    ..Default::default()
                }
            ));
            assert!(sf_input_push_sample(
                eng,
                RawInputSample {
                    x: 200.0,
                    y: 100.0,
                    phase: SAMPLE_PHASE_ENDED,
                    timestamp_ns: 10_000_000,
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
                    timestamp_ns: 15_000_000,
                    ..Default::default()
                },
            );
            assert!(sf_engine_can_undo(eng));
            assert!(!sf_engine_can_redo(eng));

            // Select stroke and verify scale + duplicate + undo/redo round-trip
            let id = (&*eng).doc.pages[0].strokes[0].id.clone();
            (&mut *eng).selected_stroke_ids.insert(id);
            let mut b0 = [0.0f32; 4];
            assert_eq!(sf_engine_selection_bounds(eng, b0.as_mut_ptr()), 1);
            let w0 = b0[2] - b0[0];

            assert_eq!(sf_engine_scale_selection(eng, 2.0), 1);
            let mut b1 = [0.0f32; 4];
            assert_eq!(sf_engine_selection_bounds(eng, b1.as_mut_ptr()), 1);
            let w1 = b1[2] - b1[0];
            assert!(w1 > w0 * 1.8);

            // Undo scale -> width returns near original
            assert!(sf_engine_undo(eng));
            assert!(sf_engine_can_redo(eng));
            let mut b2 = [0.0f32; 4];
            assert_eq!(sf_engine_selection_bounds(eng, b2.as_mut_ptr()), 1);
            assert!((b2[2] - b2[0] - w0).abs() < 1.0);

            // Redo scale
            assert!(sf_engine_redo(eng));
            assert!(!sf_engine_can_redo(eng));

            // Duplicate selection -> 2 live strokes, undo -> 1, redo -> 2
            assert_eq!(sf_engine_duplicate_selection(eng, 24.0, 24.0), 1);
            assert_eq!((&*eng).live_stroke_count, 2);
            assert!(sf_engine_undo(eng));
            assert_eq!((&*eng).live_stroke_count, 1);
            assert!(sf_engine_redo(eng));
            assert_eq!((&*eng).live_stroke_count, 2);

            sf_engine_destroy(eng);
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn stale_compact_tmp_is_removed_on_open_and_flush() {
        let dir = std::env::temp_dir().join(format!("sf_stale_tmp_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("data.wal");
        let tmp = dir.join("data.wal.compact-tmp");
        let cpath = CString::new(path.to_str().unwrap()).unwrap();
        let cfg = SFEngineConfig {
            device_id: [23; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            // 1. Stale `.compact-tmp` present on `sf_wal_open` must be removed.
            std::fs::write(&tmp, b"partial-stale").unwrap();
            let e = sf_engine_create(cfg);
            assert!(sf_wal_open(e, cpath.as_ptr(), c"stale".as_ptr()));
            assert!(!tmp.exists());

            // 2. Stale `.compact-tmp` created before compaction in `sf_wal_flush` must not wedge flush.
            for i in 0..10 {
                let json = CString::new(format!(
                    "{{\"v\":{},\"data\":\"{}\"}}",
                    i,
                    "b".repeat(900_000)
                ))
                .unwrap();
                assert!(sf_engine_set_page_overlay(e, 0, json.as_ptr()));
            }
            std::fs::write(&tmp, b"interrupted-tmp").unwrap();
            assert!(sf_wal_flush(e));
            assert!(!tmp.exists());
            assert!(path.metadata().unwrap().len() < 2_000_000);
            sf_engine_destroy(e);
        }
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn highlighter_snap_preserves_highlighter_width() {
        let cfg = SFEngineConfig {
            device_id: [24; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng = sf_engine_create(cfg);
            let width = 10.0_f32;
            sf_engine_set_brush(eng, ToolType::Highlighter as u8, 0, 0xFFFFEB3B, width, 0.45);
            (&mut *eng).active_in_flight = true;
            for i in 0..12 {
                (&mut *eng)
                    .active_stroke
                    .real_points
                    .push(sf_ink::curve_fit::ActivePoint {
                        x: i as f32 * 10.0,
                        y: 50.0,
                        force: 0.5,
                        altitude: core::f32::consts::FRAC_PI_2,
                        azimuth_x: 1.0,
                        azimuth_y: 0.0,
                        estimation_index: 0,
                        timestamp_ns: i as u64 * 4_166_667,
                        speed: 0.0,
                    });
            }
            assert_eq!(sf_engine_snap_active_stroke(eng, 1_000_000), 1);
            let st = &(&*eng).doc.pages[0].strokes[0];
            let expected_hw = width * 1.9;
            assert!((st.points[0].half_width - expected_hw).abs() < 1e-3);
            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn triangle_snap_subdivides_edges_for_crisp_corners() {
        let cfg = SFEngineConfig {
            device_id: [25; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng = sf_engine_create(cfg);
            sf_engine_set_brush(eng, ToolType::Pen as u8, 0, 0xFF000000, 3.0, 1.0);
            (&mut *eng).active_in_flight = true;
            let push = |eng: *mut SFEngine, x: f32, y: f32| {
                (&mut *eng)
                    .active_stroke
                    .real_points
                    .push(sf_ink::curve_fit::ActivePoint {
                        x,
                        y,
                        force: 0.5,
                        altitude: core::f32::consts::FRAC_PI_2,
                        azimuth_x: 1.0,
                        azimuth_y: 0.0,
                        estimation_index: 0,
                        timestamp_ns: 0,
                        speed: 0.0,
                    });
            };
            for i in 0..6 {
                push(eng, i as f32 * 20.0, 100.0);
            }
            for i in 0..6 {
                let t = i as f32 / 5.0;
                push(eng, 100.0 - t * 50.0, 100.0 - t * 90.0);
            }
            for i in 0..6 {
                let t = i as f32 / 5.0;
                push(eng, 50.0 - t * 50.0, 10.0 + t * 90.0);
            }
            assert_eq!(sf_engine_snap_active_stroke(eng, 2_000_000), 4);
            let st = &(&*eng).doc.pages[0].strokes[0];
            assert!(st.points.len() > 12, "expected subdivided triangle edges");
            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn rect_lasso_hits_intersecting_stroke_and_skips_outside() {
        let cfg = SFEngineConfig {
            device_id: [31; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng = sf_engine_create(cfg);
            let mut inside = InkStroke {
                id: "s-in".into(),
                tool: ToolType::Pen,
                color_argb: 0xFF000000,
                width: 3.0,
                alpha: 255,
                points: vec![
                    StrokePoint::new(10.0, 10.0, 0.5, 1.0),
                    StrokePoint::new(120.0, 120.0, 0.5, 1.0),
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
            let mut outside = inside.clone();
            outside.id = "s-out".into();
            outside.points = vec![
                StrokePoint::new(300.0, 300.0, 0.5, 1.0),
                StrokePoint::new(360.0, 360.0, 0.5, 1.0),
            ];
            let eng_ref = &mut *eng;
            eng_ref.doc.pages[0].strokes.push(inside.clone());
            eng_ref.doc.pages[0].strokes.push(outside.clone());
            eng_ref.rebuild_spatial_index();

            sf_engine_set_lasso_mode(eng, 1);
            sf_engine_set_brush(eng, ToolType::Lasso as u8, 0, 0xFF000000, 2.0, 1.0);
            let feed = |phase: u8, x: f32, y: f32, ts: u64| {
                sf_input_push_sample(
                    eng,
                    RawInputSample {
                        x,
                        y,
                        force: 0.5,
                        phase,
                        timestamp_ns: ts,
                        ..Default::default()
                    },
                );
            };
            feed(SAMPLE_PHASE_BEGAN, 50.0, 50.0, 1_000_000);
            feed(SAMPLE_PHASE_MOVED, 150.0, 150.0, 2_000_000);
            feed(SAMPLE_PHASE_ENDED, 150.0, 150.0, 3_000_000);
            let _ = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 800.0,
                    viewport_h: 600.0,
                    content_scale: 2.0,
                    camera_offset_x: 0.0,
                    camera_offset_y: 0.0,
                    camera_scale: 1.0,
                    page_index: 0,
                    timestamp_ns: 3_000_000,
                },
            );
            assert!(eng_ref.selected_stroke_ids.contains("s-in"));
            assert!(!eng_ref.selected_stroke_ids.contains("s-out"));
            assert!(eng_ref.lasso_polygon.is_empty());
            assert!(eng_ref.lasso_rect_origin.is_none());
            // Keep unused mut clean
            let _ = (&mut inside, &mut outside);
            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn selection_preview_commit_is_single_atomic_undo_and_cancel_restores() {
        let cfg = SFEngineConfig {
            device_id: [32; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng = sf_engine_create(cfg);
            let st = InkStroke {
                id: "s-prev".into(),
                tool: ToolType::Pen,
                color_argb: 0xFF000000,
                width: 4.0,
                alpha: 255,
                points: vec![
                    StrokePoint::new(100.0, 100.0, 0.5, 1.0),
                    StrokePoint::new(200.0, 150.0, 0.5, 1.0),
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
            let eng_ref = &mut *eng;
            eng_ref.doc.pages[0].strokes.push(st);
            eng_ref.rebuild_spatial_index();
            eng_ref.selected_stroke_ids.insert("s-prev".into());

            // Cancel path leaves data and undo stack untouched.
            assert_eq!(sf_engine_begin_selection_transform(eng), 1);
            assert_eq!(
                sf_engine_preview_selection_transform(eng, 20.0, 30.0, 1.5, 100.0, 100.0),
                1
            );
            assert_eq!(sf_engine_commit_selection_transform(eng, true), 1);
            assert!(!sf_engine_can_undo(eng));
            assert!((eng_ref.doc.pages[0].strokes[0].points[0].x - 100.0).abs() < 1e-3);

            // Commit path after multiple previews pushes exactly ONE atomic undo entry.
            assert_eq!(sf_engine_begin_selection_transform(eng), 1);
            assert_eq!(
                sf_engine_preview_selection_transform(eng, 10.0, 0.0, 1.2, 100.0, 100.0),
                1
            );
            assert_eq!(
                sf_engine_preview_selection_transform(eng, 40.0, -20.0, 2.0, 100.0, 100.0),
                1
            );
            assert_eq!(sf_engine_commit_selection_transform(eng, false), 1);
            let p0 = eng_ref.doc.pages[0].strokes[0].points[0];
            let p1 = eng_ref.doc.pages[0].strokes[0].points[1];
            assert!((p0.x - 140.0).abs() < 1e-3 && (p0.y - 80.0).abs() < 1e-3);
            assert!((p1.x - 340.0).abs() < 1e-3 && (p1.y - 180.0).abs() < 1e-3);

            assert!(sf_engine_undo(eng));
            assert!(!sf_engine_can_undo(eng));
            let u0 = eng_ref.doc.pages[0].strokes[0].points[0];
            let u1 = eng_ref.doc.pages[0].strokes[0].points[1];
            assert!((u0.x - 100.0).abs() < 1e-2 && (u0.y - 100.0).abs() < 1e-2);
            assert!((u1.x - 200.0).abs() < 1e-2 && (u1.y - 150.0).abs() < 1e-2);

            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn test_b3_transform_writes_back_stroke_version() {
        let cfg = SFEngineConfig {
            device_id: [33; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng = sf_engine_create(cfg);
            let eng_ref = &mut *eng;
            let st = InkStroke {
                id: "s-ver".into(),
                tool: ToolType::Pen,
                color_argb: 0xFF112233,
                width: 3.0,
                alpha: 255,
                points: vec![
                    StrokePoint::new(100.0, 100.0, 0.5, 1.5),
                    StrokePoint::new(200.0, 150.0, 0.5, 1.5),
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
            eng_ref.doc.pages[0].strokes.push(st);
            eng_ref.rebuild_spatial_index();
            eng_ref.selected_stroke_ids.insert("s-ver".into());

            let v0 = eng_ref.doc.pages[0].strokes[0].version;
            assert_eq!(sf_engine_translate_selection(eng, 10.0, 5.0), 1);
            let v1 = eng_ref.doc.pages[0].strokes[0].version;
            assert!(
                v1 > v0,
                "translate must bump in-memory stroke.version ({v1} > {v0})"
            );

            assert_eq!(sf_engine_scale_selection(eng, 1.5), 1);
            let v2 = eng_ref.doc.pages[0].strokes[0].version;
            assert!(
                v2 > v1,
                "scale must bump in-memory stroke.version ({v2} > {v1})"
            );

            assert_eq!(sf_engine_begin_selection_transform(eng), 1);
            assert_eq!(
                sf_engine_preview_selection_transform(eng, 5.0, 5.0, 1.1, 100.0, 100.0),
                1
            );
            assert_eq!(sf_engine_commit_selection_transform(eng, false), 1);
            let v3 = eng_ref.doc.pages[0].strokes[0].version;
            assert!(
                v3 > v2,
                "commit_selection_transform must bump version ({v3} > {v2})"
            );

            assert!(sf_engine_undo(eng));
            let v4 = eng_ref.doc.pages[0].strokes[0].version;
            assert!(
                v4 > v3,
                "undo must bump in-memory stroke.version ({v4} > {v3})"
            );

            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn test_b4_requeue_bake_reenqueues_dirty_tile() {
        let cfg = SFEngineConfig {
            device_id: [34; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng = sf_engine_create(cfg);
            sf_engine_requeue_bake(eng, 0, 0, 1, 2);
            assert!(sf_engine_has_pending_bake(eng));
            let batch = sf_engine_prepare_next_bake(eng);
            assert_ne!(batch.has_work, 0);
            assert_eq!(batch.page_index, 0);
            assert_eq!(batch.lod_level, 0);
            assert_eq!(batch.tile_x, 1);
            assert_eq!(batch.tile_y, 2);

            // Requeue again after simulated nil texture allocation.
            sf_engine_requeue_bake(eng, 0, 0, 1, 2);
            assert!(sf_engine_has_pending_bake(eng));
            let batch2 = sf_engine_prepare_next_bake(eng);
            assert_ne!(batch2.has_work, 0);
            assert_eq!(batch2.tile_x, 1);
            assert_eq!(batch2.tile_y, 2);

            // Out-of-bounds page must be ignored safely.
            sf_engine_requeue_bake(eng, 99, 0, 0, 0);
            assert!(!sf_engine_has_pending_bake(eng));

            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn v30_page_snapshot_delete_restore_survives_reopen_and_preserves_other_edits() {
        let dir = std::env::temp_dir().join(format!("sf_v30_restore_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let _ = std::fs::create_dir_all(&dir);
        let wal_path = CString::new(dir.join("nb1.sfwal").to_string_lossy().to_string()).unwrap();
        let nb_id = CString::new("nb1").unwrap();
        let cfg = SFEngineConfig {
            device_id: [51; 16],
            tile_pool_capacity: 32,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng = sf_engine_create(cfg);
            assert!(sf_wal_open(eng, wal_path.as_ptr(), nb_id.as_ptr()));
            let p2 = CString::new("page-2").unwrap();
            let p3 = CString::new("page-3").unwrap();
            assert_eq!(sf_engine_add_page(eng, p2.as_ptr(), 2, 80), 1);
            assert_eq!(sf_engine_add_page(eng, p3.as_ptr(), 1, 90), 2);
            let eng_mut = &mut *eng;
            let mut stroke = InkStroke {
                id: "s-p2-1".into(),
                tool: ToolType::Pen,
                color_argb: 0xFF2563EB,
                width: 4.0,
                alpha: 255,
                points: vec![
                    StrokePoint::new(10.0, 20.0, 0.5, 0.0),
                    StrokePoint::new(50.0, 60.0, 0.8, 0.1),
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
            eng_mut.record_stroke_op("page-2", &mut stroke, 100);
            eng_mut.doc.pages[1].strokes.push(stroke);

            let snap = sf_engine_export_page_snapshot(eng, p2.as_ptr());
            assert!(snap.ok);
            let snap_str = CStr::from_ptr(snap.ptr).to_string_lossy().to_string();
            sf_string_free(snap.ptr);

            assert!(sf_engine_delete_page_by_id(eng, p2.as_ptr()));
            assert_eq!(sf_engine_page_count(eng), 2);

            // Modify page-3 before restoring page-2
            let mut other_stroke = InkStroke {
                id: "s-p3-keep".into(),
                tool: ToolType::Pen,
                color_argb: 0xFF000000,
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
            eng_mut.record_stroke_op("page-3", &mut other_stroke, 200);
            eng_mut.doc.pages[1].strokes.push(other_stroke);

            let p0_res = sf_engine_page_id(eng, 0);
            let p0_str = CStr::from_ptr(p0_res.ptr).to_string_lossy().to_string();
            sf_string_free(p0_res.ptr);
            let prev_c = CString::new(p0_str).unwrap();
            let next_c = CString::new("page-3").unwrap();
            let snap_c = CString::new(snap_str).unwrap();
            let restored_idx = sf_engine_restore_page_snapshot(
                eng,
                snap_c.as_ptr(),
                prev_c.as_ptr(),
                next_c.as_ptr(),
                1,
                false,
            );
            assert_eq!(restored_idx, 1);
            assert_eq!(sf_engine_page_count(eng), 3);
            assert!(sf_wal_flush(eng));
            sf_engine_destroy(eng);

            // Reopen from disk and confirm old tombstone did not swallow restored page or drop page-3 edit
            let eng2 = sf_engine_create(cfg);
            assert!(sf_wal_open(eng2, wal_path.as_ptr(), nb_id.as_ptr()));
            assert_eq!(sf_engine_page_count(eng2), 3);
            let e2_ref = &*eng2;
            assert_eq!(e2_ref.doc.pages[1].id, "page-2");
            assert_eq!(e2_ref.doc.pages[1].strokes.len(), 1);
            assert_eq!(e2_ref.doc.pages[2].strokes.len(), 1);
            sf_engine_destroy(eng2);
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn v30_delete_last_page_rejected_by_id() {
        let cfg = SFEngineConfig {
            device_id: [52; 16],
            tile_pool_capacity: 16,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng = sf_engine_create(cfg);
            let pid = sf_engine_page_id(eng, 0);
            assert!(pid.ok);
            assert!(!sf_engine_delete_page_by_id(eng, pid.ptr));
            assert_eq!(sf_engine_page_count(eng), 1);
            sf_string_free(pid.ptr);
            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn v30_local_delta_export_excludes_remote_and_zero_when_unchanged() {
        let dev_a = [61u8; 16];
        let dev_b = [62u8; 16];
        let cfg_a = SFEngineConfig {
            device_id: dev_a,
            tile_pool_capacity: 16,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng = sf_engine_create(cfg_a);
            let eng_mut = &mut *eng;
            // Inject a remote record from dev_b
            let remote_rec = WalRecord {
                header: OpHeader {
                    op_id: sf_protocol::crdt::OpId::new(10, DeviceId::from_bytes(dev_b), 1),
                    target_op_id: 0,
                    page_id: [1u8; 16],
                    op_kind: OP_KIND_UPSERT_PAGE,
                    payload_encoding: ENCODING_RAW,
                    flags: 0,
                },
                payload: encode_page_payload("remote-p", 1, 100, 10),
            };
            eng_mut.crdt_state.apply(remote_rec);

            let mut lc = 0u64;
            let mut ls = 0u64;
            let mut rc = 0u32;
            let empty_res = sf_wal_export_local_delta_bytes(
                eng,
                dev_a.as_ptr(),
                0,
                0,
                &mut lc,
                &mut ls,
                &mut rc,
            );
            assert_eq!(empty_res.len, 0);
            assert_eq!(rc, 0);
            sf_bytes_free(empty_res);

            // Add one local page op from dev_a
            eng_mut.record_page_op("local-p", 2, 90, 20);
            let delta = sf_wal_export_local_delta_bytes(
                eng,
                dev_a.as_ptr(),
                0,
                0,
                &mut lc,
                &mut ls,
                &mut rc,
            );
            assert!(delta.len > 64);
            assert_eq!(rc, 1);
            sf_bytes_free(delta);

            // Second export after cursor yields zero bytes
            let second = sf_wal_export_local_delta_bytes(
                eng,
                dev_a.as_ptr(),
                lc,
                ls,
                &mut lc,
                &mut ls,
                &mut rc,
            );
            assert_eq!(second.len, 0);
            assert_eq!(rc, 0);
            sf_bytes_free(second);

            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn test_bytes_result_export_and_free_exact_layout() {
        unsafe {
            let eng = sf_engine_create(SFEngineConfig {
                device_id: [11; 16],
                tile_pool_capacity: 32,
                max_live_vertices: 256,
                max_compute_cubics: 256,
                max_compute_styles: 16,
            });
            let eng_mut = &mut *eng;
            for i in 0..20 {
                eng_mut.record_page_op(&format!("p-{i}"), 2, 90, i as i64);
            }
            let dev = [11u8; 16];
            for _ in 0..100 {
                let mut lc = 0u64;
                let mut ls = 0u64;
                let mut rc = 0u32;
                let res = sf_wal_export_local_delta_bytes(
                    eng,
                    dev.as_ptr(),
                    0,
                    0,
                    &mut lc,
                    &mut ls,
                    &mut rc,
                );
                assert!(res.len > 0 && !res.ptr.is_null());
                assert_eq!(rc, 20);
                sf_bytes_free(res);
            }
            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn test_bind_shared_buffers_sanitizes_null_and_misaligned() {
        unsafe {
            let eng = sf_engine_create(SFEngineConfig {
                device_id: [12; 16],
                tile_pool_capacity: 32,
                max_live_vertices: 256,
                max_compute_cubics: 256,
                max_compute_styles: 16,
            });
            let misaligned_ptr = core::ptr::without_provenance_mut::<GpuCubicSegment>(1);
            sf_engine_bind_shared_buffers(
                eng,
                SFSharedBuffers {
                    live_vertex_ptr: ptr::null_mut(),
                    live_vertex_cap: 128,
                    _pad0: 0,
                    cubic_ptr: misaligned_ptr,
                    cubic_cap: 64,
                    _pad1: 0,
                    style_ptr: ptr::null_mut(),
                    style_cap: 16,
                    _pad2: 0,
                },
            );
            let eng_ref = &*eng;
            assert_eq!(eng_ref.shared.live_vertex_cap, 0);
            assert!(eng_ref.shared.live_vertex_ptr.is_null());
            assert_eq!(eng_ref.shared.cubic_cap, 0);
            assert!(eng_ref.shared.cubic_ptr.is_null());
            assert_eq!(eng_ref.shared.style_cap, 0);
            assert!(eng_ref.shared.style_ptr.is_null());

            let _ = sf_engine_step_frame(
                eng,
                SFFrameRequest {
                    viewport_w: 800.0,
                    viewport_h: 600.0,
                    camera_scale: 1.0,
                    content_scale: 2.0,
                    ..Default::default()
                },
            );
            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn test_selection_ffi_out_of_bounds_page_index_no_panic() {
        unsafe {
            let eng = sf_engine_create(SFEngineConfig {
                device_id: [13; 16],
                tile_pool_capacity: 32,
                max_live_vertices: 256,
                max_compute_cubics: 256,
                max_compute_styles: 16,
            });
            let eng_mut = &mut *eng;
            eng_mut.selected_stroke_ids.insert("s1".into());
            eng_mut.current_page_index = 999;

            assert_eq!(sf_engine_translate_selection(eng, 10.0, 20.0), 0);
            assert_eq!(sf_engine_scale_selection(eng, 1.5), 0);
            assert_eq!(sf_engine_duplicate_selection(eng, 10.0, 20.0), 0);
            assert_eq!(sf_engine_delete_selection(eng), 0);
            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn test_import_mathnote_v2_clamps_active_page_index() {
        unsafe {
            let eng = sf_engine_create(SFEngineConfig {
                device_id: [14; 16],
                tile_pool_capacity: 32,
                max_live_vertices: 256,
                max_compute_cubics: 256,
                max_compute_styles: 16,
            });
            let mut imported = NotebookDoc::new("nb-clamp", "T");
            imported.pages = vec![
                sf_protocol::model::NotePage::new("p1"),
                sf_protocol::model::NotePage::new("p2"),
            ];
            imported.active_page_index = 999;
            let json = CString::new(export_mathnote_v2(&imported)).unwrap();
            assert!(sf_import_mathnote_v2(eng, json.as_ptr()));
            assert_eq!((*eng).current_page_index, 1);
            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn test_wal_error_reporting_and_recover_snapshot() {
        unsafe {
            let dir = std::env::temp_dir().join(format!(
                "sf_ffi_wal_recover_{}_{}",
                std::process::id(),
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .unwrap()
                    .as_nanos()
            ));
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).unwrap();

            let eng = sf_engine_create(SFEngineConfig {
                device_id: [15; 16],
                tile_pool_capacity: 32,
                max_live_vertices: 256,
                max_compute_cubics: 256,
                max_compute_styles: 16,
            });
            assert_eq!(sf_engine_wal_error_count(eng), 0);
            assert!(!sf_engine_wal_last_error(eng).ok);

            (*eng).record_wal_error("simulated disk full".into());
            assert_eq!(sf_engine_wal_error_count(eng), 1);
            let err_res = sf_engine_wal_last_error(eng);
            assert!(err_res.ok && !err_res.ptr.is_null());
            sf_string_free(err_res.ptr);

            let snap = CString::new(dir.join("recover.sfsnap").to_string_lossy().as_ref()).unwrap();
            let wal = CString::new(dir.join("recover.sfwal").to_string_lossy().as_ref()).unwrap();
            assert!(sf_engine_wal_recover_snapshot(
                eng,
                snap.as_ptr(),
                wal.as_ptr()
            ));
            assert_eq!(sf_engine_wal_error_count(eng), 0);
            assert!(!sf_engine_wal_last_error(eng).ok);
            assert!(dir.join("recover.sfsnap").exists());
            assert!(dir.join("recover.sfwal").exists());

            // Reopening and snapshotting onto the currently leased WAL path must also succeed,
            // while reopening with a mismatched notebook_id must fail without dropping the writer.
            assert!(!sf_wal_open(eng, wal.as_ptr(), c"wrong-id".as_ptr()));
            assert!(sf_wal_flush(eng));
            let current_id = CString::new((*eng).doc.id.clone()).unwrap();
            assert!(sf_wal_open(eng, wal.as_ptr(), current_id.as_ptr()));
            let snap2 =
                CString::new(dir.join("recover2.sfsnap").to_string_lossy().as_ref()).unwrap();
            assert!(sf_engine_wal_recover_snapshot(
                eng,
                snap2.as_ptr(),
                wal.as_ptr()
            ));
            assert!(sf_wal_flush(eng));

            sf_engine_destroy(eng);
            let _ = std::fs::remove_dir_all(&dir);
        }
    }

    #[test]
    fn test_clear_page_is_atomic_undo_and_clears_selection() {
        let cfg = SFEngineConfig {
            device_id: [31; 16],
            tile_pool_capacity: 64,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng = sf_engine_create(cfg);
            let add_stroke = |eng: *mut SFEngine, y: f32| {
                let pts = vec![
                    StrokePoint::new(10.0, y, 0.5, 1.0),
                    StrokePoint::new(60.0, y + 4.0, 0.6, 1.0),
                ];
                (*eng).persist_new_stroke(pts, 1_000_000, true);
            };
            add_stroke(eng, 20.0);
            add_stroke(eng, 50.0);
            add_stroke(eng, 80.0);
            let p1 = std::ffi::CString::new("page-1").unwrap();
            assert_eq!(sf_engine_add_page(eng, p1.as_ptr(), 0, 100), 1);
            (*eng).current_page_index = 1;
            (*eng).rebuild_spatial_index();
            add_stroke(eng, 30.0);
            (*eng).current_page_index = 0;
            (*eng).rebuild_spatial_index();

            let first_id = (&(*eng).doc.pages)[0].strokes[0].id.clone();
            (*eng).selected_stroke_ids.insert(first_id);

            let live_count = |eng: *const SFEngine, page: usize| {
                (&(*eng).doc.pages)[page]
                    .strokes
                    .iter()
                    .filter(|s| !s.is_deleted)
                    .count()
            };

            let removed = sf_engine_clear_page(eng);
            assert_eq!(removed, 3);
            assert_eq!(live_count(eng, 0), 0);
            assert_eq!(live_count(eng, 1), 1);
            assert!((*eng).selected_stroke_ids.is_empty());

            // Clearing empty page returns 0 without pushing an extra undo entry.
            let seq_before = sf_engine_undo_push_seq(eng);
            assert_eq!(sf_engine_clear_page(eng), 0);
            assert_eq!(sf_engine_undo_push_seq(eng), seq_before);

            // Single undo restores all 3 strokes atomically.
            assert!(sf_engine_undo(eng));
            assert_eq!(live_count(eng, 0), 3);
            assert_eq!(live_count(eng, 1), 1);

            // Single redo clears all 3 again.
            assert!(sf_engine_redo(eng));
            assert_eq!(live_count(eng, 0), 0);
            assert_eq!(live_count(eng, 1), 1);

            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn test_feel_config_round_trip_and_independence() {
        let cfg = SFEngineConfig {
            device_id: [32; 16],
            tile_pool_capacity: 64,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng = sf_engine_create(cfg);
            let orig_f = sf_engine_get_feel_config(eng, PenNibStyle::Fountain as u8);
            let orig_b = sf_engine_get_feel_config(eng, PenNibStyle::Ballpoint as u8);
            assert_eq!(orig_f, FOUNTAIN_DEFAULT_FEEL);
            assert_eq!(orig_b, BALLPOINT_DEFAULT_FEEL);

            let mut custom_b = orig_b;
            custom_b.vel_thin_ratio = 0.25;
            custom_b.pred_max_count = 1;
            sf_engine_set_feel_config(eng, PenNibStyle::Ballpoint as u8, custom_b);

            assert_eq!(
                sf_engine_get_feel_config(eng, PenNibStyle::Ballpoint as u8).vel_thin_ratio,
                0.25
            );
            assert_eq!(
                sf_engine_get_feel_config(eng, PenNibStyle::Ballpoint as u8).pred_max_count,
                1
            );
            assert_eq!(
                sf_engine_get_feel_config(eng, PenNibStyle::Fountain as u8),
                orig_f
            );

            let reset_b = sf_engine_reset_feel_config(eng, PenNibStyle::Ballpoint as u8);
            assert_eq!(reset_b, BALLPOINT_DEFAULT_FEEL);
            assert_eq!(
                sf_engine_get_feel_config(eng, PenNibStyle::Ballpoint as u8),
                BALLPOINT_DEFAULT_FEEL
            );
            sf_engine_destroy(eng);
        }
    }

    #[test]
    fn test_three_stage_filter_isolation_with_predicted_samples() {
        let cfg = SFEngineConfig {
            device_id: [33; 16],
            tile_pool_capacity: 64,
            max_live_vertices: 0,
            max_compute_cubics: 0,
            max_compute_styles: 0,
        };
        unsafe {
            let eng_ref = sf_engine_create(cfg);
            let eng_pred = sf_engine_create(cfg);
            let req = SFFrameRequest {
                viewport_w: 1024.0,
                viewport_h: 768.0,
                camera_scale: 1.0,
                content_scale: 2.0,
                ..Default::default()
            };

            let s0 = RawInputSample {
                x: 10.0,
                y: 10.0,
                force: 0.5,
                phase: SAMPLE_PHASE_BEGAN,
                timestamp_ns: 1_000_000,
                ..Default::default()
            };
            let s1 = RawInputSample {
                x: 20.0,
                y: 14.0,
                force: 0.6,
                phase: SAMPLE_PHASE_MOVED,
                timestamp_ns: 5_000_000,
                ..Default::default()
            };
            let sp = RawInputSample {
                x: 90.0,
                y: 80.0,
                force: 0.6,
                phase: SAMPLE_PHASE_MOVED,
                flags: SAMPLE_FLAG_IS_PREDICTED,
                timestamp_ns: 9_000_000,
                ..Default::default()
            };
            let s2 = RawInputSample {
                x: 30.0,
                y: 18.0,
                force: 0.7,
                phase: SAMPLE_PHASE_MOVED,
                timestamp_ns: 9_000_000,
                ..Default::default()
            };

            sf_input_push_sample(eng_ref, s0);
            sf_input_push_sample(eng_ref, s1);
            sf_input_push_sample(eng_ref, s2);
            sf_engine_step_frame(eng_ref, req);

            sf_input_push_sample(eng_pred, s0);
            sf_input_push_sample(eng_pred, s1);
            sf_input_push_sample(eng_pred, sp);
            sf_input_push_sample(eng_pred, s2);
            sf_engine_step_frame(eng_pred, req);

            assert_eq!(
                (*eng_ref).active_stroke.real_points.len(),
                (*eng_pred).active_stroke.real_points.len()
            );
            for (a, b) in (*eng_ref)
                .active_stroke
                .real_points
                .iter()
                .zip((*eng_pred).active_stroke.real_points.iter())
            {
                assert_eq!(a.x.to_bits(), b.x.to_bits());
                assert_eq!(a.y.to_bits(), b.y.to_bits());
            }

            sf_engine_destroy(eng_ref);
            sf_engine_destroy(eng_pred);
        }
    }

    #[test]
    fn overlay_rejected_by_poisoned_wal_does_not_mutate_page_state() {
        use std::ffi::{CStr, CString};
        use std::time::{SystemTime, UNIX_EPOCH};

        let dir = std::env::temp_dir().join(format!(
            "sf_ffi_overlay_wal_reject_{}_{}",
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
        let ro_file = std::fs::File::open(&wal_path).unwrap();
        let writer = AsyncWalWriter::spawn_with_file(ro_file).unwrap();

        unsafe {
            let eng = sf_engine_create(SFEngineConfig {
                device_id: [3; 16],
                tile_pool_capacity: 16,
                max_live_vertices: 256,
                max_compute_cubics: 256,
                max_compute_styles: 16,
            });
            assert!(!eng.is_null());

            let initial = CString::new(r#"{"bookmarked":false,"cards":[]}"#).unwrap();
            assert!(sf_engine_set_page_overlay(eng, 0, initial.as_ptr()));

            // Attach read-only WAL writer and trigger poisoned state on flush.
            (*eng).wal_writer = Some(writer);
            let trigger = CString::new(r#"{"bookmarked":true,"cards":[]}"#).unwrap();
            let _ = sf_engine_set_page_overlay(eng, 0, trigger.as_ptr());
            assert!(!sf_wal_flush(eng));
            assert!((*eng).wal_writer.as_ref().unwrap().is_poisoned());

            // Capture committed state right before the rejected overlay write.
            let before_res = sf_engine_page_overlay(eng, 0);
            assert!(before_res.ok && !before_res.ptr.is_null());
            let before_json = CStr::from_ptr(before_res.ptr).to_str().unwrap().to_owned();
            sf_string_free(before_res.ptr);
            let before_errors = sf_engine_wal_error_count(eng);

            // Now overlay write MUST return false and leave memory unchanged.
            let rejected = CString::new(r#"{"bookmarked":false,"cards":[{"id":"bad"}]}"#).unwrap();
            assert!(!sf_engine_set_page_overlay(eng, 0, rejected.as_ptr()));

            let after_res = sf_engine_page_overlay(eng, 0);
            assert!(after_res.ok && !after_res.ptr.is_null());
            let after_json = CStr::from_ptr(after_res.ptr).to_str().unwrap().to_owned();
            sf_string_free(after_res.ptr);

            assert_eq!(after_json, before_json);
            assert!(sf_engine_wal_error_count(eng) > before_errors);
            let err_res = sf_engine_wal_last_error(eng);
            assert!(err_res.ok && !err_res.ptr.is_null());
            let err_msg = CStr::from_ptr(err_res.ptr).to_str().unwrap().to_owned();
            sf_string_free(err_res.ptr);
            assert!(!err_msg.is_empty());

            sf_engine_destroy(eng);
        }
        let _ = std::fs::remove_dir_all(&dir);
    }
}
