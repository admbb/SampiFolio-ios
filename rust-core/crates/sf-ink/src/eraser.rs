//! Stroke hit-testing and precision partial-stroke splitting for Eraser tool.

use sf_protocol::model::{InkStroke, StrokePoint};

use kurbo::{Line, ParamCurveNearest, Point, Rect};

/// Axis-aligned bounding box of a stroke's points (raw extents, no padding).
fn stroke_aabb(stroke: &InkStroke) -> (f32, f32, f32, f32) {
    let mut min_x = f32::MAX;
    let mut min_y = f32::MAX;
    let mut max_x = f32::MIN;
    let mut max_y = f32::MIN;
    for p in &stroke.points {
        min_x = min_x.min(p.x);
        min_y = min_y.min(p.y);
        max_x = max_x.max(p.x);
        max_y = max_y.max(p.y);
    }
    (min_x, min_y, max_x, max_y)
}

/// Dynamic erase threshold for a segment: base radius plus the larger of the two
/// endpoints' resolved `half_width`, falling back to `stroke.width * 0.5`.
#[inline]
fn segment_threshold(stroke: &InkStroke, a: &StrokePoint, b: &StrokePoint, radius: f32) -> f32 {
    let width = stroke.width * 0.5;
    radius + a.half_width.max(b.half_width).max(width)
}

pub fn stroke_hits_circle(stroke: &InkStroke, cx: f32, cy: f32, radius: f32) -> bool {
    if stroke.is_deleted || stroke.points.is_empty() {
        return false;
    }
    if stroke.points.len() == 1 {
        let p = stroke.points[0];
        let thresh = segment_threshold(stroke, &p, &p, radius);
        return (cx - p.x).hypot(cy - p.y) <= thresh;
    }
    // O(1) AABB rejection using the widest resolved point.
    let max_hw = stroke
        .points
        .iter()
        .map(|p| p.half_width)
        .fold(stroke.width * 0.5, f32::max);
    let (min_x, min_y, max_x, max_y) = stroke_aabb(stroke);
    let pad = max_hw + radius;
    let bounds = Rect::new(
        (min_x - pad) as f64,
        (min_y - pad) as f64,
        (max_x + pad) as f64,
        (max_y + pad) as f64,
    );
    if !bounds.contains(Point::new(cx as f64, cy as f64)) {
        return false;
    }
    // Per-segment dynamic threshold with kurbo nearest-point distance.
    let center = Point::new(cx as f64, cy as f64);
    for win in stroke.points.windows(2) {
        let a = win[0];
        let b = win[1];
        let line = Line::new(
            Point::new(a.x as f64, a.y as f64),
            Point::new(b.x as f64, b.y as f64),
        );
        let nearest = line.nearest(center, 0.1);
        let thresh = segment_threshold(stroke, &a, &b, radius) as f64;
        if nearest.distance_sq <= thresh * thresh {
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
        let thresh = segment_threshold(stroke, &a, &b, radius);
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

    #[test]
    fn thick_pen_hits_by_resolved_half_width() {
        let mut p = StrokePoint::new(0.0, 0.0, 0.5, 1.0);
        p.half_width = 10.0;
        let st = InkStroke {
            id: "thick".into(),
            tool: ToolType::Pen,
            color_argb: 0xFF000000,
            width: 2.0,
            alpha: 255,
            points: vec![p],
            nib_style: PenNibStyle::Fountain,
            dashed: false,
            filled: false,
            double_arrow: false,
            version: 1,
            version_nonce: 1,
            is_deleted: false,
            layer_id: 0,
        };
        // threshold = radius(2) + half_width(10) = 12
        assert!(stroke_hits_circle(&st, 11.0, 0.0, 2.0));
        assert!(!stroke_hits_circle(&st, 13.0, 0.0, 2.0));
    }

    #[test]
    fn split_produces_finite_points_only() {
        let pts = (0..=20)
            .map(|i| StrokePoint::new(i as f32 * 5.0, 30.0, 0.6, 1.0))
            .collect();
        let st = InkStroke {
            id: "s2".into(),
            tool: ToolType::Pen,
            color_argb: 0xFF000000,
            width: 4.0,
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
        if let Some(runs) = split_stroke_by_circle(&st, 50.0, 30.0, 6.0) {
            for run in &runs {
                assert!(run.len() >= 2, "no degenerate fragments");
                assert!(
                    run.iter()
                        .all(|p| p.x.is_finite() && p.y.is_finite() && p.half_width.is_finite())
                );
            }
        }
    }
}
