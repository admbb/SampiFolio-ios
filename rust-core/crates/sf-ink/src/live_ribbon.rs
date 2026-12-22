//! Layer A real-time active stroke triangle-strip builder.
//!
//! Writes `LiveStrokeVertex` records directly into a caller-provided unified-memory
//! `MTLBuffer` slice (`storageModeShared`) with zero intermediate copy or allocation.

use sf_protocol::model::{argb_to_rgba_f32, ToolType};
use sf_scene::gpu_types::{
    LiveStrokeVertex, STYLE_FLAG_HIGHLIGHTER, STYLE_FLAG_PENCIL_GRAIN, STYLE_FLAG_ROUND_CAP,
};

use crate::curve_fit::ActiveStrokeBuffer;
use crate::nib::{compute_half_width, BrushParams};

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
        let r = compute_half_width(
            brush,
            p.force,
            p.altitude,
            1.0,
            0.0,
            p.azimuth_x,
            p.azimuth_y,
        ) + 1.0;
        let corners = [
            ([p.x - r, p.y - r], [0.0, -1.0], -1.0),
            ([p.x - r, p.y + r], [0.0, 1.0], 1.0),
            ([p.x + r, p.y - r], [1.0, -1.0], -1.0),
            ([p.x + r, p.y + r], [1.0, 1.0], 1.0),
        ];
        for (pos, uv, edge) in corners {
            *dst.add(written) = LiveStrokeVertex {
                pos,
                uv,
                color,
                half_width: r,
                edge_dist: edge,
                hardness,
                flags,
            };
            written += 1;
        }
        return written;
    }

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
        if i > 0 {
            arc_len += (curr.x - prev.x).hypot(curr.y - prev.y);
        }

        let nx = -ty;
        let ny = tx;
        let hw = compute_half_width(
            brush,
            curr.force,
            curr.altitude,
            tx,
            ty,
            curr.azimuth_x,
            curr.azimuth_y,
        );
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
}
