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
        let sidebar = try XCTUnwrap(find("settings.sidebar", in: root))
        let detail = try XCTUnwrap(find("settings.detail", in: root))
        for width: CGFloat in [1152, 375, 834] {
            root.frame = CGRect(x: 0, y: 0, width: width, height: 800)
            root.setNeedsLayout()
            root.layoutIfNeeded()
            XCTAssertEqual(panel.bounds.width, min(860, width - 24), accuracy: 1)
            XCTAssertEqual(panel.bounds.height, 620, accuracy: 1)
            XCTAssertFalse(sidebar.isHidden)
            if width == 375 {
                XCTAssertTrue(detail.isHidden)
                try tap("settings.category.1", in: root)
                XCTAssertTrue(sidebar.isHidden)
                XCTAssertFalse(detail.isHidden)
                try tap("settings.back", in: root)
                XCTAssertFalse(sidebar.isHidden)
            } else {
                XCTAssertEqual(sidebar.bounds.width, 236, accuracy: 1)
                XCTAssertFalse(detail.isHidden)
                XCTAssertGreaterThan(detail.frame.minX, sidebar.frame.maxX)
                try tap("settings.category.0", in: root)
                detail.layoutIfNeeded()
                let close = try XCTUnwrap(find("settings.detailClose", in: detail))
                let arrow = try XCTUnwrap(find("settings.valueChevron", in: detail))
                XCTAssertEqual(close.bounds.width, 44, accuracy: 1)
                XCTAssertEqual(arrow.bounds.width, 12, accuracy: 1)
                XCTAssertLessThan(detail.bounds.maxX - close.convert(close.bounds, to: detail).maxX, 24)
                for index in 0..<6 {
                    try tap("settings.category.\(index)", in: root)
                    let page = try XCTUnwrap(find("settings.page.\(index)", in: root))
                    XCTAssertFalse(page.isHidden)
                }
            }
        }
    }

    @MainActor
    private func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for child in view.subviews {
            if let match = find(id, in: child) { return match }
        }
        return nil
    }

    @MainActor
    private func tap(_ id: String, in root: UIView) throws {
        let button = try XCTUnwrap(find(id, in: root) as? UIButton)
        button.sendActions(for: .touchUpInside)
        root.layoutIfNeeded()
    }

    @MainActor
    func testSearchAndConditionalSettings() throws {
        let controller = AppSettingsViewController(state: .init(
            brushWheelPinned: true, brushLayout: .floatingBar, quickWheelPinned: false,
            quickWheelLabels: false, quickToolsLayout: .hidden, pencilOnlyMode: false, showPerfHUD: false
        ))
        let root = try XCTUnwrap(controller.view)
        root.frame = CGRect(x: 0, y: 0, width: 1152, height: 834)
        root.setNeedsLayout()
        root.layoutIfNeeded()
        XCTAssertTrue(try XCTUnwrap(find("settings.wheelScaleCard", in: root)).isHidden)
        let search = try XCTUnwrap(find("settings.searchField", in: root) as? UISearchTextField)
        let results = try XCTUnwrap(find("settings.results", in: root) as? UIStackView)
        for (query, index) in [("公式", 2), ("Modal", 2), ("状态栏", 1), ("图标", 1)] {
            search.text = query
            search.sendActions(for: .editingChanged)
            let first = try XCTUnwrap(results.arrangedSubviews.first as? UIButton)
            XCTAssertTrue(first.accessibilityLabel?.contains(query) == true)
            first.sendActions(for: .touchUpInside)
            XCTAssertFalse(try XCTUnwrap(find("settings.page.\(index)", in: root)).isHidden)
            XCTAssertTrue(results.isHidden)
        }
        for alias in ["桌面图标", "icon", "AppIcon"] {
            search.text = alias
            search.sendActions(for: .editingChanged)
            let match = try XCTUnwrap(results.arrangedSubviews.first as? UIButton)
            XCTAssertEqual(match.accessibilityLabel, "应用图标，书写与外观")
            match.sendActions(for: .touchUpInside)
        }
        let grid = try XCTUnwrap(find("settings.appIcons", in: root))
        let primary = try XCTUnwrap(find("settings.icon.primary", in: grid) as? UIButton)
        XCTAssertNil(SFAppIconOption.primary.alternateIconName)
        XCTAssertTrue(primary.isSelected)
        XCTAssertNotNil(SFAppIconOption.primary.preview())
        XCTAssertFalse(primary.isEnabled)
        for option in SFAppIconOption.allCases where option != .primary {
            let slot = try XCTUnwrap(find("settings.icon.\(option.rawValue)", in: grid) as? UIButton)
            XCTAssertNil(option.preview())
            XCTAssertFalse(slot.isSelected)
            XCTAssertFalse(slot.isEnabled)
            XCTAssertTrue(slot.accessibilityElementsHidden)
        }
        try tap("settings.category.4", in: root)
        let prefs = try XCTUnwrap(find("settings.preferences", in: root))
        XCTAssertTrue(prefs.isHidden)
        try tap("settings.managePreferences", in: root)
        XCTAssertFalse(prefs.isHidden)
        let row = try XCTUnwrap(find("settings.managePreferences", in: root))
        let initial = row.accessibilityLabel
        XCTAssertTrue(initial?.contains("已开启") == true)
        func firstSwitch(_ root: UIView) -> UISwitch? {
            if let control = root as? UISwitch { return control }
            for child in root.subviews {
                if let control = firstSwitch(child) { return control }
            }
            return nil
        }
        let control = try XCTUnwrap(firstSwitch(prefs))
        let previous = control.isOn
        defer {
            control.isOn = previous
            control.sendActions(for: .valueChanged)
        }
        control.isOn = !previous
        control.sendActions(for: .valueChanged)
        XCTAssertNotEqual(row.accessibilityLabel, initial)
        root.frame.size.width = 375
        root.setNeedsLayout()
        root.layoutIfNeeded()
        search.text = "Modal"
        search.sendActions(for: .editingChanged)
        let sidebar = try XCTUnwrap(find("settings.sidebar", in: root))
        func match(_ view: UIView) -> UIButton? {
            if let button = view as? UIButton, button.accessibilityLabel?.contains("Modal") == true { return button }
            for child in view.subviews {
                if let result = match(child) { return result }
            }
            return nil
        }
        try XCTUnwrap(match(sidebar)).sendActions(for: .touchUpInside)
        root.layoutIfNeeded()
        XCTAssertTrue(sidebar.isHidden)
        try tap("settings.back", in: root)
        XCTAssertFalse(sidebar.isHidden)
    }
}
