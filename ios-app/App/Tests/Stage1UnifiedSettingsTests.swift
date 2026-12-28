import UIKit
import XCTest
import SFUIKitDesign
import SFAIFeature
import SFOCRFeature
import SFCollabFeature
import SFNotebookFeature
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
        let controls = views(page).compactMap { $0 as? UISwitch }.filter { ["中英混合识别", "智能标点"].contains($0.accessibilityLabel ?? "") }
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
        reopened.selectPage(.ocr)
        let next = try XCTUnwrap(find("settings.page.ocr", in: reopened.view))
        for control in controls {
            XCTAssertEqual(views(next).compactMap { $0 as? UISwitch }.first { $0.accessibilityLabel == control.accessibilityLabel }?.isOn, control.isOn)
        }
    }

    @MainActor func testEditorsAreEmbeddedInsteadOfPresented() throws {
        let vc = settings()
        let paper = UIViewController()
        vc.makePaperEditor = { paper }
        for id in [SFSettingsPageID.palette, .dock, .quick, .paper, .appearance, .formula, .python, .webdav, .ai, .aiPrompts, .ocr] {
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
            if id == .ai { XCTAssertTrue(try XCTUnwrap(child as? AIServiceSettingsViewController).isInline) }
            if id == .aiPrompts { XCTAssertTrue(try XCTUnwrap(child as? AIPromptSettingsViewController).isInline) }
            if id == .ocr { XCTAssertTrue(try XCTUnwrap(child as? OnlineOcrSettingsViewController).isInline) }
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

        vc.selectPage(.ai)
        let catalog = try XCTUnwrap(vc.children.compactMap { $0 as? AIServiceSettingsViewController }.first)
        vc.selectPage(.ocr)
        let ocr = try XCTUnwrap(vc.children.compactMap { $0 as? OnlineOcrSettingsViewController }.first)
        vc.selectPage(.aiPrompts)
        let draft = try XCTUnwrap(find("settings.aiPrompts.extra", in: vc.view) as? UITextView)
        draft.text = "草稿不能跨页丢失"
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
        vc.selectPage(.ai)
        XCTAssertTrue(catalog.parent === vc)
        vc.selectPage(.ocr)
        XCTAssertTrue(ocr.parent === vc)
        vc.selectPage(.aiPrompts)
        XCTAssertTrue(find("settings.aiPrompts.extra", in: vc.view) === draft)
        XCTAssertEqual(draft.text, "草稿不能跨页丢失")
        XCTAssertEqual(vc.children.count, 5)
        host.dismiss(animated: false)
    }

    @MainActor func testPaperWithoutFactoryAndDirectForms() throws {
        let vc = settings()
        for id in [SFSettingsPageID.paper, .browser] {
            vc.selectPage(id)
            let page = try XCTUnwrap(find("settings.page.\(id.rawValue)", in: vc.view))
            XCTAssertFalse(views(page).contains { $0 is SFExpandableSettingRow })
            if id == .paper { XCTAssertNotNil(find("settings.paperUnavailable", in: page)) }
            else { XCTAssertTrue(views(page).contains { $0 is UITextField }) }
        }
        XCTAssertTrue(vc.children.isEmpty)
    }

    @MainActor func testSettingsEditorPreviewsAtCompactAndWideSizes() throws {
        #if targetEnvironment(simulator)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        let vc = settings()
        let book = UUID().uuidString
        vc.makePaperEditor = {
            let editor = NotebookShelfViewController()
            editor.activeNotebookId = book
            return editor
        }
        host.addChild(vc)
        host.view.addSubview(vc.view)
        vc.didMove(toParent: host)
        // Snapshot and restore only the simulator preferences used by these editors.
        // No credential is written, read back into a field or included in an attachment.
        let defaults = UserDefaults.standard
        var preview: [String: Any] = [:]
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("sf.ai.stage") {
            preview[key] = ""
        }
        preview["sf.ai.extraSystemPrompt"] = ""
        preview["sf.ai.customOcrPrompt"] = ""
        preview["sf.ai.quickPrompts"] = try JSONEncoder().encode([SFCustomQuickPrompt]())
        let model = SFAIModelEntry(modelID: "vision-classroom", displayName: "课堂识图", vision: .supported)
        let service = SFAIServiceProfile(alias: "教学服务", endpoint: "https://ai.example/v1/chat/completions",
                                         models: [model, SFAIModelEntry(modelID: "math-text", vision: .textOnly)])
        preview[SFAIModelCatalogStore.profilesKey] = try JSONEncoder().encode([service])
        preview[SFAIModelCatalogStore.selectionKey] = try JSONEncoder().encode(SFAISelection(profileID: service.id, modelEntryID: model.id))
        preview["sf.ocr.online.provider"] = "custom"
        preview["sf.ocr.online.baseURL.custom"] = "https://ocr.example/v1"
        preview["sf.ocr.online.model.custom"] = "vision-classroom"
        preview["sf.collab.endpoint"] = "wss://classroom.example:8787/"
        let previous = preview.keys.map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in previous { defaults.set(value, forKey: key) } }
        for (key, value) in preview { defaults.set(value, forKey: key) }
        guard SFAIModelCatalogStore.resolveCurrent()?.profile == service,
              OnlineOcrClient.baseURL == "https://ocr.example/v1",
              defaults.string(forKey: "sf.collab.endpoint") == "wss://classroom.example:8787/" else {
            return XCTFail("Preview fixture was not installed")
        }
        for width: CGFloat in [834, 375] {
            vc.view.frame = CGRect(x: 0, y: 0, width: width, height: 780)
            vc.overrideUserInterfaceStyle = width == 375 ? .dark : .light
            vc.view.setNeedsLayout()
            vc.view.layoutIfNeeded()
            for id in [SFSettingsPageID.ai, .aiPrompts, .ocr, .collaboration, .paper] {
                vc.selectPage(id)
                vc.view.layoutIfNeeded()
                let page = try XCTUnwrap(find("settings.page." + id.rawValue, in: vc.view))
                let detail = try XCTUnwrap(find("settings.detail", in: vc.view))
                XCTAssertFalse(page.isHidden || detail.isHidden)
                let viewport = try XCTUnwrap(find("settings.detailScroll", in: detail) as? UIScrollView)
                let visible = page.convert(page.bounds, to: viewport).intersection(viewport.bounds)
                XCTAssertGreaterThan(viewport.bounds.height, detail.bounds.height * 0.5, id.rawValue)
                XCTAssertGreaterThan(visible.height, 150, id.rawValue)
                XCTAssertGreaterThan(visible.width, 200, id.rawValue)
                XCTAssertGreaterThan(page.bounds.width, 200)
                XCTAssertLessThanOrEqual(page.bounds.width, detail.bounds.width + 1)
                if id == .ai && width == 375 {
                    let addProfile = try XCTUnwrap(find("settings.ai.addProfile", in: page) as? UIButton)
                    addProfile.sendActions(for: addProfile.allControlEvents)
                    let form = try XCTUnwrap(find("settings.ai.form", in: page))
                    let save = try XCTUnwrap(views(form).compactMap { $0 as? UIButton }.first {
                        ($0.configuration?.title ?? $0.currentTitle) == "保存服务"
                    })
                    save.sendActions(for: save.allControlEvents)
                    XCTAssertTrue(views(form).contains { ($0 as? UILabel)?.text?.contains("请检查别名和地址") == true })
                    XCTAssertNil(vc.presentedViewController)
                    vc.view.layoutIfNeeded()
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let image = UIGraphicsImageRenderer(bounds: vc.view.bounds, format: format).image { _ in
                    vc.view.drawHierarchy(in: vc.view.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "Settings-\(id.rawValue)-\(Int(width))"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
        #endif
    }

    @MainActor func testAISettingsActionsStayInsideHost() throws {
        XCTAssertFalse(AIServiceSettingsViewController().isInline)
        XCTAssertFalse(AIPromptSettingsViewController().isInline)
        XCTAssertFalse(OnlineOcrSettingsViewController().isInline)
        let vc = settings()
        vc.selectPage(.ai)
        let page = try XCTUnwrap(find("settings.page.ai", in: vc.view))
        XCTAssertNotNil(find("settings.ai.summary", in: page))
        for preset in ["gemini", "openai", "deepseek", "doubao"] {
            XCTAssertNotNil(find("settings.ai.preset-" + preset, in: page))
        }
        let addProfile = try XCTUnwrap(find("settings.ai.addProfile", in: page) as? UIButton)
        addProfile.sendActions(for: addProfile.allControlEvents)
        let form = try XCTUnwrap(find("settings.ai.form", in: page))
        XCTAssertFalse(form.isHidden)
        let fields = views(form).compactMap { $0 as? UITextField }
        XCTAssertEqual(fields.count, 3)
        let secret = try XCTUnwrap(fields.first(where: \.isSecureTextEntry))
        secret.text = "mock"
        try XCTUnwrap(fields.first { $0.keyboardType == .URL }).sendActions(for: .editingChanged)
        XCTAssertTrue((secret.text ?? "").isEmpty)
        vc.selectPage(.aiPrompts)
        let prompts = try XCTUnwrap(find("settings.page.aiPrompts", in: vc.view))
        let reset = try XCTUnwrap(views(prompts).compactMap { $0 as? UIButton }.first { $0.currentTitle == "恢复全部默认设置" })
        reset.sendActions(for: .touchUpInside)
        XCTAssertTrue(views(prompts).contains { ($0 as? UILabel)?.text == "恢复全部默认设置？" })
        XCTAssertNil(vc.presentedViewController)
        XCTAssertTrue(vc.children.allSatisfy { $0.presentedViewController == nil })
    }

    @MainActor func testModelEditKeepsSelectionButRequiresNewVisionDecision() throws {
        let defaults = UserDefaults.standard
        let catalog = SFAIModelCatalogStore.self
        let savedProfiles = defaults.object(forKey: catalog.profilesKey)
        let savedSelection = defaults.object(forKey: catalog.selectionKey)
        defer {
            defaults.set(savedProfiles, forKey: catalog.profilesKey)
            defaults.set(savedSelection, forKey: catalog.selectionKey)
        }
        let model = SFAIModelEntry(modelID: "before", vision: .supported)
        let service = SFAIServiceProfile(alias: "Classroom", endpoint: "https://class.example/chat", models: [model])
        catalog.saveProfiles([service])
        catalog.saveSelection(SFAISelection(profileID: service.id, modelEntryID: model.id))
        let vc = settings()
        vc.selectPage(.ai)
        let page = try XCTUnwrap(find("settings.page.ai", in: vc.view))
        let summary = try XCTUnwrap(find("settings.ai.summary", in: page) as? UILabel)
        XCTAssertTrue(summary.text?.contains("可识图") == true)
        func press(_ name: String) throws {
            let button = try XCTUnwrap(views(page).compactMap { $0 as? UIButton }.first {
                ($0.configuration?.title ?? $0.currentTitle) == name
            })
            button.sendActions(for: button.allControlEvents)
        }
        try press("编辑模型")
        let fields = views(page).compactMap { $0 as? UITextField }
        try XCTUnwrap(fields.first { $0.accessibilityLabel == "模型 ID" }).text = "after"
        try XCTUnwrap(fields.first { $0.accessibilityLabel == "显示名称（选填）" }).text = ""
        try press("保存模型")
        let current = try XCTUnwrap(catalog.resolveCurrent())
        XCTAssertEqual(current.model.id, model.id)
        XCTAssertEqual(current.model.modelID, "after")
        XCTAssertEqual(current.model.vision, .unknown)
        XCTAssertEqual(summary.text, "Classroom · after · 未确认")
        XCTAssertNil(vc.presentedViewController)
    }

    @MainActor func testPromptSaveKeepsEditorAndUpdatesReopenedSettings() throws {
        let defaults = UserDefaults.standard
        let keys = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("sf.ai.") }
        defer {
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("sf.ai.") && keys[key] == nil {
                defaults.removeObject(forKey: key)
            }
            for (key, value) in keys { defaults.set(value, forKey: key) }
        }
        let vc = settings()
        vc.selectPage(.aiPrompts)
        let editor = try XCTUnwrap(vc.children.compactMap { $0 as? AIPromptSettingsViewController }.first)
        var changes = 0
        editor.onChanged = { changes += 1 }
        let extra = try XCTUnwrap(find("settings.aiPrompts.extra", in: vc.view) as? UITextView)
        let ocr = try XCTUnwrap(find("settings.aiPrompts.ocr", in: vc.view) as? UITextView)
        extra.text = "分步骤讲解"
        ocr.text = "只输出公式"
        try XCTUnwrap(find("settings.aiPrompts.save", in: vc.view) as? UIButton).sendActions(for: .touchUpInside)
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(editor.parent === vc)
        XCTAssertEqual(SFAIPromptSettingsStore.customOcrPrompt, "只输出公式")
        let next = settings()
        next.selectPage(.aiPrompts)
        XCTAssertEqual((find("settings.aiPrompts.extra", in: next.view) as? UITextView)?.text, "分步骤讲解")
        XCTAssertEqual((find("settings.aiPrompts.ocr", in: next.view) as? UITextView)?.text, "只输出公式")
    }

    @MainActor func testSettingsReleasesVisitedEditors() async throws {
        weak var parent: AppSettingsViewController?
        weak var child: UIViewController?
        autoreleasepool {
            let vc = settings()
            parent = vc
            for id in [SFSettingsPageID.ai, .aiPrompts, .ocr, .collaboration] { vc.selectPage(id) }
            child = vc.children.last
            XCTAssertNotNil(child)
        }
        for _ in 0..<100 where parent != nil || child != nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(parent)
        XCTAssertNil(child)
    }

    @MainActor func testCollaborativeQualityUsesExistingSetter() throws {
        let key = CollabViewerQuality.defaultsKey
        let old = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(old, forKey: key) }
        let vc = settings()
        vc.selectPage(.collaboration)
        let quality = try XCTUnwrap(find("settings.collaboration.quality", in: vc.view) as? UISegmentedControl)
        let next: CollabViewerQuality = CollabViewerQuality.current == .hd ? .lossless : .hd
        let changed = expectation(forNotification: .sfCollabViewerQualityDidChange, object: nil) {
            $0.object as? CollabViewerQuality == next
        }
        quality.selectedSegmentIndex = next.rawValue
        quality.sendActions(for: .valueChanged)
        wait(for: [changed], timeout: 1)
        XCTAssertEqual(CollabViewerQuality.current, next)
        XCTAssertTrue(try XCTUnwrap(find("settings.collaboration.token", in: vc.view) as? UITextField).isSecureTextEntry)
    }

    @MainActor func testNotebookGridPreferencesAreScoped() throws {
        let a = UUID().uuidString
        let b = UUID().uuidString
        let defaults = UserDefaults.standard
        defer {
            defaults.removeObject(forKey: "sf.paper.density." + a)
            defaults.removeObject(forKey: "sf.paper.hideGridInPdf." + a)
        }
        let paper = NotebookShelfViewController()
        paper.activeNotebookId = a
        var density: Float?
        paper.onDensityChanged = { density = $0 }
        let vc = settings()
        vc.makePaperEditor = { paper }
        vc.selectPage(.paper)
        XCTAssertTrue(paper.isInline)
        XCTAssertEqual(views(vc.view).compactMap { $0 as? UISwitch }.filter { $0.accessibilityLabel == "纸张随系统深色模式" }.count, 1)
        let control = try XCTUnwrap(find("settings.paper.density", in: vc.view) as? UISegmentedControl)
        control.selectedSegmentIndex = 0
        control.sendActions(for: .valueChanged)
        XCTAssertEqual(density, 0.75)
        XCTAssertEqual(defaults.float(forKey: "sf.paper.density." + a), 0.75)
        let grid = try XCTUnwrap(find("settings.paper.hideGridInPdf", in: vc.view) as? UISwitch)
        grid.isOn = true
        grid.sendActions(for: .valueChanged)
        XCTAssertTrue(defaults.bool(forKey: "sf.paper.hideGridInPdf." + a))
        paper.isCurrentNotebook = { false }
        grid.isOn = false
        grid.sendActions(for: .valueChanged)
        control.selectedSegmentIndex = 2
        control.sendActions(for: .valueChanged)
        XCTAssertTrue(defaults.bool(forKey: "sf.paper.hideGridInPdf." + a))
        XCTAssertEqual(defaults.float(forKey: "sf.paper.density." + a), 0.75)
        XCTAssertEqual(density, 0.75)
        let other = NotebookShelfViewController()
        other.activeNotebookId = b
        XCTAssertFalse(try XCTUnwrap(find("settings.paper.hideGridInPdf", in: other.view) as? UISwitch).isOn)
        XCTAssertEqual(try XCTUnwrap(find("settings.paper.density", in: other.view) as? UISegmentedControl).selectedSegmentIndex, 1)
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
