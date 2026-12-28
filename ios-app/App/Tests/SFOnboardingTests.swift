import XCTest
import UIKit
import SFUIKitDesign
import SFStorage
import SFInkCanvas
import SFMetalRenderer
import CSampiFolioCore
@testable import SampiFolioApp

@MainActor
final class SFOnboardingTests: XCTestCase {
    private func isolated(_ body: (UserDefaults) -> Void) {
        let key = "sf.onboarding.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: key)!
        defer { defaults.removePersistentDomain(forName: key) }
        body(defaults)
    }
    func testStoreInitialTourMiniToursAndResetAll() {
        isolated { defaults in
            let store = SFOnboardingStore(defaults: defaults, testing: false)
            XCTAssertFalse(SFOnboardingStore(defaults: defaults, testing: true).shouldShowInitialTour())
            XCTAssertTrue(store.shouldShowInitialTour())
            store.markTourCompleted()
            XCTAssertFalse(store.shouldShowInitialTour())
            XCTAssertEqual(SFMiniTourID.allCases.count, 16)
            for id in SFMiniTourID.allCases {
                XCTAssertTrue(store.shouldShowMiniTour(id))
                store.markMiniTourCompleted(id)
                XCTAssertFalse(store.shouldShowMiniTour(id))
                XCTAssertTrue((1...2).contains(id.guide.pages.count))
            }
            for id in SFContextualTipID.allCases {
                store.record(id, .mastered)
                XCTAssertFalse(store.shouldShowTip(id))
            }
            store.practiceStep = 4
            store[.quiet] = false
            store.resetAll()
            XCTAssertTrue(store.shouldShowInitialTour())
            XCTAssertEqual(store.practiceStep, 0)
            XCTAssertFalse(store[.quiet])
            XCTAssertTrue(SFMiniTourID.allCases.allSatisfy { store.shouldShowMiniTour($0) })
            XCTAssertTrue(SFContextualTipID.allCases.allSatisfy { store.shouldShowTip($0) })
        }
    }
    func testContextualTipCategoriesAndCooldown() {
        XCTAssertEqual(SFContextualTipID.Category.allCases.map { category in
            SFContextualTipID.allCases.filter { $0.category == category }.count
        }, [6, 6, 8, 6, 4])
        XCTAssertEqual(SFContextualTipID.allCases.filter { $0.priority == 0 }.count, 8)
        isolated { defaults in
            var date = Date(timeIntervalSince1970: 10000)
            let store = SFOnboardingStore(defaults: defaults, now: { date }, testing: false)
            store.markTipShown(.dockDragEdge, as: .interrupted)
            date.addTimeInterval(89)
            XCTAssertFalse(store.shouldShowTip(.twoFingerUndoGesture))
            date.addTimeInterval(1)
            XCTAssertTrue(store.shouldShowTip(.dockDragEdge))
            store.markTipShown(.dockDragEdge, as: .interrupted)
            date.addTimeInterval(90)
            XCTAssertFalse(store.shouldShowTip(.dockDragEdge))
            store.finishedGuide()
            date.addTimeInterval(119)
            XCTAssertFalse(store.shouldShowTip(.twoFingerUndoGesture))
            date.addTimeInterval(1)
            XCTAssertTrue(store.shouldShowTip(.twoFingerUndoGesture))
            store.markTipShown(.twoFingerUndoGesture)
            date.addTimeInterval(100)
            XCTAssertFalse(store.shouldShowTip(.maskTapeReveal))
        }
    }
    func testFirstLaunchBeforeStarterNotebookCreation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = NotebookLibraryStore(rootURL: root)
        isolated { defaults in
            let store = SFOnboardingStore(defaults: defaults, testing: false)
            XCTAssertFalse(library.hasSavedCatalog)
            store.migrate(existing: library.hasSavedCatalog)
            XCTAssertFalse(library.loadNotebooks().isEmpty)
            XCTAssertTrue(library.hasSavedCatalog)
            store.migrate(existing: library.hasSavedCatalog)
            XCTAssertTrue(store.shouldShowInitialTour())
        }
    }
    func testExistingUserAndDailyLimit() {
        isolated { defaults in
            var now = Date()
            let make = { SFOnboardingStore(defaults: defaults, now: { now }, testing: false) }
            let store = make()
            store.migrate(existing: true)
            XCTAssertFalse(store.shouldShowInitialTour())
            XCTAssertFalse(store.shouldShowMiniTour(.floatingShell))
            for id in SFContextualTipID.allCases.prefix(5) { make().markTipShown(id) }
            now.addTimeInterval(90)
            if Calendar.current.isDateInToday(now) { XCTAssertFalse(make().shouldShowTip(.webDavSyncBackup)) }
            now.addTimeInterval(86400 * 2)
            XCTAssertTrue(make().shouldShowTip(.webDavSyncBackup))
            store[.tips] = false
            XCTAssertFalse(make().shouldShowTip(.webDavSyncBackup))
        }
    }
    func testSpotlightCutoutPassThroughAndOutOfBoundsFallback() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 700))
        window.isHidden = false
        defer { window.isHidden = true }
        let anchor = UIView(frame: CGRect(x: 120, y: 60, width: 48, height: 48))
        window.addSubview(anchor)
        let view = SFSpotlightTourOverlayView(frame: window.bounds)
        window.addSubview(view)
        view.start([.init(page: SFGuidePage("标题", "说明"), anchor: { anchor }, shape: .circle, allowsCutoutPassThrough: true)])
        XCTAssertNotNil(view.cutout)
        XCTAssertNil(view.hitTest(anchor.center, with: nil))
        XCTAssertTrue(view.hitTest(CGPoint(x: 8, y: 8), with: nil) === view)
        for frame in [anchor.frame, .zero, CGRect(x: 900, y: 0, width: 50, height: 50)] {
            anchor.isHidden = frame.minX == 120
            anchor.frame = frame
            view.setNeedsLayout()
            view.layoutIfNeeded()
            XCTAssertNil(view.cutout)
            XCTAssertTrue(view.card.center.x.isFinite)
            XCTAssertEqual(view.card.center.x, view.bounds.midX, accuracy: 1)
        }
    }
    func testTooltipAutoArrowDirectionAndNonBlockingHitTest() {
        let area = CGRect(x: 0, y: 0, width: 500, height: 300)
        func arrow(_ x: CGFloat, _ y: CGFloat) -> SFGuideLayout.Arrow {
            SFGuideLayout.place(CGSize(width: 120, height: 140), in: area, near: CGRect(x: x, y: y, width: 40, height: 40)).1
        }
        XCTAssertEqual(arrow(200, 5), .up)
        XCTAssertEqual(arrow(200, 250), .down)
        XCTAssertEqual(arrow(10, 130), .left)
        XCTAssertEqual(arrow(420, 130), .right)
        let bubble = SFContextualTooltipView(frame: area)
        bubble.configure("双指撤销")
        bubble.layoutIfNeeded()
        XCTAssertNil(bubble.hitTest(.zero, with: nil))
        XCTAssertNotNil(bubble.hitTest(bubble.card.center, with: nil))
    }
    func testFloatingWindowCollapseDismissesMiniTour() throws {
        let host = UIViewController()
        host.view.frame = CGRect(x: 0, y: 0, width: 1100, height: 800)
        let registry = FloatingWindowCoordinator(workspaceId: UUID().uuidString, host: host, containerView: host.view)
        var surface: SFSpotlightTourOverlayView?
        registry.onWindowExpanded = { _, window in
            surface = SFSpotlightTourOverlayView(frame: window.bounds)
            window.addSubview(surface!)
        }
        registry.onWindowCollapsedOrClosed = { _, window in
            XCTAssertTrue(surface?.superview === window)
            surface?.removeFromSuperview()
        }
        let id = registry.openOrRecall(kind: .scratchpad) { UIViewController() }
        defer { UserDefaults.standard.removeObject(forKey: "sf.floating.v2." + id.storageKey) }
        XCTAssertNotNil(surface?.superview)
        registry.minimize(id)
        XCTAssertNil(surface?.superview)
        registry.expand(id)
        XCTAssertNotNil(surface?.superview)
        registry.collapseToTab(id)
        XCTAssertNil(surface?.superview)
        registry.expand(id)
        XCTAssertNotNil(surface?.superview)
        registry.forceClose(id)
        XCTAssertNil(surface?.superview)
    }
    func testPracticeUsesIndependentInkAndRecognizesFormulaResize() throws {
        guard let context = MetalContext() else { throw XCTSkip("Metal unavailable") }
        let key = "sf.practice.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let store = SFOnboardingStore(defaults: defaults, testing: false)
        var cfg = SFEngineConfig()
        cfg.tile_pool_capacity = 256
        cfg.max_live_vertices = UInt32(UnifiedBufferPool.maxLiveVertices)
        cfg.max_compute_cubics = UInt32(UnifiedBufferPool.maxComputeCubics)
        cfg.max_compute_styles = UInt32(UnifiedBufferPool.maxComputeStyles)
        let original = try XCTUnwrap(sf_engine_create(cfg))
        defer { sf_engine_destroy(original) }
        let practice = try XCTUnwrap(SFOnboardingPracticeController(configuration: cfg, context: context, store: store))
        practice.view.frame = CGRect(x: 0, y: 0, width: 860, height: 620)
        practice.view.layoutIfNeeded()
        let canvas = practice.canvas
        XCTAssertTrue(canvas.superview === practice.view)
        XCTAssertNotEqual(original, canvas.engine)
        var request = SFFrameRequest()
        request.viewport_w = 860
        request.viewport_h = 480
        request.camera_scale = 1
        request.content_scale = 2
        sf_engine_set_brush(canvas.engine, 6, 0, 0xFF000000, 2, 1)
        for (i, phase) in [SF_SAMPLE_PHASE_BEGAN, SF_SAMPLE_PHASE_MOVED, SF_SAMPLE_PHASE_ENDED].enumerated() {
            var sample = SFRawInputSample()
            sample.x = Float(40 + i * 20)
            sample.y = 60
            sample.force = 0.7
            sample.phase = UInt8(phase)
            XCTAssertTrue(sf_input_push_sample(canvas.engine, sample))
        }
        _ = sf_engine_step_frame(canvas.engine, request)
        canvas.onFrameRendered?()
        XCTAssertEqual(store.practiceStep, 1)
        canvas.onRequestUndoRedo?(true)
        canvas.onRequestUndoRedo?(false)
        XCTAssertEqual(store.practiceStep, 2)
        XCTAssertFalse(sf_engine_can_undo(original))
        XCTAssertEqual(store.state(.twoFingerUndoGesture), .mastered)
        func findButton(_ root: UIView, _ name: String) -> UIButton? {
            if let b = root as? UIButton, b.configuration?.title == name { return b }
            for sub in root.subviews { if let button = findButton(sub, name) { return button } }
            return nil
        }
        try XCTUnwrap(findButton(practice.view, "跳过")).sendActions(for: .touchUpInside)
        canvas.onSmartShapeSnapped?(1)
        XCTAssertEqual(store.practiceStep, 4)
        XCTAssertEqual(store.state(.lassoSelectionActions), .unseen)
        try XCTUnwrap(findButton(practice.view, "插入示例公式")).sendActions(for: .touchUpInside)
        let overlay = try XCTUnwrap(practice.view.subviews.compactMap { $0 as? CanvasOverlayLayerView }.first)
        XCTAssertEqual(overlay.selectedCardIndex, 0)
        overlay.resizeCard(cornerTag: 3, phase: .began, translation: .zero)
        overlay.resizeCard(cornerTag: 3, phase: .ended, translation: CGPoint(x: 40, y: 12))
        XCTAssertEqual(store.practiceStep, 5)
        XCTAssertEqual(store.state(.cardResizeAndRotate), .mastered)
        XCTAssertFalse(sf_engine_can_undo(original))
    }
    func testNarrowAndWideTourCards() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 780, height: 640))
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        for width: CGFloat in [280, 375, 760] {
            let host = UIView(frame: CGRect(x: 0, y: 0, width: width, height: width < 300 ? 225 : 460))
            host.overrideUserInterfaceStyle = width == 375 ? .dark : .light
            host.backgroundColor = .systemGroupedBackground
            root.view.addSubview(host)
            let button = SFGuideSurface.action("绘图模式", filled: true) {}
            button.frame = CGRect(x: width - 104, y: 16, width: 88, height: 40)
            host.addSubview(button)
            window.layoutIfNeeded()
            host.layoutIfNeeded()
            let overlay = SFSpotlightTourOverlayView(frame: host.bounds)
            host.addSubview(overlay)
            overlay.start(SFMiniTourID.geoGebraEditor.guide.pages.map {
                .init(page: $0, anchor: { button }, shape: .pill)
            })
            host.layoutIfNeeded()
            let visible = SFGuideLayout.visible(button, in: overlay)
            XCTAssertNotNil(visible, "button \(button.frame), host \(host.bounds), overlay \(overlay.bounds)")
            XCTAssertTrue(overlay.cutout?.contains(button.center) == true,
                          "anchor \(String(describing: visible)), card \(overlay.card.frame), safe \(overlay.safeAreaInsets)")
            XCTAssertFalse(overlay.card.frame.intersects(button.frame))
            XCTAssertTrue(host.bounds.contains(overlay.card.frame))
            XCTAssertEqual(overlay.card.bounds.width, min(width - 32, 320), accuracy: 1)
            XCTAssertGreaterThan(overlay.card.bounds.height, 100)
            // Render only the test panel. A non-key UIWindow can produce a blank snapshot.
            overlay.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(bounds: host.bounds, format: format).image { context in
                host.layer.render(in: context.cgContext)
            }
            XCTAssertGreaterThan(image.pngData()?.count ?? 0, 3000, "Empty onboarding preview")
            let attachment = XCTAttachment(image: image)
            attachment.name = "Onboarding-\(Int(width))"
            attachment.lifetime = .keepAlways
            add(attachment)
            host.removeFromSuperview()
        }
    }
    func testSettingsExposesReplayOnboardingRow() throws {
        let vc = AppSettingsViewController(state: .init(brushWheelPinned: false, quickWheelPinned: false,
            quickWheelLabels: false, pencilOnlyMode: false, showPerfHUD: false))
        let called = expectation(description: "Replay after settings closes")
        vc.onReplayOnboarding = { called.fulfill() }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 900, height: 700))
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.present(vc, animated: false)
        func find(_ root: UIView) -> UIButton? {
            if root.accessibilityLabel == "重新查看新手指引" { return root as? UIButton }
            for sub in root.subviews { if let button = find(sub) { return button } }
            return nil
        }
        vc.selectPage(.guide)
        try XCTUnwrap(find(vc.view)).sendActions(for: .touchUpInside)
        wait(for: [called], timeout: 3)
    }
}
