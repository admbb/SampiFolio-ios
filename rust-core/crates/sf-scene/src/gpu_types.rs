//! Byte-exact `#[repr(C)]` POD structs shared between Rust (`sf-scene`/`sf-ffi`),
//! C (`ShaderTypes.h`), Swift, and Metal 3 shaders (`MSL 3.0`).
//!
//! IMPORTANT: Metal does NOT support FP64 (`double`). All floating-point fields use `f32`.

use core::mem::size_of;

pub const TILE_SIZE_PX: u32 = 512;
pub const SUBTILE_SIZE_PX: u32 = 16;
pub const SUBTILES_PER_TILE_AXIS: u32 = TILE_SIZE_PX / SUBTILE_SIZE_PX; // 32
pub const SUBTILES_PER_TILE: u32 = SUBTILES_PER_TILE_AXIS * SUBTILES_PER_TILE_AXIS; // 1024

pub const LAYER_PDF_BG: u32 = 0;
pub const LAYER_STATIC_INK: u32 = 1;

pub const STYLE_FLAG_ROUND_CAP: u32 = 1 << 0;
pub const STYLE_FLAG_PENCIL_GRAIN: u32 = 1 << 1;
pub const STYLE_FLAG_HIGHLIGHTER: u32 = 1 << 2;
pub const STYLE_FLAG_DASHED: u32 = 1 << 3;
pub const STYLE_FLAG_PAPER_RULE: u32 = 1 << 4;
// GPU-only primitive tags; no persisted or FFI structure layout change.
pub const STYLE_FLAG_FILL_RECT: u32 = 1 << 5;
pub const STYLE_FLAG_FILL_OVAL: u32 = 1 << 6;
pub const STYLE_FLAG_FILL_TRIANGLE: u32 = 1 << 7;

/// Single camera uniform shared by paper, PDF tiles, static ink tiles, formulas,
/// Layer A live stroke, and overlays so all layers lock to the exact same frame.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct GpuCameraUniform {
    pub viewport_size: [f32; 2],  // drawable width, height in points/pixels
    pub offset: [f32; 2],         // screen-space translation
    pub scale: f32,               // world -> screen scale factor
    pub inv_scale: f32,           // 1.0 / scale
    pub content_scale: f32,       // UIScreen.scale (2.0 on Retina iPad)
    pub time_sec: f32,            // animation time for laser trail & marching ants
    pub page_size: [f32; 2],      // logical A4 page size (e.g. 1190 x 1684)
    pub desk_color: [f32; 4],     // linear/sRGB RGBA
    pub page_color: [f32; 4],     // page background RGBA
    pub rule_color: [f32; 4],     // paper rule RGBA
    pub paper_style: u32,         // PaperStyle enum discriminant (0..=10)
    pub paper_density_scale: f32, // spacing scale (0.75 / 1.0 / 1.4)
    pub paper_opacity: f32,       // 0.0..=1.0
    pub canvas_mode: u32,         // 0 = A4_PAGED, 1 = INFINITE
    pub _pad: [f32; 2],
}
const _: () = assert!(size_of::<GpuCameraUniform>() == 112);

/// Layer A real-time active stroke triangle-strip vertex.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct LiveStrokeVertex {
    pub pos: [f32; 2],   // world-space x, y
    pub uv: [f32; 2],    // u = arc length, v = -1..+1 across stroke
    pub color: [f32; 4], // RGBA premultiplied-ready
    pub half_width: f32, // world-space half stroke width
    pub edge_dist: f32,  // signed distance in half-width units (-1..+1)
    pub hardness: f32,   // 1.0 crisp pen, 0.55 pencil
    pub flags: u32,      // STYLE_FLAG_*
}
const _: () = assert!(size_of::<LiveStrokeVertex>() == 48);

/// Variable-width cubic Bézier stroke ribbon fed into Metal Compute Stage 1 (`path_flatten_cs`).
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct GpuCubicSegment {
    pub p0: [f32; 2],
    pub p1: [f32; 2],
    pub p2: [f32; 2],
    pub p3: [f32; 2],
    pub r0: f32,          // half-width at p0
    pub r1: f32,          // half-width at p3
    pub style_index: u32, // index into style buffer
    pub flags: u32,       // STYLE_FLAG_*
}
const _: () = assert!(size_of::<GpuCubicSegment>() == 48);

/// Per-stroke / per-paper-layer style record consumed by Compute Stage 3 (`fine_raster_aa_cs`).
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct GpuStyleRecord {
    pub color: [f32; 4],
    pub dash_len: f32,
    pub dash_gap: f32,
    pub opacity: f32,
    pub flags: u32,
}
const _: () = assert!(size_of::<GpuStyleRecord>() == 32);

/// Descriptor for a single 512×512 tile (either baked GPU Compute or async CGPDFPage).
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct GpuTileDescriptor {
    pub world_origin: [f32; 2], // top-left world coordinate
    pub world_extent: f32,      // world-space side length (512 / lod_scale)
    pub lod_scale: f32,         // pixels per world unit
    pub slot_index: u32,        // texture slot index in SparseTilePool
    pub layer_kind: u32,        // LAYER_PDF_BG or LAYER_STATIC_INK
    pub segment_offset: u32,    // starting index in tile segment list (bake)
    pub segment_count: u32,     // number of segments to rasterize (bake)
}
const _: () = assert!(size_of::<GpuTileDescriptor>() == 32);

/// Generic textured quad for Formula / Image / Graph / Text high-DPI composition.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct GpuDrawQuad {
    pub world_rect: [f32; 4], // x, y, w, h
    pub uv_rect: [f32; 4],    // u0, v0, u1, v1
    pub tint: [f32; 4],       // RGBA tint
    pub texture_id: u32,      // bound texture slot
    pub kind: u32,            // 0 = tile, 1 = formula, 2 = image, 3 = card
    pub opacity: f32,
    pub rotation_rad: f32,
}
const _: () = assert!(size_of::<GpuDrawQuad>() == 64);

/// Procedural paper configuration passed to GPU Compute Stage 1 & 3.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct GpuPaperUniform {
    pub rule_color: [f32; 4],
    pub spacing: f32,
    pub opacity: f32,
    pub style: u32, // PaperStyle as u32 (0..=10)
    pub flags: u32,
}
const _: () = assert!(size_of::<GpuPaperUniform>() == 32);

/// Control parameters for a single 3-stage Metal Compute tile bake dispatch.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct GpuComputeConfig {
    pub tile_world_origin: [f32; 2],
    pub tile_world_extent: f32,
    pub lod_scale: f32,
    pub cubic_count: u32,
    pub max_flat_segments: u32,
    pub tile_size_px: u32,
    pub flatten_tolerance_px: f32,
    pub paper_color: [f32; 4],
    pub rule_color: [f32; 4],
}
const _: () = assert!(size_of::<GpuComputeConfig>() == 64);

/// Flattened line segment emitted by `path_flatten_cs` and binned by `tile_binning_cs`.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct GpuFlatSegment {
    pub a: [f32; 2], // tile-pixel space
    pub b: [f32; 2], // tile-pixel space
    pub r0: f32,     // pixel-space half-width at a
    pub r1: f32,     // pixel-space half-width at b
    pub style_index: u32,
    pub flags: u32,
}
const _: () = assert!(size_of::<GpuFlatSegment>() == 32);
