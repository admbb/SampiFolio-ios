//! Layer A real-time active stroke triangle-strip builder.
//!
//! Writes `LiveStrokeVertex` records directly into a caller-provided unified-memory
//! `MTLBuffer` slice (`storageModeShared`) with zero intermediate copy or allocation.

use sf_protocol::model::{argb_to_rgba_f32, InkStroke, StrokePoint, ToolType};
use sf_scene::gpu_types::{
    LiveStrokeVertex, STYLE_FLAG_DASHED, STYLE_FLAG_HIGHLIGHTER, STYLE_FLAG_PENCIL_GRAIN,
    STYLE_FLAG_ROUND_CAP,
};

use crate::curve_fit::ActiveStrokeBuffer;
use crate::nib::{compute_half_width, BrushParams};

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

/// Computes the exact first outer vertex `(pos, edge_dist)` of an active stroke ribbon.
fn first_live_vertex(active: &ActiveStrokeBuffer, brush: BrushParams) -> Option<([f32; 2], f32)> {
    let total_pts = active.real_points.len() + active.predicted_points.len();
    if total_pts == 0 {
        return None;
    }
    let get_pt = |idx: usize| {
        if idx < active.real_points.len() {
            active.real_points[idx]
        } else {
            active.predicted_points[idx - active.real_points.len()]
        }
    };
    let p0 = get_pt(0);
    if total_pts == 1 {
        let hw = compute_half_width(
            brush,
            p0.force,
            p0.altitude,
            1.0,
            0.0,
            p0.azimuth_x,
            p0.azimuth_y,
        );
        let r = hw + 1.0;
        let edge_outer = (r / hw.max(0.25)).min(8.0);
        return Some(([p0.x - r, p0.y - r], -edge_outer));
    }
    let p1 = get_pt(1);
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
    let hw = compute_half_width(
        brush,
        p0.force,
        p0.altitude,
        tx,
        ty,
        p0.azimuth_x,
        p0.azimuth_y,
    );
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

    let get_pt = |idx: usize| {
        if idx < active.real_points.len() {
            active.real_points[idx]
        } else {
            active.predicted_points[idx - active.real_points.len()]
        }
    };

    let mut written = 0usize;
    let mut arc_len = 0.0_f32;

    if total_pts == 1 {
        let p = get_pt(0);
        let hw = compute_half_width(
            brush,
            p.force,
            p.altitude,
            1.0,
            0.0,
            p.azimuth_x,
            p.azimuth_y,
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

    for i in 0..total_pts {
        if written + 2 > cap {
            break;
        }
        let curr = get_pt(i);
        let prev = if i > 0 { get_pt(i - 1) } else { curr };
        let next = if i + 1 < total_pts {
            get_pt(i + 1)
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
        let seg_dist = if i > 0 {
            let d = (curr.x - prev.x).hypot(curr.y - prev.y);
            arc_len += d;
            d.max(0.5)
        } else {
            0.5
        };

        let nx = -ty;
        let ny = tx;
        let raw_hw = compute_half_width(
            brush,
            curr.force,
            curr.altitude,
            tx,
            ty,
            curr.azimuth_x,
            curr.azimuth_y,
        );
        let hw = if let Some(phw) = prev_hw {
            let max_delta = max_rate * seg_dist;
            let delta = raw_hw - phw;
            if delta.abs() > max_delta {
                phw + delta.signum() * max_delta
            } else {
                raw_hw
            }
        } else {
            raw_hw
        };
        prev_hw = Some(hw);
        // Expand by 1px world feather for analytical AA edge falloff in `LiveStroke.metal`.
        let outer = hw + 1.0;

        *dst.add(written) = LiveStrokeVertex {
            pos: [curr.x + nx * outer, curr.y + ny * outer],
            uv: [arc_len, -1.0],
            color,
            half_width: hw,
            edge_dist: -outer / hw.max(0.25),
            hardness,
            flags,
        };
        written += 1;

        *dst.add(written) = LiveStrokeVertex {
            pos: [curr.x - nx * outer, curr.y - ny * outer],
            uv: [arc_len, 1.0],
            color,
            half_width: hw,
            edge_dist: outer / hw.max(0.25),
            hardness,
            flags,
        };
        written += 1;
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
        assert_eq!(count, 6);
        assert!(backing[0].pos[1] != backing[1].pos[1]);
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
