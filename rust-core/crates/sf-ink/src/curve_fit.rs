//! Active stroke builder managing real samples, O(1) predicted tail replacement,
//! and asynchronous Apple Pencil `estimationUpdateIndex` retroactive property patching.

use sf_protocol::model::StrokePoint;

use kurbo::{
    fit_to_bezpath_opt, flatten, BezPath, CurveFitSample, ParamCurveFit, PathEl, Point, Vec2,
};

use crate::ring_buffer::RawInputSample;

#[derive(Clone, Copy, Debug)]
pub struct ActivePoint {
    pub x: f32,
    pub y: f32,
    pub force: f32,
    pub altitude: f32,
    pub azimuth_x: f32,
    pub azimuth_y: f32,
    pub estimation_index: u64,
    pub timestamp_ns: u64,
    pub speed: f32,
}

impl ActivePoint {
    pub fn from_sample(s: RawInputSample) -> Self {
        Self {
            x: s.x,
            y: s.y,
            force: if s.force.is_finite() && s.force > 0.0 {
                s.force.clamp(0.05, 1.0)
            } else {
                0.5
            },
            altitude: if s.altitude.is_finite() {
                s.altitude
            } else {
                0.0
            },
            azimuth_x: s.azimuth_x,
            azimuth_y: s.azimuth_y,
            estimation_index: s.estimation_index,
            timestamp_ns: s.timestamp_ns,
            speed: 0.0,
        }
    }

    pub fn to_stroke_point(self) -> StrokePoint {
        let pressure = if self.force.is_finite() {
            self.force.clamp(0.05, 1.0)
        } else {
            0.5
        };
        let tilt = if self.altitude.is_finite() {
            self.altitude
        } else {
            0.0
        };
        StrokePoint::new(self.x, self.y, pressure, tilt)
    }
}

#[derive(Default, Debug)]
pub struct ActiveStrokeBuffer {
    pub real_points: Vec<ActivePoint>,
    pub predicted_points: Vec<ActivePoint>,
}

impl ActiveStrokeBuffer {
    pub fn new() -> Self {
        Self {
            real_points: Vec::with_capacity(256),
            predicted_points: Vec::with_capacity(16),
        }
    }

    pub fn clear(&mut self) {
        self.real_points.clear();
        self.predicted_points.clear();
    }

    pub fn begin(&mut self, s: RawInputSample) {
        self.clear();
        self.real_points.push(ActivePoint::from_sample(s));
    }

    /// Appends a real coalesced/moved sample and drops stale predicted tail in O(1).
    pub fn push_real(&mut self, s: RawInputSample) {
        self.predicted_points.clear();
        let mut pt = ActivePoint::from_sample(s);
        if let Some(last) = self.real_points.last() {
            let dx = s.x - last.x;
            let dy = s.y - last.y;
            if dx * dx + dy * dy < 0.09 {
                return;
            }
            let dt_sec = if s.timestamp_ns > last.timestamp_ns {
                ((s.timestamp_ns - last.timestamp_ns) as f64 * 1e-9).clamp(1e-4, 0.25) as f32
            } else {
                1.0 / 240.0
            };
            let raw_speed = (dx.hypot(dy) / dt_sec).min(4000.0);
            pt.speed = if raw_speed.is_finite() {
                (last.speed * 0.65 + raw_speed * 0.35).clamp(0.0, 4000.0)
            } else {
                last.speed
            };
        }
        self.real_points.push(pt);
    }

    /// Appends a predicted lookahead sample (never persisted to WAL or tile pool).
    pub fn push_predicted(&mut self, s: RawInputSample) {
        let mut pt = ActivePoint::from_sample(s);
        if let Some(last) = self
            .predicted_points
            .last()
            .or_else(|| self.real_points.last())
        {
            let dx = s.x - last.x;
            let dy = s.y - last.y;
            let dist = dx.hypot(dy);
            if dist < 0.05 {
                pt.speed = last.speed;
            } else {
                let dt_sec = if s.timestamp_ns > last.timestamp_ns {
                    ((s.timestamp_ns - last.timestamp_ns) as f64 * 1e-9).clamp(1e-4, 0.25) as f32
                } else {
                    1.0 / 240.0
                };
                let raw_speed = (dist / dt_sec).min(4000.0);
                pt.speed = if raw_speed.is_finite() {
                    (last.speed * 0.65 + raw_speed * 0.35).clamp(0.0, 4000.0)
                } else {
                    last.speed
                };
            }
        }
        self.predicted_points.push(pt);
    }

    /// Patches force/altitude/azimuth in-place from `touchesEstimatedPropertiesUpdated`.
    pub fn apply_estimated_patch(&mut self, s: RawInputSample) -> bool {
        if s.estimation_index == 0 {
            return false;
        }
        for p in self.real_points.iter_mut().rev().take(64) {
            if p.estimation_index == s.estimation_index {
                if s.force.is_finite() && s.force > 0.0 {
                    p.force = s.force.clamp(0.05, 1.0);
                }
                if s.altitude.is_finite() {
                    p.altitude = s.altitude;
                }
                p.azimuth_x = s.azimuth_x;
                p.azimuth_y = s.azimuth_y;
                return true;
            }
        }
        false
    }

    /// Commits only real points (discarding predictions) into a persistable `Vec<StrokePoint>`.
    /// Uses the exact same width dynamics, start-of-stroke lift, distance clamp, and taper as
    /// `write_live_stroke_ribbon_with_feel`, and preserves real control points (no `refine_with_kurbo`
    /// re-fitting) so wet ink and baked Centripetal Catmull-Rom cubics align mathematically.
    pub fn finalize_with_brush(&mut self, brush: crate::nib::BrushParams) -> Vec<StrokePoint> {
        let feel = crate::nib::SFInkFeelConfig::default_for_nib(brush.nib_style);
        self.finalize_with_brush_and_feel(brush, feel)
    }

    pub fn finalize_with_brush_and_feel(
        &mut self,
        brush: crate::nib::BrushParams,
        feel: crate::nib::SFInkFeelConfig,
    ) -> Vec<StrokePoint> {
        let samples = &self.real_points;
        let widths = active_widths(samples.len(), |i| samples[i], brush, feel, true);
        let points = samples
            .iter()
            .zip(widths)
            .map(|(sample, width)| {
                let mut point = sample.to_stroke_point();
                point.half_width = width;
                point
            })
            .collect();
        self.clear();
        points
    }

    pub fn finalize_points(&mut self) -> Vec<StrokePoint> {
        self.predicted_points.clear();
        self.real_points
            .drain(..)
            .map(ActivePoint::to_stroke_point)
            .collect()
    }

    pub fn total_render_points(&self) -> usize {
        self.real_points.len() + self.predicted_points.len()
    }
}

/// Shared real-time & finalization width pipeline so live strokes and finalized strokes
/// produce identical half-widths (including start-of-stroke 2–3 point lift, EMA force,
/// distance-clamped smoothing, and endpoint taper) with zero pen-up "puff".
pub fn compute_active_point_widths(
    samples: &[ActivePoint],
    brush: crate::nib::BrushParams,
    feel: crate::nib::SFInkFeelConfig,
    is_finished: bool,
    out: &mut Vec<f32>,
) {
    out.clear();
    out.extend(active_widths(
        samples.len(),
        |i| samples[i],
        brush,
        feel,
        is_finished,
    ));
}

/// Stream the same widths into either the live strip or the persisted stroke.
/// Only the initial lift needs lookahead. Keep its first three widths on the stack.
pub(crate) fn active_widths(
    n: usize,
    sample_at: impl Fn(usize) -> ActivePoint + Copy,
    brush: crate::nib::BrushParams,
    feel: crate::nib::SFInkFeelConfig,
    is_finished: bool,
) -> impl Iterator<Item = f32> {
    let base_r = (brush.base_width * 0.5).max(0.4);
    let max_rate = (base_r * 0.28).max(0.05);
    let distance = move |i: usize| {
        let a = sample_at(i - 1);
        let b = sample_at(i);
        (b.x - a.x).hypot(b.y - a.y)
    };
    let mut total_arc = 0.;
    for i in 1..n {
        total_arc += distance(i);
        // Live ink only tapers at the start.
        if !is_finished && total_arc >= 1e-3 {
            break;
        }
    }
    let mut ema_force = 0.;
    let mut raw = (0..n).map(move |i| {
        let sample = sample_at(i);
        let prev = sample_at(i.saturating_sub(1));
        let next = sample_at((i + 1).min(n - 1));
        let (dx, dy) = (next.x - prev.x, next.y - prev.y);
        let len = dx.hypot(dy);
        let (tx, ty) = if len > 1e-4 {
            (dx / len, dy / len)
        } else {
            (1., 0.)
        };
        ema_force = if i == 0 {
            sample.force
        } else {
            ema_force * 0.55 + sample.force * 0.45
        };
        crate::nib::compute_half_width_with_dynamics(
            brush,
            feel,
            ema_force,
            sample.altitude,
            tx,
            ty,
            sample.azimuth_x,
            sample.azimuth_y,
            sample.speed,
        )
    });
    let mut prefix = [0.; 3];
    let first = n.min(3);
    for (slot, hw) in prefix[..first].iter_mut().zip(&mut raw) {
        *slot = hw;
    }
    if n >= 3 {
        let floor_r = (prefix[2] * 0.72).max(base_r * 0.55);
        for hw in &mut prefix[..2] {
            if *hw < floor_r {
                *hw = *hw * 0.35 + floor_r * 0.65;
            }
        }
    }
    let mut arc = 0.;
    let mut previous = 0.;
    prefix
        .into_iter()
        .take(first)
        .chain(raw)
        .enumerate()
        .map(move |(i, mut hw)| {
            if i > 0 {
                let dist = distance(i);
                arc += dist;
                let max_delta = max_rate * dist.max(0.5);
                let delta: f32 = hw - previous;
                if delta.abs() > max_delta {
                    hw = previous + delta.signum() * max_delta;
                }
            }
            previous = hw;
            if total_arc < 1e-3 {
                return hw;
            }
            crate::nib::apply_endpoint_taper(
                hw,
                arc,
                (total_arc - arc).max(0.),
                base_r,
                brush,
                feel,
                is_finished,
                sample_at(i).speed,
            )
        })
}

/// Applies distance-clamped width smoothing so initial touch-down pressure jumps
/// never produce a needle-thin cliff tail (`<= 0.28 * base_radius` per `1 pt` arc length).
pub fn smooth_widths_distance_clamped(points: &mut [StrokePoint], base_radius: f32) {
    if points.len() < 2 {
        return;
    }
    let max_rate = (base_radius * 0.28).max(0.05);
    // Gentle lift on the very first 2-3 samples if they start significantly thinner than the body.
    if points.len() >= 3 {
        let body_ref = points[2.min(points.len() - 1)].half_width;
        let floor_r = (body_ref * 0.72).max(base_radius * 0.55);
        for p in points.iter_mut().take(2) {
            if p.half_width < floor_r {
                p.half_width = p.half_width * 0.35 + floor_r * 0.65;
            }
        }
    }
    for i in 1..points.len() {
        let prev = points[i - 1];
        let curr = &mut points[i];
        let dist = (curr.x - prev.x).hypot(curr.y - prev.y).max(0.5);
        let max_delta = max_rate * dist;
        let delta = curr.half_width - prev.half_width;
        if delta.abs() > max_delta {
            curr.half_width = prev.half_width + delta.signum() * max_delta;
        }
    }
}

/// Local adaptive Centripetal Catmull-Rom subdivision for sparse or sharp-turning segments.
pub fn subdivide_catmull_rom(points: &[StrokePoint]) -> Vec<StrokePoint> {
    if points.len() < 3 {
        return points.to_vec();
    }
    let mut out = Vec::with_capacity(points.len() * 2);
    out.push(points[0]);
    for i in 0..(points.len() - 1) {
        let p0 = points[i.saturating_sub(1)];
        let p1 = points[i];
        let p2 = points[i + 1];
        let p3 = points[(i + 2).min(points.len() - 1)];

        let seg_len = (p2.x - p1.x).hypot(p2.y - p1.y);
        let v1x = p1.x - p0.x;
        let v1y = p1.y - p0.y;
        let v2x = p2.x - p1.x;
        let v2y = p2.y - p1.y;
        let l1 = v1x.hypot(v1y);
        let l2 = v2x.hypot(v2y);
        let sharp_turn = if l1 > 1e-3 && l2 > 1e-3 {
            let cos_a = ((v1x * v2x + v1y * v2y) / (l1 * l2)).clamp(-1.0, 1.0);
            cos_a < 0.96
        } else {
            false
        };

        let steps = if seg_len > 14.0 || (sharp_turn && seg_len > 3.5) {
            ((seg_len / 5.0).ceil() as usize).clamp(2, 6)
        } else {
            1
        };

        if steps > 1 {
            // Centripetal knot spacing (alpha = 0.5).
            let t0 = 0.0_f32;
            let t1 = t0 + (p1.x - p0.x).hypot(p1.y - p0.y).max(1e-3).sqrt();
            let t2 = t1 + (p2.x - p1.x).hypot(p2.y - p1.y).max(1e-3).sqrt();
            let t3 = t2 + (p3.x - p2.x).hypot(p3.y - p2.y).max(1e-3).sqrt();
            let lerp_pt = |a: StrokePoint, b: StrokePoint, u: f32| -> StrokePoint {
                StrokePoint {
                    x: a.x + (b.x - a.x) * u,
                    y: a.y + (b.y - a.y) * u,
                    pressure: a.pressure + (b.pressure - a.pressure) * u,
                    tilt: a.tilt + (b.tilt - a.tilt) * u,
                    half_width: a.half_width + (b.half_width - a.half_width) * u,
                }
            };
            for s in 1..steps {
                let u = s as f32 / steps as f32;
                let t = t1 + (t2 - t1) * u;
                let a1 = lerp_pt(p0, p1, (t - t0) / (t1 - t0).max(1e-4));
                let a2 = lerp_pt(p1, p2, (t - t1) / (t2 - t1).max(1e-4));
                let a3 = lerp_pt(p2, p3, (t - t2) / (t3 - t2).max(1e-4));
                let b1 = lerp_pt(a1, a2, (t - t0) / (t2 - t0).max(1e-4));
                let b2 = lerp_pt(a2, a3, (t - t1) / (t3 - t1).max(1e-4));
                let c = lerp_pt(b1, b2, (t - t1) / (t2 - t1).max(1e-4));
                out.push(c);
            }
        }
        out.push(p2);
    }
    out
}

/// Cumulative arc lengths (index-aligned) and total length of a point polyline.
fn cumulative_arc(pts: &[Point]) -> (Vec<f64>, f64) {
    let mut cum = Vec::with_capacity(pts.len());
    let mut total = 0.0_f64;
    cum.push(0.0);
    for w in pts.windows(2) {
        total += (w[1] - w[0]).hypot();
        cum.push(total);
    }
    (cum, total)
}

/// Polyline-backed [`ParamCurveFit`] used to Bézier-fit a raw point sequence.
struct PolylineFitter<'a> {
    pts: &'a [Point],
    cum: &'a [f64],
    total: f64,
}

impl ParamCurveFit for PolylineFitter<'_> {
    fn sample_pt_deriv(&self, t: f64) -> (Point, Vec2) {
        let s = t.clamp(0.0, 1.0) * self.total;
        let idx = self.cum.partition_point(|&c| c < s);
        let i = idx.saturating_sub(1).min(self.pts.len().saturating_sub(2));
        let seg_len = self.cum[i + 1] - self.cum[i];
        let u = if seg_len > 1e-9 {
            (s - self.cum[i]) / seg_len
        } else {
            0.0
        };
        let a = self.pts[i];
        let b = self.pts[i + 1];
        let p = a + (b - a) * u;
        let d = if seg_len > 1e-9 {
            (b - a) / seg_len
        } else {
            Vec2::new(1.0, 0.0)
        };
        (p, d)
    }

    fn sample_pt_tangent(&self, t: f64, _sign: f64) -> CurveFitSample {
        let (p, d) = self.sample_pt_deriv(t);
        CurveFitSample { p, tangent: d }
    }

    fn break_cusp(&self, range: std::ops::Range<f64>) -> Option<f64> {
        // Only report vertices with a sharp direction change as cusps; straight-line
        // vertices must not split the fit (which would defeat point compression).
        for i in 1..self.pts.len().saturating_sub(1) {
            let t = self.cum[i] / self.total;
            if t <= range.start || t >= range.end {
                continue;
            }
            let d1 = self.pts[i] - self.pts[i - 1];
            let d2 = self.pts[i + 1] - self.pts[i];
            let l1 = d1.hypot();
            let l2 = d2.hypot();
            if l1 < 1e-6 || l2 < 1e-6 {
                continue;
            }
            let cos_a = (d1.dot(d2) / (l1 * l2)).clamp(-1.0, 1.0);
            // Direction change above ~20° (cos < 0.94) is treated as a corner.
            if cos_a < 0.94 {
                return Some(t);
            }
        }
        None
    }
}

/// Flattens a Bézier path into a dense polyline via curvature-adaptive subdivision.
fn flatten_points(path: &BezPath, tolerance: f64) -> Vec<Point> {
    let mut pts: Vec<Point> = Vec::new();
    flatten(path.clone(), tolerance, |el| match el {
        PathEl::MoveTo(p) | PathEl::LineTo(p) => pts.push(p),
        _ => {}
    });
    pts
}

/// Resamples flattened points back to [`StrokePoint`], interpolating `pressure` / `tilt` /
/// `half_width` from the raw samples by normalized arc length.
fn resample_attributes(
    raw: &[StrokePoint],
    cum_raw: &[f64],
    total_raw: f64,
    flat: &[Point],
) -> Vec<StrokePoint> {
    let (cum_flat, total_flat) = cumulative_arc(flat);
    if total_flat < 1e-6 || raw.len() < 2 {
        return raw.to_vec();
    }
    let mut out = Vec::with_capacity(flat.len());
    for (j, p) in flat.iter().enumerate() {
        let u = cum_flat[j] / total_flat;
        let s = u * total_raw;
        let idx = cum_raw.partition_point(|&c| c < s);
        let i = idx.saturating_sub(1).min(raw.len() - 2);
        let seg_len = cum_raw[i + 1] - cum_raw[i];
        let t = if seg_len > 1e-9 {
            (s - cum_raw[i]) / seg_len
        } else {
            0.0
        };
        let a = raw[i];
        let b = raw[i + 1];
        let mut sp = StrokePoint::new(
            p.x as f32,
            p.y as f32,
            a.pressure + (b.pressure - a.pressure) * t as f32,
            a.tilt + (b.tilt - a.tilt) * t as f32,
        );
        sp.half_width = a.half_width + (b.half_width - a.half_width) * t as f32;
        out.push(sp);
    }
    out
}

/// Curvature-adaptive Bézier fit + arc-length resampling for committed strokes.
/// Falls back to the original fast path for tiny strokes, and to Catmull-Rom when
/// fitting produces too few points.
pub fn refine_with_kurbo(points: &[StrokePoint]) -> Vec<StrokePoint> {
    if points.len() <= 3 {
        return points.to_vec();
    }
    let raw_pts: Vec<Point> = points
        .iter()
        .map(|p| Point::new(p.x as f64, p.y as f64))
        .collect();
    let (cum_raw, total_raw) = cumulative_arc(&raw_pts);
    if total_raw < 2.0 {
        return points.to_vec();
    }
    let fitter = PolylineFitter {
        pts: &raw_pts,
        cum: &cum_raw,
        total: total_raw,
    };
    let path = fit_to_bezpath_opt(&fitter, 0.35);
    let flat = flatten_points(&path, 0.2);
    if flat.len() < 2 {
        return subdivide_catmull_rom(points);
    }
    let out = resample_attributes(points, &cum_raw, total_raw, &flat);
    if out.len() < 2 {
        points.to_vec()
    } else {
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn streaming_widths_match_split_predictions_and_finalize_without_tail() {
        let brush = crate::nib::BrushParams::default();
        let feel = crate::nib::SFInkFeelConfig::default();
        let mut active = ActiveStrokeBuffer::new();
        for i in 0..12 {
            let sample = RawInputSample {
                x: i as f32 * 3.,
                force: if i < 2 { 0.1 } else { 0.9 },
                ..Default::default()
            };
            if i < 9 {
                active.push_real(sample);
            } else {
                active.push_predicted(sample);
            }
        }
        let pts: Vec<_> = active
            .real_points
            .iter()
            .chain(&active.predicted_points)
            .copied()
            .collect();
        let mut expected = Vec::new();
        for n in 0..=pts.len() {
            compute_active_point_widths(&pts[..n], brush, feel, false, &mut expected);
            let stream = active_widths(
                n,
                |i| {
                    if i < 9 {
                        active.real_points[i]
                    } else {
                        active.predicted_points[i - 9]
                    }
                },
                brush,
                feel,
                false,
            );
            assert!(stream.eq(expected.iter().copied()));
        }
        let finished = active.finalize_with_brush_and_feel(brush, feel);
        assert_eq!(finished.len(), 9);
        assert_eq!(finished[0].half_width, expected[0]);
        assert!(finished[8].half_width < expected[8]);
        assert!(active.real_points.is_empty() && active.predicted_points.is_empty());
    }

    #[test]
    fn finalized_radius_preserves_nib_direction_and_pencil_grade() {
        use crate::nib::BrushParams;
        use sf_protocol::model::{PenNibStyle, PencilGrade, ToolType};
        let radius = |brush, azimuth_x| {
            let mut buf = ActiveStrokeBuffer::new();
            buf.begin(RawInputSample {
                force: 0.7,
                altitude: 0.45,
                azimuth_x,
                ..Default::default()
            });
            buf.finalize_with_brush(brush)[0].half_width
        };
        let calligraphy = BrushParams {
            nib_style: PenNibStyle::Calligraphy,
            ..Default::default()
        };
        assert!(radius(calligraphy, 0.0) > radius(calligraphy, 1.0));
        let pencil = BrushParams {
            tool: ToolType::Pencil,
            pencil_grade: PencilGrade::B4,
            ..Default::default()
        };
        assert!(
            radius(pencil, 1.0)
                > radius(
                    BrushParams {
                        pencil_grade: PencilGrade::H2,
                        ..pencil
                    },
                    1.0
                )
        );
    }

    #[test]
    fn predicted_tail_replaced_and_estimated_patched() {
        let mut buf = ActiveStrokeBuffer::new();
        buf.begin(RawInputSample {
            x: 0.0,
            y: 0.0,
            force: 0.4,
            estimation_index: 101,
            ..Default::default()
        });
        buf.push_predicted(RawInputSample {
            x: 5.0,
            y: 5.0,
            ..Default::default()
        });
        buf.push_predicted(RawInputSample {
            x: 10.0,
            y: 10.0,
            ..Default::default()
        });
        assert_eq!(buf.total_render_points(), 3);

        buf.push_real(RawInputSample {
            x: 4.0,
            y: 4.0,
            force: 0.5,
            estimation_index: 102,
            ..Default::default()
        });
        assert_eq!(buf.predicted_points.len(), 0);
        assert_eq!(buf.real_points.len(), 2);

        let patched = buf.apply_estimated_patch(RawInputSample {
            estimation_index: 101,
            force: 0.9,
            altitude: 0.7,
            ..Default::default()
        });
        assert!(patched);
        assert!((buf.real_points[0].force - 0.9).abs() < 1e-6);

        let final_pts = buf.finalize_points();
        assert_eq!(final_pts.len(), 2);
    }

    #[test]
    fn refine_with_kurbo_compresses_straight_line() {
        let pts: Vec<StrokePoint> = (0..=100)
            .map(|i| StrokePoint::new(i as f32, 0.0, 0.5, 1.0))
            .collect();
        let refined = refine_with_kurbo(&pts);
        assert!(
            refined.len() < pts.len() / 2,
            "straight line should compress: {} -> {}",
            pts.len(),
            refined.len()
        );
        assert!(refined.iter().all(|p| p.x.is_finite() && p.y.is_finite()));
    }

    #[test]
    fn refine_with_kurbo_tiny_strokes_do_not_panic() {
        let one = vec![StrokePoint::new(0.0, 0.0, 0.5, 1.0)];
        assert_eq!(refine_with_kurbo(&one).len(), 1);
        let two = vec![
            StrokePoint::new(0.0, 0.0, 0.5, 1.0),
            StrokePoint::new(5.0, 5.0, 0.5, 1.0),
        ];
        assert_eq!(refine_with_kurbo(&two).len(), 2);
        let three = vec![
            StrokePoint::new(0.0, 0.0, 0.5, 1.0),
            StrokePoint::new(1.0, 0.0, 0.5, 1.0),
            StrokePoint::new(2.0, 0.0, 0.5, 1.0),
        ];
        assert_eq!(refine_with_kurbo(&three).len(), 3);
    }

    #[test]
    fn duplicate_and_out_of_order_timestamps_produce_finite_speed() {
        let mut buf = ActiveStrokeBuffer::new();
        buf.begin(RawInputSample {
            x: 0.0,
            y: 0.0,
            force: 0.5,
            timestamp_ns: 100_000_000,
            ..Default::default()
        });
        assert_eq!(buf.real_points[0].speed, 0.0);

        // Duplicate timestamp (dt == 0)
        buf.push_real(RawInputSample {
            x: 10.0,
            y: 0.0,
            force: 0.6,
            timestamp_ns: 100_000_000,
            ..Default::default()
        });
        assert!(buf.real_points[1].speed.is_finite());
        assert!(buf.real_points[1].speed > 0.0);

        // Out-of-order timestamp (earlier than previous)
        buf.push_real(RawInputSample {
            x: 20.0,
            y: 0.0,
            force: 0.7,
            timestamp_ns: 50_000_000,
            ..Default::default()
        });
        assert!(buf.real_points[2].speed.is_finite());
        assert!(buf.real_points[2].speed <= 4000.0);

        // Predicted point with duplicate timestamp
        buf.push_predicted(RawInputSample {
            x: 25.0,
            y: 0.0,
            force: 0.7,
            timestamp_ns: 50_000_000,
            ..Default::default()
        });
        assert!(buf.predicted_points[0].speed.is_finite());
        assert!(buf.predicted_points[0].speed <= 4000.0);
    }
}
