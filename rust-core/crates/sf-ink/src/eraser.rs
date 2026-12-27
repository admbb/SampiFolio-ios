//! Stroke hit-testing and precision partial-stroke splitting for Eraser tool.

use sf_protocol::model::{InkStroke, StrokePoint};

/// Dynamic erase threshold for a segment: base radius plus the larger of the two
/// endpoints' resolved `half_width`, falling back to `stroke.width * 0.5`.
#[inline]
fn segment_threshold(stroke: &InkStroke, a: &StrokePoint, b: &StrokePoint, radius: f32) -> f32 {
    let width = stroke.width * 0.5;
    radius + a.half_width.max(b.half_width).max(width)
}

const MIN_FRAGMENT_ARC_LEN: f32 = 1.5;
struct Sweep {
    ax: f64,
    ay: f64,
    u: f64,
    v: f64,
    len: f64,
    max_half_width: f32,
}
impl Sweep {
    fn new(s: &InkStroke, ax: f32, ay: f32, bx: f32, by: f32, r: f32) -> Option<Self> {
        if s.is_deleted
            || s.points.is_empty()
            || r < 0.
            || ![ax, ay, bx, by, r].iter().all(|v| v.is_finite())
        {
            return None;
        }
        let (mut l, mut t, mut h, mut b, mut pad) =
            (f32::MAX, f32::MAX, f32::MIN, f32::MIN, s.width * 0.5);
        for p in &s.points {
            l = l.min(p.x);
            t = t.min(p.y);
            h = h.max(p.x);
            b = b.max(p.y);
            pad = pad.max(p.half_width);
        }
        let max_half_width = pad;
        pad += r;
        if l > ax.max(bx) + pad
            || t > ay.max(by) + pad
            || h < ax.min(bx) - pad
            || b < ay.min(by) - pad
        {
            return None;
        }
        let (ax, ay) = (ax as f64, ay as f64);
        let (dx, dy) = (bx as f64 - ax, by as f64 - ay);
        let len = dx.hypot(dy);
        let (u, v, len) = if len < 1e-4 {
            (1., 0., 0.)
        } else {
            (dx / len, dy / len, len)
        };
        Some(Self {
            ax,
            ay,
            u,
            v,
            len,
            max_half_width,
        })
    }
    // In sweep coordinates the capsule is the convex union of a strip and two disks.
    fn cut(&self, a: StrokePoint, b: StrokePoint, r: f32) -> Option<(f32, f32)> {
        let local = |p: StrokePoint| {
            let (x, y) = (p.x as f64 - self.ax, p.y as f64 - self.ay);
            (x * self.u + y * self.v, y * self.u - x * self.v)
        };
        let (x, y) = local(a);
        let (x1, y1) = local(b);
        let (dx, dy, r) = (x1 - x, y1 - y, r as f64);
        let d = dx * dx + dy * dy;
        if d == 0. {
            return ((x - x.clamp(0., self.len)).hypot(y) <= r).then_some((0., 1.));
        }
        let (mut lo, mut hi) = (1f64, 0f64);
        let mut add = |l: f64, h: f64| {
            if l <= h && l <= 1. && h >= 0. {
                lo = lo.min(l.max(0.));
                hi = hi.max(h.min(1.));
            }
        };
        for center in [0., self.len] {
            let f = x - center;
            let cross = f * dy - y * dx;
            let disc = r * r * d - cross * cross;
            if disc >= 0. {
                let mid = -(f * dx + y * dy);
                let root = disc.sqrt();
                add((mid - root) / d, (mid + root) / d)
            }
            if self.len == 0. {
                break;
            }
        }
        if self.len > 0. {
            let slab = |p: f64, v: f64, l: f64, h: f64| {
                if v == 0. {
                    if p >= l && p <= h {
                        (0., 1.)
                    } else {
                        (2., -1.)
                    }
                } else {
                    let (a, b) = ((l - p) / v, (h - p) / v);
                    (a.min(b), a.max(b))
                }
            };
            let (a, b) = slab(x, dx, 0., self.len);
            let (c, d) = slab(y, dy, -r, r);
            add(a.max(c), b.min(d));
        }
        (lo <= hi).then_some((lo as f32, hi as f32))
    }
}
pub fn stroke_hits_circle(s: &InkStroke, x: f32, y: f32, r: f32) -> bool {
    stroke_hits_capsule(s, x, y, x, y, r)
}
pub fn split_stroke_by_circle(
    s: &InkStroke,
    x: f32,
    y: f32,
    r: f32,
) -> Option<Vec<Vec<StrokePoint>>> {
    split_stroke_by_capsule(s, x, y, x, y, r)
}
pub fn stroke_hits_capsule(s: &InkStroke, ax: f32, ay: f32, bx: f32, by: f32, r: f32) -> bool {
    let Some(q) = Sweep::new(s, ax, ay, bx, by, r) else {
        return false;
    };
    let hit = |a, b| q.cut(a, b, segment_threshold(s, &a, &b, r)).is_some();
    if s.points.len() == 1 {
        return hit(s.points[0], s.points[0]);
    }
    s.points.windows(2).any(|p| hit(p[0], p[1]))
}
pub fn split_stroke_by_capsule(
    s: &InkStroke,
    ax: f32,
    ay: f32,
    bx: f32,
    by: f32,
    r: f32,
) -> Option<Vec<Vec<StrokePoint>>> {
    split_with_extent(s, ax, ay, bx, by, r).map(|(runs, _)| runs)
}

/// Report the width collected by the broad phase for dirty-tile padding.
pub fn split_with_extent(
    s: &InkStroke,
    ax: f32,
    ay: f32,
    bx: f32,
    by: f32,
    r: f32,
) -> Option<(Vec<Vec<StrokePoint>>, f32)> {
    let q = Sweep::new(s, ax, ay, bx, by, r)?;
    let pts = &s.points;
    if pts.len() == 1 {
        let p = pts[0];
        return q
            .cut(p, p, segment_threshold(s, &p, &p, r))
            .map(|_| (vec![], q.max_half_width));
    }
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

    let mut runs = Vec::new();
    // Defer allocation until a run has enough arc length to survive.
    let mut finish =
        |head: Option<StrokePoint>, body: &[StrokePoint], tail: Option<StrokePoint>| {
            let mut previous: Option<StrokePoint> = None;
            let mut length = 0.;
            for p in head.into_iter().chain(body.iter().copied()).chain(tail) {
                if let Some(a) = previous {
                    length += (p.x - a.x).hypot(p.y - a.y);
                    if length >= MIN_FRAGMENT_ARC_LEN {
                        let mut run = Vec::with_capacity(body.len() + 2);
                        run.extend(head);
                        run.extend_from_slice(body);
                        run.extend(tail);
                        runs.push(run);
                        break;
                    }
                }
                previous = Some(p);
            }
        };
    let mut start = 0;
    let mut head = None;
    for (i, p) in pts.windows(2).enumerate() {
        let (a, b) = (p[0], p[1]);
        let Some((l, h)) = q.cut(a, b, segment_threshold(s, &a, &b, r)) else {
            continue;
        };
        if l >= h {
            continue;
        }
        finish(head, &pts[start..=i], (l > 0.).then(|| interp(a, b, l)));
        head = (h < 1.).then(|| interp(a, b, h));
        start = i + 1;
    }
    if start == 0 {
        return None;
    }
    finish(head, &pts[start..], None);
    Some((runs, q.max_half_width))
}
#[cfg(test)]
mod tests {
    use super::*;
    use sf_protocol::model::{PenNibStyle, ToolType};

    fn horizontal() -> InkStroke {
        let pts = (0..=10)
            .map(|i| StrokePoint::new(i as f32 * 10.0, 50.0, 0.7, 1.0))
            .collect();
        InkStroke {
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
        }
    }

    #[test]
    fn invalid_sweeps_do_not_erase() {
        let st = horizontal();
        for (x, r) in [(0., -10.), (50., f32::INFINITY), (f32::NAN, 4.)] {
            assert!(!stroke_hits_capsule(&st, x, 50., 100., 50., r));
            assert!(split_stroke_by_capsule(&st, x, 50., 100., 50., r).is_none());
        }
    }

    #[test]
    fn capsule_sweep_no_gap_on_fast_swipe() {
        let st = horizontal();
        let runs = split_stroke_by_capsule(&st, 0., 0., 100., 100., 3.).unwrap();
        assert_eq!(runs.len(), 2);
        let edge = 4.5 * 2f32.sqrt();
        assert!((runs[0].last().unwrap().x - 50. + edge).abs() < 1e-4);
        assert!((runs[1][0].x - 50. - edge).abs() < 1e-4);
        let mut dot = st;
        dot.points = vec![dot.points[5]];
        assert!(split_stroke_by_capsule(&dot, 0., 0., 100., 100., 3.)
            .unwrap()
            .is_empty());
    }

    #[test]
    fn precision_split_filters_micro_debris() {
        let runs = split_stroke_by_circle(&horizontal(), 5., 50., 2.5).unwrap();
        assert_eq!(runs.len(), 1);
        assert_eq!(runs[0][0].x, 9.);
    }

    #[test]
    fn precision_split_multi_pass_same_stroke() {
        let mut st = horizontal();
        for i in 0..10 {
            let x = 10. * i as f32;
            let mut runs = split_stroke_by_capsule(&st, x, 50., x + 7., 50., 1.5).unwrap();
            if i == 9 {
                assert!(runs.is_empty());
                break;
            }
            assert_eq!(runs.len(), 1);
            st.points = runs.pop().unwrap();
            assert!((st.points[0].x - x - 10.).abs() < 1e-4);
        }
    }

    #[test]
    fn precision_eraser_splits_stroke_into_two_runs() {
        let st = horizontal();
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
                assert!(run
                    .iter()
                    .all(|p| p.x.is_finite() && p.y.is_finite() && p.half_width.is_finite()));
            }
        }
    }
}
