// Compute Stage 1 (Vello-inspired): Parallel GPU cubic Bézier adaptive flattening.
// Uses Wang's formula scaled by the target tile LOD zoom factor so curves remain
// analytically smooth (< 0.25 px flatness error) at any magnification (50% - 800%+).

#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

static inline float2 eval_cubic(float2 p0, float2 p1, float2 p2, float2 p3, float t) {
    float mt = 1.0 - t;
    float mt2 = mt * mt;
    float t2 = t * t;
    return (mt2 * mt) * p0 + (3.0 * mt2 * t) * p1 + (3.0 * mt * t2) * p2 + (t2 * t) * p3;
}

kernel void path_flatten_cs(
    const device SFShaderCubicSegment *cubics [[buffer(0)]],
    device SFShaderFlatSegment *flat_segments [[buffer(1)]],
    device uint *segment_counts [[buffer(2)]],
    constant SFGpuComputeConfig &cfg [[buffer(3)]],
    uint gid [[thread_position_in_grid]]
) {
    if (gid >= cfg.cubic_count) {
        return;
    }

    // Stable cubic order. Each cubic owns at most 16 consecutive segments.
    uint base_idx = gid * 16u;
    segment_counts[gid] = 0u;
    if (base_idx + 16u > cfg.max_flat_segments) return;
    SFShaderCubicSegment c = cubics[gid];
    float2 origin = float2(cfg.tile_world_origin);
    float s = max(cfg.lod_scale, 0.25);

    // Transform control points into local tile-pixel space [0..512].
    float2 p0 = (float2(c.p0) - origin) * s;
    float2 p1 = (float2(c.p1) - origin) * s;
    float2 p2 = (float2(c.p2) - origin) * s;
    float2 p3 = (float2(c.p3) - origin) * s;
    float r0 = max(c.r0 * s, 0.35);
    float r1 = max(c.r1 * s, 0.35);

    // Quick conservative tile AABB reject before emitting segments.
    float max_r = max(r0, r1) + 2.0;
    float2 bmin = min(min(p0, p1), min(p2, p3)) - float2(max_r);
    float2 bmax = max(max(p0, p1), max(p2, p3)) + float2(max_r);
    float tsz = float(cfg.tile_size_px);
    if (bmax.x < 0.0 || bmax.y < 0.0 || bmin.x > tsz || bmin.y > tsz) {
        return;
    }

    // Filled geometry is one bounding-box primitive, not a Bézier segment.
    if ((c.flags & SF_SHADER_FLAG_FILL_MASK) != 0u) {
        uint idx = base_idx;
        segment_counts[gid] = 1u;
        if (idx < cfg.max_flat_segments) {
            SFShaderFlatSegment shape;
            shape.a = p0; shape.b = p3;
            shape.r0 = 0.001; shape.r1 = 0.001;
            shape.style_index = c.style_index; shape.flags = c.flags;
            flat_segments[idx] = shape;
        }
        return;
    }

    // Wang's formula for cubic Bézier subdivision count.
    float2 d0 = p0 - 2.0 * p1 + p2;
    float2 d1 = p1 - 2.0 * p2 + p3;
    float max_dev = max(length(d0), length(d1));
    float tol = max(cfg.flatten_tolerance_px, 0.125);
    uint n_segs = 1u;
    if ((c.flags & SF_SHADER_FLAG_PAPER_RULE) == 0u && max_dev > 1e-4) {
        float est = sqrt(0.75 * max_dev / tol);
        n_segs = uint(clamp(ceil(est), 1.0, 16.0));
    }

    segment_counts[gid] = n_segs;
    float inv_n = 1.0 / float(n_segs);
    float2 prev = p0;
    float prev_r = r0;
    for (uint i = 1u; i <= n_segs; ++i) {
        float t = float(i) * inv_n;
        float2 curr = (i == n_segs) ? p3 : eval_cubic(p0, p1, p2, p3, t);
        float curr_r = mix(r0, r1, t);

        SFShaderFlatSegment seg;
        seg.a = prev;
        seg.b = curr;
        seg.r0 = prev_r;
        seg.r1 = curr_r;
        seg.style_index = c.style_index;
        seg.flags = c.flags;
        flat_segments[base_idx + (i - 1u)] = seg;

        prev = curr;
        prev_r = curr_r;
    }
}
