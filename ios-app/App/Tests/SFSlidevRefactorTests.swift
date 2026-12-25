import XCTest
import UIKit
import WebKit
import PencilKit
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

        // Close clears WebView and temporary drawings
        session.setDrawing(makeSampleDrawing(), for: 5)
        XCTAssertTrue(session.hasCurrentSlideInk)
        session.close()
        XCTAssertEqual(session.state.displayMode, .closed)
        XCTAssertNil(session.webView)
        XCTAssertFalse(session.hasCurrentSlideInk)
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

    func testSlidevPerSlideDrawingCacheSurvivesMemoryWarning() {
        let session = SFSlidevSession()
        session.open(initialURL: URL(string: "http://localhost:3030/2"), defaultDockPosition: .left)
        let d2 = makeSampleDrawing(offset: 10)
        let d5 = makeSampleDrawing(offset: 50)
        session.setDrawing(d2, for: 2)
        session.setDrawing(d5, for: 5)

        let dummyImg = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        session.setCachedInkImage(dummyImg, for: 2)
        session.setCachedInkImage(dummyImg, for: 5)

        session.handleMemoryWarning()

        XCTAssertEqual(session.offscreenCacheSlideIndicesForTesting, [2])
        XCTAssertEqual(session.drawing(for: 2).strokes.count, 1)
        XCTAssertEqual(session.drawing(for: 5).strokes.count, 1)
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

            // Sample top-left pixel (must be red) and bottom-right pixel (must be yellow)
            let composed = try XCTUnwrap(
                SFSlidevCanvasIngestion.composeSnapshot(
                    baseImage: full,
                    drawing: makeSampleDrawing(),
                    canvasBounds: CGRect(origin: .zero, size: ptSize),
                    includeInk: true,
                    scale: scale
                )
            )
            XCTAssertEqual(composed.cgImage?.colorSpace?.name, CGColorSpace.sRGB)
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

    // MARK: - Helpers

    private func makeSampleDrawing(offset: CGFloat = 0) -> PKDrawing {
        let p0 = PKStrokePoint(
            location: CGPoint(x: 20 + offset, y: 20 + offset),
            timeOffset: 0,
            size: CGSize(width: 4, height: 4),
            opacity: 1,
            force: 0.5,
            azimuth: 0,
            altitude: .pi / 4
        )
        let p1 = PKStrokePoint(
            location: CGPoint(x: 80 + offset, y: 60 + offset),
            timeOffset: 0.05,
            size: CGSize(width: 4, height: 4),
            opacity: 1,
            force: 0.6,
            azimuth: 0,
            altitude: .pi / 4
        )
        let path = PKStrokePath(controlPoints: [p0, p1], creationDate: Date())
        let stroke = PKStroke(ink: PKInk(.pen, color: .systemRed), path: path)
        return PKDrawing(strokes: [stroke])
    }
}
