// Layer A: Ultra-low-latency real-time active stroke triangle-strip shader.
// Renders the in-flight Apple Pencil stroke (including predicted tail) directly to
// the screen with analytical signed-distance AA and optional graphite grain.

#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

struct LiveVaryings {
    float4 position [[position]];
    float2 uv;
    float4 color;
    float edge_dist;
    float hardness;
    float half_width;
    uint flags [[flat]];
};

static inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

vertex LiveVaryings live_stroke_vs(
    const device SFShaderLiveVertex *vertices [[buffer(0)]],
    constant SFGpuCameraUniform &cam [[buffer(1)]],
    uint vid [[vertex_id]]
) {
    SFShaderLiveVertex v = vertices[vid];
    float2 wp = float2(v.pos);
    float2 sp = wp * cam.scale + float2(cam.offset);
    float2 vp = max(float2(cam.viewport_size), float2(1.0));
    float2 ndc = float2(
        (sp.x / vp.x) * 2.0 - 1.0,
        1.0 - (sp.y / vp.y) * 2.0
    );

    LiveVaryings out;
    out.position = float4(ndc, 0.0, 1.0);
    out.uv = float2(v.uv);
    out.color = float4(v.color);
    out.edge_dist = v.edge_dist;
    out.hardness = v.hardness;
    out.half_width = v.half_width;
    out.flags = v.flags;
    return out;
}

fragment float4 live_stroke_fs(LiveVaryings in [[stage_in]]) {
    // Symmetric isotropic 1.0 px anti-aliased edge falloff aligned with FineRasterAA.metal
    float dist = abs(in.edge_dist);
    float px_w = max(length(float2(dfdx(dist), dfdy(dist))), 1e-4);
    float half_aa = clamp(px_w * 0.5, 0.002, 0.5);
    float inner = clamp(in.hardness, 0.3, 1.0);
    float edge_lo = (inner >= 0.95) ? (1.0 - half_aa) : min(inner, 1.0 - half_aa);
    float edge_hi = 1.0 + half_aa;
    float coverage = 1.0 - smoothstep(edge_lo, edge_hi, dist);

    if (coverage <= 0.002) {
        discard_fragment();
    }

    if ((in.flags & SF_SHADER_FLAG_DASHED) != 0u) {
        // Geometry preview uses pressure 0.72: half-width is 0.553 * base width.
        float width = max(in.half_width / 0.553, 0.5);
        if (fmod(max(in.uv.x, 0.0), width * 5.0) >= width * 3.0) discard_fragment();
    }
    float alpha = in.color.a * coverage;
    if ((in.flags & SF_SHADER_FLAG_HIGHLIGHTER) != 0u) alpha *= 0.45;
    if ((in.flags & SF_SHADER_FLAG_PENCIL_GRAIN) != 0u) {
        float grain = hash21(floor(in.uv * float2(1.4, 16.0)));
        alpha *= mix(0.62, 1.05, grain);
    }

    // Premultiplied alpha output for crisp compositing over paper/PDF/static tiles.
    alpha = saturate(alpha);
    float3 rgb = in.color.rgb * alpha;
    return float4(rgb, alpha);
}
