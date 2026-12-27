// Compute Stage 2 (Vello-inspired): Sub-tile binning for a 512x512 tile.
// Partitions the tile into 32x32 subtiles of 16x16 pixels (1024 subtiles total)
// so Stage 3 (`fine_raster_aa_cs`) only iterates segments touching its threadgroup.

#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

// Two-level bitmaps preserve cubic order regardless of thread scheduling.

kernel void tile_binning_cs(
    const device SFShaderFlatSegment *flat_segments [[buffer(0)]],
    const device uint *flat_count_ptr [[buffer(1)]],
    device atomic_uint *subtile_counts [[buffer(2)]],
    device atomic_uint *subtile_indices [[buffer(3)]],
    constant SFGpuComputeConfig &cfg [[buffer(4)]],
    uint gid [[thread_position_in_grid]]
) {
    uint cubic = gid / 16u;
    if (cubic >= cfg.cubic_count || (gid % 16u) >= flat_count_ptr[cubic]) return;
    uint words = (cfg.cubic_count + 31u) / 32u;
    uint groups = (words + 31u) / 32u;
    SFShaderFlatSegment seg = flat_segments[gid];
    // Skip zero-radius sentinel segments emitted on flat_count overflow (N1 fix).
    if (seg.r0 <= 0.0 && seg.r1 <= 0.0) {
        return;
    }
    float2 a = float2(seg.a);
    float2 b = float2(seg.b);
    float pad = max(seg.r0, seg.r1) + 2.0;

    float2 bmin = min(a, b) - float2(pad);
    float2 bmax = max(a, b) + float2(pad);

    if (any(bmax < float2(0.0f)) || any(bmin > float2(float(cfg.tile_size_px)))) return;

    float inv_sub = 1.0 / float(SF_SHADER_SUBTILE_SIZE_PX);
    int x0 = int(clamp(floor(bmin.x * inv_sub), 0.0, float(SF_SHADER_SUBTILES_AXIS - 1u)));
    int y0 = int(clamp(floor(bmin.y * inv_sub), 0.0, float(SF_SHADER_SUBTILES_AXIS - 1u)));
    int x1 = int(clamp(floor(bmax.x * inv_sub), 0.0, float(SF_SHADER_SUBTILES_AXIS - 1u)));
    int y1 = int(clamp(floor(bmax.y * inv_sub), 0.0, float(SF_SHADER_SUBTILES_AXIS - 1u)));

    for (int sy = y0; sy <= y1; ++sy) {
        for (int sx = x0; sx <= x1; ++sx) {
            uint bin = uint(sy) * SF_SHADER_SUBTILES_AXIS + uint(sx);
            uint word = cubic / 32u;
            atomic_fetch_or_explicit(&subtile_counts[bin * groups + word / 32u],
                                     1u << (word % 32u), memory_order_relaxed);
            atomic_fetch_or_explicit(&subtile_indices[bin * words + word],
                                     1u << (cubic % 32u), memory_order_relaxed);
        }
    }
}
