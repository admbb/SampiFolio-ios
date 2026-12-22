// Compute Stage 2 (Vello-inspired): Sub-tile binning for a 512x512 tile.
// Partitions the tile into 32x32 subtiles of 16x16 pixels (1024 subtiles total)
// so Stage 3 (`fine_raster_aa_cs`) only iterates segments touching its threadgroup.

#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

constant uint MAX_SEGS_PER_SUBTILE = 64u;

kernel void tile_binning_cs(
    const device SFShaderFlatSegment *flat_segments [[buffer(0)]],
    const device uint *flat_count_ptr [[buffer(1)]],
    device atomic_uint *subtile_counts [[buffer(2)]],
    device uint *subtile_indices [[buffer(3)]],
    constant SFGpuComputeConfig &cfg [[buffer(4)]],
    uint gid [[thread_position_in_grid]]
) {
    uint total = min(*flat_count_ptr, cfg.max_flat_segments);
    if (gid >= total) {
        return;
    }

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

    float inv_sub = 1.0 / float(SF_SHADER_SUBTILE_SIZE_PX);
    int x0 = clamp(int(floor(bmin.x * inv_sub)), 0, int(SF_SHADER_SUBTILES_AXIS) - 1);
    int y0 = clamp(int(floor(bmin.y * inv_sub)), 0, int(SF_SHADER_SUBTILES_AXIS) - 1);
    int x1 = clamp(int(floor(bmax.x * inv_sub)), 0, int(SF_SHADER_SUBTILES_AXIS) - 1);
    int y1 = clamp(int(floor(bmax.y * inv_sub)), 0, int(SF_SHADER_SUBTILES_AXIS) - 1);

    for (int sy = y0; sy <= y1; ++sy) {
        for (int sx = x0; sx <= x1; ++sx) {
            uint bin = uint(sy) * SF_SHADER_SUBTILES_AXIS + uint(sx);
            uint slot = atomic_fetch_add_explicit(&subtile_counts[bin], 1u, memory_order_relaxed);
            if (slot < MAX_SEGS_PER_SUBTILE) {
                subtile_indices[bin * MAX_SEGS_PER_SUBTILE + slot] = gid;
            }
        }
    }
}
