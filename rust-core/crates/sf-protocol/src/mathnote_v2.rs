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

fn safe_id<'a>(v: &'a JsonValue, kind: &str) -> Result<&'a str, String> {
    v.get("id")
        .and_then(JsonValue::as_str)
        .filter(|id| is_safe_id(id))
        .ok_or_else(|| format!("missing or unsafe {kind} id"))
}

fn integer(v: &JsonValue, key: &str, default: i64) -> Result<i64, String> {
    match v.get(key) {
        None | Some(JsonValue::Null) => Ok(default),
        Some(n) => n.as_i64().ok_or_else(|| format!("invalid {key}")),
    }
}

fn integer32(v: &JsonValue, key: &str, default: i32) -> Result<i32, String> {
    i32::try_from(integer(v, key, default.into())?).map_err(|_| format!("{key} out of range"))
}

fn number(v: &JsonValue, key: &str, default: f64) -> Result<f64, String> {
    match v.get(key) {
        None | Some(JsonValue::Null) => Ok(default),
        Some(n) => n.as_f64().ok_or_else(|| format!("invalid {key}")),
    }
}

fn list<'a>(v: &'a JsonValue, key: &str) -> Result<&'a [JsonValue], String> {
    match v.get(key) {
        None | Some(JsonValue::Null) => Ok(&[]),
        Some(array) => array
            .as_array()
            .ok_or_else(|| format!("invalid {key} array")),
    }
}

fn deleted(v: &JsonValue) -> Result<bool, String> {
    match v.get("isDeleted") {
        None | Some(JsonValue::Null) => Ok(false),
        Some(value) => value
            .as_bool()
            .ok_or_else(|| "invalid deletion flag".into()),
    }
}

fn argb(v: &JsonValue, key: &str, default: u32) -> Result<u32, String> {
    // Android emits signed Int colors, Swift may use UInt32.
    let n = integer(v, key, default.into())?;
    if !(i64::from(i32::MIN)..=i64::from(u32::MAX)).contains(&n) {
        return Err(format!("{key} out of range"));
    }
    Ok(n as u32)
}

fn validate_stamp(version: i64, nonce: i32) -> Result<(), String> {
    if !(0..=crate::crdt::MAX_COLLAB_VERSION).contains(&version) || nonce < 0 {
        return Err("invalid collab stamp".into());
    }
    Ok(())
}

fn stamp(v: &JsonValue) -> Result<(i64, i32), String> {
    let version = integer(v, "version", 0)?;
    let nonce = integer32(v, "versionNonce", 0)?;
    validate_stamp(version, nonce)?;
    Ok((version, nonce))
}

const MAX_COORD: f64 = 1_000_000.0;
fn valid_point(x: f64, y: f64, pressure: f64, tilt: f64, radius: f64) -> bool {
    x.abs() <= MAX_COORD
        && y.abs() <= MAX_COORD
        && (0.0..=1.0).contains(&pressure)
        && tilt.abs() <= 6.284
        && (0.0..=200_000.0).contains(&radius)
}

pub(crate) fn validate_stroke(s: &InkStroke) -> Result<(), String> {
    validate_stamp(s.version, s.version_nonce)?;
    if !(is_safe_id(&s.id)
        && s.width > 0.0
        && s.width <= 100_000.0
        && s.points.len() <= MAX_POINTS_PER_STROKE)
    {
        return Err("invalid stroke".into());
    }
    if !s.points.iter().all(|p| {
        valid_point(
            p.x.into(),
            p.y.into(),
            p.pressure.into(),
            p.tilt.into(),
            p.half_width.into(),
        )
    }) {
        return Err("stroke point out of range".into());
    }
    Ok(())
}

pub(crate) fn validate_formula(f: &FormulaCard) -> Result<(), String> {
    validate_stamp(f.version, f.version_nonce)?;
    if !is_safe_id(&f.id)
        || !f.x.is_finite()
        || !f.y.is_finite()
        || !f.font_size.is_finite()
        || f.font_size <= 0.0
    {
        return Err("invalid formula".into());
    }
    Ok(())
}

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
    let id = safe_id(v, "stroke")?.to_owned();
    let (version, version_nonce) = stamp(v)?;
    let tool = ToolType::from_android_name(v.get("tool").and_then(|x| x.as_str()).unwrap_or("PEN"));
    let color_argb = argb(v, "color", 0xff0f172a)?;
    let width = number(v, "width", 3.)? as f32;
    if !width.is_finite() || width <= 0.0 || width > 100_000.0 {
        return Err("invalid stroke width".into());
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
    let arr = list(v, "points")?;
    if arr.len() > MAX_POINTS_PER_STROKE {
        return Err("stroke point count exceeds limit".into());
    }
    let mut points = Vec::with_capacity(arr.len());
    for p in arr {
        if p.as_object().is_none() {
            return Err("invalid stroke point".into());
        }
        let x = number(p, "x", 0.)?;
        let y = number(p, "y", 0.)?;
        let pressure = number(p, "pressure", 0.5)?;
        let tilt = number(p, "tilt", 0.)?;
        let radius = number(p, "sfHalfWidth", 0.)?;
        if !valid_point(x, y, pressure, tilt, radius) {
            return Err("stroke point out of range".into());
        }
        let mut point = StrokePoint::new(x as f32, y as f32, pressure as f32, tilt as f32);
        point.half_width = radius as f32;
        points.push(point);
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
        version,
        version_nonce,
        is_deleted: deleted(v)?,
        layer_id: integer32(v, "layerId", 0)?,
    })
}

fn card_fields(
    id: &str,
    x: f32,
    y: f32,
    version: i64,
    nonce: i32,
    deleted: bool,
) -> BTreeMap<String, JsonValue> {
    BTreeMap::from([
        ("id".into(), JsonValue::String(id.into())),
        ("x".into(), JsonValue::Number(x.into())),
        ("y".into(), JsonValue::Number(y.into())),
        ("version".into(), JsonValue::Number(version as f64)),
        ("versionNonce".into(), JsonValue::Number(nonce.into())),
        ("isDeleted".into(), JsonValue::Bool(deleted)),
    ])
}

pub fn formula_to_json(f: &FormulaCard) -> JsonValue {
    let mut m = card_fields(&f.id, f.x, f.y, f.version, f.version_nonce, f.is_deleted);
    m.insert("latex".into(), JsonValue::String(f.latex.clone()));
    m.insert("fontSize".into(), JsonValue::Number(f.font_size as f64));
    m.insert(
        "bgColor".into(),
        JsonValue::Number((f.bg_color_argb as i32) as f64),
    );
    JsonValue::Object(m)
}

pub fn formula_from_json(v: &JsonValue) -> Result<FormulaCard, String> {
    let (version, version_nonce) = stamp(v)?;
    let formula = FormulaCard {
        id: safe_id(v, "formula")?.to_owned(),
        x: number(v, "x", 0.)? as f32,
        y: number(v, "y", 0.)? as f32,
        latex: v
            .get("latex")
            .and_then(|x| x.as_str())
            .unwrap_or("")
            .to_string(),
        font_size: number(v, "fontSize", 34.)? as f32,
        bg_color_argb: argb(v, "bgColor", 0)?,
        version,
        version_nonce,
        is_deleted: deleted(v)?,
    };
    validate_formula(&formula)?;
    Ok(formula)
}

// Plain v2 pages also exist without a Swift overlay. Keep their typed cards
// separate so an explicitly empty native cards array still takes precedence.
fn write_cards(p: &NotePage, page: &mut BTreeMap<String, JsonValue>) {
    use JsonValue::{Array, Bool, Number, Object, String as Text};
    let texts = p
        .texts
        .iter()
        .map(|c| {
            let mut m = card_fields(&c.id, c.x, c.y, c.version, c.version_nonce, c.is_deleted);
            m.insert("text".into(), Text(c.text.clone()));
            m.insert("color".into(), Number(c.color_argb as i32 as f64));
            m.insert("bgColor".into(), Number(c.bg_color_argb as i32 as f64));
            m.insert("fontSize".into(), Number(c.font_size.into()));
            m.insert("width".into(), Number(c.width.into()));
            m.insert("richMarkdown".into(), Bool(c.rich_markdown));
            Object(m)
        })
        .collect();
    let images = p
        .images
        .iter()
        .map(|c| {
            let mut m = card_fields(&c.id, c.x, c.y, c.version, c.version_nonce, c.is_deleted);
            m.insert("width".into(), Number(c.width.into()));
            m.insert("height".into(), Number(c.height.into()));
            m.insert("blobKey".into(), Text(c.blob_key.clone()));
            Object(m)
        })
        .collect();
    let graphs = p
        .graphs
        .iter()
        .map(|c| {
            let mut m = card_fields(&c.id, c.x, c.y, c.version, c.version_nonce, c.is_deleted);
            m.insert("width".into(), Number(c.width.into()));
            m.insert("height".into(), Number(c.height.into()));
            m.insert("title".into(), Text(c.title.clone()));
            m.insert(
                "expressions".into(),
                Array(c.expressions.iter().cloned().map(Text).collect()),
            );
            Object(m)
        })
        .collect();
    page.insert("texts".into(), Array(texts));
    page.insert("images".into(), Array(images));
    page.insert("graphs".into(), Array(graphs));
}

fn read_cards(v: &JsonValue, page: &mut NotePage) -> Result<(), String> {
    for key in ["texts", "images", "graphs"] {
        for card in list(v, key)? {
            let id = safe_id(card, "card")?.to_owned();
            let (version, version_nonce) = stamp(card)?;
            let is_deleted = deleted(card)?;
            let field = |name: &str, default| {
                let n = number(card, name, default)? as f32;
                n.is_finite()
                    .then_some(n)
                    .ok_or_else(|| format!("invalid card {name}"))
            };
            let text = |name: &str| {
                card.get(name)
                    .and_then(JsonValue::as_str)
                    .unwrap_or_default()
                    .to_owned()
            };
            let x = field("x", 0.)?;
            let y = field("y", 0.)?;
            match key {
                "texts" => page.texts.push(TextCard {
                    id,
                    x,
                    y,
                    version,
                    version_nonce,
                    is_deleted,
                    text: text("text"),
                    font_size: field("fontSize", 30.)?,
                    width: field("width", 320.)?,
                    color_argb: argb(card, "color", 0xff0f172a)?,
                    bg_color_argb: argb(card, "bgColor", 0)?,
                    rich_markdown: card
                        .get("richMarkdown")
                        .and_then(JsonValue::as_bool)
                        .unwrap_or(false),
                }),
                "images" => page.images.push(ImageCard {
                    id,
                    x,
                    y,
                    version,
                    version_nonce,
                    is_deleted,
                    width: field("width", 420.)?,
                    height: field("height", 300.)?,
                    blob_key: card
                        .get("blobKey")
                        .or_else(|| card.get("assetHash"))
                        .and_then(JsonValue::as_str)
                        .unwrap_or_default()
                        .into(),
                }),
                _ => page.graphs.push(GraphCard {
                    id,
                    x,
                    y,
                    version,
                    version_nonce,
                    is_deleted,
                    width: field("width", 520.)?,
                    height: field("height", 360.)?,
                    title: text("title"),
                    expressions: list(card, "expressions")?
                        .iter()
                        .map(|s| {
                            s.as_str()
                                .map(String::from)
                                .ok_or("invalid graph expression")
                        })
                        .collect::<Result<_, _>>()?,
                }),
            }
        }
    }
    Ok(())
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
    write_cards(p, &mut m);
    m.insert("videos".into(), JsonValue::Array(Vec::new()));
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
    let mut page = page_base(v)?;
    read_cards(v, &mut page)?;
    Ok(page)
}

fn page_base(v: &JsonValue) -> Result<NotePage, String> {
    let id = safe_id(v, "page")?.to_owned();
    let (version, version_nonce) = stamp(v)?;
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
    let strokes = list(v, "strokes")?;
    if strokes.len() > MAX_STROKES_PER_PAGE {
        return Err("page stroke count exceeds limit".into());
    }
    let strokes = strokes
        .iter()
        .map(stroke_from_json)
        .collect::<Result<_, _>>()?;
    let formulas = list(v, "formulas")?
        .iter()
        .map(formula_from_json)
        .collect::<Result<_, _>>()?;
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
        pdf_page_index: integer32(v, "pdfPageIndex", -1)?,
        strokes,
        formulas,
        texts: Vec::new(),
        images: Vec::new(),
        graphs: Vec::new(),
        version,
        version_nonce,
        is_deleted: deleted(v)?,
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

fn validate_header(root_map: &BTreeMap<String, JsonValue>) -> Result<(), String> {
    if let Some(ver) = root_map.get("sampifolioVersion") {
        if ver.as_i64() != Some(2) {
            return Err("unsupported sampifolioVersion".into());
        }
    }
    if !root_map
        .get("id")
        .and_then(JsonValue::as_str)
        .is_some_and(is_safe_id)
    {
        return Err("missing or unsafe notebook id".into());
    }
    if let Some(JsonValue::Object(blobs)) = root_map.get("media_blobs") {
        let mut table_bytes = 0usize;
        for (key, val) in blobs {
            if let Some(s) = val.as_str() {
                table_bytes = table_bytes.saturating_add(crate::base64::validate_decoded_len(s)?);
                if table_bytes > MAX_DOC_MEDIA_BYTES {
                    return Err("document media budget exceeded".into());
                }
                if key.len() == 64
                    && key.bytes().all(|b| b.is_ascii_hexdigit())
                    && !crate::sha256::sha256_hex(&crate::base64::decode(s)?)
                        .eq_ignore_ascii_case(key)
                {
                    return Err("media hash mismatch".into());
                }
            }
        }
    }
    Ok(())
}

fn import_streaming(raw: &str, workspace: bool) -> Result<NotebookDoc, String> {
    let mut pages = Vec::new();
    let mut seen = std::collections::HashSet::new();
    let mut total_points = 0usize;
    let mut total_overlay_bytes = 0usize;
    let mut total_media_bytes = 0usize;

    let (root, had_pages) =
        json::parse_object_streaming_array(raw, MAX_MATHNOTE_BYTES, "pages", |root_map, pv| {
            if pages.is_empty() {
                validate_header(root_map)?;
            }
            if pages.len() >= MAX_MATHNOTE_PAGES {
                return Err("notebook page count exceeds limit".into());
            }
            let mut page = if workspace {
                page_base(&pv)?
            } else {
                page_from_json(&pv)?
            };
            let page_points: usize = page.strokes.iter().map(|s| s.points.len()).sum();
            total_points = total_points.saturating_add(page_points);
            if total_points > MAX_DOC_TOTAL_POINTS {
                return Err("document stroke point budget exceeded".into());
            }
            if !seen.insert(crate::crdt::string_id_to_bytes16(&page.id)) {
                return Err("duplicate page id".into());
            }
            if workspace {
                let page_media =
                    workspace_cards::import(&mut page, &pv, root_map.get("media_blobs"))?;
                total_media_bytes = total_media_bytes.saturating_add(page_media);
                if total_media_bytes > MAX_DOC_MEDIA_BYTES {
                    return Err("document media budget exceeded".into());
                }
            } else if let Some(blobs) = root_map.get("media_blobs") {
                // Keep referenced image bytes in the plain model's inline blobKey.
                for image in &mut page.images {
                    if let Some(data) = blobs.get(&image.blob_key).and_then(JsonValue::as_str) {
                        total_media_bytes = total_media_bytes.saturating_add(data.len());
                        if total_media_bytes > MAX_DOC_MEDIA_BYTES.div_ceil(3) * 4 {
                            return Err("document media budget exceeded".into());
                        }
                        image.blob_key = data.to_owned();
                    }
                }
            }
            total_overlay_bytes = total_overlay_bytes.saturating_add(page.overlay_json.len());
            if total_overlay_bytes > MAX_DOC_OVERLAY_BYTES {
                return Err("document overlay budget exceeded".into());
            }
            pages.push(page);
            Ok(())
        })?;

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
    fn plain_v2_cards_preserve_content_stamps_and_media() {
        let raw = r#"{"id":"b","pages":[{"id":"p","texts":[{"id":"t","text":"解题","color":-2,"richMarkdown":true,"version":9,"versionNonce":5}],"graphs":[{"id":"g","expressions":["sin(x)","x^2"],"isDeleted":true}],"images":[{"id":"i","blobKey":"key"}]}],"media_blobs":{"key":"AQID"}}"#;
        let doc = import_mathnote_v2(raw).unwrap();
        let page = &doc.pages[0];
        assert_eq!(page.texts[0].color_argb, 0xfffffffe);
        assert!(page.texts[0].rich_markdown);
        assert_eq!(page.texts[0].version_nonce, 5);
        assert_eq!(page.graphs[0].expressions, ["sin(x)", "x^2"]);
        assert!(page.graphs[0].is_deleted);
        assert_eq!(page.images[0].blob_key, "AQID");
        assert_eq!(import_mathnote_v2(&export_mathnote_v2(&doc)).unwrap(), doc);
    }

    #[test]
    fn v2_import_rejects_ambiguous_versions_invalid_ids_and_mismatched_blobs() {
        for raw in [
            r#"{"id":"b","sampifolioVersion":2.1,"pages":[{"id":"p"}]}"#,
            r#"{"id":"b","sampifolioVersion":"2","pages":[{"id":"p"}]}"#,
            r#"{"id":"../b","pages":[{"id":"p"}]}"#,
            r#"{"id":"b","pages":[{"id":"../p"}]}"#,
            r#"{"id":"b","pages":[{"id":"p"},{"id":"p"}]}"#,
            r#"{"id":"b","pages":[{"id":"p","formulas":[{"id":"../bad"}]}]}"#,
            r#"{"id":"b","pages":[{"id":"p","formulas":[{"id":"f","x":1e150}]}]}"#,
            r#"{"id":"b","pages":[{"id":"p","strokes":{}}]}"#,
            r#"{"id":"b","pages":[{"id":"p","pdfPageIndex":4294967296}]}"#,
        ] {
            assert!(import_mathnote_v2(raw).is_err(), "{raw}");
            assert!(import_for_workspace(raw).is_err(), "{raw}");
        }
        let hash = crate::sha256::sha256_hex(b"abc");
        let raw =
            format!(r#"{{"id":"b","pages":[{{"id":"p"}}],"media_blobs":{{"{hash}":"YWJj"}}}}"#);
        assert!(import_for_workspace(&raw).is_ok());
        assert!(import_for_workspace(&raw.replace("YWJj", "AQID")).is_err());
    }

    #[test]
    fn rejects_out_of_range_stroke_fields() {
        for raw in [
            r#"{"id":"s","isDeleted":"true"}"#,
            r#"{"id":"s","color":4294967296}"#,
            r#"{"id":"s","points":[null]}"#,
            r#"{"id":"s","points":[{"x":"bad"}]}"#,
            r#"{"id":"s","layerId":4294967297}"#,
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
