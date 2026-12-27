import UIKit
import XCTest
import SFUIKitDesign
import SFModel
import SFCalculatorFeature
import SFCollabFeature
import SFMediaWindowFeature
@testable import SampiFolioApp

@MainActor
final class V19V22WorkspaceTests: XCTestCase {

    // MARK: - V19: Math Workbench & High-DPI Graph Card

    func testV19SymbolCatalog36AndCompactTop12Order() {
        XCTAssertEqual(SFMathSymbolItem.all36.count, 36)
        let allIDs = Set(SFMathSymbolItem.all36.map(\.id))
        XCTAssertEqual(allIDs.count, 36, "all36 must not contain duplicate IDs")

        XCTAssertEqual(SFMathSymbolItem.compactOrdered36.count, 36)
        let compactIDs = SFMathSymbolItem.compactOrdered36.map(\.id)
        XCTAssertEqual(Set(compactIDs).count, 36, "compactOrdered36 must contain 36 unique IDs")
        XCTAssertEqual(
            Array(compactIDs.prefix(12)),
            ["x", "pow", "parens", "sqrt", "pi", "sin", "cos", "ln", "exp", "tan", "abs", "semi"]
        )

        XCTAssertNotNil(SFMathSymbolItem.firstUnsupportedToken(in: "Σx"))
        XCTAssertNotNil(SFMathSymbolItem.firstUnsupportedToken(in: "x+∞"))
        XCTAssertNotNil(SFMathSymbolItem.firstUnsupportedToken(in: "x=1"))
        XCTAssertNil(SFMathSymbolItem.firstUnsupportedToken(in: "sin(x)+pi"))
    }

    func testV19DualThresholdLayoutAndElasticGraphHeight() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1024, height: 1024))
        let vc = CalculatorPanelViewController()
        vc.isEmbedded = true
        window.rootViewController = vc
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        // Below width threshold (579×720) -> compact
        vc.view.frame = CGRect(x: 0, y: 0, width: 579, height: 720)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        XCTAssertFalse(vc.isLargeSymbolLayoutForTesting)
        XCTAssertEqual(vc.opButtonCountForTesting, 12)

        // Below height threshold (580×619) -> compact
        vc.view.frame = CGRect(x: 0, y: 0, width: 580, height: 619)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        XCTAssertFalse(vc.isLargeSymbolLayoutForTesting)

        // At dual threshold (580×620) -> large 4×9 layout
        vc.view.frame = CGRect(x: 0, y: 0, width: 580, height: 620)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        XCTAssertTrue(vc.isLargeSymbolLayoutForTesting)

        // Growing container height by 120 pt at fixed width grows graph viewport height
        vc.view.frame = CGRect(x: 0, y: 0, width: 600, height: 700)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        let baseGraphH = vc.graphViewForTesting.bounds.height

        vc.view.frame = CGRect(x: 0, y: 0, width: 600, height: 820)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        let grownGraphH = vc.graphViewForTesting.bounds.height
        XCTAssertGreaterThan(grownGraphH, baseGraphH, "Graph viewport should grow elastically when container height increases")
        XCTAssertEqual(grownGraphH - baseGraphH, 120, accuracy: 2.0)
    }

    func testV19GraphSamplingTicksPoleBreaksAndOffscreenRender() {
        XCTAssertEqual(GraphViewportView.sampleStepCount(plotWidthPoints: 50, scale: 1.0), 160)
        XCTAssertEqual(GraphViewportView.sampleStepCount(plotWidthPoints: 2000, scale: 3.0), 640)
        let midSteps = GraphViewportView.sampleStepCount(plotWidthPoints: 300, scale: 2.0)
        XCTAssertTrue((160...640).contains(midSteps))

        let allowedMantissas: [Double] = [0.5, 1.0, 2.0, 5.0]
        for span in [0.04, 1.2, 10.0, 120.0, 2500.0] {
            let step = GraphViewportView.niceTickStep(minVal: -span * 0.5, maxVal: span * 0.5, pixelSpan: 320)
            XCTAssertGreaterThan(step, 0)
            let exp = floor(log10(step))
            let mantissa = step / pow(10.0, exp)
            let matchesAllowed = allowedMantissas.contains { abs(mantissa - $0) < 1e-6 || abs(mantissa - $0 * 10.0) < 1e-6 }
            XCTAssertTrue(matchesAllowed, "Unexpected tick step \(step) (mantissa \(mantissa)) for span \(span)")
        }

        // Pole breaks for tan(x) and 1/x must emit nil separators
        let tanGraph = GraphViewportView(frame: CGRect(x: 0, y: 0, width: 320, height: 220))
        tanGraph.xMin = -4
        tanGraph.xMax = 4
        tanGraph.yMin = -5
        tanGraph.yMax = 5
        tanGraph.expressions = ["tan(x)"]
        let tanImg = tanGraph.renderOffscreen(size: CGSize(width: 320, height: 220), scale: 2.0)
        XCTAssertGreaterThan(tanImg.size.width, 0)
        XCTAssertNotNil(tanImg.cgImage)
        XCTAssertTrue((160...640).contains(tanGraph.lastSampleStepsForTesting))
        let tanCurve = tanGraph.cachedCurvesForTesting.first ?? []
        XCTAssertTrue(tanCurve.contains(where: { $0 == nil }), "tan(x) must break across vertical asymptotes")

        let invGraph = GraphViewportView(frame: CGRect(x: 0, y: 0, width: 320, height: 220))
        invGraph.xMin = -4
        invGraph.xMax = 4
        invGraph.yMin = -5
        invGraph.yMax = 5
        invGraph.expressions = ["1/x"]
        let invImg = invGraph.renderOffscreen(size: CGSize(width: 320, height: 220), scale: 2.0)
        XCTAssertGreaterThan(invImg.size.height, 0)
        let invCurve = invGraph.cachedCurvesForTesting.first ?? []
        XCTAssertTrue(invCurve.contains(where: { $0 == nil }), "1/x must break across x = 0 pole")
    }

    // MARK: - V20: Collab Panel & Pure-Icon Hover Feedback

    func testV20CollabSessionStateAndCustomPanelProtocol() {
        let vc = CollabRoomViewController()
        vc.loadViewIfNeeded()
        XCTAssertTrue(vc.usesCustomPanelHeader)
        XCTAssertEqual(vc.sessionState, .idle)
        XCTAssertEqual(vc.connectionBadgeTextForTesting, "未连接")

        vc.updateSessionConnected(room: "123456", isHost: false, memberCount: 3, webViewers: 1)
        XCTAssertEqual(vc.sessionState, .connectedMember(room: "123456", memberCount: 3, webViewers: 1))
        XCTAssertEqual(vc.connectionBadgeTextForTesting, "已连接 · 3 人")

        vc.updateMemberCount(5, webViewers: 2)
        XCTAssertEqual(vc.sessionState, .connectedMember(room: "123456", memberCount: 5, webViewers: 2))
        XCTAssertEqual(vc.connectionBadgeTextForTesting, "已连接 · 5 人")

        vc.updateSessionConnected(room: "654321", isHost: true, memberCount: 2, webViewers: 0)
        if case .connectedHost(let room, let count, let viewers, _) = vc.sessionState {
            XCTAssertEqual(room, "654321")
            XCTAssertEqual(count, 2)
            XCTAssertEqual(viewers, 0)
        } else {
            XCTFail("Expected connectedHost state")
        }
        XCTAssertEqual(vc.connectionBadgeTextForTesting, "已连接 · 2 人")

        vc.disconnect()
        XCTAssertEqual(vc.sessionState, .idle)
        XCTAssertEqual(vc.connectionBadgeTextForTesting, "未连接")
    }

    func testV20PureIconHoverInteractionIdempotency() {
        let btn = UIButton(type: .system)
        btn.setImage(UIImage(systemName: "bookmark"), for: .normal)
        btn.tintColor = .systemOrange

        SFDesignTokens.applyPureIconHoverInteraction(to: btn, tooltip: "书签", activeColorProvider: { .systemOrange })
        let hoverCountFirst = (btn.gestureRecognizers ?? []).filter { $0 is UIHoverGestureRecognizer }.count
        SFDesignTokens.applyPureIconHoverInteraction(to: btn, tooltip: "书签", activeColorProvider: { .systemOrange })
        let hoverCountSecond = (btn.gestureRecognizers ?? []).filter { $0 is UIHoverGestureRecognizer }.count

        XCTAssertEqual(btn.accessibilityLabel, "书签")
        if #available(iOS 13.4, *) {
            XCTAssertGreaterThanOrEqual(hoverCountFirst, 1, "At least one hover recognizer should be attached")
            XCTAssertEqual(hoverCountSecond, hoverCountFirst, "Repeated configuration must not duplicate hover gesture recognizers")
        }
        if #available(iOS 17.0, *) {
            let tipCount = btn.interactions.filter { $0 is UIToolTipInteraction }.count
            XCTAssertEqual(tipCount, 1, "Repeated configuration must not duplicate tooltip interactions")
        }
    }

    // MARK: - V21: Browser Home, Bookmarks, History & Input Parser

    func testV21BookmarkMigrationEmptyPersistenceAndFNV1a() throws {
        let suite = "org.sampifolio.tests.v21.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Unset key writes 6 defaults
        let freshStore = SFBrowserBookmarkStore(defaults: defaults)
        XCTAssertEqual(freshStore.bookmarks.count, 6)

        // Legacy 3-field JSON preserves id, title, urlString and derives deterministic badgeColorHex
        let legacyJSON = #"[{"id":"leg-1","title":"旧书签","urlString":"https://www.desmos.com/calculator"}]"#
        let legacyData = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode([SFBrowserBookmark].self, from: legacyData)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].id, "leg-1")
        XCTAssertEqual(decoded[0].title, "旧书签")
        XCTAssertEqual(decoded[0].urlString, "https://www.desmos.com/calculator")
        XCTAssertEqual(
            decoded[0].badgeColorHex,
            SFBrowserBookmark.deterministicBadgeColorHex(for: "https://www.desmos.com/calculator")
        )
        XCTAssertEqual(
            SFBrowserBookmark.deterministicBadgeColorHex(for: "https://example.com"),
            SFBrowserBookmark.deterministicBadgeColorHex(for: "https://WWW.EXAMPLE.COM/path")
        )

        // Deleting all bookmarks persists empty array across reload
        for bm in freshStore.bookmarks {
            XCTAssertTrue(freshStore.removeBookmark(id: bm.id))
        }
        XCTAssertTrue(freshStore.bookmarks.isEmpty)
        let reloadedStore = SFBrowserBookmarkStore(defaults: defaults)
        XCTAssertTrue(reloadedStore.bookmarks.isEmpty, "Explicit empty bookmark list must persist")
    }

    func testV21URLPolicyInputParserStoreCRUDAndHistoryCap() throws {
        // Canonical key dedup
        XCTAssertEqual(
            SFBrowserURLPolicy.canonicalKey(for: "https://EXAMPLE.COM:443/path/"),
            SFBrowserURLPolicy.canonicalKey(for: "https://example.com/path")
        )
        XCTAssertEqual(
            SFBrowserURLPolicy.canonicalKey(for: "http://example.com:80/"),
            SFBrowserURLPolicy.canonicalKey(for: "http://example.com")
        )
        XCTAssertNotEqual(
            SFBrowserURLPolicy.canonicalKey(for: "https://example.com/a"),
            SFBrowserURLPolicy.canonicalKey(for: "https://example.com/b")
        )

        // Sensitive URL filter
        XCTAssertTrue(SFBrowserURLPolicy.isSensitiveURL("https://example.com/cb?token=abc"))
        XCTAssertTrue(SFBrowserURLPolicy.isSensitiveURL("https://example.com/cb?access_token=xyz"))
        XCTAssertTrue(SFBrowserURLPolicy.isSensitiveURL("https://example.com/cb?code=123"))
        XCTAssertTrue(SFBrowserURLPolicy.isSensitiveURL("https://example.com/login?password=secret"))
        XCTAssertFalse(SFBrowserURLPolicy.isSensitiveURL("https://www.desmos.com/calculator"))

        // Input parser
        if case .url(let bare) = SFBrowserInputParser.resolve("desmos.com") {
            XCTAssertEqual(bare.absoluteString, "https://desmos.com")
        } else {
            XCTFail("Expected bare domain to resolve to https URL")
        }
        if case .url(let searchURL) = SFBrowserInputParser.resolve("函数图像 C++ & #1") {
            let comps = URLComponents(url: searchURL, resolvingAgainstBaseURL: false)
            XCTAssertEqual(comps?.host, "www.bing.com")
            XCTAssertEqual(comps?.queryItems?.first(where: { $0.name == "q" })?.value, "函数图像 C++ & #1")
        } else {
            XCTFail("Expected Chinese/+ / & / # query to encode as Bing search URL")
        }
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,hi"] {
            if case .unsupportedScheme = SFBrowserInputParser.resolve(bad) {
                // expected
            } else {
                XCTFail("Expected unsupportedScheme for \(bad)")
            }
        }

        // Store CRUD + history dedup & cap 8
        let suite = "org.sampifolio.tests.v21.crud.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SFBrowserBookmarkStore(defaults: defaults)

        XCTAssertTrue(store.toggleBookmark(title: "测试页", url: "https://math.example.org/lesson"))
        XCTAssertTrue(store.isBookmarked(url: "https://MATH.EXAMPLE.ORG:443/lesson/"))
        let added = try XCTUnwrap(store.bookmarks.first)
        XCTAssertTrue(store.renameBookmark(id: added.id, newTitle: "已重命名"))
        XCTAssertEqual(store.bookmarks.first?.title, "已重命名")
        XCTAssertFalse(store.toggleBookmark(title: "不应收藏", url: "https://math.example.org/auth?token=1"))
        XCTAssertFalse(store.toggleBookmark(title: "取消", url: "https://math.example.org/lesson"))
        XCTAssertFalse(store.isBookmarked(url: "https://math.example.org/lesson"))

        // Sensitive URL skipped; 10 unique visits capped to 8; revisit moves to front
        store.recordVisit(title: "敏感", url: "https://example.org/oauth?access_token=abc")
        XCTAssertTrue(store.history.isEmpty)
        for i in 1...10 {
            store.recordVisit(title: "Page \(i)", url: "https://example.org/p\(i)")
        }
        XCTAssertEqual(store.history.count, 8)
        XCTAssertEqual(store.history.first?.title, "Page 10")
        store.recordVisit(title: "Page 5 Revisited", url: "https://example.org/p5/")
        XCTAssertEqual(store.history.count, 8)
        XCTAssertEqual(store.history.first?.title, "Page 5 Revisited")

        // Initial browser window starts at .home even if legacy lastURL is present
        defaults.set("https://example.com/old", forKey: SFBrowserBookmark.lastURLKey)
        let browser = FloatingBrowserWindowView(initialURL: nil, frame: CGRect(x: 0, y: 0, width: 720, height: 540), store: store)
        XCTAssertEqual(browser.displayMode, .home)
    }

    func testBrowserBookmarkStoreMainThreadReentrancyDoesNotDeadlock() async throws {
        let suite = "org.sampifolio.tests.browser.reentrancy.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SFBrowserBookmarkStore(defaults: defaults)
        let initialBookmarkCount = store.bookmarks.count

        var notificationCount = 0
        let expected = expectation(description: "All 5 store mutations post async without deadlock")
        expected.expectedFulfillmentCount = 5
        var latestBookmarksCount = -1
        var latestHistoryCount = -1

        let observer = NotificationCenter.default.addObserver(
            forName: .sfBrowserStoreDidChange,
            // A pure Swift sender can bridge to different Objective-C boxes.
            // Filter the original reference after unboxing, on the posting thread.
            object: nil,
            queue: nil
        ) { note in
            guard let sender = note.object as? SFBrowserBookmarkStore, sender === store else { return }
            XCTAssertTrue(Thread.isMainThread)
            // Synchronously reading store inside the observer used to deadlock on queue.sync.
            let bookmarks = store.bookmarks
            let history = store.history
            _ = store.isBookmarked(url: "https://math.example.org/reentry")
            latestBookmarksCount = bookmarks.count
            latestHistoryCount = history.count
            notificationCount += 1
            expected.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        store.recordVisit(title: "Reentry Page", url: "https://math.example.org/reentry")
        XCTAssertTrue(store.toggleBookmark(title: "Reentry", url: "https://math.example.org/reentry"))
        let added = try XCTUnwrap(store.bookmarks.first)
        XCTAssertTrue(store.renameBookmark(id: added.id, newTitle: "Reentry Renamed"))
        XCTAssertTrue(store.removeBookmark(id: added.id))
        store.clearHistory()

        XCTAssertEqual(notificationCount, 0, "Changes must be delivered asynchronously")
        await fulfillment(of: [expected], timeout: 10)
        XCTAssertEqual(notificationCount, 5)
        XCTAssertEqual(latestBookmarksCount, initialBookmarkCount)
        XCTAssertEqual(latestHistoryCount, 0)
    }

    // MARK: - V22: Spotlight Geometry & Controls

    func testV22SpotlightGeometryOppositeEdgeAnchoringAndClamping() {
        let bounds = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let avail = SFSpotlightGeometry.availableRect(bounds: bounds, safeAreaInsets: .zero, controlBarMaxY: 60)
        let start = CGRect(x: 200, y: 200, width: 420, height: 200)

        // Right edge +80 -> 500×200, left edge fixed, center +40
        let widened = SFSpotlightGeometry.solveRectDrag(mode: .rightEdge, startRect: start, translation: CGPoint(x: 80, y: 30), bounds: bounds, avail: avail)
        XCTAssertEqual(widened.minX, 200, accuracy: 0.01)
        XCTAssertEqual(widened.width, 500, accuracy: 0.01)
        XCTAssertEqual(widened.height, 200, accuracy: 0.01)
        XCTAssertEqual(widened.midX - start.midX, 40, accuracy: 0.01)

        // Bottom edge -136 -> 500×64, top edge fixed, clamped at minRectHeight
        let shortened = SFSpotlightGeometry.solveRectDrag(mode: .bottomEdge, startRect: widened, translation: CGPoint(x: 15, y: -136), bounds: bounds, avail: avail)
        XCTAssertEqual(shortened.minY, 200, accuracy: 0.01)
        XCTAssertEqual(shortened.width, 500, accuracy: 0.01)
        XCTAssertEqual(shortened.height, 64, accuracy: 0.01)

        // 4 corner drags keep opposite corner fixed
        let tl = SFSpotlightGeometry.solveRectDrag(mode: .topLeft, startRect: start, translation: CGPoint(x: -20, y: -30), bounds: bounds, avail: avail)
        XCTAssertEqual(tl.maxX, start.maxX, accuracy: 0.01)
        XCTAssertEqual(tl.maxY, start.maxY, accuracy: 0.01)

        let tr = SFSpotlightGeometry.solveRectDrag(mode: .topRight, startRect: start, translation: CGPoint(x: 20, y: -30), bounds: bounds, avail: avail)
        XCTAssertEqual(tr.minX, start.minX, accuracy: 0.01)
        XCTAssertEqual(tr.maxY, start.maxY, accuracy: 0.01)

        let bl = SFSpotlightGeometry.solveRectDrag(mode: .bottomLeft, startRect: start, translation: CGPoint(x: -20, y: 30), bounds: bounds, avail: avail)
        XCTAssertEqual(bl.maxX, start.maxX, accuracy: 0.01)
        XCTAssertEqual(bl.minY, start.minY, accuracy: 0.01)

        let br = SFSpotlightGeometry.solveRectDrag(mode: .bottomRight, startRect: start, translation: CGPoint(x: 20, y: 30), bounds: bounds, avail: avail)
        XCTAssertEqual(br.minX, start.minX, accuracy: 0.01)
        XCTAssertEqual(br.minY, start.minY, accuracy: 0.01)

        // Handle priority within 28 pt; corner wins exact tie
        let smallRect = CGRect(x: 300, y: 300, width: 100, height: 64)
        XCTAssertEqual(SFSpotlightGeometry.hitTestHandle(at: CGPoint(x: 300, y: 300), rect: smallRect, isCircle: false), .topLeft)
        XCTAssertEqual(SFSpotlightGeometry.hitTestHandle(at: CGPoint(x: 300, y: 316), rect: smallRect, isCircle: false), .topLeft, "Corner must break exact tie with edge midpoint")
        XCTAssertEqual(SFSpotlightGeometry.hitTestHandle(at: CGPoint(x: 350, y: 300), rect: smallRect, isCircle: false), .topEdge)
        XCTAssertEqual(SFSpotlightGeometry.hitTestHandle(at: CGPoint(x: 350, y: 332), rect: smallRect, isCircle: false), .move)

        // Uniform pinch preserves aspect ratio within bounds
        let pinchedUp = SFSpotlightGeometry.solveUniformRectPinch(startSize: CGSize(width: 400, height: 200), center: CGPoint(x: 512, y: 400), scale: 1.5, bounds: bounds, avail: avail)
        XCTAssertEqual(pinchedUp.width / pinchedUp.height, 2.0, accuracy: 0.01)
        let pinchedExtreme = SFSpotlightGeometry.solveUniformRectPinch(startSize: CGSize(width: 400, height: 200), center: CGPoint(x: 512, y: 400), scale: 10.0, bounds: bounds, avail: avail)
        XCTAssertEqual(pinchedExtreme.width / pinchedExtreme.height, 2.0, accuracy: 0.01)
        XCTAssertLessThanOrEqual(pinchedExtreme.width, avail.width + 0.01)
        XCTAssertLessThanOrEqual(pinchedExtreme.height, avail.height + 0.01)
    }

    func testV22SpotlightPinFollowMutualExclusionAndIdempotentClose() throws {
        let suite = "org.sampifolio.tests.v22.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let view = SpotlightOverlayView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), defaults: defaults)
        var closeCount = 0
        view.onClose = { closeCount += 1 }
        view.presentSpotlight()
        XCTAssertFalse(view.isHidden)

        view.setFollowPencil(true)
        XCTAssertTrue(view.isFollowingPencil)
        XCTAssertFalse(view.isPinnedState)

        view.setPinned(true)
        XCTAssertTrue(view.isPinnedState)
        XCTAssertFalse(view.isFollowingPencil, "Pinning must disable pencil follow")

        view.setFollowPencil(true)
        XCTAssertTrue(view.isFollowingPencil)
        XCTAssertFalse(view.isPinnedState, "Enabling pencil follow must unpin")

        view.closeSpotlight()
        view.closeSpotlight()
        XCTAssertTrue(view.isHidden)
        XCTAssertEqual(closeCount, 1, "onClose must fire exactly once per presentation")
    }

    func testV22SpotlightTopBarHitTestAndShapeToggle() throws {
        let suite = "org.sampifolio.tests.v22.topbar.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let view = SpotlightOverlayView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), defaults: defaults)
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768))
        host.addSubview(view)
        view.frame = host.bounds
        view.layoutIfNeeded()
        view.presentSpotlight()

        // 1) Each top-bar button's center must hitTest to the button itself.
        let buttons: [UIButton] = [view.circleButtonForTesting, view.rectButtonForTesting, view.moreButtonForTesting, view.exitButtonForTesting]
        for btn in buttons {
            let p = view.convert(btn.center, from: btn.superview)
            let hit = view.hitTest(p, with: nil)
            XCTAssertTrue(hit === btn, "\(btn.accessibilityLabel ?? "button") center must hit itself")
        }

        // 2) Toggling shape updates shapeForTesting; pinning locks the shape.
        XCTAssertEqual(view.shapeForTesting, .circle)
        view.rectButtonForTesting.sendActions(for: .touchUpInside)
        XCTAssertEqual(view.shapeForTesting, .rectangle)
        view.circleButtonForTesting.sendActions(for: .touchUpInside)
        XCTAssertEqual(view.shapeForTesting, .circle)

        view.setPinned(true)
        view.rectButtonForTesting.sendActions(for: .touchUpInside)
        XCTAssertEqual(view.shapeForTesting, .circle, "Pinned spotlight must not change shape")
    }

    func testV22SpotlightExitButtonFiresOnCloseExactlyOncePerPresent() throws {
        let suite = "org.sampifolio.tests.v22.exit.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let view = SpotlightOverlayView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), defaults: defaults)
        var closeCount = 0
        view.onClose = { closeCount += 1 }

        view.presentSpotlight()
        XCTAssertFalse(view.isHidden)
        view.exitButtonForTesting.sendActions(for: .touchUpInside)
        XCTAssertTrue(view.isHidden)
        XCTAssertEqual(closeCount, 1)

        view.presentSpotlight()
        XCTAssertFalse(view.isHidden)
        view.exitButtonForTesting.sendActions(for: .touchUpInside)
        XCTAssertTrue(view.isHidden)
        XCTAssertEqual(closeCount, 2, "Each presentation must re-arm the close latch")
    }

    func testV22SpotlightGPUMaskLayerUpdatesWithAperture() throws {
        let suite = "org.sampifolio.tests.v22.gpu.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let view = SpotlightOverlayView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), defaults: defaults)
        view.presentSpotlight()

        let mask = view.spotlightMaskLayerForTesting
        XCTAssertNotNil(mask.path, "Spotlight must install a CAShapeLayer mask with a path")
        let pathBefore = mask.path
        let rectBefore = view.apertureRectForTesting

        view.setShape(.rectangle)
        let pathAfter = mask.path
        let rectAfter = view.apertureRectForTesting

        XCTAssertNotNil(pathAfter)
        XCTAssertFalse(pathBefore === pathAfter, "Mask path must regenerate when the aperture changes")
        XCTAssertNotEqual(rectBefore, rectAfter, "Aperture rect must reflect the shape change")
    }
}
