//! Analytical vector primitive generator for all 11 SampiFolio paper styles.
//!
//! Emits compact `GpuCubicSegment` line segments directly into the GPU Compute scene buffer
//! so paper rules are analytically anti-aliased at the exact current LOD zoom scale.

use sf_protocol::model::{PaperOptions, PaperStyle};

use crate::gpu_types::{GpuCubicSegment, STYLE_FLAG_PAPER_RULE};

pub const A4_LOGICAL_WIDTH: f32 = 1190.0;
pub const A4_LOGICAL_HEIGHT: f32 = 1684.0;

fn push_line(
    out: &mut Vec<GpuCubicSegment>,
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    half_width: f32,
    style_index: u32,
) {
    let dx = (x1 - x0) / 3.0;
    let dy = (y1 - y0) / 3.0;
    out.push(GpuCubicSegment {
        p0: [x0, y0],
        p1: [x0 + dx, y0 + dy],
        p2: [x1 - dx, y1 - dy],
        p3: [x1, y1],
        r0: half_width,
        r1: half_width,
        style_index,
        flags: STYLE_FLAG_PAPER_RULE,
    });
}

/// Generates analytical paper rule segments intersecting `[x0, y0, x1, y1]` in world space.
pub fn generate_paper_segments(
    style: PaperStyle,
    opts: PaperOptions,
    tile_bounds: [f32; 4],
    base_style_index: u32,
    max_segments: usize,
    out: &mut Vec<GpuCubicSegment>,
) {
    if style == PaperStyle::Blank || opts.opacity == 0 {
        return;
    }
    let [tx0, ty0, tx1, ty1] = tile_bounds;
    let base_step = 40.0 * opts.density.spacing_scale();
    let thin = 0.65;
    let thick = 1.25;
    let major_style = base_style_index + 1;

    let push_capped =
        |buf: &mut Vec<GpuCubicSegment>, a: [f32; 2], b: [f32; 2], hw: f32, st: u32| {
            if buf.len() < max_segments {
                push_line(buf, a[0], a[1], b[0], b[1], hw, st);
            }
        };

    match style {
        PaperStyle::Blank => {}
        PaperStyle::Lined => {
            let start = (ty0 / base_step).floor() as i32;
            let end = (ty1 / base_step).ceil() as i32;
            for i in start..=end {
                let y = i as f32 * base_step;
                push_capped(out, [tx0, y], [tx1, y], thin, base_style_index);
            }
        }
        PaperStyle::Grid => {
            let sx = (tx0 / base_step).floor() as i32;
            let ex = (tx1 / base_step).ceil() as i32;
            for i in sx..=ex {
                let x = i as f32 * base_step;
                push_capped(out, [x, ty0], [x, ty1], thin, base_style_index);
            }
            let sy = (ty0 / base_step).floor() as i32;
            let ey = (ty1 / base_step).ceil() as i32;
            for i in sy..=ey {
                let y = i as f32 * base_step;
                push_capped(out, [tx0, y], [tx1, y], thin, base_style_index);
            }
        }
        PaperStyle::Dot => {
            let sx = (tx0 / base_step).floor() as i32;
            let ex = (tx1 / base_step).ceil() as i32;
            let sy = (ty0 / base_step).floor() as i32;
            let ey = (ty1 / base_step).ceil() as i32;
            for iy in sy..=ey {
                let y = iy as f32 * base_step;
                for ix in sx..=ex {
                    let x = ix as f32 * base_step;
                    push_capped(out, [x, y], [x + 0.01, y], 1.5, base_style_index);
                }
            }
        }
        PaperStyle::Cornell => {
            let sy = (ty0 / base_step).floor() as i32;
            let ey = (ty1 / base_step).ceil() as i32;
            for i in sy..=ey {
                let y = i as f32 * base_step;
                push_capped(out, [tx0, y], [tx1, y], thin, base_style_index);
            }
            let cue_x = A4_LOGICAL_WIDTH * 0.28;
            if cue_x >= tx0 - 2.0 && cue_x <= tx1 + 2.0 {
                push_capped(out, [cue_x, ty0], [cue_x, ty1], thick, major_style);
            }
            let summary_y = A4_LOGICAL_HEIGHT * 0.80;
            if summary_y >= ty0 - 2.0 && summary_y <= ty1 + 2.0 {
                push_capped(out, [tx0, summary_y], [tx1, summary_y], thick, major_style);
            }
        }
        PaperStyle::Engineering => {
            let minor = base_step * 0.5;
            let sx = (tx0 / minor).floor() as i32;
            let ex = (tx1 / minor).ceil() as i32;
            for i in sx..=ex {
                let x = i as f32 * minor;
                let is_major = i.rem_euclid(5) == 0;
                push_capped(
                    out,
                    [x, ty0],
                    [x, ty1],
                    if is_major { thick } else { thin * 0.7 },
                    if is_major {
                        major_style
                    } else {
                        base_style_index
                    },
                );
            }
            let sy = (ty0 / minor).floor() as i32;
            let ey = (ty1 / minor).ceil() as i32;
            for i in sy..=ey {
                let y = i as f32 * minor;
                let is_major = i.rem_euclid(5) == 0;
                push_capped(
                    out,
                    [tx0, y],
                    [tx1, y],
                    if is_major { thick } else { thin * 0.7 },
                    if is_major {
                        major_style
                    } else {
                        base_style_index
                    },
                );
            }
        }
        PaperStyle::Trigonometric => {
            let cy = A4_LOGICAL_HEIGHT * 0.5;
            let cx = A4_LOGICAL_WIDTH * 0.5;
            let sx = (tx0 / base_step).floor() as i32;
            let ex = (tx1 / base_step).ceil() as i32;
            for i in sx..=ex {
                let x = i as f32 * base_step;
                push_capped(out, [x, ty0], [x, ty1], thin, base_style_index);
            }
            let sy = (ty0 / base_step).floor() as i32;
            let ey = (ty1 / base_step).ceil() as i32;
            for i in sy..=ey {
                let y = i as f32 * base_step;
                push_capped(out, [tx0, y], [tx1, y], thin, base_style_index);
            }
            if cy >= ty0 - 2.0 && cy <= ty1 + 2.0 {
                push_capped(out, [tx0, cy], [tx1, cy], thick * 1.3, major_style);
            }
            if cx >= tx0 - 2.0 && cx <= tx1 + 2.0 {
                push_capped(out, [cx, ty0], [cx, ty1], thick * 1.3, major_style);
            }
        }
        PaperStyle::Oblique => {
            let sy = (ty0 / base_step).floor() as i32;
            let ey = (ty1 / base_step).ceil() as i32;
            for i in sy..=ey {
                let y = i as f32 * base_step;
                push_capped(out, [tx0, y], [tx1, y], thin, base_style_index);
            }
            let span = (tx1 - tx0) + (ty1 - ty0);
            let k_start = ((tx0 + ty0) / base_step).floor() as i32 - 2;
            let k_end = ((tx1 + ty1) / base_step).ceil() as i32 + 2;
            for k in k_start..=k_end {
                let x0 = k as f32 * base_step - ty0;
                push_capped(
                    out,
                    [x0, ty0],
                    [x0 - span, ty0 + span],
                    thin * 0.85,
                    base_style_index,
                );
            }
        }
        PaperStyle::Polar => {
            let cx = A4_LOGICAL_WIDTH * 0.5;
            let cy = A4_LOGICAL_HEIGHT * 0.5;
            // Spokes every 30 degrees.
            for deg in (0..180).step_by(30) {
                let rad = (deg as f32).to_radians();
                let dx = rad.cos() * 1400.0;
                let dy = rad.sin() * 1400.0;
                push_capped(
                    out,
                    [cx - dx, cy - dy],
                    [cx + dx, cy + dy],
                    thin,
                    base_style_index,
                );
            }
            // Concentric octagonal/smooth polygon rings.
            let segs = 32;
            for ring in 1..=10 {
                let r = ring as f32 * base_step * 1.5;
                for s in 0..segs {
                    let a0 = (s as f32) * core::f32::consts::TAU / (segs as f32);
                    let a1 = ((s + 1) as f32) * core::f32::consts::TAU / (segs as f32);
                    push_capped(
                        out,
                        [cx + r * a0.cos(), cy + r * a0.sin()],
                        [cx + r * a1.cos(), cy + r * a1.sin()],
                        if ring % 2 == 0 { thick } else { thin },
                        base_style_index,
                    );
                }
            }
        }
        PaperStyle::NumberLines => {
            let row_step = base_step * 3.0;
            let sy = (ty0 / row_step).floor() as i32;
            let ey = (ty1 / row_step).ceil() as i32;
            for r in sy..=ey {
                let y = r as f32 * row_step;
                push_capped(out, [tx0, y], [tx1, y], thick, major_style);
                let sx = (tx0 / base_step).floor() as i32;
                let ex = (tx1 / base_step).ceil() as i32;
                for ix in sx..=ex {
                    let x = ix as f32 * base_step;
                    push_capped(out, [x, y - 8.0], [x, y + 8.0], thin, base_style_index);
                }
            }
        }
        PaperStyle::ThreeColumns => {
            let sy = (ty0 / base_step).floor() as i32;
            let ey = (ty1 / base_step).ceil() as i32;
            for i in sy..=ey {
                let y = i as f32 * base_step;
                push_capped(out, [tx0, y], [tx1, y], thin, base_style_index);
            }
            for frac in [0.10_f32, 0.55_f32] {
                let cx = A4_LOGICAL_WIDTH * frac;
                if cx >= tx0 - 2.0 && cx <= tx1 + 2.0 {
                    push_capped(out, [cx, ty0], [cx, ty1], thick, major_style);
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn all_eleven_paper_styles_generate_valid_segments() {
        let styles = [
            PaperStyle::Blank,
            PaperStyle::Lined,
            PaperStyle::Grid,
            PaperStyle::Dot,
            PaperStyle::Cornell,
            PaperStyle::Engineering,
            PaperStyle::Trigonometric,
            PaperStyle::Oblique,
            PaperStyle::Polar,
            PaperStyle::NumberLines,
            PaperStyle::ThreeColumns,
        ];
        let opts = PaperOptions::default();
        for st in styles {
            let mut out = Vec::new();
            generate_paper_segments(st, opts, [0.0, 0.0, 512.0, 512.0], 0, 2048, &mut out);
            if st == PaperStyle::Blank {
                assert!(out.is_empty());
            } else {
                assert!(!out.is_empty(), "style {st:?} produced no segments");
            }
        }
    }
}
