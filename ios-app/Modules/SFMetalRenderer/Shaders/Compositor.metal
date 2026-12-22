// Single-pass 120Hz ProMotion frame compositor.
// Paper backdrop, CGPDFPage 512x512 tiles, GPU Compute static ink + grid tiles,
// and high-DPI KaTeX formula quads all share ONE `SFGpuCameraUniform` so pinch-zoom
// and inertial scroll stay pixel-locked to the exact same frame.

#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

struct FullscreenOut {
    float4 position [[position]];
    float2 screen_px;
};

vertex FullscreenOut paper_backdrop_vs(
    constant SFGpuCameraUniform &cam [[buffer(0)]],
    uint vid [[vertex_id]]
) {
    float2 pos = float2((vid == 2u) ? 3.0 : -1.0, (vid == 1u) ? -3.0 : 1.0);
    float2 vp = max(float2(cam.viewport_size), float2(1.0));
    FullscreenOut out;
    out.position = float4(pos, 0.0, 1.0);
    out.screen_px = float2((pos.x * 0.5 + 0.5) * vp.x, (0.5 - pos.y * 0.5) * vp.y);
    return out;
}

fragment float4 paper_backdrop_fs(
    FullscreenOut in [[stage_in]],
    constant SFGpuCameraUniform &cam [[buffer(0)]]
) {
    float2 world = (in.screen_px - float2(cam.offset)) * cam.inv_scale;
    float2 ps = float2(cam.page_size);
    bool inside = (world.x >= 0.0 && world.y >= 0.0 && world.x <= ps.x && world.y <= ps.y);

    if (inside) {
        return float4(float4(cam.page_color).rgb, 1.0);
    }

    // Subtle soft drop shadow around the A4 page sheet.
    float2 q = max(float2(0.0) - world, world - ps);
    float dist = length(max(q, float2(0.0)));
    float shadow = exp(-dist * 0.06 * max(cam.scale, 0.4)) * 0.14;
    float3 desk = mix(float4(cam.desk_color).rgb, float3(0.0), shadow);
    return float4(desk, 1.0);
}

struct QuadVaryings {
    float4 position [[position]];
    float2 uv;
    float4 tint;
    float opacity;
};

vertex QuadVaryings tile_quad_vs(
    constant SFGpuCameraUniform &cam [[buffer(0)]],
    constant SFGpuDrawQuad &quad [[buffer(1)]],
    uint vid [[vertex_id]]
) {
    // 2 triangles (6 vertices) or triangle strip (4 vertices): 0=(0,0), 1=(0,1), 2=(1,0), 3=(1,1)
    float2 corner = float2((vid & 2u) ? 1.0 : 0.0, (vid & 1u) ? 1.0 : 0.0);
    float4 wr = float4(quad.world_rect);
    float4 uvr = float4(quad.uv_rect);

    float2 world = wr.xy + corner * wr.zw;
    float2 screen = world * cam.scale + float2(cam.offset);
    float2 vp = max(float2(cam.viewport_size), float2(1.0));
    float2 ndc = float2(
        (screen.x / vp.x) * 2.0 - 1.0,
        1.0 - (screen.y / vp.y) * 2.0
    );

    QuadVaryings out;
    out.position = float4(ndc, 0.0, 1.0);
    out.uv = mix(uvr.xy, uvr.zw, corner);
    out.tint = float4(quad.tint);
    out.opacity = quad.opacity;
    return out;
}

fragment float4 tile_quad_fs(
    QuadVaryings in [[stage_in]],
    texture2d<float> tex [[texture(0)]],
    sampler samp [[sampler(0)]]
) {
    float4 c = tex.sample(samp, in.uv);
    return c * in.tint * in.opacity;
}
