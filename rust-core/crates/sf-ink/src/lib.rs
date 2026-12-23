//! Zero-ARC / zero-copy ink engine: cache-line-aligned lock-free SPSC ring buffer,
//! 1-Euro smoothing, nib physics, Bézier fitting, predicted tail replacement,
//! Layer A live ribbon builder, smart-shape recognizer, spatial index, and CRDT undo.

pub mod curve_fit;
pub mod eraser;
pub mod filter;
pub mod geometry;
pub mod lasso;
pub mod live_ribbon;
pub mod nib;
pub mod ring_buffer;
pub mod smart_shape;
pub mod spatial_index;
pub mod undo;
