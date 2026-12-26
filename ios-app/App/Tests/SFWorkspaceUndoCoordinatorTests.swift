import XCTest
import CSampiFolioCore
import SFModel
@testable import SampiFolioApp

@MainActor
final class SFWorkspaceUndoCoordinatorTests: XCTestCase {
    func testRealEngineFormulaReplaceSingleStepUndoRedo() throws {
        let device: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16)
        let config = SFEngineConfig(device_id: device, tile_pool_capacity: 64, max_live_vertices: 1024, max_compute_cubics: 1024, max_compute_styles: 128)
        let engine = try XCTUnwrap(sf_engine_create(config))
        defer { sf_engine_destroy(engine) }
        var request = SFFrameRequest()
        request.viewport_w = 1024; request.viewport_h = 768; request.camera_scale = 1; request.content_scale = 2
        func sample(_ x: Float, _ y: Float, _ phase: UInt8) {
            var input = SFRawInputSample()
            input.x = x; input.y = y; input.force = 0.7; input.phase = phase
            XCTAssertTrue(sf_input_push_sample(engine, input))
        }
        sf_engine_set_brush(engine, 6, 0, 0xFF000000, 2, 1)
        for y in [Float(40), Float(100)] {
            sample(40, y, UInt8(SF_SAMPLE_PHASE_BEGAN))
            sample(100, y + 30, UInt8(SF_SAMPLE_PHASE_MOVED))
            sample(100, y + 30, UInt8(SF_SAMPLE_PHASE_ENDED))
            _ = sf_engine_step_frame(engine, request)
        }
        sf_engine_set_brush(engine, 11, 0, 0xFF000000, 2, 1)
        sample(10, 10, UInt8(SF_SAMPLE_PHASE_BEGAN))
        sample(140, 10, UInt8(SF_SAMPLE_PHASE_MOVED))
        sample(140, 160, UInt8(SF_SAMPLE_PHASE_MOVED))
        sample(10, 160, UInt8(SF_SAMPLE_PHASE_ENDED))
        _ = sf_engine_step_frame(engine, request)
        var bounds: [Float] = [0, 0, 0, 0]
        XCTAssertEqual(sf_engine_selection_bounds(engine, &bounds), 2)
        var overlay = PageOverlay()
        var replacement = PageOverlay()
        replacement.cards.append(.formula(SFFormulaItem(worldRect: CGRect(x: 40, y: 40, width: 120, height: 52), latex: "x+1")))
        let coordinator = SFWorkspaceUndoCoordinator(backend: SFWorkspaceUndoBackend(
            inkPushSeq: { sf_engine_undo_push_seq(engine) }, undoInk: { sf_engine_undo(engine) }, redoInk: { sf_engine_redo(engine) },
            canUndoInk: { sf_engine_can_undo(engine) },
            applyOverlay: { page, _, completion in overlay = page; completion(true) }, wakeCanvas: {}, onStateChanged: {}
        ))
        coordinator.performCompositeTransaction(label: "公式替换", pageIndex: 0, before: overlay, after: replacement, mutateInk: {
            sf_engine_delete_selection(engine) == 2
        }) { XCTAssertTrue($0) }
        XCTAssertEqual(sf_engine_step_frame(engine, request).total_strokes, 0)
        coordinator.undo { XCTAssertNotNil($0) }
        XCTAssertEqual(sf_engine_step_frame(engine, request).total_strokes, 2)
        XCTAssertEqual(overlay, PageOverlay())
        coordinator.redo { XCTAssertNotNil($0) }
        XCTAssertEqual(sf_engine_step_frame(engine, request).total_strokes, 0)
        XCTAssertEqual(overlay, replacement)
    }
    func testInterleavedInkOverlayAndCompositeUndoRedo() {
        var sequence: UInt64 = 0
        var ink = 0
        var overlay = PageOverlay()
        var changed = PageOverlay()
        changed.bookmarked = true
        let coordinator = SFWorkspaceUndoCoordinator(backend: SFWorkspaceUndoBackend(
            inkPushSeq: { sequence },
            undoInk: { guard ink > 0 else { return false }; ink -= 1; return true },
            redoInk: { ink += 1; return true },
            canUndoInk: { ink > 0 },
            applyOverlay: { page, _, completion in overlay = page; completion(true) },
            wakeCanvas: {}, onStateChanged: {}
        ))
        XCTAssertFalse(coordinator.syncInkMutationIfCommitted())
        sequence += 1; ink += 1
        XCTAssertTrue(coordinator.syncInkMutationIfCommitted())
        coordinator.recordOverlayMutation(pageIndex: 0, before: overlay, after: changed)
        overlay = changed
        coordinator.performCompositeTransaction(label: "公式替换", pageIndex: 0, before: changed, after: PageOverlay(), mutateInk: {
            sequence += 1; ink += 1; return true
        }) { XCTAssertTrue($0) }
        sequence += 1; ink += 1
        coordinator.syncInkMutationIfCommitted()
        coordinator.undo { XCTAssertEqual($0?.label, "笔迹") }
        coordinator.undo { XCTAssertEqual($0?.label, "公式替换") }
        XCTAssertEqual(ink, 1); XCTAssertEqual(overlay, changed)
        coordinator.undo { XCTAssertEqual($0?.label, "卡片修改") }
        coordinator.undo { XCTAssertEqual($0?.label, "笔迹") }
        XCTAssertEqual(ink, 0); XCTAssertEqual(overlay, PageOverlay())
        for _ in 0..<4 { coordinator.redo { XCTAssertNotNil($0) } }
        XCTAssertEqual(ink, 3); XCTAssertEqual(overlay, PageOverlay())
    }

    func testCompositeSaveFailureRestoresInkAndDoesNotCreateHistory() {
        var sequence: UInt64 = 0
        var undos = 0
        let coordinator = SFWorkspaceUndoCoordinator(backend: SFWorkspaceUndoBackend(
            inkPushSeq: { sequence }, undoInk: { undos += 1; return true }, redoInk: { true },
            canUndoInk: { false }, applyOverlay: { _, _, completion in completion(false) },
            wakeCanvas: {}, onStateChanged: {}
        ))
        coordinator.performCompositeTransaction(label: "公式替换", pageIndex: 0, before: PageOverlay(), after: PageOverlay(), mutateInk: {
            sequence += 1; return true
        }) { XCTAssertFalse($0) }
        XCTAssertEqual(undos, 1)
        XCTAssertFalse(coordinator.canUndo)
        XCTAssertFalse(coordinator.canRedo)
    }

    func testNoSequenceAdvanceDoesNotSaveOverlay() {
        var saves = 0
        let coordinator = SFWorkspaceUndoCoordinator(backend: SFWorkspaceUndoBackend(
            inkPushSeq: { 0 }, undoInk: { false }, redoInk: { false }, canUndoInk: { false },
            applyOverlay: { _, _, completion in saves += 1; completion(true) }, wakeCanvas: {}, onStateChanged: {}
        ))
        coordinator.performCompositeTransaction(label: "公式替换", pageIndex: 0, before: PageOverlay(), after: PageOverlay(), mutateInk: { true }) { XCTAssertFalse($0) }
        XCTAssertEqual(saves, 0)
        XCTAssertFalse(coordinator.canUndo)
    }

    func testNewMutationAfterUndoClearsRedo() {
        var sequence: UInt64 = 0
        let coordinator = SFWorkspaceUndoCoordinator(backend: SFWorkspaceUndoBackend(
            inkPushSeq: { sequence }, undoInk: { true }, redoInk: { true }, canUndoInk: { false },
            applyOverlay: { _, _, completion in completion(true) }, wakeCanvas: {}, onStateChanged: {}
        ))
        sequence += 1
        coordinator.syncInkMutationIfCommitted()
        coordinator.undo { XCTAssertNotNil($0) }
        XCTAssertTrue(coordinator.canRedo)
        sequence += 1
        coordinator.syncInkMutationIfCommitted()
        XCTAssertFalse(coordinator.canRedo)
    }

    func testFailedCompositeUndoRestoresInkAndKeepsHistory() {
        var sequence: UInt64 = 0
        var ink = 0
        var allowSave = true
        let coordinator = SFWorkspaceUndoCoordinator(backend: SFWorkspaceUndoBackend(
            inkPushSeq: { sequence }, undoInk: { ink -= 1; return true }, redoInk: { ink += 1; return true },
            canUndoInk: { ink > 0 }, applyOverlay: { _, _, completion in completion(allowSave) },
            wakeCanvas: {}, onStateChanged: {}
        ))
        coordinator.performCompositeTransaction(label: "公式替换", pageIndex: 0, before: PageOverlay(), after: PageOverlay(), mutateInk: {
            sequence += 1; ink += 1; return true
        }) { XCTAssertTrue($0) }
        allowSave = false
        coordinator.undo { XCTAssertNil($0) }
        XCTAssertEqual(ink, 1)
        XCTAssertTrue(coordinator.canUndo)
        XCTAssertFalse(coordinator.canRedo)
    }

    func testCompositeUndoBeyondHistoryLimit() {
        var sequence: UInt64 = 0
        var ink = 0
        var overlay = PageOverlay()
        let before = PageOverlay()
        var after = PageOverlay()
        after.cards.append(.formula(SFFormulaItem(worldRect: CGRect(x: 10, y: 10, width: 120, height: 48), latex: "x^2")))
        let coordinator = SFWorkspaceUndoCoordinator(maxHistoryDepth: 4, backend: SFWorkspaceUndoBackend(
            inkPushSeq: { sequence },
            undoInk: { guard ink > 0 else { return false }; ink -= 1; return true },
            redoInk: { ink += 1; return true },
            canUndoInk: { ink > 0 },
            applyOverlay: { page, _, completion in overlay = page; completion(true) },
            wakeCanvas: {},
            onStateChanged: {}
        ))

        // Composite formula replacement (1 ink mutation + 1 overlay mutation).
        coordinator.performCompositeTransaction(label: "公式替换", pageIndex: 0, before: before, after: after, mutateInk: {
            sequence += 1; ink += 1; return true
        }) { XCTAssertTrue($0) }
        XCTAssertEqual(ink, 1)
        XCTAssertEqual(overlay, after)

        // Push 4 more ink strokes, trimming the composite record out of the Swift history window.
        for _ in 0..<4 {
            sequence += 1
            ink += 1
            XCTAssertTrue(coordinator.syncInkMutationIfCommitted())
        }

        // Undo the 4 retained ink strokes.
        for _ in 0..<4 {
            var undone: SFWorkspaceUndoRecord?
            coordinator.undo { undone = $0 }
            XCTAssertEqual(undone?.label, "笔迹")
        }

        // History boundary was trimmed: MUST refuse raw Rust fallback so the composite op is never split.
        XCTAssertFalse(coordinator.canUndo)
        var extraUndo: SFWorkspaceUndoRecord?
        coordinator.undo { extraUndo = $0 }
        XCTAssertNil(extraUndo)
        XCTAssertEqual(ink, 1, "Rust ink must not be undone once the composite record was trimmed")
        XCTAssertEqual(overlay, after)
    }
}
