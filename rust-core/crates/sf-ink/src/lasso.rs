//! Freehand polygon Lasso selection helpers.

use sf_protocol::model::InkStroke;

use kurbo::{BezPath, Point, Shape, Vec2};

/// Builds a closed [`BezPath`] from lasso vertices.
fn polygon_bezpath(poly: &[(f32, f32)]) -> BezPath {
    let mut path = BezPath::new();
    if let Some(&(x, y)) = poly.first() {
        path.move_to((x as f64, y as f64));
        for &(x, y) in &poly[1..] {
            path.line_to((x as f64, y as f64));
        }
        path.close_path();
    }
    path
}

/// Nonzero winding number point-in-polygon check (numerically stable, no edge-division zeros).
pub fn point_in_polygon(px: f32, py: f32, poly: &[(f32, f32)]) -> bool {
    if poly.len() < 3 {
        return false;
    }
    polygon_bezpath(poly).winding(Point::new(px as f64, py as f64)) != 0
}

fn cross(u: Vec2, v: Vec2) -> f64 {
    u.x * v.y - u.y * v.x
}

/// True when segments `ab` and `cd` strictly cross (standard cross-product test).
fn segments_intersect(a: Point, b: Point, c: Point, d: Point) -> bool {
    let d1 = cross(b - a, c - a);
    let d2 = cross(b - a, d - a);
    let d3 = cross(d - c, a - c);
    let d4 = cross(d - c, b - c);
    ((d1 > 0.0 && d2 < 0.0) || (d1 < 0.0 && d2 > 0.0))
        && ((d3 > 0.0 && d4 < 0.0) || (d3 < 0.0 && d4 > 0.0))
}

/// Returns true if a majority (or centroid) of the stroke's points fall inside `poly`,
/// or a long segment of the stroke crosses the lasso boundary.
pub fn stroke_selected_by_lasso(stroke: &InkStroke, poly: &[(f32, f32)]) -> bool {
    if stroke.is_deleted || stroke.points.is_empty() || poly.len() < 3 {
        return false;
    }
    let path = polygon_bezpath(poly);
    let mut inside_count = 0usize;
    let mut sx = 0.0_f32;
    let mut sy = 0.0_f32;
    for p in &stroke.points {
        sx += p.x;
        sy += p.y;
        if path.winding(Point::new(p.x as f64, p.y as f64)) != 0 {
            inside_count += 1;
        }
    }
    if inside_count * 2 >= stroke.points.len() {
        return true;
    }
    let n = stroke.points.len() as f32;
    if path.winding(Point::new((sx / n) as f64, (sy / n) as f64)) != 0 {
        return true;
    }
    // Long segments crossing the lasso boundary also select the stroke.
    stroke_crosses_boundary(stroke, poly)
}

fn stroke_crosses_boundary(stroke: &InkStroke, poly: &[(f32, f32)]) -> bool {
    let edges: Vec<(Point, Point)> = poly
        .iter()
        .zip(poly.iter().cycle().skip(1))
        .map(|(&(ax, ay), &(bx, by))| {
            (
                Point::new(ax as f64, ay as f64),
                Point::new(bx as f64, by as f64),
            )
        })
        .collect();
    for win in stroke.points.windows(2) {
        let a = Point::new(win[0].x as f64, win[0].y as f64);
        let b = Point::new(win[1].x as f64, win[1].y as f64);
        // Only test long segments (skip short noise spans).
        if (b - a).hypot2() < 4.0 {
            continue;
        }
        for &(c, d) in &edges {
            if segments_intersect(a, b, c, d) {
                return true;
            }
        }
    }
    false
}

pub fn polygon_aabb(poly: &[(f32, f32)]) -> Option<[f32; 4]> {
    if poly.len() < 3 {
        return None;
    }
    let rect = polygon_bezpath(poly).bounding_box();
    Some([
        rect.x0 as f32,
        rect.y0 as f32,
        rect.x1 as f32,
        rect.y1 as f32,
    ])
}

#[cfg(test)]
mod tests {
    use super::*;
    use sf_protocol::model::{PenNibStyle, StrokePoint, ToolType};

    fn make_stroke(id: &str, pts: Vec<(f32, f32)>) -> InkStroke {
        InkStroke {
            id: id.into(),
            tool: ToolType::Pen,
            color_argb: 0xFF000000,
            width: 2.0,
            alpha: 255,
            points: pts
                .into_iter()
                .map(|(x, y)| StrokePoint::new(x, y, 0.5, 1.0))
                .collect(),
            nib_style: PenNibStyle::Fountain,
            dashed: false,
            filled: false,
            double_arrow: false,
            version: 1,
            version_nonce: 1,
            is_deleted: false,
            layer_id: 0,
        }
    }

    #[test]
    fn lasso_selects_enclosed_stroke() {
        let poly = [(0.0, 0.0), (100.0, 0.0), (100.0, 100.0), (0.0, 100.0)];
        let inside = make_stroke("in", vec![(20.0, 20.0), (80.0, 80.0)]);
        let outside = make_stroke("out", vec![(150.0, 20.0), (180.0, 80.0)]);
        assert!(stroke_selected_by_lasso(&inside, &poly));
        assert!(!stroke_selected_by_lasso(&outside, &poly));
    }

    #[test]
    fn concave_lasso_winding_is_accurate() {
        // "C" shape open to the right: (20,50) is solid, (50,50) is in the notch.
        let poly = [
            (0.0, 0.0),
            (100.0, 0.0),
            (100.0, 20.0),
            (40.0, 20.0),
            (40.0, 80.0),
            (100.0, 80.0),
            (100.0, 100.0),
            (0.0, 100.0),
        ];
        assert!(point_in_polygon(20.0, 50.0, &poly));
        assert!(!point_in_polygon(50.0, 50.0, &poly));
    }

    #[test]
    fn long_line_crossing_boundary_is_selected() {
        let poly = [(0.0, 0.0), (100.0, 0.0), (100.0, 100.0), (0.0, 100.0)];
        // A long horizontal segment passing through the box without any point inside.
        let stroke = make_stroke("line", vec![(50.0, -50.0), (50.0, 150.0)]);
        assert!(stroke_selected_by_lasso(&stroke, &poly));
    }
}
