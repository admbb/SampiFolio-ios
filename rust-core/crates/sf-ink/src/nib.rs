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

/// Computes half-width in world units from Apple Pencil force, altitude, azimuth, and speed.
#[allow(clippy::too_many_arguments)]
pub fn compute_half_width_with_dynamics(
    brush: BrushParams,
    force: f32,
    altitude: f32,
    stroke_dir_x: f32,
    stroke_dir_y: f32,
    azimuth_x: f32,
    azimuth_y: f32,
    speed: f32,
) -> f32 {
    let p = if force.is_finite() {
        force.clamp(0.05, 1.0)
    } else {
        0.5
    };
    let clean_speed = if speed.is_finite() {
        speed.max(0.0)
    } else {
        0.0
    };
    let pen_p = p.max(0.18);
    let shaped_p = pen_p.powf(0.75);
    let v_norm = ((clean_speed - 120.0) / 1100.0).clamp(0.0, 1.0);
    let v_ease = v_norm * v_norm * (3.0 - 2.0 * v_norm);
    let base = brush.base_width * 0.5;
    match brush.tool {
        ToolType::Highlighter => base * 3.8,
        ToolType::Pencil => {
            let tilt_factor =
                (1.0 - (altitude / (core::f32::consts::FRAC_PI_2)).clamp(0.15, 1.0)) * 1.4;
            let vel_factor = 1.0 - 0.10 * v_ease;
            (base * brush.pencil_grade.width_scale() * (0.55 + 0.75 * p + tilt_factor) * vel_factor)
                .max(0.5)
        }
        _ => match brush.nib_style {
            PenNibStyle::Ballpoint => {
                let vel_factor = 1.0 - 0.14 * v_ease;
                (base * (0.90 + 0.20 * shaped_p) * vel_factor).max(0.45)
            }
            PenNibStyle::Fountain => {
                let vel_factor = 1.0 - 0.30 * v_ease;
                (base * (0.58 + 0.78 * shaped_p) * vel_factor).max(0.45)
            }
            PenNibStyle::Calligraphy => {
                // Modulate width by angle between stroke direction and nib orientation.
                let nib_angle_dot = (stroke_dir_x * azimuth_x + stroke_dir_y * azimuth_y).abs();
                let angle_factor = 0.45 + 0.95 * (1.0 - nib_angle_dot);
                (base * (0.50 + 0.75 * pen_p) * angle_factor).max(0.45)
            }
        },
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
    compute_half_width_with_dynamics(
        brush,
        force,
        altitude,
        stroke_dir_x,
        stroke_dir_y,
        azimuth_x,
        azimuth_y,
        0.0,
    )
}

/// Applies natural Notability-style start/end taper for Ballpoint & Fountain strokes.
/// Shared between `finalize_with_brush` and `write_live_stroke_ribbon` to minimize pen-up jumps.
pub fn apply_endpoint_taper(
    half_width: f32,
    arc_from_start: f32,
    arc_to_end: f32,
    base_r: f32,
    brush: BrushParams,
    is_finished: bool,
    speed: f32,
) -> f32 {
    if matches!(brush.tool, ToolType::Highlighter | ToolType::Pencil)
        || !matches!(
            brush.nib_style,
            PenNibStyle::Ballpoint | PenNibStyle::Fountain
        )
    {
        return half_width;
    }
    let mut factor = 1.0_f32;
    let taper_in = (base_r * 2.2).clamp(2.0, 12.0);
    if arc_from_start < taper_in {
        let u = (arc_from_start / taper_in).clamp(0.0, 1.0);
        let ease = u * u * (3.0 - 2.0 * u);
        factor *= 0.72 + 0.28 * ease;
    }
    let taper_out = (base_r * 3.0).clamp(3.0, 18.0);
    if is_finished && arc_to_end < taper_out {
        let clean_speed = if speed.is_finite() {
            speed.max(0.0)
        } else {
            0.0
        };
        let speed_t = (clean_speed / 900.0).clamp(0.0, 1.0);
        let min_end = 0.58 - 0.10 * speed_t;
        let u = (arc_to_end / taper_out).clamp(0.0, 1.0);
        let ease = u * u * (3.0 - 2.0 * u);
        factor *= min_end + (1.0 - min_end) * ease;
    }
    (half_width * factor).max(0.45)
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

    #[test]
    fn velocity_thinning_is_monotonic_for_pens_and_invariant_for_highlighter() {
        let fountain = BrushParams {
            tool: ToolType::Pen,
            nib_style: PenNibStyle::Fountain,
            base_width: 4.0,
            ..Default::default()
        };
        let f_slow = compute_half_width_with_dynamics(fountain, 0.6, 1.0, 1.0, 0.0, 1.0, 0.0, 50.0);
        let f_fast =
            compute_half_width_with_dynamics(fountain, 0.6, 1.0, 1.0, 0.0, 1.0, 0.0, 1200.0);
        assert!(
            f_fast < f_slow,
            "fountain fast ({f_fast}) must be thinner than slow ({f_slow})"
        );

        let ballpoint = BrushParams {
            tool: ToolType::Pen,
            nib_style: PenNibStyle::Ballpoint,
            base_width: 4.0,
            ..Default::default()
        };
        let b_slow =
            compute_half_width_with_dynamics(ballpoint, 0.6, 1.0, 1.0, 0.0, 1.0, 0.0, 50.0);
        let b_fast =
            compute_half_width_with_dynamics(ballpoint, 0.6, 1.0, 1.0, 0.0, 1.0, 0.0, 1200.0);
        assert!(
            b_fast < b_slow,
            "ballpoint fast ({b_fast}) must be thinner than slow ({b_slow})"
        );

        let highlighter = BrushParams {
            tool: ToolType::Highlighter,
            base_width: 10.0,
            ..Default::default()
        };
        let h_slow =
            compute_half_width_with_dynamics(highlighter, 0.2, 1.0, 1.0, 0.0, 1.0, 0.0, 50.0);
        let h_fast =
            compute_half_width_with_dynamics(highlighter, 0.9, 1.0, 1.0, 0.0, 1.0, 0.0, 1200.0);
        assert_eq!(h_slow, h_fast);
        assert_eq!(h_slow, 19.0);

        let f_nan_speed =
            compute_half_width_with_dynamics(fountain, 0.6, 1.0, 1.0, 0.0, 1.0, 0.0, f32::NAN);
        assert!(f_nan_speed.is_finite());
        assert_eq!(f_nan_speed, f_slow);

        let start_t = apply_endpoint_taper(2.0, 0.0, 50.0, 2.0, fountain, true, 0.0);
        let mid_t = apply_endpoint_taper(2.0, 30.0, 30.0, 2.0, fountain, true, 0.0);
        let end_t_slow = apply_endpoint_taper(2.0, 50.0, 0.0, 2.0, fountain, true, 0.0);
        let end_t_fast = apply_endpoint_taper(2.0, 50.0, 0.0, 2.0, fountain, true, 1000.0);
        assert!(start_t < mid_t);
        assert!(end_t_slow < mid_t);
        assert!(end_t_fast < end_t_slow);
    }
}
