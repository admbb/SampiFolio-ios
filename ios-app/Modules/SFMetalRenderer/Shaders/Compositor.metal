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

static inline float aa_grid_line(float coord, float step, float half_w_world, float px_world) {
    float cell = abs(fract(coord / step + 0.5) - 0.5) * step;
    float cov = clamp(0.5 + (half_w_world - cell) / max(px_world, 1e-4), 0.0, 1.0);
    // Fade smoothly when lines pack tighter than 6 screen pixels to prevent moire.
    float step_px = step / max(px_world, 1e-4);
    float fade = smoothstep(4.0, 10.0, step_px);
    return cov * fade;
}

static inline float aa_single_line(float dist, float half_w_world, float px_world) {
    return clamp(0.5 + (half_w_world - abs(dist)) / max(px_world, 1e-4), 0.0, 1.0);
}

static inline float compute_paper_alpha(
    float2 world,
    float2 page_size,
    uint style,
    float density_scale,
    float px_world
) {
    if (style == 0u) {
        return 0.0;
    }
    float step = 40.0 * clamp(density_scale, 0.25, 4.0);
    float thin = max(0.55, px_world * 0.5);
    float thick = max(1.15, px_world * 0.85);
    float a = 0.0;

    if (style == 1u) { // LINED
        a = aa_grid_line(world.y, step, thin, px_world);
    } else if (style == 2u) { // GRID
        a = max(aa_grid_line(world.x, step, thin, px_world),
                aa_grid_line(world.y, step, thin, px_world));
    } else if (style == 3u) { // DOT
        float2 cell = (fract(world / step + 0.5) - 0.5) * step;
        float r = max(1.65, px_world * 1.15);
        float d = length(cell);
        float step_px = step / max(px_world, 1e-4);
        a = clamp(0.5 + (r - d) / max(px_world, 1e-4), 0.0, 1.0) * smoothstep(5.0, 12.0, step_px);
    } else if (style == 4u) { // CORNELL
        a = aa_grid_line(world.y, step, thin, px_world) * 0.85;
        float cue = aa_single_line(world.x - page_size.x * 0.28, thick, px_world);
        float summary = aa_single_line(world.y - page_size.y * 0.80, thick, px_world);
        a = max(a, max(cue, summary));
    } else if (style == 5u) { // ENGINEERING
        float minor = step * 0.5;
        float minor_a = max(aa_grid_line(world.x, minor, thin * 0.75, px_world),
                            aa_grid_line(world.y, minor, thin * 0.75, px_world)) * 0.65;
        float major_step = minor * 5.0;
        float major_a = max(aa_grid_line(world.x, major_step, thick, px_world),
                            aa_grid_line(world.y, major_step, thick, px_world));
        a = max(minor_a, major_a);
    } else if (style == 6u) { // TRIGONOMETRIC
        float grid_a = max(aa_grid_line(world.x, step, thin, px_world),
                           aa_grid_line(world.y, step, thin, px_world)) * 0.8;
        float cx = page_size.x * 0.5;
        float cy = page_size.y * 0.5;
        float axis_a = max(aa_single_line(world.x - cx, thick * 1.35, px_world),
                           aa_single_line(world.y - cy, thick * 1.35, px_world));
        a = max(grid_a, axis_a);
    } else if (style == 7u) { // OBLIQUE
        float horiz = aa_grid_line(world.y, step, thin, px_world);
        float diag_coord = (world.x + world.y) * 0.70710678;
        float diag = aa_grid_line(diag_coord, step * 0.70710678, thin * 0.9, px_world);
        a = max(horiz, diag);
    } else if (style == 8u) { // POLAR
        float2 c = page_size * 0.5;
        float2 v = world - c;
        float r = length(v);
        float ring_step = step * 1.5;
        float ring_a = aa_grid_line(r, ring_step, thin, px_world);
        float major_ring = aa_grid_line(r, ring_step * 2.0, thick, px_world);
        float ang = atan2(v.y, v.x);
        float sector = 0.52359878; // 30 degrees
        float ang_dist = abs(fract(ang / sector + 0.5) - 0.5) * sector * max(r, 1.0);
        float spoke_a = clamp(0.5 + (thin - ang_dist) / max(px_world, 1e-4), 0.0, 1.0) * smoothstep(8.0, 24.0, r);
        a = max(max(ring_a, major_ring), spoke_a * 0.8);
    } else if (style == 9u) { // NUMBER_LINES
        float row_step = step * 3.0;
        float row_coord = (fract(world.y / row_step + 0.5) - 0.5) * row_step;
        float axis_a = aa_single_line(row_coord, thick, px_world);
        float tick_mask = 1.0 - smoothstep(6.0, 10.0, abs(row_coord));
        float tick_a = aa_grid_line(world.x, step, thin, px_world) * tick_mask;
        a = max(axis_a, tick_a);
    } else if (style == 10u) { // THREE_COLUMNS
        a = aa_grid_line(world.y, step, thin, px_world) * 0.85;
        float c1 = aa_single_line(world.x - page_size.x * 0.10, thick, px_world);
        float c2 = aa_single_line(world.x - page_size.x * 0.55, thick, px_world);
        a = max(a, max(c1, c2));
    }
    return clamp(a, 0.0, 1.0);
}

fragment float4 paper_backdrop_fs(
    FullscreenOut in [[stage_in]],
    constant SFGpuCameraUniform &cam [[buffer(0)]]
) {
    float2 world = (in.screen_px - float2(cam.offset)) * cam.inv_scale;
    float2 ps = float2(cam.page_size);
    float px_world = max(cam.inv_scale / max(cam.content_scale, 1e-4f), 1e-4f);
    bool is_infinite = (cam.canvas_mode == 1u);
    bool inside = is_infinite || (world.x >= 0.0 && world.y >= 0.0 && world.x <= ps.x && world.y <= ps.y);

    if (inside) {
        float3 base_rgb = float4(cam.page_color).rgb;
        if (cam.paper_style != 0u && cam.paper_opacity > 0.001) {
            float3 rule_rgb = float4(cam.rule_color).rgb;
            float rule_a = compute_paper_alpha(world, ps, cam.paper_style, cam.paper_density_scale, px_world);
            float blend_a = rule_a * clamp(cam.paper_opacity, 0.0, 1.0) * float4(cam.rule_color).a;
            base_rgb = mix(base_rgb, rule_rgb, blend_a);
        }
        return float4(base_rgb, 1.0);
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
    if (quad.rotation_rad != 0.0f) {
        float2 d = (corner - 0.5f) * wr.zw;
        float c = cos(quad.rotation_rad), s = sin(quad.rotation_rad);
        world = wr.xy + 0.5f * wr.zw + float2(c*d.x - s*d.y, s*d.x + c*d.y);
    }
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
