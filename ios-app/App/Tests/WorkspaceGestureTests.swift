import XCTest
import UIKit
@testable import SampiFolioApp

@MainActor
final class WorkspaceGestureTests: XCTestCase {
    private let rect = CGRect(x: 100, y: 100, width: 200, height: 100)

    func testLassoOwnerCommitsFinalTranslationOnce() {
        let layer = CanvasOverlayLayerView(frame: rect)
        layer.position(worldToScreen: { _ in CGPoint(x: 20, y: 10) }, scale: 2)
        layer.lassoScreenRect = rect
        var begins = 0
        var finishes: [Bool] = []
        var offsets: [CGPoint] = []
        layer.onBeginTransformSelection = { begins += 1; return true }
        layer.onPreviewTransformSelection = { x, y, scale, anchor in
            XCTAssertEqual(scale, 1)
            XCTAssertEqual(anchor, CGPoint(x: 90, y: 70))
            offsets.append(CGPoint(x: x, y: y))
            return true
        }
        layer.onCommitTransformSelection = { finishes.append($0) }
        layer.transformLasso(cornerTag: nil, phase: .began, translation: .zero)
        layer.transformLasso(cornerTag: 1, phase: .began, translation: .zero)
        layer.transformLasso(cornerTag: 1, phase: .cancelled, translation: .zero)
        layer.transformLasso(cornerTag: nil, phase: .changed, translation: CGPoint(x: 10, y: 8))
        layer.transformLasso(cornerTag: nil, phase: .ended, translation: CGPoint(x: 16, y: -4))
        layer.transformLasso(cornerTag: nil, phase: .ended, translation: .zero)
        XCTAssertEqual(begins, 1)
        XCTAssertEqual(offsets, [CGPoint(x: 5, y: 4), CGPoint(x: 8, y: -2)])
        XCTAssertEqual(finishes, [false])
    }

    func testLassoInvalidationRollsBackAndIgnoresLateEvents() {
        let layer = CanvasOverlayLayerView(frame: rect)
        var finishes: [Bool] = []
        var allowBegin = false
        layer.onBeginTransformSelection = { allowBegin }
        layer.onCommitTransformSelection = { finishes.append($0) }
        layer.onPreviewTransformSelection = { _, _, factor, anchor in
            XCTAssertEqual(factor, 1.5)
            XCTAssertEqual(anchor, CGPoint(x: 300, y: 200))
            return false
        }
        for n in 0...4 {
            layer.lassoScreenRect = rect
            layer.transformLasso(cornerTag: 0, phase: .began, translation: .zero)
            switch n {
            case 0: allowBegin = true
            case 1: layer.lassoScreenRect = nil
            case 2: layer.position(worldToScreen: { $0 }, scale: 2)
            case 3: layer.transformLasso(cornerTag: 0, phase: .changed, translation: CGPoint(x: CGFloat.nan, y: 0))
            default: break
            }
            layer.transformLasso(cornerTag: 0, phase: .ended, translation: CGPoint(x: -100, y: -50))
            layer.position(worldToScreen: { $0 }, scale: 1)
        }
        XCTAssertEqual(finishes, [true, true, true, true])
    }

    func testFollowedZoomUsesVisibleCenterAndRejectsUnrepresentableOffsets() {
        let anchor = CGPoint(x: 440, y: 360)
        let valid = RoomSync.ViewportSync(pageIndex: 2, centerX: 120, centerY: 60, scale: 2)
        XCTAssertEqual(WorkspaceViewController.followedOffset(valid, anchor: anchor), CGPoint(x: 200, y: 240))
        for x in [Double.nan, .infinity, .greatestFiniteMagnitude, 1e40] {
            let bad = RoomSync.ViewportSync(pageIndex: 2, centerX: x, centerY: 40, scale: 8)
            XCTAssertNil(WorkspaceViewController.followedOffset(bad, anchor: anchor))
        }
    }

    func testBlankTapDoesNotCompeteWithNavigationOrUndo() {
        let controller = WorkspaceViewController()
        let tap = UITapGestureRecognizer()
        let undo = UITapGestureRecognizer()
        undo.numberOfTouchesRequired = 2
        for other in [UIPanGestureRecognizer(), UIPinchGestureRecognizer(), undo] as [UIGestureRecognizer] {
            XCTAssertFalse(controller.gestureRecognizer(tap, shouldRecognizeSimultaneouslyWith: other))
        }
    }
}
