// Overlay effects: Apple Pencil Hover reticle, tilt ellipse indicator,
// laser trail, and smart-shape / lasso indicators.

#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

struct HoverVaryings {
    float4 position [[position]];
    float2 local;
    float4 color;
};

vertex HoverVaryings hover_reticle_vs(
    constant SFGpuCameraUniform &cam [[buffer(0)]],
    constant SFOverlayUniform &ov [[buffer(1)]],
    uint vid [[vertex_id]]
) {
    float2 corner = float2((vid & 2u) ? 1.0 : -1.0, (vid & 1u) ? 1.0 : -1.0);
    float r = max(ov.hover_radius, 4.0);
    float2 world = float2(ov.hover_world_pos) + corner * (r * 1.4);
    float2 screen = world * cam.scale + float2(cam.offset);
    float2 vp = max(float2(cam.viewport_size), float2(1.0));
    float2 ndc = float2(
        (screen.x / vp.x) * 2.0 - 1.0,
        1.0 - (screen.y / vp.y) * 2.0
    );

    HoverVaryings out;
    out.position = float4(ndc, 0.0, 1.0);
    out.local = corner * 1.4;
    out.color = float4(ov.color);
    return out;
}

fragment float4 hover_reticle_fs(HoverVaryings in [[stage_in]]) {
    float d = length(in.local);
    float ring = 1.0 - smoothstep(0.06, 0.14, abs(d - 1.0));
    float center_dot = 1.0 - smoothstep(0.08, 0.16, d);
    float a = clamp(ring * 0.85 + center_dot * 0.55, 0.0, 1.0) * in.color.a;
    if (a <= 0.005) {
        discard_fragment();
    }
    return float4(in.color.rgb * a, a);
}
