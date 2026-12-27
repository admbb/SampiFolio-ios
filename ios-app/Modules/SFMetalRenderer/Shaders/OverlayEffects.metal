// Overlay effects: Apple Pencil Hover reticle, tilt ellipse indicator,
// laser trail, and smart-shape / lasso indicators.

#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

struct HoverVaryings {
    float4 position [[position]];
    float2 local;
    float4 color;
    float mode; // < 0: eraser ring, >= 0: ink micro-dot
};

vertex HoverVaryings hover_reticle_vs(
    constant SFGpuCameraUniform &cam [[buffer(0)]],
    constant SFOverlayUniform &ov [[buffer(1)]],
    uint vid [[vertex_id]]
) {
    float2 corner = float2((vid & 2u) ? 1.0 : -1.0, (vid & 1u) ? 1.0 : -1.0);
    float r = max(ov.hover_radius, 0.5);
    float extent = ov.hover_altitude < 0.0 ? max(1.35f, 1.0f + 3.0f / max(r * cam.scale, 0.01f)) : 1.35f;
    float2 world = float2(ov.hover_world_pos) + corner * (r * extent);
    float2 screen = world * cam.scale + float2(cam.offset);
    float2 vp = max(float2(cam.viewport_size), float2(1.0));
    float2 ndc = float2(
        (screen.x / vp.x) * 2.0 - 1.0,
        1.0 - (screen.y / vp.y) * 2.0
    );

    HoverVaryings out;
    out.position = float4(ndc, 0.0, 1.0);
    out.local = corner * extent;
    out.color = float4(ov.color);
    out.mode = ov.hover_altitude;
    return out;
}

fragment float4 hover_reticle_fs(HoverVaryings in [[stage_in]]) {
    float d = length(in.local);
    float aa = max(fwidth(d), 0.06);
    float a = 0.0;
    float3 rgb = in.color.rgb;

    if (in.mode < 0.0) {
        // Eraser: clean, subtle hollow ring matching Apple Notes.
        float px = max(fwidth(d), 0.00001f);
        float ring = 1.0 - smoothstep(0.45 * px, 1.25 * px, abs(d - 1.0));
        float halo = 0.45 * (1.0 - smoothstep(0.25 * px, 1.25 * px, abs(d - 1.0 - 1.4 * px)));
        rgb = mix(rgb, 1.0 - rgb, halo * (1.0 - ring) / max(ring + halo * (1.0 - ring), 0.0001f));
        a = (ring + halo * (1.0 - ring)) * in.color.a;
    } else {
        // Ink preview: faint, tiny dot tinted with current brush color.
        float fill = 1.0 - smoothstep(0.88 - aa, 0.88 + aa, d);
        a = fill * in.color.a;
        // Add a faint neutral rim when the selected ink is very light/white.
        float luma = dot(rgb, float3(0.299, 0.587, 0.114));
        if (luma > 0.82) {
            float rim = 1.0 - smoothstep(0.06, 0.06 + aa, abs(d - 0.92));
            float rim_a = rim * 0.28;
            if (rim_a > a) {
                rgb = float3(0.25);
                a = rim_a;
            }
        }
    }

    if (a <= 0.005) {
        discard_fragment();
    }
    return float4(rgb * a, a);
}
