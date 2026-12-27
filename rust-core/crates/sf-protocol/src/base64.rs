//! Pure-std RFC 4648 Base64 codec supporting both standard (`+/`) and URL-safe (`-_`, padded or unpadded).

const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

pub fn encode(input: &[u8]) -> String {
    let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
    for chunk in input.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let triple = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((triple >> 18) & 0x3f) as usize] as char);
        out.push(TABLE[((triple >> 12) & 0x3f) as usize] as char);
        if chunk.len() > 1 {
            out.push(TABLE[((triple >> 6) & 0x3f) as usize] as char);
        } else {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(TABLE[(triple & 0x3f) as usize] as char);
        } else {
            out.push('=');
        }
    }
    out
}

fn val(c: u8) -> Option<u8> {
    match c {
        b'A'..=b'Z' => Some(c - b'A'),
        b'a'..=b'z' => Some(c - b'a' + 26),
        b'0'..=b'9' => Some(c - b'0' + 52),
        b'+' | b'-' => Some(62),
        b'/' | b'_' => Some(63),
        _ => None,
    }
}

pub fn decode(input: &str) -> Result<Vec<u8>, String> {
    // Share padding rules with the allocation-free import preflight. A rolling
    // accumulator avoids a second copy of a potentially large media string.
    let len = validate_decoded_len(input)?;
    let mut out = Vec::with_capacity(len);
    let mut bits = 0u16;
    let mut available = 0;
    for b in input.bytes().filter_map(val) {
        bits = (bits << 6) | u16::from(b);
        available += 6;
        if available >= 8 {
            available -= 8;
            out.push((bits >> available) as u8);
        }
    }
    debug_assert_eq!(out.len(), len);
    Ok(out)
}

/// Validates Base64 syntax and returns exact decoded byte length with zero heap allocation (`P1-09`).
pub fn validate_decoded_len(input: &str) -> Result<usize, String> {
    let mut quad = [0u8; 4];
    let mut qlen = 0usize;
    let mut groups = 0usize;
    let mut pad_in_last = 0usize;
    let mut saw_pad = false;

    for b in input.bytes() {
        if b.is_ascii_whitespace() {
            continue;
        }
        if saw_pad && b != b'=' {
            return Err("invalid base64 padding".into());
        }
        if b == b'=' {
            saw_pad = true;
        } else if val(b).is_none() {
            return Err("invalid base64 char".into());
        }
        quad[qlen] = b;
        qlen += 1;
        if qlen == 4 {
            if quad[0] == b'=' || quad[1] == b'=' || (quad[2] == b'=' && quad[3] != b'=') {
                return Err("invalid base64 padding".into());
            }
            pad_in_last = usize::from(quad[2] == b'=') + usize::from(quad[3] == b'=');
            groups += 1;
            qlen = 0;
        }
    }

    if qlen == 1 {
        return Err("invalid base64 length".into());
    }
    if qlen > 0 {
        if quad[..qlen].contains(&b'=') {
            return Err("invalid base64 padding".into());
        }
        pad_in_last = 4 - qlen;
        groups += 1;
    }
    if groups == 0 {
        return Ok(0);
    }
    Ok(groups * 3 - pad_in_last)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decoder_and_preflight_agree_on_padding() {
        for s in [
            "A", "AA=", "A===", "AA=A", "AA==AA==", "=AAA", "AAAA==", "AA==  B",
        ] {
            assert!(decode(s).is_err(), "{s}");
            assert!(validate_decoded_len(s).is_err(), "{s}");
        }
        let bytes: Vec<u8> = (0..=255).collect();
        for end in 0..=bytes.len() {
            let encoded = encode(&bytes[..end]);
            for s in [encoded.as_str(), encoded.trim_end_matches('=')] {
                assert_eq!(validate_decoded_len(s).unwrap(), end);
                assert_eq!(decode(s).unwrap(), bytes[..end]);
            }
        }
    }

    #[test]
    fn base64_round_trip_and_urlsafe() {
        for sample in [
            b"".as_slice(),
            b"f",
            b"fo",
            b"foo",
            b"foobar",
            b"SampiFolio-iPad",
        ] {
            let enc = encode(sample);
            assert_eq!(decode(&enc).unwrap(), sample);
        }
        assert_eq!(decode("-_8").unwrap(), vec![0xfb, 0xff]);
        assert_eq!(decode("-_8=").unwrap(), vec![0xfb, 0xff]);
        assert!(decode("a").is_err());
        assert_eq!(validate_decoded_len("AQID").unwrap(), 3);
        assert_eq!(validate_decoded_len("-_8").unwrap(), 2);
        assert_eq!(validate_decoded_len("-_8=").unwrap(), 2);
        assert_eq!(validate_decoded_len(" \n ").unwrap(), 0);
        assert!(validate_decoded_len("a").is_err());
        assert!(validate_decoded_len("ab=c").is_err());
    }
}
