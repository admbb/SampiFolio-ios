import XCTest
import SFModel
@testable import SampiFolioApp
import CSampiFolioCore
@testable import SFStorage
@testable import SFNetwork
@testable import SFOCRFeature
import UIKit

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

    func testOCRFormulaRepairKeepsPairsAndClosesNestedEnvironments() {
        let repair = UniMERNetTokenizer.postProcessFormula
        XCTAssertEqual(repair(#"\left. \left(x\right)"#), #"\left(x\right)"#)
        XCTAssertEqual(repair(#"\right)x\left("#), ")x(")
        XCTAssertEqual(repair(#"\middle|x"#), "|x")
        XCTAssertEqual(repair(#"\mathring\mathrm{A}"#), #"\mathring{\mathrm{A}}"#)
        XCTAssertEqual(repair(#"\begin{array}{c}\begin{matrix}x"#),
                       #"\begin{array}{c}\begin{matrix}x \end{matrix} \end{array}"#)
        XCTAssertEqual(repair(#"\\begin{matrix}x"#), #"\\begin{matrix}x"#)
    }

    func testOCRTokenizerRejectsInvalidIDsAndBoundsDecode() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        for value in ["true", "-1", "4.5", "500000", "null"] {
            try Data(#"{"model":{"vocab":{"x":\#(value)}}}"#.utf8).write(to: url)
            XCTAssertThrowsError(try UniMERNetTokenizer.load(from: url))
        }
        let token = String(repeating: "a", count: 33_000)
        try JSONSerialization.data(withJSONObject: ["model": ["vocab": [token: 9]]]).write(to: url)
        let tokenizer = try UniMERNetTokenizer.load(from: url)
        XCTAssertEqual(tokenizer.decode(tokenIDs: [-1, 9, 2, 9]), token)
        XCTAssertEqual(tokenizer.decode(tokenIDs: [9, 9]), "")
    }

    func testOCRIndentlessYAMLAddedTokens() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".yml")
        defer { try? FileManager.default.removeItem(at: url) }
        let yaml = """
        added_tokens:
        - id: 10
          content: '<skip>'
          special: true
        - content: 'y'
          id: 11
        model:
          vocab:
            'x': 9
            'bad': 10
        """
        try Data(yaml.utf8).write(to: url)
        let tokenizer = try UniMERNetTokenizer.load(from: url)
        XCTAssertEqual(tokenizer.decode(tokenIDs: [9, 10, 11, 2, 9]), "xy")
    }

    func testOCROnlineModeAndStructuredContent() throws {
        let text = OnlineOcrClient.prompts(mode: .text, custom: "formula")
        XCTAssertFalse(text.user.contains("LaTeX"))
        XCTAssertNotEqual(text.system, "formula")
        XCTAssertEqual(OnlineOcrClient.prompts(mode: .formula, custom: "formula").system, "formula")
        let parts = [["text": "```latex\r\n"], ["text": "$$x＋1$$\r\n```"]]
        let data = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": parts]]]])
        XCTAssertEqual(try OnlineOcrClient.parseResponse(data, mode: .formula), "x+1")
        XCTAssertEqual(try OnlineOcrClient.parseResponse(data, mode: .text), "```latex\r\n$$x＋1$$\r\n```")
        let truncated = #"{"choices":[{"finish_reason":"length","message":{"content":"x"}}]}"#
        XCTAssertThrowsError(try OnlineOcrClient.parseResponse(Data(truncated.utf8), mode: .text))
        XCTAssertThrowsError(try OnlineOcrClient.parseResponse(Data("{}".utf8), mode: .formula))
    }

    func testOCRRejectsUnsafeEndpointAndMismatchedRanges() {
        for url in ["http://example.org", "https://u@example.org", "https://example.org/?key=1", "https://example.org/#abc"] {
            XCTAssertNil(OnlineOcrClient.validatedBaseURL(url))
        }
        XCTAssertEqual(OnlineOcrClient.validatedBaseURL(" https://example.org/v1/ ")?.path, "/v1")
        XCTAssertTrue(FormulaModelStore.matchesContentRange("bytes 4-9/10", offset: 4, size: 10))
        XCTAssertTrue(FormulaModelStore.matchesContentRange("bytes 4-9/*", offset: 4, size: 10))
        for range in ["bytes 3-9/10", "bytes 4-2/10", "bytes 4-9/no", "bytes 4-10/10", "bytes 4-9/11"] {
            XCTAssertFalse(FormulaModelStore.matchesContentRange(range, offset: 4, size: 10))
        }
    }

    @MainActor
    func testOCREditSupersedesInFlightRecognitionAndQueuedRetry() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { _ in }
        let vc = OCRResultViewController(sourceImage: image, mode: .formula)
        var requests = 0
        var pending: ((FormulaRecognitionOutcome) -> Void)?
        vc.recognizeLocal = { _, _, completion in
            requests += 1
            pending = completion
        }
        vc.loadViewIfNeeded()
        vc.switchMode(.text)
        func editor(in view: UIView) -> UITextView? {
            if let field = view as? UITextView { return field }
            for child in view.subviews {
                if let field = editor(in: child) { return field }
            }
            return nil
        }
        let field = try XCTUnwrap(editor(in: vc.view))
        field.text = "手动修订"
        vc.textViewDidChange(field)
        let complete = try XCTUnwrap(pending)
        complete(.visionText(text: "旧结果"))
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(field.text, "手动修订")
    }

    @MainActor
    func testOCRImageOrientationAndBlankPreprocessing() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let blank = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 12), format: format).image { _ in }
        let cg = try XCTUnwrap(blank.cgImage)
        XCTAssertNil(UniMERNetPreprocessor.makeInputTensor(from: cg))
        XCTAssertNil(Pix2TextPreprocessor.makeInputTensor(from: cg))
        let rotated = UIImage(cgImage: cg, scale: 2, orientation: .right)
        let upright = try XCTUnwrap(OCRResultViewController.uprightImage(rotated))
        XCTAssertEqual(upright.width, 12)
        XCTAssertEqual(upright.height, 24)
        XCTAssertNil(OCRResultViewController.uprightImage(UIImage()))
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
