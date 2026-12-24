import XCTest
import UIKit
import SFUIKitDesign

/// Unit tests for the Wave 2 hover-tint base (`applyHoverTintInteraction`).
/// These verify background preservation, configuration compatibility, and idempotency.
final class SFHoverInteractionTests: XCTestCase {

    @MainActor
    private func hoverRecognizerCount(_ button: UIButton) -> Int {
        SFDesignTokens.hoverTintRecognizerCount(on: button)
    }

    @MainActor
    private func totalUIHoverRecognizerCount(_ button: UIButton) -> Int {
        (button.gestureRecognizers ?? []).filter { $0 is UIHoverGestureRecognizer }.count
    }

    @MainActor
    func testApplyHoverTintPreservesBackgroundOnPlainButton() {
        let button = UIButton(type: .system)
        button.backgroundColor = .systemBlue
        SFDesignTokens.applyHoverTintInteraction(to: button)
        XCTAssertEqual(button.backgroundColor, .systemBlue)
        XCTAssertEqual(hoverRecognizerCount(button), 1)
    }

    @MainActor
    func testApplyHoverTintPreservesConfigurationBackground() {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .systemBlue
        let button = UIButton(configuration: config)
        let before = button.configuration?.background.backgroundColor
        SFDesignTokens.applyHoverTintInteraction(to: button)
        XCTAssertNotNil(button.configuration)
        XCTAssertEqual(button.configuration?.background.backgroundColor, before)
        XCTAssertEqual(hoverRecognizerCount(button), 1)
    }

    @MainActor
    func testApplyHoverTintIsIdempotent() {
        let button = UIButton(type: .system)
        SFDesignTokens.applyHoverTintInteraction(to: button)
        let firstTotal = totalUIHoverRecognizerCount(button)
        SFDesignTokens.applyHoverTintInteraction(to: button)
        XCTAssertEqual(hoverRecognizerCount(button), 1)
        XCTAssertEqual(totalUIHoverRecognizerCount(button), firstTotal)
    }

    @MainActor
    func testApplyHoverTintSupportsScaleImageFalse() {
        let button = UIButton(type: .system)
        SFDesignTokens.applyHoverTintInteraction(to: button, scaleImage: false)
        XCTAssertEqual(hoverRecognizerCount(button), 1)
    }

    @MainActor
    func testApplyHoverTintSetsTooltipOnlyWhenProvided() {
        let button = UIButton(type: .system)
        SFDesignTokens.applyHoverTintInteraction(to: button, tooltip: "测试")
        XCTAssertEqual(button.accessibilityLabel, "测试")
    }
}
