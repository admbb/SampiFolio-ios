//! Active stroke builder managing real samples, O(1) predicted tail replacement,
//! and asynchronous Apple Pencil `estimationUpdateIndex` retroactive property patching.

use sf_protocol::model::StrokePoint;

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
        if let Some(last) = self.real_points.last() {
            let dx = s.x - last.x;
            let dy = s.y - last.y;
            if dx * dx + dy * dy < 0.25 {
                return;
            }
        }
        self.real_points.push(ActivePoint::from_sample(s));
    }

    /// Appends a predicted lookahead sample (never persisted to WAL or tile pool).
    pub fn push_predicted(&mut self, s: RawInputSample) {
        self.predicted_points.push(ActivePoint::from_sample(s));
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
    /// Resolve tilt, direction and azimuth while the original samples are still available,
    /// then apply distance-clamped width smoothing and Centripetal Catmull-Rom subdivision.
    pub fn finalize_with_brush(&mut self, brush: crate::nib::BrushParams) -> Vec<StrokePoint> {
        let samples = &self.real_points;
        let mut points = Vec::with_capacity(samples.len());
        for (i, sample) in samples.iter().enumerate() {
            let prev = samples[i.saturating_sub(1)];
            let next = samples[(i + 1).min(samples.len() - 1)];
            let (dx, dy) = (next.x - prev.x, next.y - prev.y);
            let len = dx.hypot(dy);
            let (tx, ty) = if len > 1e-4 {
                (dx / len, dy / len)
            } else {
                (1.0, 0.0)
            };
            let mut point = sample.to_stroke_point();
            point.half_width = crate::nib::compute_half_width(
                brush,
                sample.force,
                sample.altitude,
                tx,
                ty,
                sample.azimuth_x,
                sample.azimuth_y,
            );
            points.push(point);
        }
        let base_r = (brush.base_width * 0.5).max(0.4);
        smooth_widths_distance_clamped(&mut points, base_r);
        let refined = if points.len() >= 3 {
            subdivide_catmull_rom(&points)
        } else {
            points
        };
        self.clear();
        refined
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

#[cfg(test)]
mod tests {
    use super::*;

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
}
