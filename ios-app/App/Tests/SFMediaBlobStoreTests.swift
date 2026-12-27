import XCTest
import UIKit
import SFModel
import SFStorage
import SFMetalRenderer
@testable import SampiFolioApp

final class SFMediaBlobStoreTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sf-media-blob-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testGeoModelCopyIsolationAndExport() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let model = String(repeating: "YQAA", count: 153_600)
        let geo = SFGeoGebraCard(worldRect: CGRect(x: 10, y: 20, width: 300, height: 240), ggbBase64: model)
        let inline = PageOverlay(cards: [.geogebra(geo, Data([1, 2, 3]))])
        let result = try WorkspaceOverlayStore.externalizeMediaIfNeeded(inline, using: store)
        var page = result.page
        XCTAssertEqual(result.newBlobs.count, 2)
        guard case .geogebra(let original, _) = page.cards[0] else { return XCTFail() }
        let hash = try XCTUnwrap(original.ggbAssetHash)
        XCTAssertTrue(original.ggbBase64.isEmpty)
        XCTAssertEqual(store.load(hash: hash), Data(model.utf8))
        for _ in 0..<5 {
            let copy = WorkspaceOverlayStore.cloneCard(page.cards[0], offsetBy: 0)
            page.cards.append(copy)
        }
        XCTAssertEqual(Set(page.cards.map(\.cardID)).count, 6)
        XCTAssertEqual(page.referencedAssetHashes().count, 2)
        XCTAssertLessThan(try JSONEncoder().encode(page).count, 16_384)
        guard case .geogebra(var copy, _) = page.cards[1] else { return XCTFail() }
        copy.ggbBase64 = "Yg=="
        page.cards[1] = .geogebra(copy, Data([4, 5]))
        let changed = try WorkspaceOverlayStore.externalizeMediaIfNeeded(page, using: store).page
        XCTAssertEqual(changed.cards[0], result.page.cards[0])
        XCTAssertEqual(changed.referencedAssetHashes().count, 4)
        let overlay = String(decoding: try JSONEncoder().encode(changed), as: UTF8.self)
        let newPageJSON = try XCTUnwrap(WorkspaceOverlayStore.duplicatedOverlay(overlay))
        let newPage = try JSONDecoder().decode(PageOverlay.self, from: Data(newPageJSON.utf8))
        XCTAssertTrue(Set(newPage.cards.map(\.cardID)).isDisjoint(with: changed.cards.map(\.cardID)))
        XCTAssertEqual(newPage.referencedAssetHashes(), changed.referencedAssetHashes())
        let json = "{\"pages\":[{\"sfOverlay\":\(overlay)}],\"media_blobs\":{}}"
        let archive = SFMathnoteBlobCodec.hydrateMediaBlobsForExport(mathnoteJSON: json, blobStore: store)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(archive.utf8)) as? [String: Any])
        let table = try XCTUnwrap(root["media_blobs"] as? [String: String])
        XCTAssertEqual(table[hash], Data(model.utf8).base64EncodedString())
    }

    func testPutLoadDeduplicationAndVerification() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let bytes = Data(repeating: 0xAB, count: 4096)

        let h1 = try store.put(bytes)
        XCTAssertTrue(SFMediaBlobStore.isValidHash(h1))
        for _ in 0..<4 {
            let h = try store.put(bytes)
            XCTAssertEqual(h, h1)
        }

        let files = try FileManager.default.contentsOfDirectory(at: store.blobsDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)

        store.purgeMemoryCache()
        XCTAssertEqual(store.load(hash: h1, verifyChecksum: true), bytes)

        let wrongHash = String(repeating: "0", count: 64)
        XCTAssertThrowsError(try store.putVerified(bytes, expectedHash: wrongHash)) { err in
            guard case SFMediaBlobError.hashMismatch = err else {
                return XCTFail("Expected hashMismatch, got \(err)")
            }
        }
        XCTAssertThrowsError(try store.put(Data())) { err in
            XCTAssertEqual(err as? SFMediaBlobError, .emptyData)
        }
        let oversized = Data(count: SFMediaBlobStore.maxBlobBytes + 1)
        XCTAssertThrowsError(try store.put(oversized)) { err in
            guard case SFMediaBlobError.exceedsMaxSize = err else {
                return XCTFail("Expected exceedsMaxSize, got \(err)")
            }
        }

        // Dual-state fallback resolution
        let inlineFallback = Data([1, 2, 3, 4])
        XCTAssertEqual(store.resolve(assetHash: h1, fallbackInline: inlineFallback), bytes)
        XCTAssertEqual(store.resolve(assetHash: nil, fallbackInline: inlineFallback), inlineFallback)
        XCTAssertEqual(store.resolve(assetHash: wrongHash, fallbackInline: inlineFallback), inlineFallback)
        XCTAssertNil(store.resolve(assetHash: wrongHash, fallbackInline: Data()))
    }

    func testTenLargeImagesExternalizeUnderTenKilobytes() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        var cards: [OverlayCard] = []
        for i in 0..<10 {
            var payload = Data(repeating: UInt8(i + 1), count: 1_100_000)
            payload[0] = 0x89; payload[1] = 0x50; payload[2] = 0x4E; payload[3] = 0x47
            let card = SFImageCard(
                id: "slide-\(i)",
                worldRect: CGRect(x: CGFloat(i * 40), y: 0, width: 400, height: 300),
                fileName: "slide-\(i).png",
                caption: "Slide \(i)"
            )
            cards.append(.image(card, payload))
        }

        let (externalized, newBlobs) = try WorkspaceOverlayStore.externalizeMediaIfNeeded(
            PageOverlay(cards: cards),
            using: store
        )
        XCTAssertEqual(newBlobs.count, 10)
        XCTAssertTrue(externalized.valid)

        let encoded = try JSONEncoder().encode(externalized)
        XCTAssertLessThan(encoded.count, 10 * 1024, "Externalized PageOverlay JSON must stay well under 10 KB")

        let decoded = try JSONDecoder().decode(PageOverlay.self, from: encoded)
        XCTAssertEqual(decoded.referencedAssetHashes().count, 10)

        // Zero-byte clone preserves assetHash and empty Data()
        let cloned = WorkspaceOverlayStore.cloneCard(decoded.cards[0], offsetBy: 20)
        guard case .image(let clonedCard, let clonedData) = cloned,
              case .image(let origCard, _) = decoded.cards[0] else {
            return XCTFail("Expected .image cards")
        }
        XCTAssertNotEqual(clonedCard.id, origCard.id)
        XCTAssertEqual(clonedCard.assetHash, origCard.assetHash)
        XCTAssertEqual(clonedCard.assetByteCount, origCard.assetByteCount)
        XCTAssertTrue(clonedData.isEmpty)

        // Pass 2b underInkCard uses contentKey derived from assetHash and lazy provider
        let underInk = try XCTUnwrap(decoded.cards[0].underInkCard(blobStore: store))
        XCTAssertTrue(underInk.imageData.isEmpty)
        XCTAssertTrue(underInk.contentKey.hasPrefix("blob|"))
        XCTAssertEqual(underInk.resolveImageData()?.count, 1_100_000)
    }

    func testLegacyInlineJSONDecodesAndLazyMigrates() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let inlineBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let b64 = inlineBytes.base64EncodedString()
        let legacyJSON = """
        {
          "bookmarked": false,
          "cards": [
            {
              "image": {
                "_0": {
                  "id": "legacy-img",
                  "worldRect": [[10, 20], [300, 200]],
                  "fileName": "old.png",
                  "caption": "old"
                },
                "_1": "\(b64)"
              }
            },
            {
              "geogebra": {
                "_0": {
                  "id": "legacy-ggb",
                  "worldRect": [[30, 40], [320, 240]],
                  "title": "ggb",
                  "mode": "graphing",
                  "ggbBase64": "UEsDBAo=",
                  "aspectPreset": "window",
                  "updatedAt": 123
                },
                "_1": "\(b64)"
              }
            }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(PageOverlay.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.valid)
        guard case .image(let img, let imgData) = decoded.cards[0],
              case .geogebra(let ggb, let ggbData) = decoded.cards[1] else {
            return XCTFail("Expected legacy image + geogebra")
        }
        XCTAssertNil(img.assetHash)
        XCTAssertEqual(imgData, inlineBytes)
        XCTAssertNil(ggb.assetHash)
        XCTAssertEqual(ggbData, inlineBytes)

        let (migrated, _) = try WorkspaceOverlayStore.externalizeMediaIfNeeded(decoded, using: store)
        guard case .image(let mImg, let mImgData) = migrated.cards[0],
              case .geogebra(let mGgb, let mGgbData) = migrated.cards[1] else {
            return XCTFail("Expected migrated cards")
        }
        XCTAssertNotNil(mImg.assetHash)
        XCTAssertTrue(mImgData.isEmpty)
        XCTAssertNotNil(mGgb.assetHash)
        XCTAssertTrue(mGgbData.isEmpty)
        XCTAssertEqual(mImg.assetHash, mGgb.assetHash)
    }

    @MainActor
    func testCanvasClipboardResolvesExternalizedImage() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let png = try XCTUnwrap(
            UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { ctx in
                UIColor.systemBlue.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            }
        )
        let hash = try store.put(png)
        let extCard = OverlayCard.image(
            SFImageCard(
                id: "clip-1",
                worldRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                fileName: "clip.png",
                caption: "Clip",
                assetHash: hash,
                assetByteCount: png.count
            ),
            Data()
        )
        let board = try XCTUnwrap(UIPasteboard(name: UIPasteboard.Name("sf.blob.clip.\(UUID().uuidString)"), create: true))
        let clip = SFCanvasClipboard(board: board)
        XCTAssertTrue(clip.copy(extCard, blobStore: store))
        XCTAssertTrue(board.hasImages)

        guard case .card(.image(let pastedCard, let pastedData))? = clip.read() else {
            return XCTFail("Expected externalized card from clipboard")
        }
        XCTAssertEqual(pastedCard.assetHash, hash)
        XCTAssertTrue(pastedData.isEmpty)
    }

    func testMathnoteBlobCodecRoundTrip() throws {
        let sourceStore = SFMediaBlobStore(rootURL: tempRoot.appendingPathComponent("src", isDirectory: true))
        let destStore = SFMediaBlobStore(rootURL: tempRoot.appendingPathComponent("dst", isDirectory: true))

        let imgBytes = Data(repeating: 0x11, count: 1024)
        let ggbBytes = Data(repeating: 0x22, count: 2048)
        let imgHash = try sourceStore.put(imgBytes)
        let ggbHash = try sourceStore.put(ggbBytes)

        let raw = """
        {
          "id": "book-1",
          "sampifolioVersion": 2,
          "media_blobs": {},
          "pages": [
            {
              "id": "p1",
              "images": [{"id": "i1", "blobKey": "\(imgHash)"}],
              "sfOverlay": {
                "cards": [
                  {
                    "image": {
                      "_0": {
                        "id": "i1",
                        "worldRect": [[0,0],[200,150]],
                        "fileName": "a.png",
                        "assetHash": "\(imgHash)",
                        "assetByteCount": \(imgBytes.count)
                      },
                      "_1": ""
                    }
                  },
                  {
                    "geogebra": {
                      "_0": {
                        "id": "g1",
                        "worldRect": [[0,0],[200,150]],
                        "title": "g",
                        "mode": "graphing",
                        "ggbBase64": "UEsDBAo=",
                        "aspectPreset": "window",
                        "updatedAt": 1,
                        "assetHash": "\(ggbHash)",
                        "assetByteCount": \(ggbBytes.count)
                      },
                      "_1": ""
                    }
                  }
                ]
              }
            }
          ]
        }
        """

        let hydrated = SFMathnoteBlobCodec.hydrateMediaBlobsForExport(mathnoteJSON: raw, blobStore: sourceStore)
        let hydratedObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(hydrated.utf8)) as? [String: Any]
        )
        let mediaBlobs = try XCTUnwrap(hydratedObj["media_blobs"] as? [String: String])
        XCTAssertEqual(mediaBlobs[imgHash], imgBytes.base64EncodedString())
        XCTAssertEqual(mediaBlobs[ggbHash], ggbBytes.base64EncodedString())

        let importedJSON = try XCTUnwrap(
            SFMathnoteBlobCodec.externalizeMediaBlobsForImport(
                mathnoteData: Data(hydrated.utf8),
                blobStore: destStore
            )
        )
        XCTAssertEqual(destStore.load(hash: imgHash, verifyChecksum: true), imgBytes)
        XCTAssertEqual(destStore.load(hash: ggbHash, verifyChecksum: true), ggbBytes)

        let importedObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(importedJSON.utf8)) as? [String: Any]
        )
        let remaining = try XCTUnwrap(importedObj["media_blobs"] as? [String: String])
        XCTAssertTrue(remaining.isEmpty)
    }

    func testGCOnlyReapsExpiredBlobTemps() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let hash = try store.put(Data([1, 2, 3]))
        let directory = tempRoot.appendingPathComponent("sync-blobs")
        let old = directory.appendingPathComponent(".\(hash).\(UUID().uuidString).tmp")
        let fresh = directory.appendingPathComponent(".\(hash).\(UUID().uuidString).tmp")
        let other = directory.appendingPathComponent(".unrelated.tmp")
        for file in [old, fresh, other] {
            try Data([1]).write(to: file)
            if file != fresh {
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-172800)], ofItemAtPath: file.path)
            }
        }
        let result = SFMediaBlobGC.collectGarbage(rootURL: tempRoot, blobStore: store)
        XCTAssertFalse(result.abortedDueToScanError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testMediaBlobGCPreservesLiveAndGracePeriodOrphans() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let walHash = try store.put(Data(repeating: 0x01, count: 64))
        let trashHash = try store.put(Data(repeating: 0x02, count: 64))
        let pendingHash = try store.put(Data(repeating: 0x03, count: 64))
        let extraHash = try store.put(Data(repeating: 0x04, count: 64))
        let recentOrphanHash = try store.put(Data(repeating: 0x05, count: 64))
        let oldOrphanHash = try store.put(Data(repeating: 0x06, count: 64))

        // Write live references
        let walContent = "SFWL_HEADER {\"assetHash\":\"\(walHash)\"}"
        try Data(walContent.utf8).write(to: tempRoot.appendingPathComponent("book1.sfwal"))

        let trashSnapDir = tempRoot.appendingPathComponent("trash/snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: trashSnapDir, withIntermediateDirectories: true)
        try Data("{\"assetHash\":\"\(trashHash)\"}".utf8)
            .write(to: trashSnapDir.appendingPathComponent("snap.json"))

        let cursorDir = tempRoot.appendingPathComponent("sync-cursors/scope1", isDirectory: true)
        try FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
        var cursor = SFSyncBookCursor()
        cursor.pendingBlobHashes = [pendingHash]
        try JSONEncoder().encode(cursor).write(to: cursorDir.appendingPathComponent("book1.json"))

        // Backdate oldOrphanHash to 48 hours ago; leave recentOrphanHash fresh.
        let now = Date()
        let oldDate = now.addingTimeInterval(-48 * 60 * 60)
        for h in [walHash, trashHash, pendingHash, extraHash, oldOrphanHash] {
            if let url = store.blobURL(for: h) {
                try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: url.path)
            }
        }

        let report = SFMediaBlobGC.collectGarbage(
            rootURL: tempRoot,
            blobStore: store,
            extraLiveHashes: [extraHash],
            gracePeriod: 24 * 60 * 60,
            nowProvider: { now }
        )

        XCTAssertFalse(report.abortedDueToScanError)
        XCTAssertEqual(report.deletedCount, 1)
        XCTAssertEqual(report.skippedGracePeriodCount, 1)

        XCTAssertTrue(store.exists(hash: walHash))
        XCTAssertTrue(store.exists(hash: trashHash))
        XCTAssertTrue(store.exists(hash: pendingHash))
        XCTAssertTrue(store.exists(hash: extraHash))
        XCTAssertTrue(store.exists(hash: recentOrphanHash))
        XCTAssertFalse(store.exists(hash: oldOrphanHash))
    }

    func testVerificationBypassesWarmCacheAndRepairsDisk() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let data = Data("original".utf8)
        let hash = try store.put(data)
        let file = try XCTUnwrap(store.blobURL(for: hash))
        try Data("modified".utf8).write(to: file, options: .atomic)
        XCTAssertNil(store.load(hash: hash, verifyChecksum: true))
        XCTAssertNil(store.load(hash: hash))
        try store.putVerified(data, expectedHash: hash)
        XCTAssertEqual(try Data(contentsOf: file), data)
        try FileManager.default.removeItem(at: file)
        XCTAssertNil(store.load(hash: hash, verifyChecksum: true))
    }

    func testGCPinsEscapedPageOverlayAcrossChunkBoundaryAndBackupCursor() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let model = try store.put(Data([1]))
        let pending = try store.put(Data([2]))
        let orphan = try store.put(Data([3]))
        let trash = TrashStore(rootURL: tempRoot)
        let prefix = #"{"pageId":"pg","overlayJson":"{\"ggbAssetHash\":\""#
        var page = String(repeating: " ", count: 1_048_576 - prefix.utf8.count - 64)
        page += prefix + model + #"\"}"}"#
        let item = try trash.softDeletePage(notebookID: "book", notebookTitle: "Book", pageID: "pg",
            prevPageID: nil, nextPageID: nil, originalIndex: 0, snapshotJSON: page, commitEngineDelete: { true }).get()
        let dir = tempRoot.appendingPathComponent("sync-cursors")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("\"\(pending)\"".utf8).write(to: dir.appendingPathComponent("a.json.corrupt-backup"))
        let report = SFMediaBlobGC.collectGarbage(rootURL: tempRoot, blobStore: store, gracePeriod: 0) {
            Date().addingTimeInterval(60)
        }
        XCTAssertFalse(report.abortedDueToScanError)
        XCTAssertEqual(report.deletedCount, 1)
        XCTAssertNotNil(trash.snapshotData(for: item))
        XCTAssertTrue(store.exists(hash: model))
        XCTAssertTrue(store.exists(hash: pending))
        XCTAssertFalse(store.exists(hash: orphan))
    }

    func testGCAbortsIfWALIsAppendedBetweenMarkAndSweep() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let hash = try store.put(Data([7]))
        let wal = tempRoot.appendingPathComponent("book.sfwal")
        try Data("SFWL".utf8).write(to: wal)
        let handle = try FileHandle(forWritingTo: wal)
        defer { try? handle.close() }
        _ = try handle.seekToEnd()
        let report = SFMediaBlobGC.collectGarbage(rootURL: tempRoot, blobStore: store, gracePeriod: 0) {
            do { try handle.write(contentsOf: Data("\"\(hash)\"".utf8)) }
            catch { XCTFail(error.localizedDescription) }
            return Date().addingTimeInterval(60)
        }
        XCTAssertTrue(report.abortedDueToScanError)
        XCTAssertEqual(report.deletedCount, 0)
        XCTAssertTrue(store.exists(hash: hash))
    }

    func testSymlinkedBlobDirectoryCannotReadWriteOrSweepAnotherLibrary() throws {
        let other = SFMediaBlobStore(rootURL: tempRoot.appendingPathComponent("other"))
        let hash = try other.put(Data([1]))
        try FileManager.default.createSymbolicLink(at: tempRoot.appendingPathComponent("sync-blobs"),
                                                   withDestinationURL: other.blobsDir)
        let store = SFMediaBlobStore(rootURL: tempRoot)
        XCTAssertNil(store.load(hash: hash))
        XCTAssertThrowsError(try store.put(Data([2])))
        XCTAssertTrue(SFMediaBlobGC.collectGarbage(rootURL: tempRoot, blobStore: store, gracePeriod: 0).abortedDueToScanError)
        XCTAssertTrue(other.exists(hash: hash))
    }

    func testAndroidAliasAndAssetOnlyImagesExportResolvableBlobKeys() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let hash = SFMediaBlobStore.sha256Hex(Data([1, 2, 3]))
        let archive = """
        {"media_blobs":{"alias":"AQID"},"pages":[{"images":[
          {"assetHash":"\(hash)","blobKey":"alias"},{"assetHash":"\(hash)"},{"blobKey":"\(hash.uppercased())"}
        ]}]}
        """
        let normalized = try XCTUnwrap(SFMathnoteBlobCodec.externalizeMediaBlobsForImport(
            mathnoteData: Data(archive.utf8), blobStore: store))
        let report = SFMathnoteBlobCodec.hydrateMediaBlobsForExportChecked(mathnoteJSON: normalized, blobStore: store)
        XCTAssertTrue(report.isComplete)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(report.json.utf8)) as? [String: Any])
        let pages = try XCTUnwrap(root["pages"] as? [[String: Any]])
        let images = try XCTUnwrap(pages.first?["images"] as? [[String: Any]])
        XCTAssertEqual(images.compactMap { $0["blobKey"] as? String }, [hash, hash, hash])
        XCTAssertEqual((root["media_blobs"] as? [String: String])?[hash], "AQID")
    }

    func testGCProtectsRecoveryFilesAndAbortsOnInvalidCursorOrConcurrentWrite() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let now = Date().addingTimeInterval(3600)
        let orphan = try store.put(Data([0]))
        var live: [String] = []
        for name in ["book.sfsnap", "book.sfwal.corrupt-backup.1-0", "book.sfwal.precompact-backup"] {
            let hash = try store.put(Data(name.utf8))
            live.append(hash)
            var data = Data(repeating: 32, count: 1_048_556)
            data.append(Data("\"\(hash.uppercased())\"".utf8))
            try data.write(to: tempRoot.appendingPathComponent(name))
        }
        let cursors = SFSyncCursorStore(rootURL: tempRoot)
        let scope = SFSyncAccountScope(endpoint: try XCTUnwrap(URL(string: "https://example.invalid")), username: "a")
        cursors.setNotebookEnabled(true, notebookID: "book", scope: scope)
        let bad = tempRoot.appendingPathComponent("sync-cursors/broken.json")
        try Data("{".utf8).write(to: bad)
        let failed = SFMediaBlobGC.collectGarbage(rootURL: tempRoot, blobStore: store, gracePeriod: 0)
        XCTAssertTrue(failed.abortedDueToScanError)
        XCTAssertTrue(store.exists(hash: orphan))
        try FileManager.default.removeItem(at: bad)
        let raced = SFMediaBlobGC.collectGarbage(rootURL: tempRoot, blobStore: store, gracePeriod: 0) {
            _ = try? store.put(Data([0]))
            return now
        }
        XCTAssertTrue(raced.abortedDueToScanError)
        XCTAssertTrue(store.exists(hash: orphan))
        let report = SFMediaBlobGC.collectGarbage(rootURL: tempRoot, blobStore: store, gracePeriod: 0) { now }
        XCTAssertEqual(report.deletedCount, 1)
        XCTAssertNil(store.load(hash: orphan))
        for h in live { XCTAssertTrue(store.exists(hash: h)) }
    }

    func testMixedAndroidAndOverlayBlobReferencesSurviveImportAndExport() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let raw = """
        {"media_blobs":{"model":"AQID","preview":"BAUG"},"pages":[
          {"images":[{"id":"x","blobKey":"preview"}],
           "sfOverlay":{"cards":[{"geogebra":{"_0":{"id":"g","ggbAssetHash":"model"},"_1":""}}]}}
        ]}
        """
        let normalized = try XCTUnwrap(SFMathnoteBlobCodec.externalizeMediaBlobsForImport(
            mathnoteData: Data(raw.utf8), blobStore: store))
        let model = SFMediaBlobStore.sha256Hex(Data([1, 2, 3]))
        let preview = SFMediaBlobStore.sha256Hex(Data([4, 5, 6]))
        let report = SFMathnoteBlobCodec.hydrateMediaBlobsForExportChecked(mathnoteJSON: normalized, blobStore: store)
        XCTAssertTrue(report.isComplete)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(report.json.utf8)) as? [String: Any])
        let table = try XCTUnwrap(root["media_blobs"] as? [String: String])
        XCTAssertEqual(table[model], "AQID")
        XCTAssertEqual(table[preview], "BAUG")
        let pages = try XCTUnwrap(root["pages"] as? [[String: Any]])
        let images = try XCTUnwrap(pages.first?["images"] as? [[String: Any]])
        XCTAssertEqual(images.first?["blobKey"] as? String, preview)
    }

    func testBlobReimportRepairsCorruption() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let original = Data("valid-image-payload-for-self-heal".utf8)
        let hash = try store.put(original)
        let blobURL = try XCTUnwrap(store.blobURL(for: hash))

        // Corrupt the on-disk blob file.
        try Data("corrupted!".utf8).write(to: blobURL, options: .atomic)
        store.purgeMemoryCache()
        XCTAssertNil(store.load(hash: hash, verifyChecksum: true))

        // Re-importing verified bytes must atomically replace the corrupted file on disk.
        try store.putVerified(original, expectedHash: hash)
        store.purgeMemoryCache()
        XCTAssertEqual(store.load(hash: hash, verifyChecksum: true), original)
    }

    func testMathnoteExportRejectsMissingBlob() throws {
        let store = SFMediaBlobStore(rootURL: tempRoot)
        let missingHash = String(repeating: "a", count: 64)
        let corruptPayload = Data("expected-valid-bytes".utf8)
        let corruptHash = try store.put(corruptPayload)
        let corruptURL = try XCTUnwrap(store.blobURL(for: corruptHash))
        try Data("tampered".utf8).write(to: corruptURL, options: .atomic)
        store.purgeMemoryCache()

        let raw = """
        {
          "version": 2,
          "media_blobs": {},
          "pages": [
            {
              "sfOverlay": {
                "cards": [
                  { "image": { "_0": { "id": "c1", "assetHash": "\(missingHash)" } } }
                ]
              }
            },
            {
              "sfOverlay": {
                "cards": [
                  { "image": { "_0": { "id": "c2", "assetHash": "\(corruptHash)" } } }
                ]
              }
            }
          ]
        }
        """

        let report = SFMathnoteBlobCodec.hydrateMediaBlobsForExportChecked(mathnoteJSON: raw, blobStore: store)
        XCTAssertFalse(report.isComplete)
        XCTAssertEqual(report.missingHashes, [missingHash])
        XCTAssertEqual(report.corruptedHashes, [corruptHash])
        XCTAssertEqual(report.affectedPages, [1, 2])
    }
}
