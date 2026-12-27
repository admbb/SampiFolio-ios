//! CRDT logical clock, device identity, and deterministic total ordering.
//!
//! Every mutation written to `.sfwal` carries `(lamport_clock, device_id, op_id)`
//! so independent devices merge commutatively, associatively, and idempotently.

use core::cmp::Ordering;
use core::fmt;

/// Fixed 16-byte device identifier (UUID v4 bytes or SHA-256 prefix).
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
pub struct DeviceId(pub [u8; 16]);

impl DeviceId {
    pub const ZERO: Self = Self([0u8; 16]);

    pub const fn from_bytes(bytes: [u8; 16]) -> Self {
        Self(bytes)
    }

    pub fn from_seed(seed: &str) -> Self {
        let digest = crate::sha256::sha256(seed.as_bytes());
        let mut out = [0u8; 16];
        out.copy_from_slice(&digest[..16]);
        Self(out)
    }

    pub fn to_hex(self) -> String {
        const HEX: &[u8; 16] = b"0123456789abcdef";
        let mut s = String::with_capacity(32);
        for b in self.0 {
            s.push(HEX[(b >> 4) as usize] as char);
            s.push(HEX[(b & 0x0f) as usize] as char);
        }
        s
    }

    pub fn from_hex(hex: &str) -> Option<Self> {
        let b = hex.as_bytes();
        if b.len() != 32 {
            return None;
        }
        let mut out = [0u8; 16];
        for i in 0..16 {
            let hi = hex_nibble(b[i * 2])?;
            let lo = hex_nibble(b[i * 2 + 1])?;
            out[i] = (hi << 4) | lo;
        }
        Some(Self(out))
    }

    /// Deterministic 31-bit hash suitable for Android `CollabProtocol.Stamp.versionNonce`.
    pub fn nonce31(self, op_seq: u64) -> i32 {
        let mut h: u32 = 0x811c_9dc5;
        for byte in self.0 {
            h ^= byte as u32;
            h = h.wrapping_mul(0x0100_0193);
        }
        for byte in op_seq.to_le_bytes() {
            h ^= byte as u32;
            h = h.wrapping_mul(0x0100_0193);
        }
        (h & 0x7fff_ffff) as i32
    }
}

impl fmt::Debug for DeviceId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "DeviceId({})", self.to_hex())
    }
}

fn hex_nibble(c: u8) -> Option<u8> {
    match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        b'A'..=b'F' => Some(c - b'A' + 10),
        _ => None,
    }
}

/// Lamport logical clock wrapper.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default, Debug)]
pub struct LamportClock(pub u64);

pub(crate) const MAX_COLLAB_VERSION: i64 = 9_007_199_254_740_990;

/// Globally unique, strictly totally ordered operation identifier.
#[derive(Clone, Copy, PartialEq, Eq, Hash, Default, Debug)]
pub struct OpId {
    pub clock: u64,
    pub device_id: DeviceId,
    pub seq: u64,
}

impl OpId {
    pub const ZERO: Self = Self {
        clock: 0,
        device_id: DeviceId::ZERO,
        seq: 0,
    };

    pub const fn new(clock: u64, device_id: DeviceId, seq: u64) -> Self {
        Self {
            clock,
            device_id,
            seq,
        }
    }

    /// Maps this CRDT OpId to Android `CollabProtocol` `Stamp(version, versionNonce)`.
    /// JS/Android safe integer limit is `9_007_199_254_740_990`.
    pub fn to_collab_stamp(self) -> (i64, i32) {
        let clamped = self.clock.min(MAX_COLLAB_VERSION as u64) as i64;
        (clamped, self.device_id.nonce31(self.seq))
    }
}

impl Ord for OpId {
    fn cmp(&self, other: &Self) -> Ordering {
        self.clock
            .cmp(&other.clock)
            .then_with(|| self.device_id.cmp(&other.device_id))
            .then_with(|| self.seq.cmp(&other.seq))
    }
}

impl PartialOrd for OpId {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

/// Thread-local/engine-owned generator for monotonically increasing CRDT OpIds.
#[derive(Clone, Debug)]
pub struct LamportGenerator {
    device_id: DeviceId,
    clock: u64,
    seq: u64,
}

impl LamportGenerator {
    pub fn new(device_id: DeviceId, initial_clock: u64, initial_seq: u64) -> Self {
        Self {
            device_id,
            clock: initial_clock,
            seq: initial_seq,
        }
    }

    pub fn device_id(&self) -> DeviceId {
        self.device_id
    }

    pub fn current_clock(&self) -> u64 {
        self.clock
    }

    pub fn current_seq(&self) -> u64 {
        self.seq
    }

    pub fn tick(&mut self) -> OpId {
        self.clock = self.clock.saturating_add(1);
        self.seq = self.seq.saturating_add(1);
        OpId::new(self.clock, self.device_id, self.seq)
    }

    pub fn observe(&mut self, remote_clock: u64) {
        if remote_clock > self.clock {
            self.clock = remote_clock;
        }
        self.clock = self.clock.saturating_add(1);
    }
}

/// Stable 16-byte page identifier derived from UUID hex or SHA-256 hash prefix.
pub fn string_id_to_bytes16(id: &str) -> [u8; 16] {
    let compact: String = id.chars().filter(|c| *c != '-').collect();
    if compact.len() == 32 {
        if let Some(d) = DeviceId::from_hex(&compact) {
            return d.0;
        }
    }
    let digest = crate::sha256::sha256(id.as_bytes());
    let mut out = [0u8; 16];
    out.copy_from_slice(&digest[..16]);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn op_id_total_ordering_and_collab_stamp() {
        let a = DeviceId::from_seed("ipad-a");
        let b = DeviceId::from_seed("ipad-b");
        let op1 = OpId::new(5, a, 1);
        let op2 = OpId::new(5, b, 1);
        let op3 = OpId::new(6, a, 1);

        assert!(op1 < op3);
        assert!(op2 < op3);
        assert_ne!(op1.cmp(&op2), Ordering::Equal);

        let (v, n) = op1.to_collab_stamp();
        assert_eq!(v, 5);
        assert!(n >= 0);

        let huge = OpId::new(u64::MAX, a, 99);
        assert_eq!(huge.to_collab_stamp().0, 9_007_199_254_740_990);
    }

    #[test]
    fn concurrent_devices_and_out_of_order_observations_keep_total_order() {
        let a = DeviceId([1; 16]);
        let b = DeviceId([2; 16]);
        let mut first = LamportGenerator::new(a, 3, 1);
        let mut second = LamportGenerator::new(b, 3, 0);
        let left = first.tick();
        let right = second.tick();
        assert!(left < right);
        assert!(left < OpId::new(left.clock, a, left.seq + 1));
        for clock in [right.clock, 1, right.clock, u64::MAX] {
            first.observe(clock);
            let next = first.tick();
            assert!(next > right);
            assert!(next.to_collab_stamp().1 >= 0);
        }
        assert_eq!(first.current_clock(), u64::MAX);
        assert_eq!(first.tick().to_collab_stamp().0, MAX_COLLAB_VERSION);
        assert_eq!(DeviceId::from_hex(&a.to_hex()), Some(a));
    }

    #[test]
    fn lamport_observe_advances_monotonically() {
        let mut gen = LamportGenerator::new(DeviceId::from_seed("d1"), 0, 0);
        let op1 = gen.tick();
        assert_eq!(op1.clock, 1);
        gen.observe(42);
        let op2 = gen.tick();
        assert_eq!(op2.clock, 44);
        assert!(op2 > op1);
    }
}
