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

kernel void fine_raster_aa_cs(
    const device SFShaderFlatSegment *flat_segments [[buffer(0)]],
    const device SFShaderStyleRecord *styles [[buffer(1)]],
    const device uint *subtile_counts [[buffer(2)]],
    const device uint *subtile_indices [[buffer(3)]],
    constant SFGpuComputeConfig &cfg [[buffer(4)]],
    texture2d<float, access::write> out_tile [[texture(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 tgid [[threadgroup_position_in_grid]]
) {
    if (gid.x >= cfg.tile_size_px || gid.y >= cfg.tile_size_px) {
        return;
    }

    uint bin = tgid.y * SF_SHADER_SUBTILES_AXIS + tgid.x;
    uint count = min(subtile_counts[bin], MAX_SEGS_PER_SUBTILE);
    uint base_offset = bin * MAX_SEGS_PER_SUBTILE;

    float2 px = float2(gid) + float2(0.5);
    // Start transparent so PDF_BG layer underneath shows cleanly through paper rules & ink.
    float4 accum = float4(0.0);

    // Two-pass blend: paper rules underneath (pass 0), strokes/ink above (pass 1).
    for (uint pass = 0u; pass < 2u; ++pass) {
        for (uint i = 0u; i < count; ++i) {
            uint seg_idx = subtile_indices[base_offset + i];
            SFShaderFlatSegment seg = flat_segments[seg_idx];
            bool is_paper = (seg.flags & SF_SHADER_FLAG_PAPER_RULE) != 0u;
            if ((pass == 0u && !is_paper) || (pass == 1u && is_paper)) {
                continue;
            }

            float d = sd_tapered_segment(px, float2(seg.a), float2(seg.b), seg.r0, seg.r1);
            if (d > 1.0) {
                continue;
            }

            SFShaderStyleRecord st = styles[seg.style_index];
            float4 st_color = float4(st.color);
            float aa_cov = clamp(0.5 - d, 0.0, 1.0);
            float src_a = st_color.a * aa_cov;
            if ((seg.flags & SF_SHADER_FLAG_PENCIL_GRAIN) != 0u) {
                float g = hash_grain(px * 0.75);
                src_a *= mix(0.6, 1.05, g);
            }
            if ((seg.flags & SF_SHADER_FLAG_HIGHLIGHTER) != 0u) {
                src_a = min(src_a, st.opacity * 0.45);
            }

            float3 src_rgb = st_color.rgb * src_a;
            // Porter-Duff SrcOver in premultiplied space.
            accum = float4(src_rgb + accum.rgb * (1.0 - src_a), src_a + accum.a * (1.0 - src_a));
        }
    }

    out_tile.write(accum, gid);
}
