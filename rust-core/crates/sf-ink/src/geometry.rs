//! Analytical polyline synthesis for all geometry tools (`LINE`, `ARROW`, `RECT`, `OVAL`,
//! `TRIANGLE`, `AXES`) with optional dashed / double-arrow styling.

use sf_protocol::model::{StrokePoint, ToolType};

use kurbo::{flatten, Ellipse, PathEl, Point, Shape};

fn append_segment(out: &mut Vec<StrokePoint>, x0: f32, y0: f32, x1: f32, y1: f32, step: f32) {
    let dist = (x1 - x0).hypot(y1 - y0);
    let n = ((dist / step.max(2.0)).ceil() as usize).clamp(1, 128);
    if out.is_empty() {
        out.push(StrokePoint::new(x0, y0, 0.72, 1.0));
    }
    for i in 1..=n {
        let t = (i as f32) / (n as f32);
        out.push(StrokePoint::new(
            x0 + (x1 - x0) * t,
            y0 + (y1 - y0) * t,
            0.72,
            1.0,
        ));
    }
}

fn append_arrow_head(out: &mut Vec<StrokePoint>, tip_x: f32, tip_y: f32, from_x: f32, from_y: f32) {
    let dx = tip_x - from_x;
    let dy = tip_y - from_y;
    let len = dx.hypot(dy);
    if len < 2.0 {
        return;
    }
    let ux = dx / len;
    let uy = dy / len;
    let head = (len * 0.22).clamp(12.0, 26.0);
    let wing = head * 0.45;
    let bx = tip_x - ux * head;
    let by = tip_y - uy * head;
    let nx = -uy;
    let ny = ux;
    let p1x = bx + nx * wing;
    let p1y = by + ny * wing;
    let p2x = bx - nx * wing;
    let p2y = by - ny * wing;
    out.push(StrokePoint::new(p1x, p1y, 0.72, 1.0));
    out.push(StrokePoint::new(tip_x, tip_y, 0.72, 1.0));
    out.push(StrokePoint::new(p2x, p2y, 0.72, 1.0));
    out.push(StrokePoint::new(tip_x, tip_y, 0.72, 1.0));
}

/// Radius-adaptive ellipse discretization via `kurbo`: large ellipses stay smooth,
/// small circles keep a compact point count. Capped at 256 points to bound memory.
fn append_ellipse(out: &mut Vec<StrokePoint>, cx: f32, cy: f32, rx: f32, ry: f32) {
    if !rx.is_finite() || !ry.is_finite() || rx <= 0.0 || ry <= 0.0 {
        return;
    }
    // Bound the work *before* kurbo allocates or flattens a path. At
    // this scale the 256-vertex limit already dominates the error budget.
    if rx.max(ry) > 8192.0 {
        for i in 0..256 {
            let (sin, cos) = (std::f32::consts::TAU * i as f32 / 256.).sin_cos();
            out.push(StrokePoint::new(cx + rx * cos, cy + ry * sin, 0.72, 1.));
        }
        out.push(out[0]);
        return;
    }
    let ellipse = Ellipse::new((cx as f64, cy as f64), (rx as f64, ry as f64), 0.0);
    let path = ellipse.to_path(0.1);
    let mut pts: Vec<Point> = Vec::new();
    flatten(path, 0.25, |el| match el {
        PathEl::MoveTo(p) | PathEl::LineTo(p) => pts.push(p),
        _ => {}
    });
    if pts.len() < 2 {
        return;
    }
    let max_pts = 256usize;
    let n = pts.len();
    let step = if n > max_pts { n.div_ceil(max_pts) } else { 1 };
    for (i, p) in pts.iter().enumerate() {
        if i % step == 0 {
            out.push(StrokePoint::new(p.x as f32, p.y as f32, 0.72, 1.0));
        }
    }
    // Ensure the closing endpoint is present even when down-sampled.
    if n > 1 && !(n - 1).is_multiple_of(step) {
        let p = pts[n - 1];
        out.push(StrokePoint::new(p.x as f32, p.y as f32, 0.72, 1.0));
    }
}

/// The two axes are disconnected paths. Retain the lower endpoint and never retrace
/// the lower Y half or connect the X arrowhead to the next path.
pub fn geometry_paths(
    tool: ToolType,
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    double_arrow: bool,
) -> [Vec<StrokePoint>; 2] {
    if tool != ToolType::Axes {
        return [
            synthesize_geometry(tool, x0, y0, x1, y1, double_arrow),
            Vec::new(),
        ];
    }
    let (ox, oy) = ((x0 + x1) * 0.5, (y0 + y1) * 0.5);
    [
        synthesize_geometry(ToolType::Arrow, x0.min(x1), oy, x0.max(x1), oy, false),
        synthesize_geometry(ToolType::Arrow, ox, y0.max(y1), ox, y0.min(y1), false),
    ]
}

/// Synthesizes a clean polyline for the given geometry tool from drag start `(x0, y0)` to `(x1, y1)`.
pub fn synthesize_geometry(
    tool: ToolType,
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    double_arrow: bool,
) -> Vec<StrokePoint> {
    if ![x0, y0, x1, y1, x1 - x0, y1 - y0, x0 + x1, y0 + y1]
        .iter()
        .all(|v| v.is_finite())
    {
        return Vec::new();
    }
    let mut out = Vec::with_capacity(96);
    match tool {
        ToolType::Line => {
            append_segment(&mut out, x0, y0, x1, y1, 18.0);
        }
        ToolType::Arrow => {
            append_segment(&mut out, x0, y0, x1, y1, 18.0);
            append_arrow_head(&mut out, x1, y1, x0, y0);
            if double_arrow {
                append_segment(&mut out, x1, y1, x0, y0, 32.0);
                append_arrow_head(&mut out, x0, y0, x1, y1);
            }
        }
        ToolType::Rect => {
            let min_x = x0.min(x1);
            let max_x = x0.max(x1);
            let min_y = y0.min(y1);
            let max_y = y0.max(y1);
            append_segment(&mut out, min_x, min_y, max_x, min_y, 24.0);
            append_segment(&mut out, max_x, min_y, max_x, max_y, 24.0);
            append_segment(&mut out, max_x, max_y, min_x, max_y, 24.0);
            append_segment(&mut out, min_x, max_y, min_x, min_y, 24.0);
        }
        ToolType::Oval => {
            let cx = (x0 + x1) * 0.5;
            let cy = (y0 + y1) * 0.5;
            let rx = (x1 - x0).abs() * 0.5;
            let ry = (y1 - y0).abs() * 0.5;
            append_ellipse(&mut out, cx, cy, rx, ry);
        }
        ToolType::Triangle => {
            let min_x = x0.min(x1);
            let max_x = x0.max(x1);
            let min_y = y0.min(y1);
            let max_y = y0.max(y1);
            let top_x = (min_x + max_x) * 0.5;
            append_segment(&mut out, top_x, min_y, max_x, max_y, 24.0);
            append_segment(&mut out, max_x, max_y, min_x, max_y, 24.0);
            append_segment(&mut out, min_x, max_y, top_x, min_y, 24.0);
        }
        ToolType::Axes => {
            let min_x = x0.min(x1);
            let max_x = x0.max(x1);
            let min_y = y0.min(y1);
            let max_y = y0.max(y1);
            let ox = (min_x + max_x) * 0.5;
            let oy = (min_y + max_y) * 0.5;
            // X-axis + arrowhead
            append_segment(&mut out, min_x, oy, max_x, oy, 24.0);
            append_arrow_head(&mut out, max_x, oy, min_x, oy);
            // Return to origin then Y-axis upwards + arrowhead
            out.push(StrokePoint::new(ox, oy, 0.72, 1.0));
            append_segment(&mut out, ox, max_y, ox, min_y, 24.0);
            append_arrow_head(&mut out, ox, min_y, ox, max_y);
        }
        _ => {}
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn axes_have_distinct_paths_and_full_extents() {
        let [horizontal, vertical] = geometry_paths(ToolType::Axes, 100., 200., 0., 0., false);
        assert_eq!((horizontal[0].x, horizontal[0].y), (0., 100.));
        assert_eq!((vertical[0].x, vertical[0].y), (50., 200.));
        assert_eq!(vertical.iter().filter(|p| p.y == 200.).count(), 1);
        assert_eq!(vertical.last().unwrap().y, 0.);
    }

    #[test]
    fn synthesizes_all_six_geometry_tools() {
        for tool in [
            ToolType::Line,
            ToolType::Arrow,
            ToolType::Rect,
            ToolType::Oval,
            ToolType::Triangle,
            ToolType::Axes,
        ] {
            let pts = synthesize_geometry(tool, 10.0, 20.0, 110.0, 120.0, true);
            assert!(pts.len() >= 2, "tool {tool:?} should synthesize points");
            assert!(pts.iter().all(|p| p.x.is_finite() && p.y.is_finite()));
        }
    }

    #[test]
    fn huge_ellipse_is_bounded_and_closed() {
        let pts = synthesize_geometry(ToolType::Oval, -1e30, 0., 1e30, 40., false);
        assert_eq!(pts.len(), 257);
        assert_eq!(pts.first(), pts.last());
        assert!(pts.iter().all(|p| p.x.is_finite() && p.y.is_finite()));
        assert!(synthesize_geometry(ToolType::Line, -f32::MAX, 0., f32::MAX, 1., false).is_empty());
    }

    #[test]
    fn large_ellipse_has_more_points_than_small_circle() {
        let big = synthesize_geometry(ToolType::Oval, 0.0, 0.0, 2000.0, 2000.0, false);
        let small = synthesize_geometry(ToolType::Oval, 0.0, 0.0, 40.0, 40.0, false);
        assert!(big.len() > small.len());
        assert!(
            big.len() <= 258,
            "ellipse point count capped: {}",
            big.len()
        );
        assert!(big.iter().all(|p| p.x.is_finite() && p.y.is_finite()));
    }
}
