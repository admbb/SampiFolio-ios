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
                controller.selectPage(.paper)
                root.layoutIfNeeded()
                XCTAssertTrue(sidebar.isHidden)
                XCTAssertFalse(detail.isHidden)
                try tap("settings.back", in: root)
                XCTAssertFalse(sidebar.isHidden)
            } else {
                XCTAssertEqual(sidebar.bounds.width, 292, accuracy: 1)
                XCTAssertFalse(detail.isHidden)
                XCTAssertGreaterThan(detail.frame.minX, sidebar.frame.maxX)
                controller.selectPage(.dock)
                detail.layoutIfNeeded()
                let close = try XCTUnwrap(find("settings.detailClose", in: detail))
                let dock = try XCTUnwrap(find("settings.page.dock", in: detail))
                let arrow = try XCTUnwrap(find("settings.valueChevron", in: dock))
                XCTAssertEqual(close.bounds.width, 44, accuracy: 1)
                XCTAssertEqual(arrow.bounds.width, 12, accuracy: 1)
                XCTAssertLessThan(detail.bounds.maxX - close.convert(close.bounds, to: detail).maxX, 24)
                for id in SFSettingsPageID.allCases {
                    controller.selectPage(id)
                    let page = try XCTUnwrap(find("settings.page.\(id.rawValue)", in: root))
                    XCTAssertFalse(page.isHidden)
                }
            }
        }
    }

    @MainActor
    func testThreeIconsShareWidthAndWrapInCompactGrid() throws {
        let grid = SFAppIconGrid(frame: .zero)
        let buttons = try SFAppIconOption.allCases.map { option in
            try XCTUnwrap(find("settings.icon.\(option.rawValue)", in: grid) as? UIButton)
        }
        for width: CGFloat in [500, 260, 500] {
            grid.frame = CGRect(x: 0, y: 0, width: width, height: 400)
            grid.setNeedsLayout()
            grid.layoutIfNeeded()
            grid.layoutIfNeeded()
            let frames = buttons.map { $0.convert($0.bounds, to: grid) }
            for (a, b) in zip(frames, frames.dropFirst()) {
                XCTAssertEqual(a.width, b.width, accuracy: 1)
                if width >= 340 && !grid.traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
                    XCTAssertEqual(a.midY, b.midY, accuracy: 1)
                    XCTAssertLessThan(a.maxX, b.minX)
                } else {
                    XCTAssertLessThan(a.maxY, b.minY)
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
        let queries: [(String, SFSettingsPageID)] = [
            ("公式", .formula), ("Modal", .python), ("状态栏", .appearance), ("图标", .icons),
            ("落墨展卷", .launch), ("桌面图标", .icons), ("icon", .icons), ("AppIcon", .icons)
        ]
        for (query, id) in queries {
            search.text = query
            search.sendActions(for: .editingChanged)
            try tap("settings.link.\(id.rawValue)", in: root)
            XCTAssertFalse(try XCTUnwrap(find("settings.page.\(id.rawValue)", in: root)).isHidden)
            XCTAssertEqual(search.text, "")
        }
        let grid = try XCTUnwrap(find("settings.appIcons", in: root))
        let primary = try XCTUnwrap(find("settings.icon.primary", in: grid) as? UIButton)
        XCTAssertEqual(SFAppIconOption.allCases, [.primary, .gold, .archival])
        XCTAssertNil(SFAppIconOption.primary.alternateIconName)
        XCTAssertEqual(SFAppIconOption.allCases.compactMap(\.alternateIconName),
                       ["AppIconGold", "AppIconArchival"])
        for option in SFAppIconOption.allCases { XCTAssertNotNil(option.preview()) }
        XCTAssertEqual(primary.isSelected, UIApplication.shared.alternateIconName == nil)
        for option in SFAppIconOption.allCases where option != .primary {
            let slot = try XCTUnwrap(find("settings.icon.\(option.rawValue)", in: grid) as? UIButton)
            XCTAssertEqual(slot.isSelected, UIApplication.shared.alternateIconName == option.alternateIconName)
            XCTAssertEqual(slot.isEnabled, UIApplication.shared.supportsAlternateIcons && !slot.isSelected)
            XCTAssertFalse(slot.accessibilityElementsHidden)
        }
        controller.selectPage(.guide)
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
        try tap("settings.link.python", in: root)
        root.layoutIfNeeded()
        XCTAssertTrue(sidebar.isHidden)
        try tap("settings.back", in: root)
        XCTAssertFalse(sidebar.isHidden)
    }
}
