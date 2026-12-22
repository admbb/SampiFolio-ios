//! 64-byte cache-line-aligned lock-free Single-Producer Single-Consumer (SPSC) ring buffer.
//!
//! Main Thread (UIKit `touches*`) is the sole producer; the Render Thread (`CADisplayLink`)
//! is the sole consumer. Zero locks, zero heap allocations, zero ARC overhead on the hot path.

use core::cell::UnsafeCell;
use core::mem::size_of;
use core::sync::atomic::{AtomicUsize, Ordering};

pub const SAMPLE_PHASE_BEGAN: u8 = 0;
pub const SAMPLE_PHASE_MOVED: u8 = 1;
pub const SAMPLE_PHASE_ENDED: u8 = 2;
pub const SAMPLE_PHASE_CANCELLED: u8 = 3;
pub const SAMPLE_PHASE_HOVER: u8 = 4;

pub const SAMPLE_FLAG_IS_PENCIL: u8 = 1 << 0;
pub const SAMPLE_FLAG_IS_PREDICTED: u8 = 1 << 1;
pub const SAMPLE_FLAG_IS_COALESCED: u8 = 1 << 2;
pub const SAMPLE_FLAG_ESTIMATED_PATCH: u8 = 1 << 3;

/// Fixed 48-byte POD sample passed directly from UIKit `UITouch` into the ring buffer.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct RawInputSample {
    pub x: f32,
    pub y: f32,
    pub force: f32,
    pub altitude: f32,
    pub azimuth_x: f32,
    pub azimuth_y: f32,
    pub timestamp_ns: u64,
    pub estimation_index: u64,
    pub stroke_seq: u32,
    pub phase: u8,
    pub flags: u8,
    pub _pad: u16,
}
const _: () = assert!(size_of::<RawInputSample>() == 48);

#[repr(align(64))]
struct CachePaddedAtomicUsize(AtomicUsize);

/// Power-of-two capacity SPSC ring buffer (default 4096 × 48B = 192KB).
pub const DEFAULT_RING_CAPACITY: usize = 4096;

pub struct LockFreeInputRing {
    buffer: Box<[UnsafeCell<RawInputSample>]>,
    mask: usize,
    head: CachePaddedAtomicUsize, // written only by producer
    tail: CachePaddedAtomicUsize, // written only by consumer
    dropped_count: CachePaddedAtomicUsize,
}

// Safety: SPSC contract enforces single producer modifying `head` and single consumer modifying `tail`.
// Slots strictly between `tail` and `head` are immutable until consumed.
unsafe impl Send for LockFreeInputRing {}
unsafe impl Sync for LockFreeInputRing {}

impl LockFreeInputRing {
    pub fn with_capacity_pow2(capacity: usize) -> Self {
        let cap = capacity.next_power_of_two().max(16);
        let mut vec = Vec::with_capacity(cap);
        for _ in 0..cap {
            vec.push(UnsafeCell::new(RawInputSample::default()));
        }
        Self {
            buffer: vec.into_boxed_slice(),
            mask: cap - 1,
            head: CachePaddedAtomicUsize(AtomicUsize::new(0)),
            tail: CachePaddedAtomicUsize(AtomicUsize::new(0)),
            dropped_count: CachePaddedAtomicUsize(AtomicUsize::new(0)),
        }
    }

    pub fn new() -> Self {
        Self::with_capacity_pow2(DEFAULT_RING_CAPACITY)
    }

    pub fn capacity(&self) -> usize {
        self.mask + 1
    }

    pub fn dropped_samples(&self) -> usize {
        self.dropped_count.0.load(Ordering::Relaxed)
    }

    /// Wait-free push called by UIKit Main Thread. Returns `false` if ring is full.
    #[inline]
    pub fn try_push(&self, sample: RawInputSample) -> bool {
        let head = self.head.0.load(Ordering::Relaxed);
        let tail = self.tail.0.load(Ordering::Acquire);
        if head.wrapping_sub(tail) >= self.capacity() {
            self.dropped_count.0.fetch_add(1, Ordering::Relaxed);
            return false;
        }
        // Safety: slot `head & mask` is owned exclusively by producer until `head` advances.
        unsafe {
            *self.buffer[head & self.mask].get() = sample;
        }
        self.head.0.store(head.wrapping_add(1), Ordering::Release);
        true
    }

    /// Wait-free pop called by Render Thread.
    #[inline]
    pub fn try_pop(&self) -> Option<RawInputSample> {
        let tail = self.tail.0.load(Ordering::Relaxed);
        let head = self.head.0.load(Ordering::Acquire);
        if tail == head {
            return None;
        }
        // Safety: slot `tail & mask` was published by producer with Release ordering.
        let sample = unsafe { *self.buffer[tail & self.mask].get() };
        self.tail.0.store(tail.wrapping_add(1), Ordering::Release);
        Some(sample)
    }

    /// Drains up to `max_count` samples into `out` without allocating.
    pub fn drain_into(&self, out: &mut Vec<RawInputSample>, max_count: usize) -> usize {
        let mut count = 0usize;
        while count < max_count {
            match self.try_pop() {
                Some(s) => {
                    out.push(s);
                    count += 1;
                }
                None => break,
            }
        }
        count
    }

    pub fn is_empty(&self) -> bool {
        self.tail.0.load(Ordering::Acquire) == self.head.0.load(Ordering::Acquire)
    }
}

impl Default for LockFreeInputRing {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;
    use std::thread;

    #[test]
    fn spsc_high_throughput_100k_no_corruption() {
        let ring = Arc::new(LockFreeInputRing::with_capacity_pow2(1024));
        let producer_ring = Arc::clone(&ring);
        let total: usize = 100_000;

        let producer = thread::spawn(move || {
            let mut full_retries = 0usize;
            for i in 0..total {
                let sample = RawInputSample {
                    x: i as f32,
                    y: (i * 2) as f32,
                    force: 0.5,
                    stroke_seq: i as u32,
                    phase: SAMPLE_PHASE_MOVED,
                    flags: SAMPLE_FLAG_IS_PENCIL,
                    ..Default::default()
                };
                while !producer_ring.try_push(sample) {
                    full_retries += 1;
                    core::hint::spin_loop();
                }
            }
            full_retries
        });

        let mut received = 0usize;
        while received < total {
            if let Some(s) = ring.try_pop() {
                assert_eq!(s.stroke_seq, received as u32);
                assert_eq!(s.x, received as f32);
                assert_eq!(s.y, (received * 2) as f32);
                received += 1;
            } else {
                core::hint::spin_loop();
            }
        }
        let retries = producer.join().unwrap();
        assert_eq!(received, total);
        assert_eq!(ring.dropped_samples(), retries);
        assert!(ring.is_empty());
    }
}
