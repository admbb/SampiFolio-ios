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
    /// Resolve tilt, direction and azimuth while the original samples are still available.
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
