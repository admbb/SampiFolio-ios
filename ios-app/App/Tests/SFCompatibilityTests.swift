import XCTest
import CSampiFolioCore
@testable import SFStorage
@testable import SFNetwork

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
        XCTAssertEqual(MemoryLayout<SFGpuCameraUniform>.size, 112)
        XCTAssertEqual(sf_tile_size_px(), 512)
    }

    func testNotebookIdBlocksPathTraversal() {
        XCTAssertTrue(WALNotebookStore.isSafeIdentifier("math-note_2026"))
        XCTAssertFalse(WALNotebookStore.isSafeIdentifier(""))
        XCTAssertFalse(WALNotebookStore.isSafeIdentifier("../evil"))
        XCTAssertFalse(WALNotebookStore.isSafeIdentifier("a/b"))
        XCTAssertFalse(WALNotebookStore.isSafeIdentifier("a\\b"))
        XCTAssertFalse(WALNotebookStore.isSafeIdentifier("a.b"))

        let store = WALNotebookStore(documentsRoot: FileManager.default.temporaryDirectory)
        XCTAssertNil(store.walURL(for: "../../Library/Caches/evil"))
        XCTAssertNotNil(store.walURL(for: "safe-book-1"))
    }

    func testCollabEndpointSecurityPolicy() {
        XCTAssertTrue(CollabSecurityPolicy.isAllowedEndpoint(URL(string: "wss://collab.example.com/ws")!))
        XCTAssertTrue(CollabSecurityPolicy.isAllowedEndpoint(URL(string: "ws://192.168.100.159:8787/ws")!))
        XCTAssertTrue(CollabSecurityPolicy.isAllowedEndpoint(URL(string: "ws://teacher.local:8787/ws")!))
        XCTAssertFalse(CollabSecurityPolicy.isAllowedEndpoint(URL(string: "ws://public.example.com:8787/ws")!))
    }
}
