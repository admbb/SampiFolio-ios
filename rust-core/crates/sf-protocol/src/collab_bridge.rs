//! Wire bridge mapping CRDT operations to Android `CollabProtocol` (TCP 8787 / mDNS).

use std::collections::BTreeMap;

use crate::crdt::OpId;
use crate::json::{self, JsonValue};
use crate::mathnote_v2::{
    formula_from_json, formula_to_json, is_safe_id, stroke_from_json, stroke_to_json,
};
use crate::model::{FormulaCard, InkStroke};

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Debug)]
pub struct CollabStamp {
    pub version: i64,
    pub nonce: i32,
}

impl From<OpId> for CollabStamp {
    fn from(op: OpId) -> Self {
        let (version, nonce) = op.to_collab_stamp();
        Self { version, nonce }
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct ViewportSync {
    pub cx: f32,
    pub cy: f32,
    pub vw: f32,
    pub vh: f32,
}

impl ViewportSync {
    pub fn from_transform(
        view_w: f32,
        view_h: f32,
        zoom: f32,
        offset_x: f32,
        offset_y: f32,
    ) -> Option<Self> {
        if ![view_w, view_h, zoom]
            .iter()
            .all(|v| v.is_finite() && *v > 0.)
        {
            return None;
        }
        let viewport = Self {
            cx: (view_w * 0.5 - offset_x) / zoom,
            cy: (view_h * 0.5 - offset_y) / zoom,
            vw: view_w / zoom,
            vh: view_h / zoom,
        };
        viewport.is_valid().then_some(viewport)
    }

    fn is_valid(self) -> bool {
        self.cx.is_finite()
            && self.cy.is_finite()
            && self.vw.is_finite()
            && self.vh.is_finite()
            && self.vw > 0.01
            && self.vh > 0.01
    }

    pub fn to_transform(
        self,
        view_w: f32,
        view_h: f32,
        min_zoom: f32,
        max_zoom: f32,
    ) -> Option<(f32, f32, f32)> {
        if !self.is_valid()
            || ![view_w, view_h, max_zoom]
                .iter()
                .all(|v| v.is_finite() && *v > 0.)
            || !(0.0..=max_zoom).contains(&min_zoom)
        {
            return None;
        }
        let scale = (view_w / self.vw)
            .min(view_h / self.vh)
            .clamp(min_zoom, max_zoom);
        let ox = view_w * 0.5 - self.cx * scale;
        let oy = view_h * 0.5 - self.cy * scale;
        if scale > 0. && ox.is_finite() && oy.is_finite() {
            Some((scale, ox, oy))
        } else {
            None
        }
    }
}

pub enum CollabChangePayload {
    Stroke(InkStroke),
    Formula(FormulaCard),
}

pub struct CollabChange {
    pub page_id: String,
    pub payload: CollabChangePayload,
}

impl CollabChange {
    pub fn encode_json(&self) -> Result<String, String> {
        if !is_safe_id(&self.page_id) {
            return Err("unsafe page id".into());
        }
        let mut m = BTreeMap::new();
        m.insert("page".into(), JsonValue::String(self.page_id.clone()));
        match &self.payload {
            CollabChangePayload::Stroke(s) => {
                crate::mathnote_v2::validate_stroke(s)?;
                // Envelope, stroke fields and point array, then each point object
                // plus four required numbers and the optional resolved radius.
                let nodes =
                    19 + 5 * s.points.len() + s.points.iter().filter(|p| p.half_width > 0.).count();
                if nodes > json::MAX_JSON_NODES {
                    return Err("collab stroke exceeds JSON node limit".into());
                }
                m.insert("kind".into(), JsonValue::String("strokes".into()));
                m.insert("value".into(), stroke_to_json(s));
            }
            CollabChangePayload::Formula(f) => {
                crate::mathnote_v2::validate_formula(f)?;
                if f.latex.len() > json::MAX_JSON_BYTES
                    || (f.latex.len() > json::MAX_JSON_BYTES / 6
                        && f.latex
                            .bytes()
                            .map(|b| match b {
                                b'"' | b'\\' | b'\n' | b'\r' | b'\t' | 8 | 12 => 2,
                                0..=31 => 6,
                                _ => 1,
                            })
                            .sum::<usize>()
                            > json::MAX_JSON_BYTES)
                {
                    return Err("collab formula exceeds size limit".into());
                }
                m.insert("kind".into(), JsonValue::String("formulas".into()));
                m.insert("value".into(), formula_to_json(f));
            }
        }
        let encoded = JsonValue::Object(m).to_json_string();
        if encoded.len() > json::MAX_JSON_BYTES {
            return Err("collab payload exceeds size limit".into());
        }
        Ok(encoded)
    }

    pub fn decode_json(raw: &str) -> Result<Self, String> {
        let v = json::parse(raw)?;
        let page_id = v
            .get("page")
            .and_then(|x| x.as_str())
            .ok_or("missing page")?
            .to_string();
        if !is_safe_id(&page_id) {
            return Err("unsafe page id".into());
        }
        let kind = v
            .get("kind")
            .and_then(|x| x.as_str())
            .ok_or("missing kind")?;
        let body = v.get("value").ok_or("missing value")?;
        let payload = match kind {
            "strokes" => CollabChangePayload::Stroke(stroke_from_json(body)?),
            "formulas" => CollabChangePayload::Formula(formula_from_json(body)?),
            _ => return Err("unsupported collab kind".into()),
        };
        Ok(Self { page_id, payload })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn viewport_round_trip_and_invalid_transforms() {
        let v = ViewportSync::from_transform(400., 600., 2., -10., 20.).unwrap();
        assert_eq!(v.to_transform(400., 600., 0.1, 4.), Some((2., -10., 20.)));
        for (lo, hi) in [(2., 1.), (f32::NAN, 2.), (0., f32::NAN), (-1., 1.)] {
            assert!(v.to_transform(400., 600., lo, hi).is_none());
        }
        for bad in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            assert!(ViewportSync::from_transform(400., 600., 1., bad, 0.).is_none());
            assert!(ViewportSync { vw: bad, ..v }
                .to_transform(400., 600., 0., 2.)
                .is_none());
        }
        assert!(ViewportSync::from_transform(f32::MAX, 600., 0.1, 0., 0.).is_none());
    }

    #[test]
    fn changes_validate_both_wire_directions() {
        let wrap =
            |kind: &str, value: &str| format!(r#"{{"page":"p","kind":"{kind}","value":{value}}}"#);
        for kind in ["strokes", "formulas"] {
            for value in [
                r#"{"id":"../x"}"#,
                r#"{"id":"s","version":-1}"#,
                r#"{"id":"s","version":1.5}"#,
                r#"{"id":"s","version":9007199254740991}"#,
                r#"{"id":"s","versionNonce":2147483648}"#,
                r#"{"id":"s","versionNonce":-1}"#,
            ] {
                assert!(
                    CollabChange::decode_json(&wrap(kind, value)).is_err(),
                    "{kind} {value}"
                );
            }
            let raw = wrap(
                kind,
                r#"{"id":"s","version":9007199254740990,"versionNonce":2147483647,"isDeleted":true}"#,
            );
            let mut change = CollabChange::decode_json(&raw).unwrap();
            let json = change.encode_json().unwrap();
            assert!(json.contains(r#""version":9007199254740990"#));
            assert!(json.contains(r#""versionNonce":2147483647"#));
            assert!(json.contains(r#""isDeleted":true"#));
            assert!(CollabChange::decode_json(&json).is_ok());
            match &mut change.payload {
                CollabChangePayload::Stroke(s) => s.width = f32::NAN,
                CollabChangePayload::Formula(f) => f.x = f32::INFINITY,
            }
            assert!(change.encode_json().is_err());
        }
    }
}
