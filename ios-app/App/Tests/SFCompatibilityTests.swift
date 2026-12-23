import XCTest
import SFModel
@testable import SampiFolioApp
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

    func testOverlayCodableMatchesWorkspaceBridge() throws {
        let raw = """
        {
          "bookmarked": true,
          "cards": [
            {
              "formula": {
                "_0": {
                  "id": "f",
                  "latex": "x^2",
                  "worldRect": [
                    [
                      11,
                      22
                    ],
                    [
                      420,
                      96
                    ]
                  ],
                  "fontSize": 34,
                  "tintARGB": 4279179050
                }
              }
            },
            {
              "image": {
                "_0": {
                  "id": "i",
                  "fileName": "i.png",
                  "caption": "图",
                  "worldRect": [
                    [
                      0,
                      0
                    ],
                    [
                      100,
                      50
                    ]
                  ]
                },
                "_1": "AQID"
              }
            }
          ]
        }
        """
        let page = try JSONDecoder().decode(PageOverlay.self, from: Data(raw.utf8))
        XCTAssertTrue(page.valid)
        XCTAssertTrue(page.bookmarked)
        XCTAssertEqual(page.cards.first?.rect.origin, CGPoint(x: 11, y: 22))
        XCTAssertEqual(try JSONDecoder().decode(PageOverlay.self, from: JSONEncoder().encode(page)), page)
        var invalid = page
        invalid.cards[0].rect.size.width = 0
        XCTAssertFalse(invalid.valid)
    }

    func testWebDAVRejectsCleartextBeforeNetworking() async {
        let client = WebDavSyncClient(endpoint: URL(string: "http://example.invalid/root")!)
        let result = await client.checkReachability(username: "test", password: "unused")
        guard case .unreachable = result else { return XCTFail("expected rejection") }
        XCTAssertEqual(client.endpoint.pathComponents.last, "root")
    }

    func testCollabEndpointSecurityPolicy() {
        XCTAssertTrue(CollabSecurityPolicy.isAllowedEndpoint(URL(string: "wss://collab.example.com/ws")!))
        XCTAssertTrue(CollabSecurityPolicy.isAllowedEndpoint(URL(string: "ws://192.168.100.159:8787/ws")!))
        XCTAssertTrue(CollabSecurityPolicy.isAllowedEndpoint(URL(string: "ws://teacher.local:8787/ws")!))
        XCTAssertFalse(CollabSecurityPolicy.isTrustedLocalHost("teacher.ts.net"))
        XCTAssertFalse(CollabSecurityPolicy.isTrustedLocalHost("10.0.0.1.example"))
        XCTAssertFalse(CollabSecurityPolicy.isTrustedLocalHost("10..0.0.1"))
        XCTAssertFalse(CollabSecurityPolicy.isAllowedEndpoint(URL(string: "ws://public.example.com:8787/ws")!))
    }
}
