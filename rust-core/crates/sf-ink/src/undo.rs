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

use std::collections::VecDeque;

const MAX_UNDO_ENTRIES: usize = 512;

#[derive(Default, Debug)]
pub struct UndoStack {
    undo: VecDeque<UndoEntry>,
    redo: Vec<UndoEntry>,
    group: Option<Vec<UndoEntry>>,
    push_seq: u64,
}

impl UndoStack {
    pub fn new() -> Self {
        Self::default()
    }

    fn trim_undo(&mut self) {
        while self.undo.len() > MAX_UNDO_ENTRIES {
            self.undo.pop_front();
        }
    }

    pub fn begin_group(&mut self) {
        self.finish_group();
        self.group = Some(Vec::new());
    }
    pub fn finish_group(&mut self) {
        if let Some(entries) = self.group.take() {
            if !entries.is_empty() {
                self.undo.push_back(UndoEntry::Batch(entries));
                self.push_seq = self.push_seq.saturating_add(1);
                self.trim_undo();
                self.redo.clear();
            }
        }
    }
    pub fn push(&mut self, entry: UndoEntry) {
        if let Some(group) = &mut self.group {
            group.push(entry);
            return;
        }
        self.undo.push_back(entry);
        self.push_seq = self.push_seq.saturating_add(1);
        self.trim_undo();
        self.redo.clear();
    }

    pub fn pop_undo(&mut self) -> Option<UndoEntry> {
        let item = self.undo.pop_back()?;
        self.redo.push(item.clone());
        Some(item)
    }

    pub fn pop_redo(&mut self) -> Option<UndoEntry> {
        let item = self.redo.pop()?;
        self.undo.push_back(item.clone());
        self.trim_undo();
        Some(item)
    }

    pub fn can_undo(&self) -> bool {
        !self.undo.is_empty()
    }

    pub fn push_seq(&self) -> u64 {
        self.push_seq
    }

    pub fn can_redo(&self) -> bool {
        !self.redo.is_empty()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sequence_tracks_new_commits_not_empty_groups_or_redo() {
        let mut stack = UndoStack::new();
        stack.begin_group();
        stack.finish_group();
        assert_eq!(stack.push_seq(), 0);
        let entry = UndoEntry::AddStroke {
            page_id: "p".into(),
            stroke_id: "s".into(),
        };
        stack.push(entry.clone());
        assert_eq!(stack.push_seq(), 1);
        assert!(stack.pop_undo().is_some());
        assert!(stack.pop_redo().is_some());
        assert_eq!(stack.push_seq(), 1);
        stack.begin_group();
        stack.push(entry.clone());
        stack.push(entry);
        assert_eq!(stack.push_seq(), 1);
        stack.finish_group();
        assert_eq!(stack.push_seq(), 2);
    }

    #[test]
    fn undo_stack_caps_at_max_entries_dropping_oldest() {
        let mut stack = UndoStack::new();
        for i in 0..(MAX_UNDO_ENTRIES + 50) {
            stack.push(UndoEntry::AddStroke {
                page_id: "p0".into(),
                stroke_id: format!("s{i}"),
            });
        }
        let mut popped = 0usize;
        let mut last = None;
        while let Some(e) = stack.pop_undo() {
            last = Some(e);
            popped += 1;
        }
        assert_eq!(popped, MAX_UNDO_ENTRIES);
        assert_eq!(
            last,
            Some(UndoEntry::AddStroke {
                page_id: "p0".into(),
                stroke_id: "s50".into(),
            })
        );
    }
}
