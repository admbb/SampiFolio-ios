//! Bidirectional Android `.mathnote` v2 and `PagedStore v2` serializer/deserializer.

use std::collections::BTreeMap;

use crate::json::{self, JsonValue};
use crate::model::*;

pub const MAX_MATHNOTE_BYTES: usize = 64 * 1024 * 1024;
pub const MAX_MATHNOTE_PAGES: usize = 2_000;
pub const MAX_STROKES_PER_PAGE: usize = 200_000;
pub const MAX_POINTS_PER_STROKE: usize = 100_000;
pub const MAX_DOC_TOTAL_POINTS: usize = 2_000_000;
pub const MAX_DOC_OVERLAY_BYTES: usize = 16 * 1024 * 1024;
pub const MAX_DOC_MEDIA_BYTES: usize = 32 * 1024 * 1024;

pub fn stroke_to_json(s: &InkStroke) -> JsonValue {
    let mut m = BTreeMap::new();
    m.insert("id".into(), JsonValue::String(s.id.clone()));
    m.insert(
        "tool".into(),
        JsonValue::String(s.tool.android_name().into()),
    );
    m.insert(
        "color".into(),
        JsonValue::Number((s.color_argb as i32) as f64),
    );
    m.insert("width".into(), JsonValue::Number(s.width as f64));
    m.insert("alpha".into(), JsonValue::Number(s.alpha as f64));
    m.insert(
        "nibStyle".into(),
        JsonValue::String(s.nib_style.android_name().into()),
    );
    m.insert("dashed".into(), JsonValue::Bool(s.dashed));
    m.insert("filled".into(), JsonValue::Bool(s.filled));
    m.insert("doubleArrow".into(), JsonValue::Bool(s.double_arrow));
    m.insert("version".into(), JsonValue::Number(s.version as f64));
    m.insert(
        "versionNonce".into(),
        JsonValue::Number(s.version_nonce as f64),
    );
    m.insert("isDeleted".into(), JsonValue::Bool(s.is_deleted));
    m.insert("inkFormatVersion".into(), JsonValue::Number(1.0));
    m.insert("layerId".into(), JsonValue::Number(s.layer_id as f64));
    let pts = s
        .points
        .iter()
        .map(|p| {
            let mut pm = BTreeMap::new();
            pm.insert("x".into(), JsonValue::Number(p.x as f64));
            pm.insert("y".into(), JsonValue::Number(p.y as f64));
            pm.insert("pressure".into(), JsonValue::Number(p.pressure as f64));
            if p.half_width > 0.0 {
                pm.insert("sfHalfWidth".into(), JsonValue::Number(p.half_width as f64));
            }
            pm.insert("tilt".into(), JsonValue::Number(p.tilt as f64));
            JsonValue::Object(pm)
        })
        .collect();
    m.insert("points".into(), JsonValue::Array(pts));
    JsonValue::Object(m)
}

pub fn stroke_from_json(v: &JsonValue) -> Result<InkStroke, String> {
    let id = v
        .get("id")
        .and_then(|x| x.as_str())
        .ok_or("missing stroke id")?
        .to_string();
    let tool = ToolType::from_android_name(v.get("tool").and_then(|x| x.as_str()).unwrap_or("PEN"));
    let color_argb = v
        .get("color")
        .and_then(|x| x.as_i64())
        .unwrap_or(0xFF0F172A_u32 as i32 as i64) as i32 as u32;
    let width = v.get("width").and_then(|x| x.as_f64()).unwrap_or(3.0) as f32;
    if !width.is_finite() || width <= 0.0 || width > 100_000.0 {
        return Err("invalid stroke width".into());
    }
    if !is_safe_id(&id) {
        return Err("unsafe stroke id".into());
    }
    let alpha = v
        .get("alpha")
        .and_then(|x| x.as_i64())
        .unwrap_or(255)
        .clamp(0, 255) as u8;
    let nib_style = PenNibStyle::from_android_name(
        v.get("nibStyle")
            .and_then(|x| x.as_str())
            .unwrap_or("FOUNTAIN"),
    );
    let mut points = Vec::new();
    if let Some(arr) = v.get("points").and_then(|x| x.as_array()) {
        if arr.len() > MAX_POINTS_PER_STROKE {
            return Err("stroke point count exceeds limit".into());
        }
        const MAX_COORD: f64 = 1_000_000.0;
        points.reserve(arr.len().min(4096));
        for p in arr {
            let x = p.get("x").and_then(|x| x.as_f64()).unwrap_or(0.0);
            let y = p.get("y").and_then(|x| x.as_f64()).unwrap_or(0.0);
            let pressure = p.get("pressure").and_then(|x| x.as_f64()).unwrap_or(0.5);
            let tilt = p.get("tilt").and_then(|x| x.as_f64()).unwrap_or(0.0);
            if !x.is_finite()
                || !y.is_finite()
                || x.abs() > MAX_COORD
                || y.abs() > MAX_COORD
                || !pressure.is_finite()
                || !(0.0..=1.0).contains(&pressure)
                || !tilt.is_finite()
                || tilt.abs() > 6.284
            {
                return Err("stroke point out of range".into());
            }
            let radius = p.get("sfHalfWidth").and_then(|v| v.as_f64()).unwrap_or(0.0);
            if !(0.0..=200_000.0).contains(&radius) {
                return Err("invalid radius".into());
            }
            let mut point = StrokePoint::new(x as f32, y as f32, pressure as f32, tilt as f32);
            point.half_width = radius as f32;
            points.push(point);
        }
    }
    Ok(InkStroke {
        id,
        tool,
        color_argb,
        width,
        alpha,
        points,
        nib_style,
        dashed: v.get("dashed").and_then(|x| x.as_bool()).unwrap_or(false),
        filled: v.get("filled").and_then(|x| x.as_bool()).unwrap_or(false),
        double_arrow: v
            .get("doubleArrow")
            .and_then(|x| x.as_bool())
            .unwrap_or(false),
        version: v.get("version").and_then(|x| x.as_i64()).unwrap_or(0),
        version_nonce: v.get("versionNonce").and_then(|x| x.as_i64()).unwrap_or(0) as i32,
        is_deleted: v
            .get("isDeleted")
            .and_then(|x| x.as_bool())
            .unwrap_or(false),
        layer_id: v.get("layerId").and_then(|x| x.as_i64()).unwrap_or(0) as i32,
    })
}

pub fn formula_to_json(f: &FormulaCard) -> JsonValue {
    let mut m = BTreeMap::new();
    m.insert("id".into(), JsonValue::String(f.id.clone()));
    m.insert("x".into(), JsonValue::Number(f.x as f64));
    m.insert("y".into(), JsonValue::Number(f.y as f64));
    m.insert("latex".into(), JsonValue::String(f.latex.clone()));
    m.insert("fontSize".into(), JsonValue::Number(f.font_size as f64));
    m.insert(
        "bgColor".into(),
        JsonValue::Number((f.bg_color_argb as i32) as f64),
    );
    m.insert("version".into(), JsonValue::Number(f.version as f64));
    m.insert(
        "versionNonce".into(),
        JsonValue::Number(f.version_nonce as f64),
    );
    m.insert("isDeleted".into(), JsonValue::Bool(f.is_deleted));
    JsonValue::Object(m)
}

pub fn formula_from_json(v: &JsonValue) -> Result<FormulaCard, String> {
    Ok(FormulaCard {
        id: v
            .get("id")
            .and_then(|x| x.as_str())
            .ok_or("missing formula id")?
            .to_string(),
        x: v.get("x").and_then(|x| x.as_f64()).unwrap_or(0.0) as f32,
        y: v.get("y").and_then(|x| x.as_f64()).unwrap_or(0.0) as f32,
        latex: v
            .get("latex")
            .and_then(|x| x.as_str())
            .unwrap_or("")
            .to_string(),
        font_size: v.get("fontSize").and_then(|x| x.as_f64()).unwrap_or(34.0) as f32,
        bg_color_argb: v.get("bgColor").and_then(|x| x.as_i64()).unwrap_or(0) as i32 as u32,
        version: v.get("version").and_then(|x| x.as_i64()).unwrap_or(0),
        version_nonce: v.get("versionNonce").and_then(|x| x.as_i64()).unwrap_or(0) as i32,
        is_deleted: v
            .get("isDeleted")
            .and_then(|x| x.as_bool())
            .unwrap_or(false),
    })
}

pub fn page_to_json(p: &NotePage) -> JsonValue {
    let mut m = BTreeMap::new();
    m.insert("id".into(), JsonValue::String(p.id.clone()));
    m.insert(
        "paperStyle".into(),
        JsonValue::String(p.paper_style.android_name().into()),
    );
    let mut opts = BTreeMap::new();
    opts.insert(
        "density".into(),
        JsonValue::String(p.paper_options.density.android_name().into()),
    );
    opts.insert(
        "opacity".into(),
        JsonValue::Number(p.paper_options.opacity as f64),
    );
    opts.insert(
        "hideGridInPdf".into(),
        JsonValue::Bool(p.paper_options.hide_grid_in_pdf),
    );
    m.insert("paperOptions".into(), JsonValue::Object(opts));
    if let Ok(mut overlay) = crate::json::parse(&p.overlay_json) {
        if let JsonValue::Object(fields) = &mut overlay {
            if fields.contains_key("bookmarked") {
                fields.insert("bookmarked".into(), JsonValue::Bool(p.bookmarked));
            }
        }
        m.insert("sfOverlay".into(), overlay);
    }
    m.insert("bookmarked".into(), JsonValue::Bool(p.bookmarked));
    if let Some(pdf) = &p.pdf_file_name {
        m.insert("pdfFileName".into(), JsonValue::String(pdf.clone()));
    }
    m.insert(
        "pdfPageIndex".into(),
        JsonValue::Number(p.pdf_page_index as f64),
    );
    m.insert(
        "strokes".into(),
        JsonValue::Array(p.strokes.iter().map(stroke_to_json).collect()),
    );
    m.insert(
        "formulas".into(),
        JsonValue::Array(p.formulas.iter().map(formula_to_json).collect()),
    );
    m.insert("texts".into(), JsonValue::Array(Vec::new()));
    m.insert("graphs".into(), JsonValue::Array(Vec::new()));
    m.insert("videos".into(), JsonValue::Array(Vec::new()));
    m.insert("images".into(), JsonValue::Array(Vec::new()));
    m.insert("geogebras".into(), JsonValue::Array(Vec::new()));
    m.insert("tapes".into(), JsonValue::Array(Vec::new()));
    workspace_cards::export(&mut m);
    m.insert("version".into(), JsonValue::Number(p.version as f64));
    m.insert(
        "versionNonce".into(),
        JsonValue::Number(p.version_nonce as f64),
    );
    m.insert("isDeleted".into(), JsonValue::Bool(p.is_deleted));
    JsonValue::Object(m)
}

pub fn page_from_json(v: &JsonValue) -> Result<NotePage, String> {
    let id = v
        .get("id")
        .and_then(|x| x.as_str())
        .ok_or("missing page id")?
        .to_string();
    let paper_style = PaperStyle::from_android_name(
        v.get("paperStyle")
            .and_then(|x| x.as_str())
            .unwrap_or("GRID"),
    );
    let paper_options = if let Some(opts) = v.get("paperOptions") {
        PaperOptions {
            density: PaperDensity::from_android_name(
                opts.get("density")
                    .and_then(|x| x.as_str())
                    .unwrap_or("STANDARD"),
            ),
            opacity: opts
                .get("opacity")
                .and_then(|x| x.as_i64())
                .unwrap_or(100)
                .clamp(0, 100) as u8,
            hide_grid_in_pdf: opts
                .get("hideGridInPdf")
                .and_then(|x| x.as_bool())
                .unwrap_or(false),
        }
    } else {
        PaperOptions::default()
    };
    let mut strokes = Vec::new();
    if let Some(arr) = v.get("strokes").and_then(|x| x.as_array()) {
        if arr.len() > MAX_STROKES_PER_PAGE {
            return Err("page stroke count exceeds limit".into());
        }
        for sv in arr {
            strokes.push(stroke_from_json(sv)?);
        }
    }
    let mut formulas = Vec::new();
    if let Some(arr) = v.get("formulas").and_then(|x| x.as_array()) {
        for fv in arr {
            formulas.push(formula_from_json(fv)?);
        }
    }
    Ok(NotePage {
        id,
        overlay_json: v
            .get("sfOverlay")
            .map(|x| x.to_json_string())
            .unwrap_or_else(|| {
                if v.get("bookmarked")
                    .and_then(|x| x.as_bool())
                    .unwrap_or(false)
                {
                    "{\"bookmarked\":true}".into()
                } else {
                    "{}".into()
                }
            }),
        paper_style,
        paper_options,
        bookmarked: v
            .get("bookmarked")
            .and_then(|x| x.as_bool())
            .or_else(|| v.get("sfOverlay")?.get("bookmarked")?.as_bool())
            .unwrap_or(false),
        pdf_file_name: v
            .get("pdfFileName")
            .and_then(|x| x.as_str())
            .map(String::from),
        pdf_page_index: v.get("pdfPageIndex").and_then(|x| x.as_i64()).unwrap_or(-1) as i32,
        strokes,
        formulas,
        texts: Vec::new(),
        images: Vec::new(),
        graphs: Vec::new(),
        version: v.get("version").and_then(|x| x.as_i64()).unwrap_or(0),
        version_nonce: v.get("versionNonce").and_then(|x| x.as_i64()).unwrap_or(0) as i32,
        is_deleted: v
            .get("isDeleted")
            .and_then(|x| x.as_bool())
            .unwrap_or(false),
    })
}

/// Export a `NotebookDoc` into an Android-compatible `.mathnote` v2 JSON string.
pub fn export_mathnote_v2(doc: &NotebookDoc) -> String {
    let mut m = BTreeMap::new();
    m.insert("id".into(), JsonValue::String(doc.id.clone()));
    m.insert("title".into(), JsonValue::String(doc.title.clone()));
    m.insert("subject".into(), JsonValue::String(doc.subject.clone()));
    m.insert(
        "mode".into(),
        JsonValue::String(doc.mode.android_name().into()),
    );
    m.insert(
        "paperTheme".into(),
        JsonValue::String(doc.paper_theme.android_name().into()),
    );
    m.insert(
        "activePageIndex".into(),
        JsonValue::Number(doc.active_page_index as f64),
    );
    m.insert(
        "updatedAt".into(),
        JsonValue::Number(doc.updated_at_ms as f64),
    );
    m.insert("media_blobs".into(), JsonValue::Object(BTreeMap::new()));
    m.insert("sampifolioVersion".into(), JsonValue::Number(2.0));
    // Keep only one converted page alive alongside the output string.
    let mut out = JsonValue::Object(m).to_json_string();
    out.pop();
    out.push_str(",\"pages\":[");
    for (i, page) in doc.pages.iter().enumerate() {
        if i != 0 {
            out.push(',');
        }
        page_to_json(page).write_to(&mut out);
    }
    out.push_str("]}");
    out
}

#[path = "workspace_cards.rs"]
mod workspace_cards;

/// Translate native v2 cards before the page extension is journaled.
pub fn import_for_workspace(raw: &str) -> Result<NotebookDoc, String> {
    import_streaming(raw, true)
}

/// Import an Android `.mathnote` v2 JSON string into `NotebookDoc`.
pub fn import_mathnote_v2(raw: &str) -> Result<NotebookDoc, String> {
    import_streaming(raw, false)
}

fn import_streaming(raw: &str, workspace: bool) -> Result<NotebookDoc, String> {
    let mut pages = Vec::new();
    let mut seen = std::collections::HashSet::new();
    let mut total_points = 0usize;
    let mut total_overlay_bytes = 0usize;
    let mut total_media_bytes = 0usize;
    let mut checked_blob_table = false;

    let (root, had_pages) =
        json::parse_object_streaming_array(raw, MAX_MATHNOTE_BYTES, "pages", |root_map, pv| {
            if !checked_blob_table {
                checked_blob_table = true;
                if let Some(JsonValue::Object(blobs)) = root_map.get("media_blobs") {
                    let mut table_bytes = 0usize;
                    for val in blobs.values() {
                        if let Some(s) = val.as_str() {
                            table_bytes =
                                table_bytes.saturating_add(crate::base64::validate_decoded_len(s)?);
                            if table_bytes > MAX_DOC_MEDIA_BYTES {
                                return Err("document media budget exceeded".into());
                            }
                        }
                    }
                }
            }
            if pages.len() >= MAX_MATHNOTE_PAGES {
                return Err("notebook page count exceeds limit".into());
            }
            let mut page = page_from_json(&pv)?;
            let page_points: usize = page.strokes.iter().map(|s| s.points.len()).sum();
            total_points = total_points.saturating_add(page_points);
            if total_points > MAX_DOC_TOTAL_POINTS {
                return Err("document stroke point budget exceeded".into());
            }
            if workspace {
                if !is_safe_id(&page.id)
                    || !seen.insert(crate::crdt::string_id_to_bytes16(&page.id))
                {
                    return Err("unsafe or duplicate page id".into());
                }
                let page_media =
                    workspace_cards::import(&mut page, &pv, root_map.get("media_blobs"))?;
                total_media_bytes = total_media_bytes.saturating_add(page_media);
                if total_media_bytes > MAX_DOC_MEDIA_BYTES {
                    return Err("document media budget exceeded".into());
                }
            }
            total_overlay_bytes = total_overlay_bytes.saturating_add(page.overlay_json.len());
            if total_overlay_bytes > MAX_DOC_OVERLAY_BYTES {
                return Err("document overlay budget exceeded".into());
            }
            pages.push(page);
            Ok(())
        })?;

    if let Some(ver) = root.get("sampifolioVersion").and_then(|x| x.as_i64()) {
        if ver != 2 {
            return Err(format!("unsupported sampifolioVersion: {ver}"));
        }
    }
    let id = root
        .get("id")
        .and_then(|x| x.as_str())
        .ok_or("missing notebook id")?
        .to_string();
    let title = root
        .get("title")
        .and_then(|x| x.as_str())
        .unwrap_or("数学讲义笔记")
        .to_string();
    let subject = root
        .get("subject")
        .and_then(|x| x.as_str())
        .unwrap_or("数学")
        .to_string();
    let mode = CanvasMode::from_android_name(
        root.get("mode")
            .and_then(|x| x.as_str())
            .unwrap_or("A4_PAGED"),
    );
    let paper_theme = PaperTheme::from_android_name(
        root.get("paperTheme")
            .and_then(|x| x.as_str())
            .unwrap_or("WARM_IVORY"),
    );
    let active_page_index = root
        .get("activePageIndex")
        .and_then(|x| x.as_i64())
        .unwrap_or(0)
        .max(0) as usize;
    let updated_at_ms = root.get("updatedAt").and_then(|x| x.as_i64()).unwrap_or(0);
    if !had_pages || pages.is_empty() {
        return Err("notebook has no pages".into());
    }
    Ok(NotebookDoc {
        id,
        title,
        subject,
        mode,
        paper_theme,
        active_page_index: active_page_index.min(pages.len() - 1),
        pages,
        updated_at_ms,
    })
}

/// Validates Android-compatible element/page/notebook identifiers (`[A-Za-z0-9_-]{1,128}`).
pub fn is_safe_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 128
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_out_of_range_stroke_fields() {
        for raw in [
            r#"{"id":"s","width":-1}"#,
            r#"{"id":"s","width":1e200}"#,
            r#"{"id":"s","points":[{"x":1000001}]}"#,
            r#"{"id":"s","points":[{"pressure":1.1}]}"#,
            r#"{"id":"s","points":[{"tilt":7}]}"#,
        ] {
            assert!(stroke_from_json(&json::parse(raw).unwrap()).is_err());
        }
    }

    #[test]
    fn mathnote_v2_round_trip() {
        let mut doc = NotebookDoc::new("book-101", "函数与导数");
        doc.paper_theme = PaperTheme::BlackboardGreen;
        doc.pages[0].paper_style = PaperStyle::Engineering;
        doc.pages[0].strokes.push(InkStroke {
            id: "s-1".into(),
            tool: ToolType::Pen,
            color_argb: 0xFFFFFFFF,
            width: 3.5,
            alpha: 255,
            points: vec![
                StrokePoint::new(10.0, 20.0, 0.5, 0.1),
                StrokePoint::new(50.0, 80.0, 0.8, 0.2),
            ],
            nib_style: PenNibStyle::Calligraphy,
            dashed: false,
            filled: false,
            double_arrow: false,
            version: 7,
            version_nonce: 12345,
            is_deleted: false,
            layer_id: 0,
        });
        doc.pages[0].strokes[0].points[0].half_width = 1.375;
        let restored = import_mathnote_v2(&export_mathnote_v2(&doc)).unwrap();
        assert_eq!(restored.pages[0].strokes[0].points[0].half_width, 1.375);
        doc.pages[0].formulas.push(FormulaCard {
            id: "f-1".into(),
            x: 120.0,
            y: 160.0,
            latex: r"\int_0^1 x^2\,dx = \frac{1}{3}".into(),
            font_size: 36.0,
            bg_color_argb: 0,
            version: 2,
            version_nonce: 88,
            is_deleted: false,
        });

        let raw = export_mathnote_v2(&doc);
        assert!(raw.contains("\"sampifolioVersion\":2"));
        assert!(raw.contains("\"BLACKBOARD_GREEN\""));
        assert!(raw.contains("\"ENGINEERING\""));
        let decoded = import_mathnote_v2(&raw).unwrap();
        assert_eq!(decoded, doc);
    }

    #[test]
    fn legacy_bookmark_does_not_erase_formulas() {
        let raw = r#"{"id":"b","pages":[{"id":"p","bookmarked":true,"formulas":[{"id":"f","latex":"x","x":12,"y":34}]}]}"#;
        let original = import_mathnote_v2(raw).unwrap();
        let restored = import_mathnote_v2(&export_mathnote_v2(&original)).unwrap();
        assert!(restored.pages[0].bookmarked);
        assert_eq!(restored.pages[0].formulas.len(), 1);
        assert_eq!(restored.pages[0].formulas, original.pages[0].formulas);
    }

    #[test]
    fn streaming_multipage_import_supports_trailing_media_blobs_and_enforces_budgets() {
        // Put "pages" BEFORE "media_blobs" to verify two-pass streaming resolves blob references cleanly.
        let mut pages_json = String::new();
        for i in 0..120 {
            if i > 0 {
                pages_json.push(',');
            }
            pages_json.push_str(&format!(
                r#"{{"id":"p-{i}","images":[{{"id":"img-{i}","blobKey":"b1"}}],"strokes":[{{"id":"s-{i}","width":2.5,"points":[{{"x":10,"y":20}},{{"x":30,"y":40}}]}}]}}"#
            ));
        }
        let raw = format!(
            r#"{{"pages":[{pages_json}],"id":"stream-book","title":"百页讲义","media_blobs":{{"b1":"AQIDBA=="}}}}"#
        );
        let doc = import_for_workspace(&raw).unwrap();
        assert_eq!(doc.pages.len(), 120);
        assert_eq!(doc.title, "百页讲义");
        assert!(doc.pages[119].overlay_json.contains("AQIDBA=="));
    }
}
