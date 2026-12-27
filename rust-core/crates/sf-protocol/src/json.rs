//! Minimal RFC 8259 compliant JSON parser and serializer (zero external dependencies).

use std::collections::BTreeMap;

#[derive(Clone, Debug, PartialEq)]
pub enum JsonValue {
    Null,
    Bool(bool),
    Number(f64),
    String(String),
    Array(Vec<JsonValue>),
    Object(BTreeMap<String, JsonValue>),
}

impl JsonValue {
    pub fn as_str(&self) -> Option<&str> {
        match self {
            JsonValue::String(s) => Some(s.as_str()),
            _ => None,
        }
    }

    pub fn as_f64(&self) -> Option<f64> {
        match self {
            JsonValue::Number(n) => Some(*n),
            _ => None,
        }
    }

    pub fn as_i64(&self) -> Option<i64> {
        let n = self.as_f64()?;
        // i64::MAX rounds up to 2^63 as an f64, so the upper bound is exclusive.
        (n.fract() == 0. && n >= i64::MIN as f64 && n < -(i64::MIN as f64)).then_some(n as i64)
    }

    pub fn as_bool(&self) -> Option<bool> {
        match self {
            JsonValue::Bool(b) => Some(*b),
            _ => None,
        }
    }

    pub fn as_array(&self) -> Option<&[JsonValue]> {
        match self {
            JsonValue::Array(a) => Some(a.as_slice()),
            _ => None,
        }
    }

    pub fn as_object(&self) -> Option<&BTreeMap<String, JsonValue>> {
        match self {
            JsonValue::Object(o) => Some(o),
            _ => None,
        }
    }

    pub fn get(&self, key: &str) -> Option<&JsonValue> {
        self.as_object()?.get(key)
    }

    pub fn to_json_string(&self) -> String {
        let mut out = String::new();
        self.write_to(&mut out);
        out
    }

    pub(crate) fn write_to(&self, out: &mut String) {
        match self {
            JsonValue::Null => out.push_str("null"),
            JsonValue::Bool(b) => out.push_str(if *b { "true" } else { "false" }),
            JsonValue::Number(n) => {
                if n.is_finite() {
                    if n.fract() == 0.0 && n.abs() < 9_007_199_254_740_991.0 {
                        out.push_str(&format!("{}", *n as i64));
                    } else {
                        out.push_str(&format!("{n}"));
                    }
                } else {
                    out.push('0');
                }
            }
            JsonValue::String(s) => write_escaped_string(s, out),
            JsonValue::Array(arr) => {
                out.push('[');
                for (i, v) in arr.iter().enumerate() {
                    if i > 0 {
                        out.push(',');
                    }
                    v.write_to(out);
                }
                out.push(']');
            }
            JsonValue::Object(map) => {
                out.push('{');
                for (i, (k, v)) in map.iter().enumerate() {
                    if i > 0 {
                        out.push(',');
                    }
                    write_escaped_string(k, out);
                    out.push(':');
                    v.write_to(out);
                }
                out.push('}');
            }
        }
    }
}

fn write_escaped_string(s: &str, out: &mut String) {
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0c}' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
}

pub const MAX_JSON_BYTES: usize = 32 * 1024 * 1024;
pub const MAX_JSON_NODES: usize = 500_000;

pub fn parse(input: &str) -> Result<JsonValue, String> {
    if input.len() > MAX_JSON_BYTES {
        return Err("JSON payload exceeds maximum allowed size".into());
    }
    let mut parser = Parser {
        bytes: input.as_bytes(),
        pos: 0,
        node_count: 0,
    };
    let val = parser.parse_value(0)?;
    parser.skip_ws();
    if parser.pos != parser.bytes.len() {
        return Err(format!("trailing bytes at offset {}", parser.pos));
    }
    Ok(val)
}

/// Parses a root JSON object while streaming elements of a designated top-level array key (`stream_key`,
/// e.g. `"pages"`) one element at a time so multi-hundred-page documents never materialize all page ASTs at once.
pub fn parse_object_streaming_array<F>(
    input: &str,
    max_bytes: usize,
    stream_key: &str,
    mut on_element: F,
) -> Result<(BTreeMap<String, JsonValue>, bool), String>
where
    F: FnMut(&BTreeMap<String, JsonValue>, JsonValue) -> Result<(), String>,
{
    if input.len() > max_bytes {
        return Err("JSON payload exceeds maximum allowed size".into());
    }
    let mut parser = Parser {
        bytes: input.as_bytes(),
        pos: 0,
        node_count: 0,
    };
    parser.skip_ws();
    parser.expect(b'{')?;
    let mut root = BTreeMap::new();
    let mut stream_span: Option<(usize, usize)> = None;
    parser.skip_ws();
    if parser.peek() == Some(b'}') {
        parser.pos += 1;
    } else {
        loop {
            parser.skip_ws();
            let key = parser.parse_string()?;
            parser.skip_ws();
            parser.expect(b':')?;
            if key == stream_key {
                if stream_span.is_some() {
                    return Err("duplicate streamed array".into());
                }
                parser.skip_ws();
                let start = parser.pos;
                parser.skip_value(1)?;
                stream_span = Some((start, parser.pos));
            } else {
                let val = parser.parse_value(1)?;
                if root.insert(key, val).is_some() {
                    return Err("duplicate JSON key".into());
                }
            }
            parser.skip_ws();
            match parser.peek() {
                Some(b',') => parser.pos += 1,
                Some(b'}') => {
                    parser.pos += 1;
                    break;
                }
                _ => return Err("expected ',' or '}'".into()),
            }
        }
    }
    parser.skip_ws();
    if parser.pos != parser.bytes.len() {
        return Err(format!("trailing bytes at offset {}", parser.pos));
    }

    let Some((start, end)) = stream_span else {
        return Ok((root, false));
    };
    let mut arr_parser = Parser {
        bytes: &input.as_bytes()[start..end],
        pos: 0,
        node_count: 0,
    };
    arr_parser.skip_ws();
    arr_parser.expect(b'[')?;
    arr_parser.skip_ws();
    if arr_parser.peek() == Some(b']') {
        return Ok((root, true));
    }
    loop {
        arr_parser.node_count = 0;
        let item = arr_parser.parse_value(1)?;
        on_element(&root, item)?;
        arr_parser.skip_ws();
        match arr_parser.peek() {
            Some(b',') => arr_parser.pos += 1,
            Some(b']') => break,
            _ => return Err("expected ',' or ']'".into()),
        }
    }
    Ok((root, true))
}

const MAX_DEPTH: usize = 64;

struct Parser<'a> {
    bytes: &'a [u8],
    pos: usize,
    node_count: usize,
}

impl<'a> Parser<'a> {
    fn skip_ws(&mut self) {
        while self.pos < self.bytes.len() {
            match self.bytes[self.pos] {
                b' ' | b'\t' | b'\r' | b'\n' => self.pos += 1,
                _ => break,
            }
        }
    }

    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }

    fn expect(&mut self, expected: u8) -> Result<(), String> {
        match self.peek() {
            Some(b) if b == expected => {
                self.pos += 1;
                Ok(())
            }
            _ => Err(format!("expected '{}' at {}", expected as char, self.pos)),
        }
    }

    fn parse_value(&mut self, depth: usize) -> Result<JsonValue, String> {
        if depth > MAX_DEPTH {
            return Err("JSON nesting depth exceeded".into());
        }
        self.node_count += 1;
        if self.node_count > MAX_JSON_NODES {
            return Err("JSON node limit exceeded".into());
        }
        self.skip_ws();
        match self.peek().ok_or("unexpected EOF")? {
            b'n' => {
                self.consume_lit(b"null")?;
                Ok(JsonValue::Null)
            }
            b't' => {
                self.consume_lit(b"true")?;
                Ok(JsonValue::Bool(true))
            }
            b'f' => {
                self.consume_lit(b"false")?;
                Ok(JsonValue::Bool(false))
            }
            b'"' => Ok(JsonValue::String(self.parse_string()?)),
            b'[' => self.parse_array(depth + 1),
            b'{' => self.parse_object(depth + 1),
            b'-' | b'0'..=b'9' => self.parse_number(),
            c => Err(format!("unexpected byte {} at {}", c, self.pos)),
        }
    }

    fn consume_lit(&mut self, lit: &[u8]) -> Result<(), String> {
        if self.bytes[self.pos..].starts_with(lit) {
            self.pos += lit.len();
            Ok(())
        } else {
            Err(format!("invalid literal at {}", self.pos))
        }
    }

    fn parse_string(&mut self) -> Result<String, String> {
        self.expect(b'"')?;
        let mut out = String::new();
        while let Some(b) = self.peek() {
            self.pos += 1;
            match b {
                b'"' => return Ok(out),
                b'\\' => {
                    let esc = self.peek().ok_or("unterminated escape")?;
                    self.pos += 1;
                    match esc {
                        b'"' => out.push('"'),
                        b'\\' => out.push('\\'),
                        b'/' => out.push('/'),
                        b'b' => out.push('\u{08}'),
                        b'f' => out.push('\u{0c}'),
                        b'n' => out.push('\n'),
                        b'r' => out.push('\r'),
                        b't' => out.push('\t'),
                        b'u' => {
                            let code = self.parse_hex4()?;
                            if (0xD800..=0xDBFF).contains(&code) {
                                if self.bytes[self.pos..].starts_with(b"\\u") {
                                    self.pos += 2;
                                    let low = self.parse_hex4()?;
                                    if !(0xDC00..=0xDFFF).contains(&low) {
                                        return Err("invalid low surrogate".into());
                                    }
                                    let scalar = 0x10000
                                        + (((code - 0xD800) as u32) << 10)
                                        + ((low - 0xDC00) as u32);
                                    if let Some(ch) = char::from_u32(scalar) {
                                        out.push(ch);
                                    }
                                } else {
                                    return Err("missing low surrogate".into());
                                }
                            } else if (0xDC00..=0xDFFF).contains(&code) {
                                return Err("unexpected low surrogate".into());
                            } else if let Some(ch) = char::from_u32(code as u32) {
                                out.push(ch);
                            }
                        }
                        _ => return Err("invalid escape sequence".into()),
                    }
                }
                c if c < 0x20 => {
                    return Err(format!(
                        "unescaped control character 0x{c:02x} in JSON string"
                    ));
                }
                c if c < 0x80 => out.push(c as char),
                _ => {
                    // Decode UTF-8 multi-byte sequence starting at self.pos - 1.
                    let start = self.pos - 1;
                    let remaining = &self.bytes[start..];
                    let width = if b & 0xE0 == 0xC0 {
                        2
                    } else if b & 0xF0 == 0xE0 {
                        3
                    } else if b & 0xF8 == 0xF0 {
                        4
                    } else {
                        return Err("invalid utf8 byte".into());
                    };
                    if remaining.len() < width {
                        return Err("truncated utf8 sequence".into());
                    }
                    let s =
                        core::str::from_utf8(&remaining[..width]).map_err(|_| "invalid utf8")?;
                    out.push_str(s);
                    self.pos = start + width;
                }
            }
        }
        Err("unterminated string".into())
    }

    fn parse_hex4(&mut self) -> Result<u16, String> {
        if self.pos + 4 > self.bytes.len() {
            return Err("truncated unicode escape".into());
        }
        let s = core::str::from_utf8(&self.bytes[self.pos..self.pos + 4])
            .map_err(|_| "invalid unicode escape")?;
        self.pos += 4;
        if !s.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err("invalid hex escape".into());
        }
        u16::from_str_radix(s, 16).map_err(|_| "invalid hex escape".into())
    }

    fn digits(&mut self) -> Result<(), String> {
        let start = self.pos;
        while matches!(self.peek(), Some(b'0'..=b'9')) {
            self.pos += 1;
        }
        if self.pos == start {
            return Err(format!("expected digit at {}", self.pos));
        }
        Ok(())
    }

    fn parse_number(&mut self) -> Result<JsonValue, String> {
        let start = self.pos;
        if self.peek() == Some(b'-') {
            self.pos += 1;
        }
        if self.peek() == Some(b'0') {
            self.pos += 1;
        } else {
            self.digits()?;
        }
        if self.peek() == Some(b'.') {
            self.pos += 1;
            self.digits()?;
        }
        if matches!(self.peek(), Some(b'e' | b'E')) {
            self.pos += 1;
            if matches!(self.peek(), Some(b'+' | b'-')) {
                self.pos += 1;
            }
            self.digits()?;
        }
        let slice =
            core::str::from_utf8(&self.bytes[start..self.pos]).map_err(|_| "invalid number")?;
        let n = slice.parse::<f64>().map_err(|_| "invalid float")?;
        if !n.is_finite() {
            return Err("JSON number out of range".into());
        }
        Ok(JsonValue::Number(n))
    }

    fn parse_array(&mut self, depth: usize) -> Result<JsonValue, String> {
        self.expect(b'[')?;
        let mut items = Vec::new();
        self.skip_ws();
        if self.peek() == Some(b']') {
            self.pos += 1;
            return Ok(JsonValue::Array(items));
        }
        loop {
            items.push(self.parse_value(depth)?);
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b']') => {
                    self.pos += 1;
                    return Ok(JsonValue::Array(items));
                }
                _ => return Err("expected ',' or ']'".into()),
            }
        }
    }

    fn parse_object(&mut self, depth: usize) -> Result<JsonValue, String> {
        self.expect(b'{')?;
        let mut map = BTreeMap::new();
        self.skip_ws();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            return Ok(JsonValue::Object(map));
        }
        loop {
            self.skip_ws();
            let key = self.parse_string()?;
            self.skip_ws();
            self.expect(b':')?;
            let val = self.parse_value(depth)?;
            if map.insert(key, val).is_some() {
                return Err("duplicate JSON key".into());
            }
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b'}') => {
                    self.pos += 1;
                    return Ok(JsonValue::Object(map));
                }
                _ => return Err("expected ',' or '}'".into()),
            }
        }
    }

    fn skip_value(&mut self, depth: usize) -> Result<(), String> {
        if depth > MAX_DEPTH {
            return Err("JSON nesting depth exceeded".into());
        }
        self.skip_ws();
        match self.peek().ok_or("unexpected EOF")? {
            b'n' => self.consume_lit(b"null"),
            b't' => self.consume_lit(b"true"),
            b'f' => self.consume_lit(b"false"),
            b'"' => self.skip_string(),
            b'-' | b'0'..=b'9' => self.parse_number().map(|_| ()),
            b'[' => {
                self.pos += 1;
                self.skip_ws();
                if self.peek() == Some(b']') {
                    self.pos += 1;
                    return Ok(());
                }
                loop {
                    self.skip_value(depth + 1)?;
                    self.skip_ws();
                    match self.peek() {
                        Some(b',') => self.pos += 1,
                        Some(b']') => {
                            self.pos += 1;
                            return Ok(());
                        }
                        _ => return Err("expected ',' or ']'".into()),
                    }
                }
            }
            b'{' => {
                self.pos += 1;
                self.skip_ws();
                if self.peek() == Some(b'}') {
                    self.pos += 1;
                    return Ok(());
                }
                loop {
                    self.skip_ws();
                    self.skip_string()?;
                    self.skip_ws();
                    self.expect(b':')?;
                    self.skip_value(depth + 1)?;
                    self.skip_ws();
                    match self.peek() {
                        Some(b',') => self.pos += 1,
                        Some(b'}') => {
                            self.pos += 1;
                            return Ok(());
                        }
                        _ => return Err("expected ',' or '}'".into()),
                    }
                }
            }
            c => Err(format!("unexpected byte {} at {}", c, self.pos)),
        }
    }

    fn skip_string(&mut self) -> Result<(), String> {
        self.expect(b'"')?;
        while let Some(b) = self.peek() {
            self.pos += 1;
            match b {
                b'"' => return Ok(()),
                b'\\' => {
                    let esc = self.peek().ok_or("unterminated escape")?;
                    self.pos += 1;
                    match esc {
                        b'"' | b'\\' | b'/' | b'b' | b'f' | b'n' | b'r' | b't' => {}
                        b'u' => {
                            let code = self.parse_hex4()?;
                            if (0xD800..=0xDBFF).contains(&code) {
                                if self.bytes[self.pos..].starts_with(b"\\u") {
                                    self.pos += 2;
                                    let low = self.parse_hex4()?;
                                    if !(0xDC00..=0xDFFF).contains(&low) {
                                        return Err("invalid low surrogate".into());
                                    }
                                } else {
                                    return Err("missing low surrogate".into());
                                }
                            } else if (0xDC00..=0xDFFF).contains(&code) {
                                return Err("unexpected low surrogate".into());
                            }
                        }
                        _ => return Err("invalid escape sequence".into()),
                    }
                }
                c if c < 0x20 => {
                    return Err(format!(
                        "unescaped control character 0x{c:02x} in JSON string"
                    ));
                }
                c if c < 0x80 => {}
                _ => {
                    let start = self.pos - 1;
                    let remaining = &self.bytes[start..];
                    let width = if b & 0xE0 == 0xC0 {
                        2
                    } else if b & 0xF0 == 0xE0 {
                        3
                    } else if b & 0xF8 == 0xF0 {
                        4
                    } else {
                        return Err("invalid utf8 byte".into());
                    };
                    if remaining.len() < width {
                        return Err("truncated utf8 sequence".into());
                    }
                    core::str::from_utf8(&remaining[..width]).map_err(|_| "invalid utf8")?;
                    self.pos = start + width;
                }
            }
        }
        Err("unterminated string".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strict_numbers_unicode_and_duplicate_keys() {
        for invalid in [
            "01",
            "-01",
            "-.1",
            "1.",
            "1.e2",
            "1e-",
            "1e999",
            r#""\u+123""#,
            r#"{"id":"a","\u0069d":"b"}"#,
        ] {
            assert!(parse(invalid).is_err(), "{invalid}");
            let doc = format!(r#"{{"pages":[{invalid}]}}"#);
            assert!(parse_object_streaming_array(&doc, 1024, "pages", |_, _| Ok(())).is_err());
        }
        for invalid in [
            r#"{"pages":[],"pages":[]}"#,
            r#"{"id":0,"id":1,"pages":[]}"#,
        ] {
            assert!(parse_object_streaming_array(invalid, 1024, "pages", |_, _| Ok(())).is_err());
        }
        assert_eq!(parse("-0.15E+3").unwrap().as_i64(), Some(-150));
        for n in [0.5, f64::NAN, f64::INFINITY, 2f64.powi(63)] {
            assert_eq!(JsonValue::Number(n).as_i64(), None);
        }
    }

    #[test]
    fn streaming_depth_errors_and_callback_cancellation_are_propagated() {
        let nested = "[".repeat(MAX_DEPTH + 1) + "0" + &"]".repeat(MAX_DEPTH + 1);
        assert!(parse(&nested).is_err());
        let raw = format!(r#"{{"pages":[0,{nested}]}}"#);
        let mut calls = 0;
        assert!(parse_object_streaming_array(&raw, 1024, "pages", |_, _| {
            calls += 1;
            Ok(())
        })
        .is_err());
        assert_eq!(calls, 0);
        let result = parse_object_streaming_array(r#"{"pages":[1,2,3]}"#, 1024, "pages", |_, _| {
            calls += 1;
            Err("stop".into())
        });
        assert_eq!(result.unwrap_err(), "stop");
        assert_eq!(calls, 1);
    }

    #[test]
    fn rejects_invalid_surrogate_pairs() {
        assert!(parse(r#""\uD800\u0041""#).is_err());
        assert!(parse(r#""\uD800""#).is_err());
        assert!(parse(r#""\uDC00""#).is_err());
    }

    #[test]
    fn json_unicode_and_round_trip() {
        let src = r#"{"title":"数学讲义","ok":true,"nums":[1,-2.5,3],"sym":"α²+β²"}"#;
        let v = parse(src).unwrap();
        assert_eq!(v.get("title").unwrap().as_str(), Some("数学讲义"));
        assert_eq!(v.get("ok").unwrap().as_bool(), Some(true));
        let re = parse(&v.to_json_string()).unwrap();
        assert_eq!(v, re);
    }

    #[test]
    fn json_rejects_unescaped_control_char() {
        assert!(parse("\"bad\nline\"").is_err());
        assert!(parse("\"bad\x07bell\"").is_err());
        assert!(parse("\"good\\nline\"").is_ok());
    }
}
