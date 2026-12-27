#ifndef SAMPIFOLIO_SHADER_TYPES_H
#define SAMPIFOLIO_SHADER_TYPES_H

#pragma once

#ifdef __METAL_VERSION__
#include <metal_stdlib>
using namespace metal;
#define SF_FLOAT2 packed_float2
#define SF_FLOAT4 packed_float4
#define SF_UINT uint32_t
#define SF_INT int32_t
#else
#include <stdint.h>
typedef struct { float x, y; } sf_float2_t;
typedef struct { float x, y, z, w; } sf_float4_t;
#define SF_FLOAT2 sf_float2_t
#define SF_FLOAT4 sf_float4_t
#define SF_UINT uint32_t
#define SF_INT int32_t
#endif

/* Style flags shared with rust-core/crates/sf-scene/src/gpu_types.rs */
#define SF_SHADER_FLAG_ROUND_CAP    (1u << 0)
#define SF_SHADER_FLAG_PENCIL_GRAIN (1u << 1)
#define SF_SHADER_FLAG_HIGHLIGHTER  (1u << 2)
#define SF_SHADER_FLAG_DASHED       (1u << 3)
#define SF_SHADER_FLAG_PAPER_RULE   (1u << 4)
#define SF_SHADER_FLAG_FILL_RECT    (1u << 5)
#define SF_SHADER_FLAG_FILL_OVAL    (1u << 6)
#define SF_SHADER_FLAG_FILL_TRIANGLE (1u << 7)
#define SF_SHADER_FLAG_FILL_MASK (SF_SHADER_FLAG_FILL_RECT | SF_SHADER_FLAG_FILL_OVAL | SF_SHADER_FLAG_FILL_TRIANGLE)

#define SF_SHADER_TILE_SIZE_PX 512u
#define SF_SHADER_SUBTILE_SIZE_PX 16u
#define SF_SHADER_SUBTILES_AXIS 32u
#define SF_SHADER_SUBTILES_TOTAL 1024u

/*
 * Single camera uniform shared by paper, PDF tiles, static ink tiles,
 * formulas, Layer A live stroke, and overlays. Total size = 112 bytes.
 * NOTE: Metal does NOT support double / FP64.
 */
typedef struct SFGpuCameraUniform {
    SF_FLOAT2 viewport_size;
    SF_FLOAT2 offset;
    float scale;
    float inv_scale;
    float content_scale;
    float time_sec;
    SF_FLOAT2 page_size;
    SF_FLOAT4 desk_color;
    SF_FLOAT4 page_color;
    SF_FLOAT4 rule_color;
    SF_UINT paper_style;
    float paper_density_scale;
    float paper_opacity;
    SF_UINT canvas_mode;
    SF_FLOAT2 _pad;
} SFGpuCameraUniform;

/* Layer A live stroke vertex (matches Rust LiveStrokeVertex = 48 bytes) */
typedef struct SFShaderLiveVertex {
    SF_FLOAT2 pos;
    SF_FLOAT2 uv;
    SF_FLOAT4 color;
    float half_width;
    float edge_dist;
    float hardness;
    SF_UINT flags;
} SFShaderLiveVertex;

/* Compute Stage 1 input cubic Bézier ribbon segment (48 bytes) */
typedef struct SFShaderCubicSegment {
    SF_FLOAT2 p0;
    SF_FLOAT2 p1;
    SF_FLOAT2 p2;
    SF_FLOAT2 p3;
    float r0;
    float r1;
    SF_UINT style_index;
    SF_UINT flags;
} SFShaderCubicSegment;

/* Style record consumed by FineRasterAA compute shader (32 bytes) */
typedef struct SFShaderStyleRecord {
    SF_FLOAT4 color;
    float dash_len;
    float dash_gap;
    float opacity;
    SF_UINT flags;
} SFShaderStyleRecord;

/* Compute Stage 1 output / Stage 2 input flattened segment (32 bytes) */
typedef struct SFShaderFlatSegment {
    SF_FLOAT2 a;
    SF_FLOAT2 b;
    float r0;
    float r1;
    SF_UINT style_index;
    SF_UINT flags;
} SFShaderFlatSegment;

/* Compute uniform for one 512x512 tile bake (64 bytes) */
typedef struct SFGpuComputeConfig {
    SF_FLOAT2 tile_world_origin;
    float tile_world_extent;
    float lod_scale;
    SF_UINT cubic_count;
    SF_UINT max_flat_segments;
    SF_UINT tile_size_px;
    float flatten_tolerance_px;
    SF_FLOAT4 paper_color;
    SF_FLOAT4 rule_color;
} SFGpuComputeConfig;

/* Draw quad uniform for compositing tiles, PDF tiles, and formula textures (64 bytes) */
typedef struct SFGpuDrawQuad {
    SF_FLOAT4 world_rect; /* x, y, w, h */
    SF_FLOAT4 uv_rect;    /* u0, v0, u1, v1 */
    SF_FLOAT4 tint;       /* RGBA */
    SF_UINT texture_id;
    SF_UINT kind;         /* 0=tile, 1=formula, 2=image, 3=card */
    float opacity;
    float rotation_rad;
} SFGpuDrawQuad;

/* Overlay reticle / hover cursor parameters (32 bytes) */
typedef struct SFOverlayUniform {
    SF_FLOAT2 hover_world_pos;
    float hover_radius;
    float hover_altitude;
    SF_FLOAT4 color;
} SFOverlayUniform;

#endif /* SAMPIFOLIO_SHADER_TYPES_H */
