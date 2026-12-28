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
        for branch in branches {
            XCTAssertEqual(branch.accessibilityValue, branch.accessibilityIdentifier == "settings.module.brush" ? "已展开" : "已收起")
        }
        XCTAssertNotNil(find("settings.link.brush", in: sidebar))
        let search = try XCTUnwrap(find("settings.searchField", in: sidebar) as? UISearchTextField)
        search.text = "modal"
        search.sendActions(for: .editingChanged)
        XCTAssertEqual(find("settings.module.ai", in: sidebar)?.accessibilityValue, "已展开")
        let match = try XCTUnwrap(find("settings.link.python", in: sidebar))
        search.text = "modal token"
        search.sendActions(for: .editingChanged)
        XCTAssertTrue(match === find("settings.link.python", in: sidebar))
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
        let slot = try XCTUnwrap(find("settings.brush.slot.1", in: editor) as? UIButton)
        XCTAssertTrue(slot.accessibilityTraits.contains(.selected))
        XCTAssertFalse(slot.isSelected)
        let rows = editor.arrangedSubviews.compactMap { $0 as? UIStackView }.dropFirst()
        XCTAssertEqual(rows.map { $0.arrangedSubviews.count }, [3, 3])
        XCTAssertTrue(rows.allSatisfy { $0.arrangedSubviews.allSatisfy { $0 is UIButton } })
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
        XCTAssertFalse(views(page).contains { $0 is SFExpandableSettingRow })
        XCTAssertTrue(editor.parent === vc)
        XCTAssertTrue(editor.isInline)
        XCTAssertTrue(views(editor.view).contains { ($0 as? UILabel)?.text == "色位 3 / 6 · 当前笔色" })

        // Exercise the composed callback without a palette notification masking a missing refresh.
        let dots = try XCTUnwrap(find("settings.paletteDots", in: page) as? UIStackView)
        XCTAssertEqual(dots.arrangedSubviews.count, 6)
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
        let paper = UIViewController()
        vc.makePaperEditor = { paper }
        for id in [SFSettingsPageID.palette, .dock, .quick, .paper, .appearance, .formula, .python, .webdav] {
            let count = vc.children.count
            vc.selectPage(id)
            let page = try XCTUnwrap(find("settings.page.\(id.rawValue)", in: vc.view))
            let disclosure = views(page).compactMap { $0 as? SFExpandableSettingRow }.first
            if id == .quick || id == .formula {
                XCTAssertEqual(vc.children.count, count)
                try XCTUnwrap(disclosure).setExpanded(true, animated: false)
            } else {
                XCTAssertNil(disclosure)
            }
            XCTAssertEqual(vc.children.count, count + 1)
            let child = try XCTUnwrap(vc.children.last)
            XCTAssertTrue(child.view.isDescendant(of: page))
            XCTAssertFalse(child is UINavigationController)
            if id == .paper { XCTAssertTrue(child === paper) }
            if id == .appearance {
                let font = try XCTUnwrap(child as? FontManagerViewController)
                XCTAssertTrue(font.isInline)
                XCTAssertTrue(views(font.view).contains { $0.accessibilityLabel == "下载推荐手写组" })
            }
            if id == .palette { XCTAssertNotNil((child as? InkPaletteEditorViewController)?.onSaved) }
            XCTAssertNil(vc.presentedViewController)
            disclosure?.setExpanded(false, animated: false)
            vc.selectPage(.brush)
            vc.selectPage(id)
            XCTAssertEqual(vc.children.count, count + 1)
        }
    }

    @MainActor func testEditorsSurviveDismissalAndPresentationOfSameSettingsInstance() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        let vc = settings()
        vc.modalPresentationStyle = .fullScreen
        let paper = UIViewController()
        vc.makePaperEditor = { paper }
        let opened = expectation(description: "Settings presented")
        host.present(vc, animated: false) { opened.fulfill() }
        await fulfillment(of: [opened], timeout: 5)
        vc.selectPage(.paper)
        let paperPage = try XCTUnwrap(find("settings.page.paper", in: vc.view))
        XCTAssertTrue(paper.parent === vc)
        vc.selectPage(.quick)
        let quickPage = try XCTUnwrap(find("settings.page.quick", in: vc.view))
        let row = try XCTUnwrap(views(quickPage).compactMap { $0 as? SFExpandableSettingRow }.first)
        row.setExpanded(true, animated: false)
        let quick = try XCTUnwrap(vc.children.compactMap { $0 as? QuickToolsSettingsViewController }.first)
        row.setExpanded(false, animated: false)

        let closed = expectation(description: "Settings dismissed")
        vc.dismiss(animated: false) { closed.fulfill() }
        await fulfillment(of: [closed], timeout: 5)
        XCTAssertNil(host.presentedViewController)
        let reopened = expectation(description: "Same settings presented again")
        host.present(vc, animated: false) { reopened.fulfill() }
        await fulfillment(of: [reopened], timeout: 5)
        vc.selectPage(.paper)
        XCTAssertTrue(paper.parent === vc)
        XCTAssertTrue(paper.view.isDescendant(of: paperPage))
        vc.selectPage(.quick)
        row.setExpanded(true, animated: false)
        XCTAssertTrue(quick.parent === vc)
        XCTAssertTrue(quick.view.isDescendant(of: row.contentView))
        XCTAssertEqual(vc.children.count, 2)
        host.dismiss(animated: false)
    }

    @MainActor func testPaperWithoutFactoryAndDirectForms() throws {
        let vc = settings()
        for id in [SFSettingsPageID.paper, .browser, .ai] {
            vc.selectPage(id)
            let page = try XCTUnwrap(find("settings.page.\(id.rawValue)", in: vc.view))
            XCTAssertFalse(views(page).contains { $0 is SFExpandableSettingRow })
            if id == .paper { XCTAssertNotNil(find("settings.paperUnavailable", in: page)) }
            else { XCTAssertTrue(views(page).contains { $0 is UITextField }) }
        }
        XCTAssertTrue(vc.children.isEmpty)
    }

    @MainActor func testWheelSettingsBelongToTheirOwnPages() throws {
        let vc = AppSettingsViewController(state: .init(brushWheelPinned: false, brushLayout: .quarterWheel,
            quickWheelPinned: false, quickWheelLabels: true, quickToolsLayout: .wheel,
            pencilOnlyMode: false, showPerfHUD: false))
        for (id, title) in [("brush", "左下画笔圆盘大小"), ("quick", "右侧快捷圆盘大小")] {
            let page = try XCTUnwrap(find("settings.page.\(id)", in: vc.view))
            let card = try XCTUnwrap(find("settings.wheelScaleCard", in: page))
            XCTAssertFalse(card.isHidden)
            XCTAssertEqual(views(card).compactMap { ($0 as? UISlider)?.accessibilityLabel }, [title + "百分比"])
        }
    }

    @MainActor func testIconCatalogAndAITitles() {
        XCTAssertEqual(SFAppIconOption.allCases, [.primary, .gold, .archival])
        XCTAssertNil(SFAppIconOption.primary.alternateIconName)
        XCTAssertEqual(SFAppIconOption.allCases.compactMap(\.alternateIconName),
                       ["AppIconGold", "AppIconArchival"])
        for option in SFAppIconOption.allCases { XCTAssertNotNil(option.preview()) }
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
