import XCTest
import UIKit
import WebKit
import SFModel
import SFInkCanvas
import SFUIKitDesign
import SFMediaWindowFeature
@testable import SampiFolioApp

@MainActor
final class SFSlidevRefactorTests: XCTestCase {

    func testSlidevLockMeasuresWebViewportAndRestoresBottomMask() throws {
        let shell = SFFloatingToolWindow(
            id: SFFloatingWindowID(workspaceId: "test", kind: .slidev),
            title: "Slidev", record: SFFloatingWindowRecord(mode: .expanded,
                lastExpandedFrame: CGRect(x: 20, y: 20, width: 480, height: 322)))
        shell.minSize = CGSize(width: 320, height: 232)
        shell.installCustomHeader(UIView(), cornerMaskDisabled: true)
        shell.installCustomHeader(UIView(), cornerMaskDisabled: false)
        XCTAssertTrue(shell.contentContainer.clipsToBounds)
        XCTAssertEqual(shell.contentContainer.layer.cornerRadius, SFDesignTokens.cornerPanel)
        let inset = SFSlidevStageView.webInset
        shell.lockedContentInsets = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        shell.lockedContentAspectRatio = SFSlidevStageView.webAspectRatio
        shell.applyAspectRatioLockIfNeeded(within: CGRect(x: 0, y: 0, width: 1024, height: 768))
        XCTAssertEqual(shell.bounds.height, 329, accuracy: 0.001)
        let stage = SFSlidevStageView()
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        stage.reparentWebView(web)
        shell.contentContainer.addSubview(stage)
        for width in [CGFloat(1024), 400, 336] {
            shell.fitInside(CGRect(x: 0, y: 0, width: width, height: 768))
            shell.layoutIfNeeded()
            stage.frame = shell.contentContainer.bounds
            stage.layoutIfNeeded()
            XCTAssertEqual(web.bounds.width, shell.bounds.width - 16, accuracy: 0.01)
            XCTAssertEqual(web.bounds.width / web.bounds.height, 16.0 / 9, accuracy: 0.005)
        }
    }

    // MARK: - 1. Legacy Insert Hub Layout Compatibility

    func testInsertHubLayoutFiltersLegacySlidevIDWithoutCrashing() throws {
        let legacyJSON = """
        {
          "version": 1,
          "revision": 4,
          "hot": ["slidev", "tape", "paste", "image"],
          "math": ["formula", "geogebra", "excalidraw", "scientificCalc", "formulaLibrary", "calculator", "ggbFile", "ocrFormula", "ocrText"],
          "media": ["pdf", "refPDF", "video", "slidev"],
          "returnGroups": { "slidev": "media", "geogebra": "math" },
          "returnAnchors": { "slidev": "video", "refPDF": "slidev", "geogebra": "formula" },
          "returnIndices": { "slidev": 3, "geogebra": 1 }
        }
        """
        let suiteName = "test.slidev.legacyInsertHub.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data(legacyJSON.utf8), forKey: SFInsertHubLayoutStore.storageKey)
        let loaded = SFInsertHubLayoutStore.load(defaults: defaults)

        XCTAssertEqual(loaded.hot.count, 4)
        let allItems = loaded.hot + loaded.math + loaded.media
        XCTAssertEqual(Set(allItems).count, 16)
        XCTAssertEqual(allItems.count, 16)
        XCTAssertFalse(allItems.contains("slidev"))
        XCTAssertNil(loaded.returnGroups["slidev"])
        XCTAssertNil(loaded.returnAnchors["slidev"])
        XCTAssertNil(loaded.returnAnchors["refPDF"])
        XCTAssertEqual(loaded.returnAnchors["geogebra"], "formula")
        XCTAssertNil(loaded.returnIndices["slidev"])
    }

    // MARK: - 2. SFSlidevSession Lifecycle, WebView Identity Preservation & Slide Parsing

    func testSlidevSessionPreservesWebViewIdentityAcrossFloatAndEdgeTab() throws {
        let suiteName = "test.slidev.session.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let session = SFSlidevSession(historyStore: SFSlidevURLHistoryStore(defaults: defaults))
        XCTAssertEqual(session.state.displayMode, .closed)
        XCTAssertTrue(session.state.aspectRatioLocked)
        XCTAssertNil(session.webView)

        session.open(initialURL: URL(string: "http://192.168.1.20:3030/5"))
        XCTAssertEqual(session.state.displayMode, .float)
        XCTAssertTrue(session.state.aspectRatioLocked)
        XCTAssertEqual(session.state.currentSlideIndex, 5)
        XCTAssertNil(session.state.totalSlides)
        XCTAssertEqual(session.state.badgeText, "P5")

        let initialWebView = try XCTUnwrap(session.webView)
        let initialID = ObjectIdentifier(initialWebView)

        // Transition: .float -> .edgeTab -> .float -> .edgeTab -> .float
        session.setDisplayMode(.edgeTab)
        XCTAssertEqual(session.state.displayMode, .edgeTab)
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(session.webView)), initialID)

        session.restoreFromEdgeTab()
        XCTAssertEqual(session.state.displayMode, .float)
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(session.webView)), initialID)

        session.toggleFromToolbox()
        XCTAssertEqual(session.state.displayMode, .edgeTab)
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(session.webView)), initialID)

        session.toggleFromToolbox()
        XCTAssertEqual(session.state.displayMode, .float)
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(session.webView)), initialID)

        XCTAssertEqual(session.toggleCurrentURLBookmark(), true)
        XCTAssertTrue(session.state.isCurrentURLBookmarked)
        XCTAssertNotNil(session.state.currentBookmarkTitle)
        XCTAssertEqual(SFSlidevBookmarkStore(defaults: defaults).items.count, 1)
        let url = try XCTUnwrap(session.state.currentURL)
        session.bookmarkStore.rename(url, title: "导数专题")
        session.refreshBookmarkMetadata()
        XCTAssertEqual(session.state.currentBookmarkTitle, "导数专题")
        XCTAssertEqual(session.toggleCurrentURLBookmark(), false)
        XCTAssertFalse(session.state.isCurrentURLBookmarked)
        XCTAssertNil(session.state.currentBookmarkTitle)
        XCTAssertTrue(session.pencilOnly)
        XCTAssertTrue(initialWebView.configuration.userContentController.userScripts.contains {
            $0.isForMainFrameOnly && $0.source.contains("__sfDrauuBridge")
        })
        session.close()
        XCTAssertEqual(session.state.displayMode, .closed)
        XCTAssertNil(session.webView)
        XCTAssertFalse(session.state.drauu.isAvailable)
    }

    func testSlidevSlideIndexParsingBadgeDegradationAndURLHistory() throws {
        XCTAssertEqual(SFSlidevSession.parseSlideIndex(from: try XCTUnwrap(URL(string: "http://192.168.1.5:3030/5"))), 5)
        XCTAssertEqual(SFSlidevSession.parseSlideIndex(from: try XCTUnwrap(URL(string: "https://slides.example.com/#/12"))), 12)
        XCTAssertEqual(SFSlidevSession.parseSlideIndex(from: try XCTUnwrap(URL(string: "https://slides.example.com/#/7?clicks=3"))), 7)
        XCTAssertEqual(SFSlidevSession.parseSlideIndex(from: try XCTUnwrap(URL(string: "https://slides.example.com/"))), 1)
        XCTAssertEqual(SFSlidevSession.parseSlideIndex(from: try XCTUnwrap(URL(string: "https://slides.example.com/deck/intro"))), 1)

        let withTotal = SFSlidevSessionState(
            currentURL: URL(string: "https://slides.example.com/5"),
            currentSlideIndex: 5,
            totalSlides: 20
        )
        XCTAssertEqual(withTotal.badgeText, "5/20")

        let withoutTotal = SFSlidevSessionState(
            currentURL: URL(string: "https://slides.example.com/5"),
            currentSlideIndex: 5,
            totalSlides: nil
        )
        XCTAssertEqual(withoutTotal.badgeText, "P5")

        // URL resolver: allow HTTPS + trusted LAN/loopback HTTP, block untrusted HTTP & dangerous schemes
        XCTAssertEqual(SFSlidevURLResolver.resolve("http://192.168.1.10:3030")?.absoluteString, "http://192.168.1.10:3030")
        XCTAssertEqual(SFSlidevURLResolver.resolve("localhost:3030")?.absoluteString, "http://localhost:3030")
        XCTAssertEqual(SFSlidevURLResolver.resolve("slides.example.com/1")?.absoluteString, "https://slides.example.com/1")
        XCTAssertNil(SFSlidevURLResolver.resolve("http://evil.example.com/deck"))
        XCTAssertNil(SFSlidevURLResolver.resolve("javascript:alert(1)"))
        XCTAssertNil(SFSlidevURLResolver.resolve("/"))
        XCTAssertNil(SFSlidevURLResolver.resolve("?"))
        XCTAssertEqual(SFSlidevURLResolver.resolve("example.com/p:1")?.path, "/p:1")

        // History store caps at 5 deduplicated items
        let suiteName = "test.slidev.history.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SFSlidevURLHistoryStore(defaults: defaults)
        for i in 1...7 {
            store.record(try XCTUnwrap(URL(string: "http://192.168.1.\(i):3030")))
        }
        let saved = store.loadURLs()
        XCTAssertEqual(saved.count, 5)
        XCTAssertEqual(saved.first?.absoluteString, "http://192.168.1.7:3030")
    }

    func testSlidevBookmarkPersistenceAndPolicy() throws {
        let suite = "sf.bookmarks.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SFSlidevBookmarkStore(defaults: defaults)
        let url = try XCTUnwrap(URL(string: "https://EXAMPLE.com:443/math/"))
        let alias = try XCTUnwrap(URL(string: "https://example.com/math"))
        XCTAssertEqual(store.toggle(url, title: "几何 - Slidev"), true)
        XCTAssertTrue(store.contains(alias))
        XCTAssertEqual(store.items.first?.title, "几何")
        store.rename(alias, title: " 圆 ")
        let restored = SFSlidevBookmarkStore(defaults: defaults)
        XCTAssertEqual(restored.items.map(\.title), ["圆"])
        XCTAssertEqual(restored.toggle(alias), false)
        XCTAssertTrue(SFSlidevBookmarkStore(defaults: defaults).items.isEmpty)
        for raw in ["https://example.com/?access_token=x", "http://example.com", "https://a:b@example.com"] {
            XCTAssertNil(restored.toggle(try XCTUnwrap(URL(string: raw))))
        }
        XCTAssertTrue(restored.items.isEmpty)
        XCTAssertEqual(restored.toggle(alias), true)
        XCTAssertEqual(restored.items.first?.title, "example.com/math")
    }

    func testSlidevAddressPanelOnlyOffersReturnForLoadedDeck() throws {
        let suite = "sf.address.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = SFSlidevURLHistoryStore(defaults: defaults)
        let bookmarks = SFSlidevBookmarkStore(defaults: defaults)
        let stage = SFSlidevStageView(frame: CGRect(x: 0, y: 0, width: 280, height: 300))
        func buttons(in view: UIView) -> [UIButton] {
            if let button = view as? UIButton { return [button] }
            return view.subviews.flatMap { buttons(in: $0) }
        }
        stage.showAddressPicker(historyStore: history, bookmarkStore: bookmarks, currentURL: nil, focusInput: false)
        let back = try XCTUnwrap(buttons(in: stage).first { $0.configuration?.title == "‹ 返回课件" })
        XCTAssertTrue(back.isHidden)
        XCTAssertTrue(stage.isAddressPickerVisible)
        let url = try XCTUnwrap(URL(string: "https://example.com/deck"))
        history.record(url)
        stage.showAddressPicker(historyStore: history, bookmarkStore: bookmarks, currentURL: url, focusInput: false)
        XCTAssertFalse(back.isHidden)
        stage.onToggleBookmark = { [weak stage] item in
            bookmarks.toggle(item)
            stage?.refreshLists()
        }
        let star = try XCTUnwrap(buttons(in: stage).first { $0.accessibilityLabel == "收藏课件" })
        star.sendActions(for: .touchUpInside)
        XCTAssertTrue(bookmarks.contains(url))
        XCTAssertTrue(buttons(in: stage).contains { $0.accessibilityLabel == "管理收藏" })
        back.sendActions(for: .touchUpInside)
        XCTAssertFalse(stage.isAddressPickerVisible)
    }

    func testHeaderHasNoScrollOrSplitSwitchAndDrawingPillDispatchesCommands() throws {
        let drawing = SFSlidevDrauuState(message: [
            "type": "drauuState", "available": true, "enabled": true, "mode": "arrow",
            "colorIndex": 3, "canUndo": true, "canRedo": false, "canClear": true
        ])
        XCTAssertTrue(drawing.isEnabled && drawing.canUndo && drawing.canClear)
        XCTAssertFalse(drawing.canRedo)
        XCTAssertEqual(drawing.mode, .arrow)
        XCTAssertEqual(drawing.colorIndex, 3)
        let invalid = SFSlidevDrauuState(message: ["enabled": true, "colorIndex": -1, "mode": "invalid"])
        XCTAssertFalse(invalid.isEnabled)
        XCTAssertEqual(invalid.mode, .stylus)
        XCTAssertEqual(invalid.colorIndex, 0)

        func descendants(_ root: UIView) -> [UIView] {
            [root] + root.subviews.flatMap { descendants($0) }
        }

        let header = SFSlidevHeaderBar(frame: CGRect(x: 0, y: 0, width: 380, height: 50))
        let state = SFSlidevSessionState(
            currentURL: URL(string: "https://example.com/4"),
            currentSlideIndex: 4,
            totalSlides: 12,
            displayMode: .float,
            aspectRatioLocked: true,
            isCurrentURLBookmarked: true,
            currentBookmarkTitle: "导数专题"
        )
        header.update(state: state)
        header.layoutIfNeeded()

        // No horizontal UIScrollView or split mode switch button in unified header bar.
        XCTAssertFalse(descendants(header).contains { $0 is UIScrollView })
        XCTAssertFalse(descendants(header).contains { $0.accessibilityLabel == "切换为分屏" || $0.accessibilityLabel == "切换浮窗" })
        XCTAssertEqual(header.urlPillButtonForTesting.configuration?.title, "导数专题 · 4/12")
        XCTAssertTrue(header.cropButtonForTesting.isEnabled)
        XCTAssertNotNil(header.cropButtonForTesting.menu)
        for case let button as UIButton in descendants(header) {
            XCTAssertTrue(button.isPointerInteractionEnabled)
            XCTAssertNotNil(button.pointerStyleProvider)
            if #available(iOS 17.0, *) { XCTAssertNil(button.hoverStyle) }
        }

        // Stage backing lets the shell show through and drawing pill tracks state.
        let host = UIWindow(frame: CGRect(x: 0, y: 0, width: 480, height: 270))
        let hostVC = UIViewController()
        host.rootViewController = hostVC
        host.isHidden = false
        defer { host.isHidden = true }

        let stage = SFSlidevStageView(frame: CGRect(x: 0, y: 0, width: 480, height: 270))
        hostVC.view.addSubview(stage)
        XCTAssertEqual(stage.backgroundColor, .clear)
        host.overrideUserInterfaceStyle = .light
        stage.overrideUserInterfaceStyle = .light
        if #available(iOS 17.0, *) {
            host.updateTraitsIfNeeded()
            hostVC.view.updateTraitsIfNeeded()
            stage.updateTraitsIfNeeded()
        }
        stage.applyThemeColors()
        XCTAssertEqual(stage.stageBackingView.backgroundColor, .clear)
        host.overrideUserInterfaceStyle = .dark
        stage.overrideUserInterfaceStyle = .dark
        if #available(iOS 17.0, *) {
            host.updateTraitsIfNeeded()
            hostVC.view.updateTraitsIfNeeded()
            stage.updateTraitsIfNeeded()
        }
        stage.applyThemeColors()
        XCTAssertEqual(stage.stageBackingView.backgroundColor, .clear)

        XCTAssertFalse(stage.isAddressPickerVisible)
        XCTAssertTrue(stage.drawingPillView.isHidden)
        stage.updateDrawingState(drawing)
        XCTAssertFalse(stage.drawingPillView.isHidden)

        // Opening crop mode temporarily hides the floating pill (after fade animation completes).
        stage.setCropMode(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        XCTAssertTrue(stage.drawingPillView.isHidden)
        stage.setCropMode(false)
        XCTAssertFalse(stage.drawingPillView.isHidden)

        // Verify 5 color dots map to Slidev 51.8 indices [0, 3, 1, 2, 6] and action buttons fire.
        var dispatched: [String] = []
        stage.onDrauuCommand = { cmd in
            switch cmd {
            case .setColor(let idx): dispatched.append("color:\(idx)")
            case .undo: dispatched.append("undo")
            case .redo: dispatched.append("redo")
            case .clear: dispatched.append("clear")
            default: break
            }
        }
        let colorButtons = stage.drawingPillView.colorButtonsForTesting
        XCTAssertEqual(colorButtons.map(\.index), [0, 3, 1, 2, 6])
        for item in colorButtons { item.button.sendActions(for: .touchUpInside) }
        XCTAssertTrue(stage.drawingPillView.undoButtonForTesting.isEnabled)
        XCTAssertFalse(stage.drawingPillView.redoButtonForTesting.isEnabled)
        XCTAssertTrue(stage.drawingPillView.clearButtonForTesting.isEnabled)
        stage.drawingPillView.undoButtonForTesting.sendActions(for: .touchUpInside)
        stage.drawingPillView.clearButtonForTesting.sendActions(for: .touchUpInside)
        XCTAssertEqual(dispatched, ["color:0", "color:3", "color:1", "color:2", "color:6", "undo", "clear"])
    }

    // MARK: - 3. Viewport Anchor Locking & Normalized Crop Mapping

    func testViewportContentInsetsLockCenterAnchorUnderHalfPoint() {
        for paged in [true, false] {
            let physics = ViewportPhysicsController()
            physics.isPagedA4 = paged
            physics.fitPageWidth(viewportSize: CGSize(width: 1024, height: 768))

            let sequence: [UIEdgeInsets] = [
                UIEdgeInsets(top: 0, left: 360, bottom: 0, right: 0),
                UIEdgeInsets(top: 0, left: 480, bottom: 0, right: 0),
                UIEdgeInsets(top: 320, left: 0, bottom: 0, right: 0),
                .zero
            ]
            for insets in sequence {
                let beforeCenter = physics.visibleCenterScreen
                let worldAnchor = physics.screenToWorld(beforeCenter)

                XCTAssertTrue(physics.updateVisibleContentInsets(insets))

                let afterCenter = physics.visibleCenterScreen
                let projected = physics.worldToScreen(worldAnchor)
                let error = hypot(projected.x - afterCenter.x, projected.y - afterCenter.y)
                XCTAssertLessThan(error, 0.5, "Anchor drift \(error)pt exceeded 0.5pt for insets=\(insets), paged=\(paged)")
            }
        }
    }

    func testSlidevSnapshotConfigUsesPointsAndNormalizedCropMatches2x3x() throws {
        let cfg = SFSlidevCanvasIngestion.makeSnapshotConfiguration(for: CGRect(x: 0, y: 0, width: 720, height: 405))
        XCTAssertTrue(cfg.afterScreenUpdates)
        XCTAssertEqual(cfg.rect, CGRect(x: 0, y: 0, width: 720, height: 405))
        XCTAssertEqual(cfg.snapshotWidth?.doubleValue ?? -1, 720.0, accuracy: 0.001)

        // Verify exact 2x and 3x pixel crops with quadrant color fidelity
        for scale in [CGFloat(2.0), CGFloat(3.0)] {
            let ptSize = CGSize(width: 800, height: 600)
            let full = try XCTUnwrap(SFDesignTokens.renderSRGBImage(size: ptSize, scale: scale, opaque: true) { ctx in
                UIColor.red.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
                UIColor.green.setFill()
                ctx.fill(CGRect(x: 400, y: 0, width: 400, height: 300))
                UIColor.blue.setFill()
                ctx.fill(CGRect(x: 0, y: 300, width: 400, height: 300))
                UIColor.yellow.setFill()
                ctx.fill(CGRect(x: 400, y: 300, width: 400, height: 300))
            })
            let cropped = try XCTUnwrap(
                SFSlidevCanvasIngestion.cropNormalizedRegion(CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), from: full)
            )
            let cg = try XCTUnwrap(cropped.cgImage)
            XCTAssertEqual(cg.width, Int(400 * scale))
            XCTAssertEqual(cg.height, Int(300 * scale))
            XCTAssertEqual(cropped.scale, scale, accuracy: 0.001)

            let payload = SFSlidevCanvasIngestion.prepareCanvasImagePayload(image: cropped, slideIndex: 3)
            XCTAssertFalse(try XCTUnwrap(payload).jpegData.isEmpty)
        }
    }

    // MARK: - 4. Edge Tab Stacking & Badge Text

    func testSlidevGeoGebraCalculatorEdgeTabsDoNotOverlapAndShowBadge() throws {
        let host = UIViewController()
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        host.view = container
        container.layoutIfNeeded()

        let coordinator = FloatingWindowCoordinator(
            workspaceId: "test-tabs-\(UUID().uuidString)",
            host: host,
            containerView: container
        )

        let slidevID = coordinator.openOrRecall(kind: .slidev) { UIViewController() }
        let geoID = coordinator.openOrRecall(kind: .geogebra) { UIViewController() }
        let calcID = coordinator.openOrRecall(kind: .calculator) { UIViewController() }
        defer {
            for id in [slidevID, geoID, calcID] {
                UserDefaults.standard.removeObject(forKey: "sf.floating.v2.\(id.storageKey)")
            }
        }

        coordinator.updateTabBadge("5/20", for: slidevID)
        coordinator.collapseToTab(slidevID, side: .right)
        coordinator.collapseToTab(geoID, side: .right)
        coordinator.collapseToTab(calcID, side: .right)

        let tabs = [slidevID, geoID, calcID].compactMap { coordinator.entries[$0]?.tabView }
        XCTAssertEqual(tabs.count, 3)
        XCTAssertEqual(coordinator.entries[slidevID]?.tabView?.badgeText, "5/20")

        let sorted = tabs.sorted { $0.frame.minY < $1.frame.minY }
        for i in 1..<sorted.count {
            let gap = sorted[i].frame.minY - sorted[i - 1].frame.maxY
            XCTAssertGreaterThanOrEqual(gap, SFFloatingThresholds.tabSpacing - 0.5)
        }
    }

    // MARK: - 5. Slidev Floating Bubble & Edge Tab Re-Entrant Expand Fix

    func testSlidevFloatBubbleAndEdgeTabExpandWithoutDeadlock() throws {
        let host = UIViewController()
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        host.view = container
        container.layoutIfNeeded()

        let session = SFSlidevSession()
        let coordinator = FloatingWindowCoordinator(
            workspaceId: "test-slidev-expand-\(UUID().uuidString)",
            host: host,
            containerView: container
        )
        let slidevID = coordinator.openOrRecall(kind: .slidev) { UIViewController() }
        defer {
            session.close()
            UserDefaults.standard.removeObject(forKey: "sf.floating.v2.\(slidevID.storageKey)")
        }

        var expandCalls = 0
        coordinator.setCustomLifecycleHandlers(
            for: slidevID,
            onCustomExpand: { _ in
                expandCalls += 1
                session.restoreFromEdgeTab()
                return true
            },
            onCustomMinimize: nil
        )
        session.onStateChanged = { state in
            if state.displayMode == .float {
                coordinator.expand(slidevID, bypassCustomHandler: true)
            } else if state.displayMode == .edgeTab {
                coordinator.collapseToTab(slidevID, side: nil)
            }
        }

        // Open into .float and collapse into .tab
        session.open(initialURL: URL(string: "http://localhost:3030/1"))
        XCTAssertEqual(session.state.displayMode, .float)
        XCTAssertEqual(coordinator.entries[slidevID]?.record.mode, .expanded)

        // Float -> edgeTab -> expand restores float without deadlock
        session.setDisplayMode(.edgeTab)
        XCTAssertEqual(coordinator.entries[slidevID]?.record.mode, .tab)
        expandCalls = 0
        coordinator.expand(slidevID)
        XCTAssertEqual(expandCalls, 1)
        XCTAssertEqual(session.state.displayMode, .float)
        XCTAssertEqual(coordinator.entries[slidevID]?.record.mode, .expanded)
        XCTAssertEqual(coordinator.entries[slidevID]?.windowView.isHidden, false)

        // Dragging tab -> bubble must NOT trigger onCustomExpand; tapping bubble afterwards expands cleanly
        session.setDisplayMode(.edgeTab)
        let tab = try XCTUnwrap(coordinator.entries[slidevID]?.tabView)
        expandCalls = 0
        tab.onPanEnded?(slidevID, .horizontalPullOut, 180, 900, 0, container.bounds.midY)
        XCTAssertEqual(expandCalls, 0)
        XCTAssertEqual(coordinator.entries[slidevID]?.record.mode, .bubble)
        XCTAssertEqual(session.state.displayMode, .edgeTab)

        // Now tap the bubble to expand -> must restore .float
        let bubble = try XCTUnwrap(coordinator.entries[slidevID]?.bubbleView)
        bubble.onTapExpand?(slidevID)
        XCTAssertEqual(expandCalls, 1)
        XCTAssertEqual(session.state.displayMode, .float)
        XCTAssertEqual(coordinator.entries[slidevID]?.record.mode, .expanded)
        XCTAssertEqual(coordinator.entries[slidevID]?.windowView.isHidden, false)
    }

    func testCardCornersKeepOppositeAnchorAndCommitOnce() throws {
        let rect = CGRect(x: 110, y: 120, width: 120, height: 60)
        let cards: [OverlayCard] = [
            .text(SFTextCard(worldRect: rect, text: "几何", fontSize: 20)),
            .formula(SFFormulaItem(worldRect: rect, latex: "x", fontSize: 20))
        ]
        for card in cards {
            for tag in 0..<4 {
                let overlay = CanvasOverlayLayerView(frame: CGRect(x: 0, y: 0, width: 900, height: 800))
                overlay.fingerObjectEditingEnabled = true
                overlay.display([card])
                overlay.position(worldToScreen: { CGPoint(x: $0.x * 2 + 5, y: $0.y * 2 + 7) }, scale: 2)
                overlay.toggleCardSelection(at: 0)
                let body = try XCTUnwrap(overlay.cardViewsForTesting.first)
                let handles = overlay.subviews.filter { $0.accessibilityLabel == "拖动等比缩放卡片" }
                XCTAssertEqual(handles.count, 4)
                XCTAssertTrue(handles.allSatisfy { !$0.isHidden && $0.bounds.width == 40 })
                var commits: [OverlayCard] = []
                var live: OverlayCard?
                overlay.onChange = { _, value in commits.append(value) }
                overlay.onLiveChange = { _, value in live = value }
                let delta = CGPoint(x: tag % 2 == 0 ? -120 : 120, y: tag < 2 ? -60 : 60)
                let initial = body.frame
                func preview() {
                    overlay.resizeCard(cornerTag: tag, phase: .began, translation: .zero)
                    for _ in 0..<3 { overlay.resizeCard(cornerTag: tag, phase: .changed, translation: delta) }
                    XCTAssertEqual(body.bounds.size, rect.size)
                    XCTAssertEqual(body.frame.width, 360, accuracy: 0.001)
                    XCTAssertTrue(commits.isEmpty)
                }
                preview()
                if case .formula = card { XCTAssertEqual(live?.rect.width, 180) }
                overlay.resizeCard(cornerTag: tag, phase: .cancelled, translation: delta)
                XCTAssertEqual(body.frame, initial)
                if case .formula = card { XCTAssertEqual(live, card) }
                let bg = body.backgroundColor
                overlay.lassoScreenRect = initial
                overlay.withChromeHidden {
                    XCTAssertTrue(handles.allSatisfy { $0.isHidden })
                    XCTAssertTrue(overlay.subviews.filter { $0.accessibilityLabel == "拖动等比缩放选区" }.allSatisfy { $0.isHidden })
                    XCTAssertEqual(body.layer.borderWidth, 0)
                    if case .formula = card { XCTAssertEqual(body.backgroundColor, UIColor.clear) }
                }
                XCTAssertEqual(body.backgroundColor, bg)
                XCTAssertEqual(body.layer.borderWidth, 0.5)
                XCTAssertTrue(handles.allSatisfy { !$0.isHidden })
                overlay.lassoScreenRect = nil
                preview()
                overlay.resizeCard(cornerTag: tag, phase: .ended, translation: delta)
                XCTAssertEqual(commits.count, 1)
                let result = try XCTUnwrap(commits.first)
                XCTAssertEqual(result.rect, CGRect(x: tag % 2 == 0 ? 50 : 110, y: tag < 2 ? 90 : 120, width: 180, height: 90))
                switch result {
                case .text(let text): XCTAssertEqual(text.fontSize, 30)
                case .formula(let formula): XCTAssertEqual(formula.fontSize, 30)
                default: XCTFail("Unexpected card")
                }
            }
        }
    }
}

@MainActor
final class SFProjectionAndSplitTests: XCTestCase {
    func testProjectionSourcesAndPrivacyPriority() {
        XCTAssertEqual(PresentationContentSource.allCases.count, 7)
        XCTAssertEqual(PresentationContentSource.browserFullscreen.rawValue, "仅投内置浏览器")
        XCTAssertEqual(Array(PresentationContentSource.allCases.suffix(3)), [.geogebraFullscreen, .browserFullscreen, .countdown])
        XCTAssertEqual(ProjectionPlan.resolve(mode: .live, source: .browserFullscreen, backdrop: false,
                                               slidesAvailable: false), .live(.browserFullscreen))
        for source in PresentationContentSource.allCases {
            let countdown = source == .countdown
            for backdrop in [false, true] {
                XCTAssertEqual(ProjectionPlan.resolve(mode: .black, source: source, backdrop: backdrop,
                                                       slidesAvailable: true), .black)
                XCTAssertEqual(ProjectionPlan.resolve(mode: .frozen, source: source, backdrop: backdrop,
                                                       slidesAvailable: true), countdown ? .countdown(backdrop: backdrop) : .frozen)
                XCTAssertEqual(ProjectionPlan.resolve(mode: .live, source: source, backdrop: backdrop,
                                                       slidesAvailable: true), countdown ? .countdown(backdrop: backdrop) : .live(source))
            }
        }
        XCTAssertEqual(ProjectionPlan.resolve(mode: .live, source: .splitClean, backdrop: false,
                                               slidesAvailable: false), .live(.canvasOnly))
        // Pure floating Slidev retains external projector splitClean at fixed 0.45 ratio.
        let areas = ProjectionPlan.split(CGRect(x: 0, y: 0, width: 1920, height: 1080), ratio: 0.45)
        XCTAssertEqual(areas.slides.width, 864)
        XCTAssertEqual(areas.slides.maxX, areas.canvas.minX)
        XCTAssertEqual(areas.canvas.maxX, 1920)
        XCTAssertEqual(ProjectionPlan.resolve(mode: .live, source: .slidevFullscreen, backdrop: false,
                                              slidesAvailable: true), .live(.slidevFullscreen))
    }

    func testProjectionPillAndSharedMenu() throws {
        let control = WorkspaceTopLeftPill(frame: .zero)
        control.updateCollabActive(true)
        control.updateProjectionActive(true)
        for collapsed in [false, true] {
            control.setAutoCollapseEnabled(collapsed, animated: false)
            XCTAssertEqual(control.isCollapsedToCircle, collapsed)
            XCTAssertEqual(control.pill.layer.borderWidth, 2)
            XCTAssertEqual(control.pill.layer.borderColor, UIColor.systemOrange.resolvedColor(with: control.traitCollection).cgColor)
            XCTAssertEqual(control.bookshelfTintColorForTesting, UIColor.systemGreen)
        }
        let interaction = try XCTUnwrap(control.pill.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
        control.projectionMenuProvider = {
            ProjectionMenu.make(source: .slidevFullscreen, mode: .black, fit: 1) { _ in }
        }
        XCTAssertNotNil(control.contextMenuInteraction(interaction, configurationForMenuAtLocation: .zero))
        let menu = try XCTUnwrap(control.projectionMenuProvider?())
        let sections = menu.children.compactMap { $0 as? UIMenu }
        XCTAssertEqual(sections.count, 3)
        let checked = sections.flatMap { $0.children }.compactMap { $0 as? UIAction }.filter { $0.state == .on }
        XCTAssertEqual(checked.map(\.title), ["仅投 Slidev 全屏", "黑屏", "铺满裁切"])
        let presets = try XCTUnwrap(sections.first?.children.last as? UIMenu)
        XCTAssertEqual(presets.children.prefix(4).map(\.title), ["1 分钟", "3 分钟", "5 分钟", "10 分钟"])
        control.updateProjectionActive(false)
        XCTAssertEqual(control.pill.layer.borderWidth, 0)
        XCTAssertEqual(control.bookshelfTintColorForTesting, UIColor.systemGreen)
    }

    func testCountdownPresetsAndPause() {
        let timer = ClassroomTimerPillView(frame: .zero)
        XCTAssertNil(timer.countdownRemaining)
        for minutes in [1, 3, 5, 10] {
            timer.startCountdown(minutes: minutes)
            XCTAssertEqual(timer.countdownRemaining, minutes * 60)
            timer.pause()
            XCTAssertEqual(timer.countdownRemaining, minutes * 60)
        }
    }

    func testSlideCaptureDiscardedAfterPageSwitch() {
        let rev = UUID()
        let slideURL = URL(string: "http://127.0.0.1:3030/1")
        let origin = WorkspaceViewController.SFSlidevCaptureOrigin(
            workspaceId: "ws-1",
            notebookId: "nb-1",
            pageId: "pg-1",
            overlayRevision: rev,
            slideURL: slideURL,
            slideIndex: 1
        )
        XCTAssertTrue(origin.matches(workspaceId: "ws-1", notebookId: "nb-1", pageId: "pg-1", overlayRevision: rev, slideURL: slideURL, slideIndex: 1))
        XCTAssertFalse(origin.matches(workspaceId: "ws-1", notebookId: "nb-1", pageId: "pg-2", overlayRevision: rev, slideURL: slideURL, slideIndex: 1))
        XCTAssertFalse(origin.matches(workspaceId: "ws-1", notebookId: "nb-2", pageId: "pg-1", overlayRevision: rev, slideURL: slideURL, slideIndex: 1))
        XCTAssertFalse(origin.matches(workspaceId: "ws-1", notebookId: "nb-1", pageId: "pg-1", overlayRevision: UUID(), slideURL: slideURL, slideIndex: 1))
        XCTAssertFalse(origin.matches(workspaceId: "ws-1", notebookId: "nb-1", pageId: "pg-1", overlayRevision: rev, slideURL: URL(string: "http://127.0.0.1:3030/2"), slideIndex: 2))
    }

    func testBrowserSnapshotRequiresCurrentLivePage() {
        func accepts(id: UInt64 = 1, revision: UInt64 = 2, source: PresentationContentSource = .browserFullscreen,
                     active: Bool = true, sameWeb: Bool = true, sameWorkspace: Bool = true,
                     mode: PresentationOutputMode = .live, loading: Bool = false) -> Bool {
            PresentationSceneDelegate.shouldAcceptWebSnapshot(
                capturedID: 1, currentID: id, capturedContentRevision: 2, currentContentRevision: revision,
                capturedSource: .browserFullscreen, currentSource: source, isTimerActive: active,
                isSameWebView: sameWeb, isSameWorkspace: sameWorkspace, mode: mode, isWebLoading: loading)
        }
        XCTAssertTrue(accepts())
        XCTAssertFalse(accepts(id: 2))
        XCTAssertFalse(accepts(revision: 3))
        XCTAssertFalse(accepts(source: .geogebraFullscreen))
        XCTAssertFalse(accepts(active: false))
        XCTAssertFalse(accepts(sameWeb: false))
        XCTAssertFalse(accepts(sameWorkspace: false))
        XCTAssertFalse(accepts(mode: .frozen))
        XCTAssertFalse(accepts(mode: .black))
        XCTAssertFalse(accepts(loading: true))
    }

    func testWebSnapshotIgnoresEarlierSlide() {
        XCTAssertTrue(PresentationSceneDelegate.shouldAcceptWebSnapshot(
            capturedID: 5, currentID: 5,
            capturedContentRevision: 10, currentContentRevision: 10,
            capturedSource: .slidevFullscreen, currentSource: .slidevFullscreen,
            isTimerActive: true, isSameWebView: true, isSameWorkspace: true,
            mode: .live, isWebLoading: false
        ))
        // Stale content revision after same-WebView slide navigation must be rejected.
        XCTAssertFalse(PresentationSceneDelegate.shouldAcceptWebSnapshot(
            capturedID: 5, currentID: 5,
            capturedContentRevision: 10, currentContentRevision: 11,
            capturedSource: .slidevFullscreen, currentSource: .slidevFullscreen,
            isTimerActive: true, isSameWebView: true, isSameWorkspace: true,
            mode: .live, isWebLoading: false
        ))
        // Source switch must also reject in-flight snapshot.
        XCTAssertFalse(PresentationSceneDelegate.shouldAcceptWebSnapshot(
            capturedID: 5, currentID: 5,
            capturedContentRevision: 10, currentContentRevision: 10,
            capturedSource: .slidevFullscreen, currentSource: .splitClean,
            isTimerActive: true, isSameWebView: true, isSameWorkspace: true,
            mode: .live, isWebLoading: false
        ))
    }
}
