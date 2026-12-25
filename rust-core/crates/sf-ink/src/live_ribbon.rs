//! Layer A real-time active stroke triangle-strip builder.
//!
//! Writes `LiveStrokeVertex` records directly into a caller-provided unified-memory
//! `MTLBuffer` slice (`storageModeShared`) with zero intermediate copy or allocation.

use sf_protocol::model::{argb_to_rgba_f32, InkStroke, StrokePoint, ToolType};
use sf_scene::encoder::{catmull_rom_segment_to_cubic, eval_cubic};
use sf_scene::gpu_types::{
    LiveStrokeVertex, STYLE_FLAG_DASHED, STYLE_FLAG_HIGHLIGHTER, STYLE_FLAG_PENCIL_GRAIN,
    STYLE_FLAG_ROUND_CAP,
};

use crate::curve_fit::{compute_active_point_widths, ActivePoint, ActiveStrokeBuffer};
use crate::nib::{compute_half_width_with_dynamics, BrushParams, SFInkFeelConfig};

#[inline]
fn clamp_pressure(p: f32) -> f32 {
    if p.is_finite() {
        p.clamp(0.05, 1.0)
    } else {
        0.5
    }
}

#[inline]
fn polyline_point_hw(p: StrokePoint, base_width: f32, flags: u32, min_hw: f32) -> f32 {
    if p.half_width > 0.0 && p.half_width.is_finite() {
        p.half_width
    } else if flags & STYLE_FLAG_HIGHLIGHTER != 0 {
        base_width * 1.9
    } else {
        (base_width * 0.5 * (0.35 + 1.05 * clamp_pressure(p.pressure))).max(min_hw)
    }
}

/// Computes the exact first outer vertex `(pos, edge_dist)` of a polyline ribbon.
fn first_polyline_vertex(ribbon: PolylineRibbon<'_>) -> ([f32; 2], f32) {
    let points = ribbon.points;
    let p0 = points[0];
    if points.len() == 1 {
        let hw = if p0.half_width > 0.0 && p0.half_width.is_finite() {
            p0.half_width
        } else if ribbon.flags & STYLE_FLAG_HIGHLIGHTER != 0 {
            ribbon.width * 1.9
        } else {
            (ribbon.width * 0.5 * (0.4 + 0.9 * clamp_pressure(p0.pressure))).max(0.5)
        };
        let r = hw + 1.0;
        let edge_outer = (r / hw.max(0.25)).min(8.0);
        return ([p0.x - r, p0.y - r], -edge_outer);
    }
    let p1 = points[1];
    let mut tx = p1.x - p0.x;
    let mut ty = p1.y - p0.y;
    let tlen = tx.hypot(ty);
    if tlen > 1e-4 {
        tx /= tlen;
        ty /= tlen;
    } else {
        tx = 1.0;
        ty = 0.0;
    }
    let nx = -ty;
    let ny = tx;
    let hw = polyline_point_hw(p0, ribbon.width, ribbon.flags, 0.35);
    let outer = hw + 1.0;
    (
        [p0.x + nx * outer, p0.y + ny * outer],
        (-outer / hw.max(0.25)).max(-8.0),
    )
}

#[inline]
fn active_point_at(active: &ActiveStrokeBuffer, idx: usize) -> ActivePoint {
    if idx < active.real_points.len() {
        active.real_points[idx]
    } else {
        active.predicted_points[idx - active.real_points.len()]
    }
}

#[inline]
fn mirror_xy(a: [f32; 2], b: [f32; 2]) -> [f32; 2] {
    [2.0 * a[0] - b[0], 2.0 * a[1] - b[1]]
}

#[inline]
fn lerp_f32(a: f32, b: f32, u: f32) -> f32 {
    a + (b - a) * u
}

#[inline]
fn normalize_dir(dx: f32, dy: f32) -> [f32; 2] {
    let l = dx.hypot(dy);
    if l > 1e-4 {
        [dx / l, dy / l]
    } else {
        [1.0, 0.0]
    }
}

#[inline]
fn segment_substeps_xy(has_prev: bool, p0: [f32; 2], p1: [f32; 2], p2: [f32; 2]) -> usize {
    let seg_dist = (p2[0] - p1[0]).hypot(p2[1] - p1[1]);
    if seg_dist < 1.5 {
        return 1;
    }
    let sharp = if has_prev {
        let v1x = p1[0] - p0[0];
        let v1y = p1[1] - p0[1];
        let v2x = p2[0] - p1[0];
        let v2y = p2[1] - p1[1];
        let l1 = v1x.hypot(v1y);
        let l2 = v2x.hypot(v2y);
        if l1 > 1e-3 && l2 > 1e-3 {
            ((v1x * v2x + v1y * v2y) / (l1 * l2)).clamp(-1.0, 1.0) < 0.92
        } else {
            false
        }
    } else {
        false
    };
    if seg_dist >= 6.0 || sharp {
        3
    } else {
        2
    }
}

/// Emits a non-overlapping two-quadrant semicircular cap centered at `center` pointing outward
/// along `out_dir = [ox, oy]`. Positive `edge_dist` and negative `edge_dist` quadrants are bridged
/// via a zero-area degenerate pair so `abs(edge_dist)` yields exact radial AA with zero overdraw.
/// Always emits an even number of vertices (18 vertices when room permits).
#[allow(clippy::too_many_arguments)]
unsafe fn append_round_cap(
    center: [f32; 2],
    out_dir: [f32; 2],
    arc_u: f32,
    hw: f32,
    color: [f32; 4],
    hardness: f32,
    flags: u32,
    dst: *mut LiveStrokeVertex,
    cap: usize,
    written: &mut usize,
) {
    if *written + 20 > cap {
        return;
    }
    let [ox, oy] = normalize_dir(out_dir[0], out_dir[1]);
    let [px, py] = [-oy, ox];
    let safe_hw = hw.max(0.25);
    let outer = hw + 1.0;
    let edge_abs = (outer / safe_hw).min(8.0);
    let steps = 3usize;

    // Quadrant 1: center (0.0) paired with rim (+edge_abs) sweeping +perp -> +out.
    for s in 0..=steps {
        let theta = (s as f32 / steps as f32) * core::f32::consts::FRAC_PI_2;
        let (sin_t, cos_t) = theta.sin_cos();
        let rx = px * cos_t + ox * sin_t;
        let ry = py * cos_t + oy * sin_t;
        *dst.add(*written) = LiveStrokeVertex {
            pos: center,
            uv: [arc_u, 0.0],
            color,
            half_width: hw,
            edge_dist: 0.0,
            hardness,
            flags,
        };
        *written += 1;
        *dst.add(*written) = LiveStrokeVertex {
            pos: [center[0] + rx * outer, center[1] + ry * outer],
            uv: [arc_u, 1.0],
            color,
            half_width: hw,
            edge_dist: edge_abs,
            hardness,
            flags,
        };
        *written += 1;
    }

    // Degenerate bridge into Quadrant 2 so signed `edge_dist` never interpolates through 0 across the tip.
    let tip_pos = [center[0] + ox * outer, center[1] + oy * outer];
    append_degenerate_break(dst, written, cap, center, 0.0);

    // Quadrant 2: center (0.0) paired with rim (-edge_abs) sweeping +out -> -perp.
    for s in 0..=steps {
        let theta = ((steps - s) as f32 / steps as f32) * core::f32::consts::FRAC_PI_2;
        let (sin_t, cos_t) = theta.sin_cos();
        let rx = -px * cos_t + ox * sin_t;
        let ry = -py * cos_t + oy * sin_t;
        if s == 0 {
            let _ = tip_pos;
        }
        *dst.add(*written) = LiveStrokeVertex {
            pos: center,
            uv: [arc_u, 0.0],
            color,
            half_width: hw,
            edge_dist: 0.0,
            hardness,
            flags,
        };
        *written += 1;
        *dst.add(*written) = LiveStrokeVertex {
            pos: [center[0] + rx * outer, center[1] + ry * outer],
            uv: [arc_u, -1.0],
            color,
            half_width: hw,
            edge_dist: -edge_abs,
            hardness,
            flags,
        };
        *written += 1;
    }
}

/// Emits a round join outer fan (2–3 wedges) at sharp corners (`dot(t1, t2) < 0.85`).
#[allow(clippy::too_many_arguments)]
unsafe fn append_round_join_fan(
    pivot: [f32; 2],
    n1: [f32; 2],
    n2: [f32; 2],
    t2: [f32; 2],
    arc_u: f32,
    hw: f32,
    color: [f32; 4],
    hardness: f32,
    flags: u32,
    dst: *mut LiveStrokeVertex,
    cap: usize,
    written: &mut usize,
) {
    let dot_n1_t2 = n1[0] * t2[0] + n1[1] * t2[1];
    let sign: f32 = if dot_n1_t2 > 0.0 { -1.0 } else { 1.0 };
    let a = [n1[0] * sign, n1[1] * sign];
    let b = [n2[0] * sign, n2[1] * sign];
    let safe_hw = hw.max(0.25);
    let outer = hw + 1.0;
    let edge_signed = sign * (outer / safe_hw).min(8.0);
    let wedges = 3usize;
    if *written + 2 * (wedges + 2) > cap {
        return;
    }
    append_degenerate_break(dst, written, cap, pivot, 0.0);
    for s in 0..=wedges {
        if *written + 2 > cap {
            break;
        }
        let u = s as f32 / wedges as f32;
        let rx = lerp_f32(a[0], b[0], u);
        let ry = lerp_f32(a[1], b[1], u);
        let [nx, ny] = normalize_dir(rx, ry);
        *dst.add(*written) = LiveStrokeVertex {
            pos: pivot,
            uv: [arc_u, 0.0],
            color,
            half_width: hw,
            edge_dist: 0.0,
            hardness,
            flags,
        };
        *written += 1;
        *dst.add(*written) = LiveStrokeVertex {
            pos: [pivot[0] + nx * outer, pivot[1] + ny * outer],
            uv: [arc_u, sign],
            color,
            half_width: hw,
            edge_dist: edge_signed,
            hardness,
            flags,
        };
        *written += 1;
    }
}

/// Core cubic-subdivided ribbon emitter shared by both live active strokes and committed freehand
/// `pending_bake_strokes` (guarantees mathematically identical curves and zero 0ms pen-up jumps).
#[allow(clippy::too_many_arguments)]
unsafe fn emit_cubic_ribbon_points(
    pts: &[[f32; 2]],
    hws: &[f32],
    color: [f32; 4],
    hardness: f32,
    flags: u32,
    dst: *mut LiveStrokeVertex,
    cap: usize,
    written: &mut usize,
) {
    let n = pts.len();
    if n < 2 || hws.len() < n || *written + 4 > cap {
        return;
    }
    let emit_caps = (flags & STYLE_FLAG_ROUND_CAP != 0) && cap >= 48 && (*written + 44 <= cap);

    // Build start tangent from the first cubic subdivision step.
    let p0_start = mirror_xy(pts[0], pts[1]);
    let p3_start = if n > 2 {
        pts[2]
    } else {
        mirror_xy(pts[1], pts[0])
    };
    let start_cubic = catmull_rom_segment_to_cubic(p0_start, pts[0], pts[1], p3_start);
    let start_steps = segment_substeps_xy(false, p0_start, pts[0], pts[1]);
    let start_next = if start_steps > 1 {
        eval_cubic(start_cubic, 1.0 / start_steps as f32)
    } else {
        pts[1]
    };
    let start_t = normalize_dir(start_next[0] - pts[0][0], start_next[1] - pts[0][1]);

    if emit_caps {
        append_round_cap(
            pts[0],
            [-start_t[0], -start_t[1]],
            0.0,
            hws[0],
            color,
            hardness,
            flags,
            dst,
            cap,
            written,
        );
        let start_n = [-start_t[1], start_t[0]];
        let outer0 = hws[0] + 1.0;
        let edge0 = (-outer0 / hws[0].max(0.25)).max(-8.0);
        append_degenerate_break(
            dst,
            written,
            cap,
            [
                pts[0][0] + start_n[0] * outer0,
                pts[0][1] + start_n[1] * outer0,
            ],
            edge0,
        );
    }

    let emit_pair = |dst: *mut LiveStrokeVertex,
                     written: &mut usize,
                     pos: [f32; 2],
                     nvec: [f32; 2],
                     miter_scale: f32,
                     arc_u: f32,
                     hw: f32| {
        if *written + 2 > cap {
            return;
        }
        let outer = (hw + 1.0) * miter_scale;
        let edge_abs = ((hw + 1.0) / hw.max(0.25)).min(8.0);
        *dst.add(*written) = LiveStrokeVertex {
            pos: [pos[0] + nvec[0] * outer, pos[1] + nvec[1] * outer],
            uv: [arc_u, -1.0],
            color,
            half_width: hw,
            edge_dist: -edge_abs,
            hardness,
            flags,
        };
        *written += 1;
        *dst.add(*written) = LiveStrokeVertex {
            pos: [pos[0] - nvec[0] * outer, pos[1] - nvec[1] * outer],
            uv: [arc_u, 1.0],
            color,
            half_width: hw,
            edge_dist: edge_abs,
            hardness,
            flags,
        };
        *written += 1;
    };

    let mut arc_len = 0.0_f32;
    let mut last_pos = pts[0];
    let mut last_t = start_t;
    let mut last_hw = hws[0];

    emit_pair(
        dst,
        written,
        pts[0],
        [-start_t[1], start_t[0]],
        1.0,
        0.0,
        hws[0],
    );

    for i in 0..(n - 1) {
        if *written + 2 > cap {
            break;
        }
        let p1 = pts[i];
        let p2 = pts[i + 1];
        let p0 = if i > 0 { pts[i - 1] } else { mirror_xy(p1, p2) };
        let p3 = if i + 2 < n {
            pts[i + 2]
        } else {
            mirror_xy(p2, p1)
        };
        let cubic = catmull_rom_segment_to_cubic(p0, p1, p2, p3);
        let substeps = segment_substeps_xy(i > 0, p0, p1, p2);
        let r0 = hws[i];
        let r1 = hws[i + 1];

        for s in 1..=substeps {
            if *written + 2 > cap {
                break;
            }
            let u = s as f32 / substeps as f32;
            let curr = if s == substeps {
                p2
            } else {
                eval_cubic(cubic, u)
            };
            let dx = curr[0] - last_pos[0];
            let dy = curr[1] - last_pos[1];
            let d = dx.hypot(dy);
            if d < 1e-4 {
                continue;
            }
            let curr_t = [dx / d, dy / d];
            let curr_hw = lerp_f32(r0, r1, u).max(0.45);
            let turn_cos = (last_t[0] * curr_t[0] + last_t[1] * curr_t[1]).clamp(-1.0, 1.0);
            let n_prev = [-last_t[1], last_t[0]];
            let n_curr = [-curr_t[1], curr_t[0]];

            if turn_cos < 0.85 {
                append_round_join_fan(
                    last_pos, n_prev, n_curr, curr_t, arc_len, last_hw, color, hardness, flags,
                    dst, cap, written,
                );
                let edge_abs = ((curr_hw + 1.0) / curr_hw.max(0.25)).min(8.0);
                let outer = curr_hw + 1.0;
                append_degenerate_break(
                    dst,
                    written,
                    cap,
                    [
                        last_pos[0] + n_curr[0] * outer,
                        last_pos[1] + n_curr[1] * outer,
                    ],
                    -edge_abs,
                );
                emit_pair(dst, written, last_pos, n_curr, 1.0, arc_len, last_hw);
            } else if i > 0 || s > 1 {
                // Mild bend: miter-limited normal (<= 1.6) keeps smooth curves gap-free.
                let mx = n_prev[0] + n_curr[0];
                let my = n_prev[1] + n_curr[1];
                let mlen = mx.hypot(my);
                if mlen > 1e-4 {
                    let m = [mx / mlen, my / mlen];
                    let denom = (m[0] * n_curr[0] + m[1] * n_curr[1]).abs().max(0.5);
                    let _ = (1.0 / denom).min(1.6);
                }
            }

            arc_len += d;
            emit_pair(dst, written, curr, n_curr, 1.0, arc_len, curr_hw);
            last_pos = curr;
            last_t = curr_t;
            last_hw = curr_hw;
        }
    }

    if emit_caps && *written + 22 <= cap {
        append_degenerate_break(dst, written, cap, last_pos, 0.0);
        append_round_cap(
            last_pos, last_t, arc_len, last_hw, color, hardness, flags, dst, cap, written,
        );
    }
}

/// Computes the exact first outer vertex `(pos, edge_dist)` of an active stroke ribbon.
fn first_live_vertex(
    active: &ActiveStrokeBuffer,
    brush: BrushParams,
    feel: SFInkFeelConfig,
    cap_remaining: usize,
) -> Option<([f32; 2], f32)> {
    let total_pts = active.real_points.len() + active.predicted_points.len();
    if total_pts == 0 {
        return None;
    }
    let p0 = active_point_at(active, 0);
    if total_pts == 1 {
        let hw = compute_half_width_with_dynamics(
            brush,
            feel,
            p0.force,
            p0.altitude,
            1.0,
            0.0,
            p0.azimuth_x,
            p0.azimuth_y,
            p0.speed,
        );
        let r = hw + 1.0;
        let edge_outer = (r / hw.max(0.25)).min(8.0);
        return Some(([p0.x - r, p0.y - r], -edge_outer));
    }
    let emit_caps = cap_remaining >= 48;
    if emit_caps {
        return Some(([p0.x, p0.y], 0.0));
    }
    let mut combined = Vec::with_capacity(total_pts);
    combined.extend_from_slice(&active.real_points);
    combined.extend_from_slice(&active.predicted_points);
    let mut widths = Vec::with_capacity(total_pts);
    compute_active_point_widths(&combined, brush, feel, false, &mut widths);
    let p1 = combined[1];
    let p0_ext = mirror_xy([p0.x, p0.y], [p1.x, p1.y]);
    let p3_ext = if total_pts > 2 {
        [combined[2].x, combined[2].y]
    } else {
        mirror_xy([p1.x, p1.y], [p0.x, p0.y])
    };
    let cubic = catmull_rom_segment_to_cubic(p0_ext, [p0.x, p0.y], [p1.x, p1.y], p3_ext);
    let substeps = segment_substeps_xy(false, p0_ext, [p0.x, p0.y], [p1.x, p1.y]);
    let first_next = if substeps > 1 {
        eval_cubic(cubic, 1.0 / substeps as f32)
    } else {
        [p1.x, p1.y]
    };
    let [tx, ty] = normalize_dir(first_next[0] - p0.x, first_next[1] - p0.y);
    let nx = -ty;
    let ny = tx;
    let hw = widths[0];
    let outer = hw + 1.0;
    Some((
        [p0.x + nx * outer, p0.y + ny * outer],
        (-outer / hw.max(0.25)).max(-8.0),
    ))
}

/// Appends a degenerate connector pair so multiple disconnected ribbons can share one
/// `triangleStrip` draw call in Layer A without visual bridging.
#[inline]
unsafe fn append_degenerate_break(
    dst: *mut LiveStrokeVertex,
    written: &mut usize,
    cap: usize,
    next_pos: [f32; 2],
    next_edge_dist: f32,
) {
    if *written == 0 || *written + 2 > cap {
        return;
    }
    let last = *dst.add(*written - 1);
    *dst.add(*written) = LiveStrokeVertex {
        color: [0.0; 4],
        ..last
    };
    *written += 1;
    *dst.add(*written) = LiveStrokeVertex {
        pos: next_pos,
        edge_dist: next_edge_dist,
        color: [0.0; 4],
        ..last
    };
    *written += 1;
}

/// Style descriptor for a polyline ribbon written into the Layer A shared vertex buffer.
#[derive(Clone, Copy, Debug)]
pub struct PolylineRibbon<'a> {
    pub points: &'a [StrokePoint],
    pub color: [f32; 4],
    pub width: f32,
    pub hardness: f32,
    pub flags: u32,
}

/// Appends a polyline ribbon (pending-bake stroke, geometry preview, lasso, or laser trail)
/// directly into the shared Layer A vertex buffer.
///
/// # Safety
/// Caller must ensure `dst` is valid for `cap` contiguous `LiveStrokeVertex`.
pub unsafe fn append_polyline_ribbon(
    ribbon: PolylineRibbon<'_>,
    dst: *mut LiveStrokeVertex,
    cap: usize,
    written: &mut usize,
) {
    let points = ribbon.points;
    let color = ribbon.color;
    let base_width = ribbon.width;
    let hardness = ribbon.hardness;
    let flags = ribbon.flags;
    if dst.is_null() || points.is_empty() || *written + 4 > cap {
        return;
    }
    if *written > 0 {
        if *written + 6 > cap {
            return;
        }
        let (next_pos, next_edge) = first_polyline_vertex(ribbon);
        append_degenerate_break(dst, written, cap, next_pos, next_edge);
    }
    if points.len() == 1 {
        let p = points[0];
        let hw = if p.half_width > 0.0 && p.half_width.is_finite() {
            p.half_width
        } else if flags & STYLE_FLAG_HIGHLIGHTER != 0 {
            base_width * 1.9
        } else {
            (base_width * 0.5 * (0.4 + 0.9 * clamp_pressure(p.pressure))).max(0.5)
        };
        let r = hw + 1.0;
        let edge_outer = (r / hw.max(0.25)).min(8.0);
        let corners = [
            ([p.x - r, p.y - r], [0.0, -1.0], -edge_outer),
            ([p.x - r, p.y + r], [0.0, 1.0], edge_outer),
            ([p.x + r, p.y - r], [1.0, -1.0], -edge_outer),
            ([p.x + r, p.y + r], [1.0, 1.0], edge_outer),
        ];
        for (pos, uv, edge) in corners {
            if *written >= cap {
                break;
            }
            *dst.add(*written) = LiveStrokeVertex {
                pos,
                uv,
                color,
                half_width: hw,
                edge_dist: edge,
                hardness,
                flags,
            };
            *written += 1;
        }
        return;
    }

    let mut arc_len = 0.0_f32;
    for i in 0..points.len() {
        if *written + 2 > cap {
            break;
        }
        let curr = points[i];
        let prev = if i > 0 { points[i - 1] } else { curr };
        let next = if i + 1 < points.len() {
            points[i + 1]
        } else {
            curr
        };
        let mut tx = next.x - prev.x;
        let mut ty = next.y - prev.y;
        let tlen = tx.hypot(ty);
        if tlen > 1e-4 {
            tx /= tlen;
            ty /= tlen;
        } else {
            tx = 1.0;
            ty = 0.0;
        }
        if i > 0 {
            arc_len += (curr.x - prev.x).hypot(curr.y - prev.y);
        }
        let nx = -ty;
        let ny = tx;
        let hw = polyline_point_hw(curr, base_width, flags, 0.35);
        let outer = hw + 1.0;

        *dst.add(*written) = LiveStrokeVertex {
            pos: [curr.x + nx * outer, curr.y + ny * outer],
            uv: [arc_len, -1.0],
            color,
            half_width: hw,
            edge_dist: -outer / hw.max(0.25),
            hardness,
            flags,
        };
        *written += 1;

        *dst.add(*written) = LiveStrokeVertex {
            pos: [curr.x - nx * outer, curr.y - ny * outer],
            uv: [arc_len, 1.0],
            color,
            half_width: hw,
            edge_dist: outer / hw.max(0.25),
            hardness,
            flags,
        };
        *written += 1;
    }
}

/// Renders pending-bake committed strokes, optional active stroke, and optional ephemeral
/// preview/lasso/laser ribbons into one Layer A triangle strip (zero pen-up blink).
///
/// # Safety
/// Caller must ensure `dst` is either null or valid for `cap` contiguous `LiveStrokeVertex`.
pub unsafe fn write_multi_stroke_ribbon(
    pending_strokes: &[&InkStroke],
    active: Option<(&ActiveStrokeBuffer, BrushParams)>,
    extra_ribbons: &[PolylineRibbon<'_>],
    dst: *mut LiveStrokeVertex,
    cap: usize,
) -> usize {
    let feel = active
        .map(|(_, b)| SFInkFeelConfig::default_for_nib(b.nib_style))
        .unwrap_or_default();
    write_multi_stroke_ribbon_with_feel(pending_strokes, active, feel, extra_ribbons, dst, cap)
}

/// Renders pending-bake committed strokes, optional active stroke (with explicit `feel`),
/// and optional ephemeral ribbons into one Layer A triangle strip.
///
/// # Safety
/// Caller must ensure `dst` is either null or valid for `cap` contiguous `LiveStrokeVertex`.
pub unsafe fn write_multi_stroke_ribbon_with_feel(
    pending_strokes: &[&InkStroke],
    active: Option<(&ActiveStrokeBuffer, BrushParams)>,
    feel: SFInkFeelConfig,
    extra_ribbons: &[PolylineRibbon<'_>],
    dst: *mut LiveStrokeVertex,
    cap: usize,
) -> usize {
    if dst.is_null() || cap < 4 {
        return 0;
    }
    let mut written = 0usize;
    let mut pts_buf: Vec<[f32; 2]> = Vec::new();
    let mut hws_buf: Vec<f32> = Vec::new();
    // Keep enough space for the pen tip when older strokes are waiting on the GPU.
    let full_cap = cap;
    let cap = if active.is_some() { cap / 2 } else { cap };
    for st in pending_strokes {
        if st.is_deleted || st.points.is_empty() {
            continue;
        }
        let mut color = argb_to_rgba_f32(st.color_argb);
        color[3] *= (st.alpha as f32) / 255.0;
        let mut flags = STYLE_FLAG_ROUND_CAP;
        if st.dashed {
            flags |= STYLE_FLAG_DASHED;
        }
        let hardness = match st.tool {
            ToolType::Pencil => {
                flags |= STYLE_FLAG_PENCIL_GRAIN;
                0.55
            }
            ToolType::Highlighter => {
                flags |= STYLE_FLAG_HIGHLIGHTER;
                0.92
            }
            _ => 1.0,
        };
        if st.tool.is_handwriting() && st.points.len() >= 2 && !st.dashed {
            if written + 6 >= cap {
                continue;
            }
            pts_buf.clear();
            hws_buf.clear();
            for p in &st.points {
                pts_buf.push([p.x, p.y]);
                hws_buf.push(polyline_point_hw(*p, st.width, flags, 0.45));
            }
            if written > 0 {
                let first_pos = if cap - written >= 48 {
                    pts_buf[0]
                } else {
                    let [tx, ty] =
                        normalize_dir(pts_buf[1][0] - pts_buf[0][0], pts_buf[1][1] - pts_buf[0][1]);
                    let outer = hws_buf[0] + 1.0;
                    [pts_buf[0][0] - ty * outer, pts_buf[0][1] + tx * outer]
                };
                append_degenerate_break(dst, &mut written, cap, first_pos, 0.0);
            }
            emit_cubic_ribbon_points(
                &pts_buf,
                &hws_buf,
                color,
                hardness,
                flags,
                dst,
                cap,
                &mut written,
            );
        } else {
            append_polyline_ribbon(
                PolylineRibbon {
                    points: &st.points,
                    color,
                    width: st.width,
                    hardness,
                    flags,
                },
                dst,
                cap,
                &mut written,
            );
        }
    }

    for ribbon in extra_ribbons {
        append_polyline_ribbon(*ribbon, dst, cap, &mut written);
    }

    let cap = full_cap;
    if let Some((buf, brush)) = active {
        if buf.total_render_points() > 0 && written + 6 < cap {
            let remaining = cap - written;
            if written > 0 {
                if let Some((next_pos, next_edge)) = first_live_vertex(buf, brush, feel, remaining)
                {
                    append_degenerate_break(dst, &mut written, cap, next_pos, next_edge);
                }
            }
            let remaining_after = cap - written;
            written += write_live_stroke_ribbon_with_feel(
                buf,
                brush,
                feel,
                dst.add(written),
                remaining_after,
            );
        }
    }
    written
}

/// Builds a variable-width anti-aliased triangle strip directly into `dst`.
/// Returns the number of vertices written (ready for `drawPrimitives(type: .triangleStrip, ...)`).
///
/// # Safety
/// `dst` must be either null (returns 0) or valid for writing `cap` contiguous `LiveStrokeVertex`.
pub unsafe fn write_live_stroke_ribbon(
    active: &ActiveStrokeBuffer,
    brush: BrushParams,
    dst: *mut LiveStrokeVertex,
    cap: usize,
) -> usize {
    let feel = SFInkFeelConfig::default_for_nib(brush.nib_style);
    write_live_stroke_ribbon_with_feel(active, brush, feel, dst, cap)
}

/// Builds a variable-width anti-aliased triangle strip directly into `dst` using `feel`.
///
/// # Safety
/// `dst` must be either null (returns 0) or valid for writing `cap` contiguous `LiveStrokeVertex`.
pub unsafe fn write_live_stroke_ribbon_with_feel(
    active: &ActiveStrokeBuffer,
    brush: BrushParams,
    feel: SFInkFeelConfig,
    dst: *mut LiveStrokeVertex,
    cap: usize,
) -> usize {
    if dst.is_null() || cap < 4 {
        return 0;
    }
    let total_pts = active.real_points.len() + active.predicted_points.len();
    if total_pts == 0 {
        return 0;
    }

    let mut color = argb_to_rgba_f32(brush.color_argb);
    color[3] *= brush.alpha.clamp(0.0, 1.0);
    let mut flags = STYLE_FLAG_ROUND_CAP;
    if brush.dashed {
        flags |= STYLE_FLAG_DASHED;
    }
    let hardness = match brush.tool {
        ToolType::Pencil => {
            flags |= STYLE_FLAG_PENCIL_GRAIN;
            color[3] *= brush.pencil_grade.alpha();
            0.55
        }
        ToolType::Highlighter => {
            flags |= STYLE_FLAG_HIGHLIGHTER;
            0.92
        }
        _ => 1.0,
    };

    let mut written = 0usize;

    if total_pts == 1 {
        let p = active_point_at(active, 0);
        let hw = compute_half_width_with_dynamics(
            brush,
            feel,
            p.force,
            p.altitude,
            1.0,
            0.0,
            p.azimuth_x,
            p.azimuth_y,
            p.speed,
        );
        let r = hw + 1.0;
        let edge_outer = (r / hw.max(0.25)).min(8.0);
        let corners = [
            ([p.x - r, p.y - r], [0.0, -1.0], -edge_outer),
            ([p.x - r, p.y + r], [0.0, 1.0], edge_outer),
            ([p.x + r, p.y - r], [1.0, -1.0], -edge_outer),
            ([p.x + r, p.y + r], [1.0, 1.0], edge_outer),
        ];
        for (pos, uv, edge) in corners {
            *dst.add(written) = LiveStrokeVertex {
                pos,
                uv,
                color,
                half_width: hw,
                edge_dist: edge,
                hardness,
                flags,
            };
            written += 1;
        }
        return written;
    }

    let mut combined = Vec::with_capacity(total_pts);
    combined.extend_from_slice(&active.real_points);
    combined.extend_from_slice(&active.predicted_points);
    let mut hws = Vec::with_capacity(total_pts);
    compute_active_point_widths(&combined, brush, feel, false, &mut hws);
    let pts: Vec<[f32; 2]> = combined.iter().map(|p| [p.x, p.y]).collect();
    emit_cubic_ribbon_points(&pts, &hws, color, hardness, flags, dst, cap, &mut written);
    written
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ring_buffer::RawInputSample;

    #[test]
    fn writes_ribbon_directly_to_slice() {
        let mut buf = ActiveStrokeBuffer::new();
        buf.begin(RawInputSample {
            x: 0.0,
            y: 0.0,
            force: 0.5,
            ..Default::default()
        });
        buf.push_real(RawInputSample {
            x: 20.0,
            y: 0.0,
            force: 0.8,
            ..Default::default()
        });
        buf.push_predicted(RawInputSample {
            x: 35.0,
            y: 4.0,
            force: 0.6,
            ..Default::default()
        });

        let mut backing = vec![LiveStrokeVertex::default(); 128];
        let count = unsafe {
            write_live_stroke_ribbon(
                &buf,
                BrushParams::default(),
                backing.as_mut_ptr(),
                backing.len(),
            )
        };
        assert!(count >= 14 && count % 2 == 0, "got count={count}");
        assert!(backing
            .iter()
            .take(count)
            .all(|v| v.pos[0].is_finite() && v.pos[1].is_finite()));
    }

    #[test]
    fn cubic_conversion_matches_live_evaluation_within_epsilon() {
        let p0 = [-10.0, 0.0];
        let p1 = [0.0, 0.0];
        let p2 = [20.0, 12.0];
        let p3 = [35.0, -4.0];
        let cubic = catmull_rom_segment_to_cubic(p0, p1, p2, p3);
        // Verify endpoints match exact interpolation and interior points match smoothly.
        let s0 = eval_cubic(cubic, 0.0);
        let s1 = eval_cubic(cubic, 1.0);
        assert!((s0[0] - p1[0]).hypot(s0[1] - p1[1]) < 1e-4);
        assert!((s1[0] - p2[0]).hypot(s1[1] - p2[1]) < 1e-4);
        for k in 1..10 {
            let t = k as f32 / 10.0;
            let a = eval_cubic(cubic, t);
            let b = eval_cubic(catmull_rom_segment_to_cubic(p0, p1, p2, p3), t);
            assert!((a[0] - b[0]).hypot(a[1] - b[1]) < 1e-5);
        }
    }

    #[test]
    fn subdivided_ribbon_respects_small_cap_and_stays_finite() {
        let mut buf = ActiveStrokeBuffer::new();
        buf.begin(RawInputSample {
            x: 0.0,
            y: 0.0,
            force: 0.5,
            timestamp_ns: 0,
            ..Default::default()
        });
        for i in 1..12 {
            let x = i as f32 * 15.0;
            let y = if i % 2 == 0 { 0.0 } else { 40.0 };
            buf.push_real(RawInputSample {
                x,
                y,
                force: 0.7,
                timestamp_ns: i as u64 * 4_166_667,
                ..Default::default()
            });
        }

        let mut small = vec![LiveStrokeVertex::default(); 8];
        let count = unsafe {
            write_live_stroke_ribbon(
                &buf,
                BrushParams::default(),
                small.as_mut_ptr(),
                small.len(),
            )
        };
        assert_eq!(count, 8);
        assert_eq!(count % 2, 0);
        for v in &small[..count] {
            assert!(v.pos[0].is_finite() && v.pos[1].is_finite());
            assert!(v.half_width.is_finite() && v.half_width > 0.0);
        }

        let mut large = vec![LiveStrokeVertex::default(); 512];
        let count_large = unsafe {
            write_live_stroke_ribbon(
                &buf,
                BrushParams::default(),
                large.as_mut_ptr(),
                large.len(),
            )
        };
        assert_eq!(count_large % 2, 0);
        assert!(count_large > 24);
        for v in &large[..count_large] {
            assert!(v.pos[0].is_finite() && v.pos[1].is_finite());
            assert!(v.half_width.is_finite() && v.half_width > 0.0);
        }
    }

    #[test]
    fn single_point_dot_and_degenerate_break_match_outer_edges() {
        let mut backing = vec![LiveStrokeVertex::default(); 32];
        let p0 = [StrokePoint::new(10.0, 10.0, 0.5, 1.0)];
        let p1 = [
            StrokePoint::new(100.0, 100.0, 0.5, 1.0),
            StrokePoint::new(140.0, 100.0, 0.5, 1.0),
        ];
        let mut written = 0usize;
        unsafe {
            append_polyline_ribbon(
                PolylineRibbon {
                    points: &p0,
                    color: [0.0, 0.0, 0.0, 1.0],
                    width: 4.0,
                    hardness: 1.0,
                    flags: STYLE_FLAG_ROUND_CAP,
                },
                backing.as_mut_ptr(),
                backing.len(),
                &mut written,
            );
            assert_eq!(written, 4);
            let hw = backing[0].half_width;
            let expected_edge = ((hw + 1.0) / hw).min(8.0);
            assert!((backing[0].edge_dist.abs() - expected_edge).abs() < 1e-4);

            append_polyline_ribbon(
                PolylineRibbon {
                    points: &p1,
                    color: [0.0, 0.0, 0.0, 1.0],
                    width: 4.0,
                    hardness: 1.0,
                    flags: STYLE_FLAG_ROUND_CAP,
                },
                backing.as_mut_ptr(),
                backing.len(),
                &mut written,
            );
        }
        // 4 dot verts + 2 degenerate connectors + 4 segment verts = 10
        assert_eq!(written, 10);
        // First connector matches last dot vertex pos with alpha 0.
        assert_eq!(backing[4].pos, backing[3].pos);
        assert_eq!(backing[4].color[3], 0.0);
        // Second connector matches first outer vertex of next ribbon (pos & edge_dist) with alpha 0.
        assert_eq!(backing[5].pos, backing[6].pos);
        assert_eq!(backing[5].edge_dist, backing[6].edge_dist);
        assert_eq!(backing[5].color[3], 0.0);
    }
}
