//! Nib width / opacity / calligraphy-tilt response kernel for Apple Pencil 2.

use sf_protocol::model::{EraserMode, PenNibStyle, PencilGrade, ToolType};

#[derive(Clone, Copy, Debug)]
pub struct BrushParams {
    pub tool: ToolType,
    pub nib_style: PenNibStyle,
    pub pencil_grade: PencilGrade,
    pub eraser_mode: EraserMode,
    pub color_argb: u32,
    pub base_width: f32,
    pub alpha: f32,
    pub dashed: bool,
    pub filled: bool,
    pub double_arrow: bool,
}

impl Default for BrushParams {
    fn default() -> Self {
        Self {
            tool: ToolType::Pen,
            nib_style: PenNibStyle::Fountain,
            pencil_grade: PencilGrade::Hb,
            eraser_mode: EraserMode::Stroke,
            color_argb: 0xFF0F172A,
            base_width: 3.2,
            alpha: 1.0,
            dashed: false,
            filled: false,
            double_arrow: false,
        }
    }
}

/// Computes half-width in world units from Apple Pencil force, altitude, and azimuth.
pub fn compute_half_width(
    brush: BrushParams,
    force: f32,
    altitude: f32,
    stroke_dir_x: f32,
    stroke_dir_y: f32,
    azimuth_x: f32,
    azimuth_y: f32,
) -> f32 {
    let p = if force.is_finite() {
        force.clamp(0.05, 1.0)
    } else {
        0.5
    };
    let pen_p = p.max(0.18);
    let base = brush.base_width * 0.5;
    match brush.tool {
        ToolType::Highlighter => base * 3.8,
        ToolType::Pencil => {
            let tilt_factor =
                (1.0 - (altitude / (core::f32::consts::FRAC_PI_2)).clamp(0.15, 1.0)) * 1.4;
            (base * brush.pencil_grade.width_scale() * (0.55 + 0.75 * p + tilt_factor)).max(0.5)
        }
        _ => match brush.nib_style {
            PenNibStyle::Ballpoint => (base * (0.85 + 0.30 * pen_p)).max(0.45),
            PenNibStyle::Fountain => (base * (0.52 + 0.96 * pen_p)).max(0.45),
            PenNibStyle::Calligraphy => {
                // Modulate width by angle between stroke direction and nib orientation.
                let nib_angle_dot = (stroke_dir_x * azimuth_x + stroke_dir_y * azimuth_y).abs();
                let angle_factor = 0.45 + 0.95 * (1.0 - nib_angle_dot);
                (base * (0.50 + 0.75 * pen_p) * angle_factor).max(0.45)
            }
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nan_and_inf_force_fall_back_safely() {
        let brush = BrushParams::default();
        let hw_nan = compute_half_width(brush, f32::NAN, 1.0, 1.0, 0.0, 1.0, 0.0);
        let hw_inf = compute_half_width(brush, f32::INFINITY, 1.0, 1.0, 0.0, 1.0, 0.0);
        let hw_mid = compute_half_width(brush, 0.5, 1.0, 1.0, 0.0, 1.0, 0.0);
        assert!(hw_nan.is_finite());
        assert_eq!(hw_nan, hw_mid);
        assert_eq!(hw_inf, hw_mid);
    }
}
