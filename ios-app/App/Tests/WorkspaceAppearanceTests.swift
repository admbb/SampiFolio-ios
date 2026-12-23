import UIKit
import XCTest
import SFUIKitDesign
import SFModel
import SFMediaWindowFeature
import SFAIFeature
@testable import SampiFolioApp

@MainActor
final class WorkspaceAppearanceTests: XCTestCase {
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
                    let columns = descendants(controller.view).first { $0.accessibilityIdentifier == "hub.columns" } as? UIStackView
                    XCTAssertEqual(columns?.axis, width == 810 ? .horizontal : .vertical)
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
                let modes = try XCTUnwrap(controls.compactMap { $0 as? UISegmentedControl }.first)
                XCTAssertEqual(modes.isHidden, dark)
                XCTAssertGreaterThanOrEqual(insert.bounds.width, dark ? 36 : 44)
                for _ in 0..<150 {
                    if insert.isEnabled { break }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                XCTAssertTrue(insert.isEnabled, "GeoGebra did not signal offline readiness")
                try await Task.sleep(nanoseconds: 700_000_000)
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
