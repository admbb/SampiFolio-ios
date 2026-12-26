import Foundation

struct SFOverlaySnapshotPair {
    let pageIndex: UInt32
    let before: PageOverlay
    let after: PageOverlay
}

enum SFWorkspaceUndoRecord {
    case ink(label: String)
    case overlay(SFOverlaySnapshotPair, label: String)
    case composite(SFOverlaySnapshotPair, label: String)

    var label: String {
        switch self {
        case .ink(let label), .overlay(_, let label), .composite(_, let label): return label
        }
    }
}

struct SFWorkspaceUndoBackend {
    var inkPushSeq: () -> UInt64
    var undoInk: () -> Bool
    var redoInk: () -> Bool
    var canUndoInk: () -> Bool
    var applyOverlay: (PageOverlay, UInt32, @escaping (Bool) -> Void) -> Void
    var wakeCanvas: () -> Void
    var onStateChanged: () -> Void
}

final class SFWorkspaceUndoCoordinator {
    private let backend: SFWorkspaceUndoBackend
    private let maxHistoryDepth: Int
    private var undoStack: [SFWorkspaceUndoRecord] = []
    private var redoStack: [SFWorkspaceUndoRecord] = []
    private var observedSequence: UInt64
    private var hasTrimmedHistory = false
    private(set) var isBusy = false

    init(maxHistoryDepth: Int = 64, backend: SFWorkspaceUndoBackend) {
        self.maxHistoryDepth = max(1, maxHistoryDepth)
        self.backend = backend
        self.observedSequence = backend.inkPushSeq()
    }

    var canUndo: Bool { !isBusy && (!undoStack.isEmpty || (!hasTrimmedHistory && backend.canUndoInk())) }
    var canRedo: Bool { !isBusy && !redoStack.isEmpty }

    @discardableResult
    func syncInkMutationIfCommitted(label: String = "笔迹") -> Bool {
        guard !isBusy else { return false }
        let seq = backend.inkPushSeq()
        guard seq > observedSequence else { return false }
        let delta = seq - observedSequence
        if delta > UInt64(maxHistoryDepth) {
            hasTrimmedHistory = true
        }
        let count = Int(min(delta, UInt64(maxHistoryDepth)))
        observedSequence = seq
        for _ in 0..<count { push(.ink(label: label)) }
        return true
    }

    func recordOverlayMutation(pageIndex: UInt32, before: PageOverlay, after: PageOverlay, label: String = "卡片修改") {
        guard before != after else { return }
        _ = syncInkMutationIfCommitted()
        push(.overlay(.init(pageIndex: pageIndex, before: before, after: after), label: label))
    }

    func performCompositeTransaction(label: String, pageIndex: UInt32, before: PageOverlay, after: PageOverlay, mutateInk: () -> Bool, completion: @escaping (Bool) -> Void) {
        guard !isBusy else { completion(false); return }
        _ = syncInkMutationIfCommitted()
        let seq = backend.inkPushSeq()
        guard mutateInk(), backend.inkPushSeq() > seq else { completion(false); return }
        observedSequence = backend.inkPushSeq()
        // A new Rust mutation invalidates its redo stack even if the overlay save later fails.
        redoStack.removeAll()
        isBusy = true
        backend.onStateChanged()
        backend.applyOverlay(after, pageIndex) { [weak self] success in
            guard let self else { completion(false); return }
            if success {
                self.push(.composite(.init(pageIndex: pageIndex, before: before, after: after), label: label))
            } else {
                _ = self.backend.undoInk()
                self.observedSequence = self.backend.inkPushSeq()
            }
            self.isBusy = false
            self.backend.wakeCanvas()
            self.backend.onStateChanged()
            completion(success)
        }
    }

    func undo(completion: @escaping (SFWorkspaceUndoRecord?) -> Void) { perform(undoing: true, completion: completion) }
    func redo(completion: @escaping (SFWorkspaceUndoRecord?) -> Void) { perform(undoing: false, completion: completion) }

    private func perform(undoing: Bool, completion: @escaping (SFWorkspaceUndoRecord?) -> Void) {
        guard !isBusy else { completion(nil); return }
        _ = syncInkMutationIfCommitted()
        let record: SFWorkspaceUndoRecord
        if undoing {
            guard let candidate = undoStack.last else {
                guard !hasTrimmedHistory else { completion(nil); return }
                guard backend.undoInk() else { completion(nil); return }
                let fallback = SFWorkspaceUndoRecord.ink(label: "笔迹")
                redoStack.append(fallback); backend.wakeCanvas(); backend.onStateChanged(); completion(fallback); return
            }
            record = candidate
        } else {
            guard let candidate = redoStack.last else { completion(nil); return }
            record = candidate
        }
        let moveRecord: () -> Void = {
            if undoing { _ = self.undoStack.popLast(); self.redoStack.append(record) }
            else { _ = self.redoStack.popLast(); self.undoStack.append(record) }
        }
        switch record {
        case .ink:
            guard undoing ? backend.undoInk() : backend.redoInk() else { completion(nil); return }
            moveRecord(); backend.wakeCanvas(); backend.onStateChanged(); completion(record)
        case .overlay(let pair, _), .composite(let pair, _):
            let composite: Bool
            if case .composite = record { composite = true } else { composite = false }
            if composite && !(undoing ? backend.undoInk() : backend.redoInk()) { completion(nil); return }
            isBusy = true; backend.onStateChanged()
            backend.applyOverlay(undoing ? pair.before : pair.after, pair.pageIndex) { [weak self] success in
                guard let self else { completion(nil); return }
                if success { moveRecord() }
                else if composite { _ = undoing ? self.backend.redoInk() : self.backend.undoInk() }
                self.isBusy = false; self.backend.wakeCanvas(); self.backend.onStateChanged()
                completion(success ? record : nil)
            }
        }
    }

    func reset() {
        undoStack.removeAll(); redoStack.removeAll(); hasTrimmedHistory = false; observedSequence = backend.inkPushSeq()
        backend.onStateChanged()
    }

    private func push(_ record: SFWorkspaceUndoRecord) {
        undoStack.append(record)
        if undoStack.count > maxHistoryDepth {
            hasTrimmedHistory = true
            undoStack.removeFirst(undoStack.count - maxHistoryDepth)
        }
        redoStack.removeAll()
        backend.onStateChanged()
    }
}
