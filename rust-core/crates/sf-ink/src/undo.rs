//! CRDT-compatible undo/redo history emitting compensating append-only events.
//! Tracks `page_id` per entry so cross-page undo/redo always targets the origin page (N2b fix).

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum UndoEntry {
    AddStroke {
        page_id: String,
        stroke_id: String,
    },
    EraseStroke {
        page_id: String,
        stroke_id: String,
    },
    Batch(Vec<UndoEntry>),
    Translate {
        page_id: String,
        ids: Vec<String>,
        dx_bits: u32,
        dy_bits: u32,
    },
    Scale {
        page_id: String,
        ids: Vec<String>,
        cx_bits: u32,
        cy_bits: u32,
        factor_bits: u32,
    },
}

#[derive(Default, Debug)]
pub struct UndoStack {
    undo: Vec<UndoEntry>,
    redo: Vec<UndoEntry>,
    group: Option<Vec<UndoEntry>>,
}

impl UndoStack {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn begin_group(&mut self) {
        self.finish_group();
        self.group = Some(Vec::new());
    }
    pub fn finish_group(&mut self) {
        if let Some(entries) = self.group.take() {
            if !entries.is_empty() {
                self.undo.push(UndoEntry::Batch(entries));
                self.redo.clear();
            }
        }
    }
    pub fn push(&mut self, entry: UndoEntry) {
        if let Some(group) = &mut self.group {
            group.push(entry);
            return;
        }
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
