import XCTest
import CSampiFolioCore

final class SFCompatibilityTests: XCTestCase {
    func testStructSizesMatchRustABI() {
        XCTAssertEqual(MemoryLayout<SFRawInputSample>.size, 48)
        XCTAssertEqual(MemoryLayout<SFEngineConfig>.size, 32)
        XCTAssertEqual(MemoryLayout<SFLiveStrokeVertex>.size, 48)
        XCTAssertEqual(MemoryLayout<SFGpuCubicSegment>.size, 48)
        XCTAssertEqual(MemoryLayout<SFGpuStyleRecord>.size, 32)
        XCTAssertEqual(MemoryLayout<SFGpuTileDescriptor>.size, 32)
        XCTAssertEqual(MemoryLayout<SFGpuDrawQuad>.size, 64)
        XCTAssertEqual(MemoryLayout<SFGpuComputeConfig>.size, 64)
        XCTAssertEqual(MemoryLayout<SFGpuCameraUniform>.size, 96)
        XCTAssertEqual(sf_tile_size_px(), 512)
    }
}
