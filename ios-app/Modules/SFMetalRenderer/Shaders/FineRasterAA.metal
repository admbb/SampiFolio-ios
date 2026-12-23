// Compute Stage 3 (Vello-inspired): Fine analytical coverage anti-aliasing rasterizer.
// Each threadgroup(16, 16) rasterizes one 16x16 subtile directly into the 512x512
// tile texture slot, analytically blending paper rules, static strokes, and pencil grain.

#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

constant uint MAX_SEGS_PER_SUBTILE = 64u;

static inline float hash_grain(float2 p) {
    p = fract(p * float2(127.1, 311.7));
    p += dot(p, p + 34.5);
    return fract(p.x * p.y);
}

// Analytical capsule signed distance for variable-radius stroke segment (a,r0) -> (b,r1).
static inline float sd_tapered_segment(float2 p, float2 a, float2 b, float r0, float r1) {
    float2 pa = p - a;
    float2 ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-5), 0.0, 1.0);
    float r = mix(r0, r1, h);
    return length(pa - ba * h) - r;
}

// a/b encode the opposing corners for the three axis-aligned filled shapes.
static inline float segment_or_shape_distance(float2 p, SFShaderFlatSegment seg) {
    uint shape = seg.flags & SF_SHADER_FLAG_FILL_MASK;
    if (shape == 0u) return sd_tapered_segment(p, float2(seg.a), float2(seg.b), seg.r0, seg.r1);
    float2 lo = min(float2(seg.a), float2(seg.b));
    float2 hi = max(float2(seg.a), float2(seg.b));
    float2 center = (lo + hi) * 0.5;
    float2 halfSize = max((hi - lo) * 0.5, float2(0.0001));
    if (shape == SF_SHADER_FLAG_FILL_RECT) {
        float2 q = abs(p - center) - halfSize;
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
    }
    if (shape == SF_SHADER_FLAG_FILL_OVAL) {
        return (length((p - center) / halfSize) - 1.0) * min(halfSize.x, halfSize.y);
    }
    float2 a = float2(center.x, lo.y), b = float2(hi.x, hi.y), c = float2(lo.x, hi.y);
    float2 ab = b - a, bc = c - b, ca = a - c;
    float e0 = ab.x * (p.y - a.y) - ab.y * (p.x - a.x);
    float e1 = bc.x * (p.y - b.y) - bc.y * (p.x - b.x);
    float e2 = ca.x * (p.y - c.y) - ca.y * (p.x - c.x);
    float distance = min(sd_tapered_segment(p, a, b, 0.0, 0.0),
                         min(sd_tapered_segment(p, b, c, 0.0, 0.0), sd_tapered_segment(p, c, a, 0.0, 0.0)));
    return (e0 >= 0.0 && e1 >= 0.0 && e2 >= 0.0) ? -distance : distance;
}

kernel void fine_raster_aa_cs(
    const device SFShaderFlatSegment *flat_segments [[buffer(0)]],
    const device SFShaderStyleRecord *styles [[buffer(1)]],
    const device uint *subtile_counts [[buffer(2)]],
    const device uint *subtile_indices [[buffer(3)]],
    constant SFGpuComputeConfig &cfg [[buffer(4)]],
    const device uint *flat_count_ptr [[buffer(5)]],
    texture2d<float, access::write> out_tile [[texture(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 tgid [[threadgroup_position_in_grid]]
) {
    if (gid.x >= cfg.tile_size_px || gid.y >= cfg.tile_size_px) {
        return;
    }

    uint bin = tgid.y * SF_SHADER_SUBTILES_AXIS + tgid.x;
    bool overflow = subtile_counts[bin] > MAX_SEGS_PER_SUBTILE;
    uint count = overflow ? min(*flat_count_ptr, cfg.max_flat_segments) : subtile_counts[bin];
    uint base_offset = bin * MAX_SEGS_PER_SUBTILE;

    float2 px = float2(gid) + float2(0.5);
    // Start transparent so PDF_BG layer underneath shows cleanly through paper rules & ink.
    float4 accum = float4(0.0);

    // Two-pass blend: paper rules underneath (pass 0), strokes/ink above (pass 1).
    for (uint pass = 0u; pass < 2u; ++pass) {
        for (uint i = 0u; i < count; ++i) {
            uint seg_idx = overflow ? i : subtile_indices[base_offset + i];
            SFShaderFlatSegment seg = flat_segments[seg_idx];
            if (seg.r0 <= 0.0 && seg.r1 <= 0.0) { continue; }
            bool is_paper = (seg.flags & SF_SHADER_FLAG_PAPER_RULE) != 0u;
            if ((pass == 0u && !is_paper) || (pass == 1u && is_paper)) {
                continue;
            }

            float d = segment_or_shape_distance(px, seg);
            if (d >= 0.5) {
                continue;
            }

            // Segments of one stroke share a style index. Composite their union once,
            // preventing alpha buildup at joins and self-intersections.
            bool alreadyCovered = false;
            for (uint j = 0u; j < i; ++j) {
                uint other_idx = overflow ? j : subtile_indices[base_offset + j];
                SFShaderFlatSegment other = flat_segments[other_idx];
                if (other.style_index != seg.style_index || (other.r0 <= 0.0 && other.r1 <= 0.0)) continue;
                float other_d = segment_or_shape_distance(px, other);
                if (other_d < 0.5) { alreadyCovered = true; break; }
            }
            if (alreadyCovered) continue;
            float aa_cov = clamp(0.5 - d, 0.0, 1.0);
            for (uint j = i + 1u; j < count; ++j) {
                uint other_idx = overflow ? j : subtile_indices[base_offset + j];
                SFShaderFlatSegment other = flat_segments[other_idx];
                if (other.style_index != seg.style_index || (other.r0 <= 0.0 && other.r1 <= 0.0)) continue;
                float other_d = segment_or_shape_distance(px, other);
                aa_cov = max(aa_cov, clamp(0.5 - other_d, 0.0, 1.0));
            }
            SFShaderStyleRecord st = styles[seg.style_index];
            float4 st_color = float4(st.color);
            float src_a = st_color.a * aa_cov;
            if ((seg.flags & SF_SHADER_FLAG_PENCIL_GRAIN) != 0u) {
                float2 world_px = float2(cfg.tile_world_origin) + px / cfg.lod_scale;
                float g = hash_grain(floor(world_px * 0.75));
                src_a *= mix(0.6, 1.05, g);
            }
            if ((seg.flags & SF_SHADER_FLAG_HIGHLIGHTER) != 0u) {
                src_a *= 0.45;
            }

            float3 src_rgb = st_color.rgb * src_a;
            // Porter-Duff SrcOver in premultiplied space.
            accum = float4(src_rgb + accum.rgb * (1.0 - src_a), src_a + accum.a * (1.0 - src_a));
        }
    }

    out_tile.write(accum, gid);
}
