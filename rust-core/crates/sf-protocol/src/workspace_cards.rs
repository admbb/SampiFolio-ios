//! Android card lists <-> Swift's Codable PageOverlay. CGRect encodes as [[x,y],[w,h]].
use super::*;
use JsonValue::{Array, Bool, Number, Object, String as Text};
type Map = BTreeMap<String, JsonValue>;
const KINDS: [(&str, &str); 5] = [
    ("formulas", "formula"),
    ("texts", "text"),
    ("images", "image"),
    ("graphs", "graph"),
    ("tapes", "tape"),
];
const MAX_OVERLAY_BYTES: usize = 1_048_576;

fn is_valid_sha256_hex(s: &str) -> bool {
    s.len() == 64
        && s.bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

pub(super) fn import(
    page: &mut NotePage,
    input: &JsonValue,
    blobs: Option<&JsonValue>,
) -> Result<usize, String> {
    validate(&page.overlay_json)?;
    let Object(mut overlay) = json::parse(&page.overlay_json)? else {
        return Err("invalid overlay".into());
    };
    // A native card array is authoritative, including an intentional empty list.
    if let Some(value) = input.get("sfOverlay").and_then(|v| v.get("cards")) {
        let cards = value.as_array().ok_or("invalid overlay cards")?;
        if cards.len() > 512 {
            return Err("too many cards".into());
        }
        let mut inline_media_bytes = 0usize;
        let mut seen = std::collections::HashSet::new();
        for card in cards {
            for (kind, args) in card.as_object().ok_or("invalid overlay card")? {
                if let Some(model) = args.get("_0") {
                    let id = safe_id(model, "overlay card")?;
                    if !seen.insert((kind, id)) {
                        return Err("duplicate overlay card id".into());
                    }
                    for key in ["assetHash", "ggbAssetHash"] {
                        if let Some(hash) = model.get(key).and_then(JsonValue::as_str) {
                            if !is_valid_sha256_hex(hash) {
                                return Err("invalid asset hash".into());
                            }
                        }
                    }
                }
            }
            for kind in ["image", "geogebra"] {
                if let Some(encoded) = card
                    .get(kind)
                    .and_then(|v| v.get("_1"))
                    .and_then(JsonValue::as_str)
                {
                    if !encoded.is_empty() {
                        let decoded_len = crate::base64::validate_decoded_len(encoded)?;
                        inline_media_bytes = inline_media_bytes.saturating_add(decoded_len);
                    }
                }
            }
        }
        overlay.insert("bookmarked".into(), Bool(page.bookmarked));
        page.overlay_json = Object(overlay).to_json_string();
        validate(&page.overlay_json)?;
        return Ok(inline_media_bytes);
    }
    let mut cards = Vec::new();
    let mut extras = Map::new();
    let mut media_bytes = 0usize;
    let mut encoded_bytes = 0usize;
    for (key, kind) in KINDS {
        let mut seen = std::collections::HashSet::new();
        for item in list(input, key)? {
            let id = safe_id(item, "card")?;
            stamp(item)?;
            if !seen.insert(id) {
                return Err("duplicate card id".into());
            }
            if deleted(item)? {
                // Preserve Android tombstones without materializing a visible Swift card.
                extras.insert(format!("{kind}:{id}"), item.clone());
                continue;
            }
            if cards.len() >= 512 {
                return Err("too many cards".into());
            }
            let mut fields = item.as_object().cloned().ok_or("invalid card")?;
            let number = |name: &str, default: f64| {
                item.get(name)
                    .and_then(JsonValue::as_f64)
                    .unwrap_or(default)
            };
            let size = match kind {
                "formula" => (420., 96.),
                "text" => (320., 100.),
                "graph" => (520., 360.),
                "image" => (420., 300.),
                _ => (220., 56.),
            };
            let w = number("width", size.0);
            let rect = Array(vec![
                Array(vec![Number(number("x", 0.)), Number(number("y", 0.))]),
                Array(vec![
                    Number(if w <= 0. { size.0 } else { w }),
                    Number(number("height", size.1)),
                ]),
            ]);
            let mut model = Map::from([("id".into(), Text(id.into())), ("worldRect".into(), rect)]);
            let mut args = Map::new();
            let string = |key: &str, fallback: &str| {
                Text(
                    item.get(key)
                        .and_then(JsonValue::as_str)
                        .unwrap_or(fallback)
                        .into(),
                )
            };
            match kind {
                "formula" => {
                    model.insert("latex".into(), string("latex", ""));
                    model.insert("fontSize".into(), Number(number("fontSize", 34.)));
                    model.insert("tintARGB".into(), Number(0xff0f172au32 as f64));
                }
                "text" => {
                    model.insert("text".into(), string("text", ""));
                    model.insert("fontSize".into(), Number(number("fontSize", 30.)));
                    for (key, field, default) in [
                        ("color", "colorARGB", 0xff0f172au32),
                        ("bgColor", "bgColorARGB", 0),
                    ] {
                        model.insert(field.into(), Number(argb(item, key, default)?.into()));
                    }
                }
                "tape" => {
                    model.insert("label".into(), string("label", "点击揭晓"));
                    model.insert(
                        "revealed".into(),
                        Bool(
                            item.get("revealed")
                                .and_then(JsonValue::as_bool)
                                .unwrap_or(false),
                        ),
                    );
                }
                "graph" => {
                    model.insert("title".into(), string("title", "函数图像"));
                    model.insert(
                        "expressions".into(),
                        item.get("expressions")
                            .cloned()
                            .ok_or("missing expressions")?,
                    );
                }
                _ => {
                    let asset_hash = item
                        .get("assetHash")
                        .and_then(JsonValue::as_str)
                        .map(str::to_ascii_lowercase)
                        .filter(|s| is_valid_sha256_hex(s));
                    let key_opt = item.get("blobKey").and_then(JsonValue::as_str);
                    let inlined = key_opt
                        .and_then(|k| blobs.and_then(|v| v.get(k)))
                        .and_then(JsonValue::as_str);

                    let asset_hash = asset_hash.or_else(|| {
                        key_opt
                            .filter(|k| is_valid_sha256_hex(k))
                            .map(str::to_owned)
                    });
                    if let Some(hash) = asset_hash.filter(|_| inlined.is_none()) {
                        model.insert("assetHash".into(), Text(hash));
                        if let Some(count) = item.get("assetByteCount").and_then(JsonValue::as_i64)
                        {
                            model.insert("assetByteCount".into(), Number(count as f64));
                        }
                        model.insert("caption".into(), string("caption", ""));
                        model.insert("fileName".into(), Text(format!("{id}.image")));
                        args.insert("_1".into(), Text(String::new()));
                    } else {
                        let key = key_opt.ok_or("missing image")?;
                        let encoded = inlined.unwrap_or(key);
                        // Many cards may reference one blob. Charge every expansion
                        // before copying it into the Swift overlay.
                        encoded_bytes = encoded_bytes.saturating_add(encoded.len());
                        if encoded_bytes > MAX_OVERLAY_BYTES {
                            return Err("page overlay exceeds 1 MiB".into());
                        }
                        let decoded_len = crate::base64::validate_decoded_len(encoded)?;
                        if decoded_len == 0 {
                            return Err("invalid image".into());
                        }
                        media_bytes = media_bytes.saturating_add(decoded_len);
                        model.insert("caption".into(), string("caption", ""));
                        model.insert("fileName".into(), Text(format!("{id}.image")));
                        args.insert("_1".into(), Text(encoded.into()));
                    }
                }
            }
            for key in [
                "id",
                "x",
                "y",
                "width",
                "height",
                "latex",
                "text",
                "fontSize",
                "color",
                "bgColor",
                "title",
                "expressions",
                "blobKey",
                "assetHash",
                "assetByteCount",
                "caption",
                "label",
                "revealed",
            ] {
                if kind != "formula" || !matches!(key, "bgColor" | "color") {
                    fields.remove(key);
                }
            }
            if !fields.is_empty() {
                extras.insert(format!("{kind}:{id}"), Object(fields));
            }
            args.insert("_0".into(), Object(model));
            cards.push(Object(Map::from([(kind.into(), Object(args))])));
        }
    }
    for key in ["videos", "geogebras"] {
        if let Some(value) = input
            .get(key)
            .filter(|v| v.as_array().is_some_and(|v| !v.is_empty()))
        {
            extras.insert(key.into(), value.clone());
        }
    }
    if !extras.is_empty() {
        overlay.insert(
            "androidExtras".into(),
            Text(Object(extras).to_json_string()),
        );
    }
    overlay.insert("cards".into(), Array(cards));
    overlay.insert("bookmarked".into(), Bool(page.bookmarked));
    page.overlay_json = Object(overlay).to_json_string();
    validate(&page.overlay_json)?;
    Ok(media_bytes)
}

fn validate(raw: &str) -> Result<(), String> {
    if raw.len() > MAX_OVERLAY_BYTES {
        return Err("page overlay exceeds 1 MiB".into());
    }
    Ok(())
}

pub(super) fn export(page: &mut Map) {
    let Some(overlay) = page.get("sfOverlay") else {
        return;
    };
    let Some(cards) = overlay.get("cards").and_then(JsonValue::as_array) else {
        return;
    };
    let mut extra = match overlay
        .get("androidExtras")
        .and_then(JsonValue::as_str)
        .and_then(|s| json::parse(s).ok())
    {
        Some(Object(fields)) => fields,
        _ => Map::new(),
    };
    let mut lists = Map::new();
    for (list, kind) in KINDS {
        let mut items = Vec::new();
        for card in cards {
            let Some(args) = card.get(kind) else {
                continue;
            };
            let Some(model) = args.get("_0") else {
                continue;
            };
            let Some(id) = model.get("id").and_then(JsonValue::as_str) else {
                continue;
            };
            let Some(rect) = model.get("worldRect").and_then(JsonValue::as_array) else {
                continue;
            };
            // Move each extension once. A duplicate id must not multiply a large payload.
            let mut out = match extra.remove(&format!("{kind}:{id}")) {
                Some(Object(fields)) if fields.get("isDeleted") != Some(&Bool(true)) => fields,
                _ => Map::new(),
            };
            for (key, val) in ["x", "y", "width", "height"]
                .into_iter()
                .zip(rect.iter().filter_map(JsonValue::as_array).flatten())
            {
                out.insert(key.into(), val.clone());
            }
            for key in [
                "id",
                "latex",
                "text",
                "fontSize",
                "title",
                "expressions",
                "caption",
                "assetHash",
                "assetByteCount",
                "label",
                "revealed",
            ] {
                if let Some(v) = model.get(key) {
                    out.insert(key.into(), v.clone());
                }
            }
            for (key, field) in [("color", "colorARGB"), ("bgColor", "bgColorARGB")] {
                if let Some(v) = model.get(field).and_then(JsonValue::as_i64) {
                    out.insert(key.into(), Number(v as i32 as f64));
                }
            }
            if let Some(data) = args.get("_1").and_then(JsonValue::as_str) {
                if !data.is_empty() {
                    out.insert("blobKey".into(), Text(data.into()));
                } else if let Some(hash) = model
                    .get("assetHash")
                    .and_then(JsonValue::as_str)
                    .filter(|s| !s.is_empty())
                {
                    out.insert("blobKey".into(), Text(hash.into()));
                }
            } else if let Some(data) = args.get("_1") {
                out.insert("blobKey".into(), data.clone());
            } else if let Some(hash) = model
                .get("assetHash")
                .and_then(JsonValue::as_str)
                .filter(|s| !s.is_empty())
            {
                out.insert("blobKey".into(), Text(hash.into()));
            }
            items.push(Object(out));
        }
        for (key, item) in &extra {
            if let Some((prefix, id)) = key.split_once(':') {
                if prefix == kind
                    && item.get("isDeleted") == Some(&Bool(true))
                    && safe_id(item, "card").ok() == Some(id)
                    && stamp(item).is_ok()
                {
                    items.push(item.clone());
                }
            }
        }
        lists.insert(list.into(), Array(items));
    }
    for key in ["videos", "geogebras"] {
        if let Some(JsonValue::Array(items)) = extra.remove(key) {
            lists.insert(key.into(), Array(items));
        }
    }
    page.extend(lists);
}

#[test]
fn native_overlay_bookmarks_round_trip() {
    let doc = import_for_workspace(r#"{"id":"b","pages":[{"id":"p","sfOverlay":{"cards":[],"bookmarked":true}},{"id":"q","bookmarked":false,"sfOverlay":{"cards":[],"bookmarked":true}}]}"#).unwrap();
    let round = import_for_workspace(&export_mathnote_v2(&doc)).unwrap();
    assert!(round.pages[0].bookmarked);
    assert!(!round.pages[1].bookmarked);
    assert_eq!(
        json::parse(&round.pages[1].overlay_json)
            .unwrap()
            .get("bookmarked")
            .unwrap()
            .as_bool(),
        Some(false)
    );
}

#[test]
fn android_cards_survive_workspace_conversion() {
    let raw = r#"{"id":"b","pages":[{"id":"p","bookmarked":true,"formulas":[{"id":"f","latex":"x^2","x":11,"y":22}],"texts":[{"id":"t","text":"abc","color":-1}],"graphs":[{"id":"g","expressions":["exp(x)"]}],"tapes":[{"id":"cover","revealed":true}],"images":[{"id":"i","blobKey":"AQID"}]}]}"#;
    let doc = import_for_workspace(raw).unwrap();
    let mut page = doc.pages[0].clone();
    page.formulas.clear();
    let exported = page_to_json(&page);
    for (list, _) in KINDS {
        assert_eq!(exported.get(list).unwrap().as_array().unwrap().len(), 1);
    }
    assert!(page.bookmarked);
    assert_eq!(
        exported.get("texts").unwrap().as_array().unwrap()[0]
            .get("color")
            .unwrap()
            .as_i64(),
        Some(-1)
    );
}

#[test]
fn externalized_image_asset_hash_round_trips() {
    let hash = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    let raw = format!(
        r#"{{"id":"b","pages":[{{"id":"p","images":[{{"id":"img1","assetHash":"{hash}","assetByteCount":4096,"caption":"slide"}}]}}],"media_blobs":{{}}}}"#
    );
    let doc = import_for_workspace(&raw).unwrap();
    let overlay = json::parse(&doc.pages[0].overlay_json).unwrap();
    let image = &overlay.get("cards").unwrap().as_array().unwrap()[0]
        .get("image")
        .unwrap();
    assert_eq!(
        image.get("_0").unwrap().get("assetHash").unwrap().as_str(),
        Some(hash)
    );
    assert_eq!(image.get("_1").unwrap().as_str(), Some(""));

    let exported = page_to_json(&doc.pages[0]);
    let exported_img = &exported.get("images").unwrap().as_array().unwrap()[0];
    assert_eq!(exported_img.get("blobKey").unwrap().as_str(), Some(hash));
    assert_eq!(exported_img.get("assetHash").unwrap().as_str(), Some(hash));
    assert_eq!(
        exported_img.get("assetByteCount").unwrap().as_i64(),
        Some(4096)
    );
}

#[test]
fn native_externalized_sfoverlay_exports_blob_key_from_asset_hash() {
    let hash = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210";
    let raw = format!(
        r#"{{"id":"b","pages":[{{"id":"p","sfOverlay":{{"cards":[{{"image":{{"_0":{{"id":"img2","worldRect":[[0,0],[400,300]],"fileName":"s.png","caption":"cap","assetHash":"{hash}","assetByteCount":2048}},"_1":""}}}}]}}}}]}}"#
    );
    let doc = import_for_workspace(&raw).unwrap();
    let exported = page_to_json(&doc.pages[0]);
    let exported_img = &exported.get("images").unwrap().as_array().unwrap()[0];
    assert_eq!(exported_img.get("blobKey").unwrap().as_str(), Some(hash));
}

#[test]
fn repeated_blob_references_are_charged_before_expansion() {
    let blob = "AQID".repeat(MAX_OVERLAY_BYTES / 8 + 1);
    let raw = format!(
        r#"{{"id":"b","pages":[{{"id":"p","images":[{{"id":"a","blobKey":"one"}},{{"id":"b","blobKey":"one"}}]}}],"media_blobs":{{"one":"{blob}"}}}}"#
    );
    assert!(import_for_workspace(&raw).unwrap_err().contains("1 MiB"));
}

#[test]
fn overlay_ids_and_android_tombstones() {
    let unsafe_id = r#"{"id":"b","pages":[{"id":"p","sfOverlay":{"cards":[{"text":{"_0":{"id":"../bad"}}}]}}]}"#;
    assert!(import_for_workspace(unsafe_id).is_err());
    let raw = r#"{"id":"b","pages":[{"id":"p","formulas":[{"id":"f","bgColor":-123,"latex":"x","version":3},{"id":"old","isDeleted":true,"version":4}]}]}"#;
    let mut doc = import_for_workspace(raw).unwrap();
    doc.pages[0].formulas.clear();
    let page = page_to_json(&doc.pages[0]);
    let formulas = page.get("formulas").unwrap().as_array().unwrap();
    assert_eq!(formulas.len(), 2);
    assert_eq!(formulas[0].get("bgColor").unwrap().as_i64(), Some(-123));
    assert_eq!(formulas[1].get("isDeleted").unwrap().as_bool(), Some(true));
    assert_eq!(formulas[1].get("version").unwrap().as_i64(), Some(4));
}
