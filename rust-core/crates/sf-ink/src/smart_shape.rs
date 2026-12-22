//! Lightweight geometric smart-shape recognizer (line snap & closed-loop detection).

use sf_protocol::model::StrokePoint;

#[derive(Clone, Debug, PartialEq)]
pub enum RecognizedShape {
    Line(StrokePoint, StrokePoint),
    Rect([f32; 4]),
    Oval([f32; 4]),
}

/// Attempts to recognize a near-straight line or closed rectangle/oval from raw stroke points.
pub fn recognize_shape(points: &[StrokePoint]) -> Option<RecognizedShape> {
    if points.len() < 8 {
        return None;
    }
    let first = points[0];
    let last = points[points.len() - 1];
    let dx = last.x - first.x;
    let dy = last.y - first.y;
    let chord = dx.hypot(dy);

    // 1. Straight line check.
    if chord > 45.0 {
        let mut max_dev = 0.0_f32;
        for p in &points[1..points.len() - 1] {
            let d = (dy * p.x - dx * p.y + last.x * first.y - last.y * first.x).abs() / chord;
            if d > max_dev {
                max_dev = d;
            }
        }
        if max_dev <= (chord * 0.042).max(4.5) {
            let avg_p = (first.pressure + last.pressure) * 0.5;
            return Some(RecognizedShape::Line(
                StrokePoint::new(first.x, first.y, avg_p, 0.0),
                StrokePoint::new(last.x, last.y, avg_p, 0.0),
            ));
        }
    }

    // 2. Closed shape check (bounding box).
    let (mut min_x, mut min_y, mut max_x, mut max_y) = (first.x, first.y, first.x, first.y);
    for p in points {
        min_x = min_x.min(p.x);
        min_y = min_y.min(p.y);
        max_x = max_x.max(p.x);
        max_y = max_y.max(p.y);
    }
    let w = max_x - min_x;
    let h = max_y - min_y;
    let diag = w.hypot(h);
    if diag > 50.0 && chord < diag * 0.22 {
        let cx = (min_x + max_x) * 0.5;
        let cy = (min_y + max_y) * 0.5;
        let rx = (w * 0.5).max(1.0);
        let ry = (h * 0.5).max(1.0);
        let mut radial_err = 0.0_f32;
        for p in points {
            let nx = (p.x - cx) / rx;
            let ny = (p.y - cy) / ry;
            radial_err += (nx * nx + ny * ny - 1.0).abs();
        }
        radial_err /= points.len() as f32;
        if radial_err < 0.25 {
            return Some(RecognizedShape::Oval([min_x, min_y, max_x, max_y]));
        }
        return Some(RecognizedShape::Rect([min_x, min_y, max_x, max_y]));
    }

    None
}
