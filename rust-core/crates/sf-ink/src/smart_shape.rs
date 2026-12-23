//! Lightweight geometric smart-shape recognizer (line snap, triangle, square/rect, circle/oval).

use sf_protocol::model::StrokePoint;

#[derive(Clone, Debug, PartialEq)]
pub enum RecognizedShape {
    Line(StrokePoint, StrokePoint),
    Rect([f32; 4]),
    Square([f32; 4]),
    Oval([f32; 4]),
    Circle([f32; 4]),
    Triangle([StrokePoint; 3]),
}

/// Attempts to recognize a near-straight line (with 6° H/V snap) or closed
/// triangle, square/rectangle, or circle/oval from raw stroke points.
pub fn recognize_shape(points: &[StrokePoint]) -> Option<RecognizedShape> {
    if points.len() < 8 {
        return None;
    }
    let first = points[0];
    let last = points[points.len() - 1];
    let dx = last.x - first.x;
    let dy = last.y - first.y;
    let chord = dx.hypot(dy);

    let (mut min_x, mut min_y, mut max_x, mut max_y) = (first.x, first.y, first.x, first.y);
    let mut path_len = 0.0_f32;
    for i in 0..points.len() {
        let p = points[i];
        min_x = min_x.min(p.x);
        min_y = min_y.min(p.y);
        max_x = max_x.max(p.x);
        max_y = max_y.max(p.y);
        if i > 0 {
            let prev = points[i - 1];
            path_len += (p.x - prev.x).hypot(p.y - prev.y);
        }
    }
    let w = max_x - min_x;
    let h = max_y - min_y;
    let diag = w.hypot(h);
    if diag < 32.0 || path_len < 36.0 {
        return None;
    }

    // 1. Straight line check (with 6° horizontal/vertical angle snap).
    if chord > diag * 0.72 && path_len / chord.max(1.0) < 1.14 {
        let mut max_dev = 0.0_f32;
        for p in &points[1..points.len() - 1] {
            let d = (dy * p.x - dx * p.y + last.x * first.y - last.y * first.x).abs() / chord;
            if d > max_dev {
                max_dev = d;
            }
        }
        if max_dev <= (chord * 0.065).max(4.5) {
            let avg_p = (first.pressure + last.pressure) * 0.5;
            let mut end_x = last.x;
            let mut end_y = last.y;
            let angle_deg = dy.atan2(dx).to_degrees().rem_euclid(180.0);
            if !(6.0..=174.0).contains(&angle_deg) {
                end_y = first.y;
            } else if (angle_deg - 90.0).abs() < 6.0 {
                end_x = first.x;
            }
            return Some(RecognizedShape::Line(
                StrokePoint::new(first.x, first.y, avg_p, 0.0),
                StrokePoint::new(end_x, end_y, avg_p, 0.0),
            ));
        }
    }

    // 2. Closed-loop shapes (triangle, square/rectangle, circle/ellipse).
    let is_closed = chord <= (diag * 0.32).max(46.0) && path_len >= diag * 1.9;
    if !is_closed {
        return None;
    }

    let cx = (min_x + max_x) * 0.5;
    let cy = (min_y + max_y) * 0.5;
    let rx = (w * 0.5).max(12.0);
    let ry = (h * 0.5).max(12.0);
    let mut radial_err = 0.0_f32;
    for p in points {
        let nx = (p.x - cx) / rx;
        let ny = (p.y - cy) / ry;
        let r = nx.hypot(ny);
        radial_err += (r - 1.0).abs();
    }
    radial_err /= points.len() as f32;

    let simplified = simplify_closed_polygon(points, diag * 0.055);
    let avg_p = points.iter().map(|p| p.pressure).sum::<f32>() / points.len() as f32;

    // 2a. Triangle: 3 distinct corners and clearly not a smooth circle.
    if simplified.len() == 3 && radial_err > 0.105 {
        return Some(RecognizedShape::Triangle([
            StrokePoint::new(simplified[0].x, simplified[0].y, avg_p, 0.0),
            StrokePoint::new(simplified[1].x, simplified[1].y, avg_p, 0.0),
            StrokePoint::new(simplified[2].x, simplified[2].y, avg_p, 0.0),
        ]));
    }

    // 2b. Square / Rectangle: 4 corners with near-orthogonal edges.
    if simplified.len() == 4 && radial_err > 0.085 && angles_near_right(&simplified) {
        let aspect = w / h.max(1.0);
        if (0.85..=1.18).contains(&aspect) {
            let half = (w + h) * 0.25;
            return Some(RecognizedShape::Square([
                cx - half,
                cy - half,
                cx + half,
                cy + half,
            ]));
        }
        return Some(RecognizedShape::Rect([min_x, min_y, max_x, max_y]));
    }

    // 2c. Circle / Ellipse.
    if radial_err <= 0.18 {
        let aspect = w / h.max(1.0);
        if (0.80..=1.25).contains(&aspect) {
            let r = (rx + ry) * 0.5;
            return Some(RecognizedShape::Circle([cx - r, cy - r, cx + r, cy + r]));
        }
        return Some(RecognizedShape::Oval([min_x, min_y, max_x, max_y]));
    }

    // Fallback: closed polygon not matching triangle/circle snaps cleanly to Rect.
    Some(RecognizedShape::Rect([min_x, min_y, max_x, max_y]))
}

fn perp_distance(p: StrokePoint, a: StrokePoint, b: StrokePoint) -> f32 {
    let dx = b.x - a.x;
    let dy = b.y - a.y;
    let len = dx.hypot(dy);
    if len < 1e-5 {
        return (p.x - a.x).hypot(p.y - a.y);
    }
    (dy * p.x - dx * p.y + b.x * a.y - b.y * a.x).abs() / len
}

fn rdp(points: &[StrokePoint], epsilon: f32) -> Vec<StrokePoint> {
    if points.len() < 3 {
        return points.to_vec();
    }
    let mut keep = vec![false; points.len()];
    keep[0] = true;
    keep[points.len() - 1] = true;
    let mut stack = vec![(0usize, points.len() - 1)];
    while let Some((start, end)) = stack.pop() {
        if end <= start + 1 {
            continue;
        }
        let first = points[start];
        let last = points[end];
        let mut best_idx = start;
        let mut best_dist = 0.0_f32;
        for (i, &p) in points.iter().enumerate().take(end).skip(start + 1) {
            let d = perp_distance(p, first, last);
            if d > best_dist {
                best_dist = d;
                best_idx = i;
            }
        }
        if best_dist > epsilon && best_idx > start && best_idx < end {
            keep[best_idx] = true;
            stack.push((best_idx, end));
            stack.push((start, best_idx));
        }
    }
    points
        .iter()
        .enumerate()
        .filter_map(|(i, &p)| keep[i].then_some(p))
        .collect()
}

fn simplify_closed_polygon(points: &[StrokePoint], epsilon: f32) -> Vec<StrokePoint> {
    let mut pts = rdp(points, epsilon);
    if pts.len() >= 2 {
        let first = pts[0];
        let last = pts[pts.len() - 1];
        if (first.x - last.x).hypot(first.y - last.y) < epsilon * 2.0 {
            pts.pop();
        }
    }
    pts
}

fn angles_near_right(corners: &[StrokePoint]) -> bool {
    if corners.len() != 4 {
        return false;
    }
    for i in 0..4 {
        let prev = corners[(i + 3) % 4];
        let curr = corners[i];
        let next = corners[(i + 1) % 4];
        let v1x = prev.x - curr.x;
        let v1y = prev.y - curr.y;
        let v2x = next.x - curr.x;
        let v2y = next.y - curr.y;
        let n1 = v1x.hypot(v1y);
        let n2 = v2x.hypot(v2y);
        if n1 < 1e-4 || n2 < 1e-4 {
            return false;
        }
        let cos_theta = ((v1x * v2x + v1y * v2y) / (n1 * n2)).abs();
        if cos_theta > 0.36 {
            return false;
        }
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pt(x: f32, y: f32) -> StrokePoint {
        StrokePoint::new(x, y, 0.5, 0.0)
    }

    #[test]
    fn recognizes_horizontal_snapped_line() {
        let pts: Vec<_> = (0..12)
            .map(|i| pt(i as f32 * 10.0, 50.0 + (i as f32) * 0.4))
            .collect();
        match recognize_shape(&pts) {
            Some(RecognizedShape::Line(a, b)) => {
                assert!((a.y - b.y).abs() < 1e-3, "expected horizontal snap");
            }
            other => panic!("expected Line, got {:?}", other),
        }
    }

    #[test]
    fn recognizes_triangle() {
        let mut pts = Vec::new();
        for i in 0..6 {
            pts.push(pt(i as f32 * 20.0, 100.0));
        }
        for i in 0..6 {
            let t = i as f32 / 5.0;
            pts.push(pt(100.0 - t * 50.0, 100.0 - t * 90.0));
        }
        for i in 0..6 {
            let t = i as f32 / 5.0;
            pts.push(pt(50.0 - t * 50.0, 10.0 + t * 90.0));
        }
        match recognize_shape(&pts) {
            Some(RecognizedShape::Triangle(verts)) => {
                assert_eq!(verts.len(), 3);
            }
            other => panic!("expected Triangle, got {:?}", other),
        }
    }

    #[test]
    fn recognizes_circle_and_square() {
        let circle: Vec<_> = (0..36)
            .map(|i| {
                let a = (i as f32) * std::f32::consts::TAU / 35.0;
                pt(100.0 + 50.0 * a.cos(), 100.0 + 50.0 * a.sin())
            })
            .collect();
        assert!(matches!(
            recognize_shape(&circle),
            Some(RecognizedShape::Circle(_))
        ));

        let mut sq = Vec::new();
        for i in 0..5 {
            sq.push(pt(i as f32 * 25.0, 0.0));
        }
        for i in 0..5 {
            sq.push(pt(100.0, i as f32 * 25.0));
        }
        for i in 0..5 {
            sq.push(pt(100.0 - i as f32 * 25.0, 100.0));
        }
        for i in 0..5 {
            sq.push(pt(0.0, 100.0 - i as f32 * 25.0));
        }
        assert!(matches!(
            recognize_shape(&sq),
            Some(RecognizedShape::Square(_))
        ));
    }

    #[test]
    fn iterative_rdp_handles_large_pathological_stroke() {
        let pts: Vec<_> = (0..12_000)
            .map(|i| {
                let x = i as f32 * 0.5;
                let y = if i % 2 == 0 { 0.0 } else { 0.25 } + (i as f32 * 0.01).sin() * 5.0;
                pt(x, y)
            })
            .collect();
        let out = rdp(&pts, 2.0);
        assert!(out.len() >= 2);
        assert_eq!(out[0], pts[0]);
        assert_eq!(*out.last().unwrap(), *pts.last().unwrap());
    }
}
