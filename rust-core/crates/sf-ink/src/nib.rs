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

/// Unified C-ABI ink feel parameters exposed for real-time tuning on Ballpoint & Fountain nibs.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SFInkFeelConfig {
    // 1. One-Euro coordinate filter
    pub one_euro_min_cutoff: f32,
    pub one_euro_beta: f32,
    pub one_euro_d_cutoff: f32,
    // 2. Pressure response curve
    pub pressure_gamma: f32,
    pub pressure_base: f32,
    pub pressure_range: f32,
    // 3. Velocity thinning
    pub vel_thin_start_speed: f32,
    pub vel_thin_max_speed: f32,
    pub vel_thin_ratio: f32,
    // 4. Start / end taper
    pub taper_in_scale: f32,
    pub taper_out_scale: f32,
    pub taper_in_min_ratio: f32,
    pub taper_out_min_ratio: f32,
    // 5. Adaptive predicted-touch pruning (read by Swift CanvasMetalView)
    pub pred_min_speed_pt_s: f32,
    pub pred_sharp_turn_cos_threshold: f32,
    pub pred_max_count: u32,
}

const _: () = assert!(core::mem::size_of::<SFInkFeelConfig>() == 64);

pub const BALLPOINT_DEFAULT_FEEL: SFInkFeelConfig = SFInkFeelConfig {
    one_euro_min_cutoff: 18.0,
    one_euro_beta: 0.35,
    one_euro_d_cutoff: 1.5,
    pressure_gamma: 0.75,
    pressure_base: 0.90,
    pressure_range: 0.20,
    vel_thin_start_speed: 140.0,
    vel_thin_max_speed: 1200.0,
    vel_thin_ratio: 0.14,
    taper_in_scale: 2.2,
    taper_out_scale: 3.0,
    taper_in_min_ratio: 0.72,
    taper_out_min_ratio: 0.58,
    pred_min_speed_pt_s: 180.0,
    pred_sharp_turn_cos_threshold: 0.82,
    pred_max_count: 2,
};

pub const FOUNTAIN_DEFAULT_FEEL: SFInkFeelConfig = SFInkFeelConfig {
    one_euro_min_cutoff: 18.0,
    one_euro_beta: 0.35,
    one_euro_d_cutoff: 1.5,
    pressure_gamma: 0.75,
    pressure_base: 0.58,
    pressure_range: 0.78,
    vel_thin_start_speed: 120.0,
    vel_thin_max_speed: 1220.0,
    vel_thin_ratio: 0.30,
    taper_in_scale: 2.2,
    taper_out_scale: 3.0,
    taper_in_min_ratio: 0.72,
    taper_out_min_ratio: 0.58,
    pred_min_speed_pt_s: 180.0,
    pred_sharp_turn_cos_threshold: 0.82,
    pred_max_count: 2,
};

impl SFInkFeelConfig {
    pub fn default_for_nib(nib: PenNibStyle) -> Self {
        match nib {
            PenNibStyle::Ballpoint => BALLPOINT_DEFAULT_FEEL,
            _ => FOUNTAIN_DEFAULT_FEEL,
        }
    }

    pub fn sanitized(self) -> Self {
        let clamp_f = |v: f32, lo: f32, hi: f32, fallback: f32| -> f32 {
            if v.is_finite() {
                v.clamp(lo, hi)
            } else {
                fallback
            }
        };
        let d = FOUNTAIN_DEFAULT_FEEL;
        let vel_start = clamp_f(
            self.vel_thin_start_speed,
            0.0,
            2000.0,
            d.vel_thin_start_speed,
        );
        let vel_max = clamp_f(
            self.vel_thin_max_speed,
            vel_start + 1.0,
            4000.0,
            d.vel_thin_max_speed.max(vel_start + 1.0),
        );
        Self {
            one_euro_min_cutoff: clamp_f(
                self.one_euro_min_cutoff,
                0.5,
                60.0,
                d.one_euro_min_cutoff,
            ),
            one_euro_beta: clamp_f(self.one_euro_beta, 0.0, 2.0, d.one_euro_beta),
            one_euro_d_cutoff: clamp_f(self.one_euro_d_cutoff, 0.1, 20.0, d.one_euro_d_cutoff),
            pressure_gamma: clamp_f(self.pressure_gamma, 0.3, 2.5, d.pressure_gamma),
            pressure_base: clamp_f(self.pressure_base, 0.1, 2.0, d.pressure_base),
            pressure_range: clamp_f(self.pressure_range, 0.0, 2.5, d.pressure_range),
            vel_thin_start_speed: vel_start,
            vel_thin_max_speed: vel_max,
            vel_thin_ratio: clamp_f(self.vel_thin_ratio, 0.0, 0.6, d.vel_thin_ratio),
            taper_in_scale: clamp_f(self.taper_in_scale, 0.0, 8.0, d.taper_in_scale),
            taper_out_scale: clamp_f(self.taper_out_scale, 0.0, 10.0, d.taper_out_scale),
            taper_in_min_ratio: clamp_f(self.taper_in_min_ratio, 0.2, 1.0, d.taper_in_min_ratio),
            taper_out_min_ratio: clamp_f(self.taper_out_min_ratio, 0.2, 1.0, d.taper_out_min_ratio),
            pred_min_speed_pt_s: clamp_f(
                self.pred_min_speed_pt_s,
                0.0,
                1200.0,
                d.pred_min_speed_pt_s,
            ),
            pred_sharp_turn_cos_threshold: clamp_f(
                self.pred_sharp_turn_cos_threshold,
                -1.0,
                1.0,
                d.pred_sharp_turn_cos_threshold,
            ),
            pred_max_count: self.pred_max_count.min(3),
        }
    }
}

impl Default for SFInkFeelConfig {
    fn default() -> Self {
        FOUNTAIN_DEFAULT_FEEL
    }
}

/// Computes half-width in world units from Apple Pencil force, altitude, azimuth, speed, and feel config.
#[allow(clippy::too_many_arguments)]
pub fn compute_half_width_with_dynamics(
    brush: BrushParams,
    feel: SFInkFeelConfig,
    force: f32,
    altitude: f32,
    stroke_dir_x: f32,
    stroke_dir_y: f32,
    azimuth_x: f32,
    azimuth_y: f32,
    speed: f32,
) -> f32 {
    let feel = feel.sanitized();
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
    let shaped_p = pen_p.powf(feel.pressure_gamma);
    let span = (feel.vel_thin_max_speed - feel.vel_thin_start_speed).max(1.0);
    let v_norm = ((clean_speed - feel.vel_thin_start_speed) / span).clamp(0.0, 1.0);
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
            PenNibStyle::Ballpoint | PenNibStyle::Fountain => {
                let vel_factor = 1.0 - feel.vel_thin_ratio * v_ease;
                (base * (feel.pressure_base + feel.pressure_range * shaped_p) * vel_factor)
                    .max(0.45)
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
        SFInkFeelConfig::default_for_nib(brush.nib_style),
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
#[allow(clippy::too_many_arguments)]
pub fn apply_endpoint_taper(
    half_width: f32,
    arc_from_start: f32,
    arc_to_end: f32,
    base_r: f32,
    brush: BrushParams,
    feel: SFInkFeelConfig,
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
    let feel = feel.sanitized();
    let mut factor = 1.0_f32;
    let taper_in = (base_r * feel.taper_in_scale).clamp(0.0, 24.0);
    if taper_in > 1e-3 && arc_from_start < taper_in {
        let u = (arc_from_start / taper_in).clamp(0.0, 1.0);
        let ease = u * u * (3.0 - 2.0 * u);
        factor *= feel.taper_in_min_ratio + (1.0 - feel.taper_in_min_ratio) * ease;
    }
    let taper_out = (base_r * feel.taper_out_scale).clamp(0.0, 32.0);
    if is_finished && taper_out > 1e-3 && arc_to_end < taper_out {
        let clean_speed = if speed.is_finite() {
            speed.max(0.0)
        } else {
            0.0
        };
        let speed_t = (clean_speed / 900.0).clamp(0.0, 1.0);
        let min_end = (feel.taper_out_min_ratio - 0.10 * speed_t).max(0.2);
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
        let f_slow = compute_half_width_with_dynamics(
            fountain,
            FOUNTAIN_DEFAULT_FEEL,
            0.6,
            1.0,
            1.0,
            0.0,
            1.0,
            0.0,
            50.0,
        );
        let f_fast = compute_half_width_with_dynamics(
            fountain,
            FOUNTAIN_DEFAULT_FEEL,
            0.6,
            1.0,
            1.0,
            0.0,
            1.0,
            0.0,
            1200.0,
        );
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
        let b_slow = compute_half_width_with_dynamics(
            ballpoint,
            BALLPOINT_DEFAULT_FEEL,
            0.6,
            1.0,
            1.0,
            0.0,
            1.0,
            0.0,
            50.0,
        );
        let b_fast = compute_half_width_with_dynamics(
            ballpoint,
            BALLPOINT_DEFAULT_FEEL,
            0.6,
            1.0,
            1.0,
            0.0,
            1.0,
            0.0,
            1200.0,
        );
        assert!(
            b_fast < b_slow,
            "ballpoint fast ({b_fast}) must be thinner than slow ({b_slow})"
        );

        let highlighter = BrushParams {
            tool: ToolType::Highlighter,
            base_width: 10.0,
            ..Default::default()
        };
        let h_slow = compute_half_width_with_dynamics(
            highlighter,
            FOUNTAIN_DEFAULT_FEEL,
            0.2,
            1.0,
            1.0,
            0.0,
            1.0,
            0.0,
            50.0,
        );
        let h_fast = compute_half_width_with_dynamics(
            highlighter,
            FOUNTAIN_DEFAULT_FEEL,
            0.9,
            1.0,
            1.0,
            0.0,
            1.0,
            0.0,
            1200.0,
        );
        assert_eq!(h_slow, h_fast);
        assert_eq!(h_slow, 19.0);

        let f_nan_speed = compute_half_width_with_dynamics(
            fountain,
            FOUNTAIN_DEFAULT_FEEL,
            0.6,
            1.0,
            1.0,
            0.0,
            1.0,
            0.0,
            f32::NAN,
        );
        assert!(f_nan_speed.is_finite());
        assert_eq!(f_nan_speed, f_slow);

        let start_t = apply_endpoint_taper(
            2.0,
            0.0,
            50.0,
            2.0,
            fountain,
            FOUNTAIN_DEFAULT_FEEL,
            true,
            0.0,
        );
        let mid_t = apply_endpoint_taper(
            2.0,
            30.0,
            30.0,
            2.0,
            fountain,
            FOUNTAIN_DEFAULT_FEEL,
            true,
            0.0,
        );
        let end_t_slow = apply_endpoint_taper(
            2.0,
            50.0,
            0.0,
            2.0,
            fountain,
            FOUNTAIN_DEFAULT_FEEL,
            true,
            0.0,
        );
        let end_t_fast = apply_endpoint_taper(
            2.0,
            50.0,
            0.0,
            2.0,
            fountain,
            FOUNTAIN_DEFAULT_FEEL,
            true,
            1000.0,
        );
        assert!(start_t < mid_t);
        assert!(end_t_slow < mid_t);
        assert!(end_t_fast < end_t_slow);
    }
}
