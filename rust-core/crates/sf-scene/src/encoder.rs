//! Vello-style GPU Compute scene encoder writing cubic Bézier stroke ribbons,
//! style records, and 11-style paper rules directly into unified-memory buffers.

use sf_protocol::model::{
    argb_to_rgba_f32, InkStroke, PaperOptions, PaperStyle, PaperTheme, ToolType,
};

use crate::gpu_types::{
    GpuCubicSegment, GpuStyleRecord, STYLE_FLAG_DASHED, STYLE_FLAG_HIGHLIGHTER,
    STYLE_FLAG_PENCIL_GRAIN, STYLE_FLAG_ROUND_CAP,
};
use crate::paper_gen::generate_paper_segments;

pub struct EncodedScene {
    pub cubics: Vec<GpuCubicSegment>,
    pub styles: Vec<GpuStyleRecord>,
    pub truncated_cubics: usize,
}

/// Encodes paper rules and intersecting strokes for a single 512×512 tile bake pass.
pub fn encode_tile_scene(
    paper_style: PaperStyle,
    paper_opts: PaperOptions,
    theme: PaperTheme,
    tile_bounds: [f32; 4],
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

    generate_paper_segments(
        paper_style,
        paper_opts,
        tile_bounds,
        0,
        max_cubics,
        &mut cubics,
    );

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
        if stroke.dashed {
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
            let r = (stroke.width * 0.5 * (0.4 + 0.9 * p.pressure)).max(0.5);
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

        // Catmull-Rom -> Cubic Bézier conversion for smooth analytical GPU tessellation.
        for i in 0..(pts.len() - 1) {
            if cubics.len() >= max_cubics {
                truncated_cubics += (pts.len() - 1) - i;
                break;
            }
            let p0 = if i > 0 { pts[i - 1] } else { pts[i] };
            let p1 = pts[i];
            let p2 = pts[i + 1];
            let p3 = if i + 2 < pts.len() { pts[i + 2] } else { p2 };

            let c1x = p1.x + (p2.x - p0.x) / 6.0;
            let c1y = p1.y + (p2.y - p0.y) / 6.0;
            let c2x = p2.x - (p3.x - p1.x) / 6.0;
            let c2y = p2.y - (p3.y - p1.y) / 6.0;

            let r0 = (stroke.width * 0.5 * (0.35 + 1.05 * p1.pressure.clamp(0.05, 1.0))).max(0.35);
            let r1 = (stroke.width * 0.5 * (0.35 + 1.05 * p2.pressure.clamp(0.05, 1.0))).max(0.35);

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
    let n_cubics = scene.cubics.len().min(cubic_cap);
    let n_styles = scene.styles.len().min(style_cap);
    if !cubic_dst.is_null() && n_cubics > 0 {
        core::ptr::copy_nonoverlapping(scene.cubics.as_ptr(), cubic_dst, n_cubics);
    }
    if !style_dst.is_null() && n_styles > 0 {
        core::ptr::copy_nonoverlapping(scene.styles.as_ptr(), style_dst, n_styles);
    }
    (n_cubics, n_styles)
}
