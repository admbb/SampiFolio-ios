import XCTest
import CSampiFolioCore
@testable import SFMath
@testable import SFStorage
@testable import SFModel
@testable import SFInkCanvas

final class SFInkEngineTests: XCTestCase {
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
