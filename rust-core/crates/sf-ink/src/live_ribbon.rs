//! Layer A real-time active stroke triangle-strip builder.
//!
//! Writes `LiveStrokeVertex` records directly into a caller-provided unified-memory
//! `MTLBuffer` slice (`storageModeShared`) with zero intermediate copy or allocation.

use sf_protocol::model::{argb_to_rgba_f32, InkStroke, StrokePoint, ToolType};
use sf_scene::gpu_types::{
    LiveStrokeVertex, STYLE_FLAG_DASHED, STYLE_FLAG_HIGHLIGHTER, STYLE_FLAG_PENCIL_GRAIN,
    STYLE_FLAG_ROUND_CAP,
};

use crate::curve_fit::{ActivePoint, ActiveStrokeBuffer};
use crate::nib::{apply_endpoint_taper, compute_half_width_with_dynamics, BrushParams};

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
fn mirror_point(a: ActivePoint, b: ActivePoint) -> ActivePoint {
    ActivePoint {
        x: 2.0 * a.x - b.x,
        y: 2.0 * a.y - b.y,
        ..a
    }
}

#[inline]
fn lerp_f32(a: f32, b: f32, u: f32) -> f32 {
    a + (b - a) * u
}

/// Evaluates a single Centripetal Catmull-Rom (alpha = 0.5) sample between `p1` and `p2`.
fn catmull_rom_sample(
    p0: ActivePoint,
    p1: ActivePoint,
    p2: ActivePoint,
    p3: ActivePoint,
    u: f32,
) -> ActivePoint {
    let t0 = 0.0_f32;
    let t1 = t0 + (p1.x - p0.x).hypot(p1.y - p0.y).max(1e-3).sqrt();
    let t2 = t1 + (p2.x - p1.x).hypot(p2.y - p1.y).max(1e-3).sqrt();
    let t3 = t2 + (p3.x - p2.x).hypot(p3.y - p2.y).max(1e-3).sqrt();
    let t = t1 + (t2 - t1) * u;

    let lerp_xy =
        |a: (f32, f32), b: (f32, f32), w: f32| (lerp_f32(a.0, b.0, w), lerp_f32(a.1, b.1, w));
    let a1 = lerp_xy((p0.x, p0.y), (p1.x, p1.y), (t - t0) / (t1 - t0).max(1e-4));
    let a2 = lerp_xy((p1.x, p1.y), (p2.x, p2.y), (t - t1) / (t2 - t1).max(1e-4));
    let a3 = lerp_xy((p2.x, p2.y), (p3.x, p3.y), (t - t2) / (t3 - t2).max(1e-4));
    let b1 = lerp_xy(a1, a2, (t - t0) / (t2 - t0).max(1e-4));
    let b2 = lerp_xy(a2, a3, (t - t1) / (t3 - t1).max(1e-4));
    let (x, y) = lerp_xy(b1, b2, (t - t1) / (t2 - t1).max(1e-4));

    ActivePoint {
        x: if x.is_finite() {
            x
        } else {
            lerp_f32(p1.x, p2.x, u)
        },
        y: if y.is_finite() {
            y
        } else {
            lerp_f32(p1.y, p2.y, u)
        },
        force: lerp_f32(p1.force, p2.force, u),
        altitude: lerp_f32(p1.altitude, p2.altitude, u),
        azimuth_x: lerp_f32(p1.azimuth_x, p2.azimuth_x, u),
        azimuth_y: lerp_f32(p1.azimuth_y, p2.azimuth_y, u),
        estimation_index: p2.estimation_index,
        timestamp_ns: p2.timestamp_ns,
        speed: lerp_f32(p1.speed, p2.speed, u),
    }
}

#[inline]
fn segment_substeps(has_prev: bool, p0: ActivePoint, p1: ActivePoint, p2: ActivePoint) -> usize {
    let seg_dist = (p2.x - p1.x).hypot(p2.y - p1.y);
    if seg_dist < 1.5 {
        return 1;
    }
    let sharp = if has_prev {
        let v1x = p1.x - p0.x;
        let v1y = p1.y - p0.y;
        let v2x = p2.x - p1.x;
        let v2y = p2.y - p1.y;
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

/// Computes the exact first outer vertex `(pos, edge_dist)` of an active stroke ribbon.
fn first_live_vertex(active: &ActiveStrokeBuffer, brush: BrushParams) -> Option<([f32; 2], f32)> {
    let total_pts = active.real_points.len() + active.predicted_points.len();
    if total_pts == 0 {
        return None;
    }
    let p0 = active_point_at(active, 0);
    if total_pts == 1 {
        let hw = compute_half_width_with_dynamics(
            brush,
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
    let p1 = active_point_at(active, 1);
    let p0_ext = mirror_point(p0, p1);
    let p3_ext = if total_pts > 2 {
        active_point_at(active, 2)
    } else {
        mirror_point(p1, p0)
    };
    let substeps = segment_substeps(false, p0_ext, p0, p1);
    let first_next = if substeps > 1 {
        catmull_rom_sample(p0_ext, p0, p1, p3_ext, 1.0 / substeps as f32)
    } else {
        p1
    };
    let mut tx = first_next.x - p0.x;
    let mut ty = first_next.y - p0.y;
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
    let base_r = (brush.base_width * 0.5).max(0.4);
    let raw_hw = compute_half_width_with_dynamics(
        brush,
        p0.force,
        p0.altitude,
        tx,
        ty,
        p0.azimuth_x,
        p0.azimuth_y,
        p0.speed,
    );
    let hw = apply_endpoint_taper(raw_hw, 0.0, base_r * 4.0, base_r, brush, false, p0.speed);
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
    if dst.is_null() || cap < 4 {
        return 0;
    }
    let mut written = 0usize;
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

    for ribbon in extra_ribbons {
        append_polyline_ribbon(*ribbon, dst, cap, &mut written);
    }

    if let Some((buf, brush)) = active {
        if buf.total_render_points() > 0 && written + 6 < cap {
            if written > 0 {
                if let Some((next_pos, next_edge)) = first_live_vertex(buf, brush) {
                    append_degenerate_break(dst, &mut written, cap, next_pos, next_edge);
                }
            }
            let remaining = cap - written;
            written += write_live_stroke_ribbon(buf, brush, dst.add(written), remaining);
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
    let mut arc_len = 0.0_f32;

    if total_pts == 1 {
        let p = active_point_at(active, 0);
        let hw = compute_half_width_with_dynamics(
            brush,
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

    let base_r = (brush.base_width * 0.5).max(0.4);
    let max_rate = (base_r * 0.28).max(0.05);
    let mut prev_hw: Option<f32> = None;
    let p_start = active_point_at(active, 0);
    let mut ema_force = p_start.force;

    let mut emit_pair = |written: &mut usize,
                         curr_arc: f32,
                         curr: ActivePoint,
                         tx_in: f32,
                         ty_in: f32,
                         seg_dist: f32,
                         is_first: bool,
                         tail_arc_to_end: Option<f32>| {
        if *written + 2 > cap {
            return;
        }
        let tlen = tx_in.hypot(ty_in);
        let (tx, ty) = if tlen > 1e-4 {
            (tx_in / tlen, ty_in / tlen)
        } else {
            (1.0, 0.0)
        };
        let nx = -ty;
        let ny = tx;
        if is_first {
            ema_force = curr.force;
        } else {
            ema_force = ema_force * 0.55 + curr.force * 0.45;
        }
        let raw_hw = compute_half_width_with_dynamics(
            brush,
            ema_force,
            curr.altitude,
            tx,
            ty,
            curr.azimuth_x,
            curr.azimuth_y,
            curr.speed,
        );
        let clamped_hw = if let Some(phw) = prev_hw {
            let max_delta = max_rate * seg_dist.max(0.5);
            let delta = raw_hw - phw;
            if delta.abs() > max_delta {
                phw + delta.signum() * max_delta
            } else {
                raw_hw
            }
        } else {
            raw_hw
        };
        prev_hw = Some(clamped_hw);
        let hw = match tail_arc_to_end {
            Some(arc_to_end) => apply_endpoint_taper(
                clamped_hw, curr_arc, arc_to_end, base_r, brush, true, curr.speed,
            ),
            None => apply_endpoint_taper(
                clamped_hw,
                curr_arc,
                base_r * 4.0,
                base_r,
                brush,
                false,
                curr.speed,
            ),
        };
        // Expand by 1px world feather for analytical AA edge falloff in `LiveStroke.metal`.
        let outer = hw + 1.0;

        *dst.add(*written) = LiveStrokeVertex {
            pos: [curr.x + nx * outer, curr.y + ny * outer],
            uv: [curr_arc, -1.0],
            color,
            half_width: hw,
            edge_dist: -outer / hw.max(0.25),
            hardness,
            flags,
        };
        *written += 1;

        *dst.add(*written) = LiveStrokeVertex {
            pos: [curr.x - nx * outer, curr.y - ny * outer],
            uv: [curr_arc, 1.0],
            color,
            half_width: hw,
            edge_dist: outer / hw.max(0.25),
            hardness,
            flags,
        };
        *written += 1;
    };

    let mut last_emitted = p_start;
    for i in 0..(total_pts - 1) {
        if written + 2 > cap {
            break;
        }
        let p1 = active_point_at(active, i);
        let p2 = active_point_at(active, i + 1);
        let p0 = if i > 0 {
            active_point_at(active, i - 1)
        } else {
            mirror_point(p1, p2)
        };
        let p3 = if i + 2 < total_pts {
            active_point_at(active, i + 2)
        } else {
            mirror_point(p2, p1)
        };
        let substeps = segment_substeps(i > 0, p0, p1, p2);
        let is_last_seg = i + 2 == total_pts;

        if i == 0 {
            let first_next = if substeps > 1 {
                catmull_rom_sample(p0, p1, p2, p3, 1.0 / substeps as f32)
            } else {
                p2
            };
            emit_pair(
                &mut written,
                arc_len,
                p1,
                first_next.x - p1.x,
                first_next.y - p1.y,
                0.5,
                true,
                None,
            );
            last_emitted = p1;
        }

        let seg_len = (p2.x - p1.x).hypot(p2.y - p1.y);
        for s in 1..=substeps {
            if written + 2 > cap {
                break;
            }
            let curr = if s == substeps {
                p2
            } else {
                catmull_rom_sample(p0, p1, p2, p3, s as f32 / substeps as f32)
            };
            let d = (curr.x - last_emitted.x).hypot(curr.y - last_emitted.y);
            arc_len += d;
            let tail_arc = if is_last_seg && s + 2 > substeps {
                let remaining = (substeps - s) as f32 / substeps as f32;
                Some((seg_len * remaining).max(0.0))
            } else {
                None
            };
            emit_pair(
                &mut written,
                arc_len,
                curr,
                curr.x - last_emitted.x,
                curr.y - last_emitted.y,
                d,
                false,
                tail_arc,
            );
            last_emitted = curr;
        }
    }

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

        let mut backing = vec![LiveStrokeVertex::default(); 64];
        let count = unsafe {
            write_live_stroke_ribbon(
                &buf,
                BrushParams::default(),
                backing.as_mut_ptr(),
                backing.len(),
            )
        };
        // 3 points -> 2 segments >= 6.0 -> substeps = 3 each -> 7 samples -> 14 vertices
        assert_eq!(count, 14);
        assert_eq!(count % 2, 0);
        assert!(backing[0].pos[1] != backing[1].pos[1]);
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

        let mut large = vec![LiveStrokeVertex::default(); 256];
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
