import UIKit
import XCTest
import SFUIKitDesign
import SFAIFeature
import SFOCRFeature
@testable import SampiFolioApp

final class Stage1UnifiedSettingsTests: XCTestCase {
    @MainActor private func settings() -> AppSettingsViewController {
        let vc = AppSettingsViewController(state: .init(brushWheelPinned: false, quickWheelPinned: false,
            quickWheelLabels: true, pencilOnlyMode: false, showPerfHUD: false))
        vc.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        return vc
    }

    @MainActor private func views(_ root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap { views($0) }
    }

    @MainActor private func find(_ id: String, in root: UIView) -> UIView? {
        views(root).first { $0.accessibilityIdentifier == id }
    }

    @MainActor func testOverviewSearchAndDeepLink() throws {
        let vc = settings()
        let sidebar = try XCTUnwrap(find("settings.sidebar", in: vc.view))
        let rows = views(sidebar)
        let groups = rows.filter { $0.accessibilityIdentifier?.hasPrefix("settings.category.") == true }
        let branches = rows.filter { $0.accessibilityIdentifier?.hasPrefix("settings.module.") == true }
        XCTAssertEqual(groups.count, 3)
        XCTAssertTrue(groups.allSatisfy { $0.accessibilityValue == "已展开" })
        XCTAssertEqual(branches.count, 8)
        XCTAssertTrue(branches.allSatisfy { $0.accessibilityValue == "已收起" })
        XCTAssertNil(find("settings.link.brush", in: sidebar))
        let search = try XCTUnwrap(find("settings.searchField", in: sidebar) as? UISearchTextField)
        search.text = "modal"
        search.sendActions(for: .editingChanged)
        XCTAssertEqual(find("settings.module.ai", in: sidebar)?.accessibilityValue, "已展开")
        XCTAssertNotNil(find("settings.link.python", in: sidebar))
        XCTAssertNil(find("settings.module.system", in: sidebar))
        XCTAssertNil(find("settings.link.geogebra", in: sidebar))
        vc.selectPage(.paper)
        let link = try XCTUnwrap(find("settings.link.paper", in: sidebar) as? UIButton)
        XCTAssertTrue(link.isSelected)
        XCTAssertEqual(find("settings.module.appearance", in: sidebar)?.accessibilityValue, "已展开")
        XCTAssertFalse(try XCTUnwrap(find("settings.page.paper", in: vc.view)).isHidden)
        link.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(link.bounds.height, 44)
        XCTAssertEqual(link.layer.cornerRadius, link.bounds.height / 2, accuracy: 0.1)
        let color = try XCTUnwrap(link.backgroundColor)
        XCTAssertEqual(color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).cgColor.alpha, 0.16, accuracy: 0.001)
        XCTAssertEqual(color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)).cgColor.alpha, 0.15, accuracy: 0.001)
        let dot = try XCTUnwrap(find("settings.activeDot", in: link))
        XCTAssertEqual(dot.bounds.size, CGSize(width: 6, height: 6))
        try XCTUnwrap(find("settings.module.appearance", in: sidebar) as? UIButton).sendActions(for: .touchUpInside)
        XCTAssertNil(find("settings.link.paper", in: sidebar))
        XCTAssertTrue(try XCTUnwrap(find("settings.module.appearance", in: sidebar) as? UIButton).isSelected)
    }

    @MainActor func testInlineSlotSwap() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        SFBrushControlPreferences.resetQuickSlots(defaults: defaults)
        let editor = BrushQuickSlotsInlineView(defaults: defaults)
        var count = 0
        editor.onChanged = { count += 1 }
        try XCTUnwrap(find("settings.brush.slot.1", in: editor) as? UIButton).sendActions(for: .touchUpInside)
        XCTAssertEqual(editor.selectedSlot, 1)
        let note = expectation(forNotification: .sfBrushControlConfigDidChange, object: nil)
        try XCTUnwrap(find("settings.brush.action.aiTutor", in: editor) as? UIButton).sendActions(for: .touchUpInside)
        wait(for: [note], timeout: 1)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(SFBrushControlPreferences.quickSlots(defaults: defaults), [.formulaLibrary, .aiTutor, .calculator, .geogebra])
        for action in SFBrushQuickAction.allCases {
            XCTAssertNotNil(find("settings.brush.action.\(action.rawValue)", in: editor))
        }
    }

    @MainActor func testDisclosureBuildsOnceAndPreservesEditor() {
        var builds = 0
        let row = SFExpandableSettingRow("测试") {
            builds += 1
            return UITextField()
        }
        XCTAssertEqual(row.header.accessibilityValue, "已收起")
        XCTAssertEqual(builds, 0)
        row.header.sendActions(for: .touchUpInside)
        XCTAssertTrue(row.isExpanded)
        XCTAssertEqual(row.header.accessibilityValue, "已展开")
        row.setExpanded(false, animated: false)
        XCTAssertFalse(row.isExpanded)
        XCTAssertEqual(row.header.accessibilityValue, "已收起")
        row.setExpanded(true, animated: false)
        XCTAssertEqual(builds, 1)
    }

    @MainActor func testInlinePalettePreservesFactoryStateAndSaveHandler() throws {
        let vc = settings()
        let slots = SFInkPaletteStore.loadSlots()
        let active = slots[2]
        let editor = InkPaletteEditorViewController(currentBrushColorARGB: active.colorARGB,
                                                    activeSlotID: active.id, isErasing: true)
        var saves = 0
        editor.onSaved = { result, color, slotID in
            saves += 1
            XCTAssertEqual(result.newSlots, slots)
            XCTAssertEqual(color, active.colorARGB)
            XCTAssertEqual(slotID, active.id)
        }
        vc.makePaletteEditor = { editor }
        vc.selectPage(.palette)
        let page = try XCTUnwrap(find("settings.page.palette", in: vc.view))
        let row = try XCTUnwrap(views(page).compactMap { $0 as? SFExpandableSettingRow }.first)
        row.setExpanded(true, animated: false)
        XCTAssertTrue(editor.parent === vc)
        XCTAssertTrue(editor.isInline)
        XCTAssertTrue(views(editor.view).contains { ($0 as? UILabel)?.text == "色位 3 / 6 · 当前笔色" })

        // Exercise the composed callback without a palette notification masking a missing refresh.
        let dots = try XCTUnwrap(find("settings.paletteDots", in: page) as? UIStackView)
        dots.arrangedSubviews[2].backgroundColor = .clear
        let result = SFInkPaletteCommitResult(version: SFInkPaletteStore.version(), oldSlots: slots,
                                              newSlots: slots, didResetDefaults: false)
        let save = try XCTUnwrap(editor.onSaved)
        save(result, active.colorARGB, active.id)
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(dots.arrangedSubviews[2].backgroundColor, SFInkPaletteStore.color(from: active.colorARGB))
    }

    func testVisionPreferencesDefaultOnAndChangeIndependently() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(LocalVisionOCREngine.recognitionLanguages(defaults: defaults), ["zh-Hans", "en-US"])
        XCTAssertTrue(LocalVisionOCREngine.usesLanguageCorrection(defaults: defaults))
        defaults.set(false, forKey: "sf.ocr.mixedLanguages")
        XCTAssertEqual(LocalVisionOCREngine.recognitionLanguages(defaults: defaults), ["zh-Hans"])
        XCTAssertTrue(LocalVisionOCREngine.usesLanguageCorrection(defaults: defaults))
        defaults.set(false, forKey: "sf.ocr.smartPunctuation")
        defaults.set(true, forKey: "sf.ocr.mixedLanguages")
        XCTAssertEqual(LocalVisionOCREngine.recognitionLanguages(defaults: defaults), ["zh-Hans", "en-US"])
        XCTAssertFalse(LocalVisionOCREngine.usesLanguageCorrection(defaults: defaults))
        defaults.set(true, forKey: "sf.ocr.smartPunctuation")
        XCTAssertTrue(LocalVisionOCREngine.usesLanguageCorrection(defaults: defaults))
    }

    @MainActor func testOCRSettingsPersistAcrossControllers() throws {
        let vc = settings()
        vc.selectPage(.ocr)
        let page = try XCTUnwrap(find("settings.page.ocr", in: vc.view))
        let controls = views(page).compactMap { $0 as? UISwitch }
        let keys = ["sf.ocr.mixedLanguages", "sf.ocr.smartPunctuation"]
        XCTAssertEqual(controls.compactMap(\.accessibilityLabel), ["中英混合识别", "智能标点"])
        XCTAssertEqual(controls.count, keys.count)
        let defaults = UserDefaults.standard
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        for (key, control) in zip(keys, controls) {
            control.isOn.toggle()
            control.sendActions(for: .valueChanged)
            XCTAssertEqual(defaults.bool(forKey: key), control.isOn)
        }
        let reopened = settings()
        let next = try XCTUnwrap(find("settings.page.ocr", in: reopened.view))
        XCTAssertEqual(views(next).compactMap { ($0 as? UISwitch)?.isOn }, controls.map(\.isOn))
    }

    @MainActor func testEditorsAreEmbeddedInsteadOfPresented() throws {
        let vc = settings()
        for id in [SFSettingsPageID.palette, .dock, .quick, .paper, .appearance, .formula, .python, .webdav] {
            vc.selectPage(id)
            let page = try XCTUnwrap(find("settings.page.\(id.rawValue)", in: vc.view))
            let disclosure = try XCTUnwrap(views(page).compactMap { $0 as? SFExpandableSettingRow }.first)
            let count = vc.children.count
            disclosure.setExpanded(true, animated: false)
            XCTAssertEqual(vc.children.count, count + 1)
            if id == .palette {
                let editor = try XCTUnwrap(vc.children.last as? InkPaletteEditorViewController)
                XCTAssertNotNil(editor.onSaved)
            }
            XCTAssertNil(vc.presentedViewController)
            disclosure.setExpanded(false, animated: false)
        }
    }

    @MainActor func testIconCatalogAndAITitles() {
        XCTAssertEqual(SFAppIconOption.allCases.count, 5)
        XCTAssertEqual(SFAppIconOption.allCases.compactMap(\.alternateIconName),
                       ["AppIconDark", "AppIconChalkboard", "AppIconIvory", "AppIconVermilion"])
        for option in SFAppIconOption.allCases where option != .primary {
            XCTAssertNotNil(UIImage(named: option.rawValue + "Preview"))
        }
        XCTAssertEqual(SFFloatingWindowKind.aiTutor.defaultTitle, "AI")
        XCTAssertEqual(SFBrushQuickAction.aiTutor.displayName, "AI")
        let tutor = AITutorViewController()
        tutor.loadViewIfNeeded()
        XCTAssertEqual(tutor.title, "AI")
    }

    @MainActor func testDrawerFooter() throws {
        let drawer = BookshelfDrawerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let footer = try XCTUnwrap(find("bookshelf.footer", in: drawer) as? UIStackView)
        XCTAssertEqual(footer.axis, .horizontal)
        XCTAssertEqual(footer.distribution, .fillEqually)
        XCTAssertEqual(footer.spacing, 8)
        XCTAssertEqual(footer.arrangedSubviews.compactMap(\.accessibilityLabel), ["回收站", "应用设置"])
        drawer.trashCount = 12
        XCTAssertEqual(footer.arrangedSubviews.first?.accessibilityLabel, "回收站，共 12 项")
        XCTAssertTrue(views(footer).contains { ($0 as? UILabel)?.text?.trimmingCharacters(in: .whitespaces) == "12" && !$0.isHidden })
    }
}
