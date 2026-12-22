import XCTest
import Metal
@testable import SFMetalRenderer

final class SFMetalPipelineTests: XCTestCase {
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
    }
}
