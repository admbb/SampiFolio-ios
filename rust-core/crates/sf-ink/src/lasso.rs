//! Freehand polygon Lasso selection helpers.

use sf_protocol::model::InkStroke;

/// Ray-casting point-in-polygon check.
pub fn point_in_polygon(px: f32, py: f32, poly: &[(f32, f32)]) -> bool {
    if poly.len() < 3 {
        return false;
    }
    let mut inside = false;
    let mut j = poly.len() - 1;
    for i in 0..poly.len() {
        let (xi, yi) = poly[i];
        let (xj, yj) = poly[j];
        let intersects = ((yi > py) != (yj > py))
            && (px < (xj - xi) * (py - yi) / ((yj - yi).abs().max(1e-6) * (yj - yi).signum()) + xi);
        if intersects {
            inside = !inside;
        }
        j = i;
    }
    inside
}

/// Returns true if a majority (or centroid) of the stroke's points fall inside `poly`.
pub fn stroke_selected_by_lasso(stroke: &InkStroke, poly: &[(f32, f32)]) -> bool {
    if stroke.is_deleted || stroke.points.is_empty() || poly.len() < 3 {
        return false;
    }
    let mut inside_count = 0usize;
    let mut sx = 0.0_f32;
    let mut sy = 0.0_f32;
    for p in &stroke.points {
        sx += p.x;
        sy += p.y;
        if point_in_polygon(p.x, p.y, poly) {
            inside_count += 1;
        }
    }
    if inside_count * 2 >= stroke.points.len() {
        return true;
    }
    let n = stroke.points.len() as f32;
    point_in_polygon(sx / n, sy / n, poly)
}

pub fn polygon_aabb(poly: &[(f32, f32)]) -> Option<[f32; 4]> {
    let &(fx, fy) = poly.first()?;
    let mut min_x = fx;
    let mut min_y = fy;
    let mut max_x = fx;
    let mut max_y = fy;
    for &(x, y) in &poly[1..] {
        if x < min_x {
            min_x = x;
        }
        if y < min_y {
            min_y = y;
        }
        if x > max_x {
            max_x = x;
        }
        if y > max_y {
            max_y = y;
        }
    }
    Some([min_x, min_y, max_x, max_y])
}

#[cfg(test)]
mod tests {
    use super::*;
    use sf_protocol::model::{PenNibStyle, StrokePoint, ToolType};

    #[test]
    fn lasso_selects_enclosed_stroke() {
        let poly = [(0.0, 0.0), (100.0, 0.0), (100.0, 100.0), (0.0, 100.0)];
        let inside = InkStroke {
            id: "in".into(),
            tool: ToolType::Pen,
            color_argb: 0xFF000000,
            width: 2.0,
            alpha: 255,
            points: vec![
                StrokePoint::new(20.0, 20.0, 0.5, 1.0),
                StrokePoint::new(80.0, 80.0, 0.5, 1.0),
            ],
            nib_style: PenNibStyle::Fountain,
            dashed: false,
            filled: false,
            double_arrow: false,
            version: 1,
            version_nonce: 1,
            is_deleted: false,
            layer_id: 0,
        };
        let outside = InkStroke {
            id: "out".into(),
            points: vec![
                StrokePoint::new(150.0, 20.0, 0.5, 1.0),
                StrokePoint::new(180.0, 80.0, 0.5, 1.0),
            ],
            ..inside.clone()
        };
        assert!(stroke_selected_by_lasso(&inside, &poly));
        assert!(!stroke_selected_by_lasso(&outside, &poly));
    }
}
