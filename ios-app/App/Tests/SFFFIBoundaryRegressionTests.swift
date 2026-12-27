import XCTest
import Metal
import SFModel
import SFMetalRenderer
import CSampiFolioCore
import SFPix2TextORT

/// Regression tests for Round 1 FFI boundary fixes (`FFI-04`, `FFI-05`, `FFI-08`, `FFI-09`).
final class SFFFIBoundaryRegressionTests: XCTestCase {

    @MainActor
    func testFrameCompositorTearDownCancelsPendingOffscreenCallbacks() throws {
        guard let ctx = MetalContext() else {
            throw XCTSkip("Metal context unavailable in this simulator environment")
        }
        guard let compositor = FrameCompositor(context: ctx, tileCapacity: 32) else {
            throw XCTSkip("FrameCompositor unavailable")
        }

        let cfg = SFEngineConfig(
            device_id: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16),
            tile_pool_capacity: 32,
            max_live_vertices: 256,
            max_compute_cubics: 256,
            max_compute_styles: 16
        )
        guard let engine = sf_engine_create(cfg) else {
            XCTFail("sf_engine_create returned nil")
            return
        }

        let exp = expectation(description: "Offscreen callback cancelled cleanly with nil")
        exp.assertForOverFulfill = true
        compositor.renderOffscreenCleanRegionAsync(
            engine: engine,
            pageIndex: 0,
            worldRect: CGRect(x: 0, y: 0, width: 200, height: 200),
            maxWaitSec: 2.0
        ) { image in
            XCTAssertNil(image)
            exp.fulfill()
        }

        // Tear down compositor and destroy engine immediately; queued work must not touch `engine`.
        compositor.tearDown()
        sf_engine_destroy(engine)

        wait(for: [exp], timeout: 3.0)

        // Subsequent calls after tearDown must immediately return nil.
        let expAfter = expectation(description: "Post-teardown offscreen call returns nil")
        guard let engine2 = sf_engine_create(cfg) else {
            XCTFail("sf_engine_create returned nil")
            return
        }
        defer { sf_engine_destroy(engine2) }
        compositor.renderOffscreenPageImageAsync(
            engine: engine2,
            pageIndex: 0,
            style: .blank,
            opacity: 1.0,
            densityScale: 1.0,
            theme: .warmIvory,
            pageFormulas: []
        ) { image in
            XCTAssertNil(image)
            expAfter.fulfill()
        }
        wait(for: [expAfter], timeout: 2.0)
    }

    func testCorruptUnderInkImageDoesNotTriggerRedrawLoop() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let cache = UnderInkCardTextureCache(device: device)
        let card = SFUnderInkCard(id: "invalid", worldRect: .zero, imageData: Data([1, 2, 3]))
        let redraw = expectation(description: "No redraw for a decoding failure")
        redraw.isInverted = true
        XCTAssertNil(cache.requestEntry(for: card) { redraw.fulfill() })
        wait(for: [redraw], timeout: 0.25)
    }

    func testSparseTilePoolConcurrentReadAndMemoryPressure() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let pool = SparseTilePool(device: device, capacity: 48, hotHeapSlots: 16)
        let group = DispatchGroup()
        let pressureDone = DispatchSemaphore(value: 0)

        DispatchQueue.global(qos: .userInitiated).async {
            for _ in 0..<25 {
                pool.releaseMemoryUnderPressure(keepCount: 16)
                pool.trim()
                _ = pool.allocatedSlotCount
            }
            pressureDone.signal()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            DispatchQueue.concurrentPerform(iterations: 4) { worker in
                for step in 0..<40 {
                    let slot = (worker * 11 + step) % pool.capacity
                    _ = pool.texture(forSlot: slot)
                    _ = pool.allocatedSlotCount
                }
            }
            group.leave()
        }

        XCTAssertEqual(group.wait(timeout: .now() + 10.0), .success)
        XCTAssertEqual(pressureDone.wait(timeout: .now() + 10.0), .success)
        XCTAssertGreaterThanOrEqual(pool.allocatedSlotCount, 0)
        XCTAssertLessThanOrEqual(pool.allocatedSlotCount, pool.capacity)
    }

    func testPix2TextRunRejectsInvalidInputSizeAndOverflow() {
        guard let fakeSession = OpaquePointer(bitPattern: 0x1000) else {
            XCTFail("Failed to construct dummy pointer")
            return
        }
        let dummyPixels: [Float] = [0.0, 0.0, 0.0]
        var outTokens = [Int64](repeating: 0, count: 8)
        var errBuf = [CChar](repeating: 0, count: 128)

        let capacity = Int32(outTokens.count)
        let noTokens = sf_p2t_run(fakeSession, dummyPixels, dummyPixels.count, 1, 1, 2, 0,
                                  &outTokens, capacity, &errBuf, errBuf.count)
        XCTAssertEqual(noTokens, -1)
        XCTAssertFalse(String(cString: errBuf).isEmpty)
        errBuf = [CChar](repeating: 0, count: 128)
        let rcHuge = sf_p2t_run(
            fakeSession,
            dummyPixels,
            dummyPixels.count,
            5000,
            1,
            2,
            4,
            &outTokens,
            Int32(outTokens.count),
            &errBuf,
            errBuf.count
        )
        XCTAssertEqual(rcHuge, -1)
        XCTAssertFalse(String(cString: errBuf).isEmpty)

        errBuf = [CChar](repeating: 0, count: 128)
        let rcNeg = sf_p2t_run(
            fakeSession,
            dummyPixels,
            dummyPixels.count,
            -1,
            1,
            2,
            4,
            &outTokens,
            Int32(outTokens.count),
            &errBuf,
            errBuf.count
        )
        XCTAssertEqual(rcNeg, -1)
        XCTAssertFalse(String(cString: errBuf).isEmpty)

        errBuf = [CChar](repeating: 0, count: 128)
        let rcMismatch = sf_p2t_run(
            fakeSession,
            dummyPixels,
            dummyPixels.count,
            16,
            1,
            2,
            4,
            &outTokens,
            Int32(outTokens.count),
            &errBuf,
            errBuf.count
        )
        XCTAssertEqual(rcMismatch, -1)
        XCTAssertFalse(String(cString: errBuf).isEmpty)
    }
}
