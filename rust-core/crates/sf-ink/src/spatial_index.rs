//! Fast 2D uniform-grid spatial index for 100k+ strokes: viewport culling,
//! eraser hit-testing, and lasso queries in sub-millisecond time.

use std::collections::{HashMap, HashSet};

pub const CELL_SIZE: f32 = 256.0;
const MAX_WORLD_COORD: f32 = 1_000_000.0;
const MAX_CELL_SPAN_PER_AXIS: i32 = 512;
// A diagonal can occupy 513² buckets without exceeding the axis bound.
const MAX_CELLS: i64 = 4096;

#[inline]
fn aabb_overlaps(a: [f32; 4], b: [f32; 4]) -> bool {
    a[0] <= b[2] && a[2] >= b[0] && a[1] <= b[3] && a[3] >= b[1]
}

#[derive(Default)]
pub struct SpatialIndex {
    bounds: HashMap<u64, [f32; 4]>,
    cells: HashMap<(i32, i32), Vec<u64>>,
    oversized: HashSet<u64>,
}

impl SpatialIndex {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn clear(&mut self) {
        self.bounds.clear();
        self.cells.clear();
        self.oversized.clear();
    }

    pub fn len(&self) -> usize {
        self.bounds.len()
    }

    pub fn is_empty(&self) -> bool {
        self.bounds.is_empty()
    }

    /// Clamps finite AABBs to safe world bounds and detects spans exceeding `MAX_CELL_SPAN_PER_AXIS`.
    fn cell_bounds_checked(aabb: [f32; 4]) -> Option<(i32, i32, i32, i32, bool)> {
        if !aabb.iter().all(|v| v.is_finite()) || aabb[2] < aabb[0] || aabb[3] < aabb[1] {
            return None;
        }
        let min_x = aabb[0].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD);
        let min_y = aabb[1].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD);
        let max_x = aabb[2].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD);
        let max_y = aabb[3].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD);

        let x0 = (min_x / CELL_SIZE).floor() as i32;
        let y0 = (min_y / CELL_SIZE).floor() as i32;
        let x1 = (max_x / CELL_SIZE).floor() as i32;
        let y1 = (max_y / CELL_SIZE).floor() as i32;
        let span_x = i64::from(x1) - i64::from(x0);
        let span_y = i64::from(y1) - i64::from(y0);
        let oversized = span_x > i64::from(MAX_CELL_SPAN_PER_AXIS)
            || span_y > i64::from(MAX_CELL_SPAN_PER_AXIS)
            || (span_x + 1) * (span_y + 1) > MAX_CELLS;
        Some((x0, y0, x1, y1, oversized))
    }

    pub fn insert(&mut self, id: u64, aabb: [f32; 4]) {
        let Some((x0, y0, x1, y1, oversized)) = Self::cell_bounds_checked(aabb) else {
            return;
        };
        if self.bounds.contains_key(&id) {
            self.remove(id);
        }
        let clamped = [
            aabb[0].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD),
            aabb[1].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD),
            aabb[2].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD),
            aabb[3].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD),
        ];
        self.bounds.insert(id, clamped);
        if oversized {
            self.oversized.insert(id);
            return;
        }
        for cy in y0..=y1 {
            for cx in x0..=x1 {
                self.cells.entry((cx, cy)).or_default().push(id);
            }
        }
    }

    pub fn remove(&mut self, id: u64) {
        if let Some(aabb) = self.bounds.remove(&id) {
            if self.oversized.remove(&id) {
                return;
            }
            if let Some((x0, y0, x1, y1, oversized)) = Self::cell_bounds_checked(aabb) {
                if oversized {
                    return;
                }
                for cy in y0..=y1 {
                    for cx in x0..=x1 {
                        let key = (cx, cy);
                        let remove_bucket = if let Some(bucket) = self.cells.get_mut(&key) {
                            bucket.retain(|&item| item != id);
                            bucket.is_empty()
                        } else {
                            false
                        };
                        if remove_bucket {
                            self.cells.remove(&key);
                        }
                    }
                }
            }
        }
    }

    /// Tile scheduling only needs one hit. Stop early without collecting or
    /// hashing every matching stroke on every frame.
    pub fn intersects(&self, query: [f32; 4]) -> bool {
        let Some((x0, y0, x1, y1, oversized)) = Self::cell_bounds_checked(query) else {
            return false;
        };
        let rect = query.map(|v| v.clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD));
        if oversized {
            return self.bounds.values().any(|&b| aabb_overlaps(b, rect));
        }
        let hits = |id: &u64| self.bounds.get(id).is_some_and(|&b| aabb_overlaps(b, rect));
        for cy in y0..=y1 {
            for cx in x0..=x1 {
                if self
                    .cells
                    .get(&(cx, cy))
                    .is_some_and(|bucket| bucket.iter().any(hits))
                {
                    return true;
                }
            }
        }
        self.oversized.iter().any(hits)
    }

    /// Queries all IDs whose AABB intersects `query_aabb`, reusing caller scratch buffers.
    pub fn query_with_scratch(
        &self,
        query_aabb: [f32; 4],
        out: &mut Vec<u64>,
        seen: &mut HashSet<u64>,
    ) {
        out.clear();
        seen.clear();
        let Some((x0, y0, x1, y1, oversized)) = Self::cell_bounds_checked(query_aabb) else {
            return;
        };
        let clamped = [
            query_aabb[0].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD),
            query_aabb[1].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD),
            query_aabb[2].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD),
            query_aabb[3].clamp(-MAX_WORLD_COORD, MAX_WORLD_COORD),
        ];
        if oversized {
            for (&id, &b) in &self.bounds {
                if aabb_overlaps(b, clamped) {
                    out.push(id);
                }
            }
            return;
        }
        for cy in y0..=y1 {
            for cx in x0..=x1 {
                if let Some(bucket) = self.cells.get(&(cx, cy)) {
                    for &id in bucket {
                        if seen.insert(id) {
                            if let Some(&b) = self.bounds.get(&id) {
                                if aabb_overlaps(b, clamped) {
                                    out.push(id);
                                }
                            }
                        }
                    }
                }
            }
        }
        for &id in &self.oversized {
            if seen.insert(id) {
                if let Some(&b) = self.bounds.get(&id) {
                    if aabb_overlaps(b, clamped) {
                        out.push(id);
                    }
                }
            }
        }
    }

    /// Queries all IDs whose AABB intersects `query_aabb`.
    pub fn query(&self, query_aabb: [f32; 4], out: &mut Vec<u64>) {
        let mut seen = HashSet::new();
        self.query_with_scratch(query_aabb, out, &mut seen);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spatial_index_handles_100k_strokes_and_culls() {
        let mut idx = SpatialIndex::new();
        for i in 0..100_000u64 {
            let x = ((i % 320) * 32) as f32;
            let y = ((i / 320) * 32) as f32;
            idx.insert(i, [x, y, x + 20.0, y + 20.0]);
        }
        assert_eq!(idx.len(), 100_000);

        let mut hits = Vec::new();
        idx.query([0.0, 0.0, 100.0, 100.0], &mut hits);
        assert!(!hits.is_empty());
        assert!(hits.len() < 100);
    }

    #[test]
    fn extreme_and_nan_aabbs_do_not_hang() {
        let mut idx = SpatialIndex::new();
        idx.insert(1, [f32::NAN, 0.0, 10.0, 10.0]);
        idx.insert(2, [f32::NEG_INFINITY, 0.0, f32::INFINITY, 10.0]);
        assert_eq!(idx.len(), 0);

        idx.insert(3, [-1e20, -1e20, 1e20, 1e20]);
        assert_eq!(idx.len(), 1);
        let mut hits = Vec::new();
        idx.query([-1e20, -1e20, 1e20, 1e20], &mut hits);
        assert_eq!(hits, vec![3]);
    }

    #[test]
    fn query_with_scratch_matches_query_across_repeated_calls() {
        let mut idx = SpatialIndex::new();
        for i in 0..500u64 {
            let x = ((i % 25) * 80) as f32;
            let y = ((i / 25) * 80) as f32;
            // Spanning multiple grid cells tests deduplication across buckets.
            idx.insert(i, [x, y, x + 300.0, y + 300.0]);
        }
        let queries = [
            [0.0, 0.0, 500.0, 500.0],
            [120.0, 120.0, 620.0, 620.0],
            [9000.0, 9000.0, 9200.0, 9200.0],
            [-100.0, -100.0, 100.0, 100.0],
            [f32::NAN, 0.0, 10.0, 10.0],
            [0.0, 0.0, 500.0, 500.0],
            [200.0, 200.0, 400.0, 400.0],
        ];
        let mut out_scratch = Vec::with_capacity(64);
        let mut seen_scratch = HashSet::with_capacity(64);
        let mut out_ref = Vec::new();
        let mut stable_out_cap = 0usize;
        let mut stable_seen_cap = 0usize;
        for (i, q) in queries.iter().enumerate() {
            idx.query_with_scratch(*q, &mut out_scratch, &mut seen_scratch);
            idx.query(*q, &mut out_ref);
            assert_eq!(idx.intersects(*q), !out_ref.is_empty());
            out_scratch.sort_unstable();
            out_ref.sort_unstable();
            assert_eq!(out_scratch, out_ref);
            if i == 1 {
                stable_out_cap = out_scratch.capacity();
                stable_seen_cap = seen_scratch.capacity();
            } else if i > 1 {
                assert_eq!(out_scratch.capacity(), stable_out_cap);
                assert_eq!(seen_scratch.capacity(), stable_seen_cap);
            }
        }
    }

    #[test]
    fn diagonal_uses_bounded_storage_and_remains_queryable() {
        let mut idx = SpatialIndex::new();
        let end = 512. * CELL_SIZE;
        idx.insert(42, [0., 0., end, end]);
        assert!(idx.cells.is_empty());
        assert!(idx.intersects([end, end, end, end]));
        assert!(idx.intersects([-end, -end, end, end]));
        assert!(!idx.intersects([-5., -5., -1., -1.]));
        idx.remove(42);
        assert!(!idx.intersects([0., 0., end, end]));
    }

    #[test]
    fn oversized_stroke_oversized_query_and_empty_bucket_cleanup() {
        let mut idx = SpatialIndex::new();
        let big = 600.0 * CELL_SIZE;
        idx.insert(1, [0.0, 0.0, big, big]);
        idx.insert(2, [big - 10.0, big - 10.0, big + 10.0, big + 10.0]);
        idx.insert(3, [10.0, 10.0, 30.0, 30.0]);

        let mut hits = Vec::new();
        // Far corner query must still hit the oversized stroke.
        idx.query([big - 50.0, big - 50.0, big, big], &mut hits);
        hits.sort_unstable();
        assert_eq!(hits, vec![1, 2]);

        // Oversized viewport query must hit normal + oversized strokes without missing anything.
        idx.query([-100.0, -100.0, big + 100.0, big + 100.0], &mut hits);
        hits.sort_unstable();
        assert_eq!(hits, vec![1, 2, 3]);

        idx.remove(1);
        idx.remove(2);
        idx.remove(3);
        assert!(idx.is_empty());
        assert!(idx.cells.is_empty(), "empty buckets must be removed");
    }
}
