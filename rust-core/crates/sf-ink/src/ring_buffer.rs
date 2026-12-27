//! 64-byte cache-line-aligned lock-free Single-Producer Single-Consumer (SPSC) ring buffer.
//!
//! Main Thread (UIKit `touches*`) is the sole producer; the Render Thread (`CADisplayLink`)
//! is the sole consumer. Zero locks, zero heap allocations, zero ARC overhead on the hot path.

use core::cell::{Cell, UnsafeCell};
use core::marker::PhantomData;
use core::mem::size_of;
use core::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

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

// Safety: Slots strictly between `tail` and `head` are immutable until consumed.
// Safe callers must split ownership via `split(self)` into `InputProducer` and `InputConsumer`
// (`Send + !Sync`), or uphold the SPSC invariant when calling `unsafe fn *_spsc`.
unsafe impl Send for LockFreeInputRing {}
unsafe impl Sync for LockFreeInputRing {}

/// Unique producer half (`Send`, `!Sync`, non-`Clone`) enforcing single-producer access.
pub struct InputProducer {
    ring: Arc<LockFreeInputRing>,
    _not_sync: PhantomData<Cell<()>>,
}

/// Unique consumer half (`Send`, `!Sync`, non-`Clone`) enforcing single-consumer access.
pub struct InputConsumer {
    ring: Arc<LockFreeInputRing>,
    _not_sync: PhantomData<Cell<()>>,
}

impl InputProducer {
    /// Wait-free push. Returns `false` if the ring is full.
    #[inline]
    pub fn try_push(&mut self, sample: RawInputSample) -> bool {
        // Safety: `self` is the unique producer handle and requires `&mut self`.
        unsafe { self.ring.try_push_spsc(sample) }
    }

    pub fn dropped_samples(&self) -> usize {
        self.ring.dropped_samples()
    }
}

impl InputConsumer {
    /// Wait-free pop.
    #[inline]
    pub fn try_pop(&mut self) -> Option<RawInputSample> {
        // Safety: `self` is the unique consumer handle and requires `&mut self`.
        unsafe { self.ring.try_pop_spsc() }
    }

    /// Drains a published batch. Preallocate `max_count` spare slots for allocation-free use.
    pub fn drain_into(&mut self, out: &mut Vec<RawInputSample>, max_count: usize) -> usize {
        // Safety: `self` is the unique consumer handle and requires `&mut self`.
        unsafe { self.ring.drain_into_spsc(out, max_count) }
    }

    pub fn is_empty(&self) -> bool {
        self.ring.is_empty()
    }

    pub fn dropped_samples(&self) -> usize {
        self.ring.dropped_samples()
    }
}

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

    /// Consumes the ring and splits it into unique `(InputProducer, InputConsumer)` handles.
    pub fn split(self) -> (InputProducer, InputConsumer) {
        let arc = Arc::new(self);
        (
            InputProducer {
                ring: Arc::clone(&arc),
                _not_sync: PhantomData,
            },
            InputConsumer {
                ring: arc,
                _not_sync: PhantomData,
            },
        )
    }

    pub fn capacity(&self) -> usize {
        self.mask + 1
    }

    pub fn dropped_samples(&self) -> usize {
        self.dropped_count.0.load(Ordering::Relaxed)
    }

    /// Wait-free push for SPSC callers. Returns `false` if ring is full.
    ///
    /// # Safety
    /// Only the single producer may call either push method.
    #[inline]
    pub unsafe fn try_push_control_aware(&self, sample: RawInputSample) -> bool {
        let reserve = match sample.phase {
            SAMPLE_PHASE_ENDED | SAMPLE_PHASE_CANCELLED => 0,
            SAMPLE_PHASE_BEGAN => 1,
            _ if sample.flags & SAMPLE_FLAG_IS_PREDICTED != 0 => 8,
            _ => 2,
        };
        self.push_with_reserve(sample, reserve)
    }

    /// # Safety
    /// Only the single producer may call this method.
    #[inline]
    pub unsafe fn try_push_spsc(&self, sample: RawInputSample) -> bool {
        self.push_with_reserve(sample, 0)
    }

    #[inline]
    unsafe fn push_with_reserve(&self, sample: RawInputSample, reserve: usize) -> bool {
        let head = self.head.0.load(Ordering::Relaxed);
        let tail = self.tail.0.load(Ordering::Acquire);
        if head.wrapping_sub(tail) >= self.capacity() - reserve {
            self.dropped_count.0.fetch_add(1, Ordering::Relaxed);
            return false;
        }
        // Safety: slot `head & mask` is owned exclusively by producer until `head` advances.
        *self.buffer[head & self.mask].get() = sample;
        self.head.0.store(head.wrapping_add(1), Ordering::Release);
        true
    }

    /// Wait-free pop for SPSC callers.
    ///
    /// # Safety
    /// Caller must guarantee that at most one concurrent invocation of `try_pop_spsc` /
    /// `drain_into_spsc` is active at any time across all threads (single-consumer contract).
    #[inline]
    pub unsafe fn try_pop_spsc(&self) -> Option<RawInputSample> {
        let tail = self.tail.0.load(Ordering::Relaxed);
        let head = self.head.0.load(Ordering::Acquire);
        if tail == head {
            return None;
        }
        // Safety: slot `tail & mask` was published by producer with Release ordering.
        let sample = *self.buffer[tail & self.mask].get();
        self.tail.0.store(tail.wrapping_add(1), Ordering::Release);
        Some(sample)
    }

    /// Drains a published batch. Preallocate `max_count` spare slots for allocation-free use.
    ///
    /// # Safety
    /// Caller must guarantee the single-consumer contract (same as `try_pop_spsc`).
    pub unsafe fn drain_into_spsc(&self, out: &mut Vec<RawInputSample>, max_count: usize) -> usize {
        let tail = self.tail.0.load(Ordering::Relaxed);
        let head = self.head.0.load(Ordering::Acquire);
        let count = head.wrapping_sub(tail).min(max_count);
        if count != 0 {
            out.reserve(count);
            for i in 0..count {
                // The producer cannot reuse any of these slots until the Release below.
                out.push(*self.buffer[tail.wrapping_add(i) & self.mask].get());
            }
            self.tail
                .0
                .store(tail.wrapping_add(count), Ordering::Release);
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
    use std::thread;

    #[test]
    fn drain_wraps_cursors_and_preserves_unread_suffix() {
        let ring = LockFreeInputRing::with_capacity_pow2(16);
        ring.head.0.store(usize::MAX - 3, Ordering::Relaxed);
        ring.tail.0.store(usize::MAX - 3, Ordering::Relaxed);
        let (mut p, mut c) = ring.split();
        for stroke_seq in 0..16 {
            assert!(p.try_push(RawInputSample {
                stroke_seq,
                ..Default::default()
            }));
        }
        let mut out = Vec::with_capacity(17);
        let ptr = out.as_ptr();
        assert_eq!(c.drain_into(&mut out, 0), 0);
        assert_eq!(c.drain_into(&mut out, 7), 7);
        assert!(p.try_push(RawInputSample {
            stroke_seq: 16,
            ..Default::default()
        }));
        assert_eq!(c.drain_into(&mut out, usize::MAX), 10);
        assert!(c.is_empty());
        assert_eq!(ptr, out.as_ptr());
        assert!(out
            .iter()
            .enumerate()
            .all(|(i, s)| i as u32 == s.stroke_seq));
    }

    #[test]
    fn critical_phases_survive_move_pressure() {
        let ring = LockFreeInputRing::with_capacity_pow2(16);
        unsafe {
            let moved = RawInputSample {
                phase: SAMPLE_PHASE_MOVED,
                ..Default::default()
            };
            for _ in 0..14 {
                assert!(ring.try_push_control_aware(moved));
            }
            assert!(!ring.try_push_control_aware(moved));
            assert!(ring.try_push_control_aware(RawInputSample {
                phase: SAMPLE_PHASE_BEGAN,
                ..moved
            }));
            assert!(ring.try_push_control_aware(RawInputSample {
                phase: SAMPLE_PHASE_ENDED,
                ..moved
            }));
            assert!(!ring.try_push_control_aware(moved));
        }
    }

    #[test]
    fn concurrent_batch_drain_keeps_fifo_across_wraps() {
        let (mut producer, mut consumer) = LockFreeInputRing::with_capacity_pow2(32).split();
        let handle = thread::spawn(move || {
            for stroke_seq in 0..10_000 {
                while !producer.try_push(RawInputSample {
                    stroke_seq,
                    ..Default::default()
                }) {
                    core::hint::spin_loop();
                }
            }
        });
        let mut batch = Vec::with_capacity(13);
        let mut next = 0;
        while next < 10_000 {
            batch.clear();
            let n = consumer.drain_into(&mut batch, 13);
            assert_eq!(n, batch.len());
            for sample in &batch {
                assert_eq!(sample.stroke_seq, next);
                next += 1;
            }
        }
        handle.join().unwrap();
        assert!(consumer.is_empty());
    }

    #[test]
    fn spsc_high_throughput_100k_no_corruption() {
        let (mut producer, mut consumer) = LockFreeInputRing::with_capacity_pow2(1024).split();
        let total: usize = 100_000;

        let handle = thread::spawn(move || {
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
                while !producer.try_push(sample) {
                    full_retries += 1;
                    core::hint::spin_loop();
                }
            }
            full_retries
        });

        let mut received = 0usize;
        while received < total {
            if let Some(s) = consumer.try_pop() {
                assert_eq!(s.stroke_seq, received as u32);
                assert_eq!(s.x, received as f32);
                assert_eq!(s.y, (received * 2) as f32);
                received += 1;
            } else {
                core::hint::spin_loop();
            }
        }
        let retries = handle.join().unwrap();
        assert_eq!(received, total);
        assert_eq!(consumer.dropped_samples(), retries);
        assert!(consumer.is_empty());
    }
}
