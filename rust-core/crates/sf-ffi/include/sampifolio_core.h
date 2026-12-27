#ifndef SAMPIFOLIO_CORE_H
#define SAMPIFOLIO_CORE_H

#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ============================================================================
 * Constants (must match sf-scene/src/gpu_types.rs & sf-ink/src/ring_buffer.rs)
 * ============================================================================ */

#define SF_TILE_SIZE_PX 512u
#define SF_SUBTILE_SIZE_PX 16u

#define SF_LAYER_PDF_BG 0u
#define SF_LAYER_STATIC_INK 1u

#define SF_SAMPLE_PHASE_BEGAN 0u
#define SF_SAMPLE_PHASE_MOVED 1u
#define SF_SAMPLE_PHASE_ENDED 2u
#define SF_SAMPLE_PHASE_CANCELLED 3u
#define SF_SAMPLE_PHASE_HOVER 4u

#define SF_SAMPLE_FLAG_IS_PENCIL (1u << 0)
#define SF_SAMPLE_FLAG_IS_PREDICTED (1u << 1)
#define SF_SAMPLE_FLAG_IS_COALESCED (1u << 2)
#define SF_SAMPLE_FLAG_ESTIMATED_PATCH (1u << 3)

#define SF_STYLE_FLAG_ROUND_CAP (1u << 0)
#define SF_STYLE_FLAG_PENCIL_GRAIN (1u << 1)
#define SF_STYLE_FLAG_HIGHLIGHTER (1u << 2)
#define SF_STYLE_FLAG_DASHED (1u << 3)
#define SF_STYLE_FLAG_PAPER_RULE (1u << 4)
#define SF_STYLE_FLAG_FILL_RECT (1u << 5)
#define SF_STYLE_FLAG_FILL_OVAL (1u << 6)
#define SF_STYLE_FLAG_FILL_TRIANGLE (1u << 7)

/* ============================================================================
 * Opaque Engine Handle
 * ============================================================================ */

typedef struct SFEngine SFEngine;

/* ============================================================================
 * POD Structures (byte-exact with Rust #[repr(C)] and Metal ShaderTypes.h)
 * ============================================================================ */

typedef struct SFRawInputSample {
    float x;
    float y;
    float force;
    float altitude;
    float azimuth_x;
    float azimuth_y;
    uint64_t timestamp_ns;
    uint64_t estimation_index;
    uint32_t stroke_seq;
    uint8_t phase;
    uint8_t flags;
    uint16_t _pad;
} SFRawInputSample;

typedef struct SFEngineConfig {
    uint8_t device_id[16];
    uint32_t tile_pool_capacity;
    uint32_t max_live_vertices;
    uint32_t max_compute_cubics;
    uint32_t max_compute_styles;
} SFEngineConfig;

typedef struct SFLiveStrokeVertex {
    float pos[2];
    float uv[2];
    float color[4];
    float half_width;
    float edge_dist;
    float hardness;
    uint32_t flags;
} SFLiveStrokeVertex;

typedef struct SFGpuCubicSegment {
    float p0[2];
    float p1[2];
    float p2[2];
    float p3[2];
    float r0;
    float r1;
    uint32_t style_index;
    uint32_t flags;
} SFGpuCubicSegment;

typedef struct SFGpuStyleRecord {
    float color[4];
    float dash_len;
    float dash_gap;
    float opacity;
    uint32_t flags;
} SFGpuStyleRecord;

typedef struct SFGpuTileDescriptor {
    float world_origin[2];
    float world_extent;
    float lod_scale;
    uint32_t slot_index;
    uint32_t layer_kind;
    uint32_t segment_offset;
    uint32_t segment_count;
} SFGpuTileDescriptor;

typedef struct SFSharedBuffers {
    SFLiveStrokeVertex *live_vertex_ptr;
    uint32_t live_vertex_cap;
    uint32_t _pad0;
    SFGpuCubicSegment *cubic_ptr;
    uint32_t cubic_cap;
    uint32_t _pad1;
    SFGpuStyleRecord *style_ptr;
    uint32_t style_cap;
    uint32_t _pad2;
} SFSharedBuffers;

typedef struct SFFrameRequest {
    float viewport_w;
    float viewport_h;
    float camera_offset_x;
    float camera_offset_y;
    float camera_scale;
    float content_scale;
    uint32_t page_index;
    uint64_t timestamp_ns;
} SFFrameRequest;

typedef struct SFFrameOutput {
    uint32_t live_vertex_count;
    uint8_t active_stroke_in_flight;
    uint8_t hover_visible;
    uint8_t has_pending_bake;
    uint8_t eraser_active;
    float hover_x;
    float hover_y;
    float hover_altitude;
    int32_t target_lod;
    uint32_t total_strokes;
    uint64_t lamport_clock;
} SFFrameOutput;

typedef struct SFBakeBatchOutput {
    uint32_t cubic_count;
    uint32_t style_count;
    uint32_t slot_index;
    int32_t lod_level;
    float tile_world_origin[2];
    float tile_world_extent;
    float lod_scale;
    float page_color[4];
    float rule_color[4];
    uint32_t page_index;
    int32_t tile_x;
    int32_t tile_y;
    uint32_t truncated_cubics;
    uint8_t has_work;
    uint8_t _pad[3];
} SFBakeBatchOutput;

typedef struct SFBytesResult {
    uint8_t *ptr;
    size_t len;
} SFBytesResult;

/* Free every non-null ptr once with sf_string_free, even when ok is false. */
typedef struct SFStringResult {
    char *ptr;
    bool ok;
} SFStringResult;

/* ============================================================================
 * Exported C-ABI Functions
 * ============================================================================ */

SFEngine *sf_engine_create(SFEngineConfig config);
void sf_engine_destroy(SFEngine *engine);
/* All engine calls including input and destroy are owner-thread only.
 * Borrow aligned writable storage until rebound. Pass zeroed buffers to unbind. */
void sf_engine_bind_shared_buffers(SFEngine *engine, SFSharedBuffers buffers);

bool sf_input_push_sample(SFEngine *engine, SFRawInputSample sample);
uint64_t sf_input_dropped_count(const SFEngine *engine);

void sf_engine_set_brush(SFEngine *engine, uint8_t tool, uint8_t nib_style,
                         uint32_t color_argb, float width, float alpha);
void sf_engine_set_brush_ex(SFEngine *engine, uint8_t tool, uint8_t nib_style,
                            uint8_t pencil_grade, uint8_t eraser_mode,
                            uint32_t color_argb, float width, float alpha,
                            bool dashed, bool filled, bool double_arrow);
void sf_engine_set_paper(SFEngine *engine, uint8_t paper_style,
                         uint8_t paper_theme, uint8_t opacity);
bool sf_engine_set_page_paper(SFEngine *engine, uint32_t page_index,
                              uint8_t paper_style, uint8_t opacity);
uint8_t sf_engine_paper_theme(const SFEngine *engine);
uint8_t sf_engine_canvas_mode(const SFEngine *engine);
void sf_engine_set_canvas_mode(SFEngine *engine, uint8_t canvas_mode);
int32_t sf_engine_add_page(SFEngine *engine, const char *page_id_utf8,
                           uint8_t paper_style, uint8_t opacity);
int32_t sf_engine_duplicate_page(SFEngine *engine, uint32_t source_page_index, const char *new_page_id);
bool sf_engine_set_page_overlay(SFEngine *engine, uint32_t page_index, const char *json);
bool sf_engine_page_bookmarked(const SFEngine *engine, uint32_t page_index);
void sf_engine_hide_hover(SFEngine *engine);
SFStringResult sf_engine_page_overlay(const SFEngine *engine, uint32_t page_index);
SFStringResult sf_engine_page_id(const SFEngine *engine, uint32_t page_index);
bool sf_engine_move_page(SFEngine *engine, uint32_t from_index, uint32_t to_index);
uint32_t sf_engine_page_count(const SFEngine *engine);
bool sf_engine_delete_page(SFEngine *engine, uint32_t page_index);
bool sf_engine_delete_page_by_id(SFEngine *engine, const char *page_id_utf8);
SFStringResult sf_engine_export_page_snapshot(const SFEngine *engine, const char *page_id_utf8);
int32_t sf_engine_restore_page_snapshot(SFEngine *engine, const char *snapshot_json,
                                        const char *prev_page_id_utf8,
                                        const char *next_page_id_utf8,
                                        uint32_t fallback_index,
                                        bool force_new_page_id);
bool sf_engine_page_paper_info(const SFEngine *engine, uint32_t page_index,
                               uint8_t *out_style, uint8_t *out_opacity);
void sf_engine_set_lasso_mode(SFEngine *engine, uint8_t mode);
uint32_t sf_engine_begin_selection_transform(SFEngine *engine);
uint32_t sf_engine_preview_selection_transform(SFEngine *engine, float dx, float dy, float scale, float anchor_x, float anchor_y);
uint32_t sf_engine_commit_selection_transform(SFEngine *engine, bool cancel);
uint32_t sf_engine_selection_bounds(const SFEngine *engine, float out_bounds[4]);
uint32_t sf_engine_translate_selection(SFEngine *engine, float dx, float dy);
uint32_t sf_engine_scale_selection(SFEngine *engine, float factor);
uint32_t sf_engine_duplicate_selection(SFEngine *engine, float dx, float dy);
uint32_t sf_engine_delete_selection(SFEngine *engine);
void sf_engine_clear_selection(SFEngine *engine);
uint32_t sf_engine_clear_page(SFEngine *engine);
uint8_t sf_engine_snap_active_stroke(SFEngine *engine, uint64_t timestamp_ns);
bool sf_engine_can_undo(const SFEngine *engine);
uint64_t sf_engine_undo_push_seq(const SFEngine *engine);
bool sf_engine_can_redo(const SFEngine *engine);
bool sf_engine_undo(SFEngine *engine);
bool sf_engine_redo(SFEngine *engine);
void sf_engine_invalidate_all_tiles(SFEngine *engine);
void sf_engine_trim_outside_view(SFEngine *engine);
bool sf_engine_contains_slot(const SFEngine *engine, uint32_t slot);
uint32_t sf_engine_trim_tile_pool(SFEngine *engine, uint32_t target_count);

typedef struct SFInkFeelConfig {
    float one_euro_min_cutoff;
    float one_euro_beta;
    float one_euro_d_cutoff;
    float pressure_gamma;
    float pressure_base;
    float pressure_range;
    float vel_thin_start_speed;
    float vel_thin_max_speed;
    float vel_thin_ratio;
    float taper_in_scale;
    float taper_out_scale;
    float taper_in_min_ratio;
    float taper_out_min_ratio;
    float pred_min_speed_pt_s;
    float pred_sharp_turn_cos_threshold;
    uint32_t pred_max_count;
} SFInkFeelConfig;

SFInkFeelConfig sf_engine_get_feel_config(const SFEngine *engine, uint8_t nib_style);
void sf_engine_set_feel_config(SFEngine *engine, uint8_t nib_style, SFInkFeelConfig config);
SFInkFeelConfig sf_engine_reset_feel_config(SFEngine *engine, uint8_t nib_style);

/* Neither secondary view consumes input or changes the interactive page. */
uint64_t sf_engine_document_token(const SFEngine *engine);
SFFrameOutput sf_engine_prepare_view(SFEngine *engine, SFFrameRequest req);
/* Borrow until the next frame or engine mutation. Live segment fields are vertex
 * offset/count. Static tile fields encode child index and parent subdivision. */
const SFGpuTileDescriptor *sf_engine_live_draws(const SFEngine *engine, uint32_t *count);
SFFrameOutput sf_engine_project_frame(SFEngine *engine, SFFrameRequest req);
void sf_engine_flush_input(SFEngine *engine);
void sf_engine_activate_page(SFEngine *engine, uint32_t page);
SFFrameOutput sf_engine_step_frame(SFEngine *engine, SFFrameRequest req);
SFBakeBatchOutput sf_engine_prepare_next_bake(SFEngine *engine);
bool sf_engine_has_pending_bake(const SFEngine *engine);
uint64_t sf_engine_tile_generation(const SFEngine *engine,
                                   uint32_t page_index,
                                   uint32_t layer_kind,
                                   int32_t lod_level,
                                   int32_t tile_x,
                                   int32_t tile_y,
                                   uint32_t *out_slot_index);
bool sf_engine_commit_tile_partial(SFEngine *engine, uint32_t page_index, int32_t lod_level, int32_t tile_x, int32_t tile_y, uint32_t slot_index, uint64_t generation);
void sf_engine_mark_tile_ready(SFEngine *engine, uint32_t page_index,
                               uint32_t layer_kind, int32_t lod_level,
                               int32_t tile_x, int32_t tile_y);
void sf_engine_requeue_bake(SFEngine *engine, uint32_t page_index,
                            int32_t lod, int32_t tile_x, int32_t tile_y);
uint32_t sf_engine_collect_visible_tiles(const SFEngine *engine,
                                         uint32_t page_index,
                                         uint32_t layer_kind,
                                         float min_x, float min_y,
                                         float max_x, float max_y,
                                         int32_t target_lod,
                                         SFGpuTileDescriptor *out_tiles,
                                         uint32_t out_cap);

bool sf_wal_open(SFEngine *engine, const char *path, const char *notebook_id_utf8);
bool sf_wal_flush(SFEngine *engine);
/* Same durability barrier. Prepare optional compaction off-thread. */
bool sf_wal_flush_interactive(SFEngine *engine);
uint64_t sf_engine_wal_error_count(const SFEngine *engine);
SFStringResult sf_engine_wal_last_error(const SFEngine *engine);
bool sf_engine_wal_recover_snapshot(SFEngine *engine, const char *snapshot_path, const char *new_wal_path);
uint64_t sf_wal_revision(const SFEngine *engine);
size_t sf_wal_export_bytes(const SFEngine *engine, uint8_t *out, size_t capacity);
SFBytesResult sf_wal_export_local_delta_bytes(const SFEngine *engine,
                                              const uint8_t device_id[16],
                                              uint64_t after_clock,
                                              uint64_t after_seq,
                                              uint64_t *out_last_clock,
                                              uint64_t *out_last_seq,
                                              uint32_t *out_record_count);
uint32_t sf_wal_merge_bytes(SFEngine *engine, const uint8_t *input, size_t len);
bool sf_wal_export_file(const SFEngine *engine, const char *path);
uint32_t sf_wal_merge_file(SFEngine *engine, const char *path);

SFStringResult sf_export_mathnote_v2(const SFEngine *engine);
bool sf_import_mathnote_v2(SFEngine *engine, const char *json_utf8);

SFStringResult sf_math_calculate(const char *expr_utf8, int32_t op, double a, double b);
SFStringResult sf_math_latex_to_geogebra(const char *latex_utf8);

const char *sf_core_version(void);
uint32_t sf_tile_size_px(void);
void sf_string_free(char *ptr);
void sf_bytes_free(SFBytesResult res);

#ifdef __cplusplus
}
#endif

#endif /* SAMPIFOLIO_CORE_H */
