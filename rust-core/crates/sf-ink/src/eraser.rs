//! Stroke hit-testing and precision partial-stroke splitting for Eraser tool.

use sf_protocol::model::{InkStroke, StrokePoint};

#[inline]
pub fn dist_point_to_segment(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32) -> f32 {
    let abx = bx - ax;
    let aby = by - ay;
    let len2 = abx * abx + aby * aby;
    if len2 <= 1e-6 {
        return (px - ax).hypot(py - ay);
    }
    let t = (((px - ax) * abx + (py - ay) * aby) / len2).clamp(0.0, 1.0);
    let cx = ax + t * abx;
    let cy = ay + t * aby;
    (px - cx).hypot(py - cy)
}

pub fn stroke_hits_circle(stroke: &InkStroke, cx: f32, cy: f32, radius: f32) -> bool {
    if stroke.is_deleted || stroke.points.is_empty() {
        return false;
    }
    let thresh = radius + stroke.width * 0.5;
    if stroke.points.len() == 1 {
        let p = stroke.points[0];
        return (cx - p.x).hypot(cy - p.y) <= thresh;
    }
    for win in stroke.points.windows(2) {
        if dist_point_to_segment(cx, cy, win[0].x, win[0].y, win[1].x, win[1].y) <= thresh {
            return true;
        }
    }
    false
}

/// Splits a stroke into surviving point runs outside `(cx, cy, radius)`.
/// Returns `None` if the eraser circle did not hit the stroke, or `Some(runs)` where
/// `runs` may be empty (if the entire stroke was erased).
pub fn split_stroke_by_circle(
    stroke: &InkStroke,
    cx: f32,
    cy: f32,
    radius: f32,
) -> Option<Vec<Vec<StrokePoint>>> {
    if !stroke_hits_circle(stroke, cx, cy, radius) {
        return None;
    }
    let thresh = radius + stroke.width * 0.5;
    let mut runs: Vec<Vec<StrokePoint>> = Vec::new();
    let mut current: Vec<StrokePoint> = Vec::new();
    let interp = |a: StrokePoint, b: StrokePoint, t: f32| {
        let mut point = StrokePoint::new(
            a.x + (b.x - a.x) * t,
            a.y + (b.y - a.y) * t,
            a.pressure + (b.pressure - a.pressure) * t,
            a.tilt + (b.tilt - a.tilt) * t,
        );
        point.half_width = a.half_width + (b.half_width - a.half_width) * t;
        point
    };
    for pair in stroke.points.windows(2) {
        let a = pair[0];
        let b = pair[1];
        let dx = b.x - a.x;
        let dy = b.y - a.y;
        let fx = a.x - cx;
        let fy = a.y - cy;
        let aa = dx * dx + dy * dy;
        let bb = 2.0 * (fx * dx + fy * dy);
        let cc = fx * fx + fy * fy - thresh * thresh;
        let disc = bb * bb - 4.0 * aa * cc;
        let mut cuts = vec![0.0f32, 1.0];
        if aa > 1e-12 && disc >= 0.0 {
            let root = disc.sqrt();
            for t in [(-bb - root) / (2.0 * aa), (-bb + root) / (2.0 * aa)] {
                if t > 0.0 && t < 1.0 {
                    cuts.push(t);
                }
            }
        }
        cuts.sort_by(|a, b| a.total_cmp(b));
        for interval in cuts.windows(2) {
            let mid = interp(a, b, (interval[0] + interval[1]) * 0.5);
            if (mid.x - cx).hypot(mid.y - cy) >= thresh {
                let from = interp(a, b, interval[0]);
                let to = interp(a, b, interval[1]);
                if current
                    .last()
                    .is_none_or(|p| (p.x - from.x).hypot(p.y - from.y) > 1e-4)
                {
                    current.push(from);
                }
                current.push(to);
            } else if current.len() >= 2 {
                runs.push(core::mem::take(&mut current));
            } else {
                current.clear();
            }
        }
    }
    if current.len() >= 2 {
        runs.push(current);
    }
    Some(runs)
}

#[cfg(test)]
mod tests {
    use super::*;
    use sf_protocol::model::{PenNibStyle, ToolType};

    #[test]
    fn precision_eraser_splits_stroke_into_two_runs() {
        let pts = (0..=10)
            .map(|i| StrokePoint::new(i as f32 * 10.0, 50.0, 0.7, 1.0))
            .collect();
        let st = InkStroke {
            id: "s1".into(),
            tool: ToolType::Pen,
            color_argb: 0xFF000000,
            width: 3.0,
            alpha: 255,
            points: pts,
            nib_style: PenNibStyle::Fountain,
            dashed: false,
            filled: false,
            double_arrow: false,
            version: 1,
            version_nonce: 1,
            is_deleted: false,
            layer_id: 0,
        };
        let runs = split_stroke_by_circle(&st, 50.0, 50.0, 8.0).expect("should hit");
        assert_eq!(runs.len(), 2);
        assert!(runs[0].last().unwrap().x < 50.0);
        assert!(runs[1].first().unwrap().x > 50.0);
    }
}
