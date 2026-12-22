//! Fast 2D uniform-grid spatial index for 100k+ strokes: viewport culling,
//! eraser hit-testing, and lasso queries in sub-millisecond time.

use std::collections::{HashMap, HashSet};

pub const CELL_SIZE: f32 = 256.0;

#[inline]
fn aabb_overlaps(a: [f32; 4], b: [f32; 4]) -> bool {
    a[0] <= b[2] && a[2] >= b[0] && a[1] <= b[3] && a[3] >= b[1]
}

#[derive(Default)]
pub struct SpatialIndex {
    bounds: HashMap<u64, [f32; 4]>,
    cells: HashMap<(i32, i32), Vec<u64>>,
}

impl SpatialIndex {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn clear(&mut self) {
        self.bounds.clear();
        self.cells.clear();
    }

    pub fn len(&self) -> usize {
        self.bounds.len()
    }

    pub fn is_empty(&self) -> bool {
        self.bounds.is_empty()
    }

    fn cell_range(aabb: [f32; 4]) -> (i32, i32, i32, i32) {
        (
            (aabb[0] / CELL_SIZE).floor() as i32,
            (aabb[1] / CELL_SIZE).floor() as i32,
            (aabb[2] / CELL_SIZE).floor() as i32,
            (aabb[3] / CELL_SIZE).floor() as i32,
        )
    }

    pub fn insert(&mut self, id: u64, aabb: [f32; 4]) {
        if self.bounds.contains_key(&id) {
            self.remove(id);
        }
        self.bounds.insert(id, aabb);
        let (x0, y0, x1, y1) = Self::cell_range(aabb);
        for cy in y0..=y1 {
            for cx in x0..=x1 {
                self.cells.entry((cx, cy)).or_default().push(id);
            }
        }
    }

    pub fn remove(&mut self, id: u64) {
        if let Some(aabb) = self.bounds.remove(&id) {
            let (x0, y0, x1, y1) = Self::cell_range(aabb);
            for cy in y0..=y1 {
                for cx in x0..=x1 {
                    if let Some(bucket) = self.cells.get_mut(&(cx, cy)) {
                        bucket.retain(|&item| item != id);
                    }
                }
            }
        }
    }

    /// Queries all IDs whose AABB intersects `query_aabb`.
    pub fn query(&self, query_aabb: [f32; 4], out: &mut Vec<u64>) {
        out.clear();
        let mut seen = HashSet::new();
        let (x0, y0, x1, y1) = Self::cell_range(query_aabb);
        for cy in y0..=y1 {
            for cx in x0..=x1 {
                if let Some(bucket) = self.cells.get(&(cx, cy)) {
                    for &id in bucket {
                        if seen.insert(id) {
                            if let Some(&b) = self.bounds.get(&id) {
                                if aabb_overlaps(b, query_aabb) {
                                    out.push(id);
                                }
                            }
                        }
                    }
                }
            }
        }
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
}
