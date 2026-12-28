import UIKit
import XCTest
import SFUIKitDesign
import SFModel
import SFInkCanvas
import SFMediaWindowFeature
@testable import SFAIFeature
import SFStorage
import SFOCRFeature
import SFCalculatorFeature
@testable import SampiFolioApp

@MainActor
final class WorkspaceAppearanceTests: XCTestCase {
    @MainActor
    func testPythonToolboxEntryAndActiveState() throws {
        let hub = MathToolboxHubViewController()
        hub.isEmbedded = true
        hub.pythonActive = true
        var tapped = false
        hub.onAction = { if case .togglePython = $0 { tapped = true } }
        hub.loadViewIfNeeded()
        let button = try XCTUnwrap(descendants(hub.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityLabel == "Python 演算" })
        XCTAssertTrue(button.accessibilityTraits.contains(.selected))
        button.sendActions(for: .touchUpInside)
        XCTAssertTrue(tapped)
    }

    func testGlassHeaderButtonAndDynamicSymbol() {
        let button = SFDesignTokens.makeGlassCircleHeaderButton(symbol: "xmark", accessibilityLabel: "关闭", accessibilityIdentifier: "test.close")
        let glass = button.subviews.compactMap { $0 as? SFGlassMaterialView }.first
        XCTAssertNotNil(glass)
        XCTAssertEqual(glass?.isUserInteractionEnabled, false)
        XCTAssertTrue(button.isPointerInteractionEnabled)
        XCTAssertEqual(button.accessibilityIdentifier, "test.close")
        SFDesignTokens.updateGlassCircleHeaderButton(button, symbol: "gearshape.fill")
        XCTAssertNotNil(button.configuration?.image)
    }

    func testCollaborationBookshelfTintRestores() {
        let pill = WorkspaceTopLeftPill()
        pill.updateCollabActive(true)
        XCTAssertEqual(pill.bookshelfTintColorForTesting, .systemGreen)
        pill.updateCollabActive(false)
        XCTAssertEqual(pill.bookshelfTintColorForTesting, .label)
    }

    func testFormulaReplacementRequiresSelection() throws {
        let withoutSelection = OCRResultViewController(sourceImage: UIImage(), mode: .formula)
        withoutSelection.loadViewIfNeeded()
        let disabled = try XCTUnwrap(descendants(withoutSelection.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "删除原手写并替换为公式" })
        XCTAssertFalse(disabled.isEnabled)
        let withSelection = OCRResultViewController(sourceImage: UIImage(), mode: .formula)
        withSelection.canReplaceOriginal = true
        withSelection.loadViewIfNeeded()
        let enabled = try XCTUnwrap(descendants(withSelection.view).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "删除原手写并替换为公式" })
        XCTAssertTrue(enabled.isEnabled)
        XCTAssertEqual(enabled.configuration?.title, "替换原文")
    }
    private func descendants(_ root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap { descendants($0) }
    }

    func testNativeMaterialsAndWheelInteraction() throws {
        let quick = QuickActionWheelView(frame: CGRect(x: 0, y: 0, width: 196, height: 392))
        let brush = BrushQuickWheelView(frame: CGRect(x: 0, y: 0, width: 224, height: 224))
        quick.setExpanded(true)
        brush.setExpanded(true)
        let hosts: [UIView] = [
            quick, brush, BrushFloatingBarView(workspaceId: "test-mat"),
            WorkspaceTopLeftPill(), WorkspaceTopRightPill(), WorkspacePagePill(),
            PerformanceHUDView(), MovableToolDockView(), SideDockedPanelHostView()
        ]
        for host in hosts {
            let effectViews = descendants(host).compactMap { $0 as? UIVisualEffectView }
            #if compiler(>=6.2)
            if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
                let material = try XCTUnwrap(
                    effectViews.first { !($0.effect is UIGlassContainerEffect) },
                    "Missing material on \(type(of: host))"
                )
                XCTAssertTrue(material.effect is UIGlassEffect, "\(type(of: host))")
                for effectView in effectViews {
                    if let glass = effectView.effect as? UIGlassEffect {
                        XCTAssertFalse(glass.isInteractive, "Expected non-interactive glass on \(type(of: host)) (\(effectView.accessibilityIdentifier ?? "unnamed"))")
                    }
                }
                if host is MovableToolDockView {
                    let main = try XCTUnwrap(effectViews.first { $0.accessibilityIdentifier == "dock.mainMaterial" })
                    let insert = try XCTUnwrap(effectViews.first { $0.accessibilityIdentifier == "dock.insertMaterial" })
                    XCTAssertTrue(main.effect is UIGlassEffect, "dock.mainMaterial")
                    XCTAssertTrue(insert.effect is UIGlassEffect, "dock.insertMaterial")
                }
                continue
            }
            #endif
            _ = try XCTUnwrap(effectViews.first, "Missing material on \(type(of: host))")
        }
        quick.layoutIfNeeded()
        XCTAssertNil(quick.hitTest(CGPoint(x: 2, y: 2), with: nil))
        let actions = descendants(quick).compactMap { $0 as? UIButton }
        for title in ["图片", "公式", "绘图", "几何", "视频", "转式", "转字", "AI", "计算"] {
            let button = try XCTUnwrap(actions.first { $0.accessibilityLabel == title })
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: quick)
            XCTAssertTrue(quick.hitTest(point, with: nil) === button, title)
        }
        quick.setExpanded(false)
        XCTAssertNil(quick.hitTest(CGPoint(x: 40, y: 196), with: nil))
    }

    func testHubLayoutsAcrossWindowSizes() {
        for controller in [InsertHubViewController() as UIViewController, MoreHubViewController()] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                controller.overrideUserInterfaceStyle = style
                for width: CGFloat in [360, 540, 810] {
                    controller.view.frame = CGRect(x: 0, y: 0, width: width, height: 740)
                    controller.view.layoutIfNeeded()
                    controller.view.layoutIfNeeded()
                    if controller is InsertHubViewController {
                        let cv = descendants(controller.view).compactMap { $0 as? UICollectionView }.first
                        XCTAssertNotNil(cv)
                        XCTAssertEqual(cv?.numberOfSections, 3)
                        XCTAssertEqual(cv?.numberOfItems(inSection: 0), 4)
                    } else if let more = controller as? MoreHubViewController {
                        XCTAssertEqual(more.exportMenuForTesting?.children.count, 3)
                        XCTAssertEqual(more.projectionMenuForTesting?.children.count, 3)
                    }
                    if width == 360 || width == 810 {
                        let name = controller is InsertHubViewController ? "Insert" : "More"
                        let mode = style == .light ? "light" : "dark"
                        attachPreview(controller.view, name: "\(name)-\(mode)-\(Int(width))")
                    }
                    let buttons = descendants(controller.view).compactMap { $0 as? UIButton }
                    XCTAssertFalse(buttons.isEmpty)
                    for button in buttons where !button.isHidden {
                        XCTAssertLessThanOrEqual(button.bounds.width, width + 1)
                    }
                }
            }
        }
    }

    func testDockReflowsWithoutChangingPreferredEdge() {
        let key = "sf.dock.edge"
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }
        for edge in [SFDockEdge.left, .right, .top, .bottom] {
            defaults.set(edge.rawValue, forKey: key)
            let dock = MovableToolDockView()
            for width: CGFloat in [320, 375, 744, 1024, 1366] {
                for height: CGFloat in [360, 768] {
                    let safe = CGRect(x: 0, y: 24, width: width, height: height)
                    for open in [false, true, false] {
                        dock.fit(in: safe, avoidTopLeft: 68, avoidTopRight: 114,
                                 avoidBottomLeft: 280, avoidBottomRight: 210, topOffset: 68,
                                 rightClearance: 42, rightPanelOpen: open)
                        XCTAssertTrue(safe.contains(dock.frame))
                        XCTAssertEqual(dock.edge, edge)
                        if edge == .right {
                            if open || height == 360 { XCTAssertEqual(dock.stack.axis, .horizontal) }
                            else { XCTAssertLessThanOrEqual(dock.frame.maxX, safe.maxX - 44) }
                        }
                    }
                }
            }
        }
    }

    func testMetricsAvoidSecondToolbarRow() {
        let hud = PerformanceHUDView(frame: CGRect(x: 12, y: 68, width: 270, height: 48))
        let safe = CGRect(x: 0, y: 0, width: 320, height: 640)
        let dock = CGRect(x: 10, y: 78, width: 300, height: 50)
        let anchor = hud.frame.origin
        hud.position(from: anchor, within: safe, avoiding: dock)
        XCTAssertFalse(hud.frame.intersects(dock))
        XCTAssertTrue(safe.contains(hud.frame))
        hud.position(from: anchor, within: safe, avoiding: .null)
        XCTAssertEqual(hud.frame.origin, anchor)
    }

    func testBrushTargetsAndCollapsedShortcut() throws {
        let brush = BrushQuickWheelView(frame: CGRect(x: 0, y: 0, width: 224, height: 224))
        brush.setExpanded(true)
        brush.layoutIfNeeded()
        let swatch = try XCTUnwrap(descendants(brush).first { $0.accessibilityLabel == "蓝色" })
        let point = swatch.convert(CGPoint(x: swatch.bounds.midX, y: swatch.bounds.midY), to: brush)
        XCTAssertTrue(brush.hitTest(point, with: nil) === swatch)
        let wheel = QuickActionWheelView(frame: CGRect(x: 0, y: 0, width: 196, height: 392))
        wheel.setExpanded(false)
        wheel.layoutIfNeeded()
        XCTAssertNil(wheel.hitTest(CGPoint(x: 155, y: 196), with: nil))
        let tab = SFQuickToolsCollapsedTabView()
        tab.layoutIfNeeded()
        XCTAssertEqual(tab.accessibilityLabel, "展开快捷工具")
        XCTAssertEqual(tab.bounds.width, 44, accuracy: 0.5)
        XCTAssertEqual(tab.bounds.height, 52, accuracy: 0.5)
    }

    func testV9PaletteStoreAndQuickToolsGeometry() throws {
        // Palette HEX / RGB validation (V9 §13.3)
        XCTAssertEqual(SFInkPaletteStore.parseHex("#008899"), 0xFF008899)
        XCTAssertEqual(SFInkPaletteStore.parseHex("008899"), 0xFF008899)
        XCTAssertEqual(SFInkPaletteStore.parseHex("ff00aa"), 0xFFFF00AA)
        XCTAssertNil(SFInkPaletteStore.parseHex("#12345"))
        XCTAssertNil(SFInkPaletteStore.parseHex("GGGGGG"))
        XCTAssertEqual(SFInkPaletteStore.parseRGBComponent("0"), 0)
        XCTAssertEqual(SFInkPaletteStore.parseRGBComponent("255"), 255)
        XCTAssertNil(SFInkPaletteStore.parseRGBComponent("256"))
        XCTAssertNil(SFInkPaletteStore.parseRGBComponent("-1"))
        XCTAssertNil(SFInkPaletteStore.parseRGBComponent(""))

        // Reordering active slot preserves actual ink color (V9 §13.2)
        let base = SFInkPaletteStore.defaultSlots()
        let reordered = SFInkPaletteStore.reorder(base, from: 1, to: 4)
        let resolved = SFInkPaletteStore.resolveActiveColorAfterCommit(
            previousColor: base[1].colorARGB,
            previousSlotID: base[1].id,
            oldSlots: base,
            newSlots: reordered,
            didResetDefaults: false
        )
        XCTAssertEqual(resolved.color, base[1].colorARGB)
        XCTAssertEqual(resolved.slotID, base[1].id)

        // Bar reference heights (V9 §5)
        XCTAssertEqual(SFQuickWheelGeometry.barHeight(toolCount: 10, showLabels: true), 350, accuracy: 0.5)
        XCTAssertEqual(SFQuickWheelGeometry.barHeight(toolCount: 10, showLabels: false), 310, accuracy: 0.5)

        // Single-ring 6 default angles & deterministic hit arbitration (V9 §4 & §12.1)
        let angles = SFQuickWheelGeometry.singleOuterAngles(count: 6)
        XCTAssertEqual(angles.count, 6)
        XCTAssertEqual(angles[0], -74.5, accuracy: 0.01)
        XCTAssertEqual(angles[5], 74.5, accuracy: 0.01)
        let centers = angles.map {
            SFQuickWheelGeometry.singlePoint(track: SFQuickWheelGeometry.singleOuterTrack, angleDeg: $0)
        }
        for (i, c) in centers.enumerated() {
            let hit = SFQuickWheelGeometry.singleRingHitTarget(
                at: c,
                outerCenters: centers,
                showingTempCandidates: false,
                tempCenters: [],
                midEnabled: [true, true, true]
            )
            XCTAssertEqual(hit, .outerTool(i))
        }
        let pinHit = SFQuickWheelGeometry.singleRingHitTarget(
            at: CGPoint(x: 109, y: 80),
            outerCenters: centers,
            showingTempCandidates: false,
            tempCenters: [],
            midEnabled: [true, true, true]
        )
        XCTAssertEqual(pinHit, .pin)

        // AI request body omits image_url strictly for textOnly / unknown models (V9 §14.7)
        let textOnlyData = try SFAIModelCatalogStore.buildChatRequestBody(
            modelID: "test-model",
            systemPrompt: "sys",
            history: [],
            userText: "hello",
            attachImage: true,
            vision: .textOnly,
            jpegBase64: "AAAA"
        )
        let textOnlyStr = String(decoding: textOnlyData, as: UTF8.self)
        XCTAssertFalse(textOnlyStr.contains("image_url"))
        XCTAssertFalse(textOnlyStr.contains("data:image/jpeg"))

        let visionData = try SFAIModelCatalogStore.buildChatRequestBody(
            modelID: "test-vision",
            systemPrompt: "sys",
            history: [],
            userText: "hello",
            attachImage: true,
            vision: .supported,
            jpegBase64: "AAAA"
        )
        let visionStr = String(decoding: visionData, as: UTF8.self)
        XCTAssertTrue(visionStr.contains("image_url"))
    }

    func testDockLayoutSanitizingAndPersistence() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var config = SFDockLayoutConfig()
        config.primaryItems.append(.pen)
        config.secondaryItems.removeAll { $0 == .text }
        // Preserve the user's order and append missing tools to the end of their default page.
        let expected = SFDockLayoutConfig(secondaryItems: [.geometry, .laser, .pointer, .hand, .paperSettings, .text])
        XCTAssertEqual(config.sanitized(), expected)
        config = config.sanitized()
        XCTAssertTrue(config.move(.lasso, to: 2))
        XCTAssertEqual(config.hiddenItems.first?.originPage, 0)
        XCTAssertTrue(config.move(.lasso, to: 0))
        XCTAssertEqual(config.primaryItems.last, .lasso)
        XCTAssertTrue(config.move(.geometry, to: 0, at: 0))
        SFDockPreferences.writeLayout(config, defaults: defaults)
        XCTAssertEqual(SFDockPreferences.readLayout(defaults: defaults), config)
        for item in SFDockItemID.allCases where item != .pen { XCTAssertTrue(config.move(item, to: 2)) }
        XCTAssertFalse(config.move(.pen, to: 2))
        SFDockPreferences.writeLayout(nil, defaults: defaults)
        XCTAssertEqual(SFDockPreferences.readLayout(defaults: defaults), SFDockLayoutConfig())
    }

    func testDockEqualPagesWithFixedSettingsAndEmptySecondary() throws {
        let defaults = UserDefaults.standard
        let savedLayout = defaults.data(forKey: SFDockPreferences.layoutConfigKey).map { _ in
            SFDockPreferences.readLayout(defaults: defaults)
        }
        defer { SFDockPreferences.saveLayoutConfig(savedLayout) }
        let keys = [SFDockPreferences.edgeKey, SFDockPreferences.hideInkColorsKey]
        let original = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) } }
        let safe = CGRect(x: 0, y: 0, width: 1024, height: 900)
        for edge in [SFDockEdge.top, .left] {
            defaults.set(edge.rawValue, forKey: SFDockPreferences.edgeKey)
            for empty in [false, true] {
                var config = SFDockLayoutConfig()
                if empty {
                    for id in config.secondaryItems { config.move(id, to: 0, at: 0) }
                    config.move(.geometry, to: 0, at: 0)
                }
                SFDockPreferences.saveLayoutConfig(config)
                defaults.set(empty, forKey: SFDockPreferences.hideInkColorsKey)
                let dock = MovableToolDockView()
                dock.fit(in: safe)
                if empty { XCTAssertEqual(dock.stack.arrangedSubviews.first?.accessibilityLabel, "几何图形") }
                let before = dock.frame
                let gear = try XCTUnwrap(descendants(dock).first { $0.accessibilityIdentifier == "dock.settingsButton" })
                XCTAssertTrue(gear.isHidden)
                dock.setToolPage(.secondary, animated: false)
                dock.fit(in: safe)
                XCTAssertEqual(dock.currentPage, .secondary)
                XCTAssertEqual(dock.frame, before)
                XCTAssertFalse(gear.isHidden)
                let host = try XCTUnwrap(gear.superview)
                host.superview?.layoutIfNeeded()
                XCTAssertEqual(edge == .top ? gear.frame.maxX : gear.frame.maxY,
                               (edge == .top ? dock.toolsAnchorView.bounds.width : dock.toolsAnchorView.bounds.height) - 4, accuracy: 0.5)
            }
        }
    }

    func testFreeVerticalBrushAndLegacyPosition() throws {
        let id = UUID().uuidString
        defer { SFBrushControlPreferences.resetBarPosition(workspaceId: id) }
        SFBrushControlPreferences.saveBarDockSide(.left, workspaceId: id)
        XCTAssertEqual(SFBrushControlPreferences.loadBarOrientation(workspaceId: id), .vertical)
        SFBrushControlPreferences.saveBarOrientation(.vertical, workspaceId: id)
        SFBrushControlPreferences.saveBarNormalizedCenter(CGPoint(x: 0.5, y: 0.5), workspaceId: id)
        let bar = BrushFloatingBarView(workspaceId: id)
        bar.setExpanded(true)
        let safe = CGRect(x: 0, y: 0, width: 1024, height: 768)
        bar.fit(in: safe)
        XCTAssertEqual(bar.center, CGPoint(x: 512, y: 384))
        XCTAssertTrue(bar.isVertical)
        SFBrushControlPreferences.saveBarNormalizedCenter(CGPoint(x: 1, y: 1), workspaceId: id)
        for reserve: CGFloat in [0, 42, 114, 154] {
            bar.fit(in: safe, avoidTop: 58, avoidRight: reserve, avoidBottomRight: CGSize(width: 200, height: 64))
            XCTAssertLessThanOrEqual(bar.frame.maxX, 1024 - reserve - 12)
            XCTAssertGreaterThanOrEqual(bar.frame.minY, 70)
            XCTAssertLessThanOrEqual(bar.frame.maxY, 768 - 64 - 12)
        }
        SFBrushControlPreferences.resetBarPosition(workspaceId: id)
        XCTAssertEqual(SFBrushControlPreferences.loadBarOrientation(workspaceId: id), .horizontal)
        XCTAssertNil(SFBrushControlPreferences.loadBarNormalizedCenter(workspaceId: id))
    }

    func testV13DockTwoPagesAndTopLeftAutoCollapse() throws {
        // 1. Two-page dock geometry, arrow side swap, independent 50pt '+' button, 8pt gap
        let dockKey = SFDockPreferences.edgeKey
        let hideKey = SFDockPreferences.hideInkColorsKey
        let origEdge = UserDefaults.standard.object(forKey: dockKey)
        let origHide = UserDefaults.standard.object(forKey: hideKey)
        defer {
            UserDefaults.standard.set(origEdge, forKey: dockKey)
            UserDefaults.standard.set(origHide, forKey: hideKey)
        }
        UserDefaults.standard.set(SFDockEdge.top.rawValue, forKey: dockKey)
        UserDefaults.standard.set(false, forKey: hideKey)

        let dock = MovableToolDockView()
        let safe = CGRect(x: 0, y: 0, width: 1024, height: 768)
        dock.fit(in: safe, avoidTopLeft: 62, avoidTopRight: 114, avoidBottomLeft: 68, avoidBottomRight: 168, topOffset: 58)
        let mainMat = try XCTUnwrap(descendants(dock).first { $0.accessibilityIdentifier == "dock.mainMaterial" })
        let insertMat = try XCTUnwrap(descendants(dock).first { $0.accessibilityIdentifier == "dock.insertMaterial" })
        let arrow = try XCTUnwrap(descendants(dock).first { $0.accessibilityIdentifier == "dock.pageArrow" } as? UIButton)

        XCTAssertEqual(insertMat.bounds.width, 50, accuracy: 0.5)
        XCTAssertEqual(insertMat.bounds.height, 50, accuracy: 0.5)
        XCTAssertEqual(insertMat.frame.minX - mainMat.frame.maxX, 8, accuracy: 0.5)
        XCTAssertEqual(dock.currentPage, .primary)
        XCTAssertEqual(arrow.accessibilityLabel, "下一页工具，第 1 页，共 2 页")
        XCTAssertGreaterThan(arrow.frame.midX, mainMat.bounds.midX)

        dock.setToolPage(.secondary, animated: false)
        dock.fit(in: safe, avoidTopLeft: 62, avoidTopRight: 114, avoidBottomLeft: 68, avoidBottomRight: 168, topOffset: 58)
        XCTAssertEqual(dock.currentPage, .secondary)
        XCTAssertEqual(arrow.accessibilityLabel, "上一页工具，第 2 页，共 2 页")
        XCTAssertLessThan(arrow.frame.midX, mainMat.bounds.midX)

        // Vertical dock checks
        UserDefaults.standard.set(SFDockEdge.left.rawValue, forKey: dockKey)
        let vDock = MovableToolDockView()
        vDock.fit(in: safe, avoidTopLeft: 62, avoidTopRight: 114, avoidBottomLeft: 68, avoidBottomRight: 168, topOffset: 58)
        let vMain = try XCTUnwrap(descendants(vDock).first { $0.accessibilityIdentifier == "dock.mainMaterial" })
        let vInsert = try XCTUnwrap(descendants(vDock).first { $0.accessibilityIdentifier == "dock.insertMaterial" })
        XCTAssertEqual(vInsert.frame.minY - vMain.frame.maxY, 8, accuracy: 0.5)

        // 2. Top-left pill auto-collapse state machine (V13 §18.5)
        let pillKey = SFTopLeftPillPreferences.autoCollapseKey
        let origAuto = UserDefaults.standard.object(forKey: pillKey)
        defer { UserDefaults.standard.set(origAuto, forKey: pillKey) }
        UserDefaults.standard.set(true, forKey: pillKey)

        let pill = WorkspaceTopLeftPill()
        var bookshelfOpens = 0
        pill.onOpenBookshelf = { bookshelfOpens += 1 }
        XCTAssertTrue(pill.isCollapsedToCircle)
        let shelfBtn = try XCTUnwrap(descendants(pill).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "展开笔记控制" })
        shelfBtn.sendActions(for: .touchUpInside)
        XCTAssertFalse(pill.isCollapsedToCircle)
        XCTAssertEqual(bookshelfOpens, 0)
        // Compact layout change must NOT re-collapse expanded state
        pill.updateCompact(isCompact: true)
        XCTAssertFalse(pill.isCollapsedToCircle)
        // Second stable tap opens bookshelf once
        shelfBtn.sendActions(for: .touchUpInside)
        XCTAssertEqual(bookshelfOpens, 1)
    }

    func testGlassSheetsAndScrollablePalettes() throws {
        let list = SFGlassDialog(title: "课堂辅助工具", message: nil, preferredStyle: .actionSheet)
        for i in 1...24 {
            list.addAction(SFDialogAction(title: "课堂工具 \(i)", style: .default))
        }
        list.addAction(SFDialogAction(title: "取消", style: .cancel))
        let prompt = SFGlassDialog(title: "新建笔记", message: "填写笔记名称和学科", preferredStyle: .alert)
        prompt.addTextField { $0.placeholder = "标题" }
        prompt.addTextField { $0.placeholder = "学科" }
        prompt.addAction(SFDialogAction(title: "取消", style: .cancel))
        prompt.addAction(SFDialogAction(title: "创建", style: .default))
        let geometry = ToolOptionsBubbleView(tool: .line, brush: SFBrushState())
        let panels: [(String, SFGlassPanelController)] = [
            ("InsertPanel", SFGlassPanelController(root: InsertHubViewController())),
            ("MorePanel", SFGlassPanelController(root: MoreHubViewController())),
            ("Geometry", SFGlassPanelController(title: "几何图形选项", content: geometry, width: 384)),
            ("NewNote", prompt), ("List", list)
        ]
        for (name, controller) in panels {
            XCTAssertEqual(controller.modalPresentationStyle, .overFullScreen)
            let root = try XCTUnwrap(controller.view)
            let panel = try XCTUnwrap(root.subviews.compactMap { $0 as? SFGlassPanelView }.first)
            #if compiler(>=6.2)
            if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
                XCTAssertTrue(panel.effect is UIGlassEffect)
            }
            #endif
            for size in [CGSize(width: 375, height: 320), CGSize(width: 1024, height: 820)] {
                root.frame = CGRect(origin: .zero, size: size)
                root.setNeedsLayout()
                root.layoutIfNeeded()
                root.layoutIfNeeded()
                XCTAssertTrue(root.bounds.contains(panel.frame), "\(name) \(panel.frame) in \(root.bounds)")
                XCTAssertGreaterThan(panel.frame.height, 130, name)
                if controller === list {
                    let scroll = try XCTUnwrap(descendants(root).first { $0.accessibilityIdentifier == "glass.scroll" } as? UIScrollView)
                    XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
                }
            }
            for style in [UIUserInterfaceStyle.light, .dark] {
                controller.overrideUserInterfaceStyle = style
                root.backgroundColor = style == .light ? SFDesignTokens.workspace : .darkGray
                root.layoutIfNeeded()
                attachPreview(root, name: name + (style == .light ? "-light" : "-dark"))
            }
        }
    }

    /// UIKit's offline drawHierarchy omits the compositor's glass backdrop.
    /// Let CI capture the actual display while each panel is on screen.
    func testVisibleGlassPanels() async throws {
        #if targetEnvironment(simulator)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.windowLevel = .alert
        window.isHidden = false
        defer { window.isHidden = true }
        let page = UILabel(frame: host.view.bounds.insetBy(dx: 40, dy: 20))
        page.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        page.numberOfLines = 0
        page.font = .preferredFont(forTextStyle: .title2)
        page.textColor = .secondaryLabel
        page.text = String(repeating: "数学讲义     ∫ f(x) dx       导数与微积分应用          矩阵特征值       y = sin(x)\n\n", count: 32)
        host.view.addSubview(page)
        func geoPanel(compact: Bool) -> UIViewController {
            let demo = UIViewController()
            demo.modalPresentationStyle = .overFullScreen
            let width = min(compact ? CGFloat(352) : 760, host.view.bounds.width - 32)
            let frame = CGRect(x: (host.view.bounds.width - width) / 2, y: 90, width: width, height: compact ? 420 : 570)
            let panel = SFFloatingToolWindow(
                id: SFFloatingWindowID(workspaceId: "demo", kind: .geogebra),
                title: "GeoGebra", record: SFFloatingWindowRecord(lastExpandedFrame: frame)
            )
            demo.view.addSubview(panel)
            panel.layoutIfNeeded()
            let geo = GeoGebraWindowView(frame: panel.contentContainer.bounds)
            geo.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            panel.contentContainer.addSubview(geo)
            geo.attachHeader(to: panel)
            geo.evalCommands("f(x)=sin(x)\nA=(1,sin(1))")
            return demo
        }
        let captures: [(String, Bool, () -> UIViewController)] = [
            ("GeoGebra-light", false, { geoPanel(compact: false) }),
            ("GeoGebra-dark", true, { geoPanel(compact: true) }),
            ("Delete-light", false, {
                let dialog = SFGlassDialog(title: "删除页面", message: "确认删除当前页面？", preferredStyle: .alert)
                dialog.addAction(SFDialogAction(title: "取消", style: .cancel))
                dialog.addAction(SFDialogAction(title: "删除", style: .destructive))
                return dialog
            }),
            ("Insert-light", false, { SFGlassPanelController(root: InsertHubViewController()) }),
            ("Settings-light", false, {
                let settings = AppSettingsViewController(state: .init(
                    brushWheelPinned: true, quickWheelPinned: false, quickWheelLabels: true,
                    pencilOnlyMode: false, showPerfHUD: false
                ))
                settings.modalPresentationStyle = .overFullScreen
                return settings
            }),
            ("More-dark", true, { SFGlassPanelController(root: MoreHubViewController()) }),
            ("Settings-dark", true, {
                let settings = AppSettingsViewController(state: .init(
                    brushWheelPinned: true, quickWheelPinned: false, quickWheelLabels: true,
                    pencilOnlyMode: false, showPerfHUD: false
                ))
                settings.modalPresentationStyle = .overFullScreen
                return settings
            }),
            ("MultiWindow-light", false, {
                let demo = UIViewController()
                demo.modalPresentationStyle = .overFullScreen
                demo.view.backgroundColor = .clear
                // Canvas paper backdrop (grid) contrasting with scratchpad (polar)
                let canvasPreview = SFPaperPatternView(frame: demo.view.bounds)
                canvasPreview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                canvasPreview.style = .grid
                canvasPreview.theme = .warmIvory
                canvasPreview.cellStep = 28
                demo.view.addSubview(canvasPreview)

                let win1 = SFFloatingToolWindow(
                    id: SFFloatingWindowID(workspaceId: "demo", kind: .calculator),
                    title: "科学计算器",
                    record: SFFloatingWindowRecord(lastExpandedFrame: CGRect(x: 64, y: 110, width: 320, height: 340))
                )
                let win2 = SFFloatingToolWindow(
                    id: SFFloatingWindowID(workspaceId: "demo", kind: .scratchpad),
                    title: "随堂草稿纸",
                    record: SFFloatingWindowRecord(lastExpandedFrame: CGRect(x: 420, y: 140, width: 460, height: 360))
                )
                let padVC = HandwritingScratchpadViewController(workspaceKey: "demo-preview", initialPaperStyle: .polar)
                demo.addChild(padVC)
                padVC.loadViewIfNeeded()
                padVC.setPaperStyle(.polar)
                padVC.view.frame = win2.contentContainer.bounds
                padVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                win2.contentContainer.addSubview(padVC.view)
                padVC.didMove(toParent: demo)

                let bubble = SFFloatingBubbleView(
                    id: SFFloatingWindowID(workspaceId: "demo", kind: .aiTutor),
                    title: "AI 助教",
                    symbol: "sparkles"
                )
                bubble.center = CGPoint(x: 110, y: 560)

                // Dual-side PiP 收纳标签 at distinct vertical heights (20%, 50%, 80%).
                let leftTab = SFFloatingEdgeTabView(
                    id: SFFloatingWindowID(workspaceId: "demo", kind: .geogebra),
                    title: "GeoGebra",
                    symbol: "point.3.connected.trianglepath.dotted",
                    side: .left
                )
                leftTab.frame = CGRect(x: 0, y: 180, width: SFFloatingThresholds.minTouchTarget, height: SFFloatingThresholds.tabHeight)

                let rightTab1 = SFFloatingEdgeTabView(
                    id: SFFloatingWindowID(workspaceId: "demo", kind: .excalidraw),
                    title: "数学元件库",
                    symbol: "square.on.circle",
                    side: .right
                )
                rightTab1.frame = CGRect(x: demo.view.bounds.width - SFFloatingThresholds.minTouchTarget, y: 240, width: SFFloatingThresholds.minTouchTarget, height: SFFloatingThresholds.tabHeight)
                rightTab1.autoresizingMask = [.flexibleLeftMargin]

                let rightTab2 = SFFloatingEdgeTabView(
                    id: SFFloatingWindowID(workspaceId: "demo", kind: .formulaLibrary),
                    title: "公式速查",
                    symbol: "books.vertical",
                    side: .right
                )
                rightTab2.frame = CGRect(x: demo.view.bounds.width - SFFloatingThresholds.minTouchTarget, y: 500, width: SFFloatingThresholds.minTouchTarget, height: SFFloatingThresholds.tabHeight)
                rightTab2.autoresizingMask = [.flexibleLeftMargin]

                [win1, win2, bubble, leftTab, rightTab1, rightTab2].forEach { demo.view.addSubview($0) }
                return demo
            }),
            ("BrushWheel-light", false, {
                let demo = UIViewController()
                demo.modalPresentationStyle = .overFullScreen
                demo.view.backgroundColor = .clear
                let canvasPreview = SFPaperPatternView(frame: demo.view.bounds)
                canvasPreview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                canvasPreview.style = .grid
                canvasPreview.theme = .warmIvory
                canvasPreview.cellStep = 28
                demo.view.addSubview(canvasPreview)
                let bw = BrushQuickWheelView()
                bw.setPinned(true)
                bw.setExpanded(true)
                var b = SFBrushState()
                b.tool = .pen
                b.width = 4.0
                b.colorARGB = 0xFF1D4ED8
                bw.syncBrush(b)
                bw.setActiveQuickActionKinds([.geogebra])
                demo.view.addSubview(bw)
                NSLayoutConstraint.activate([
                    bw.leadingAnchor.constraint(equalTo: demo.view.leadingAnchor),
                    bw.bottomAnchor.constraint(equalTo: demo.view.bottomAnchor)
                ])
                return demo
            }),
            ("BrushBar-light", false, {
                let demo = UIViewController()
                demo.modalPresentationStyle = .overFullScreen
                demo.view.backgroundColor = .clear
                let canvasPreview = SFPaperPatternView(frame: demo.view.bounds)
                canvasPreview.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                canvasPreview.style = .grid
                canvasPreview.theme = .warmIvory
                canvasPreview.cellStep = 28
                demo.view.addSubview(canvasPreview)
                let bar = BrushFloatingBarView(workspaceId: "demo-bar-light")
                var b = SFBrushState()
                b.tool = .pen
                b.width = 3.2
                b.colorARGB = 0xFF007AFF
                bar.syncBrush(b)
                bar.setActiveQuickActionKinds([.calculator])
                demo.view.addSubview(bar)
                bar.fit(in: demo.view.bounds.insetBy(dx: 16, dy: 24))
                return demo
            }),
            ("BrushBar-dark", true, {
                let demo = UIViewController()
                demo.modalPresentationStyle = .overFullScreen
                demo.view.backgroundColor = .clear
                let bar = BrushFloatingBarView(workspaceId: "demo-bar-dark")
                var b = SFBrushState()
                b.tool = .eraser
                b.eraserMode = SFEraserMode.precision.rawValue
                b.width = 20
                bar.syncBrush(b)
                bar.setActiveQuickActionKinds([.geogebra, .aiTutor])
                demo.view.addSubview(bar)
                bar.fit(in: demo.view.bounds.insetBy(dx: 16, dy: 24))
                return demo
            })
        ]
        for (name, dark, makeController) in captures {
            window.overrideUserInterfaceStyle = dark ? .dark : .light
            host.view.backgroundColor = .systemGroupedBackground
            let controller = makeController()
            host.present(controller, animated: false)
            try await Task.sleep(nanoseconds: 650_000_000)
            if name.hasPrefix("GeoGebra-") {
                let controls = descendants(controller.view)
                let insert = try XCTUnwrap(controls.first { $0.accessibilityIdentifier == "geo.insert" } as? UIButton)
                let modes = try XCTUnwrap(controls.first { $0.accessibilityIdentifier == "geo.mode" } as? UIButton)
                XCTAssertFalse(modes.isHidden)
                XCTAssertEqual(modes.menu?.children.count, 7)
                XCTAssertGreaterThanOrEqual(insert.bounds.width, dark ? 36 : 44)
                for _ in 0..<150 {
                    if insert.isEnabled { break }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                XCTAssertTrue(insert.isEnabled, "GeoGebra did not signal offline readiness")
                try await Task.sleep(nanoseconds: 700_000_000)
            }
            for _ in 0..<20 where controller.view.window !== window {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTAssertTrue(controller.view.window === window)
            let marker = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).ready")
            try Data().write(to: marker)
            let capture = marker.appendingPathExtension("capturing")
            for attempt in 0..<450 {
                let capturing = FileManager.default.fileExists(atPath: capture.path)
                if !capturing && (attempt >= 40 || !FileManager.default.fileExists(atPath: marker.path)) { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            try? FileManager.default.removeItem(at: marker)
            host.dismiss(animated: false)
        }
        #endif
    }

    func testV12PagePillMinimalStatesMenuAndHitRouting() throws {
        // 1. Scale formatting edge cases (raw scale, no rounded-percent collapse)
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 1.0)?.isActualSize, true)
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 1.000005)?.isActualSize, true)
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 0.996)?.isActualSize, false)
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 0.996)?.displayText, "99.6%")
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 1.004)?.isActualSize, false)
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 1.004)?.displayText, "100.4%")
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 0.9999)?.isActualSize, false)
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 0.9999)?.displayText, "<100%")
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 1.0001)?.displayText, ">100%")
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 0.5)?.displayText, "50%")
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 1.25)?.displayText, "125%")
        XCTAssertEqual(WorkspacePagePill.formatZoom(scale: 8.0)?.displayText, "800%")
        XCTAssertNil(WorkspacePagePill.formatZoom(scale: 0))
        XCTAssertNil(WorkspacePagePill.formatZoom(scale: -1))
        XCTAssertNil(WorkspacePagePill.formatZoom(scale: .nan))
        XCTAssertNil(WorkspacePagePill.formatZoom(scale: .infinity))

        // 2. Layout, bottom-right anchor, dual states, multi-digit growth & single glass layer
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let pill = WorkspacePagePill()
        container.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            pill.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12)
        ])

        pill.updatePage(index: 0, count: 1)
        pill.updateZoomScale(1.0, animated: false)
        container.layoutIfNeeded()
        XCTAssertFalse(pill.isZoomControlVisible)
        XCTAssertEqual(pill.pageDisplayText, "1/1")
        XCTAssertEqual(pill.bounds.height, 50, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(pill.bounds.width, 50)
        XCTAssertLessThanOrEqual(pill.bounds.width, 60)
        XCTAssertEqual(pill.frame.maxX, container.bounds.maxX - 12, accuracy: 0.5)
        XCTAssertEqual(pill.frame.maxY, container.bounds.maxY - 12, accuracy: 0.5)
        XCTAssertEqual(descendants(pill).compactMap { $0 as? UIVisualEffectView }.filter { $0.accessibilityIdentifier == "pagePill.material" }.count, 1)
        XCTAssertTrue(pill.pageButtonForTesting.showsMenuAsPrimaryAction)

        let rightEdge = pill.frame.maxX
        let bottomEdge = pill.frame.maxY

        // 1/1 · 50%
        pill.updateZoomScale(0.5, animated: false)
        container.layoutIfNeeded()
        XCTAssertTrue(pill.isZoomControlVisible)
        XCTAssertEqual(pill.bounds.height, 50, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(pill.bounds.width, 100)
        XCTAssertLessThanOrEqual(pill.bounds.width, 112)
        XCTAssertEqual(pill.frame.maxX, rightEdge, accuracy: 0.5)
        XCTAssertEqual(pill.frame.maxY, bottomEdge, accuracy: 0.5)

        // Hit routing in expanded state (midpoint belongs to page button)
        let regions = pill.hitRegions()
        XCTAssertEqual(regions.expanded.height, 62, accuracy: 0.5)
        let zoomRect = try XCTUnwrap(regions.zoom)
        XCTAssertTrue(pill.hitTest(CGPoint(x: regions.page.minX + 2, y: regions.page.minY + 2), with: nil) === pill.pageButtonForTesting)
        XCTAssertTrue(pill.hitTest(CGPoint(x: regions.page.maxX, y: pill.bounds.midY), with: nil) === pill.pageButtonForTesting)
        XCTAssertTrue(pill.hitTest(CGPoint(x: zoomRect.maxX - 2, y: zoomRect.maxY - 2), with: nil) === pill.zoomButtonForTesting)
        XCTAssertNil(pill.hitTest(CGPoint(x: regions.expanded.minX - 2, y: pill.bounds.midY), with: nil))
        XCTAssertNil(pill.hitTest(CGPoint(x: regions.expanded.maxX + 2, y: pill.bounds.midY), with: nil))

        // Multi-digit growth without clipping
        pill.updatePage(index: 11, count: 128)
        pill.updateZoomScale(1.25, animated: false)
        container.layoutIfNeeded()
        let medWidth = pill.bounds.width
        XCTAssertGreaterThan(medWidth, 88)
        XCTAssertEqual(pill.frame.maxX, rightEdge, accuracy: 0.5)

        pill.updatePage(index: 998, count: 1000)
        pill.updateZoomScale(8.0, animated: false)
        container.layoutIfNeeded()
        XCTAssertGreaterThan(pill.bounds.width, medWidth)
        XCTAssertEqual(pill.frame.maxX, rightEdge, accuracy: 0.5)

        // 3. Menu contents and boundary disabled states
        pill.updatePage(index: 0, count: 1)
        let singleMenu = try XCTUnwrap(pill.pageMenuForTesting).children.compactMap { $0 as? UIAction }
        XCTAssertEqual(singleMenu.map(\.title), ["上一页", "下一页", "跳转指定页…", "新建页", "页面管理…"])
        XCTAssertTrue(singleMenu[0].attributes.contains(.disabled))
        XCTAssertTrue(singleMenu[1].attributes.contains(.disabled))
        XCTAssertFalse(singleMenu[3].attributes.contains(.disabled))
        XCTAssertFalse(singleMenu[4].attributes.contains(.disabled))

        pill.updatePage(index: 5, count: 12)
        let midMenu = try XCTUnwrap(pill.pageMenuForTesting).children.compactMap { $0 as? UIAction }
        XCTAssertFalse(midMenu[0].attributes.contains(.disabled))
        XCTAssertFalse(midMenu[1].attributes.contains(.disabled))

        pill.updatePage(index: 11, count: 12)
        let lastMenu = try XCTUnwrap(pill.pageMenuForTesting).children.compactMap { $0 as? UIAction }
        XCTAssertFalse(lastMenu[0].attributes.contains(.disabled))
        XCTAssertTrue(lastMenu[1].attributes.contains(.disabled))

        // Collapsed hit test gives entire pill to page button
        pill.updateZoomScale(1.0, animated: false)
        container.layoutIfNeeded()
        XCTAssertFalse(pill.isZoomControlVisible)
        XCTAssertNil(pill.hitRegions().zoom)
        XCTAssertTrue(pill.hitTest(CGPoint(x: pill.bounds.maxX - 4, y: pill.bounds.midY), with: nil) === pill.pageButtonForTesting)

        // 4. Real 100% reset preserves screen-center world anchor and stops inertia
        let physics = ViewportPhysicsController()
        let anchor = CGPoint(x: 512, y: 384)
        for initialScale: CGFloat in [0.35, 0.5, 0.996, 1.25, 8.0] {
            physics.offset = CGPoint(x: 120, y: 80)
            physics.scale = initialScale
            physics.beginInertia(velocityPerSec: CGPoint(x: 500, y: -300))
            let before = physics.screenToWorld(anchor)
            let changed = physics.setScale(1.0, anchorScreen: anchor)
            XCTAssertTrue(changed)
            XCTAssertEqual(physics.scale, 1.0, accuracy: 0.00001)
            let after = physics.screenToWorld(anchor)
            XCTAssertEqual(after.x, before.x, accuracy: 0.001)
            XCTAssertEqual(after.y, before.y, accuracy: 0.001)
            XCTAssertFalse(physics.step(dt: 1.0 / 60.0))
        }
    }

    func testV10WheelGlassScaleAndBarDocking() throws {
        // 1. True-circle `.capsule` GlassShape, 2r × 2r wheel glass, clear glass effect, and discContent inside contentView
        let leftWheel = BrushQuickWheelView(frame: CGRect(x: 0, y: 0, width: 224, height: 224))
        leftWheel.setExpanded(true)
        leftWheel.layoutIfNeeded()
        let leftGlass = try XCTUnwrap(descendants(leftWheel).first { $0.accessibilityIdentifier == "brush.material" } as? UIVisualEffectView)
        XCTAssertTrue(leftGlass.isUserInteractionEnabled)
        XCTAssertEqual(leftGlass.frame, CGRect(x: -224, y: 0, width: 448, height: 448))
        XCTAssertEqual(leftGlass.bounds.size, CGSize(width: 448, height: 448))
        XCTAssertEqual(leftWheel.glassShapeForTesting, .capsule)
        let leftContent = try XCTUnwrap(leftGlass.contentView.subviews.first)
        XCTAssertEqual(leftContent.frame, CGRect(x: 224, y: 0, width: 224, height: 224))
        XCTAssertNil(leftWheel.hitTest(CGPoint(x: -10, y: 100), with: nil))
        XCTAssertNil(leftWheel.hitTest(CGPoint(x: 220, y: 4), with: nil))

        let rightWheel = QuickActionWheelView(frame: CGRect(x: 0, y: 0, width: 196, height: 392))
        rightWheel.setExpanded(true)
        rightWheel.layoutIfNeeded()
        let rightGlass = try XCTUnwrap(descendants(rightWheel).first { $0.accessibilityIdentifier == "quick.material" } as? UIVisualEffectView)
        XCTAssertTrue(rightGlass.isUserInteractionEnabled)
        XCTAssertEqual(rightGlass.frame, CGRect(x: 0, y: 0, width: 392, height: 392))
        XCTAssertEqual(rightGlass.bounds.size, CGSize(width: 392, height: 392))
        XCTAssertEqual(rightWheel.glassShapeForTesting, .capsule)
        let rightContent = try XCTUnwrap(rightGlass.contentView.subviews.first)
        XCTAssertEqual(rightContent.frame, CGRect(x: 0, y: 0, width: 196, height: 392))
        XCTAssertNil(rightWheel.hitTest(CGPoint(x: 250, y: 196), with: nil))
        XCTAssertNil(rightWheel.hitTest(CGPoint(x: 2, y: 2), with: nil))
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            let leftEffect = try XCTUnwrap(leftGlass.effect as? UIGlassEffect)
            let rightEffect = try XCTUnwrap(rightGlass.effect as? UIGlassEffect)
            XCTAssertFalse(leftEffect.isInteractive)
            XCTAssertFalse(rightEffect.isInteractive)
        }
        #endif

        // 2. Independent wheel scaling baselines (80% / 100% / 130%) & true vector layout (identity transform + pixel-snapped frames)
        XCTAssertEqual(leftContent.transform, .identity)
        XCTAssertEqual(rightContent.transform, .identity)
        leftWheel.updateScale(preferredPercent: 80, maxAvailableSize: CGSize(width: 800, height: 800))
        leftWheel.layoutIfNeeded()
        XCTAssertEqual(leftWheel.effectiveRadius, 179.2, accuracy: 0.1)
        XCTAssertEqual(leftGlass.frame.origin.x, -179.2, accuracy: 0.2)
        XCTAssertEqual(leftGlass.frame.width, 358.4, accuracy: 0.4)
        XCTAssertEqual(leftContent.transform, .identity)
        XCTAssertEqual(leftContent.frame.origin.x, 179.2, accuracy: 0.2)
        XCTAssertEqual(leftContent.frame.width, 179.2, accuracy: 0.2)
        leftWheel.updateScale(preferredPercent: 130, maxAvailableSize: CGSize(width: 800, height: 800))
        leftWheel.layoutIfNeeded()
        XCTAssertEqual(leftWheel.effectiveRadius, 291.2, accuracy: 0.1)
        XCTAssertEqual(leftGlass.frame.origin.x, -291.2, accuracy: 0.2)
        XCTAssertEqual(leftGlass.frame.width, 582.4, accuracy: 0.4)
        XCTAssertEqual(leftContent.transform, .identity)
        XCTAssertEqual(leftContent.frame.origin.x, 291.2, accuracy: 0.2)
        XCTAssertEqual(leftContent.frame.width, 291.2, accuracy: 0.2)
        let leftPx = max(1, leftWheel.traitCollection.displayScale > 0 ? leftWheel.traitCollection.displayScale : 2)
        let leftPinBtn = try XCTUnwrap(descendants(leftWheel).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "固定画笔圆盘" })
        XCTAssertEqual(leftPinBtn.frame.origin.x * leftPx, (leftPinBtn.frame.origin.x * leftPx).rounded(), accuracy: 0.01)
        XCTAssertEqual(leftPinBtn.frame.origin.y * leftPx, (leftPinBtn.frame.origin.y * leftPx).rounded(), accuracy: 0.01)
        let leftPinPt = leftPinBtn.convert(CGPoint(x: leftPinBtn.bounds.midX, y: leftPinBtn.bounds.midY), to: leftWheel)
        XCTAssertTrue(leftWheel.hitTest(leftPinPt, with: nil) === leftPinBtn)

        rightWheel.updateScale(preferredPercent: 80, maxAvailableSize: CGSize(width: 800, height: 800))
        rightWheel.layoutIfNeeded()
        XCTAssertEqual(rightWheel.effectiveRadius, 156.8, accuracy: 0.1)
        XCTAssertEqual(rightGlass.frame.width, 313.6, accuracy: 0.4)
        XCTAssertEqual(rightContent.transform, .identity)
        XCTAssertEqual(rightContent.frame.width, 156.8, accuracy: 0.2)
        rightWheel.updateScale(preferredPercent: 130, maxAvailableSize: CGSize(width: 800, height: 800))
        rightWheel.layoutIfNeeded()
        XCTAssertEqual(rightWheel.effectiveRadius, 254.8, accuracy: 0.1)
        XCTAssertEqual(rightGlass.frame.width, 509.6, accuracy: 0.4)
        XCTAssertEqual(rightContent.transform, .identity)
        XCTAssertEqual(rightContent.frame.width, 254.8, accuracy: 0.2)
        XCTAssertEqual(rightContent.frame.height, 509.6, accuracy: 0.4)
        // Pin/settings live inside vector-scaled discContent, pixel-aligned, and stay hit-testable at 130%
        let rightPx = max(1, rightWheel.traitCollection.displayScale > 0 ? rightWheel.traitCollection.displayScale : 2)
        let rightButtons = descendants(rightWheel).compactMap { $0 as? UIButton }
        let pinBtn = try XCTUnwrap(rightButtons.first { $0.accessibilityLabel == "固定快捷转盘" })
        XCTAssertEqual(pinBtn.frame.origin.x * rightPx, (pinBtn.frame.origin.x * rightPx).rounded(), accuracy: 0.01)
        XCTAssertEqual(pinBtn.frame.origin.y * rightPx, (pinBtn.frame.origin.y * rightPx).rounded(), accuracy: 0.01)
        let pinPt = pinBtn.convert(CGPoint(x: pinBtn.bounds.midX, y: pinBtn.bounds.midY), to: rightWheel)
        XCTAssertTrue(rightWheel.hitTest(pinPt, with: nil) === pinBtn)

        // Offsets are measured from the capsule's permitted outer edge, independently per axis.
        let safe = CGRect(x: 0, y: 0, width: 1024, height: 768)
        func snap(_ x: CGFloat, _ y: CGFloat, enabled: Bool = true) -> SFBrushBarSnapResult {
            SFBrushBarGeometry.magneticSnapCenter(CGPoint(x: x, y: y), barSize: CGSize(width: 100, height: 52),
                                                 within: safe, edgeSnapEnabled: enabled)
        }
        XCTAssertEqual(snap(106, 82).snappedEdges, [.left, .top])
        XCTAssertEqual(snap(106, 82).center, CGPoint(x: 62, y: 38))
        XCTAssertEqual(snap(918, 686).snappedEdges, [.right, .bottom])
        XCTAssertEqual(snap(918, 686).center, CGPoint(x: 962, y: 730))
        XCTAssertTrue(snap(107, 83).snappedEdges.isEmpty)
        XCTAssertTrue(snap(917, 685).snappedEdges.isEmpty)
        XCTAssertEqual(snap(540, 82).center.x, 512)
        XCTAssertEqual(snap(541, 82).center.x, 541)
        XCTAssertEqual(snap(72, 48, enabled: false).center, CGPoint(x: 72, y: 48))
        XCTAssertTrue(snap(72, 48, enabled: false).snappedEdges.isEmpty)

        // 4. Capsule border detection along both H & V spines + segment step mapping
        XCTAssertTrue(SFBrushBarGeometry.isPointOnCapsuleBorder(CGPoint(x: 374, y: 2), size: CGSize(width: 748, height: 52)))
        XCTAssertFalse(SFBrushBarGeometry.isPointOnCapsuleBorder(CGPoint(x: 374, y: 26), size: CGSize(width: 748, height: 52)))
        XCTAssertTrue(SFBrushBarGeometry.isPointOnCapsuleBorder(CGPoint(x: 2, y: 358), size: CGSize(width: 52, height: 716)))
        XCTAssertFalse(SFBrushBarGeometry.isPointOnCapsuleBorder(CGPoint(x: 26, y: 358), size: CGSize(width: 52, height: 716)))
        XCTAssertEqual(SFBrushBarGeometry.stepIndex(forPoint: CGPoint(x: 14, y: 20), size: CGSize(width: 140, height: 52), vertical: false), 0)
        XCTAssertEqual(SFBrushBarGeometry.stepIndex(forPoint: CGPoint(x: 130, y: 20), size: CGSize(width: 140, height: 52), vertical: false), 4)
        XCTAssertEqual(SFBrushBarGeometry.stepIndex(forPoint: CGPoint(x: 26, y: 14), size: CGSize(width: 52, height: 140), vertical: true), 0)
        XCTAssertEqual(SFBrushBarGeometry.stepIndex(forPoint: CGPoint(x: 26, y: 130), size: CGSize(width: 52, height: 140), vertical: true), 4)
        XCTAssertNil(SFBrushBarGeometry.stepIndex(forPoint: .zero, size: .zero, vertical: true))
        XCTAssertEqual(SFBrushBarGeometry.naturalSize(vertical: false, isEraser: false, showQuick: true, showPinSettings: true), CGSize(width: 748, height: 52))
        XCTAssertEqual(SFBrushBarGeometry.naturalSize(vertical: true, isEraser: false, showQuick: true, showPinSettings: true), CGSize(width: 52, height: 716))
        XCTAssertEqual(SFBrushBarGeometry.naturalSize(vertical: true, isEraser: true, showQuick: true, showPinSettings: true).height, 606)
    }

    func testV14InsertHubAndA4Swipe() throws {
        // 1. Catalog completeness (16 unique stable IDs; Slidev moved to Math Toolbox)
        XCTAssertEqual(SFInsertCatalog.entries.count, 16)
        XCTAssertEqual(Set(SFInsertCatalog.entries.map(\.id)).count, 16)
        XCTAssertNil(SFInsertCatalog.entry(for: "slidev"))
        let def = SFInsertHubLayoutState.defaultState()
        XCTAssertEqual(def.hot.count, 4)
        XCTAssertEqual(def.math.count, 9)
        XCTAssertEqual(def.media.count, 3)

        // 2. V14 §19.4.6 Example 1: swap GeoGebra into Clipboard
        let afterEx1 = def.swappingAcrossHot(hotID: "paste", otherID: "geogebra")
        XCTAssertEqual(afterEx1.hot, ["tape", "geogebra", "image", "text"])
        XCTAssertEqual(afterEx1.math[1], "paste")
        XCTAssertEqual(afterEx1.math.count, 9)
        XCTAssertEqual(afterEx1.media.count, 3)

        // 3. V14 §19.4.6 Example 2: swap RefPDF into GeoGebra -> 4 + 10 + 2 = 16
        let afterEx2 = afterEx1.swappingAcrossHot(hotID: "geogebra", otherID: "refPDF")
        XCTAssertEqual(afterEx2.hot, ["tape", "refPDF", "image", "text"])
        XCTAssertEqual(afterEx2.math.count, 10)
        XCTAssertEqual(afterEx2.media.count, 2)
        XCTAssertTrue(afterEx2.math.contains("geogebra"))
        XCTAssertFalse(afterEx2.media.contains("refPDF"))
        XCTAssertEqual(afterEx2.math.firstIndex(of: "geogebra"), (afterEx2.math.firstIndex(of: "formula") ?? -2) + 1)

        // 4. Within-section move & corruption repair
        let moved = def.movingWithinSection("text", section: .hot, toIndex: 0)
        XCTAssertEqual(moved.hot, ["text", "tape", "paste", "image"])
        let corrupt = SFInsertHubLayoutState(version: 1, revision: 0, hot: ["bad", "tape", "tape"], math: [], media: [], returnGroups: [:], returnAnchors: [:], returnIndices: [:])
        let repaired = SFInsertHubLayoutState.sanitize(corrupt)
        XCTAssertEqual(repaired.hot.count, 4)
        XCTAssertEqual(Set(repaired.hot + repaired.math + repaired.media).count, 16)

        // 5. Store atomic revision check
        let suiteName = "test.v14.insertHub.\(UUID().uuidString)"
        let testDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { testDefaults.removePersistentDomain(forName: suiteName) }
        XCTAssertTrue(SFInsertHubLayoutStore.save(afterEx1, expectedRevision: 0, defaults: testDefaults))
        XCTAssertFalse(SFInsertHubLayoutStore.save(afterEx2, expectedRevision: 0, defaults: testDefaults))
        XCTAssertEqual(SFInsertHubLayoutStore.load(defaults: testDefaults).hot, afterEx1.hot)

        // 6. A4 page-edge swipe decisions
        XCTAssertEqual(A4SwipeDecision.evaluate(translation: CGPoint(x: -50, y: 0), velocity: CGPoint(x: -900, y: 0), duration: 0.2, viewportWidth: 1024, leftPageEdgeVisibleAtStart: true, rightPageEdgeVisibleAtStart: true, canGoPrev: true, canGoNext: true), 1)
        XCTAssertEqual(A4SwipeDecision.evaluate(translation: CGPoint(x: 180, y: 10), velocity: CGPoint(x: 300, y: 0), duration: 0.4, viewportWidth: 1024, leftPageEdgeVisibleAtStart: true, rightPageEdgeVisibleAtStart: true, canGoPrev: true, canGoNext: true), -1)
        // Edge hidden when zoomed in -> must NOT flip
        XCTAssertEqual(A4SwipeDecision.evaluate(translation: CGPoint(x: -200, y: 0), velocity: CGPoint(x: -1000, y: 0), duration: 0.2, viewportWidth: 1024, leftPageEdgeVisibleAtStart: false, rightPageEdgeVisibleAtStart: false, canGoPrev: true, canGoNext: true), 0)
        // Vertical / diagonal / reversal / disabled -> must NOT flip
        XCTAssertEqual(A4SwipeDecision.evaluate(translation: CGPoint(x: -80, y: 80), velocity: CGPoint(x: -1000, y: 0), duration: 0.2, viewportWidth: 1024, leftPageEdgeVisibleAtStart: true, rightPageEdgeVisibleAtStart: true, canGoPrev: true, canGoNext: true), 0)
        XCTAssertEqual(A4SwipeDecision.evaluate(translation: CGPoint(x: -100, y: 0), velocity: CGPoint(x: 200, y: 0), duration: 0.2, viewportWidth: 1024, leftPageEdgeVisibleAtStart: true, rightPageEdgeVisibleAtStart: true, canGoPrev: true, canGoNext: true), 0)
        XCTAssertEqual(A4SwipeDecision.evaluate(translation: CGPoint(x: -200, y: 0), velocity: CGPoint(x: -1000, y: 0), duration: 0.2, viewportWidth: 1024, leftPageEdgeVisibleAtStart: true, rightPageEdgeVisibleAtStart: true, canGoPrev: false, canGoNext: false), 0)

        // 7. SideDockedPanelHostView unified minimal header (no Pin, no divider, V16 §I)
        let hostVC = UIViewController()
        let panel = SideDockedPanelHostView()
        panel.show(InsertHubViewController(), title: "插入画布", in: hostVC, style: .insertOnly)
        XCTAssertNil(descendants(panel).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "固定侧边面板" })
        XCTAssertFalse(panel.isPinned)
        panel.hide()
        XCTAssertTrue(panel.isHidden)
    }

    func testBrowserProjectionCanBeSelectedBeforeOpeningBrowser() {
        let workspace = WorkspaceViewController()
        workspace.selectProjection(.source(.browserFullscreen))
        XCTAssertEqual(workspace.presentationContentSource, .browserFullscreen)
        XCTAssertNil(workspace.projectedBrowser)
        XCTAssertEqual(workspace.projectedWebContentRevision, 0)
    }

    func testV15MoreHubToolboxReferenceShelfAndProjection() throws {
        // 1. Math Toolbox on WorkspaceTopRightPill uses custom glass hub (NO native UIMenu, V16 §I)
        let topRight = WorkspaceTopRightPill()
        XCTAssertEqual(topRight.toolsButtonForTesting.accessibilityLabel, "数学工具箱")
        XCTAssertNil(topRight.toolsMenuForTesting)
        XCTAssertFalse(topRight.toolsButtonForTesting.showsMenuAsPrimaryAction)
        var toolsTapped = false
        topRight.onOpenTools = { toolsTapped = true }
        topRight.toolsButtonForTesting.sendActions(for: .touchUpInside)
        XCTAssertTrue(toolsTapped)

        // Verify MathToolboxHubViewController layout, actions, height (+56pt for Slidev row), and compact row
        let toolbox = MathToolboxHubViewController()
        toolbox.isEmbedded = true
        toolbox.isCompact = false
        toolbox.geoActive = true
        toolbox.slidevActive = true
        toolbox.loadViewIfNeeded()
        XCTAssertEqual(toolbox.preferredContentSize.height, 378)
        let tbButtons = descendants(toolbox.view).compactMap { ($0 as? UIButton)?.accessibilityLabel }
        XCTAssertTrue(tbButtons.contains("手写转公式"))
        XCTAssertTrue(tbButtons.contains("手写转文字"))
        XCTAssertTrue(tbButtons.contains("AI 数学助教"))
        XCTAssertTrue(tbButtons.contains("GeoGebra"))
        XCTAssertTrue(tbButtons.contains("随堂草稿纸"))
        XCTAssertTrue(tbButtons.contains("科学计算器"))
        XCTAssertTrue(tbButtons.contains("贴纸与元件"))
        XCTAssertTrue(tbButtons.contains("Slidev 演示"))
        XCTAssertTrue(tbButtons.contains("Python 演算"))
        XCTAssertEqual(toolbox.preferredContentSize.width, 360)
        XCTAssertFalse(tbButtons.contains("资料预览"))
        let tbCompact = MathToolboxHubViewController()
        tbCompact.isEmbedded = true
        tbCompact.isCompact = true
        tbCompact.loadViewIfNeeded()
        XCTAssertEqual(tbCompact.preferredContentSize.height, 434)
        let tbCompactButtons = descendants(tbCompact.view).compactMap { ($0 as? UIButton)?.accessibilityLabel }
        XCTAssertTrue(tbCompactButtons.contains("贴纸与元件"))
        XCTAssertTrue(tbCompactButtons.contains("资料预览"))
        XCTAssertTrue(tbCompactButtons.contains("添加书签"))
        XCTAssertTrue(tbCompactButtons.contains("Slidev 演示"))
        XCTAssertTrue(tbCompactButtons.contains("Python 演算"))
        XCTAssertEqual(tbCompact.preferredContentSize.width, 360)

        // V16 dark mode token & paper auto-adaptation checks
        let lightResolved = SFPaperTheme.warmIvory.resolvedColors(darkMode: true, followSystemDark: true)
        XCTAssertEqual(lightResolved.desk, 0xFF16181C)
        XCTAssertEqual(lightResolved.page, 0xFF1E2126)
        XCTAssertEqual(lightResolved.rule, 0x17FFFFFF)
        XCTAssertTrue(lightResolved.isDark)
        let lightOff = SFPaperTheme.warmIvory.resolvedColors(darkMode: true, followSystemDark: false)
        XCTAssertEqual(lightOff.page, SFPaperTheme.warmIvory.pageARGB)
        XCTAssertFalse(lightOff.isDark)
        let boardDark = SFPaperTheme.blackboardGreen.resolvedColors(darkMode: true, followSystemDark: true)
        XCTAssertEqual(boardDark.desk, 0xFF16181C)
        XCTAssertEqual(boardDark.page, SFPaperTheme.blackboardGreen.pageARGB)
        XCTAssertTrue(boardDark.isDark)

        // V16 CompareDividerView uses transparent background
        let divider = CompareDividerView(frame: CGRect(x: 0, y: 0, width: 24, height: 400))
        divider.layoutIfNeeded()
        XCTAssertEqual(divider.backgroundColor, .clear)

        // V16 lassoBar: 3 groups, 9 icon-only buttons, zero text titles, zero horizontal scroll view
        let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        overlay.lassoScreenRect = CGRect(x: 300, y: 300, width: 180, height: 120)
        overlay.layoutIfNeeded()
        XCTAssertTrue(descendants(overlay).compactMap { $0 as? UIScrollView }.isEmpty)
        let lassoBar = try XCTUnwrap(overlay.subviews.first { $0.accessibilityIdentifier == "overlay.lassoBar" })
        let lassoButtons = descendants(lassoBar).compactMap { $0 as? UIButton }.filter {
            let lbl = $0.accessibilityLabel ?? ""
            return ["AI 解答", "转公式", "转文字", "加胶带遮盖", "拷贝选区", "创建副本", "更多选区调整", "删除", "取消选择"].contains(lbl)
        }
        XCTAssertEqual(lassoButtons.count, 9)
        for btn in lassoButtons {
            XCTAssertTrue((btn.title(for: .normal) ?? "").isEmpty)
            XCTAssertTrue((btn.configuration?.title ?? "").isEmpty)
        }

        // Module B: Global disable glass refraction toggle
        let prevRefraction = SFDesignTokens.isGlassRefractionDisabled
        defer { SFDesignTokens.isGlassRefractionDisabled = prevRefraction }
        SFDesignTokens.isGlassRefractionDisabled = false
        let matView = SFGlassMaterialView(shape: .rounded(16))
        let panelView = SFGlassPanelView()
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            XCTAssertTrue(matView.effect is UIGlassEffect)
            XCTAssertTrue(panelView.effect is UIGlassEffect)
            SFDesignTokens.isGlassRefractionDisabled = true
            XCTAssertTrue(matView.effect is UIBlurEffect)
            XCTAssertTrue(panelView.effect is UIBlurEffect)
            XCTAssertGreaterThan(panelView.layer.borderWidth, 0)
            SFDesignTokens.isGlassRefractionDisabled = false
            XCTAssertTrue(matView.effect is UIGlassEffect)
            XCTAssertTrue(panelView.effect is UIGlassEffect)
            XCTAssertEqual(panelView.layer.borderWidth, 0)
        }
        #endif

        // Module C: Right wheel unpinned auto-collapse vs pinned stay-open
        let testWheel = QuickActionWheelView(frame: CGRect(x: 0, y: 0, width: 196, height: 392))
        var collapseCount = 0
        testWheel.onCollapseRequested = { collapseCount += 1 }
        testWheel.setPinned(false)
        testWheel.setExpanded(true, animated: false)
        testWheel.collapseIfUnpinned(animated: false)
        XCTAssertFalse(testWheel.isExpanded)
        XCTAssertEqual(collapseCount, 1)
        testWheel.setPinned(true)
        testWheel.setExpanded(true, animated: false)
        testWheel.collapseIfUnpinned(animated: false)
        XCTAssertTrue(testWheel.isExpanded)
        XCTAssertEqual(collapseCount, 1)
        testWheel.setPinned(false)

        // Module D: applyIconInteraction idempotency (no duplicate UIToolTipInteraction)
        let tipBtn = UIButton(type: .system)
        SFDesignTokens.applyIconInteraction(to: tipBtn, tooltip: "放大")
        SFDesignTokens.applyIconInteraction(to: tipBtn, tooltip: "放大")
        XCTAssertEqual(tipBtn.accessibilityLabel, "放大")
        if #available(iOS 17.0, *) {
            let tipCount = tipBtn.interactions.filter { $0 is UIToolTipInteraction }.count
            XCTAssertEqual(tipCount, 1)
        }

        // 2. MoreHubViewController minimal grid, conditional tape bar, export & projection menus
        let moreNoTape = MoreHubViewController()
        moreNoTape.tapeCount = 0
        moreNoTape.loadViewIfNeeded()
        XCTAssertEqual(moreNoTape.preferredContentSize.height, 366)
        let exportActions = try XCTUnwrap(moreNoTape.exportMenuForTesting).children.compactMap { ($0 as? UIAction)?.title }
        XCTAssertEqual(exportActions, ["导出当前页 PDF", "导出整本 PDF", "导出当前页 PNG"])
        let projSections = try XCTUnwrap(moreNoTape.projectionMenuForTesting).children.compactMap { $0 as? UIMenu }
        XCTAssertEqual(projSections.map(\.title), ["投影内容", "画面状态", "投影比例"])
        XCTAssertEqual(projSections[0].children.map(\.title), PresentationContentSource.allCases.map(\.rawValue))
        XCTAssertEqual(projSections[0].children.suffix(2).map(\.title), ["仅投内置浏览器", "练习倒计时"])
        XCTAssertEqual(projSections[1].children.map(\.title), ["实时同步", "冻结画面", "黑屏"])
        XCTAssertEqual(projSections[2].children.map(\.title), ["完整适配", "铺满裁切"])
        // Verify migrated duplicate entries are gone
        let buttonTitles = descendants(moreNoTape.view).compactMap { ($0 as? UIButton)?.accessibilityLabel }
        XCTAssertFalse(buttonTitles.contains("WebDAV 同步"))
        XCTAssertFalse(buttonTitles.contains("仅 Apple Pencil 书写"))

        let moreWithTape = MoreHubViewController()
        moreWithTape.tapeCount = 3
        moreWithTape.loadViewIfNeeded()
        XCTAssertEqual(moreWithTape.preferredContentSize.height, 418)

        // 3. ReferenceShelfViewController multi-section transitions & auto-collapse when cards empty
        let shelf = ReferenceShelfViewController()
        shelf.isEmbedded = true
        shelf.pageCount = 5
        shelf.currentPageIndex = 2
        shelf.currentCards = [
            .text(SFTextCard(worldRect: CGRect(x: 20, y: 20, width: 200, height: 60), text: "例题")),
            .tape(SFTapeMask(worldRect: CGRect(x: 40, y: 120, width: 200, height: 50))),
            .formula(SFFormulaItem(worldRect: CGRect(x: 60, y: 200, width: 180, height: 60), latex: "x^2+1"))
        ]
        shelf.loadViewIfNeeded()
        shelf.view.frame = CGRect(x: 0, y: 0, width: 360, height: 570)
        shelf.view.layoutIfNeeded()
        XCTAssertEqual(shelf.viewState, .overview)
        // imports, pages, formulaCards, geoCards (empty placeholder), otherCards (2 items)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfSections, 5)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfItems(inSection: 0), 3)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfItems(inSection: 1), 5)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfItems(inSection: 2), 1)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfItems(inSection: 3), 1)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfItems(inSection: 4), 2)

        shelf.setViewState(.allPages, animated: false)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfSections, 1)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfItems(inSection: 0), 5)

        shelf.setViewState(.allFormulaCards, animated: false)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfSections, 1)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfItems(inSection: 0), 1)

        shelf.setViewState(.allOtherCards, animated: false)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfSections, 1)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfItems(inSection: 0), 2)

        // Deleting all cards returns cleanly to overview (otherCards section omitted when empty)
        shelf.updateContent(pageCount: 5, currentPageIndex: 2, bookmarkedPages: [], cards: [])
        XCTAssertEqual(shelf.viewState, .overview)
        XCTAssertEqual(shelf.collectionViewForTesting.numberOfSections, 4)

        // 4. PageThumbnailService caching & targeted revision invalidation
        let thumbs = PageThumbnailService()
        XCTAssertEqual(thumbs.revision(for: "nb1", pageId: "p1"), 0)
        let input = PageThumbnailService.SnapshotInput(
            notebookId: "nb1",
            pageId: "p1",
            pageIndex: 0,
            revision: 0,
            paperStyle: .grid,
            paperTheme: .warmIvory,
            paperOpacity: 100,
            cards: [.tape(SFTapeMask(worldRect: CGRect(x: 100, y: 100, width: 220, height: 56)))],
            hasPDF: false,
            targetSize: CGSize(width: 90, height: 127),
            displayScale: 2
        )
        let done = expectation(description: "thumbnail rendered")
        thumbs.requestThumbnail(input: input, pdfProvider: nil) { key, image in
            XCTAssertNotNil(image)
            XCTAssertEqual(key.notebookId, "nb1")
            XCTAssertEqual(key.pageId, "p1")
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        thumbs.invalidate(notebookId: "nb1", pageId: "p1")
        XCTAssertEqual(thumbs.revision(for: "nb1", pageId: "p1"), 1)

        // 5. SideDockedPanelHostView unified minimal header with trailing action (no Pin, V16 §I)
        let hostVC = UIViewController()
        let panel = SideDockedPanelHostView()
        var settingsTapped = false
        panel.show(MoreHubViewController(), title: "更多", in: hostVC, style: .minimal, trailingAction: .init(symbol: "gearshape.fill", accessibilityLabel: "应用设置") {
            settingsTapped = true
        })
        XCTAssertNil(descendants(panel).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "固定侧边面板" })
        XCTAssertFalse(panel.isPinned)
        let gearBtn = try XCTUnwrap(descendants(panel).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "应用设置" })
        gearBtn.sendActions(for: .touchUpInside)
        XCTAssertTrue(settingsTapped)
        panel.hide()
        XCTAssertTrue(panel.isHidden)
    }

    func testDialogDispatchesOnlySelectedAction() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        for confirm in [false, true] {
            let dialog = SFGlassDialog(title: "新建笔记", message: nil, preferredStyle: .alert)
            dialog.addTextField { $0.text = "数学讲义" }
            var events: [String] = []
            let done = expectation(description: "Dismissed before callback")
            dialog.addAction(SFDialogAction(title: "取消", style: .cancel) { _ in
                events.append("cancel")
                done.fulfill()
            })
            dialog.addAction(SFDialogAction(title: "创建", style: .default) { [weak dialog] _ in
                events.append(dialog?.textFields?.first?.text ?? "")
                done.fulfill()
            })
            let ready = expectation(description: "Presented")
            host.present(dialog, animated: false) { ready.fulfill() }
            await fulfillment(of: [ready], timeout: 5)
            let button = try XCTUnwrap(descendants(dialog.view).compactMap { $0 as? UIButton }.first {
                confirm ? $0.accessibilityLabel == "创建" : $0.accessibilityIdentifier == "glass.close"
            })
            button.sendActions(for: .touchUpInside)
            await fulfillment(of: [done], timeout: 5)
            XCTAssertNil(host.presentedViewController)
            XCTAssertEqual(events, [confirm ? "数学讲义" : "cancel"])
        }
    }

    func testToolOptionsBubbleViewPreviewPresetsAndEraserOpacity() {
        var penBrush = SFBrushState()
        penBrush.tool = .pen
        penBrush.width = 2.5
        penBrush.alpha = 0.8
        let penBubble = ToolOptionsBubbleView(tool: .pen, brush: penBrush)
        let penAll = descendants(penBubble)
        XCTAssertTrue(penAll.contains { $0 is BrushStrokePreviewView })
        XCTAssertEqual(penAll.compactMap { $0 as? UIButton }.filter { ($0.accessibilityLabel ?? "").hasPrefix("预设粗细") }.count, 4)
        XCTAssertTrue(penAll.contains { $0 is OpacityGradientSlider })
        XCTAssertNil(penAll.first { $0.accessibilityIdentifier == "eraser.clearPage" })

        var updatedWidth: Float = 0
        penBubble.onBrushChanged = { updatedWidth = $0.width }
        let presetBtns = penAll.compactMap { $0 as? UIButton }.filter { ($0.accessibilityLabel ?? "").hasPrefix("预设粗细") }
        presetBtns.last?.sendActions(for: .touchUpInside)
        XCTAssertEqual(updatedWidth, 6.5, accuracy: 0.01)

        var eraserBrush = SFBrushState()
        eraserBrush.tool = .eraser
        eraserBrush.width = 16
        let eraserBubble = ToolOptionsBubbleView(tool: .eraser, brush: eraserBrush)
        var cleared = false
        eraserBubble.onClearCurrentPage = { cleared = true }
        let eraserAll = descendants(eraserBubble)
        XCTAssertTrue(eraserAll.contains { $0 is BrushStrokePreviewView })
        XCTAssertFalse(eraserAll.contains { $0 is OpacityGradientSlider })
        let clearBtn = eraserAll.compactMap { $0 as? UIButton }.first { $0.accessibilityIdentifier == "eraser.clearPage" }
        XCTAssertNotNil(clearBtn)
        clearBtn?.sendActions(for: .touchUpInside)
        XCTAssertTrue(cleared)
    }

    func testCorruptCatalogIsPreservedReadOnly() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sf-corrupt-cat-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let catalogURL = tmp.appendingPathComponent("catalog.json")
        let corruptData = Data("{not valid json".utf8)
        try corruptData.write(to: catalogURL)

        let store = NotebookLibraryStore(rootURL: tmp)
        let loaded = store.loadNotebooks()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertTrue(store.isCatalogReadOnlyDueToCorruption)
        XCTAssertNotNil(store.lastCatalogCorruptedBackupURL)

        // Attempt to create a notebook or save must refuse to overwrite corrupt catalog.json
        _ = store.createNotebook(title: "ShouldNotOverwrite")
        XCTAssertFalse(store.saveNotebooks(loaded))
        XCTAssertEqual(try Data(contentsOf: catalogURL), corruptData)
    }

    func testFormulaModelStoreAsyncDeleteDoesNotDeadlock() {
        let store = FormulaModelStore(modelID: .pix2textMFR15)
        let exp = expectation(description: "async delete completes")
        store.deleteModel { result in
            if case .failure(let err) = result {
                XCTFail("Unexpected delete error: \(err)")
            }
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)
    }

    func testCalculatorTopButtonsUseDynamicColors() {
        let calc = ScientificCalculatorView(frame: CGRect(x: 0, y: 0, width: 376, height: 580))
        let buttons = descendants(calc).compactMap { $0 as? UIButton }
        let sciBtn = buttons.first { $0.accessibilityLabel == "展开或收起科学函数区" }
        let wbBtn = buttons.first { $0.accessibilityLabel == "打开求导与绘图工作台" }
        XCTAssertNotNil(sciBtn)
        XCTAssertNotNil(wbBtn)
        let lightTraits = UITraitCollection(userInterfaceStyle: .light)
        let darkTraits = UITraitCollection(userInterfaceStyle: .dark)
        if let bg = sciBtn?.configuration?.baseBackgroundColor {
            XCTAssertNotEqual(bg.resolvedColor(with: lightTraits), bg.resolvedColor(with: darkTraits))
        }
        if let bg = wbBtn?.configuration?.baseBackgroundColor {
            XCTAssertNotEqual(bg.resolvedColor(with: lightTraits), bg.resolvedColor(with: darkTraits))
        }
        if let fg = wbBtn?.configuration?.baseForegroundColor {
            XCTAssertNotEqual(fg.resolvedColor(with: lightTraits), fg.resolvedColor(with: darkTraits))
        }
    }

    func testAIModelCatalogEndpointPolicyAllowsTrustedLocalHTTP() {
        let localProfile = SFAIServiceProfile(alias: "Local", endpoint: "http://localhost:8000/v1/chat/completions")
        XCTAssertTrue(localProfile.hasValidEndpoint)
        let lanProfile = SFAIServiceProfile(alias: "LAN", endpoint: "http://192.168.1.50:8000/v1/chat/completions")
        XCTAssertTrue(lanProfile.hasValidEndpoint)
        let publicHttp = SFAIServiceProfile(alias: "Insecure", endpoint: "http://api.openai.com/v1/chat/completions")
        XCTAssertFalse(publicHttp.hasValidEndpoint)
        let publicHttps = SFAIServiceProfile(alias: "Secure", endpoint: "https://api.openai.com/v1/chat/completions")
        XCTAssertTrue(publicHttps.hasValidEndpoint)
    }

    func testViewportScreenToWorldInvScaleMatchesDivision() {
        let physics = ViewportPhysicsController()
        physics.offset = CGPoint(x: 37.5, y: -124.25)
        let samplePoint = CGPoint(x: 412.0, y: 890.5)
        for scale in [CGFloat(0.35), 0.72, 1.0, 2.5, 8.0, 0.0005] {
            physics.scale = scale
            let got = physics.screenToWorld(samplePoint)
            let denom = max(scale, 0.001)
            let expectedX = (samplePoint.x - physics.offset.x) / denom
            let expectedY = (samplePoint.y - physics.offset.y) / denom
            XCTAssertEqual(got.x, expectedX, accuracy: 1e-3)
            XCTAssertEqual(got.y, expectedY, accuracy: 1e-3)
        }
    }

    func testPerformanceHUDDisplaysLatencyIdleAndActive() {
        let hud = PerformanceHUDView(frame: CGRect(x: 0, y: 0, width: 280, height: 64))
        hud.metricsProvider = {
            PerformanceHUDView.Snapshot(activeTiles: 4, tileCapacity: 256, pdfTiles: 1, onnxResident: false, walBytes: 2048)
        }
        hud.setVisible(true)
        XCTAssertTrue((hud.accessibilityValue ?? "").contains("延迟 P50 -- / P95 -- ms"))

        hud.metricsProvider = {
            PerformanceHUDView.Snapshot(
                activeTiles: 8,
                tileCapacity: 256,
                pdfTiles: 2,
                onnxResident: true,
                walBytes: 2 * 1_048_576,
                latencyP50Ms: 11.4,
                latencyP95Ms: 16.8
            )
        }
        hud.setVisible(true)
        let activeText = hud.accessibilityValue ?? ""
        XCTAssertTrue(activeText.contains("延迟 P50 11.4 / P95 16.8 ms"))
        hud.setVisible(false)
    }

    func testGeoGebraCardCodableValidationAndClone() throws {
        let pngData = try XCTUnwrap(
            UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { ctx in
                UIColor.systemBlue.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            }
        )
        let card = SFGeoGebraCard(
            id: "ggb-test-1",
            worldRect: CGRect(x: 120, y: 240, width: 400, height: 300),
            title: "抛物线演示",
            mode: "geometry",
            ggbBase64: "UEsDBAoAAAAAA"
        )
        var overlayCard: OverlayCard = .geogebra(card, pngData)
        XCTAssertEqual(overlayCard.rect, card.worldRect)
        XCTAssertEqual(overlayCard.content, "抛物线演示")

        let movedRect = CGRect(x: 200, y: 300, width: 420, height: 315)
        overlayCard.rect = movedRect
        overlayCard.content = "二次函数"
        XCTAssertEqual(overlayCard.rect, movedRect)
        XCTAssertEqual(overlayCard.content, "二次函数")

        let page = PageOverlay(cards: [overlayCard])
        XCTAssertTrue(page.valid)
        let encoded = try JSONEncoder().encode(page)
        let decoded = try JSONDecoder().decode(PageOverlay.self, from: encoded)
        XCTAssertEqual(decoded, page)

        let emptyBase64 = SFGeoGebraCard(
            id: "ggb-invalid",
            worldRect: CGRect(x: 0, y: 0, width: 200, height: 150),
            title: "空工程",
            mode: "graphing",
            ggbBase64: ""
        )
        XCTAssertFalse(PageOverlay(cards: [.geogebra(emptyBase64, pngData)]).valid)

        let cloned = WorkspaceOverlayStore.cloneCard(overlayCard, offsetBy: 24)
        guard case .geogebra(let clonedCard, let clonedData) = cloned else {
            return XCTFail("Expected .geogebra after cloneCard")
        }
        XCTAssertNotEqual(clonedCard.id, card.id)
        XCTAssertEqual(clonedCard.worldRect, movedRect.offsetBy(dx: 24, dy: 24))
        XCTAssertEqual(clonedCard.title, "二次函数")
        XCTAssertEqual(clonedCard.mode, "geometry")
        XCTAssertEqual(clonedCard.ggbBase64, "UEsDBAoAAAAAA")
        XCTAssertEqual(clonedData, pngData)
    }

    func testGeoGebraCardOverlayBadgeAndEditCallback() throws {
        let pngData = try XCTUnwrap(
            UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { ctx in
                UIColor.systemTeal.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            }
        )
        let card = SFGeoGebraCard(
            id: "ggb-badge-1",
            worldRect: CGRect(x: 40, y: 60, width: 320, height: 240),
            title: "GeoGebra",
            mode: "3d",
            ggbBase64: "UEsDBAoBBBBB"
        )
        let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        var captured: (Int, SFGeoGebraCard)?
        overlay.onEditGeoGebraCard = { index, item in
            captured = (index, item)
        }
        overlay.display([.geogebra(card, pngData)])

        let badge = try XCTUnwrap(descendants(overlay).first { $0 is GeoGebraBadgeButton } as? GeoGebraBadgeButton)
        badge.sendActions(for: .touchUpInside)

        XCTAssertEqual(captured?.0, 0)
        XCTAssertEqual(captured?.1.id, card.id)
        XCTAssertEqual(captured?.1.mode, "3d")
        XCTAssertEqual(captured?.1.ggbBase64, "UEsDBAoBBBBB")
    }

    func testBookshelfDrawerWidthAndGuideStyling() throws {
        XCTAssertEqual(BookshelfDrawerView.dockedWidth, 320)
        let drawer = BookshelfDrawerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        drawer.presentDrawer()
        drawer.layoutIfNeeded()

        let buttons = descendants(drawer).compactMap { $0 as? UIButton }
        let newBtn = try XCTUnwrap(buttons.first { $0.configuration?.title == "新建笔记" })
        let importBtn = try XCTUnwrap(buttons.first { $0.configuration?.title == "导入" })
        XCTAssertEqual(newBtn.titleLabel?.numberOfLines, 1)
        XCTAssertEqual(importBtn.titleLabel?.numberOfLines, 1)
        XCTAssertEqual(newBtn.titleLabel?.adjustsFontSizeToFitWidth, true)
        XCTAssertEqual(importBtn.titleLabel?.adjustsFontSizeToFitWidth, true)

        let titleLabel = try XCTUnwrap(descendants(drawer).compactMap { $0 as? UILabel }.first { $0.text == "SampiFolio" })
        XCTAssertEqual(titleLabel.numberOfLines, 1)
        XCTAssertEqual(titleLabel.adjustsFontSizeToFitWidth, true)
        drawer.translatesAutoresizingMaskIntoConstraints = true
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        host.addSubview(drawer)
        host.layoutIfNeeded()
        if let panel = drawer.subviews.dropFirst().first {
            XCTAssertEqual(panel.bounds.width, 320, accuracy: 0.5)
        }
    }

    func testTrashRowButtonMatchesUtilTileStyle() throws {
        let drawer = BookshelfDrawerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        drawer.presentDrawer()
        drawer.layoutIfNeeded()

        let buttons = descendants(drawer).compactMap { $0 as? UIButton }
        let trashBtn = try XCTUnwrap(buttons.first { $0.accessibilityLabel == "回收站" })
        let utilBtn = try XCTUnwrap(buttons.first { $0.configuration?.title == "题库与错题" })

        // 任务 C：必须改用 UIButton.Configuration，并消除发灰底色。
        let trashCfg = try XCTUnwrap(trashBtn.configuration, "trashRowBtn 必须使用 UIButton.Configuration")
        let utilCfg = try XCTUnwrap(utilBtn.configuration, "makeUtilTile 必须使用 UIButton.Configuration")

        XCTAssertEqual(trashCfg.cornerStyle, .fixed)
        XCTAssertEqual(utilCfg.cornerStyle, .fixed)
        XCTAssertEqual(trashCfg.background.cornerRadius, 12, accuracy: 0.001)
        XCTAssertEqual(trashCfg.background.cornerRadius, utilCfg.background.cornerRadius, accuracy: 0.001)
        XCTAssertEqual(trashCfg.background.strokeWidth, 0.5, accuracy: 0.001)
        XCTAssertEqual(trashCfg.background.strokeWidth, utilCfg.background.strokeWidth, accuracy: 0.001)

        XCTAssertTrue(trashBtn.backgroundColor == nil || trashBtn.backgroundColor == .clear, "不应保留旧版 view 级背景色")

        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let expectedBg = SFDesignTokens.surfaceElevated.withAlphaComponent(0.75).resolvedColor(with: traits).cgColor
            let expectedBorder = SFDesignTokens.hairlineBorder.resolvedColor(with: traits).cgColor

            let trashBg = try XCTUnwrap(trashCfg.background.backgroundColor).resolvedColor(with: traits).cgColor
            let utilBg = try XCTUnwrap(utilCfg.background.backgroundColor).resolvedColor(with: traits).cgColor
            XCTAssertTrue(CFEqual(trashBg, expectedBg), "回收站背景色应匹配 surfaceElevated(0.75) [\(style)]")
            XCTAssertTrue(CFEqual(trashBg, utilBg), "回收站背景色应与 makeUtilTile 一致 [\(style)]")

            let trashBorder = try XCTUnwrap(trashCfg.background.strokeColor).resolvedColor(with: traits).cgColor
            let utilBorder = try XCTUnwrap(utilCfg.background.strokeColor).resolvedColor(with: traits).cgColor
            XCTAssertTrue(CFEqual(trashBorder, expectedBorder), "回收站边框色应匹配 hairlineBorder [\(style)]")
            XCTAssertTrue(CFEqual(trashBorder, utilBorder), "回收站边框色应与 makeUtilTile 一致 [\(style)]")
        }
    }

    func testFloatingWindowDualCornerResizeAndPencilSupport() throws {
        let win = SFFloatingToolWindow(
            id: SFFloatingWindowID(workspaceId: "resize-test", kind: .calculator),
            title: "科学计算器",
            record: SFFloatingWindowRecord(
                mode: .expanded,
                isMaximized: true,
                lastExpandedFrame: CGRect(x: 16, y: 64, width: 900, height: 640)
            )
        )
        win.layoutIfNeeded()

        let badges = descendants(win).compactMap { $0 as? SFResizeArcBadgeView }
        XCTAssertEqual(badges.count, 2)
        XCTAssertTrue(badges.contains { $0.corner == .bottomRight })
        XCTAssertTrue(badges.contains { $0.corner == .bottomLeft })
        for badge in badges {
            XCTAssertFalse(badge.isHidden, "Resize badge must stay visible even while maximized")
        }

        let pencilRaw = NSNumber(value: UITouch.TouchType.pencil.rawValue)
        let resizePans = descendants(win)
            .flatMap { $0.gestureRecognizers ?? [] }
            .compactMap { $0 as? UIPanGestureRecognizer }
        XCTAssertGreaterThanOrEqual(resizePans.count, 6) // titleBar drag + 5 resize regions
        for pan in resizePans {
            XCTAssertTrue(pan.allowedTouchTypes.contains(pencilRaw), "Expected Apple Pencil allowed on \(pan)")
        }
    }

    func testGeoGebraAspectPresetPersistenceCropAndLegacyDecode() throws {
        let defaults = UserDefaults(suiteName: "sf.geogebra.aspect.test")!
        defaults.removePersistentDomain(forName: "sf.geogebra.aspect.test")
        XCTAssertEqual(GeoGebraAspectPreset.loadPreferred(from: defaults), .window)
        GeoGebraAspectPreset.ratio16x9.savePreferred(to: defaults)
        XCTAssertEqual(GeoGebraAspectPreset.loadPreferred(from: defaults), .ratio16x9)
        defaults.removePersistentDomain(forName: "sf.geogebra.aspect.test")

        let guide = GeoGebraCropGuideView(frame: CGRect(x: 0, y: 0, width: 600, height: 500))
        guide.preset = .ratio16x9
        guide.showsGuide = true
        // Without a valid plot rect, guide must stay hidden (no whole-WebView fallback).
        XCTAssertTrue(guide.isHidden)
        guide.hasValidPlotRect = true
        guide.layoutIfNeeded()
        XCTAssertFalse(guide.isHidden)
        let crop = guide.currentCropRect
        XCTAssertEqual(crop.width / crop.height, 16.0 / 9.0, accuracy: 0.02)
        let norm = try XCTUnwrap(guide.normalizedCropRect)
        XCTAssertGreaterThan(norm.width, 0.5)
        XCTAssertGreaterThan(norm.height, 0.3)
        // Pure-line overlay invariants (V18 §30.2): 2 shape layers, clear background, nil hitTest.
        XCTAssertEqual(guide.layerCountForTesting, 2)
        XCTAssertFalse(guide.isOpaque)
        XCTAssertEqual(guide.dashedLayerForTesting.fillColor, UIColor.clear.cgColor)
        XCTAssertEqual(guide.cornerLayerForTesting.fillColor, UIColor.clear.cgColor)
        XCTAssertEqual(guide.dashedLayerForTesting.lineWidth, 0.75, accuracy: 0.01)
        XCTAssertEqual(guide.cornerLayerForTesting.lineWidth, 1.4, accuracy: 0.01)
        XCTAssertNil(guide.hitTest(CGPoint(x: crop.midX, y: crop.midY), with: nil))
        XCTAssertNil(guide.hitTest(CGPoint(x: crop.minX, y: crop.minY), with: nil))
        XCTAssertFalse(guide.isUserInteractionEnabled)
        XCTAssertFalse(guide.isAccessibilityElement)

        // Legacy SFGeoGebraCard JSON without aspectPreset or updatedAt must decode cleanly.
        let legacyJSON = """
        {"id":"legacy-1","worldRect":[[10,20],[320,240]],"title":"旧卡片","mode":"geometry","ggbBase64":"UEsDBAo="}
        """
        let decoded = try JSONDecoder().decode(SFGeoGebraCard.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.id, "legacy-1")
        XCTAssertEqual(decoded.mode, "geometry")
        XCTAssertEqual(decoded.aspectPreset, "window")
        XCTAssertEqual(decoded.updatedAt, 0)
    }

    func testFloatingBrowserWindowPersistentStoreAndToolboxEntry() throws {
        XCTAssertEqual(SFFloatingWindowKind.browser.defaultSymbol, "globe")
        XCTAssertEqual(SFFloatingWindowKind.browser.defaultTitle, "浏览器")

        let browser = FloatingBrowserWindowView(initialURL: URL(string: "https://example.com"), frame: CGRect(x: 0, y: 0, width: 640, height: 520))
        let cfg = browser.webViewForTesting.configuration
        XCTAssertTrue(cfg.websiteDataStore.isPersistent)
        XCTAssertEqual(cfg.defaultWebpagePreferences.preferredContentMode, .desktop)

        let toolbox = MathToolboxHubViewController()
        toolbox.isEmbedded = true
        toolbox.loadViewIfNeeded()
        let tbButtons = descendants(toolbox.view).compactMap { ($0 as? UIButton)?.accessibilityLabel }
        XCTAssertTrue(tbButtons.contains("内置浏览器"))
    }

    func testOverlayDeselectAllReturnsConsumptionState() throws {
        let pngData = try XCTUnwrap(
            UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { ctx in
                UIColor.systemGreen.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            }
        )
        let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        XCTAssertFalse(overlay.deselectAll(), "Empty selection must return false")
        overlay.display([.image(SFImageCard(worldRect: CGRect(x: 20, y: 20, width: 100, height: 80), fileName: "a.png", caption: "a"), pngData)])
        XCTAssertFalse(overlay.deselectAll(), "No selected card must still return false")
    }

    func testCopyAndDuplicateAreIndependent() throws {
        let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        overlay.fingerObjectEditingEnabled = true
        let r = CGRect(x: 80, y: 150, width: 100, height: 60)
        let cards: [OverlayCard] = [.image(SFImageCard(worldRect: r, fileName: "x.png"), Data()),
                                    .text(SFTextCard(worldRect: r, text: "题目")),
                                    .formula(SFFormulaItem(worldRect: r, latex: "x")),
                                    .geogebra(SFGeoGebraCard(worldRect: r, ggbBase64: "YQ=="), Data()),
                                    .tape(SFTapeMask(worldRect: r))]
        overlay.display(cards)
        overlay.position(worldToScreen: { $0 }, scale: 1)
        let bar = try XCTUnwrap(overlay.subviews.first { $0.accessibilityIdentifier == "overlay.cardBar" })
        func button(_ title: String) -> UIButton? {
            descendants(bar).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == title }
        }
        var copies: [Int] = []
        var duplicates: [Int] = []
        overlay.onCopy = { copies.append($0) }
        overlay.onDuplicate = { duplicates.append($0) }
        for i in 0..<4 {
            overlay.toggleCardSelection(at: i)
            let copy = try XCTUnwrap(button("拷贝"))
            XCTAssertNotNil(copy.pointerStyleProvider)
            copy.sendActions(for: .touchUpInside)
            XCTAssertEqual(overlay.selectedCardIndex, i)
            XCTAssertEqual(duplicates.count, i)
            try XCTUnwrap(button("创建副本")).sendActions(for: .touchUpInside)
            XCTAssertNil(overlay.selectedCardIndex)
        }
        XCTAssertEqual(copies, [0, 1, 2, 3])
        XCTAssertEqual(duplicates, [0, 1, 2, 3])
        overlay.toggleCardSelection(at: 4)
        XCTAssertNil(button("拷贝"))
        overlay.lassoScreenRect = r
        var copiedSelection = false
        overlay.onCopySelection = { copiedSelection = true }
        let copySelection = try XCTUnwrap(descendants(overlay).compactMap { $0 as? UIButton }.first { $0.accessibilityLabel == "拷贝选区" })
        copySelection.sendActions(for: .touchUpInside)
        XCTAssertTrue(copiedSelection)
    }

    func testCardBarUsesPureIconsWithoutTextTitles() throws {
        let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let cardBar = try XCTUnwrap(overlay.subviews.first { $0.accessibilityIdentifier == "overlay.cardBar" })
        let buttons = descendants(cardBar).compactMap { $0 as? UIButton }
        XCTAssertEqual(buttons.count, 7)
        for btn in buttons {
            let title = btn.configuration?.title ?? btn.currentTitle ?? ""
            XCTAssertTrue(title.isEmpty, "cardBar button must be icon-only, found title '\(title)'")
            XCTAssertNotNil(btn.configuration?.image ?? btn.currentImage)
        }
    }

    func testCalculatorWorkbenchSingleScreenAndGraphLinkage() throws {
        let vc = CalculatorPanelViewController()
        vc.isEmbedded = true
        vc.loadViewIfNeeded()
        XCTAssertEqual(vc.title, "数学工作台")
        XCTAssertEqual(vc.opButtonCountForTesting, 12)
        XCTAssertEqual(vc.symbolCollectionViewForTesting.numberOfItems(inSection: 0), 36)

        vc.runCalc(op: 3, autoPlot: true) // derivative -> dual curve with dashed index 1
        XCTAssertEqual(vc.graphViewForTesting.expressions.count, 2)
        XCTAssertEqual(vc.graphViewForTesting.dashedCurveIndices, [1])
        XCTAssertNil(vc.graphViewForTesting.shadedIntegralRange)

        vc.runCalc(op: 6, autoPlot: true) // definite integral -> shaded region
        XCTAssertEqual(vc.graphViewForTesting.expressions.count, 1)
        XCTAssertNotNil(vc.graphViewForTesting.shadedIntegralRange)
        XCTAssertTrue((vc.lastResultLatexForTesting ?? "").contains("\\int_"))
    }

    func testA4LastPageSwipeAllowance() {
        // When canGoNext is true (last page allows auto-create in WorkspaceViewController), fast left swipe returns +1.
        XCTAssertEqual(
            A4SwipeDecision.evaluate(
                translation: CGPoint(x: -60, y: 0),
                velocity: CGPoint(x: -950, y: 0),
                duration: 0.2,
                viewportWidth: 1024,
                leftPageEdgeVisibleAtStart: true,
                rightPageEdgeVisibleAtStart: true,
                canGoPrev: true,
                canGoNext: true
            ),
            1
        )
    }

    func testFormulaAndTextCardOptionalBackgroundDefaultsAndLegacyDecode() throws {
        let formula = SFFormulaItem(worldRect: CGRect(x: 0, y: 0, width: 200, height: 60), latex: "x^2")
        XCTAssertEqual(formula.bgColorARGB, 0x00000000)

        let textCard = SFTextCard(worldRect: CGRect(x: 0, y: 0, width: 200, height: 60), text: "备注")
        XCTAssertEqual(textCard.bgColorARGB, 0x00000000)

        let coloredFormula = SFFormulaItem(worldRect: CGRect(x: 10, y: 20, width: 200, height: 60), latex: "y=1", bgColorARGB: 0xEBFEF3C7)
        let cloned = WorkspaceOverlayStore.cloneCard(.formula(coloredFormula), offsetBy: 12)
        guard case .formula(let clonedItem) = cloned else {
            return XCTFail("Expected .formula")
        }
        XCTAssertEqual(clonedItem.bgColorARGB, 0xEBFEF3C7)

        let legacyFormulaJSON = """
        {"id":"f-legacy","worldRect":[[0,0],[200,60]],"latex":"a+b","fontSize":34,"tintARGB":4279179050}
        """
        let decodedFormula = try JSONDecoder().decode(SFFormulaItem.self, from: Data(legacyFormulaJSON.utf8))
        XCTAssertEqual(decodedFormula.bgColorARGB, 0x00000000)

        let legacyTextJSON = """
        {"id":"t-legacy","worldRect":[[0,0],[200,60]],"text":"旧文本","colorARGB":4279179050,"fontSize":20}
        """
        let decodedText = try JSONDecoder().decode(SFTextCard.self, from: Data(legacyTextJSON.utf8))
        XCTAssertEqual(decodedText.bgColorARGB, 0x00000000)

        let picker = SFCardBackgroundPicker(frame: CGRect(x: 0, y: 0, width: 200, height: 26))
        XCTAssertEqual(picker.selectedARGB, 0x00000000)
        XCTAssertEqual(SFCardBackgroundPicker.presets.count, 5)
        XCTAssertNil(SFCardBackgroundPicker.uiColor(for: 0x00000000))
        XCTAssertNotNil(SFCardBackgroundPicker.uiColor(for: 0xEBFEF3C7))
    }

    func testFormulaEditorRefactorThumbOpacityStepperAndNoViolet() throws {
        let vc = FormulaEditorViewController()
        vc.isEmbedded = true
        vc.onSendToGeoGebra = { _ in }
        vc.loadViewIfNeeded()

        XCTAssertEqual(vc.thumbWebViewAlphaForTesting, 1.0, accuracy: 0.001)
        XCTAssertEqual(vc.selectedFontSizeForTesting, 34)
        XCTAssertEqual(vc.selectedBackgroundARGBForTesting, 0x00000000)

        let buttons = descendants(vc.view).compactMap { $0 as? UIButton }
        XCTAssertTrue(buttons.contains { $0.configuration?.title == "送到 GGB" })
        XCTAssertTrue(buttons.contains { $0.configuration?.title == "插入画布" })
        let plusBtn = try XCTUnwrap(buttons.first { $0.accessibilityLabel == "增大字号" })
        plusBtn.sendActions(for: .touchUpInside)
        XCTAssertEqual(vc.selectedFontSizeForTesting, 36)
    }

    func testOCRCompactCardsAndAITransfer() throws {
        for mode in [SFOCRMode.formula, .text] {
            let vc = OCRResultViewController(sourceImage: UIImage(), mode: mode)
            vc.isEmbedded = true
            var content = ""
            var size = CGSize.zero
            vc.onSendToAI = { value, sentMode in
                content = value
                XCTAssertEqual(sentMode, mode)
            }
            vc.onInsertText = { size = $0.worldRect.size }
            vc.onInsertFormula = { size = $0.worldRect.size }
            vc.onSendToCalculator = { _ in }
            vc.onSendToGeoGebra = { _ in }
            vc.onSendToPython = { _ in }
            vc.loadViewIfNeeded()
            vc.view.frame = CGRect(x: 0, y: 0, width: 320, height: 540)
            vc.view.layoutIfNeeded()
            let views = descendants(vc.view)
            let field = try XCTUnwrap(views.compactMap { $0 as? UITextView }.first { $0.accessibilityLabel == "识别结果，可编辑" })
            let buttons = views.compactMap { $0 as? UIButton }
            let ai = try XCTUnwrap(buttons.first { $0.configuration?.title == "问 AI" })
            XCTAssertFalse(ai.isHidden)
            let scroll = try XCTUnwrap(ai.superview?.superview as? UIScrollView)
            XCTAssertGreaterThan(scroll.contentSize.width, scroll.bounds.width)
            let value = mode == .formula ? "x^2" : "解："
            field.text = "  " + value + "  "
            ai.sendActions(for: .touchUpInside)
            XCTAssertEqual(content, value)
            let title = mode == .formula ? "插入公式" : "插入文本卡"
            let insert = try XCTUnwrap(buttons.first { $0.configuration?.title == title })
            insert.sendActions(for: .touchUpInside)
            XCTAssertTrue((56...119).contains(size.width))
            XCTAssertTrue((36...51).contains(size.height))
        }
    }

    func testTutorDraftSubmissionAndRecovery() throws {
        let tutor = AITutorViewController()
        tutor.isEmbedded = true
        tutor.appendOrPrefillPrompt("请化简", focus: false)
        tutor.appendOrPrefillPrompt("$$\nx^2\n$$", focus: false)
        let views = descendants(tutor.view)
        let field = try XCTUnwrap(views.compactMap { $0 as? UITextView }.first { $0.accessibilityLabel == "输入问题" })
        let send = try XCTUnwrap(views.first { $0.accessibilityIdentifier == "ai.sendStop" })
        let question = "请化简\n$$\nx^2\n$$"
        XCTAssertEqual(field.text, question)
        tutor.beginPromptSubmission(question)
        XCTAssertEqual(field.text, "")
        XCTAssertEqual(send.accessibilityLabel, "停止生成")
        XCTAssertTrue(field.constraints.contains { $0.firstAttribute == .height && $0.constant == 42 })
        tutor.restoreUnansweredPrompt()
        XCTAssertEqual(field.text, question)
        tutor.beginPromptSubmission(question)
        tutor.appendOrPrefillPrompt("下一题", focus: false)
        tutor.restoreUnansweredPrompt()
        XCTAssertEqual(field.text, "下一题")
    }

    func testOCRResultRefactorControlsKaTeXAndDualTierFooter() throws {
        let img = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        let vc = OCRResultViewController(sourceImage: img, mode: .formula, sourceTag: "测试本 · 第 1 页")
        vc.isEmbedded = true
        vc.onSendToGeoGebra = { _ in }
        vc.onSendToCalculator = { _ in }
        vc.loadViewIfNeeded()

        XCTAssertFalse(vc.isPreviewHiddenForTesting)
        XCTAssertEqual(vc.selectedBackgroundARGBForTesting, 0x00000000)
        let buttons = descendants(vc.view).compactMap { $0 as? UIButton }
        XCTAssertTrue(buttons.contains { $0.configuration?.title == "在线识别" })
        XCTAssertTrue(buttons.contains { $0.accessibilityLabel == "识别设置与模型管理" })
        XCTAssertTrue(buttons.contains { $0.configuration?.title == "发 GGB" })
        XCTAssertTrue(buttons.contains { $0.configuration?.title == "送计算器" })
        XCTAssertTrue(buttons.contains { $0.configuration?.title == "插入公式" })
    }

    func testAIStageCustomNamesDefaultTransparentBgAndPresets() throws {
        defer { SFAIPromptSettingsStore.resetAll() }
        SFAIPromptSettingsStore.resetAll()

        XCTAssertEqual(SFTeachingStage.allCases.first, .free)
        XCTAssertEqual(SFAIPromptSettingsStore.aiNoteBackground, "none")
        XCTAssertEqual(SFAIPromptSettingsStore.noteBackgroundARGB(), 0x00000000)
        XCTAssertEqual(SFAIPromptSettingsStore.displayName(for: .example), "例题")

        SFAIPromptSettingsStore.setCustomStageName("高中压轴", for: .example)
        XCTAssertEqual(SFAIPromptSettingsStore.displayName(for: .example), "高中压轴")
        SFAIPromptSettingsStore.setCustomStageName("   ", for: .example)
        XCTAssertEqual(SFAIPromptSettingsStore.displayName(for: .example), "例题")

        var list: [SFAIServiceProfile] = []
        let ds = SFAIModelCatalogStore.upsertPreset(SFAIModelCatalogStore.deepSeekPreset(), into: &list)
        XCTAssertEqual(ds.endpoint, "https://api.deepseek.com/v1/chat/completions")
        XCTAssertTrue(ds.models.contains { $0.modelID == "deepseek-reasoner" && $0.vision == .textOnly })

        let db = SFAIModelCatalogStore.upsertPreset(SFAIModelCatalogStore.doubaoPreset(), into: &list)
        XCTAssertEqual(db.endpoint, "https://ark.cn-beijing.volces.com/api/v3/chat/completions")
        XCTAssertTrue(db.models.contains { $0.modelID == "doubao-1-5-vision-pro-32k-250115" && $0.vision == .supported })
    }

    func testAITutorEmptyStateSlimHeaderAndStageDropdown() throws {
        AssistantConversation.shared.clear()
        let vc = AITutorViewController()
        vc.isEmbedded = true
        vc.loadViewIfNeeded()

        XCTAssertEqual(vc.headerButtonCountForTesting, 2) // newChat + overflow only
        XCTAssertEqual(vc.responseModeControlForTesting.numberOfSegments, 2)
        XCTAssertEqual(vc.responseModeControlForTesting.selectedSegmentIndex, 0) // 公式排版
        XCTAssertFalse(vc.emptyStateViewForTesting.isHidden)
        XCTAssertEqual(vc.stageButtonForTesting.configuration?.title, "自由对话")
    }

    func testFloatingWindowResizeHUDPreferenceAndSettingsToggle() throws {
        let orig = UserDefaults.standard.object(forKey: SFDesignTokens.showResizeHUDKey)
        defer { UserDefaults.standard.set(orig, forKey: SFDesignTokens.showResizeHUDKey) }
        UserDefaults.standard.removeObject(forKey: SFDesignTokens.showResizeHUDKey)
        XCTAssertTrue(SFDesignTokens.isResizeHUDEnabled)

        SFDesignTokens.isResizeHUDEnabled = false
        XCTAssertFalse(SFDesignTokens.isResizeHUDEnabled)

        let settings = AppSettingsViewController(state: .init(
            brushWheelPinned: true,
            quickWheelPinned: false,
            quickWheelLabels: true,
            pencilOnlyMode: true,
            showPerfHUD: false
        ))
        settings.loadViewIfNeeded()
        let labels = descendants(settings.view).compactMap { ($0 as? UILabel)?.text }
        XCTAssertTrue(labels.contains("悬浮窗尺寸提示"))
    }

    func testV18CollapsedBrushForegroundColorAccuracyAndEraserToggle() throws {
        func averageCenterSRGB(_ view: UIView) throws -> (Double, Double, Double) {
            let scale = 2
            let w = max(1, Int((view.bounds.width * CGFloat(scale)).rounded()))
            let h = max(1, Int((view.bounds.height * CGFloat(scale)).rounded()))
            let cs = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let ctx = try XCTUnwrap(CGContext(
                data: &pixels,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(origin: .zero, size: view.bounds.size))
            view.layer.render(in: ctx)

            // Sample central 6×6 pt (12×12 px at 2x), well inside the 20pt dot and away from the 1.5pt border.
            let sampleSize = 6 * scale
            let startX = max(0, (w - sampleSize) / 2)
            let startY = max(0, (h - sampleSize) / 2)
            var sumR = 0.0, sumG = 0.0, sumB = 0.0, count = 0.0
            for y in startY..<(startY + sampleSize) {
                for x in startX..<(startX + sampleSize) {
                    let i = (y * w + x) * 4
                    sumR += Double(pixels[i])
                    sumG += Double(pixels[i + 1])
                    sumB += Double(pixels[i + 2])
                    count += 1.0
                }
            }
            return (sumR / count, sumG / count, sumB / count)
        }

        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let hostWindow = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 900, height: 700))
        let hostVC = UIViewController()
        hostVC.view.backgroundColor = .white
        hostWindow.rootViewController = hostVC
        hostWindow.isHidden = false
        defer { hostWindow.isHidden = true }

        let origPinned = UserDefaults.standard.object(forKey: SFBrushControlPreferences.pinnedKey)
        defer { UserDefaults.standard.set(origPinned, forKey: SFBrushControlPreferences.pinnedKey) }
        UserDefaults.standard.set(false, forKey: SFBrushControlPreferences.pinnedKey)

        let bar = BrushFloatingBarView(workspaceId: "v18-brush-bar")
        bar.setPinned(false)
        hostVC.view.addSubview(bar)
        bar.setExpanded(false)
        bar.fit(in: CGRect(x: 0, y: 0, width: 800, height: 600))
        bar.layoutIfNeeded()

        let wheel = BrushQuickWheelView(frame: CGRect(x: 0, y: 400, width: 224, height: 224))
        wheel.setPinned(false)
        wheel.translatesAutoresizingMaskIntoConstraints = true
        hostVC.view.addSubview(wheel)
        wheel.setExpanded(false, animated: false)
        wheel.layoutIfNeeded()

        let controls: [(String, UIButton, UIVisualEffectView, UIView, UIImageView, (SFBrushState) -> Void, (Bool) -> Void)] = [
            ("bar", bar.toggleButtonForTesting, bar.toggleGlassForTesting, bar.toggleDotViewForTesting, bar.toggleEraserIconForTesting, { bar.syncBrush($0) }, { bar.setExpanded($0) }),
            ("wheel", wheel.toggleButtonForTesting, wheel.toggleGlassForTesting, wheel.toggleDotViewForTesting, wheel.toggleEraserIconForTesting, { wheel.syncBrush($0) }, { wheel.setExpanded($0, animated: false) })
        ]

        let defaultColors = SFInkPaletteStore.loadSlots().map { $0.colorARGB }
        XCTAssertEqual(defaultColors.count, 6)

        let refView = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        hostVC.view.addSubview(refView)
        for (name, btn, glass, dot, eraser, sync, setExpanded) in controls {
            XCTAssertNil(btn.image(for: .normal), "\(name) must not keep legacy setImage")
            XCTAssertNil(btn.configuration?.image, "\(name) must not keep configuration image")
            XCTAssertTrue(dot.isDescendant(of: glass.contentView), "\(name) dot must live in toggleGlass.contentView")
            XCTAssertTrue(eraser.isDescendant(of: glass.contentView), "\(name) eraser must live in toggleGlass.contentView")
            XCTAssertFalse(dot.isUserInteractionEnabled)
            XCTAssertFalse(eraser.isUserInteractionEnabled)
            XCTAssertFalse(dot.isAccessibilityElement)
            XCTAssertFalse(eraser.isAccessibilityElement)
            if #available(iOS 26.0, *), let ge = glass.effect as? UIGlassEffect {
                XCTAssertFalse(ge.isInteractive, "\(name) toggleGlass must set isInteractive = false")
            }

            let initialGlassCount = btn.subviews.filter { $0 is UIVisualEffectView }.count
            XCTAssertEqual(initialGlassCount, 1, "\(name) must install toggleGlass exactly once")

            // 2 themes × 6 palette colors = 12 per control (24 total)
            for style in [UIUserInterfaceStyle.light, .dark] {
                hostWindow.overrideUserInterfaceStyle = style
                btn.overrideUserInterfaceStyle = style
                if #available(iOS 17.0, *) {
                    hostWindow.updateTraitsIfNeeded()
                    btn.updateTraitsIfNeeded()
                    dot.updateTraitsIfNeeded()
                }
                for argb in defaultColors {
                    var state = SFBrushState()
                    state.tool = .pen
                    state.colorARGB = argb
                    sync(state)
                    hostWindow.layoutIfNeeded()
                    btn.layoutIfNeeded()
                    XCTAssertEqual(btn.bounds.size, CGSize(width: 44, height: 44), "\(name) toggleBtn must stay 44×44")
                    XCTAssertEqual(dot.bounds.size, CGSize(width: 20, height: 20), "\(name) dot must stay 20×20")
                    let dotInBtn = dot.convert(dot.bounds, to: btn)
                    XCTAssertEqual(dotInBtn.minX, 12, accuracy: 0.5)
                    XCTAssertEqual(dotInBtn.minY, 12, accuracy: 0.5)
                    XCTAssertEqual(dotInBtn.width, 20, accuracy: 0.5)
                    XCTAssertEqual(dotInBtn.height, 20, accuracy: 0.5)
                    XCTAssertEqual(dot.alpha, 1.0, accuracy: 0.001)
                    XCTAssertEqual(glass.contentView.alpha, 1.0, accuracy: 0.001)
                    XCTAssertFalse(dot.isHidden)
                    XCTAssertTrue(eraser.isHidden)

                    refView.backgroundColor = UIColor(
                        red: CGFloat((argb >> 16) & 0xFF) / 255.0,
                        green: CGFloat((argb >> 8) & 0xFF) / 255.0,
                        blue: CGFloat(argb & 0xFF) / 255.0,
                        alpha: 1.0
                    )
                    // Render glass.contentView directly in 8-bit sRGB because iOS 26 UIGlassEffect
                    // compositor-backed layers are omitted by offscreen UIButton drawHierarchy/layer.render.
                    let actual = try averageCenterSRGB(glass.contentView)
                    let expected = try averageCenterSRGB(refView)
                    let maxErr = max(abs(actual.0 - expected.0), max(abs(actual.1 - expected.1), abs(actual.2 - expected.2)))
                    XCTAssertLessThanOrEqual(maxErr, 2.0, "\(name) style=\(style.rawValue) argb=\(String(argb, radix: 16)) RGB error \(maxErr) > 2")
                }
            }

            // Edge colors (near-white, pure black, light gray, deep blue) + translucent highlighter keeps raw ARGB intact
            var borderLight: CGColor?
            var borderDark: CGColor?
            for edgeARGB: UInt32 in [0xFFF8FAFC, 0xFF000000, 0xFFCBD5E1, 0xFF1D273B, 0x66F59E0B] {
                var state = SFBrushState()
                state.tool = (edgeARGB == 0x66F59E0B) ? .highlighter : .pen
                state.colorARGB = edgeARGB
                hostWindow.overrideUserInterfaceStyle = .light
                btn.overrideUserInterfaceStyle = .light
                if #available(iOS 17.0, *) {
                    hostWindow.updateTraitsIfNeeded()
                    btn.updateTraitsIfNeeded()
                    dot.updateTraitsIfNeeded()
                }
                sync(state)
                hostWindow.layoutIfNeeded()
                btn.layoutIfNeeded()
                XCTAssertEqual(state.colorARGB, edgeARGB, "Original ARGB must never be mutated")
                let expectedSolid = UIColor(
                    red: CGFloat((edgeARGB >> 16) & 0xFF) / 255.0,
                    green: CGFloat((edgeARGB >> 8) & 0xFF) / 255.0,
                    blue: CGFloat(edgeARGB & 0xFF) / 255.0,
                    alpha: 1.0
                )
                refView.backgroundColor = expectedSolid
                let actual = try averageCenterSRGB(glass.contentView)
                let expected = try averageCenterSRGB(refView)
                XCTAssertLessThanOrEqual(abs(actual.0 - expected.0), 2.0)
                XCTAssertLessThanOrEqual(abs(actual.1 - expected.1), 2.0)
                XCTAssertLessThanOrEqual(abs(actual.2 - expected.2), 2.0)
                if edgeARGB == 0xFF000000 {
                    borderLight = dot.layer.borderColor
                    hostWindow.overrideUserInterfaceStyle = .dark
                    btn.overrideUserInterfaceStyle = .dark
                    if #available(iOS 17.0, *) {
                        hostWindow.updateTraitsIfNeeded()
                        btn.updateTraitsIfNeeded()
                        dot.updateTraitsIfNeeded()
                    }
                    sync(state)
                    hostWindow.layoutIfNeeded()
                    btn.layoutIfNeeded()
                    borderDark = dot.layer.borderColor
                }
            }
            XCTAssertNotNil(borderLight)
            XCTAssertNotNil(borderDark)
            XCTAssertNotEqual(borderLight, borderDark, "\(name) border CGColor must refresh on light/dark switch")

            // Fallback blur material (disable glass refraction) keeps exact raw RGB & hitTarget
            let origRefraction = SFDesignTokens.isGlassRefractionDisabled
            defer { SFDesignTokens.isGlassRefractionDisabled = origRefraction }
            SFDesignTokens.isGlassRefractionDisabled = true
            var fallbackState = SFBrushState()
            fallbackState.tool = .pen
            fallbackState.colorARGB = defaultColors[2]
            sync(fallbackState)
            hostWindow.layoutIfNeeded()
            btn.layoutIfNeeded()
            refView.backgroundColor = UIColor(
                red: CGFloat((defaultColors[2] >> 16) & 0xFF) / 255.0,
                green: CGFloat((defaultColors[2] >> 8) & 0xFF) / 255.0,
                blue: CGFloat(defaultColors[2] & 0xFF) / 255.0,
                alpha: 1.0
            )
            let fbActual = try averageCenterSRGB(glass.contentView)
            let fbExpected = try averageCenterSRGB(refView)
            XCTAssertLessThanOrEqual(max(abs(fbActual.0 - fbExpected.0), max(abs(fbActual.1 - fbExpected.1), abs(fbActual.2 - fbExpected.2))), 2.0)
            XCTAssertFalse(btn.isHidden, "\(name) collapsed toggleBtn must stay visible when unpinned")
            XCTAssertTrue(btn.hitTest(CGPoint(x: 22, y: 22), with: nil) === btn)
            SFDesignTokens.isGlassRefractionDisabled = origRefraction

            // Eraser round-trip & repeated expand/collapse
            var eraserState = SFBrushState()
            eraserState.tool = .eraser
            sync(eraserState)
            XCTAssertTrue(dot.isHidden)
            XCTAssertFalse(eraser.isHidden)
            XCTAssertNil(btn.image(for: .normal))

            var penAgain = SFBrushState()
            penAgain.tool = .pen
            penAgain.colorARGB = defaultColors[1]
            sync(penAgain)
            XCTAssertFalse(dot.isHidden)
            XCTAssertTrue(eraser.isHidden)

            setExpanded(true)
            setExpanded(false)
            setExpanded(true)
            setExpanded(false)
            XCTAssertEqual(btn.subviews.filter { $0 is UIVisualEffectView }.count, 1)
            XCTAssertTrue(btn.hitTest(CGPoint(x: 22, y: 22), with: nil) === btn)
        }
    }

    func testV18GeoGebraPlotRectMappingHiddenGuideCropAndStaleRejection() throws {
        let suiteName = "sf.geogebra.v18.test"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Preference defaults & isolation
        XCTAssertTrue(GeoGebraAspectPreset.loadShowAspectGuide(from: defaults))
        GeoGebraAspectPreset.saveShowAspectGuide(false, to: defaults)
        XCTAssertFalse(GeoGebraAspectPreset.loadShowAspectGuide(from: defaults))
        GeoGebraAspectPreset.ratio4x3.savePreferred(to: defaults)
        XCTAssertEqual(GeoGebraAspectPreset.loadPreferred(from: defaults), .ratio4x3)
        XCTAssertFalse(GeoGebraAspectPreset.loadShowAspectGuide(from: defaults), "Changing aspect must not force guide on")
        GeoGebraAspectPreset.saveShowAspectGuide(true, to: defaults)
        XCTAssertEqual(GeoGebraAspectPreset.loadPreferred(from: defaults), .ratio4x3, "Toggling guide must not reset aspect")

        // Reject invalid / non-finite / expired plot rect reports
        XCTAssertNil(GeoGebraPlotRectReport.decode(from: #"{"valid":true,"viewportWidth":0,"viewportHeight":500,"x":100,"y":0,"width":400,"height":500,"mode":"graphing","generation":1}"#))
        XCTAssertNil(GeoGebraPlotRectReport.decode(from: #"{"valid":true,"viewportWidth":600,"viewportHeight":500,"x":100,"y":0,"width":10,"height":500,"mode":"graphing","generation":1}"#))
        let validJSON = #"{"valid":true,"viewportWidth":600,"viewportHeight":500,"x":150,"y":0,"width":450,"height":500,"mode":"graphing","generation":2}"#
        let report = try XCTUnwrap(GeoGebraPlotRectReport.decode(from: validJSON))
        let overlayRect = try XCTUnwrap(GeoGebraAspectPreset.convertPlotRectToOverlay(report, webViewFrame: CGRect(x: 8, y: 8, width: 600, height: 500)))
        XCTAssertEqual(overlayRect, CGRect(x: 158, y: 8, width: 450, height: 500))

        // GeoGebraWindowView stale generation & mode rejection + display/crop separation
        let gv = GeoGebraWindowView(frame: CGRect(x: 0, y: 0, width: 616, height: 516))
        gv.layoutIfNeeded()
        gv.setAspectPreset(.ratio16x9, persist: false)
        gv.setShowAspectGuide(true, persist: false)
        XCTAssertTrue(gv.cropGuideViewForTesting.isHidden, "Hidden before plotRect arrives")

        gv.applyPlotRectReport(report)
        XCTAssertFalse(gv.cropGuideViewForTesting.isHidden)
        XCTAssertEqual(gv.cropGuideViewForTesting.frame, overlayRect)

        // Older generation ignored
        let staleReport = GeoGebraPlotRectReport(valid: true, viewportWidth: 600, viewportHeight: 500, x: 0, y: 0, width: 600, height: 500, mode: "graphing", generation: 1)
        gv.applyPlotRectReport(staleReport)
        XCTAssertEqual(gv.cropGuideViewForTesting.frame, overlayRect)

        // Hiding guide keeps aspect preset untouched
        gv.setShowAspectGuide(false, persist: false)
        XCTAssertTrue(gv.cropGuideViewForTesting.isHidden)
        XCTAssertEqual(gv.currentAspectPresetForTesting, .ratio16x9)

        // All 6 aspect ratios: identical cropped output dimensions & pixel data whether guide is visible or hidden
        let plotW = 450, plotH = 500
        let plotRenderer = UIGraphicsImageRenderer(size: CGSize(width: plotW, height: plotH), format: {
            let f = UIGraphicsImageRendererFormat()
            f.scale = 1
            return f
        }())
        let syntheticPlot = plotRenderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: plotW, height: plotH))
            // Red cross at exact plot center to verify zero double algebra-bar offset
            UIColor.red.setFill()
            ctx.fill(CGRect(x: plotW / 2 - 4, y: plotH / 2 - 4, width: 8, height: 8))
            // Blue bar on left edge of plot area
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: plotH))
        }
        let syntheticData = try XCTUnwrap(syntheticPlot.pngData())
        let plotSize = CGSize(width: plotW, height: plotH)

        for preset in GeoGebraAspectPreset.allCases {
            let frozenNorm = GeoGebraAspectPreset.normalizedCropRect(in: plotSize, preset: preset, inset: 12)
            let resVisible = GeoGebraAspectPreset.cropExportedImage(
                syntheticPlot, rawData: syntheticData, preset: preset,
                plotSize: plotSize, viewportSize: CGSize(width: 600, height: 500),
                plotOriginInViewport: CGPoint(x: 150, y: 0), frozenNormalizedRect: frozenNorm
            )
            let resHidden = GeoGebraAspectPreset.cropExportedImage(
                syntheticPlot, rawData: syntheticData, preset: preset,
                plotSize: plotSize, viewportSize: CGSize(width: 600, height: 500),
                plotOriginInViewport: CGPoint(x: 150, y: 0), frozenNormalizedRect: frozenNorm
            )
            guard case let .success(imgA, dataA) = resVisible,
                  case let .success(imgB, dataB) = resHidden,
                  let decodedA = UIImage(data: dataA)?.cgImage,
                  let decodedB = UIImage(data: dataB)?.cgImage else {
                XCTFail("Expected crop success for \(preset)")
                return
            }
            XCTAssertEqual(imgA.cgImage?.width, decodedA.width)
            XCTAssertEqual(imgA.cgImage?.height, decodedA.height)
            XCTAssertEqual(decodedA.width, decodedB.width)
            XCTAssertEqual(decodedA.height, decodedB.height)
            XCTAssertEqual(dataA, dataB)
            if let r = preset.aspectRatio {
                let err = abs(CGFloat(decodedA.width) - CGFloat(decodedA.height) * r)
                XCTAssertLessThanOrEqual(err, max(1.0, r), "Ratio error > 1px for \(preset)")
            }
        }

        // Aspect mismatch between exported image and plot/viewport must fail explicitly (no silent wrong crop)
        let weirdImg = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 600)).image { ctx in
            UIColor.gray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 600))
        }
        let mismatch = GeoGebraAspectPreset.cropExportedImage(
            weirdImg, rawData: try XCTUnwrap(weirdImg.pngData()), preset: .ratio16x9,
            plotSize: plotSize, viewportSize: CGSize(width: 600, height: 500),
            plotOriginInViewport: CGPoint(x: 150, y: 0),
            frozenNormalizedRect: GeoGebraAspectPreset.normalizedCropRect(in: plotSize, preset: .ratio16x9)
        )
        if case .mappingMismatch = mismatch {
            // expected
        } else {
            XCTFail("Expected .mappingMismatch when exported image aspect matches neither plot nor viewport")
        }
    }

    func testLatestColdCardAndRotation() throws {
        let geo = GeoGebraWindowView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        geo.setGeoReadyForTesting(false)
        geo.loadCardForEditing(cardID: "A", ggbBase64: "YQ==", mode: "graphing")
        geo.loadCardForEditing(cardID: "B", ggbBase64: "Yg==", mode: "3d")
        XCTAssertEqual(geo.pendingCardForTesting?.id, "B")
        XCTAssertEqual(geo.pendingCardForTesting?.mode, "3d")
        XCTAssertEqual(geo.pendingCardForTesting?.model, "Yg==")
        XCTAssertEqual(SFBrushWidthScale.precisionEraserSteps, [8, 16, 26, 40, 56])
        let old = #"{"id":"legacy","worldRect":[[100,100],[200,40]],"title":"G","expressions":[]}"#
        var graph = try JSONDecoder().decode(SFGraphCard.self, from: Data(old.utf8))
        XCTAssertEqual(graph.rotationDegrees, 0)
        graph.rotationDegrees = .infinity
        XCTAssertEqual(graph.rotationDegrees, 0)
        graph.rotationDegrees = 450
        let card = OverlayCard.graph(graph)
        let copy = WorkspaceOverlayStore.cloneCard(card, offsetBy: 0)
        XCTAssertEqual(copy.rotationDegrees, 90)
        XCTAssertEqual(try JSONDecoder().decode(OverlayCard.self, from: JSONEncoder().encode(copy)), copy)
        XCTAssertEqual(CanvasOverlayLayerView.snappedAngle(42).angle, 45)
        XCTAssertFalse(CanvasOverlayLayerView.snappedAngle(41).snapped)
        let layer = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 600, height: 500))
        layer.editingCards = true
        layer.display([card])
        layer.position(worldToScreen: { $0 }, scale: 1)
        XCTAssertFalse(layer.handleCanvasTapIfNeeded(at: CGPoint(x: 115, y: 120)))
        XCTAssertTrue(layer.handleCanvasTapIfNeeded(at: CGPoint(x: 200, y: 180)))
        XCTAssertEqual(layer.selectedCardIndex, 0)
        let handle = try XCTUnwrap(layer.subviews.first { $0.accessibilityLabel == "旋转卡片，双击复位" } as? UIButton)
        XCTAssertFalse(handle.isHidden)
        XCTAssertTrue(handle.isPointerInteractionEnabled)
        XCTAssertNotNil(handle.pointerStyleProvider)
        if #available(iOS 17.0, *) { XCTAssertNil(handle.hoverStyle) }
        var updated: OverlayCard?
        layer.onChange = { _, card in updated = card }
        layer.resizeCard(cornerTag: 3, phase: .began, translation: .zero)
        layer.resizeCard(cornerTag: 3, phase: .ended, translation: CGPoint(x: -20, y: 100))
        let scaled = try XCTUnwrap(updated)
        XCTAssertEqual(scaled.rotationDegrees, 90)
        XCTAssertEqual(scaled.rect.midX, 190, accuracy: 0.001)
        XCTAssertEqual(scaled.rect.midY, 170, accuracy: 0.001)
    }

    func testGeoGebraInsertNewKeepsOriginalTarget() throws {
        let geo = GeoGebraWindowView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        let header = geo.headerViewForTesting
        let insert = geo.insertButtonForTesting
        let second = try XCTUnwrap(header.subviews.first { $0.accessibilityIdentifier == "geo.insertNew" } as? UIButton)
        XCTAssertTrue(second.isHidden)
        geo.loadCardForEditing(cardID: "original", ggbBase64: "YQ==", mode: "graphing", aspectPreset: "window")
        geo.setGeoReadyForTesting(true)
        for width in [CGFloat(800), 290, 250] {
            header.frame = CGRect(x: 0, y: 0, width: width, height: 52)
            geo.layoutHeaderForTesting(shellWidth: width + 90)
            XCTAssertEqual(insert.menu?.children.map(\.title), ["更新原卡片", "重新插入为新卡片"])
            if width >= 290 {
                XCTAssertFalse(second.isHidden)
                XCTAssertLessThanOrEqual(second.frame.maxX, insert.frame.minX)
                XCTAssertLessThanOrEqual(geo.aspectButtonForTesting.frame.maxX, second.frame.minX)
                if width == 800 { XCTAssertEqual(second.configuration?.title, "另插新卡") }
                else { XCTAssertNotNil(second.configuration?.image) }
                second.sendActions(for: .touchUpInside)
                XCTAssertTrue(geo.hasPendingCardExportForTesting)
                XCTAssertNil(geo.pendingExportTargetForTesting)
            }
            insert.sendActions(for: .touchUpInside)
            XCTAssertEqual(geo.pendingExportTargetForTesting, "original")
        }
        geo.clearEditingCard()
        XCTAssertTrue(second.isHidden)
        XCTAssertNil(insert.menu)
        XCTAssertFalse(geo.hasPendingCardExportForTesting)
    }

    func testV18GeoGebraHeaderBreakpointsAndInsertButtonAppearance() throws {
        let gv = GeoGebraWindowView(frame: CGRect(x: 0, y: 0, width: 760, height: 520))
        gv.setAspectPreset(.ratio16x9, persist: false)
        let aspect = gv.aspectButtonForTesting
        let insert = gv.insertButtonForTesting

        let modes = try XCTUnwrap(gv.headerViewForTesting.subviews.first { $0.accessibilityIdentifier == "geo.mode" } as? UIButton)
        XCTAssertEqual(modes.menu?.children.map(\.title), ["函数", "几何", "3D", "经典", "CAS", "科学计算", "套件"])
        XCTAssertTrue(modes.showsMenuAsPrimaryAction)

        // Verify breakpoints 399/400, 519/520, 719/720 and header widths 289/290
        for (shellW, headerW) in [(399, 289), (399, 290), (400, 310), (519, 430), (520, 400), (719, 599), (720, 600)] as [(CGFloat, CGFloat)] {
            gv.headerViewForTesting.frame = CGRect(x: 0, y: 0, width: headerW, height: 52)
            gv.layoutHeaderForTesting(shellWidth: shellW)
            XCTAssertGreaterThanOrEqual(modes.frame.width, 32)
            if headerW == 600 {
                XCTAssertEqual(modes.configuration?.title, "函数")
                XCTAssertEqual(modes.configuration?.imagePlacement, .trailing)
                XCTAssertNotNil(modes.configuration?.image)
            }
            if let title = gv.headerViewForTesting.subviews.compactMap({ $0 as? UILabel }).first(where: { $0.text == "GeoGebra" }), !title.isHidden {
                XCTAssertGreaterThanOrEqual(title.bounds.width, min(74, title.intrinsicContentSize.width))
            }
            for case let button as UIButton in gv.headerViewForTesting.subviews where button !== modes && !button.isHidden {
                XCTAssertFalse(modes.frame.intersects(button.frame))
            }
            let shownText = aspect.configuration?.title ?? aspect.configuration?.attributedTitle.map { String($0.characters) } ?? ""
            XCTAssertTrue(shownText.contains("16:9"), "Full shortTitle must stay visible at shell=\(shellW) header=\(headerW), got '\(shownText)'")
            XCTAssertLessThanOrEqual(aspect.frame.maxX, insert.frame.minX + 0.5, "aspectBtn must not overlap insertBtn at shell=\(shellW) header=\(headerW)")
            XCTAssertLessThanOrEqual(insert.frame.maxX, headerW, "insertBtn must fit inside header at shell=\(shellW) header=\(headerW)")
            XCTAssertEqual(aspect.titleLabel?.numberOfLines, 1)
        }

        // Insert button color: Light #1D273B, Dark SFDesignTokens.brandAccent
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let hostWindow = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let hostVC = UIViewController()
        hostWindow.rootViewController = hostVC
        hostWindow.isHidden = false
        defer { hostWindow.isHidden = true }
        hostVC.view.addSubview(gv)

        hostWindow.overrideUserInterfaceStyle = .light
        gv.overrideUserInterfaceStyle = .light
        if #available(iOS 17.0, *) {
            hostWindow.updateTraitsIfNeeded()
            gv.updateTraitsIfNeeded()
        }
        gv.headerViewForTesting.frame = CGRect(x: 0, y: 0, width: 600, height: 52)
        gv.layoutHeaderForTesting(shellWidth: 720)
        hostWindow.layoutIfNeeded()
        var lr: CGFloat = 0, lg: CGFloat = 0, lb: CGFloat = 0, la: CGFloat = 0
        insert.configuration?.baseBackgroundColor?.resolvedColor(with: gv.traitCollection).getRed(&lr, green: &lg, blue: &lb, alpha: &la)
        XCTAssertEqual(lr, 0x1D / 255.0, accuracy: 0.02)
        XCTAssertEqual(lg, 0x27 / 255.0, accuracy: 0.02)
        XCTAssertEqual(lb, 0x3B / 255.0, accuracy: 0.02)

        hostWindow.overrideUserInterfaceStyle = .dark
        gv.overrideUserInterfaceStyle = .dark
        if #available(iOS 17.0, *) {
            hostWindow.updateTraitsIfNeeded()
            gv.updateTraitsIfNeeded()
        }
        hostWindow.layoutIfNeeded()
        var dr: CGFloat = 0, dg: CGFloat = 0, db: CGFloat = 0, da: CGFloat = 0
        var er: CGFloat = 0, eg: CGFloat = 0, eb: CGFloat = 0, ea: CGFloat = 0
        insert.configuration?.baseBackgroundColor?.resolvedColor(with: gv.traitCollection).getRed(&dr, green: &dg, blue: &db, alpha: &da)
        SFDesignTokens.brandAccent.resolvedColor(with: gv.traitCollection).getRed(&er, green: &eg, blue: &eb, alpha: &ea)
        XCTAssertEqual(dr, er, accuracy: 0.02)
        XCTAssertEqual(dg, eg, accuracy: 0.02)
        XCTAssertEqual(db, eb, accuracy: 0.02)
        gv.removeFromSuperview()
    }

    func testResourceCenterReloadContentReflectsCreateSoftDeleteAndRestore() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sf-rc-sync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let lib = NotebookLibraryStore(rootURL: tmp.appendingPathComponent("library", isDirectory: true))
        let wal = WALNotebookStore(documentsRoot: tmp.appendingPathComponent("wal", isDirectory: true))
        let suiteName = "sf.test.rc.trash.\(UUID().uuidString)"
        let testDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { testDefaults.removePersistentDomain(forName: suiteName) }
        let trash = TrashStore(rootURL: tmp.appendingPathComponent("trash", isDirectory: true), defaults: testDefaults)

        let rc = ResourceCenterViewController()
        rc.isEmbedded = true
        rc.library = lib
        rc.isNotebookTrashed = { trash.isNotebookTrashed($0) }
        rc.trashCount = trash.activeCount()
        // Safe to call before view is loaded.
        rc.reloadContent()

        rc.loadViewIfNeeded()
        rc.view.frame = CGRect(x: 0, y: 0, width: 420, height: 640)
        rc.view.layoutIfNeeded()

        let baseCount = lib.loadNotebooks().count

        // 1. Create notebook -> reloadContent reflects +1 and new title.
        let created = lib.createNotebook(title: "立体几何专题", subject: "数学")
        rc.reloadContent()
        XCTAssertTrue(descendants(rc.view).compactMap { $0 as? UILabel }.contains { $0.text == "最近 · \(baseCount + 1)" })
        XCTAssertTrue(descendants(rc.view).compactMap { $0 as? UILabel }.contains { $0.text == "立体几何专题" })

        // 2. Soft-delete -> card disappears and trash badge updates to 1.
        let delRes = trash.softDeleteNotebook(meta: created, library: lib, deviceID: "test-device")
        guard case .success(let trashedItem) = delRes else {
            XCTFail("Expected softDeleteNotebook success")
            return
        }
        rc.trashCount = trash.activeCount()
        rc.reloadContent()
        XCTAssertTrue(descendants(rc.view).compactMap { $0 as? UILabel }.contains { $0.text == "最近 · \(baseCount)" })
        XCTAssertFalse(descendants(rc.view).compactMap { $0 as? UILabel }.contains { $0.text == "立体几何专题" })
        XCTAssertTrue(descendants(rc.view).compactMap { $0 as? UIButton }.contains { ($0.title(for: .normal) ?? "").contains("回收站 1") })

        // 3. Restore -> card returns and trash count drops back to 0.
        let restoreRes = trash.restoreNotebook(deleteID: trashedItem.deleteID, library: lib, walStore: wal, deviceID: "test-device")
        guard case .success = restoreRes else {
            XCTFail("Expected restoreNotebook success")
            return
        }
        rc.trashCount = trash.activeCount()
        rc.reloadContent()
        XCTAssertTrue(descendants(rc.view).compactMap { $0 as? UILabel }.contains { $0.text == "最近 · \(baseCount + 1)" })
        XCTAssertTrue(descendants(rc.view).compactMap { $0 as? UILabel }.contains { $0.text == "立体几何专题" })
        XCTAssertFalse(descendants(rc.view).compactMap { $0 as? UIButton }.contains { ($0.title(for: .normal) ?? "").contains("回收站 1") })
    }

    func testQuickActionWheelOuterButtonCollapseNeverDoubleHides() {
        let savedPinned = SFQuickToolsPreferences.isPinned()
        let savedShowOuter = SFQuickToolsPreferences.showOuterTools()
        let savedSlots = SFQuickToolsPreferences.dualSlots()
        SFQuickToolsPreferences.setPinned(false)
        SFQuickToolsPreferences.setShowOuterTools(true)
        var slots = savedSlots
        if slots.isEmpty { slots = Array(repeating: nil, count: 9) }
        slots[0] = .image
        SFQuickToolsPreferences.setDualSlots(slots)
        defer {
            SFQuickToolsPreferences.setPinned(savedPinned)
            SFQuickToolsPreferences.setShowOuterTools(savedShowOuter)
            SFQuickToolsPreferences.setDualSlots(savedSlots)
        }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        let quickWheel = QuickActionWheelView(frame: CGRect(x: 828, y: 188, width: 196, height: 392))
        let collapsedTab = SFQuickToolsCollapsedTabView(frame: CGRect(x: 980, y: 340, width: 44, height: 88))
        window.addSubview(quickWheel)
        window.addSubview(collapsedTab)
        window.makeKeyAndVisible()

        quickWheel.reloadPreferences()
        quickWheel.setExpanded(true, animated: false)
        collapsedTab.isHidden = true
        quickWheel.layoutIfNeeded()

        var actionFired = false
        let collapsedExp = expectation(description: "onCollapseRequested fires after collapse animation finishes")
        quickWheel.onToolAction = { tool in
            if tool == .image { actionFired = true }
        }
        quickWheel.onCollapseRequested = {
            XCTAssertFalse(quickWheel.isCollapsingAnimation, "Collapse callback must fire only after animation finishes")
            let expanded = quickWheel.isExpanded
            quickWheel.isHidden = !expanded
            collapsedTab.isHidden = expanded
            XCTAssertNotEqual(quickWheel.isHidden, collapsedTab.isHidden, "quickWheel and quickCollapsedTab must never both be hidden")
            XCTAssertTrue(quickWheel.isHidden)
            XCTAssertFalse(collapsedTab.isHidden)
            collapsedExp.fulfill()
        }

        let imageBtn = descendants(quickWheel).compactMap { $0 as? UIButton }.first {
            $0.accessibilityLabel == SFQuickToolID.image.displayName
        }
        XCTAssertNotNil(imageBtn)
        imageBtn?.sendActions(for: .touchUpInside)
        XCTAssertTrue(actionFired)

        wait(for: [collapsedExp], timeout: 5.0)
        quickWheel.removeFromSuperview()
        collapsedTab.removeFromSuperview()
    }

    func testPythonCardUpdatedTwice() throws {
        let rect = CGRect(x: 20, y: 20, width: 200, height: 120)
        let initial = SFFormulaItem(worldRect: rect, latex: "x", pythonSource: "x")
        var cards: [OverlayCard] = [.formula(initial)]
        var expected: OverlayCard = cards[0]

        // First update succeeds and refreshes expected card from committed storage.
        let firstIdx = try XCTUnwrap(WorkspaceViewController.resolvePythonCardUpdateTarget(
            originNotebookId: "nb-1",
            currentNotebookId: "nb-1",
            originPageId: "pg-1",
            currentPageId: "pg-1",
            targetCardID: initial.id,
            expectedCard: expected,
            cards: cards
        ))
        var updated1 = initial
        updated1.latex = "x^{2}"
        updated1.pythonSource = "x**2"
        cards[firstIdx] = .formula(updated1)
        expected = cards[firstIdx]

        // Second consecutive update in the same floating window must still succeed.
        let secondIdx = WorkspaceViewController.resolvePythonCardUpdateTarget(
            originNotebookId: "nb-1",
            currentNotebookId: "nb-1",
            originPageId: "pg-1",
            currentPageId: "pg-1",
            targetCardID: initial.id,
            expectedCard: expected,
            cards: cards
        )
        XCTAssertEqual(secondIdx, 0)

        // Switching page must block updating the old card.
        XCTAssertNil(WorkspaceViewController.resolvePythonCardUpdateTarget(
            originNotebookId: "nb-1",
            currentNotebookId: "nb-1",
            originPageId: "pg-1",
            currentPageId: "pg-2",
            targetCardID: initial.id,
            expectedCard: expected,
            cards: cards
        ))
    }

    func testOCRReplacementAndInsertShareOnePendingCommit() throws {
        let vc = OCRResultViewController(sourceImage: UIImage(), mode: .formula)
        vc.isEmbedded = true
        var callback: ((Bool) -> Void)?
        var closes = 0
        vc.onClosePanel = { closes += 1 }
        vc.onReplaceFormula = { _, completion in callback = completion }
        vc.onCommitFormula = { _, _ in XCTFail("Already replacing") }
        vc.loadViewIfNeeded()
        vc.canReplaceOriginal = true
        let views = descendants(vc.view)
        let field = try XCTUnwrap(views.compactMap { $0 as? UITextView }.first { $0.accessibilityLabel == "识别结果，可编辑" })
        field.text = "x"
        let insert = try XCTUnwrap(views.compactMap { $0 as? UIButton }.first { $0.configuration?.title == "插入公式" })
        let replace = vc.altInsertButtonForTesting
        XCTAssertTrue(replace.isEnabled)
        replace.sendActions(for: .touchUpInside)
        XCTAssertFalse(insert.isEnabled)
        XCTAssertFalse(replace.isEnabled)
        insert.sendActions(for: .touchUpInside)
        let complete = try XCTUnwrap(callback)
        complete(false)
        complete(true)
        XCTAssertEqual(closes, 0)
        XCTAssertTrue(insert.isEnabled)
        XCTAssertTrue(replace.isEnabled)
        XCTAssertEqual(field.text, "x")
    }

    func testOCRInsertFailureKeepsResult() throws {
        let img = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        let vc = OCRResultViewController(sourceImage: img, mode: .formula)
        vc.isEmbedded = true
        var closed = false
        var attempted = false
        vc.onClosePanel = { closed = true }
        vc.onCommitFormula = { _, completion in
            attempted = true
            completion(false)
        }
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 320, height: 540)
        vc.view.layoutIfNeeded()

        let views = descendants(vc.view)
        let field = try XCTUnwrap(views.compactMap { $0 as? UITextView }.first { $0.accessibilityLabel == "识别结果，可编辑" })
        field.text = "x^2 + 1"
        let insertBtn = try XCTUnwrap(views.compactMap { $0 as? UIButton }.first { $0.configuration?.title == "插入公式" })
        insertBtn.sendActions(for: .touchUpInside)

        XCTAssertTrue(attempted)
        XCTAssertFalse(closed, "OCR panel must stay open when async commit fails")
        XCTAssertEqual(field.text, "x^2 + 1")
        XCTAssertTrue(insertBtn.isEnabled)
    }

    private func attachPreview(_ view: UIView, name: String) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
