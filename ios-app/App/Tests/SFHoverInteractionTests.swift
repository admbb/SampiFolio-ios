import XCTest
import UIKit
import SFUIKitDesign
import SFCalculatorFeature
import SFMediaWindowFeature
@testable import SampiFolioApp

/// Unit tests for the Wave 2 hover-tint base (`applyHoverTintInteraction`).
/// These verify background preservation, configuration compatibility, and idempotency.
final class SFHoverInteractionTests: XCTestCase {
    @MainActor
    func testNoPlatterOnDockPillsAndWindowControls() {
        func buttons(_ root: UIView) -> [UIButton] {
            if let button = root as? UIButton { return [button] }
            // UIKit owns the private buttons inside these controls.
            if root is UITextField || root is UISegmentedControl || root is UISwitch { return [] }
            return root.subviews.flatMap { buttons($0) }
        }
        let icon = UIButton(type: .system)
        SFDesignTokens.applyIconInteraction(to: icon, tooltip: "工具")
        let tinted = UIButton(type: .system)
        SFDesignTokens.applyHoverTintInteraction(to: tinted)
        let header = SFDesignTokens.makeGlassCircleHeaderButton(symbol: "xmark", accessibilityLabel: "关闭")
        let dock = MovableToolDockView()
        let dockButtons = buttons(dock)
        XCTAssertTrue(dockButtons.contains { $0.accessibilityIdentifier == "dock.insertButton" })
        XCTAssertTrue(dockButtons.contains { $0.accessibilityIdentifier == "dock.pageArrow" })
        for color in ["黑色", "蓝色", "红色"] {
            XCTAssertTrue(dockButtons.contains { $0.accessibilityLabel?.contains(color) == true })
        }
        let pill = WorkspacePagePill()
        let panel = SFFloatingToolWindow(
            id: SFFloatingWindowID(workspaceId: "hover", kind: .python), title: "Python",
            record: SFFloatingWindowRecord(lastExpandedFrame: CGRect(x: 0, y: 0, width: 460, height: 540)))
        let controls = [icon, tinted, header, pill.pageButtonForTesting, pill.zoomButtonForTesting]
        for button in controls + dockButtons + buttons(panel) {
            XCTAssertTrue(button.isPointerInteractionEnabled, button.accessibilityLabel ?? "")
            XCTAssertNotNil(button.pointerStyleProvider, button.accessibilityLabel ?? "")
            if #available(iOS 17.0, *) { XCTAssertNil(button.hoverStyle) }
        }
        if #available(iOS 17.0, *) {
            XCTAssertEqual(icon.interactions.filter { $0 is UIToolTipInteraction }.count, 1)
        }
    }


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

    @MainActor
    func testScientificCalculatorKeysDisableHoverPlatter() {
        func buttons(_ root: UIView) -> [UIButton] {
            if let button = root as? UIButton { return [button] }
            // UIKit owns the private buttons inside these controls.
            if root is UITextField || root is UISegmentedControl || root is UISwitch { return [] }
            return root.subviews.flatMap { buttons($0) }
        }
        let calc = ScientificCalculatorView(frame: CGRect(x: 0, y: 0, width: 380, height: 520))
        calc.layoutIfNeeded()
        let calcButtons = buttons(calc)
        XCTAssertFalse(calcButtons.isEmpty)
        for button in calcButtons {
            XCTAssertTrue(button.isPointerInteractionEnabled, button.currentTitle ?? button.accessibilityLabel ?? "")
            XCTAssertNotNil(button.pointerStyleProvider, button.currentTitle ?? button.accessibilityLabel ?? "")
            if #available(iOS 17.0, *) {
                XCTAssertNil(button.hoverStyle, button.currentTitle ?? button.accessibilityLabel ?? "")
            }
        }
    }

    @MainActor
    func testSlidevHeaderAndDrawingPillDisableHoverPlatter() {
        func buttons(_ root: UIView) -> [UIButton] {
            if let button = root as? UIButton { return [button] }
            // UIKit owns the private buttons inside these controls.
            if root is UITextField || root is UISegmentedControl || root is UISwitch { return [] }
            return root.subviews.flatMap { buttons($0) }
        }
        let header = SFSlidevHeaderBar(frame: CGRect(x: 0, y: 0, width: 380, height: 50))
        let pill = SFSlidevDrawingPillView(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        for button in buttons(header) + buttons(pill) {
            XCTAssertTrue(button.isPointerInteractionEnabled, button.accessibilityLabel ?? "")
            XCTAssertNotNil(button.pointerStyleProvider, button.accessibilityLabel ?? "")
            if #available(iOS 17.0, *) {
                XCTAssertNil(button.hoverStyle, button.accessibilityLabel ?? "")
            }
        }
    }
}
