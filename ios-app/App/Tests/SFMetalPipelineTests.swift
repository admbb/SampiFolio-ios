import Foundation
import XCTest
import Metal
import CoreGraphics
import CSampiFolioCore
import SFModel
@testable import SFMetalRenderer

final class SFMetalPipelineTests: XCTestCase {
    func testSharedCameraAndInkLayouts() {
        XCTAssertEqual(MemoryLayout<SFRawInputSample>.stride, 48)
        XCTAssertEqual(MemoryLayout<SFGpuCameraUniform>.stride, 112)
        XCTAssertEqual(MemoryLayout<SFGpuComputeConfig>.stride, 64)
        XCTAssertEqual(MemoryLayout<SFGpuDrawQuad>.stride, 64)
        XCTAssertEqual(MemoryLayout<SFOverlayUniform>.stride, 32)
        XCTAssertEqual(MemoryLayout<SFShaderFlatSegment>.stride, 32)
        XCTAssertEqual(MemoryLayout<SFGpuTileDescriptor>.stride, 32)
        XCTAssertEqual(MemoryLayout<SFLiveStrokeVertex>.stride, MemoryLayout<SFShaderLiveVertex>.stride)
        XCTAssertEqual(MemoryLayout<SFGpuCubicSegment>.stride, MemoryLayout<SFShaderCubicSegment>.stride)
        XCTAssertEqual(MemoryLayout<SFGpuStyleRecord>.stride, MemoryLayout<SFShaderStyleRecord>.stride)
        XCTAssertEqual(MemoryLayout<SFGpuCameraUniform>.offset(of: \.paper_style), 88)
        XCTAssertEqual(MemoryLayout<SFGpuDrawQuad>.offset(of: \.rotation_rad), 60)
    }

    func testLiveAndComputeBindingsDoNotAlias() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let pool = try XCTUnwrap(UnifiedBufferPool(device: device))
        XCTAssertEqual(pool.liveVertexBuffers.count, 3)
        XCTAssertNil(UnifiedBufferPool.makeStage(device: device, capacity: 0))
        XCTAssertNil(UnifiedBufferPool.makeStage(device: device, capacity: UnifiedBufferPool.denseLimit + 1))
        for i in pool.liveVertexBuffers.indices {
            let live = pool.liveBinding(frameIndex: i)
            XCTAssertEqual(live.live_vertex_cap, UInt32(UnifiedBufferPool.maxLiveVertices))
            XCTAssertNotNil(live.live_vertex_ptr)
            XCTAssertNil(live.cubic_ptr)
            XCTAssertNil(live.style_ptr)
            XCTAssertEqual(pool.liveVertexBuffers[i].length % 16_384, 0)
            for j in 0..<i {
                XCTAssertNotEqual(live.live_vertex_ptr, pool.liveBinding(frameIndex: j).live_vertex_ptr)
            }
        }
        for stage in pool.computeStages {
            let compute = pool.computeBinding(stage: stage)
            XCTAssertNil(compute.live_vertex_ptr)
            XCTAssertEqual(compute.live_vertex_cap, 0)
            XCTAssertEqual(compute.cubic_cap, UInt32(UnifiedBufferPool.maxComputeCubics))
            XCTAssertGreaterThanOrEqual(compute.style_cap, compute.cubic_cap + 2)
        }
    }

    func testCameraConversionScissorAndDrawLimits() {
        let size = CGSize(width: 1024, height: 768)
        XCTAssertTrue(FrameCompositor.validCamera(size, .zero, 0.35, 2))
        XCTAssertFalse(FrameCompositor.validCamera(.zero, .zero, 1, 2))
        XCTAssertFalse(FrameCompositor.validCamera(size, .zero, .greatestFiniteMagnitude, 2))
        XCTAssertFalse(FrameCompositor.validCamera(size, CGPoint(x: CGFloat.infinity, y: 0), 1, 2))
        XCTAssertEqual(FrameCompositor.pixelEdge(64, scale: 2, offset: -3, viewport: 250, pixels: 501), 250)
        XCTAssertEqual(FrameCompositor.pixelEdge(-50, scale: 2, offset: 0, viewport: 250, pixels: 501), 0)
        XCTAssertEqual(FrameCompositor.pixelEdge(500, scale: 2, offset: 0, viewport: 250, pixels: 501), 501)
        var draw = SFGpuTileDescriptor()
        draw.segment_offset = 5
        draw.segment_count = 3
        XCTAssertTrue(FrameCompositor.validLiveDraw(draw, vertexCount: 8))
        XCTAssertFalse(FrameCompositor.validLiveDraw(draw, vertexCount: 7))
        draw.segment_offset = .max
        XCTAssertFalse(FrameCompositor.validLiveDraw(draw, vertexCount: .max))
        draw.segment_offset = 0
        draw.segment_count = .max
        XCTAssertFalse(FrameCompositor.validLiveDraw(draw, vertexCount: .max))
    }

    func testFormulaKeysPreserveDelimitersAndExtremeScaleIsClamped() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 60)
        var first = SFFormulaItem(id: "a|b", worldRect: rect, latex: "c")
        let second = SFFormulaItem(id: "a", worldRect: rect, latex: "b|c")
        let key = FormulaAtlasBridge.CacheKey(first)
        XCTAssertNotEqual(key, FormulaAtlasBridge.CacheKey(second))
        first.worldRect.origin.x += 50
        XCTAssertEqual(key, FormulaAtlasBridge.CacheKey(first))
        XCTAssertEqual(FormulaAtlasBridge.targetBucket(for: first, effectiveScale: .infinity, cachedNaturalSize: nil), 6)
    }

    @MainActor
    func testDocumentResetReleasesSlotsAndCancelsOldExportOnce() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let context = try XCTUnwrap(MetalContext())
        let compositor = try XCTUnwrap(FrameCompositor(context: context, tileCapacity: 32))
        var config = SFEngineConfig()
        config.tile_pool_capacity = 32
        let engine = try XCTUnwrap(sf_engine_create(config))
        defer {
            compositor.tearDown()
            sf_engine_destroy(engine)
        }
        let pool = compositor.tilePool
        let texture = try XCTUnwrap(pool.acquireStagingTexture())
        XCTAssertNil(pool.swapTexture(texture, intoSlot: 0))
        XCTAssertEqual(pool.allocatedSlotCount, 1)
        let done = expectation(description: "Old export cannot survive a document switch")
        done.assertForOverFulfill = true
        let card = SFUnderInkCard(id: "missing", worldRect: CGRect(x: 0, y: 0, width: 10, height: 10),
                                  imageData: Data(), imageDataProvider: {
            XCTAssertFalse(Thread.isMainThread)
            return nil
        })
        compositor.renderOffscreenPageImageAsync(engine: engine, pageIndex: 0,
            pageSize: CGSize(width: 64, height: 64), style: .blank, opacity: 1, densityScale: 1,
            theme: .pureWhite, pageFormulas: [], pageUnderInkCards: [card]) { image in
            XCTAssertNil(image)
            done.fulfill()
        }
        compositor.resetDocument()
        XCTAssertEqual(pool.allocatedSlotCount, 0)
        XCTAssertNil(pool.texture(forSlot: 0))
        wait(for: [done], timeout: 2)
        XCTAssertEqual(compositor.underInkCardCache.cachedCount, 0)
        XCTAssertFalse(compositor.underInkCardCache.hasFailed(for: card))
    }

    @MainActor
    func testPDFTileOrientationClippingAndParentUV() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let rasterizer = PDFTileRasterizer(tilePool: SparseTilePool(device: device, capacity: 32))
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 1190, height: 400)
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        pdf.fill(CGRect(x: 0, y: 200, width: 1190, height: 200))
        pdf.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        pdf.fill(CGRect(x: 0, y: 0, width: 1190, height: 200))
        pdf.endPDFPage()
        pdf.closePDF()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try (data as Data).write(to: url)
        defer {
            rasterizer.closePDF()
            try? FileManager.default.removeItem(at: url)
        }
        XCTAssertEqual(rasterizer.loadPDF(url: url), 1)
        XCTAssertNil(rasterizer.requestTile(pageIndex: .max, lodLevel: 0, tileX: 0, tileY: 0, onReady: {}))
        let ready = expectation(description: "PDF tile uploaded")
        XCTAssertNil(rasterizer.requestTile(pageIndex: 0, lodLevel: 0, tileX: 0, tileY: 0) { ready.fulfill() })
        wait(for: [ready], timeout: 5)
        let tile = try XCTUnwrap(rasterizer.requestTile(pageIndex: 0, lodLevel: 0, tileX: 0, tileY: 0, onReady: {}))
        func pixel(_ texture: MTLTexture, _ y: Int) -> SIMD4<UInt8> {
            var value = SIMD4<UInt8>(repeating: 0)
            withUnsafeMutableBytes(of: &value) { bytes in
                texture.getBytes(bytes.baseAddress!, bytesPerRow: 4, from: MTLRegionMake2D(10, y, 1, 1), mipmapLevel: 0)
            }
            return value
        }
        XCTAssertEqual(tile.pixelFormat, .rgba8Unorm)
        XCTAssertEqual(pixel(tile, 40).w, 255)
        XCTAssertGreaterThan(pixel(tile, 40).x, 200)
        XCTAssertLessThan(pixel(tile, 40).z, 50)
        XCTAssertGreaterThan(pixel(tile, 300).z, 200)
        XCTAssertEqual(pixel(tile, 399).w, 255)
        XCTAssertEqual(pixel(tile, 400).w, 0)
        XCTAssertEqual(pixel(tile, 450).w, 0)
        let upgraded = expectation(description: "Higher LOD uploaded")
        let fallback = try XCTUnwrap(rasterizer.displayTile(pageIndex: 0, lodLevel: 1, tileX: 1, tileY: 0) { upgraded.fulfill() })
        XCTAssertTrue(fallback.texture === tile)
        XCTAssertEqual(fallback.uv.x, 0.5)
        XCTAssertEqual(fallback.uv.y, 0)
        XCTAssertEqual(fallback.uv.z, 1)
        XCTAssertEqual(fallback.uv.w, 0.5)
        wait(for: [upgraded], timeout: 5)
        // At 2x the 800-pixel page spans two tile rows. Only 288 rows of
        // the second tile are on the page, all in the blue lower half.
        let bottomReady = expectation(description: "Second PDF tile row uploaded")
        XCTAssertNil(rasterizer.requestTile(pageIndex: 0, lodLevel: 1, tileX: 1, tileY: 1) { bottomReady.fulfill() })
        wait(for: [bottomReady], timeout: 5)
        let bottom = try XCTUnwrap(rasterizer.requestTile(pageIndex: 0, lodLevel: 1, tileX: 1, tileY: 1, onReady: {}))
        XCTAssertGreaterThan(pixel(bottom, 0).z, 200)
        XCTAssertGreaterThan(pixel(bottom, 287).z, 200)
        XCTAssertEqual(pixel(bottom, 288).w, 0)
        rasterizer.trimCache(keepingPage: 0, maxRetained: -1)
        XCTAssertEqual(rasterizer.cachedTileCount, 0)

        let stale = expectation(description: "Old PDF completion was suppressed")
        stale.isInverted = true
        XCTAssertNil(rasterizer.requestTile(pageIndex: 0, lodLevel: 0, tileX: 0, tileY: 0) { stale.fulfill() })
        rasterizer.closePDF()
        XCTAssertEqual(rasterizer.loadPDF(url: url), 1)
        let fresh = expectation(description: "New document can request the same coordinate")
        XCTAssertNil(rasterizer.requestTile(pageIndex: 0, lodLevel: 0, tileX: 0, tileY: 0) { fresh.fulfill() })
        wait(for: [fresh], timeout: 5)
        wait(for: [stale], timeout: 0.05)
        XCTAssertEqual(rasterizer.cachedTileCount, 1)
    }

    func testMetal3LibraryLoadsAllPipelinesIfDeviceAvailable() {
        guard MTLCreateSystemDefaultDevice() != nil else {
            // Headless CI simulator without Metal GPU
            return
        }
        guard let ctx = MetalContext() else {
            return XCTFail("MetalContext failed to compile or load default.metallib shaders")
        }
        XCTAssertNotNil(ctx.library.makeFunction(name: "live_stroke_vs"))
        XCTAssertNotNil(ctx.library.makeFunction(name: "live_stroke_fs"))
        XCTAssertNotNil(ctx.library.makeFunction(name: "path_flatten_cs"))
        XCTAssertNotNil(ctx.library.makeFunction(name: "tile_binning_cs"))
        XCTAssertNotNil(ctx.library.makeFunction(name: "fine_raster_aa_cs"))
        XCTAssertNotNil(ctx.library.makeFunction(name: "paper_backdrop_vs"))
        XCTAssertNotNil(ctx.library.makeFunction(name: "tile_quad_vs"))
        XCTAssertNotNil(ctx.library.makeFunction(name: "hover_reticle_vs"))
        XCTAssertNotNil(ctx.library.makeFunction(name: "hover_reticle_fs"))
        XCTAssertNotNil(ctx.library.makeFunction(name: "tile_quad_fs"))
        XCTAssertNotNil(ctx.library.makeFunction(name: "paper_backdrop_fs"))
    }
}
