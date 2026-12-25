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
const MAX_SINGLE_MEDIA_BYTES: usize = 8 * 1024 * 1024;
const MAX_SINGLE_MEDIA_BASE64: usize = 11_184_812;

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
    let mut overlay = json::parse(&page.overlay_json)?
        .as_object()
        .cloned()
        .ok_or("invalid overlay")?;
    // A native card array is authoritative, including an intentional empty list.
    if let Some(value) = input.get("sfOverlay").and_then(|v| v.get("cards")) {
        let cards = value.as_array().ok_or("invalid overlay cards")?;
        if cards.len() > 512 {
            return Err("too many cards".into());
        }
        let mut inline_media_bytes = 0usize;
        for card in cards {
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
    for (list, kind) in KINDS {
        let Some(items) = input.get(list).and_then(JsonValue::as_array) else {
            continue;
        };
        for item in items {
            if item.get("isDeleted").and_then(JsonValue::as_bool) == Some(true) {
                continue;
            }
            let mut fields = item.as_object().cloned().ok_or("invalid card")?;
            let id = item
                .get("id")
                .and_then(JsonValue::as_str)
                .filter(|s| is_safe_id(s))
                .ok_or("invalid card id")?;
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
                        model.insert(
                            field.into(),
                            Number(number(key, default as f64) as i64 as u32 as f64),
                        );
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
                        if encoded.len() > MAX_SINGLE_MEDIA_BASE64 {
                            return Err("invalid image".into());
                        }
                        let decoded_len = crate::base64::validate_decoded_len(encoded)?;
                        if decoded_len == 0 || decoded_len > MAX_SINGLE_MEDIA_BYTES {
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
                fields.remove(key);
            }
            if !fields.is_empty() {
                extras.insert(format!("{kind}:{id}"), Object(fields));
            }
            args.insert("_0".into(), Object(model));
            cards.push(Object(Map::from([(kind.into(), Object(args))])));
            if cards.len() > 512 {
                return Err("too many cards".into());
            }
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
    if raw.len() > 1_048_576 {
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
    let extra = overlay
        .get("androidExtras")
        .and_then(JsonValue::as_str)
        .and_then(|s| json::parse(s).ok())
        .unwrap_or(JsonValue::Null);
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
            let mut out = extra
                .get(&format!("{kind}:{id}"))
                .and_then(JsonValue::as_object)
                .cloned()
                .unwrap_or_default();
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
        lists.insert(list.into(), Array(items));
    }
    for key in ["videos", "geogebras"] {
        if let Some(JsonValue::Array(items)) = extra.get(key) {
            lists.insert(key.into(), Array(items.clone()));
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
