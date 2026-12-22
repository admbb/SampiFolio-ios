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
        if view_w <= 0.0 || view_h <= 0.0 || !zoom.is_finite() || zoom <= 0.0 {
            return None;
        }
        Some(Self {
            cx: (view_w * 0.5 - offset_x) / zoom,
            cy: (view_h * 0.5 - offset_y) / zoom,
            vw: view_w / zoom,
            vh: view_h / zoom,
        })
    }

    pub fn to_transform(
        self,
        view_w: f32,
        view_h: f32,
        min_zoom: f32,
        max_zoom: f32,
    ) -> Option<(f32, f32, f32)> {
        if self.vw <= 0.01 || self.vh <= 0.01 || view_w <= 0.0 || view_h <= 0.0 {
            return None;
        }
        let scale = (view_w / self.vw)
            .min(view_h / self.vh)
            .clamp(min_zoom, max_zoom);
        let ox = view_w * 0.5 - self.cx * scale;
        let oy = view_h * 0.5 - self.cy * scale;
        if ox.is_finite() && oy.is_finite() {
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
                if !is_safe_id(&s.id) {
                    return Err("unsafe stroke id".into());
                }
                m.insert("kind".into(), JsonValue::String("strokes".into()));
                m.insert("value".into(), stroke_to_json(s));
            }
            CollabChangePayload::Formula(f) => {
                if !is_safe_id(&f.id) {
                    return Err("unsafe formula id".into());
                }
                m.insert("kind".into(), JsonValue::String("formulas".into()));
                m.insert("value".into(), formula_to_json(f));
            }
        }
        Ok(JsonValue::Object(m).to_json_string())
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
            _ => return Err(format!("unsupported collab kind: {kind}")),
        };
        Ok(Self { page_id, payload })
    }
}
