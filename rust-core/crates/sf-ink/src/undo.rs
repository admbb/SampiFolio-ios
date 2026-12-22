//! CRDT-compatible undo/redo history emitting compensating append-only events.
//! Tracks `page_id` per entry so cross-page undo/redo always targets the origin page (N2b fix).

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum UndoEntry {
    AddStroke { page_id: String, stroke_id: String },
    EraseStroke { page_id: String, stroke_id: String },
}

#[derive(Default, Debug)]
pub struct UndoStack {
    undo: Vec<UndoEntry>,
    redo: Vec<UndoEntry>,
}

impl UndoStack {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn push(&mut self, entry: UndoEntry) {
        self.undo.push(entry);
        self.redo.clear();
    }

    pub fn pop_undo(&mut self) -> Option<UndoEntry> {
        let item = self.undo.pop()?;
        self.redo.push(item.clone());
        Some(item)
    }

    pub fn pop_redo(&mut self) -> Option<UndoEntry> {
        let item = self.redo.pop()?;
        self.undo.push(item.clone());
        Some(item)
    }

    pub fn can_undo(&self) -> bool {
        !self.undo.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.redo.is_empty()
    }
}
