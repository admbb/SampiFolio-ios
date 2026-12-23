import UIKit
import XCTest
@testable import SampiFolioApp

final class SettingsLayoutTests: XCTestCase {
    @MainActor
    func testSettingsResizeAndMaterial() throws {
        let controller = AppSettingsViewController(state: .init(
            brushWheelPinned: true, quickWheelPinned: true, quickWheelLabels: true,
            pencilOnlyMode: false, showPerfHUD: false
        ))
        let root = try XCTUnwrap(controller.view)
        let panel = try XCTUnwrap(root.subviews.compactMap { $0 as? UIVisualEffectView }.first)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            XCTAssertTrue(panel.effect is UIGlassEffect)
        }
        #endif
        let scroll = try XCTUnwrap(panel.contentView.subviews.compactMap { $0 as? UIScrollView }.first)
        let columns = try XCTUnwrap(scroll.subviews.first { $0.accessibilityIdentifier == "settings.columns" } as? UIStackView)
        for width: CGFloat in [1152, 375, 834] {
            root.frame = CGRect(x: 0, y: 0, width: width, height: 800)
            root.setNeedsLayout()
            root.layoutIfNeeded()
            root.layoutIfNeeded()
            XCTAssertEqual(panel.bounds.width, min(808, width - 24), accuracy: 1)
            XCTAssertEqual(columns.axis, width < 734 ? .vertical : .horizontal)
            XCTAssertEqual(columns.arrangedSubviews.count, 2)
            for column in columns.arrangedSubviews {
                XCTAssertGreaterThan(column.bounds.width, 250)
                XCTAssertLessThanOrEqual(column.frame.maxX, columns.bounds.width + 1)
            }
        }
    }
}
