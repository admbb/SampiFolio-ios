//! Vello-style GPU Compute scene encoder writing cubic Bézier stroke ribbons,
//! style records, and 11-style paper rules directly into unified-memory buffers.

use sf_protocol::model::{
    argb_to_rgba_f32, InkStroke, PaperOptions, PaperStyle, PaperTheme, ToolType,
};

use crate::gpu_types::{
    GpuCubicSegment, GpuStyleRecord, STYLE_FLAG_DASHED, STYLE_FLAG_FILL_OVAL, STYLE_FLAG_FILL_RECT,
    STYLE_FLAG_FILL_TRIANGLE, STYLE_FLAG_HIGHLIGHTER, STYLE_FLAG_PENCIL_GRAIN,
    STYLE_FLAG_ROUND_CAP,
};

/// Singularity-free Centripetal Catmull-Rom (alpha = 0.5) to cubic Bézier segment conversion.
/// Shared verbatim between `sf-scene` GPU bake encoding and `sf-ink` live stroke rendering so
/// wet ink and baked tiles are mathematically identical.
#[inline]
pub fn catmull_rom_segment_to_cubic(
    p0: [f32; 2],
    p1: [f32; 2],
    p2: [f32; 2],
    p3: [f32; 2],
) -> ([f32; 2], [f32; 2], [f32; 2], [f32; 2]) {
    let d1 = (p1[0] - p0[0]).hypot(p1[1] - p0[1]).sqrt();
    let d2 = (p2[0] - p1[0]).hypot(p2[1] - p1[1]).sqrt();
    let d3 = (p3[0] - p2[0]).hypot(p3[1] - p2[1]).sqrt();
    if d2 < 1e-4 {
        return (p1, p1, p2, p2);
    }
    let c1 = if d1 < 1e-4 {
        [p1[0] + (p2[0] - p1[0]) / 3.0, p1[1] + (p2[1] - p1[1]) / 3.0]
    } else {
        let d1_sq = d1 * d1;
        let d2_sq = d2 * d2;
        let denom = 3.0 * d1 * (d1 + d2);
        [
            p1[0] + (d2_sq * (p1[0] - p0[0]) + d1_sq * (p2[0] - p1[0])) / denom,
            p1[1] + (d2_sq * (p1[1] - p0[1]) + d1_sq * (p2[1] - p1[1])) / denom,
        ]
    };
    let c2 = if d3 < 1e-4 {
        [p2[0] - (p2[0] - p1[0]) / 3.0, p2[1] - (p2[1] - p1[1]) / 3.0]
    } else {
        let d2_sq = d2 * d2;
        let d3_sq = d3 * d3;
        let denom = 3.0 * d3 * (d2 + d3);
        [
            p2[0] - (d3_sq * (p2[0] - p1[0]) + d2_sq * (p3[0] - p2[0])) / denom,
            p2[1] - (d3_sq * (p2[1] - p1[1]) + d2_sq * (p3[1] - p2[1])) / denom,
        ]
    };
    (p1, c1, c2, p2)
}

/// Evaluates a cubic Bézier curve at parameter `t` in `[0, 1]`.
#[inline]
pub fn eval_cubic(c: ([f32; 2], [f32; 2], [f32; 2], [f32; 2]), t: f32) -> [f32; 2] {
    let mt = 1.0 - t;
    let w0 = mt * mt * mt;
    let w1 = 3.0 * mt * mt * t;
    let w2 = 3.0 * mt * t * t;
    let w3 = t * t * t;
    [
        w0 * c.0[0] + w1 * c.1[0] + w2 * c.2[0] + w3 * c.3[0],
        w0 * c.0[1] + w1 * c.1[1] + w2 * c.2[1] + w3 * c.3[1],
    ]
}

pub struct EncodedScene {
    pub cubics: Vec<GpuCubicSegment>,
    pub styles: Vec<GpuStyleRecord>,
    pub truncated_cubics: usize,
}

#[inline]
fn stroke_point_radius(stroke: &InkStroke, p: sf_protocol::model::StrokePoint) -> f32 {
    if p.half_width > 0.0 && p.half_width.is_finite() {
        return p.half_width;
    }
    if stroke.tool == ToolType::Highlighter {
        (stroke.width * 1.9).max(0.35)
    } else {
        let pressure = if p.pressure.is_finite() {
            p.pressure.clamp(0.05, 1.0)
        } else {
            0.5
        };
        (stroke.width * 0.5 * (0.35 + 1.05 * pressure)).max(0.35)
    }
}

#[inline]
fn lerp2(a: [f32; 2], b: [f32; 2], t: f32) -> [f32; 2] {
    [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]
}

#[inline]
fn split_cubic_at(
    p0: [f32; 2],
    p1: [f32; 2],
    p2: [f32; 2],
    p3: [f32; 2],
    t: f32,
) -> ([[f32; 2]; 4], [[f32; 2]; 4]) {
    let p01 = lerp2(p0, p1, t);
    let p12 = lerp2(p1, p2, t);
    let p23 = lerp2(p2, p3, t);
    let p012 = lerp2(p01, p12, t);
    let p123 = lerp2(p12, p23, t);
    let p0123 = lerp2(p012, p123, t);
    ([p0, p01, p012, p0123], [p0123, p123, p23, p3])
}

#[inline]
fn sub_cubic(
    p0: [f32; 2],
    p1: [f32; 2],
    p2: [f32; 2],
    p3: [f32; 2],
    t0: f32,
    t1: f32,
) -> [[f32; 2]; 4] {
    let t1_c = t1.clamp(f32::MIN_POSITIVE, 1.0);
    let (left, _) = split_cubic_at(p0, p1, p2, p3, t1_c);
    let u0 = (t0 / t1_c).clamp(0.0, 1.0);
    let (_, mid) = split_cubic_at(left[0], left[1], left[2], left[3], u0);
    mid
}

#[allow(clippy::too_many_arguments)]
fn emit_dashed_cubic(
    p0: [f32; 2],
    p1: [f32; 2],
    p2: [f32; 2],
    p3: [f32; 2],
    r0: f32,
    r1: f32,
    dash: f32,
    gap: f32,
    distance: &mut f32,
    style_index: u32,
    flags: u32,
    max_cubics: usize,
    cubics: &mut Vec<GpuCubicSegment>,
    truncated_cubics: &mut usize,
) {
    const SAMPLES: usize = 8;
    let mut arc = [0.0_f32; SAMPLES + 1];
    let mut prev = p0;
    let mut running = 0.0_f32;
    for (k, slot) in arc.iter_mut().enumerate().skip(1) {
        let t = (k as f32) / (SAMPLES as f32);
        let curr = eval_cubic((p0, p1, p2, p3), t);
        running += (curr[0] - prev[0]).hypot(curr[1] - prev[1]);
        *slot = running;
        prev = curr;
    }
    let total_len = arc[SAMPLES];
    if !total_len.is_finite() || total_len <= 1e-6 {
        return;
    }
    let t_for_dist = |s: f32| -> f32 {
        let target = s.clamp(0.0, total_len);
        for k in 1..=SAMPLES {
            if target <= arc[k] {
                let seg = arc[k] - arc[k - 1];
                let frac = if seg > 1e-6 {
                    (target - arc[k - 1]) / seg
                } else {
                    0.0
                };
                return ((k - 1) as f32 + frac) / (SAMPLES as f32);
            }
        }
        1.0
    };

    let mut x = 0.0_f32;
    let mut iterations = 0usize;
    while x < total_len {
        iterations += 1;
        if iterations > max_cubics.saturating_mul(2).saturating_add(4) {
            *truncated_cubics += 1;
            break;
        }
        let phase = distance.rem_euclid(dash + gap);
        let draw = phase < dash;
        let remaining = if draw {
            dash - phase
        } else {
            dash + gap - phase
        };
        let step = remaining.max(1e-4).min(total_len - x);
        if draw {
            if cubics.len() >= max_cubics {
                *truncated_cubics += 1;
                break;
            }
            let t0 = t_for_dist(x);
            let t1 = t_for_dist(x + step);
            if t1 > t0 {
                let sub = sub_cubic(p0, p1, p2, p3, t0, t1);
                cubics.push(GpuCubicSegment {
                    p0: sub[0],
                    p1: sub[1],
                    p2: sub[2],
                    p3: sub[3],
                    r0: r0 + (r1 - r0) * t0,
                    r1: r0 + (r1 - r0) * t1,
                    style_index,
                    flags,
                });
            }
        }
        let next = x + step;
        if next <= x {
            *truncated_cubics += 1;
            break;
        }
        x = next;
        *distance += step;
    }
}

/// Encodes intersecting strokes for a single 512×512 static-ink tile bake pass.
/// Paper rules are rendered analytically at 0ms in `Compositor.metal` (`paper_backdrop_fs`).
pub fn encode_tile_scene(
    _paper_style: PaperStyle,
    paper_opts: PaperOptions,
    theme: PaperTheme,
    _tile_bounds: [f32; 4],
    strokes: &[&InkStroke],
    max_cubics: usize,
) -> EncodedScene {
    let mut cubics = Vec::with_capacity(256);
    let mut styles = Vec::with_capacity(strokes.len() + 2);
    let mut truncated_cubics = 0usize;

    let (_, _, rule_argb, _) = theme.colors_argb();
    let mut rule_rgba = argb_to_rgba_f32(rule_argb);
    rule_rgba[3] *= paper_opts.line_alpha();
    let mut major_rgba = rule_rgba;
    major_rgba[3] = (major_rgba[3] * 1.45).min(1.0);

    styles.push(GpuStyleRecord {
        color: rule_rgba,
        dash_len: 0.0,
        dash_gap: 0.0,
        opacity: rule_rgba[3],
        flags: STYLE_FLAG_ROUND_CAP,
    });
    styles.push(GpuStyleRecord {
        color: major_rgba,
        dash_len: 0.0,
        dash_gap: 0.0,
        opacity: major_rgba[3],
        flags: STYLE_FLAG_ROUND_CAP,
    });

    for stroke in strokes {
        if stroke.is_deleted || stroke.points.is_empty() {
            continue;
        }
        let style_index = styles.len() as u32;
        let mut color = argb_to_rgba_f32(stroke.color_argb);
        let alpha = (stroke.alpha as f32) / 255.0;
        color[3] *= alpha;
        let mut flags = STYLE_FLAG_ROUND_CAP;
        match stroke.tool {
            ToolType::Pencil => flags |= STYLE_FLAG_PENCIL_GRAIN,
            ToolType::Highlighter => flags |= STYLE_FLAG_HIGHLIGHTER,
            _ => {}
        }
        let geometry = matches!(
            stroke.tool,
            ToolType::Line
                | ToolType::Arrow
                | ToolType::Rect
                | ToolType::Oval
                | ToolType::Triangle
                | ToolType::Axes
        );
        if stroke.dashed && !geometry {
            flags |= STYLE_FLAG_DASHED;
        }
        styles.push(GpuStyleRecord {
            color,
            dash_len: if stroke.dashed {
                stroke.width * 3.0
            } else {
                0.0
            },
            dash_gap: if stroke.dashed {
                stroke.width * 2.0
            } else {
                0.0
            },
            opacity: color[3],
            flags,
        });

        let pts = &stroke.points;
        if pts.len() == 1 {
            let p = pts[0];
            let r = if p.half_width > 0.0 {
                p.half_width
            } else if stroke.tool == ToolType::Highlighter {
                (stroke.width * 1.9).max(0.5)
            } else {
                (stroke.width * 0.5 * (0.4 + 0.9 * p.pressure)).max(0.5)
            };
            if cubics.len() < max_cubics {
                cubics.push(GpuCubicSegment {
                    p0: [p.x, p.y],
                    p1: [p.x + 0.01, p.y],
                    p2: [p.x + 0.02, p.y],
                    p3: [p.x + 0.03, p.y],
                    r0: r,
                    r1: r,
                    style_index,
                    flags,
                });
            } else {
                truncated_cubics += 1;
            }
            continue;
        }

        // GPU-only primitive holds the shape bounds without changing persisted strokes.
        let fill_flag = if stroke.filled {
            match stroke.tool {
                ToolType::Rect => STYLE_FLAG_FILL_RECT,
                ToolType::Oval => STYLE_FLAG_FILL_OVAL,
                ToolType::Triangle => STYLE_FLAG_FILL_TRIANGLE,
                _ => 0,
            }
        } else {
            0
        };
        if fill_flag != 0 {
            let mut min = [f32::INFINITY; 2];
            let mut max = [f32::NEG_INFINITY; 2];
            for point in pts {
                min[0] = min[0].min(point.x);
                min[1] = min[1].min(point.y);
                max[0] = max[0].max(point.x);
                max[1] = max[1].max(point.y);
            }
            if min[0].is_finite() && min[1].is_finite() && max[0] > min[0] && max[1] > min[1] {
                if cubics.len() < max_cubics {
                    cubics.push(GpuCubicSegment {
                        p0: min,
                        p1: min,
                        p2: max,
                        p3: max,
                        r0: 0.001,
                        r1: 0.001,
                        style_index,
                        flags: flags | fill_flag,
                    });
                } else {
                    truncated_cubics += 1;
                }
            }
        }

        // Geometry consists of explicit straight edges; never smooth its corners.
        // Split dashes in world space from the start of the full path, so each tile
        // receives the same phase without changing the GPU ABI.
        if geometry {
            let dash = (stroke.width * 3.0).max(0.1);
            let gap = (stroke.width * 2.0).max(0.1);
            let mut distance = 0.0f32;
            for pair in pts.windows(2) {
                let a = pair[0];
                let b = pair[1];
                let length = (b.x - a.x).hypot(b.y - a.y);
                if length <= 1e-6 {
                    continue;
                }
                if !length.is_finite() {
                    continue;
                }
                let mut x = 0.0f32;
                let mut iterations = 0usize;
                while x < length {
                    iterations += 1;
                    if iterations > max_cubics.saturating_mul(2).saturating_add(4) {
                        truncated_cubics += 1;
                        break;
                    }
                    let phase = distance.rem_euclid(dash + gap);
                    let draw = !stroke.dashed || phase < dash;
                    let remaining = if !stroke.dashed {
                        length - x
                    } else if draw {
                        dash - phase
                    } else {
                        dash + gap - phase
                    };
                    let step = remaining.max(1e-4).min(length - x);
                    if draw {
                        if cubics.len() >= max_cubics {
                            // Count only missing drawable edges. A trailing zero-length
                            // edge or an interval entirely in a dash gap needs no retry.
                            truncated_cubics += 1;
                            break;
                        }
                        let t0 = x / length;
                        let t1 = (x + step) / length;
                        let point = |t: f32| [a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t];
                        let p0 = point(t0);
                        let p3 = point(t1);
                        let p1 = point(t0 + (t1 - t0) / 3.0);
                        let p2 = point(t0 + 2.0 * (t1 - t0) / 3.0);
                        let radius = (stroke.width * 0.5).max(0.35);
                        cubics.push(GpuCubicSegment {
                            p0,
                            p1,
                            p2,
                            p3,
                            r0: radius,
                            r1: radius,
                            style_index,
                            flags,
                        });
                    }
                    let next = x + step;
                    if next <= x {
                        truncated_cubics += 1;
                        break;
                    }
                    x = next;
                    distance += step;
                }
            }
            continue;
        }

        if stroke.dashed && !geometry {
            // Split freehand dashed strokes into explicit world-space cubic subpaths
            // because `FineRasterAA.metal` renders baked cubics directly without a dash flag.
            let dash = (stroke.width * 3.0).max(0.1);
            let gap = (stroke.width * 2.0).max(0.1);
            let mut distance = 0.0f32;
            for i in 0..(pts.len() - 1) {
                if cubics.len() >= max_cubics {
                    truncated_cubics += (pts.len() - 1) - i;
                    break;
                }
                let p1 = pts[i];
                let p2 = pts[i + 1];
                let p0 = if i > 0 {
                    [pts[i - 1].x, pts[i - 1].y]
                } else {
                    [2.0 * p1.x - p2.x, 2.0 * p1.y - p2.y]
                };
                let p3 = if i + 2 < pts.len() {
                    [pts[i + 2].x, pts[i + 2].y]
                } else {
                    [2.0 * p2.x - p1.x, 2.0 * p2.y - p1.y]
                };

                let (_, c1, c2, _) =
                    catmull_rom_segment_to_cubic(p0, [p1.x, p1.y], [p2.x, p2.y], p3);
                let seg_r0 = stroke_point_radius(stroke, p1);
                let seg_r1 = stroke_point_radius(stroke, p2);
                emit_dashed_cubic(
                    [p1.x, p1.y],
                    c1,
                    c2,
                    [p2.x, p2.y],
                    seg_r0,
                    seg_r1,
                    dash,
                    gap,
                    &mut distance,
                    style_index,
                    flags & !STYLE_FLAG_DASHED,
                    max_cubics,
                    &mut cubics,
                    &mut truncated_cubics,
                );
            }
            continue;
        }

        // Catmull-Rom -> Cubic Bézier conversion for smooth analytical GPU tessellation.
        for i in 0..(pts.len() - 1) {
            if cubics.len() >= max_cubics {
                truncated_cubics += (pts.len() - 1) - i;
                break;
            }
            let p1 = pts[i];
            let p2 = pts[i + 1];
            let p0 = if i > 0 {
                [pts[i - 1].x, pts[i - 1].y]
            } else {
                [2.0 * p1.x - p2.x, 2.0 * p1.y - p2.y]
            };
            let p3 = if i + 2 < pts.len() {
                [pts[i + 2].x, pts[i + 2].y]
            } else {
                [2.0 * p2.x - p1.x, 2.0 * p2.y - p1.y]
            };

            let (_, c1, c2, _) = catmull_rom_segment_to_cubic(p0, [p1.x, p1.y], [p2.x, p2.y], p3);
            let c1x = c1[0];
            let c1y = c1[1];
            let c2x = c2[0];
            let c2y = c2[1];

            let r0 = stroke_point_radius(stroke, p1);
            let r1 = stroke_point_radius(stroke, p2);

            cubics.push(GpuCubicSegment {
                p0: [p1.x, p1.y],
                p1: [c1x, c1y],
                p2: [c2x, c2y],
                p3: [p2.x, p2.y],
                r0,
                r1,
                style_index,
                flags,
            });
        }
    }

    EncodedScene {
        cubics,
        styles,
        truncated_cubics,
    }
}

/// Zero-copy writes encoded cubic segments and styles into caller-provided shared MTLBuffer pointers.
///
/// # Safety
/// Caller must ensure `cubic_dst` holds at least `cubic_cap` items and `style_dst` holds `style_cap`.
pub unsafe fn write_scene_into_shared_buffers(
    scene: &EncodedScene,
    cubic_dst: *mut GpuCubicSegment,
    cubic_cap: usize,
    style_dst: *mut GpuStyleRecord,
    style_cap: usize,
) -> (usize, usize) {
    if cubic_dst.is_null() || style_dst.is_null() || cubic_cap == 0 || style_cap == 0 {
        return (0, 0);
    }
    let n_styles = scene.styles.len().min(style_cap);
    // The GPU indexes styles directly. Never emit a segment referencing a truncated style.
    let n_cubics = scene
        .cubics
        .iter()
        .take(cubic_cap)
        .take_while(|segment| (segment.style_index as usize) < n_styles)
        .count();
    if n_cubics > 0 {
        core::ptr::copy_nonoverlapping(scene.cubics.as_ptr(), cubic_dst, n_cubics);
    }
    if n_styles > 0 {
        core::ptr::copy_nonoverlapping(scene.styles.as_ptr(), style_dst, n_styles);
    }
    (n_cubics, n_styles)
}

#[cfg(test)]
mod fill_tests {
    use super::*;
    use sf_protocol::model::{PenNibStyle, StrokePoint};

    fn stroke(tool: ToolType, filled: bool) -> InkStroke {
        InkStroke {
            id: "shape".into(),
            tool,
            color_argb: 0xff224466,
            width: 4.0,
            alpha: 255,
            points: vec![
                StrokePoint::new(10.0, 20.0, 0.72, 1.0),
                StrokePoint::new(110.0, 220.0, 0.72, 1.0),
                StrokePoint::new(10.0, 20.0, 0.72, 1.0),
            ],
            nib_style: PenNibStyle::Fountain,
            dashed: false,
            filled,
            double_arrow: false,
            version: 0,
            version_nonce: 0,
            is_deleted: false,
            layer_id: 0,
        }
    }

    #[test]
    fn geometry_reports_truncation_on_exact_edge_boundary() {
        let mut item = stroke(ToolType::Line, false);
        item.points.push(item.points[2]);
        for cap in 0..=2 {
            let scene = encode_tile_scene(
                PaperStyle::Blank,
                PaperOptions::default(),
                PaperTheme::WarmIvory,
                [0.; 4],
                &[&item],
                cap,
            );
            assert_eq!(scene.cubics.len(), cap);
            assert_eq!(scene.truncated_cubics, 2 - cap);
        }
    }

    #[test]
    fn short_dashes_survive_long_segments() {
        let mut item = stroke(ToolType::Pen, false);
        item.points.truncate(2);
        item.points[1].x = 900010.;
        item.points[1].y = 20.;
        item.width = 1.;
        item.dashed = true;
        let scene = encode_tile_scene(
            PaperStyle::Blank,
            PaperOptions::default(),
            PaperTheme::WarmIvory,
            [0.; 4],
            &[&item],
            2,
        );
        assert_eq!(scene.cubics.len(), 2);
        assert!(scene.truncated_cubics > 0);
        assert!((scene.cubics[0].p3[0] - 13.).abs() < 1e-4);
        assert!((scene.cubics[1].p0[0] - 15.).abs() < 1e-4);
    }

    #[test]
    fn filled_shapes_emit_single_tagged_bounds_and_keep_outline() {
        for (tool, flag) in [
            (ToolType::Rect, STYLE_FLAG_FILL_RECT),
            (ToolType::Oval, STYLE_FLAG_FILL_OVAL),
            (ToolType::Triangle, STYLE_FLAG_FILL_TRIANGLE),
        ] {
            let item = stroke(tool, true);
            let scene = encode_tile_scene(
                PaperStyle::Blank,
                PaperOptions::default(),
                PaperTheme::WarmIvory,
                [0.0; 4],
                &[&item],
                100,
            );
            let shapes: Vec<_> = scene
                .cubics
                .iter()
                .filter(|c| c.flags & flag != 0)
                .collect();
            assert_eq!(shapes.len(), 1);
            assert_eq!(shapes[0].p0, [10.0, 20.0]);
            assert_eq!(shapes[0].p3, [110.0, 220.0]);
            assert!(scene.cubics.iter().any(|c| c.flags & flag == 0));
            let unfilled = stroke(tool, false);
            let scene = encode_tile_scene(
                PaperStyle::Blank,
                PaperOptions::default(),
                PaperTheme::WarmIvory,
                [0.0; 4],
                &[&unfilled],
                100,
            );
            assert!(scene.cubics.iter().all(|c| c.flags & flag == 0));
        }
    }

    #[test]
    fn highlighter_uses_same_radius_as_live_stroke() {
        let item = stroke(ToolType::Highlighter, false);
        let scene = encode_tile_scene(
            PaperStyle::Blank,
            PaperOptions::default(),
            PaperTheme::WarmIvory,
            [0.0; 4],
            &[&item],
            100,
        );
        assert!(!scene.cubics.is_empty());
        assert!(scene
            .cubics
            .iter()
            .all(|c| (c.r0 - 7.6).abs() < 1e-5 && (c.r1 - 7.6).abs() < 1e-5));
    }

    #[test]
    fn dashed_freehand_stroke_splits_into_world_space_dashes() {
        let mut item = stroke(ToolType::Pen, false);
        item.dashed = true;
        item.width = 4.0;
        item.points = (0..=10)
            .map(|i| StrokePoint::new(i as f32 * 20.0, (i as f32 * 0.4).sin() * 8.0, 0.6, 1.0))
            .collect();
        let scene = encode_tile_scene(
            PaperStyle::Blank,
            PaperOptions::default(),
            PaperTheme::WarmIvory,
            [0.0; 4],
            &[&item],
            500,
        );
        assert!(scene.cubics.len() >= 5, "expected multiple dash subpaths");
        assert!(scene
            .cubics
            .iter()
            .all(|c| c.flags & STYLE_FLAG_DASHED == 0));
        // Verify gaps exist between consecutive dash subpaths.
        let has_gap = scene
            .cubics
            .windows(2)
            .any(|w| (w[1].p0[0] - w[0].p3[0]).hypot(w[1].p0[1] - w[0].p3[1]) > 2.0);
        assert!(has_gap, "expected gaps between dashed freehand segments");
    }

    #[test]
    fn write_scene_rejects_partial_null_buffers() {
        let item = stroke(ToolType::Pen, false);
        let scene = encode_tile_scene(
            PaperStyle::Blank,
            PaperOptions::default(),
            PaperTheme::WarmIvory,
            [0.0; 4],
            &[&item],
            128,
        );
        assert!(!scene.cubics.is_empty());
        let mut cubics = vec![GpuCubicSegment::default(); 16];
        let sentinel = 123.45_f32;
        cubics[0].r0 = sentinel;
        let written = unsafe {
            write_scene_into_shared_buffers(
                &scene,
                cubics.as_mut_ptr(),
                16,
                core::ptr::null_mut(),
                16,
            )
        };
        assert_eq!(written, (0, 0));
        assert_eq!(cubics[0].r0, sentinel);
    }
}
