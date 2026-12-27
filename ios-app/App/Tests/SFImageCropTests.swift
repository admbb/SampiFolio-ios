import UIKit
import XCTest
import SFModel
import SFStorage
@testable import SampiFolioApp

@MainActor
final class SFImageCropTests: XCTestCase {
    private let rect = CGRect(x: 100, y: 180, width: 400, height: 200)

    func testSelectionRequiredForCardTransformAndCrop() throws {
        let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 800, height: 700))
        overlay.fingerObjectEditingEnabled = true
        overlay.display([.image(SFImageCard(worldRect: rect, fileName: "lesson.png"), Data())])
        overlay.position(worldToScreen: { $0 }, scale: 1)
        let body = try XCTUnwrap(overlay.cardViewsForTesting.first)
        let gestures = (body.gestureRecognizers ?? []).filter { $0 is UIPanGestureRecognizer || $0 is UIPinchGestureRecognizer }
        XCTAssertEqual(gestures.count, 2)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        XCTAssertNil(overlay.hitTest(center, with: nil))
        XCTAssertTrue(gestures.allSatisfy { !$0.isEnabled })
        XCTAssertTrue(overlay.handleCanvasTapIfNeeded(at: center))
        XCTAssertTrue(overlay.hitTest(center, with: nil) === body)
        XCTAssertTrue(gestures.allSatisfy { $0.isEnabled })
        func findCrop(_ root: UIView) -> UIButton? {
            if root.accessibilityLabel == "裁剪图片" { return root as? UIButton }
            for child in root.subviews {
                if let button = findCrop(child) { return button }
            }
            return nil
        }
        let crop = try XCTUnwrap(findCrop(overlay))
        XCTAssertFalse(crop.isHidden)
        XCTAssertNotNil(crop.configuration?.image)
        XCTAssertNil(crop.configuration?.title)
        XCTAssertNotNil(crop.pointerStyleProvider)
        var index: Int?
        overlay.onCropImage = { index = $0 }
        crop.sendActions(for: .touchUpInside)
        XCTAssertEqual(index, 0)
        var live: OverlayCard?
        overlay.onLiveChange = { _, card in live = card }
        overlay.resizeCard(cornerTag: 3, phase: .began, translation: .zero)
        let delta = CGPoint(x: 100, y: 50)
        overlay.resizeCard(cornerTag: 3, phase: .changed, translation: delta)
        XCTAssertEqual(live?.rect.width, 500)
        overlay.resizeCard(cornerTag: 3, phase: .cancelled, translation: delta)
        XCTAssertEqual(live?.rect, rect)
        XCTAssertTrue(overlay.handleCanvasTapIfNeeded(at: .zero))
        XCTAssertNil(overlay.hitTest(center, with: nil))
        XCTAssertTrue(gestures.allSatisfy { !$0.isEnabled })
        overlay.display([.text(SFTextCard(worldRect: rect, text: "题目"))])
        overlay.position(worldToScreen: { $0 }, scale: 1)
        XCTAssertTrue(overlay.handleCanvasTapIfNeeded(at: center))
        XCTAssertNil(findCrop(overlay))
        XCTAssertNil(crop.superview)
        overlay.fingerObjectEditingEnabled = false
        overlay.display([.tape(SFTapeMask(worldRect: rect))])
        overlay.position(worldToScreen: { $0 }, scale: 1)
        overlay.onChange = { _, card in live = card }
        XCTAssertTrue(overlay.handleCanvasTapIfNeeded(at: center))
        guard case .tape(let tape)? = live else { return XCTFail("遮盖未响应") }
        XCTAssertTrue(tape.revealed)
    }

    func testCropEdgesAndCornersStayInside() {
        let ratios: [CGFloat?] = [nil, 1, 4.0 / 3, 16.0 / 9]
        for ratio in ratios {
            let initial = SFImageCrop.fit(ratio, in: rect)
            for x in -1...1 {
                for y in -1...1 {
                    for d in [-800, 30, 800] {
                        let box = SFImageCrop.drag(initial, in: rect, handle: CGPoint(x: x, y: y),
                                                   delta: CGPoint(x: d, y: -d), ratio: ratio)
                        XCTAssertTrue(rect.insetBy(dx: -0.01, dy: -0.01).contains(box))
                        XCTAssertGreaterThanOrEqual(min(box.width, box.height), 35.99)
                        if let ratio { XCTAssertEqual(box.width / box.height, ratio, accuracy: 0.001) }
                    }
                }
            }
        }
    }

    func testImageCropBlobAndUndo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SFMediaBlobStore(rootURL: root)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100), format: format).pngData { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        }
        let item = SFImageCard(worldRect: rect, fileName: "lesson.png")
        var before = PageOverlay()
        before.cards = [.image(item, png)]
        before = try WorkspaceOverlayStore.externalizeMediaIfNeeded(before, using: store).page
        let original = try XCTUnwrap(SFImageCrop.upright(png))
        let cropped = try XCTUnwrap(SFImageCrop.encode(original, region: CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6)))
        var rotated = before.cards[0]
        rotated.rotationDegrees = 90
        let rotatedCrop = try XCTUnwrap(rotated.croppedImage(cropped))
        XCTAssertEqual(rotatedCrop.rotationDegrees, 90)
        XCTAssertEqual(rotatedCrop.rect.midX, rect.midX, accuracy: 0.001)
        XCTAssertEqual(rotatedCrop.rect.midY, rect.midY, accuracy: 0.001)
        let pixels = try XCTUnwrap(UIImage(data: cropped.data)?.cgImage)
        XCTAssertEqual(pixels.width, 100)
        XCTAssertEqual(pixels.height, 60)
        var after = before
        after.cards[0] = try XCTUnwrap(before.cards[0].croppedImage(cropped))
        after = try WorkspaceOverlayStore.externalizeMediaIfNeeded(after, using: store).page
        XCTAssertEqual(after.cards[0].rect, CGRect(x: 200, y: 220, width: 200, height: 120))
        XCTAssertEqual(after.cards[0].cardID, item.id)
        XCTAssertNotEqual(before.referencedAssetHashes(), after.referencedAssetHashes())
        var current = after
        let undo = SFWorkspaceUndoCoordinator(backend: SFWorkspaceUndoBackend(
            inkPushSeq: { 0 }, undoInk: { false }, redoInk: { false }, canUndoInk: { false },
            applyOverlay: { page, _, complete in current = page; complete(true) },
            wakeCanvas: {}, onStateChanged: {}))
        undo.recordOverlayMutation(pageIndex: 0, before: before, after: after)
        undo.undo { _ in }
        XCTAssertEqual(current, before)
        let hash = try XCTUnwrap(current.referencedAssetHashes().first)
        XCTAssertEqual(store.load(hash: hash), png)
        undo.redo { _ in }
        XCTAssertEqual(current, after)
    }
}
