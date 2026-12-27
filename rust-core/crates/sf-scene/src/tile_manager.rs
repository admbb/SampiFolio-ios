//! 512×512 unified sparse tile directory, multi-LOD selection, coarse-LOD fallback,
//! dirty invalidation queue, and fixed-budget LRU physical slot allocator.

use std::collections::{HashMap, HashSet, VecDeque};

use std::sync::atomic::{AtomicU64, Ordering};

// Never recycle a content token, including after a manager rebuild or slot eviction.
pub fn next_generation() -> u64 {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    NEXT.fetch_add(1, Ordering::Relaxed)
}

use crate::gpu_types::{LAYER_STATIC_INK, TILE_SIZE_PX};

pub const MIN_LOD: i32 = -1; // 0.5x
pub const MAX_LOD: i32 = 4; // 16.0x

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub struct TileKey {
    pub page_index: u32,
    pub layer_kind: u32, // LAYER_PDF_BG (0) or LAYER_STATIC_INK (1)
    pub lod_level: i32,  // MIN_LOD..=MAX_LOD
    pub tile_x: i32,
    pub tile_y: i32,
}

impl TileKey {
    pub fn lod_scale(lod_level: i32) -> f32 {
        2.0_f32.powi(lod_level)
    }

    pub fn world_extent(lod_level: i32) -> f32 {
        (TILE_SIZE_PX as f32) / Self::lod_scale(lod_level)
    }

    pub fn world_origin(self) -> [f32; 2] {
        let ext = Self::world_extent(self.lod_level);
        [self.tile_x as f32 * ext, self.tile_y as f32 * ext]
    }
}

/// Maps effective pixel scale (`camera.scale * content_scale`) to target discrete LOD level.
pub fn select_lod(effective_scale: f32) -> i32 {
    if effective_scale <= 0.0 || !effective_scale.is_finite() {
        return 0;
    }
    let level = effective_scale.log2().ceil() as i32;
    level.clamp(MIN_LOD, MAX_LOD)
}

#[derive(Clone, Copy, Debug)]
pub struct TileSlot {
    pub slot_index: u32,
    pub generation: u64,
    pub ready_generation: u64,
    allocation_generation: u64,
    pub has_baked_content: bool,
    pub dirty: bool,
    pub in_flight: bool,
    pub last_used_frame: u64,
}

impl TileSlot {
    pub fn is_renderable(self) -> bool {
        self.has_baked_content
    }

    pub fn needs_bake(self) -> bool {
        !self.in_flight && (self.dirty || !self.has_baked_content)
    }
}

/// Tracks physical slots inside the Metal `SparseTilePool` (MTLHeap or texture array).
pub struct SparseTileManager {
    capacity: u32,
    next_free_slot: u32,
    free_slots: Vec<u32>,
    entries: HashMap<TileKey, TileSlot>,
    lru: VecDeque<TileKey>,
    dirty_queue: VecDeque<TileKey>,
    dirty_set: HashSet<TileKey>,
    frame_counter: u64,
}

impl SparseTileManager {
    pub fn new(capacity: u32) -> Self {
        Self {
            capacity: capacity.max(16),
            next_free_slot: 0,
            free_slots: Vec::new(),
            entries: HashMap::new(),
            lru: VecDeque::new(),
            dirty_queue: VecDeque::new(),
            dirty_set: HashSet::new(),
            frame_counter: 0,
        }
    }

    pub fn capacity(&self) -> u32 {
        self.capacity
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub fn begin_frame(&mut self) {
        self.frame_counter = self.frame_counter.saturating_add(1);
    }

    /// Shrinks budget on `didReceiveMemoryWarning` and returns evicted keys.
    pub fn trim_to(&mut self, target_count: usize) -> Vec<TileKey> {
        let mut evicted = Vec::new();
        while self.entries.len() > target_count {
            if let Some(oldest) = self.lru.pop_front() {
                if let Some(slot) = self.entries.remove(&oldest) {
                    if self.dirty_set.remove(&oldest) {
                        self.dirty_queue.retain(|k| *k != oldest);
                    }
                    self.free_slots.push(slot.slot_index);
                    evicted.push(oldest);
                }
            } else {
                break;
            }
        }
        evicted
    }

    /// Ensures a physical slot exists for `key`, evicting the LRU entry when full.
    /// Loops over stale LRU entries so two live tiles can never alias the same slot (L9 fix).
    pub fn acquire_slot(&mut self, key: TileKey) -> TileSlot {
        if let Some(slot) = self.entries.get_mut(&key) {
            slot.last_used_frame = self.frame_counter;
            let result = *slot;
            self.lru.retain(|k| *k != key);
            self.lru.push_back(key);
            return result;
        }
        let slot_index = if let Some(s) = self.free_slots.pop() {
            s
        } else if self.next_free_slot < self.capacity {
            let s = self.next_free_slot;
            self.next_free_slot += 1;
            s
        } else {
            let mut evicted = None;
            while let Some(evict_key) = self.lru.pop_front() {
                if let Some(old) = self.entries.remove(&evict_key) {
                    if self.dirty_set.remove(&evict_key) {
                        self.dirty_queue.retain(|k| *k != evict_key);
                    }
                    evicted = Some(old.slot_index);
                    break;
                }
            }
            if let Some(s) = evicted {
                s
            } else {
                // Fallback if entries and LRU ever desynced: pick first unused slot deterministically.
                let used: std::collections::HashSet<u32> =
                    self.entries.values().map(|s| s.slot_index).collect();
                (0..self.capacity)
                    .find(|s| !used.contains(s))
                    .unwrap_or(self.capacity - 1)
            }
        };
        let allocation_generation = next_generation();
        let slot = TileSlot {
            slot_index,
            generation: allocation_generation,
            allocation_generation,
            ready_generation: 0,
            has_baked_content: false,
            dirty: true,
            in_flight: false,
            last_used_frame: self.frame_counter,
        };
        self.entries.insert(key, slot);
        self.lru.push_back(key);
        slot
    }

    pub fn begin_bake(&mut self, key: TileKey) {
        if let Some(slot) = self.entries.get_mut(&key) {
            slot.in_flight = true;
        }
        if self.dirty_set.remove(&key) {
            self.dirty_queue.retain(|queued| *queued != key);
        }
    }

    pub fn trim_outside(&mut self, page: u32, view: [f32; 4]) {
        self.entries.retain(|key, slot| {
            let [x, y] = key.world_origin();
            let extent = TileKey::world_extent(key.lod_level);
            let keep = key.page_index == page
                && x <= view[2]
                && y <= view[3]
                && x + extent >= view[0]
                && y + extent >= view[1];
            if !keep {
                self.free_slots.push(slot.slot_index);
            }
            keep
        });
        self.lru.retain(|k| self.entries.contains_key(k));
        self.dirty_set.retain(|k| self.entries.contains_key(k));
        self.dirty_queue.retain(|k| self.entries.contains_key(k));
    }

    pub fn contains_slot(&self, slot: u32) -> bool {
        self.entries.values().any(|v| v.slot_index == slot)
    }

    pub fn clear_page(&mut self, page: u32) {
        self.entries.retain(|key, slot| {
            if key.page_index == page && key.layer_kind == LAYER_STATIC_INK {
                self.free_slots.push(slot.slot_index);
                false
            } else {
                true
            }
        });
        self.lru.retain(|k| self.entries.contains_key(k));
        self.dirty_set.retain(|k| k.page_index != page);
        self.dirty_queue.retain(|k| k.page_index != page);
    }

    pub fn advance_tile_ready_generation(
        &mut self,
        key: TileKey,
        index: u32,
        version: u64,
    ) -> bool {
        let Some(slot) = self.entries.get_mut(&key) else {
            return false;
        };
        if slot.slot_index != index
            || version < slot.allocation_generation
            || version <= slot.ready_generation
            || version >= slot.generation
        {
            return false;
        }
        slot.has_baked_content = true;
        slot.ready_generation = version;
        slot.last_used_frame = self.frame_counter;
        // An old completion must not cancel the newer generation already in flight.
        if !slot.in_flight {
            self.enqueue_dirty(key);
        }
        true
    }
    pub fn mark_ready(&mut self, key: TileKey) {
        if self.dirty_set.remove(&key) {
            self.dirty_queue.retain(|queued| *queued != key);
        }
        if let Some(slot) = self.entries.get_mut(&key) {
            slot.has_baked_content = true;
            slot.ready_generation = slot.generation;
            slot.dirty = false;
            slot.in_flight = false;
            slot.last_used_frame = self.frame_counter;
        }
    }

    pub fn get(&self, key: &TileKey) -> Option<&TileSlot> {
        self.entries.get(key)
    }

    /// Looks up the exact tile or falls back to a coarser LOD tile that has baked content (zero white flash).
    pub fn resolve_with_fallback(&self, key: TileKey) -> Option<(TileKey, TileSlot)> {
        if let Some(slot) = self
            .entries
            .get(&key)
            .copied()
            .filter(|s| s.has_baked_content)
        {
            return Some((key, slot));
        }
        if !(MIN_LOD..=MAX_LOD).contains(&key.lod_level) {
            return None;
        }
        for lod in (MIN_LOD..key.lod_level).rev() {
            let factor = 1 << (key.lod_level - lod);
            let parent = TileKey {
                lod_level: lod,
                tile_x: key.tile_x.div_euclid(factor),
                tile_y: key.tile_y.div_euclid(factor),
                ..key
            };
            if let Some(slot) = self.entries.get(&parent).filter(|s| s.has_baked_content) {
                return Some((parent, *slot));
            }
        }
        None
    }

    /// Safely converts a world-space rect into clamped integer tile coords (L10 fix).
    fn tile_coord_bounds(world_rect: [f32; 4], ext: f32) -> Option<(i32, i32, i32, i32)> {
        if !ext.is_finite()
            || ext <= 0.0
            || !world_rect.iter().all(|v| v.is_finite())
            || world_rect[2] < world_rect[0]
            || world_rect[3] < world_rect[1]
        {
            return None;
        }
        // At LOD 4 a supported ±1,000,000 pt canvas spans ±31,250 tiles.
        // Guard enumeration by area below, without aliasing valid distant tiles.
        const MAX_COORD: f32 = 32_768.0;
        let x0 = (world_rect[0] / ext).floor().clamp(-MAX_COORD, MAX_COORD) as i32;
        let y0 = (world_rect[1] / ext).floor().clamp(-MAX_COORD, MAX_COORD) as i32;
        let x1 = (world_rect[2] / ext).floor().clamp(-MAX_COORD, MAX_COORD) as i32;
        let y1 = (world_rect[3] / ext).floor().clamp(-MAX_COORD, MAX_COORD) as i32;
        if x1 < x0 || y1 < y0 {
            return None;
        }
        if (i64::from(x1) - i64::from(x0) + 1) * (i64::from(y1) - i64::from(y0) + 1) > 4096 {
            return None;
        }
        Some((x0, y0, x1, y1))
    }

    /// Fills `out` with all visible tile keys for the viewport world rect `[min_x, min_y, max_x, max_y]`.
    pub fn fill_visible_tiles(
        &self,
        page_index: u32,
        layer_kind: u32,
        world_rect: [f32; 4],
        lod_level: i32,
        out: &mut Vec<TileKey>,
    ) {
        out.clear();
        let ext = TileKey::world_extent(lod_level);
        let Some((x0, y0, x1, y1)) = Self::tile_coord_bounds(world_rect, ext) else {
            return;
        };
        for ty in y0..=y1 {
            for tx in x0..=x1 {
                out.push(TileKey {
                    page_index,
                    layer_kind,
                    lod_level,
                    tile_x: tx,
                    tile_y: ty,
                });
            }
        }
    }

    /// Computes all visible tile keys for the viewport world rect `[min_x, min_y, max_x, max_y]`.
    pub fn visible_tiles(
        &self,
        page_index: u32,
        layer_kind: u32,
        world_rect: [f32; 4],
        lod_level: i32,
    ) -> Vec<TileKey> {
        let mut out = Vec::new();
        self.fill_visible_tiles(page_index, layer_kind, world_rect, lod_level, &mut out);
        out
    }

    /// Invalidates all static-ink tiles overlapping `world_aabb` across every cached LOD.
    pub fn invalidate_world_rect(&mut self, page_index: u32, world_aabb: [f32; 4]) {
        if !world_aabb.iter().all(|v| v.is_finite())
            || world_aabb[2] < world_aabb[0]
            || world_aabb[3] < world_aabb[1]
        {
            return;
        }
        for (&key, slot) in &mut self.entries {
            if key.page_index != page_index || key.layer_kind != LAYER_STATIC_INK {
                continue;
            }
            let origin = key.world_origin();
            let extent = TileKey::world_extent(key.lod_level);
            if origin[0] <= world_aabb[2]
                && origin[0] + extent >= world_aabb[0]
                && origin[1] <= world_aabb[3]
                && origin[1] + extent >= world_aabb[1]
            {
                slot.generation = next_generation();
                slot.dirty = true;
                slot.in_flight = false;
                if self.dirty_set.insert(key) {
                    self.dirty_queue.push_back(key);
                }
            }
        }
    }

    pub fn enqueue_dirty(&mut self, key: TileKey) {
        if let Some(slot) = self.entries.get_mut(&key) {
            slot.dirty = true;
            slot.in_flight = false;
        }
        if self.dirty_set.insert(key) {
            self.dirty_queue.push_back(key);
        }
    }

    pub fn has_dirty(&self) -> bool {
        !self.dirty_set.is_empty()
    }

    pub fn pop_dirty(&mut self) -> Option<TileKey> {
        while let Some(key) = self.dirty_queue.pop_front() {
            if self.dirty_set.remove(&key) {
                return Some(key);
            }
        }
        None
    }

    pub fn clear_dirty(&mut self) {
        self.dirty_queue.clear();
        self.dirty_set.clear();
    }

    /// Returns `(generation, slot_index)` for an allocated tile, or `None` if evicted/absent.
    pub fn tile_generation_and_slot(&self, key: TileKey) -> Option<(u64, u32)> {
        self.entries.get(&key).map(|s| (s.generation, s.slot_index))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn partial_completion_does_not_duplicate_a_newer_bake() {
        let mut mgr = SparseTileManager::new(16);
        let key = TileKey {
            page_index: 0,
            layer_kind: LAYER_STATIC_INK,
            lod_level: 0,
            tile_x: 0,
            tile_y: 0,
        };
        let old = mgr.acquire_slot(key);
        mgr.begin_bake(key);
        mgr.invalidate_world_rect(0, [0., 0., 1., 1.]);
        mgr.begin_bake(key);
        assert!(mgr.advance_tile_ready_generation(key, old.slot_index, old.generation));
        assert!(mgr.get(&key).unwrap().in_flight);
        assert!(!mgr.has_dirty());
        mgr.enqueue_dirty(key);
        mgr.mark_ready(key);
        assert_eq!(mgr.pop_dirty(), None);
    }

    #[test]
    fn high_lod_distant_coordinates_do_not_alias() {
        let mgr = SparseTileManager::new(16);
        let keys = mgr.visible_tiles(
            0,
            LAYER_STATIC_INK,
            [960000., -960000., 960001., -959999.],
            4,
        );
        assert_eq!(keys.len(), 1);
        assert_eq!(keys[0].world_origin(), [960000., -960000.]);
    }

    #[test]
    fn partial_bake_advances_without_clearing_newer_dirt() {
        let mut mgr = SparseTileManager::new(16);
        let key = TileKey {
            page_index: 0,
            layer_kind: LAYER_STATIC_INK,
            lod_level: 0,
            tile_x: 0,
            tile_y: 0,
        };
        let slot = mgr.acquire_slot(key);
        let i = slot.slot_index;
        let v = slot.generation;
        mgr.invalidate_world_rect(0, [0., 0., 10., 10.]);
        assert!(!mgr.advance_tile_ready_generation(key, i + 1, v));
        assert!(!mgr.advance_tile_ready_generation(key, i, v - 1));
        assert!(mgr.advance_tile_ready_generation(key, i, v));
        let updated = mgr.get(&key).unwrap();
        assert!(updated.dirty && updated.has_baked_content && updated.ready_generation == v);
        assert!(!mgr.advance_tile_ready_generation(key, i, v));
        mgr.mark_ready(key);
        assert!(!mgr.get(&key).unwrap().dirty);
    }

    #[test]
    fn coarse_lod_fallback_and_lru_eviction() {
        let mut mgr = SparseTileManager::new(16);
        let coarse = TileKey {
            page_index: 0,
            layer_kind: LAYER_STATIC_INK,
            lod_level: 0,
            tile_x: 0,
            tile_y: 0,
        };
        let slot = mgr.acquire_slot(coarse);
        mgr.mark_ready(coarse);

        let fine = TileKey {
            page_index: 0,
            layer_kind: LAYER_STATIC_INK,
            lod_level: 1,
            tile_x: 1,
            tile_y: 1,
        };
        let (resolved_key, resolved_slot) = mgr.resolve_with_fallback(fine).unwrap();
        assert_eq!(resolved_key, coarse);
        assert_eq!(resolved_slot.slot_index, slot.slot_index);

        for i in 0..24 {
            let k = TileKey {
                page_index: 0,
                layer_kind: LAYER_STATIC_INK,
                lod_level: 0,
                tile_x: i,
                tile_y: 0,
            };
            mgr.acquire_slot(k);
        }
        assert!(mgr.len() <= 16);
    }

    #[test]
    fn lod_selection_bounds() {
        assert_eq!(select_lod(0.25), -1);
        assert_eq!(select_lod(1.0), 0);
        assert_eq!(select_lod(2.0), 1);
        assert_eq!(select_lod(16.0), 4);
        assert_eq!(select_lod(32.0), 4);
    }

    #[test]
    fn nan_and_extreme_rects_are_safe() {
        let mgr = SparseTileManager::new(16);
        assert!(mgr
            .visible_tiles(0, LAYER_STATIC_INK, [f32::NAN, 0.0, 100.0, 100.0], 0)
            .is_empty());
        assert!(mgr
            .visible_tiles(0, LAYER_STATIC_INK, [f32::NEG_INFINITY, 0.0, 10.0, 10.0], 0)
            .is_empty());
        assert!(mgr
            .visible_tiles(0, LAYER_STATIC_INK, [200.0, 0.0, 100.0, 100.0], 0)
            .is_empty());
    }

    #[test]
    fn invalidate_preserves_baked_content_for_zero_flash() {
        let mut mgr = SparseTileManager::new(16);
        let key = TileKey {
            page_index: 0,
            layer_kind: LAYER_STATIC_INK,
            lod_level: 0,
            tile_x: 0,
            tile_y: 0,
        };
        let slot0 = mgr.acquire_slot(key);
        assert!(slot0.needs_bake());
        assert!(!slot0.is_renderable());

        mgr.mark_ready(key);
        let ready = *mgr.get(&key).unwrap();
        assert!(ready.is_renderable());
        assert!(!ready.needs_bake());
        assert!(!mgr.has_dirty());

        // Invalidate: must stay renderable (zero white flash) while flagged dirty & queued.
        mgr.invalidate_world_rect(0, [10.0, 10.0, 200.0, 200.0]);
        let dirty = *mgr.get(&key).unwrap();
        assert!(dirty.is_renderable());
        assert!(dirty.needs_bake());
        assert!(mgr.has_dirty());
        assert!(mgr.resolve_with_fallback(key).is_some());

        // Duplicate invalidate should not duplicate queue entries.
        mgr.invalidate_world_rect(0, [10.0, 10.0, 200.0, 200.0]);
        assert_eq!(mgr.pop_dirty(), Some(key));
        assert!(!mgr.has_dirty());
    }

    #[test]
    fn version_tracks_content_only() {
        let key = TileKey {
            page_index: 0,
            layer_kind: LAYER_STATIC_INK,
            lod_level: 0,
            tile_x: 0,
            tile_y: 0,
        };
        let mut mgr = SparseTileManager::new(32);
        let token = mgr.acquire_slot(key).generation;
        mgr.enqueue_dirty(key);
        mgr.enqueue_dirty(key);
        assert_eq!(mgr.pop_dirty(), Some(key));
        mgr.begin_bake(key);
        assert!(!mgr.acquire_slot(key).needs_bake());
        assert_eq!(mgr.acquire_slot(key).generation, token);
        mgr.invalidate_world_rect(0, [0., 0., 2., 2.]);
        assert_ne!(mgr.acquire_slot(key).generation, token);
        assert!(mgr.acquire_slot(key).needs_bake());
        mgr.clear_page(0);
        assert!(mgr.get(&key).is_none() && !mgr.has_dirty());
        assert_ne!(
            SparseTileManager::new(32).acquire_slot(key).generation,
            token
        );
    }

    #[test]
    fn dirty_set_stays_in_sync_with_dirty_queue() {
        let mut mgr = SparseTileManager::new(32);
        let keys: Vec<TileKey> = (0..6)
            .map(|i| TileKey {
                page_index: 0,
                layer_kind: LAYER_STATIC_INK,
                lod_level: 0,
                tile_x: i,
                tile_y: 0,
            })
            .collect();

        for &k in &keys {
            mgr.enqueue_dirty(k);
            mgr.enqueue_dirty(k);
            let qset: HashSet<TileKey> = mgr.dirty_queue.iter().copied().collect();
            assert_eq!(mgr.dirty_set.len(), mgr.dirty_queue.len());
            assert_eq!(mgr.dirty_set, qset);
        }
        assert_eq!(mgr.dirty_queue.len(), keys.len());

        // Acquire & invalidate existing tiles to exercise invalidate_world_rect path.
        for &k in &keys {
            mgr.acquire_slot(k);
        }
        mgr.invalidate_world_rect(0, [0.0, 0.0, 2000.0, 200.0]);
        assert_eq!(mgr.dirty_set.len(), mgr.dirty_queue.len());

        // Pop two and verify sync.
        assert_eq!(mgr.pop_dirty(), Some(keys[0]));
        assert_eq!(mgr.pop_dirty(), Some(keys[1]));
        let qset: HashSet<TileKey> = mgr.dirty_queue.iter().copied().collect();
        assert_eq!(mgr.dirty_set.len(), mgr.dirty_queue.len());
        assert_eq!(mgr.dirty_set, qset);

        // Re-enqueue a popped key.
        mgr.enqueue_dirty(keys[0]);
        assert!(mgr.dirty_set.contains(&keys[0]));
        assert_eq!(mgr.dirty_set.len(), mgr.dirty_queue.len());

        // Clear dirty empties both queue and set.
        mgr.clear_dirty();
        assert!(mgr.dirty_queue.is_empty());
        assert!(mgr.dirty_set.is_empty());
        assert!(!mgr.has_dirty());
    }

    #[test]
    fn fill_visible_tiles_reuses_capacity() {
        let mgr = SparseTileManager::new(32);
        let mut out = Vec::with_capacity(64);
        let rect_large = [0.0, 0.0, 2000.0, 2000.0];
        let rect_small = [0.0, 0.0, 400.0, 400.0];

        mgr.fill_visible_tiles(0, LAYER_STATIC_INK, rect_large, 0, &mut out);
        assert_eq!(out, mgr.visible_tiles(0, LAYER_STATIC_INK, rect_large, 0));
        let cap_after_large = out.capacity();

        for _ in 0..10 {
            mgr.fill_visible_tiles(0, LAYER_STATIC_INK, rect_small, 0, &mut out);
            assert_eq!(out, mgr.visible_tiles(0, LAYER_STATIC_INK, rect_small, 0));
            assert_eq!(out.capacity(), cap_after_large);
            mgr.fill_visible_tiles(0, LAYER_STATIC_INK, rect_large, 0, &mut out);
            assert_eq!(out.capacity(), cap_after_large);
        }
    }

    #[test]
    fn resolve_with_fallback_handles_extreme_lod_without_panic() {
        let mgr = SparseTileManager::new(16);
        let key = TileKey {
            page_index: 0,
            layer_kind: LAYER_STATIC_INK,
            lod_level: 40,
            tile_x: 12,
            tile_y: -7,
        };
        assert!(mgr.resolve_with_fallback(key).is_none());

        assert!(mgr
            .resolve_with_fallback(TileKey {
                lod_level: i32::MAX,
                ..key
            })
            .is_none());
        let min_key = TileKey {
            lod_level: i32::MIN,
            ..key
        };
        assert!(mgr.resolve_with_fallback(min_key).is_none());
    }

    #[test]
    fn trim_to_zero_clears_dirty_set_and_queue() {
        let mut mgr = SparseTileManager::new(16);
        let k = TileKey {
            page_index: 0,
            layer_kind: LAYER_STATIC_INK,
            lod_level: 0,
            tile_x: 1,
            tile_y: 2,
        };
        mgr.acquire_slot(k);
        mgr.enqueue_dirty(k);
        assert!(mgr.has_dirty());
        mgr.trim_to(0);
        assert!(mgr.dirty_set.is_empty());
        assert!(!mgr.has_dirty());
        assert!(mgr.pop_dirty().is_none());
    }

    #[test]
    fn select_lod_never_under_samples_intermediate_scales() {
        for eff_scale in [1.0_f32, 2.0, 2.4, 3.0, 3.6, 4.0] {
            let lod = select_lod(eff_scale);
            let lod_scale = 2.0_f32.powi(lod);
            assert!(
                lod_scale >= eff_scale * 0.9 && lod_scale >= eff_scale,
                "effScale={eff_scale} chose lod={lod} (lod_scale={lod_scale})"
            );
        }
    }
}
