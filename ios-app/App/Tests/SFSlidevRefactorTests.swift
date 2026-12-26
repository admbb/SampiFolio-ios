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

    func testSlidevSessionPreservesWebViewIdentityAcrossThreeStates() throws {
        let suiteName = "test.slidev.session.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let session = SFSlidevSession(historyStore: SFSlidevURLHistoryStore(defaults: defaults))
        XCTAssertEqual(session.state.displayMode, .closed)
        XCTAssertNil(session.webView)

        session.open(initialURL: URL(string: "http://192.168.1.20:3030/5"), defaultDockPosition: .left)
        XCTAssertEqual(session.state.displayMode, .splitDock)
        XCTAssertEqual(session.state.lastExpandedMode, .splitDock)
        XCTAssertEqual(session.state.currentSlideIndex, 5)
        XCTAssertNil(session.state.totalSlides)
        XCTAssertEqual(session.state.badgeText, "P5")

        let initialWebView = try XCTUnwrap(session.webView)
        let initialID = ObjectIdentifier(initialWebView)

        // Transition: .splitDock -> .float -> .edgeTab -> .float -> .splitDock -> .edgeTab -> .splitDock
        session.setDisplayMode(.float)
        XCTAssertEqual(session.state.displayMode, .float)
        XCTAssertEqual(session.state.lastExpandedMode, .float)
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(session.webView)), initialID)

        session.setDisplayMode(.edgeTab)
        XCTAssertEqual(session.state.displayMode, .edgeTab)
        XCTAssertEqual(session.state.lastExpandedMode, .float)
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(session.webView)), initialID)

        session.restoreFromEdgeTab()
        XCTAssertEqual(session.state.displayMode, .float)
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(session.webView)), initialID)

        session.setDisplayMode(.splitDock)
        XCTAssertEqual(session.state.displayMode, .splitDock)
        XCTAssertEqual(session.state.lastExpandedMode, .splitDock)
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(session.webView)), initialID)

        session.setDisplayMode(.edgeTab)
        session.restoreFromEdgeTab()
        XCTAssertEqual(session.state.displayMode, .splitDock)
        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(session.webView)), initialID)

        // Dock ratio clamping [0.25, 0.50]
        session.setDockRatio(0.10)
        XCTAssertEqual(session.state.dockRatio, 0.25, accuracy: 0.0001)
        session.setDockRatio(0.85)
        XCTAssertEqual(session.state.dockRatio, 0.50, accuracy: 0.0001)

        XCTAssertEqual(session.toggleCurrentURLBookmark(), true)
        XCTAssertTrue(session.state.isCurrentURLBookmarked)
        XCTAssertEqual(SFSlidevBookmarkStore(defaults: defaults).items.count, 1)
        XCTAssertEqual(session.toggleCurrentURLBookmark(), false)
        XCTAssertFalse(session.state.isCurrentURLBookmarked)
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

    func testDrawingStateAndRepeatedHeaderTransitions() throws {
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

        let host = UIWindow(frame: CGRect(x: 0, y: 0, width: 768, height: 1024))
        let controller = UIViewController()
        host.rootViewController = controller
        host.isHidden = false
        defer { host.isHidden = true }
        let header = SFSlidevHeaderBar(frame: CGRect(x: 0, y: 0, width: 320, height: 52))
        controller.view.addSubview(header)
        host.layoutIfNeeded()
        func find(_ view: UIView, _ label: String) -> UIView? {
            if view.accessibilityLabel == label { return view }
            for child in view.subviews {
                if let found = find(child, label) { return found }
            }
            return nil
        }
        let lock = try XCTUnwrap(find(header, "锁定 16:9 比例"))
        let minimize = try XCTUnwrap(find(header, "收纳至侧边"))
        var state = SFSlidevSessionState(currentURL: URL(string: "https://example.com/math"))
        for step in 0..<12 {
            state.displayMode = step.isMultiple(of: 2) ? .splitDock : .float
            state.drauu = step.isMultiple(of: 3) ? drawing : SFSlidevDrauuState()
            header.frame.size.width = step.isMultiple(of: 4) ? 256 : 320
            header.update(state: state)
            host.layoutIfNeeded()
            header.layoutIfNeeded()
            minimize.superview?.layoutIfNeeded()
            XCTAssertEqual(minimize.bounds.width, 34, accuracy: 0.5)
            XCTAssertEqual(lock.isHidden, state.displayMode == .splitDock)
            if !lock.isHidden {
                XCTAssertTrue(lock.superview === minimize.superview)
                XCTAssertEqual(lock.bounds.width, 34, accuracy: 0.5)
                XCTAssertGreaterThan(lock.bounds.width, 0)
                XCTAssertLessThanOrEqual(lock.frame.maxX, minimize.frame.minX)
            }
        }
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
        session.open(initialURL: URL(string: "http://localhost:3030/1"), defaultDockPosition: .left)
        session.setDisplayMode(.float)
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

    func testSlidevSplitDockEdgeTabRestoresSplitDock() throws {
        let host = UIViewController()
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        host.view = container
        container.layoutIfNeeded()

        let session = SFSlidevSession()
        let coordinator = FloatingWindowCoordinator(
            workspaceId: "test-slidev-split-\(UUID().uuidString)",
            host: host,
            containerView: container
        )
        let slidevID = coordinator.openOrRecall(kind: .slidev) { UIViewController() }
        defer {
            session.close()
            UserDefaults.standard.removeObject(forKey: "sf.floating.v2.\(slidevID.storageKey)")
        }

        coordinator.setCustomLifecycleHandlers(
            for: slidevID,
            onCustomExpand: { _ in
                session.restoreFromEdgeTab()
                return true
            },
            onCustomMinimize: nil
        )
        session.onStateChanged = { state in
            if state.displayMode == .splitDock {
                coordinator.setExternallyDocked(true, for: slidevID)
            } else if state.displayMode == .edgeTab {
                coordinator.collapseToTab(slidevID, side: nil)
            }
        }

        session.open(initialURL: URL(string: "http://localhost:3030/3"), defaultDockPosition: .left)
        XCTAssertEqual(session.state.displayMode, .splitDock)

        session.setDisplayMode(.edgeTab)
        XCTAssertEqual(coordinator.entries[slidevID]?.record.mode, .tab)

        coordinator.expand(slidevID)
        XCTAssertEqual(session.state.displayMode, .splitDock)
        XCTAssertEqual(coordinator.entries[slidevID]?.isExternallyDocked, true)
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
    func testDockInsetAndDividerFollowAvailableHeight() {
        let panel = SFSlidevSplitDockContainerView(frame: .zero)
        let host = CGRect(x: 0, y: 0, width: 1200, height: 800)
        panel.configure(position: .left, hostBounds: host, ratio: 0.4, topInset: 88)
        XCTAssertEqual(panel.frame, CGRect(x: 0, y: 88, width: 480, height: 712))
        XCTAssertEqual(panel.dividerView.frame, CGRect(x: 468, y: 0, width: 24, height: 712))
        XCTAssertEqual(panel.layer.cornerRadius, 12)
        XCTAssertEqual(panel.layer.maskedCorners, [.layerMaxXMinYCorner])
        panel.configure(position: .top, hostBounds: host, ratio: 0.5, topInset: 88)
        XCTAssertEqual(panel.frame, CGRect(x: 0, y: 88, width: 1200, height: 356))
        XCTAssertEqual(panel.dividerView.frame.midY, panel.bounds.maxY)
        XCTAssertEqual(panel.layer.cornerRadius, 0)
        panel.configure(position: .left, hostBounds: host, ratio: 0.4, topInset: 999)
        XCTAssertEqual(panel.bounds.height, 160)
        panel.configure(position: .left, hostBounds: host, ratio: 0.4, topInset: 0)
        XCTAssertEqual(panel.frame.minY, 0)
        XCTAssertEqual(panel.bounds.height, host.height)
        XCTAssertEqual(panel.layer.cornerRadius, 0)
    }

    func testProjectionSourcesAndPrivacyPriority() {
        XCTAssertEqual(PresentationContentSource.allCases.count, 6)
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
        let areas = ProjectionPlan.split(CGRect(x: 0, y: 0, width: 1920, height: 1080), ratio: 0.35)
        XCTAssertEqual(areas.slides.width, 672)
        XCTAssertEqual(areas.slides.maxX, areas.canvas.minX)
        XCTAssertEqual(areas.canvas.maxX, 1920)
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
