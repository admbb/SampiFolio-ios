import XCTest
import UIKit
import QuartzCore
import CSampiFolioCore
@testable import SFMath
@testable import SFStorage
@testable import SFModel
@testable import SFInkCanvas

final class SFInkEngineTests: XCTestCase {
    @MainActor
    func testPencilContactSuppressesOnlySingleFingerPan() throws {
        let view = UIView()
        let router = CanvasGestureRouter()
        router.attach(to: view)
        let gestures = try XCTUnwrap(view.gestureRecognizers)
        let pans = gestures.compactMap { $0 as? UIPanGestureRecognizer }
        let single = try XCTUnwrap(pans.first { $0.maximumNumberOfTouches == 1 })
        let multi = try XCTUnwrap(pans.first { $0.minimumNumberOfTouches == 2 })
        let pinch = try XCTUnwrap(gestures.first { $0 is UIPinchGestureRecognizer })
        router.pencilContactActive = true
        XCTAssertFalse(single.isEnabled)
        XCTAssertTrue(multi.isEnabled)
        XCTAssertTrue(pinch.isEnabled)
        router.pencilContactActive = false
        XCTAssertTrue(single.isEnabled)
        XCTAssertTrue(router.gestureRecognizer(multi, shouldRecognizeSimultaneouslyWith: pinch))
        router.isSuspended = true
        XCTAssertTrue(gestures.allSatisfy { !$0.isEnabled })
        router.pencilContactActive = true
        router.isSuspended = false
        XCTAssertFalse(single.isEnabled)
        XCTAssertTrue(multi.isEnabled)
        router.attach(to: view)
        XCTAssertEqual(view.gestureRecognizers?.count, gestures.count)
    }

    @MainActor
    func testInvalidLiftUsesLastRealPointWithoutSynthesizingMoves() {
        let last = CGPoint(x: -200, y: 100)
        let edge = CGPoint(x: -1_000_000, y: 1_000_000)
        XCTAssertEqual(CanvasMetalView.inputPosition(edge, lastReal: last, terminal: false), edge)
        for invalid in [CGPoint(x: CGFloat.nan, y: 1), CGPoint(x: 2, y: CGFloat.infinity),
                        CGPoint(x: 1_000_001, y: 0), CGPoint(x: 0, y: -1_000_001)] {
            XCTAssertNil(CanvasMetalView.inputPosition(invalid, lastReal: last, terminal: false))
            XCTAssertNil(CanvasMetalView.inputPosition(invalid, lastReal: nil, terminal: true))
            XCTAssertEqual(CanvasMetalView.inputPosition(invalid, lastReal: last, terminal: true), last)
        }
        XCTAssertEqual(CanvasMetalView.predictedTouchLimit(forScreenSpeedPtPerSec: 900, turnCos: .nan), 0)
        XCTAssertEqual(CanvasMetalView.coalescedEndPhase(at: 0, count: 1).phase, UInt8(SF_SAMPLE_PHASE_ENDED))
        XCTAssertTrue(CanvasMetalView.coalescedEndPhases(count: 0).isEmpty)
    }

    @MainActor
    func testEqualsGuideExpiresOnDisplayTick() {
        let guide = EqualsAlignGuideView(frame: .zero)
        for y in [CGFloat(20), CGFloat(32)] {
            guide.observeCommittedStroke(tool: .pen, start: CGPoint(x: 15, y: y),
                                         end: CGPoint(x: 55, y: y), minY: y, maxY: y)
        }
        let now = CACurrentMediaTime()
        XCTAssertTrue(guide.updateFade(at: now))
        XCTAssertTrue(guide.updateFade(at: now + 5.6))
        XCTAssertFalse(guide.updateFade(at: now + 6.1))
        XCTAssertFalse(guide.updateFade(at: now + 7))
    }

    func testInvalidGestureCannotPoisonCameraAndFinalSpringFrameIsReported() {
        let physics = ViewportPhysicsController()
        physics.fitPageWidth(viewportSize: CGSize(width: 1180, height: 820))
        let center = physics.offset
        let scale = physics.scale
        physics.pan(delta: CGPoint(x: CGFloat.infinity, y: 3))
        physics.beginInertia(velocityPerSec: CGPoint(x: 2, y: CGFloat.nan))
        XCTAssertFalse(physics.setScale(2, anchorScreen: CGPoint(x: CGFloat.nan, y: 1)))
        XCTAssertFalse(physics.step(dt: .infinity))
        XCTAssertFalse(physics.step(dt: 1.0 / 120))
        XCTAssertEqual(physics.offset, center)
        XCTAssertEqual(physics.scale, scale)
        physics.offset.x += 0.125
        XCTAssertTrue(physics.step(dt: 1.0 / 120))
        XCTAssertEqual(physics.offset.x, center.x, accuracy: 0.0001)
        XCTAssertFalse(physics.step(dt: 1.0 / 120))
        XCTAssertEqual(A4SwipeDecision.evaluate(translation: CGPoint(x: -200, y: 0),
            velocity: CGPoint(x: -900, y: CGFloat.nan), duration: 0.2, viewportWidth: 1024,
            leftPageEdgeVisibleAtStart: true, rightPageEdgeVisibleAtStart: true,
            canGoPrev: true, canGoNext: true), 0)
    }

    func testRingBufferRoundTripAndMathBridge() {
        let dev: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                  UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16)
        let cfg = SFEngineConfig(
            device_id: dev,
            tile_pool_capacity: 64,
            max_live_vertices: 1024,
            max_compute_cubics: 2048,
            max_compute_styles: 256
        )
        guard let eng = sf_engine_create(cfg) else {
            return XCTFail("failed to create Rust engine")
        }
        defer { sf_engine_destroy(eng) }

        let pushed = sf_input_push_sample(
            eng,
            SFRawInputSample(
                x: 10, y: 20, force: 0.7, altitude: 1.0,
                azimuth_x: 1, azimuth_y: 0,
                timestamp_ns: 1_000_000, estimation_index: 0,
                stroke_seq: 1, phase: UInt8(SF_SAMPLE_PHASE_BEGAN),
                flags: UInt8(SF_SAMPLE_FLAG_IS_PENCIL), _pad: 0
            )
        )
        XCTAssertTrue(pushed)

        let deriv = RustMathBridge.calculate("x^3 - 2*x", op: 3)
        XCTAssertEqual(try? deriv.get(), "3*x^2 - 2")

        let store = WALNotebookStore()
        let exported = store.exportMathnoteV2(engine: eng)
        XCTAssertNotNil(exported)
        XCTAssertTrue(exported?.contains("\"sampifolioVersion\":2") ?? false)
    }

    @MainActor
    func testA4ViewportBoundsAndInPaperConstraints() {
        let physics = ViewportPhysicsController()
        let viewport = CGSize(width: 1180, height: 820)
        let page = CGSize(width: 1190, height: 1684)
        physics.isPagedA4 = true
        physics.fitPageWidth(viewportSize: viewport, pageSize: page)
        let centered = physics.offset

        // 1. Fitted A4 page locks centered with <= 36pt rubber-band overscroll
        physics.pan(delta: CGPoint(x: -500, y: -500))
        XCTAssertEqual(physics.offset.x, centered.x - ViewportPhysicsController.maxOverscroll, accuracy: 0.5)
        XCTAssertEqual(physics.offset.y, centered.y - ViewportPhysicsController.maxOverscroll, accuracy: 0.5)

        // 2. Spring-back settles cleanly to centered offset
        for _ in 0..<180 {
            if !physics.step(dt: 1.0 / 60.0) { break }
        }
        XCTAssertEqual(physics.offset.x, centered.x, accuracy: 0.5)
        XCTAssertEqual(physics.offset.y, centered.y, accuracy: 0.5)

        // 3. Zoomed-in A4 clamps strictly within margins
        physics.setScale(2.0, anchorScreen: CGPoint(x: viewport.width * 0.5, y: viewport.height * 0.5))
        physics.pan(delta: CGPoint(x: 9999, y: 9999))
        physics.clampOffsetToBounds()
        XCTAssertEqual(physics.offset.x, ViewportPhysicsController.marginX, accuracy: 0.5)
        XCTAssertEqual(physics.offset.y, ViewportPhysicsController.topMargin, accuracy: 0.5)

        // 4. Infinite canvas is completely unrestricted
        physics.isPagedA4 = false
        physics.offset = .zero
        physics.pan(delta: CGPoint(x: 2000, y: -3000))
        XCTAssertEqual(physics.offset, CGPoint(x: 2000, y: -3000))

        // 5. In-paper writing start-rejection & sample clamping
        XCTAssertFalse(CanvasMetalView.allowsStartOutsidePage(tool: .pen))
        XCTAssertFalse(CanvasMetalView.allowsStartOutsidePage(tool: .highlighter))
        XCTAssertFalse(CanvasMetalView.allowsStartOutsidePage(tool: .text))
        XCTAssertTrue(CanvasMetalView.allowsStartOutsidePage(tool: .hand))
        XCTAssertTrue(CanvasMetalView.allowsStartOutsidePage(tool: .lasso))

        let clamped = CanvasMetalView.clampWorldPointToPage(CGPoint(x: -50, y: 2000), pageSize: page, isPagedA4: true)
        XCTAssertEqual(clamped, CGPoint(x: 0.5, y: 1683.5))
        let unclamped = CanvasMetalView.clampWorldPointToPage(CGPoint(x: -50, y: 2000), pageSize: page, isPagedA4: false)
        XCTAssertEqual(unclamped, CGPoint(x: -50, y: 2000))
    }
}
