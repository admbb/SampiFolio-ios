import XCTest
import SFModel
@testable import SampiFolioApp
import CSampiFolioCore
@testable import SFStorage
@testable import SFNetwork
import SFOCRFeature

final class SFCompatibilityTests: XCTestCase {
    func testStructSizesMatchRustABI() {
        XCTAssertEqual(MemoryLayout<SFRawInputSample>.size, 48)
        XCTAssertEqual(MemoryLayout<SFEngineConfig>.size, 32)
        XCTAssertEqual(MemoryLayout<SFLiveStrokeVertex>.size, 48)
        XCTAssertEqual(MemoryLayout<SFGpuCubicSegment>.size, 48)
        XCTAssertEqual(MemoryLayout<SFGpuStyleRecord>.size, 32)
        XCTAssertEqual(MemoryLayout<SFGpuTileDescriptor>.size, 32)
        XCTAssertEqual(MemoryLayout<SFGpuTileDescriptor>.offset(of: \.segment_offset), 24)
        XCTAssertEqual(MemoryLayout<SFGpuTileDescriptor>.offset(of: \.segment_count), 28)
        XCTAssertEqual(MemoryLayout<SFSharedBuffers>.size, 48)
        XCTAssertEqual(MemoryLayout<SFSharedBuffers>.offset(of: \.style_ptr), 32)
        XCTAssertEqual(MemoryLayout<SFGpuDrawQuad>.size, 64)
        XCTAssertEqual(MemoryLayout<SFGpuDrawQuad>.offset(of: \.rotation_rad), 60)
        XCTAssertEqual(MemoryLayout<SFFrameOutput>.size, 40)
        XCTAssertEqual(MemoryLayout<SFFrameOutput>.offset(of: \.eraser_active), 7)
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

    func testTokenizerLoadsFromPartExtensionsAndYAMLFormats() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sf-tok-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let jsonPartURL = dir.appendingPathComponent("tokenizer.json.part")
        let jsonPayload = """
        {"model":{"vocab":{"\\\\frac":10,"x":11},"type":"BPE"},"added_tokens":[{"id":1,"content":"<s>","special":true},{"id":2,"content":"</s>","special":true}]}
        """
        try Data(jsonPayload.utf8).write(to: jsonPartURL)
        let jsonTok = try UniMERNetTokenizer.load(from: jsonPartURL)
        XCTAssertEqual(jsonTok.decode(tokenIDs: [1, 10, 11, 2]), "\\fracx")

        let yamlPartURL = dir.appendingPathComponent("PP-FormulaNet_plus-M_inference.yml.part")
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let yamlPayload = [
            "PostProcess:",
            "  character_dict:",
            "    fast_tokenizer_file:",
            "      added_tokens:",
            "      - content: <s>",
            "        id: 0",
            "        special: true",
            "      - content: </s>",
            "        id: 2",
            "        special: true",
            "      model:",
            "        vocab:",
            "          '!': 23",
            "          '\\alpha': 24",
            "      normalizer:",
            "        type: NFKC"
        ].joined(separator: "\r\n")
        var yamlData = Data(bom)
        yamlData.append(Data(yamlPayload.utf8))
        try yamlData.write(to: yamlPartURL)
        let yamlTok = try UniMERNetTokenizer.load(from: yamlPartURL)
        XCTAssertEqual(yamlTok.decode(tokenIDs: [0, 24, 23, 2]), "\\alpha!")
    }

    func testLatexSanitizerPreservesMismatchedOuterDelimiters() {
        XCTAssertEqual(SFLatexSanitizer.sanitize("\\(a\\) + \\(b\\)"), "\\(a\\) + \\(b\\)")
        XCTAssertEqual(SFLatexSanitizer.sanitize("\\[x^2\\]"), "x^2")
        XCTAssertEqual(SFLatexSanitizer.sanitize("$$a$$ + $$b$$"), "$$a$$ + $$b$$")
        XCTAssertEqual(SFLatexSanitizer.sanitize("$x + y$"), "x + y")
    }

    func testWindowLayoutStoreClampsNarrowAndNonFiniteFrames() {
        let narrow = CGRect(x: 0, y: 0, width: 280, height: 220)
        let raw = CGRect(x: CGFloat.nan, y: -50, width: 600, height: 500)
        let clamped = WindowLayoutStore.load(key: "unit-test-nonexistent-\(UUID().uuidString)", defaultFrame: raw, within: narrow)
        XCTAssertTrue(clamped.origin.x.isFinite && clamped.origin.y.isFinite)
        XCTAssertTrue(narrow.contains(clamped))
    }

    func testNotebookMetaDecodesWithMissingOptionalFields() throws {
        let minimal = Data(#"{"id":"nb-1","title":"Legacy"}"#.utf8)
        let meta = try JSONDecoder().decode(SFNotebookMeta.self, from: minimal)
        XCTAssertEqual(meta.id, "nb-1")
        XCTAssertEqual(meta.title, "Legacy")
        XCTAssertNil(meta.customCoverImageName)
        XCTAssertFalse(meta.isFavorite)
        XCTAssertEqual(SFBookCover.allCases.count, 8)
    }

    func testNotebookCoverPersistencePathSafetyAndCascadeDelete() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sf-cover-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = NotebookLibraryStore(rootURL: tmp)

        XCTAssertNil(store.coverImageURL(fileName: "../evil.jpg"))
        XCTAssertNil(store.coverImageURL(fileName: "sub/cover.jpg"))
        XCTAssertNil(store.coverImageURL(fileName: "a\\b.jpg"))

        var nb = store.createNotebook(title: "封面测试", subject: "高等数学", cover: .indigo, style: .grid, theme: .warmIvory)
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let fileName = store.saveCoverImageData(fakeJPEG, for: nb.id)
        XCTAssertNotNil(fileName)
        let url = store.coverImageURL(fileName: fileName)
        XCTAssertNotNil(url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url!.path))

        nb.customCoverImageName = fileName
        nb.isFavorite = true
        XCTAssertTrue(store.updateNotebook(nb))
        let reloaded = store.loadNotebooks().first(where: { $0.id == nb.id })
        XCTAssertEqual(reloaded?.cover, .indigo)
        XCTAssertEqual(reloaded?.customCoverImageName, fileName)
        XCTAssertEqual(reloaded?.isFavorite, true)

        store.deleteNotebook(id: nb.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url!.path))
    }
}
