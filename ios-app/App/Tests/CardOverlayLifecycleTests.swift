import XCTest
import UIKit
import SFModel
@testable import SampiFolioApp

@MainActor
final class CardOverlayLifecycleTests: XCTestCase {
    private let rect = CGRect(x: 100, y: 120, width: 320, height: 160)
    private func overlay(_ cards: [OverlayCard]) -> CanvasOverlayLayerView {
        let layer = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 900, height: 700))
        layer.editingCards = true
        layer.display(cards)
        layer.position(worldToScreen: { $0 }, scale: 1)
        layer.toggleCardSelection(at: 0)
        return layer
    }

    func testPinchRespectsModelLimitAndKeepsCenterAndAngle() throws {
        var card = OverlayCard.formula(SFFormulaItem(worldRect: rect, latex: "x"))
        card.rotationDegrees = 45
        let layer = overlay([card])
        var commits: [OverlayCard] = []
        layer.onChange = { _, value in commits.append(value) }
        layer.transformBody(at: 0, phase: .began, translation: .zero, pinch: 1)
        layer.transformBody(at: 0, phase: .cancelled, translation: .zero, pinch: nil)
        layer.transformBody(at: 0, phase: .ended, translation: .zero, pinch: 0.01)
        let result = try XCTUnwrap(commits.first)
        XCTAssertEqual(commits.count, 1)
        XCTAssertEqual(result.rect, CGRect(x: 240, y: 190, width: 40, height: 20))
        XCTAssertEqual(result.rotationDegrees, 45)
        XCTAssertEqual(card.scaledRect(by: 100).size, CGSize(width: 8192, height: 4096))
        XCTAssertEqual(card.scaledRect(by: .nan), rect)
    }

    func testCameraChangeDeselectAndDetachCancelExactlyOnce() {
        let card = OverlayCard.formula(SFFormulaItem(worldRect: rect, latex: "x"))
        for action in 0...3 {
            let layer = overlay([card])
            var previews: [CGRect] = []
            layer.onLiveChange = { _, value in previews.append(value.rect) }
            layer.onChange = { _, _ in XCTFail("Stale pan committed") }
            layer.transformBody(at: 0, phase: .began, translation: .zero, pinch: nil)
            layer.transformBody(at: 0, phase: .changed, translation: CGPoint(x: 32, y: 64), pinch: nil)
            switch action {
            case 0: layer.position(worldToScreen: { $0 }, scale: 2)
            case 1: layer.deselectAll()
            case 2: layer.willMove(toWindow: nil)
            default: layer.transformBody(at: 0, phase: .changed, translation: CGPoint(x: CGFloat.nan, y: 0), pinch: nil)
            }
            layer.transformBody(at: 0, phase: .ended, translation: .zero, pinch: nil)
            XCTAssertEqual(previews, [rect, rect.offsetBy(dx: 32, dy: 64), rect])
        }
    }

    func testUpperCardOccludesSelectedBodyAndReplacedBadgeCannotEdit() throws {
        let geo = OverlayCard.geogebra(SFGeoGebraCard(worldRect: rect, ggbBase64: "YQ=="), Data())
        let text = OverlayCard.text(SFTextCard(worldRect: rect, text: "上层"))
        let layer = overlay([geo, text])
        let old = try XCTUnwrap(layer.cardViewsForTesting.first as? GeoGebraCardView)
        let point = CGPoint(x: rect.midX, y: rect.midY)
        XCTAssertNil(layer.hitTest(point, with: nil))
        XCTAssertTrue(layer.handleCanvasTapIfNeeded(at: point))
        XCTAssertEqual(layer.selectedCardIndex, 1)
        layer.onEditGeoGebraCard = { _, _ in XCTFail("Detached badge edited replacement") }
        layer.display([text])
        old.badgeButton.sendActions(for: .touchUpInside)
        XCTAssertNil(layer.selectedCardIndex)
    }
}
