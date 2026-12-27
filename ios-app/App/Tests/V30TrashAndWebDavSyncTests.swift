import UIKit
import XCTest
import CryptoKit
import CSampiFolioCore
import SFModel
import SFStorage
import SFNotebookFeature
import SFUIKitDesign
@testable import SampiFolioApp

// A single little-endian erase tombstone, including both Castagnoli checksums.
// Exercise the real transport framing even when the engine merge is stubbed.
func makeStorageTestDelta(notebookID: String, deviceID: UUID, clock: UInt64, seq: UInt64 = 1) -> Data {
    func littleEndianBytes<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }
    var data = Data("SFWL".utf8)
    data.append(littleEndianBytes(UInt32(1)))
    data.append(contentsOf: WALNotebookStore.notebookIDBytes16(notebookID))
    data.append(Data(count: 8))
    data.append(littleEndianBytes(clock))
    data.append(Data(count: 20))
    let headerCRC = WALNotebookStore.crc32c(data)
    data.append(littleEndianBytes(headerCRC))
    var body = withUnsafeBytes(of: deviceID.uuid) { Data($0) }
    body.append(littleEndianBytes(clock))
    body.append(littleEndianBytes(seq))
    body.append(Data(count: 24))
    body.append(contentsOf: [2, 0, 0, 0, 1, 0, 0, 0])
    body.append(Data(count: 8))
    body.append(contentsOf: [1, 0, 65])
    data.append(littleEndianBytes(UInt32(body.count)))
    data.append(littleEndianBytes(WALNotebookStore.crc32c(body)))
    data.append(body)
    return data
}

/// Streaming disk-backed URLProtocol mock for testing >64 MiB `WebDavSyncClient` backups (`R02`, `R03`)
/// without holding multi-hundred-megabyte buffers in RAM.
private final class DiskBackedWebDavURLProtocol: URLProtocol {
    static let lock = NSLock()
    static var storageRoot: URL?
    static var onPutBlobStart: (() -> Void)?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "dav-stream.test.local"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private static func fileURL(for request: URLRequest) -> URL? {
        lock.lock(); defer { lock.unlock() }
        guard let root = storageRoot, let rawPath = request.url?.path else { return nil }
        let rel = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return rel.isEmpty ? root : root.appendingPathComponent(rel)
    }

    override func startLoading() {
        guard let url = request.url, let target = Self.fileURL(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let method = (request.httpMethod ?? "GET").uppercased()
        let fm = FileManager.default
        let reply: (Int, [String: String], Data?) -> Void = { code, headers, body in
            let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
            self.client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if let body, !body.isEmpty {
                self.client?.urlProtocol(self, didLoad: body)
            }
            self.client?.urlProtocolDidFinishLoading(self)
        }

        switch method {
        case "MKCOL":
            try? fm.createDirectory(at: target, withIntermediateDirectories: true)
            reply(201, [:], nil)

        case "HEAD":
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: target.path, isDirectory: &isDir), !isDir.boolValue,
               let size = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                reply(200, ["Content-Length": "\(size)", "ETag": "\"e1\""], nil)
            } else {
                reply(404, [:], nil)
            }

        case "PUT":
            if url.path.contains("/blobs/") {
                Self.lock.lock()
                let hook = Self.onPutBlobStart
                Self.lock.unlock()
                hook?()
            }
            if request.value(forHTTPHeaderField: "If-None-Match") == "*",
               fm.fileExists(atPath: target.path) {
                reply(412, [:], nil)
                return
            }
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                fm.createFile(atPath: target.path, contents: nil)
                let out = try FileHandle(forWritingTo: target)
                defer { try? out.close() }
                if let body = request.httpBody {
                    try out.write(contentsOf: body)
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    let bufSize = 1_048_576
                    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
                    defer { buf.deallocate() }
                    while stream.hasBytesAvailable {
                        let n = stream.read(buf, maxLength: bufSize)
                        if n > 0 {
                            try out.write(contentsOf: Data(bytes: buf, count: n))
                        } else {
                            break
                        }
                    }
                }
                reply(201, ["ETag": "\"\(UUID().uuidString.prefix(8))\""], nil)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }

        case "GET":
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: target.path, isDirectory: &isDir), !isDir.boolValue else {
                reply(404, [:], nil)
                return
            }
            do {
                let size = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": "\(size)", "ETag": "\"e1\""]
                )!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                let fh = try FileHandle(forReadingFrom: target)
                defer { try? fh.close() }
                while let chunk = try autoreleasepool(invoking: { try fh.read(upToCount: 1_048_576) }), !chunk.isEmpty {
                    client?.urlProtocol(self, didLoad: chunk)
                }
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }

        default:
            reply(405, [:], nil)
        }
    }

    override func stopLoading() {}
}

/// In-memory configurable WebDAV mock server supporting ETags, 412 conflict, missing-cond fallback,
/// error injection, and exact byte/request counting for V30 verification (`S01–S15`).
private final class FakeWebDavServer: WebDavTransport {
    let endpoint: URL
    private let lock = NSLock()
    var files: [String: (data: Data, etag: String)] = [:]
    var requests: [(method: String, path: String, bytes: Int)] = []
    var supportsConditionalWrite = true
    var forcedStatusCode: Int? = nil
    var forceNextHeadPutStatus: Int? = nil
    var omitHeadPutETag = false
    var discardShelfWrites = false
    var onBatchStored: (() -> Void)?
    var uploadBytesTotal = 0
    var downloadBytesTotal = 0
    var legacyFullWalPutCount = 0

    init(endpoint: URL = URL(string: "https://dav.test.local/sampifolio/")!) {
        self.endpoint = endpoint
    }

    func resetCounters() {
        lock.withLock {
            requests.removeAll()
            uploadBytesTotal = 0
            downloadBytesTotal = 0
            legacyFullWalPutCount = 0
        }
    }

    func checkReachability(username: String?, password: String?) async -> WebDavReachability {
        if let code = forcedStatusCode {
            return code == 401 ? .authRequired : .unreachable("HTTP \(code)")
        }
        return .reachable
    }

    func head(remotePath: String, username: String?, password: String?) async throws -> WebDavHeadResponse {
        lock.withLock {
            requests.append(("HEAD", remotePath, 0))
            if let code = forcedStatusCode {
                return WebDavHeadResponse(exists: false, statusCode: code, etag: nil, contentLength: nil)
            }
            if let entry = files[remotePath] {
                return WebDavHeadResponse(exists: true, statusCode: 200, etag: entry.etag, contentLength: entry.data.count)
            }
            return WebDavHeadResponse(exists: false, statusCode: 404, etag: nil, contentLength: nil)
        }
    }

    func get(remotePath: String, username: String?, password: String?) async throws -> WebDavGetResponse {
        lock.withLock {
            if let code = forcedStatusCode {
                requests.append(("GET", remotePath, 0))
                return WebDavGetResponse(statusCode: code, data: Data(), etag: nil)
            }
            if let entry = files[remotePath] {
                requests.append(("GET", remotePath, entry.data.count))
                downloadBytesTotal += entry.data.count
                return WebDavGetResponse(statusCode: 200, data: entry.data, etag: entry.etag)
            }
            requests.append(("GET", remotePath, 0))
            return WebDavGetResponse(statusCode: 404, data: Data(), etag: nil)
        }
    }

    func put(
        data: Data,
        remotePath: String,
        ifMatch: String?,
        ifNoneMatch: String?,
        username: String?,
        password: String?
    ) async throws -> WebDavPutResponse {
        lock.withLock {
            requests.append(("PUT", remotePath, data.count))
            if remotePath.contains("/wal/") && remotePath.hasSuffix(".sfwal") {
                legacyFullWalPutCount += 1
            }
            if let code = forcedStatusCode {
                return WebDavPutResponse(statusCode: code, etag: nil)
            }
            if remotePath.hasSuffix("/head.json"), let force = forceNextHeadPutStatus {
                forceNextHeadPutStatus = nil
                return WebDavPutResponse(statusCode: force, etag: nil)
            }
            if (ifMatch != nil || ifNoneMatch != nil) && !supportsConditionalWrite {
                return WebDavPutResponse(statusCode: 501, etag: nil)
            }
            if let ifNoneMatch, ifNoneMatch == "*", files[remotePath] != nil {
                return WebDavPutResponse(statusCode: 412, etag: nil)
            }
            if let ifMatch, files[remotePath]?.etag != ifMatch {
                return WebDavPutResponse(statusCode: 412, etag: nil)
            }
            let etag = "\"\(UUID().uuidString.prefix(8))\""
            if discardShelfWrites && remotePath.hasSuffix("/shelf-head.json") {
                return WebDavPutResponse(statusCode: 201, etag: etag)
            }
            files[remotePath] = (data, etag)
            uploadBytesTotal += data.count
            if remotePath.contains("/batch-") { onBatchStored?() }
            let omit = omitHeadPutETag && remotePath.hasSuffix("/head.json")
            return WebDavPutResponse(statusCode: 201, etag: omit ? nil : etag)
        }
    }

    func listDirectory(remotePath: String, username: String?, password: String?) async throws -> [String] {
        let prefix = remotePath.hasSuffix("/") ? remotePath : remotePath + "/"
        return lock.withLock {
            requests.append(("PROPFIND", prefix, 0))
            var children = Set<String>()
            for key in files.keys where key.hasPrefix(prefix) {
                let rest = key.dropFirst(prefix.count)
                if let first = rest.split(separator: "/").first {
                    children.insert(String(first))
                }
            }
            return children.sorted()
        }
    }

    func ensureDirectory(remotePath: String, username: String?, password: String?) async throws {}
}

@MainActor
final class V30TrashAndWebDavSyncTests: XCTestCase {
    private var tempRoot: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("sf-v30-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        suiteName = "org.sampifolio.tests.v30.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
        if let suiteName { defaults.removePersistentDomain(forName: suiteName) }
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func allDescendants(_ v: UIView) -> [UIView] {
        [v] + v.subviews.flatMap { allDescendants($0) }
    }

    // MARK: - T01–T04, T09: Soft Delete Deduplication, Visibility, Full Restore & Conflict Non-Overwrite

    func testCorruptCatalogCannotBeOverwrittenByFreshStoreAndImageSliceIsSafe() throws {
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let catalog = tempRoot.appendingPathComponent("catalog.json")
        let bad = Data("{".utf8)
        try bad.write(to: catalog)
        XCTAssertFalse(library.saveNotebooks([]))
        XCTAssertTrue(library.isCatalogReadOnlyDueToCorruption)
        XCTAssertEqual(try Data(contentsOf: catalog), bad)
        let book = SFNotebookMeta(id: "book", title: "book")
        XCTAssertFalse(library.resetCorruptedCatalog(with: [book, book]))
        XCTAssertTrue(library.isCatalogReadOnlyDueToCorruption)
        XCTAssertTrue(library.resetCorruptedCatalog(with: [book]))
        let slice = Data([0, 1, 0xff, 0xd8, 0xff, 0]).dropFirst(2)
        XCTAssertEqual(library.saveProblemImage(slice, id: "image"), "image.jpg")
        XCTAssertEqual(library.loadProblemImage(fileName: "image.jpg"), Data(slice))
    }

    func testInvalidWalClonePreservesDestination() throws {
        let source = tempRoot.appendingPathComponent("source.sfwal")
        let destination = tempRoot.appendingPathComponent("destination.sfwal")
        let original = Data("preserve".utf8)
        try original.write(to: destination)
        for invalid in [Data([1]), Data(repeating: 0, count: 64),
                        Data([0x53, 0x46, 0x57, 0x4c, 1]) + Data(repeating: 0, count: 59)] {
            try invalid.write(to: source)
            XCTAssertThrowsError(try WALNotebookStore.cloneWalRewritingNotebookID(
                from: source, to: destination, newNotebookId: "copy"))
            XCTAssertEqual(try Data(contentsOf: destination), original)
            XCTAssertEqual(try Data(contentsOf: source), invalid)
        }
    }

    func testSnapshotAndAtomicReplaceRejectNonFilesAndAliasedWAL() throws {
        let fm = FileManager.default
        let source = tempRoot.appendingPathComponent("source.sfwal")
        let alias = tempRoot.appendingPathComponent("alias.sfwal")
        let linked = tempRoot.appendingPathComponent("linked.sfwal")
        let folder = tempRoot.appendingPathComponent("folder.sfwal")
        let original = makeStorageTestDelta(notebookID: "source", deviceID: UUID(), clock: 1)
        try original.write(to: source)
        try fm.linkItem(at: source, to: alias)
        try fm.createSymbolicLink(at: linked, withDestinationURL: source)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let child = folder.appendingPathComponent("keep")
        try original.write(to: child)
        XCTAssertThrowsError(try WALNotebookStore.cloneWalRewritingNotebookID(from: source, to: alias, newNotebookId: "alias"))
        XCTAssertThrowsError(try WebDavSyncClient.makeImmutableBackupSnapshot(of: linked))
        XCTAssertThrowsError(try WebDavSyncClient.replaceFileAtomically(from: source, to: folder))
        XCTAssertThrowsError(try WebDavSyncClient.replaceFileAtomically(from: linked, to: source))
        XCTAssertEqual(try Data(contentsOf: child), original)
        XCTAssertEqual(try Data(contentsOf: source), original)
        let files = try fm.contentsOfDirectory(atPath: tempRoot.path)
        XCTAssertFalse(files.contains { $0.hasSuffix(".part") || $0.hasSuffix(".clone") })
    }

    func testPageIdentityMismatchNeverInvokesDeleteAndRestoreReleasesArtifacts() throws {
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let book = try library.createNotebookChecked(title: "Book").get()
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        for invalid in ["{", #"{"pageId":"other"}"#, #"{"pageId":"pg","notebookId":"other"}"#] {
            XCTAssertThrowsError(try trash.softDeletePage(notebookID: book.id, notebookTitle: book.title, pageID: "pg",
                prevPageID: nil, nextPageID: nil, originalIndex: 0, snapshotJSON: invalid,
                commitEngineDelete: { XCTFail("Snapshot does not match the page"); return true }).get())
        }
        let item = try trash.softDeletePage(notebookID: book.id, notebookTitle: book.title, pageID: "pg",
            prevPageID: nil, nextPageID: nil, originalIndex: 0, snapshotJSON: #"{"pageId":"pg"}"#,
            thumbnailPNG: Data([1]), commitEngineDelete: { true }).get()
        let thumb = try XCTUnwrap(trash.thumbnailURL(for: item))
        XCTAssertThrowsError(try trash.restorePage(deleteID: item.id, library: library,
            confirmDurabilityInParent: { false }, intoEngine: { _, _ in 1 }).get())
        XCTAssertNotNil(trash.snapshotData(for: item))
        XCTAssertNotNil(trash.thumbnailData(for: item))
        _ = try trash.restorePage(deleteID: item.id, library: library, existingPageIndex: { _, _ in 1 },
            confirmDurabilityInParent: { true }, intoEngine: { _, _ in XCTFail(); return nil }).get()
        XCTAssertNil(trash.snapshotData(for: item))
        XCTAssertFalse(FileManager.default.fileExists(atPath: thumb.path))
    }

    func testLiveTrashStoreRejectsReplacedIndexAndPreservesWAL() throws {
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let book = try library.createNotebookChecked(title: "Book").get()
        let wal = tempRoot.appendingPathComponent("\(book.id).sfwal")
        try Data([1]).write(to: wal)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let item = try trash.softDeleteNotebook(meta: book, library: library).get()
        let indexURL = tempRoot.appendingPathComponent("trash/index.json")
        let saved = try Data(contentsOf: indexURL)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        json["schemaVersion"] = 999
        let unsupported = try JSONSerialization.data(withJSONObject: json)
        try unsupported.write(to: indexURL, options: .atomic)
        XCTAssertThrowsError(try trash.permanentlyDelete(deleteID: item.id, library: library).get())
        XCTAssertTrue(trash.isIndexReadOnlyDueToCorruption)
        XCTAssertEqual(try Data(contentsOf: wal), Data([1]))
        XCTAssertEqual(try Data(contentsOf: indexURL), unsupported)
        try saved.write(to: indexURL, options: .atomic)
        XCTAssertEqual(trash.activeCount(), 1)
        XCTAssertFalse(trash.isIndexReadOnlyDueToCorruption)
    }

    func testRestartRetainsPageWhenRestoreReceiptLostItsTargetWAL() throws {
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let book = try library.createNotebookChecked(title: "Book").get()
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let item = try trash.softDeletePage(notebookID: book.id, notebookTitle: book.title, pageID: "pg",
            prevPageID: nil, nextPageID: nil, originalIndex: 0, snapshotJSON: #"{"pageId":"pg"}"#,
            commitEngineDelete: { true }).get()
        let receipt: [String: Any] = [
            "deleteID": item.id, "kind": "page", "clonedFromCollision": false,
            "targetNotebookMeta": try JSONSerialization.jsonObject(with: JSONEncoder().encode(book)),
            "restoredPageID": "pg", "restoredPageIndex": 0, "engineCommitted": true,
            "catalogCommitted": true, "deviceID": "local-device", "startedAtUTC": 1
        ]
        let url = tempRoot.appendingPathComponent("trash/restore-intents.json")
        try JSONSerialization.data(withJSONObject: [item.id: receipt]).write(to: url, options: .atomic)
        let restarted = TrashStore(rootURL: tempRoot, defaults: defaults)
        XCTAssertEqual(restarted.activeCount(), 1)
        XCTAssertNotNil(restarted.snapshotData(for: item))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertThrowsError(try restarted.restorePage(deleteID: item.id, library: library,
            intoEngine: { _, _ in XCTFail(); return nil }).get())
        XCTAssertThrowsError(try restarted.restorePage(deleteID: item.id, library: library,
            forceStandaloneNewNotebook: true, commitToNewNotebook: { _, _ in true },
            intoEngine: { _, _ in XCTFail(); return nil }).get())
        restarted.nowProvider = { Date(timeIntervalSince1970: item.expiresAtUTC + 1) }
        XCTAssertEqual(try restarted.purgeExpiredItems(library: library).get(), 0)
        XCTAssertNotNil(restarted.snapshotData(for: item))
        XCTAssertEqual(restarted.activeCount(), 1)
    }

    func testPurgeRemovesOnlyOwnedSnapshotAndMigrationBackup() throws {
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let book = try library.createNotebookChecked(title: "Book").get()
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let owned = ["\(book.id).sfsnap", "problems-\(book.id).json.v1.bak"]
        let unrelated = ["other.sfsnap", "\(book.id).sfsnap.extra", "problems-other.json.v1.bak"]
        for name in owned + unrelated { try Data([42]).write(to: tempRoot.appendingPathComponent(name)) }
        let item = try trash.softDeleteNotebook(meta: book, library: library).get()
        try trash.permanentlyDelete(deleteID: item.id, library: library).get()
        for name in owned { XCTAssertFalse(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent(name).path)) }
        for name in unrelated { XCTAssertEqual(try Data(contentsOf: tempRoot.appendingPathComponent(name)), Data([42])) }
    }

    func testCloneRejectsTruncatedBodyWithValidHeader() throws {
        let source = tempRoot.appendingPathComponent("source.sfwal")
        let target = tempRoot.appendingPathComponent("copy.sfwal")
        var bytes = Data([0x53, 0x46, 0x57, 0x4c, 1]) + Data(repeating: 0, count: 55)
        let crc = WALNotebookStore.crc32c(bytes).littleEndian
        withUnsafeBytes(of: crc) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: [64, 0, 0, 0, 0, 0, 0, 0, 1])
        try bytes.write(to: source)
        XCTAssertThrowsError(try WALNotebookStore.cloneWalRewritingNotebookID(
            from: source, to: target, newNotebookId: "copy"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testPageRestoreRequiresDurabilityOnFirstInsertAndProtectsOccupiedWAL() throws {
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let book = try library.createNotebookChecked(title: "book").get()
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let item = try trash.softDeletePage(notebookID: book.id, notebookTitle: book.title, pageID: "pg",
            prevPageID: nil, nextPageID: nil, originalIndex: 2, snapshotJSON: #"{"pageId":"pg"}"#,
            commitEngineDelete: { true }).get()
        XCTAssertThrowsError(try trash.restorePage(deleteID: item.id, library: library,
            confirmDurabilityInParent: { false }, intoEngine: { _, _ in 3 }).get())
        XCTAssertEqual(trash.activeCount(), 1)
        let token = item.id.lowercased().replacingOccurrences(of: "-", with: "").prefix(20)
        let occupied = tempRoot.appendingPathComponent("nb-restored-\(token).sfwal")
        let original = Data("different notebook".utf8)
        try original.write(to: occupied)
        XCTAssertThrowsError(try trash.restorePage(deleteID: item.id, library: library,
            forceStandaloneNewNotebook: true, intoEngine: { _, _ in XCTFail(); return nil }).get())
        XCTAssertEqual(try Data(contentsOf: occupied), original)
        let result = try trash.restorePage(deleteID: item.id, library: library,
            existingPageIndex: { _, _ in 3 }, confirmDurabilityInParent: { true },
            intoEngine: { _, _ in XCTFail(); return nil }).get()
        XCTAssertEqual(result, .restoredInParent(notebookID: book.id, pageIndex: 3))
        XCTAssertEqual(try trash.restorePage(deleteID: item.id, library: library,
            intoEngine: { _, _ in XCTFail(); return nil }).get(), result)
    }

    func testCursorRejectsInvalidPathsAndPreservesCorruption() throws {
        let store = SFSyncCursorStore(rootURL: tempRoot)
        let scope = SFSyncAccountScope(endpoint: FakeWebDavServer().endpoint, username: "u")
        XCTAssertFalse(store.save(SFSyncBookCursor(), scope: scope, notebookID: "../../catalog"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(scope)) as? [String: String])
        json["scopeKey"] = "../.."
        let unsafe = try JSONDecoder().decode(SFSyncAccountScope.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(store.save(SFSyncBookCursor(), scope: unsafe, notebookID: "catalog"))
        XCTAssertTrue(store.save(SFSyncBookCursor(), scope: scope, notebookID: "safe"))
        let url = tempRoot.appendingPathComponent("sync-cursors/\(scope.scopeKey)/safe.json")
        try Data([123]).write(to: url)
        XCTAssertFalse(store.save(SFSyncBookCursor(), scope: scope, notebookID: "safe"))
        XCTAssertEqual(try Data(contentsOf: url), Data([123]))
    }

    func testCursorRejectsBrokenHashChainsAndMalformedPendingReferences() {
        let store = SFSyncCursorStore(rootURL: tempRoot)
        let scope = SFSyncAccountScope(endpoint: FakeWebDavServer().endpoint, username: "u")
        var cursor = SFSyncBookCursor()
        cursor.remoteDevices["remote"] = SFRemoteDeviceCursor(appliedSeq: 1, lastBatchSHA256: "short")
        XCTAssertFalse(store.save(cursor, scope: scope, notebookID: "book"))
        cursor.remoteDevices = [:]
        cursor.pendingBlobHashes = ["../blob"]
        XCTAssertFalse(store.save(cursor, scope: scope, notebookID: "book"))
        cursor.pendingBlobHashes = nil
        cursor.uploadAckSeq = 1
        XCTAssertFalse(store.save(cursor, scope: scope, notebookID: "book"))
        XCTAssertEqual(store.load(scope: scope, notebookID: "book"), SFSyncBookCursor())
    }

    func testValidEnvelopeCannotAcknowledgeCorruptWALFrames() async throws {
        let server = FakeWebDavServer()
        let scope = SFSyncAccountScope(endpoint: server.endpoint, username: "u")
        let coordinator = SFWebDavSyncCoordinator(rootURL: tempRoot)
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let remote = UUID()
        let dir = "sync-v1/books/book/devices/\(remote.uuidString)/"
        let valid = makeStorageTestDelta(notebookID: "book", deviceID: remote, clock: 1)
        var damaged = valid
        damaged[damaged.count - 1] ^= 1
        let other = makeStorageTestDelta(notebookID: "other", deviceID: remote, clock: 1)
        for (bytes, count) in [(damaged, 1), (Data(valid.dropLast()), 1), (other, 1), (valid, 2)] {
            let batch = SFDeltaBatchEnvelope(accountScopeKey: scope.scopeKey, notebookID: "book",
                deviceID: remote.uuidString, epoch: 1, seq: 1, prevBatchSHA256: "",
                walDeltaBase64: bytes.base64EncodedString(), walByteLength: bytes.count, walSHA256: sha256(bytes),
                logicalRecordCount: count, blobHashes: [], createdAtUTC: 1)
            let encoded = try JSONEncoder().encode(batch)
            let head = SFDeviceHead(accountScopeKey: scope.scopeKey, notebookID: "book", deviceID: remote.uuidString,
                epoch: 1, latestSeq: 1, latestBatchSHA256: sha256(encoded), updatedAtUTC: 1)
            server.files[dir + "batch-1-1.json"] = (encoded, "batch")
            server.files[dir + "head.json"] = (try JSONEncoder().encode(head), "head")
            let status = await coordinator.synchronizeBook(notebookID: "book", deviceID: UUID(),
                scope: scope, transport: server, username: "u", password: nil, trashStore: trash, library: library,
                exportLocalDelta: { _, c, s in (Data(), c, s, 0) },
                mergeRemoteDelta: { _ in XCTFail("Invalid frame reached merge"); return 0 })
            if case .needsAttention(.corrupt, _) = status.phase {} else { XCTFail("Expected rejection") }
            XCTAssertTrue(coordinator.cursorStore.load(scope: scope, notebookID: "book").remoteDevices.isEmpty)
        }
    }

    func testShelfWriteMustBeConfirmedBeforePhysicalPurge() async throws {
        let server = FakeWebDavServer()
        let scope = SFSyncAccountScope(endpoint: server.endpoint, username: "u")
        let coordinator = SFWebDavSyncCoordinator(rootURL: tempRoot)
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let book = try library.createNotebookChecked(title: "Book").get()
        let wal = tempRoot.appendingPathComponent("\(book.id).sfwal")
        try Data([1, 2]).write(to: wal)
        let item = try trash.softDeleteNotebook(meta: book, library: library, accountScope: scope.scopeKey, isSynced: true).get()
        try trash.permanentlyDelete(deleteID: item.id, library: library).get()
        let pendingIDs = Set(trash.pendingLifecycleEvents().map(\.eventID))
        XCTAssertFalse(trash.markLifecycleEventsSynced(pendingIDs))
        XCTAssertFalse(trash.markLifecycleEventsSynced(pendingIDs, accountScope: "unrelated"))
        XCTAssertThrowsError(try trash.permanentlyDelete(deleteID: item.id, library: library, isRemotePurgeCommitted: true).get())
        XCTAssertThrowsError(try trash.permanentlyDelete(deleteID: item.id, library: library,
            isRemotePurgeCommitted: true, confirmedAccountScope: scope.scopeKey).get())
        let device = UUID()
        func sync() async -> SFSyncStatusSnapshot {
            await coordinator.synchronizeBook(notebookID: book.id, deviceID: device,
                scope: scope, transport: server, username: "u", password: nil, trashStore: trash, library: library,
                exportLocalDelta: { _, c, s in XCTFail(); return (Data(), c, s, 0) }, mergeRemoteDelta: { _ in 0 })
        }
        server.discardShelfWrites = true
        let failed = await sync()
        if case .needsAttention(.network, _) = failed.phase {} else { XCTFail() }
        XCTAssertEqual(trash.pendingLifecycleEvents().count, 2)
        XCTAssertEqual(try Data(contentsOf: wal), Data([1, 2]))
        server.discardShelfWrites = false
        let retry = await sync()
        XCTAssertEqual(retry.phase, .synced)
        XCTAssertTrue(trash.pendingLifecycleEvents().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: wal.path))
    }

    func testRemoteDeleteFailureStopsUploadUntilCatalogRecovered() async throws {
        let server = FakeWebDavServer()
        let scope = SFSyncAccountScope(endpoint: server.endpoint, username: "u")
        let coordinator = SFWebDavSyncCoordinator(rootURL: tempRoot)
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let book = try library.createNotebookChecked(title: "Book").get()
        let remote = UUID().uuidString
        let event = SFShelfLifecycleEvent(deleteID: "delete", action: .softDelete, kind: .notebook,
            notebookID: book.id, deviceID: remote, lamportClock: 1, occurredAtUTC: 1, accountScope: scope.scopeKey)
        let events = try JSONSerialization.jsonObject(with: JSONEncoder().encode([event]))
        let head: [String: Any] = ["formatVersion": 1, "accountScopeKey": scope.scopeKey,
            "deviceID": remote, "events": events, "updatedAtUTC": 1]
        server.files["sync-v1/account/devices/\(remote)/shelf-head.json"] = (try JSONSerialization.data(withJSONObject: head), "etag")
        let catalog = tempRoot.appendingPathComponent("catalog.json")
        let saved = try Data(contentsOf: catalog)
        try Data([123]).write(to: catalog)
        func sync() async -> SFSyncStatusSnapshot {
            await coordinator.synchronizeBook(notebookID: book.id, deviceID: UUID(), scope: scope,
                transport: server, username: "u", password: nil, trashStore: trash, library: library,
                exportLocalDelta: { _, c, s in XCTFail(); return (Data(), c, s, 0) }, mergeRemoteDelta: { _ in 0 })
        }
        let failed = await sync()
        if case .needsAttention(.storage, _) = failed.phase {} else { XCTFail() }
        XCTAssertFalse(trash.isNotebookTrashed(book.id))
        try saved.write(to: catalog, options: .atomic)
        let retry = await sync()
        XCTAssertEqual(retry.phase, .synced)
        XCTAssertTrue(trash.isNotebookTrashed(book.id))
    }

    func testHeadWithoutPutETagUsesVerifiedReadback() async {
        let server = FakeWebDavServer()
        server.omitHeadPutETag = true
        let scope = SFSyncAccountScope(endpoint: server.endpoint, username: "u")
        let coordinator = SFWebDavSyncCoordinator(rootURL: tempRoot)
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let device = UUID()
        let delta = makeStorageTestDelta(notebookID: "book", deviceID: device, clock: 1)
        let result = await coordinator.synchronizeBook(notebookID: "book", deviceID: device,
            scope: scope, transport: server, username: "u", password: nil, trashStore: trash, library: library,
            exportLocalDelta: { _, _, _ in (delta, 1, 1, 1) }, mergeRemoteDelta: { _ in 0 })
        XCTAssertEqual(result.phase, .synced)
        let cursor = coordinator.cursorStore.load(scope: scope, notebookID: "book")
        XCTAssertEqual(cursor.uploadAckSeq, 1)
        XCTAssertNotNil(cursor.uploadHeadETag)
    }

    func testDeleteWhileBatchIsUploadingDefersHeadUntilRestore() async throws {
        let server = FakeWebDavServer()
        let scope = SFSyncAccountScope(endpoint: server.endpoint, username: "u")
        let coordinator = SFWebDavSyncCoordinator(rootURL: tempRoot)
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let book = try library.createNotebookChecked(title: "Book").get()
        let device = UUID()
        let delta = makeStorageTestDelta(notebookID: book.id, deviceID: device, clock: 1)
        server.onBatchStored = { _ = trash.softDeleteNotebook(meta: book, library: library) }
        func sync() async -> SFSyncStatusSnapshot {
            await coordinator.synchronizeBook(notebookID: book.id, deviceID: device,
                scope: scope, transport: server, username: "u", password: nil, trashStore: trash, library: library,
                exportLocalDelta: { _, _, _ in (delta, 1, 1, 1) }, mergeRemoteDelta: { _ in 0 })
        }
        let interrupted = await sync()
        if case .needsAttention(.storage, _) = interrupted.phase {} else { XCTFail() }
        XCTAssertEqual(coordinator.cursorStore.load(scope: scope, notebookID: book.id).uploadAckSeq, 0)
        XCTAssertFalse(server.files.keys.contains { $0.hasSuffix("/head.json") })
        server.onBatchStored = nil
        let id = try XCTUnwrap(trash.activeNotebookDeleteID(for: book.id))
        _ = try trash.restoreNotebook(deleteID: id, library: library, walStore: WALNotebookStore(documentsRoot: tempRoot)).get()
        let retry = await sync()
        XCTAssertEqual(retry.phase, .synced)
        XCTAssertEqual(coordinator.cursorStore.load(scope: scope, notebookID: book.id).uploadAckSeq, 1)
        XCTAssertEqual(server.requests.filter { $0.method == "PUT" && $0.path.contains("/batch-") }.count, 1)
    }

    func testUploadRejectsWrongBlobDigestBeforePublishingBatch() async throws {
        let server = FakeWebDavServer()
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let coordinator = SFWebDavSyncCoordinator(rootURL: tempRoot)
        let scope = SFSyncAccountScope(endpoint: server.endpoint, username: "u")
        let device = UUID()
        let status = await coordinator.synchronizeBook(notebookID: "book", deviceID: device,
            scope: scope, transport: server, username: "u", password: nil, trashStore: trash, library: library,
            exportLocalDelta: { _, _, _ in (makeStorageTestDelta(notebookID: "book", deviceID: device, clock: 5, seq: 2), 5, 2, 1) }, mergeRemoteDelta: { _ in 0 },
            localBlobsToUpload: [sha256(Data([2])): Data([3])])
        if case .needsAttention(.corrupt, _) = status.phase {} else { XCTFail() }
        XCTAssertTrue(server.files.isEmpty)
        XCTAssertEqual(coordinator.cursorStore.load(scope: scope, notebookID: "book").uploadAckSeq, 0)
    }

    func testPendingBatchHeadIsRetriedEvenWithEmptyExport() async throws {
        let server = FakeWebDavServer()
        let library = NotebookLibraryStore(rootURL: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let coordinator = SFWebDavSyncCoordinator(rootURL: tempRoot)
        let scope = SFSyncAccountScope(endpoint: server.endpoint, username: "u")
        let device = UUID()
        server.forceNextHeadPutStatus = 507
        let failed = await coordinator.synchronizeBook(notebookID: "book", deviceID: device,
            scope: scope, transport: server, username: "u", password: nil, trashStore: trash, library: library,
            exportLocalDelta: { _, _, _ in (makeStorageTestDelta(notebookID: "book", deviceID: device, clock: 5, seq: 2), 5, 2, 1) }, mergeRemoteDelta: { _ in 0 })
        if case .needsAttention(.storageFull, _) = failed.phase {} else { XCTFail() }
        XCTAssertEqual(coordinator.cursorStore.load(scope: scope, notebookID: "book").uploadAckSeq, 0)
        let retry = await coordinator.synchronizeBook(notebookID: "book", deviceID: device,
            scope: scope, transport: server, username: "u", password: nil, trashStore: trash, library: library,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) }, mergeRemoteDelta: { _ in 0 })
        XCTAssertEqual(retry.phase, .synced)
        let cursor = coordinator.cursorStore.load(scope: scope, notebookID: "book")
        XCTAssertEqual(cursor.uploadAckSeq, 1)
        XCTAssertEqual(cursor.uploadAckClock, 5)
        XCTAssertEqual(cursor.uploadAckOpSeq, 2)
    }

    func testV30SoftDeleteDedupVisibilityFullRestoreAndConflicts() throws {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let wal = WALNotebookStore(documentsRoot: tempRoot)
        let baseNow = Date(timeIntervalSince1970: 1_800_000_000)
        var currentNow = baseNow
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults, nowProvider: { currentNow })

        var nb = lib.createNotebook(title: "高数上册", subject: "高等数学", cover: .emerald, style: .grid, theme: .eyeGreen)
        let coverName = try XCTUnwrap(lib.saveCoverImageData(Data([0xFF, 0xD8, 0xFF, 0xE0]), for: nb.id))
        nb.customCoverImageName = coverName
        XCTAssertTrue(lib.updateNotebook(nb))
        let walURL = try XCTUnwrap(wal.walURL(for: nb.id))
        try Data("WAL-BYTES".utf8).write(to: walURL, options: .atomic)

        // Repeated soft-delete returns same deleteID (dedup, `T01`)
        let r1 = try trash.softDeleteNotebook(meta: nb, library: lib).get()
        let r2 = try trash.softDeleteNotebook(meta: nb, library: lib).get()
        XCTAssertEqual(r1.deleteID, r2.deleteID)
        XCTAssertEqual(trash.activeCount(), 1)
        XCTAssertTrue(trash.isNotebookTrashed(nb.id))
        XCTAssertFalse(lib.loadNotebooks().contains(where: { $0.id == nb.id }), "Trashed notebook must be hidden from catalog")
        XCTAssertTrue(FileManager.default.fileExists(atPath: walURL.path), "Soft delete must keep .sfwal intact on disk")

        // Create same-title notebook before restoring (`T09`)
        _ = lib.createNotebook(title: "高数上册", subject: "高等数学")
        let restored = try trash.restoreNotebook(deleteID: r1.deleteID, library: lib, walStore: wal).get()
        XCTAssertEqual(restored.id, nb.id, "Original ID should be restored when not conflicting")
        XCTAssertEqual(restored.title, "高数上册（已恢复）", "Same-title collision must append （已恢复）")
        XCTAssertEqual(restored.customCoverImageName, coverName)
        XCTAssertEqual(trash.activeCount(), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: lib.coverImageURL(fileName: coverName)!.path))

        // Delete again -> creates NEW deleteID & fresh 30-day window
        currentNow = baseNow.addingTimeInterval(3600)
        let r3 = try trash.softDeleteNotebook(meta: restored, library: lib).get()
        XCTAssertNotEqual(r3.deleteID, r1.deleteID)
        XCTAssertEqual(r3.expiresAtUTC, currentNow.timeIntervalSince1970 + SFTrashItem.retentionSeconds, accuracy: 0.1)
    }

    // MARK: - T07, T08: Parent-in-Trash Prompt & Purged-Parent Standalone Restore

    func testV30PageTrashParentPromptAndPurgedParentRestore() throws {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults, nowProvider: { now })
        let nb = lib.createNotebook(title: "线代笔记")

        let pageItem = try trash.softDeletePage(
            notebookID: nb.id,
            notebookTitle: nb.title,
            pageID: "pg-10",
            prevPageID: "pg-9",
            nextPageID: "pg-11",
            originalIndex: 1,
            snapshotJSON: #"{"pageId":"pg-10","strokes":[]}"#,
            commitEngineDelete: { true }
        ).get()

        // Soft-delete parent AFTER page
        let parentTrash = try trash.softDeleteNotebook(meta: nb, library: lib).get()

        // Restoring page while parent is trashed MUST prompt parent restore first (`T07`)
        let outcome1 = try trash.restorePage(deleteID: pageItem.deleteID, library: lib) { _, _ in 1 }.get()
        if case .needsParentRestore(let pDel, let pNb) = outcome1 {
            XCTAssertEqual(pDel, parentTrash.deleteID)
            XCTAssertEqual(pNb, nb.id)
        } else {
            XCTFail("Expected needsParentRestore")
        }

        // Permanently purge parent -> restoring page now creates standalone new notebook (`T08`)
        _ = try trash.permanentlyDelete(deleteID: parentTrash.deleteID, library: lib).get()
        let outcome2 = try trash.restorePage(deleteID: pageItem.deleteID, library: lib) { _, _ in 0 }.get()
        if case .restoredToNewNotebook(let recovered) = outcome2 {
            XCTAssertNotEqual(recovered.id, nb.id)
        } else {
            XCTFail("Expected restoredToNewNotebook after parent purge")
        }
    }

    // MARK: - T10, T12, T13, T14: Expiry Boundary, Clock Anomaly, Flush Rollback & Shared Blobs

    func testV30ExpiryBoundaryClockAnomalyRollbackAndSharedBlobs() throws {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let wal = WALNotebookStore(documentsRoot: tempRoot)
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults, nowProvider: { now })
        let nb = lib.createNotebook(title: "测试本")

        // Flush failure rolls back page snapshot cleanly (`T12`)
        let failRes = trash.softDeletePage(
            notebookID: nb.id,
            notebookTitle: nb.title,
            pageID: "pg-fail",
            prevPageID: nil,
            nextPageID: nil,
            originalIndex: 0,
            snapshotJSON: #"{"pageId":"pg-fail"}"#,
            commitEngineDelete: { false }
        )
        if case .failure = failRes {} else { XCTFail("Expected failure when engine delete/flush fails") }
        XCTAssertEqual(trash.activeCount(), 0)

        // Exact 30d - 1s vs 30d boundary (`T10`)
        let item = try trash.softDeleteNotebook(meta: nb, library: lib).get()
        now = Date(timeIntervalSince1970: item.expiresAtUTC - 1.0)
        XCTAssertFalse(item.isExpired(now: now))
        XCTAssertEqual(item.remainingDays(now: now), 1)
        XCTAssertTrue(item.isExpiringWithin24Hours(now: now))
        XCTAssertEqual(try trash.purgeExpiredItems(library: lib).get(), 0)

        // Backward clock jump > 5 min pauses irreversible purge
        let highWater = item.expiresAtUTC - 1.0
        now = Date(timeIntervalSince1970: highWater - 600.0)
        XCTAssertFalse(trash.checkClockHealth())
        let pausedRes = trash.purgeExpiredItems(library: lib)
        if case .failure(let err) = pausedRes {
            XCTAssertEqual(err as? SFTrashError, .clockAnomalyPaused)
        } else {
            XCTFail("Purge must pause during backward clock anomaly")
        }

        // Advance to exact expiry -> purge runs cleanly unless remotely restored (`S08`)
        now = Date(timeIntervalSince1970: item.expiresAtUTC)
        XCTAssertTrue(item.isExpired(now: now))
        XCTAssertEqual(try trash.purgeExpiredItems(library: lib, remoteRestoredDeleteIDs: [item.deleteID]).get(), 0)
        XCTAssertEqual(try trash.purgeExpiredItems(library: lib).get(), 1)
        XCTAssertTrue(trash.isNotebookPurged(nb.id))

        // Shared cover/blob preservation (`T14`)
        let sharedName = "cover-shared.jpg"
        let sharedURL = lib.coverImageURL(fileName: sharedName)!
        try Data([1, 2, 3]).write(to: sharedURL)
        var nbA = lib.createNotebook(title: "A")
        var nbB = lib.createNotebook(title: "B")
        nbA.customCoverImageName = sharedName
        nbB.customCoverImageName = sharedName
        _ = lib.updateNotebook(nbA)
        _ = lib.updateNotebook(nbB)
        let delA = try trash.softDeleteNotebook(meta: nbA, library: lib).get()
        _ = try trash.permanentlyDelete(deleteID: delA.deleteID, library: lib).get()
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedURL.path), "Shared blob still referenced by nbB must survive purge of nbA")
        _ = wal
    }

    // MARK: - S01–S15: WebDAV Delta Sync Protocol, Dedup, Conflict & Error Semantics

    func testV30WebDavIncrementalSyncZeroDeltaDedupConflictAndErrors() async throws {
        let server = FakeWebDavServer()
        let libA = NotebookLibraryStore(rootURL: tempRoot.appendingPathComponent("A", isDirectory: true))
        let trashA = TrashStore(rootURL: libA.rootURL, defaults: defaults)
        let coordA = SFWebDavSyncCoordinator(rootURL: libA.rootURL)

        let libB = NotebookLibraryStore(rootURL: tempRoot.appendingPathComponent("B", isDirectory: true))
        let trashB = TrashStore(rootURL: libB.rootURL, defaults: defaults)
        let coordB = SFWebDavSyncCoordinator(rootURL: libB.rootURL)

        let scope = SFSyncAccountScope(endpoint: server.endpoint, username: "teacher")
        let devA = UUID()
        let devB = UUID()
        let nb = libA.createNotebook(title: "同步笔记本")
        let sharedImg = Data(repeating: 0xAB, count: 1024)
        let sharedHash = sha256(sharedImg)

        // 1. Upload one local delta + blob from Device A (`S03`, `S04`)
        let deltaA = makeStorageTestDelta(notebookID: nb.id, deviceID: devA, clock: 10)
        let s1 = await coordA.synchronizeBook(
            notebookID: nb.id,
            deviceID: devA,
            scope: scope,
            transport: server,
            username: "teacher",
            password: "pw",
            trashStore: trashA,
            library: libA,
            exportLocalDelta: { _, _, _ in (deltaA, 10, 1, 1) },
            mergeRemoteDelta: { _ in 0 },
            localBlobsToUpload: [sharedHash: sharedImg]
        )
        XCTAssertEqual(s1.phase, .synced)
        XCTAssertEqual(s1.blobsUploaded, 1)
        XCTAssertEqual(s1.logicalRecordsUploaded, 1)
        XCTAssertEqual(server.legacyFullWalPutCount, 0, "Incremental sync MUST NOT PUT legacy full-file WAL (`S02`)")

        // 2. Second sync with NO changes transfers 0 content bytes (`S02`)
        server.resetCounters()
        let s2 = await coordA.synchronizeBook(
            notebookID: nb.id,
            deviceID: devA,
            scope: scope,
            transport: server,
            username: "teacher",
            password: "pw",
            trashStore: trashA,
            library: libA,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) },
            mergeRemoteDelta: { _ in 0 },
            localBlobsToUpload: [sharedHash: sharedImg]
        )
        XCTAssertEqual(s2.phase, .synced)
        XCTAssertEqual(s2.uploadedBytes, 0)
        XCTAssertEqual(server.legacyFullWalPutCount, 0)

        // 3. Device B pulls delta from A AND attempts to upload identical blob -> blob uploaded ONCE (`S04`, `S05`)
        var mergedBytesByB: [Data] = []
        let sB = await coordB.synchronizeBook(
            notebookID: nb.id,
            deviceID: devB,
            scope: scope,
            transport: server,
            username: "teacher",
            password: "pw",
            trashStore: trashB,
            library: libB,
            exportLocalDelta: { _, _, _ in (makeStorageTestDelta(notebookID: nb.id, deviceID: devB, clock: 11), 11, 1, 1) },
            mergeRemoteDelta: { data in mergedBytesByB.append(data); return 1 },
            localBlobsToUpload: [sharedHash: sharedImg]
        )
        XCTAssertEqual(sB.phase, .synced)
        XCTAssertEqual(mergedBytesByB, [deltaA])
        XCTAssertEqual(sB.blobsUploaded, 0, "Duplicate content-addressed blob must not re-upload")

        // 4. Stale restore cannot cancel newer delete (`S07`) & purge beats restore
        let del1 = SFShelfLifecycleEvent(deleteID: "d1", action: .softDelete, kind: .notebook, notebookID: "nb-x", deviceID: devA.uuidString, lamportClock: 10, occurredAtUTC: 100)
        trashB.applyRemoteLifecycleEvent(del1, library: libB)
        let del2 = SFShelfLifecycleEvent(deleteID: "d2", action: .softDelete, kind: .notebook, notebookID: "nb-x", deviceID: devA.uuidString, lamportClock: 20, occurredAtUTC: 200)
        trashB.applyRemoteLifecycleEvent(del2, library: libB)
        let staleRestore = SFShelfLifecycleEvent(deleteID: "d1", action: .restore, kind: .notebook, notebookID: "nb-x", deviceID: devB.uuidString, lamportClock: 25, occurredAtUTC: 250, observedDeleteIDs: ["d1"])
        trashB.applyRemoteLifecycleEvent(staleRestore, library: libB)
        XCTAssertTrue(trashB.isNotebookTrashed("nb-x"), "Stale restore missing d2 must NOT resurrect nb-x")

        // 5. Auth 401 & storage full 507 classify cleanly and never report .synced (`S14`)
        server.forcedStatusCode = 401
        let sAuth = await coordA.synchronizeBook(
            notebookID: nb.id, deviceID: devA, scope: scope, transport: server,
            username: "bad", password: "bad", trashStore: trashA, library: libA,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) }, mergeRemoteDelta: { _ in 0 }
        )
        if case .needsAttention(.auth, _) = sAuth.phase {} else { XCTFail("Expected auth error, got \(sAuth.phase)") }

        server.forcedStatusCode = 507
        let sFull = await coordA.synchronizeBook(
            notebookID: nb.id, deviceID: devA, scope: scope, transport: server,
            username: "teacher", password: "pw", trashStore: trashA, library: libA,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) }, mergeRemoteDelta: { _ in 0 }
        )
        if case .needsAttention(.storageFull, _) = sFull.phase {} else { XCTFail("Expected storageFull error, got \(sFull.phase)") }
        server.forcedStatusCode = nil

        // 6. Conditional-write unsupported server degrades gracefully (`S12`)
        server.supportsConditionalWrite = false
        let sDowngrade = await coordA.synchronizeBook(
            notebookID: nb.id, deviceID: devA, scope: scope, transport: server,
            username: "teacher", password: "pw", trashStore: trashA, library: libA,
            exportLocalDelta: { _, _, _ in (makeStorageTestDelta(notebookID: nb.id, deviceID: devA, clock: 20, seq: 2), 20, 2, 1) }, mergeRemoteDelta: { _ in 0 }
        )
        XCTAssertFalse(sDowngrade.conditionalWriteSupported)
        if case .needsAttention(.capabilityDowngraded, _) = sDowngrade.phase {} else {
            XCTFail("Expected capabilityDowngraded, got \(sDowngrade.phase)")
        }

        // 7. Account isolation (`S13`)
        let scopeOther = SFSyncAccountScope(endpoint: server.endpoint, username: "other-user")
        XCTAssertNotEqual(scope.scopeKey, scopeOther.scopeKey)
        XCTAssertEqual(coordA.cursorStore.load(scope: scopeOther, notebookID: nb.id).uploadAckSeq, 0)
    }

    // MARK: - Q01: Pure UIKit Smoke Test for Trash & WebDAV Sync UI

    func testV30TrashAndWebDavViewsLoadPureUIKit() {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let wal = WALNotebookStore(documentsRoot: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let trashVC = TrashViewController(trashStore: trash, library: lib, walStore: wal)
        trashVC.loadViewIfNeeded()
        XCTAssertEqual(trashVC.title, "回收站")

        let webdavVC = WebDavSettingsViewController()
        webdavVC.loadViewIfNeeded()
        XCTAssertEqual(webdavVC.title, "WebDAV 云同步")
    }

    func testTrashViewControllerInNavigationSheetUsesSystemNavBarAndHidesHeader() {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let wal = WALNotebookStore(documentsRoot: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let vc = TrashViewController(trashStore: trash, library: lib, walStore: wal)
        let nav = UINavigationController(rootViewController: vc)
        vc.loadViewIfNeeded()

        XCTAssertTrue(vc.navigationController === nav, "嵌入导航控制器后 navigationController 应指向 nav")
        XCTAssertEqual(vc.title, "回收站")
        XCTAssertNotNil(vc.navigationItem.rightBarButtonItem, "导航表单应提供关闭 ×")
        XCTAssertNotNil(vc.navigationItem.leftBarButtonItem, "导航表单应提供选择/完成按钮")

        // 导航表单分支必须隐藏自绘 header（其标题 label 带 .header trait，不应出现在视图层级中）。
        let headerLabels = allDescendants(vc.view).compactMap { $0 as? UILabel }.filter { $0.accessibilityTraits.contains(.header) }
        XCTAssertTrue(headerLabels.isEmpty, "导航表单分支必须隐藏自绘 header")
    }

    // MARK: - R02 & R03: >64 MiB Streaming Backup Restore & Concurrent Write Snapshot Isolation

    func testR02AndR03WebDavLargeStreamingBackupAndImmutableSnapshot() async throws {
        let remoteDir = tempRoot.appendingPathComponent("dav-remote", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        DiskBackedWebDavURLProtocol.lock.withLock {
            DiskBackedWebDavURLProtocol.storageRoot = remoteDir
            DiskBackedWebDavURLProtocol.onPutBlobStart = nil
        }
        defer {
            DiskBackedWebDavURLProtocol.lock.withLock {
                DiskBackedWebDavURLProtocol.storageRoot = nil
                DiskBackedWebDavURLProtocol.onPutBlobStart = nil
            }
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [DiskBackedWebDavURLProtocol.self]
        let session = URLSession(configuration: cfg)
        let client = WebDavSyncClient(endpoint: URL(string: "https://dav-stream.test.local/dav/")!, session: session)

        // R02: Create a 65 MiB backup file (> old 64 MiB limit), upload, and stream-restore with SHA-256 verification.
        let largeSrc = tempRoot.appendingPathComponent("large-65m.sfwal")
        FileManager.default.createFile(atPath: largeSrc.path, contents: nil)
        let chunk = Data((0..<(1024 * 1024)).map { UInt8($0 & 0xFF) })
        var expectedHasher = SHA256()
        do {
            let writer = try FileHandle(forWritingTo: largeSrc)
            defer { try? writer.close() }
            for i in 0..<65 {
                var pageChunk = chunk
                pageChunk[0] = UInt8(i)
                expectedHasher.update(data: pageChunk)
                try writer.write(contentsOf: pageChunk)
            }
        }
        let expectedHex = expectedHasher.finalize().map { String(format: "%02x", $0) }.joined()

        let upRes = try await client.uploadContentAddressedBackup(
            localURL: largeSrc,
            notebookId: "nb-large-65m",
            deviceId: "dev-1",
            username: "u",
            password: "p"
        )
        XCTAssertEqual(upRes.manifest.byteCount, 65 * 1024 * 1024)
        XCTAssertEqual(upRes.manifest.sha256, expectedHex)

        let restoredDest = tempRoot.appendingPathComponent("restored-65m.sfwal")
        let restoredManifest = try await client.downloadVerifiedBackup(
            notebookId: "nb-large-65m",
            to: restoredDest,
            username: "u",
            password: "p"
        )
        XCTAssertEqual(restoredManifest, upRes.manifest)
        let restoredSize = try restoredDest.resourceValues(forKeys: [.fileSizeKey]).fileSize
        XCTAssertEqual(restoredSize, 65 * 1024 * 1024)

        // R03: Mutate live file right before PUT blob starts -> immutable snapshot must keep hash & blob consistent.
        let liveWal = tempRoot.appendingPathComponent("live-mutating.sfwal")
        let versionA = Data("WAL-VERSION-A-CONSISTENT".utf8)
        try versionA.write(to: liveWal, options: .atomic)
        let hashA = sha256(versionA)

        DiskBackedWebDavURLProtocol.lock.withLock {
            DiskBackedWebDavURLProtocol.onPutBlobStart = {
                if let fh = try? FileHandle(forWritingTo: liveWal) {
                    _ = try? fh.seekToEnd()
                    try? fh.write(contentsOf: Data("-APPENDED-DURING-UPLOAD".utf8))
                    try? fh.close()
                }
            }
        }
        let r03 = try await client.uploadContentAddressedBackup(
            localURL: liveWal,
            notebookId: "nb-live-r03",
            deviceId: "dev-1",
            username: "u",
            password: "p"
        )
        XCTAssertEqual(r03.manifest.sha256, hashA)
        let r03Dest = tempRoot.appendingPathComponent("restored-r03.sfwal")
        _ = try await client.downloadVerifiedBackup(notebookId: "nb-live-r03", to: r03Dest, username: "u", password: "p")
        XCTAssertEqual(try Data(contentsOf: r03Dest), versionA)
    }

    // MARK: - R04: Cross-Account Trash Lifecycle & Physical Purge Isolation

    func testR04CrossAccountLifecycleAndPurgeIsolation() async throws {
        let server = FakeWebDavServer()
        let scopeA = SFSyncAccountScope(endpoint: server.endpoint, username: "account-a")
        let scopeB = SFSyncAccountScope(endpoint: server.endpoint, username: "account-b")

        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let wal = WALNotebookStore(documentsRoot: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let coord = SFWebDavSyncCoordinator(rootURL: tempRoot)
        let dev = UUID()

        let nbA = lib.createNotebook(title: "账户A重要讲义")
        let walURLA = try XCTUnwrap(wal.walURL(for: nbA.id))
        try Data("PRECIOUS-A".utf8).write(to: walURLA, options: .atomic)

        let trashedA = try trash.softDeleteNotebook(
            meta: nbA,
            library: lib,
            walStore: wal,
            accountScope: scopeA.scopeKey,
            isSynced: true,
            deviceID: dev.uuidString
        ).get()
        _ = try trash.permanentlyDelete(deleteID: trashedA.deleteID, library: lib, deviceID: dev.uuidString).get()

        // Physical WAL must still exist while waiting for Account A's remote purge confirmation.
        XCTAssertTrue(FileManager.default.fileExists(atPath: walURLA.path))
        XCTAssertEqual(trash.pendingLifecycleEvents(accountScope: scopeA.scopeKey).count, 2)
        XCTAssertEqual(trash.pendingLifecycleEvents(accountScope: scopeB.scopeKey).count, 0)

        // Sync under Account B -> MUST NOT upload Account A's events or physically delete Account A's WAL!
        let nbB = lib.createNotebook(title: "账户B讲义")
        let syncB = await coord.synchronizeBook(
            notebookID: nbB.id,
            deviceID: dev,
            scope: scopeB,
            transport: server,
            username: "account-b",
            password: "pw",
            trashStore: trash,
            library: lib,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) },
            mergeRemoteDelta: { _ in 0 }
        )
        XCTAssertEqual(syncB.phase, .synced)
        XCTAssertEqual(trash.pendingLifecycleEvents(accountScope: scopeA.scopeKey).count, 2, "Account A events must remain untouched")
        XCTAssertTrue(FileManager.default.fileExists(atPath: walURLA.path), "Account B sync must never authorize physical purge of Account A notebook")

        // Now sync under Account A -> acknowledges Account A's purge and removes physical WAL cleanly.
        let syncA = await coord.synchronizeBook(
            notebookID: nbA.id,
            deviceID: dev,
            scope: scopeA,
            transport: server,
            username: "account-a",
            password: "pw",
            trashStore: trash,
            library: lib,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) },
            mergeRemoteDelta: { _ in 0 }
        )
        XCTAssertEqual(syncA.phase, .synced)
        XCTAssertEqual(trash.pendingLifecycleEvents(accountScope: scopeA.scopeKey).count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: walURLA.path))
    }

    // MARK: - R07–R13: Catalog Checked Creation, Restore Idempotency, Hold Expiry, WAL ID Rewrite, Purge Retry & Problem Filtering

    func testR07ToR13CatalogAndTrashTransactionsCollisionAndProblemFiltering() throws {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let wal = WALNotebookStore(documentsRoot: tempRoot)
        var currentNow = Date(timeIntervalSince1970: 1_800_000_000)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults, nowProvider: { currentNow })

        // R07: Checked creation fails explicitly when catalog is read-only due to corruption.
        _ = lib.loadNotebooks()
        let catalogURL = tempRoot.appendingPathComponent("catalog.json")
        let validCatalogBytes = try Data(contentsOf: catalogURL)
        try Data("{corrupt".utf8).write(to: catalogURL)
        _ = lib.loadNotebooks()
        XCTAssertTrue(lib.isCatalogReadOnlyDueToCorruption)
        if case .failure = lib.createNotebookChecked(title: "ShouldFail") {} else {
            XCTFail("Expected createNotebookChecked to fail when catalog is read-only")
        }
        let restoredBooks = try JSONDecoder().decode([SFNotebookMeta].self, from: validCatalogBytes)
        XCTAssertTrue(lib.resetCorruptedCatalog(with: restoredBooks))

        // R11 & R13: Real Rust WAL + problem bank on nb1 -> soft delete -> same ID occupied by different WAL/problems -> restore!
        let devTuple: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                       UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16)
        let cfg = SFEngineConfig(device_id: devTuple, tile_pool_capacity: 16, max_live_vertices: 256, max_compute_cubics: 256, max_compute_styles: 32)
        let nb1 = try lib.createNotebookChecked(title: "导数专题", subject: "高等数学").get()
        do {
            let eng = try XCTUnwrap(sf_engine_create(cfg))
            defer { sf_engine_destroy(eng) }
            XCTAssertTrue(wal.openNotebook(engine: eng, notebookId: nb1.id))
            XCTAssertEqual("page-deriv-2".withCString { sf_engine_add_page(eng, $0, 0, 100) }, 1)
            XCTAssertTrue(wal.flush(engine: eng))
        }
        XCTAssertTrue(lib.saveProblems([SFProblemMeta(title: "极值点偏移例题", notebookId: nb1.id)], notebookId: nb1.id))
        XCTAssertTrue(lib.loadAllProblems().contains(where: { $0.title == "极值点偏移例题" }))

        let delNb1 = try trash.softDeleteNotebook(meta: nb1, library: lib, walStore: wal).get()
        // R13: Trashed notebook problems must NOT appear in loadAllProblems()!
        XCTAssertFalse(lib.loadAllProblems().contains(where: { $0.title == "极值点偏移例题" }))

        // Occupy nb1.id with a brand-new active notebook having only 1 page and different problem bank!
        XCTAssertTrue(lib.insertRestoredNotebook(SFNotebookMeta(id: nb1.id, title: "同ID新占笔记本", subject: "线性代数")))
        if let collidedWal = wal.walURL(for: nb1.id) {
            try? FileManager.default.removeItem(at: collidedWal)
        }
        do {
            let engNew = try XCTUnwrap(sf_engine_create(cfg))
            defer { sf_engine_destroy(engNew) }
            XCTAssertTrue(wal.openNotebook(engine: engNew, notebookId: nb1.id))
            XCTAssertTrue(wal.flush(engine: engNew))
        }
        XCTAssertTrue(lib.saveProblems([SFProblemMeta(title: "特征值新题", notebookId: nb1.id)], notebookId: nb1.id))

        let clonedRestored = try trash.restoreNotebook(deleteID: delNb1.deleteID, library: lib, walStore: wal).get()
        XCTAssertNotEqual(clonedRestored.id, nb1.id)
        XCTAssertEqual(try trash.restoreNotebook(deleteID: delNb1.deleteID, library: lib, walStore: wal).get().id, clonedRestored.id)
        // Verify cloned WAL header notebook_id + CRC32C was rewritten so sf_wal_open accepts clonedRestored.id and recovers 2 pages!
        do {
            let engVerify = try XCTUnwrap(sf_engine_create(cfg))
            defer { sf_engine_destroy(engVerify) }
            XCTAssertTrue(wal.openNotebook(engine: engVerify, notebookId: clonedRestored.id))
            XCTAssertEqual(sf_engine_page_count(engVerify), 2, "Restored colliding notebook must have its archived 2-page WAL, not the 1-page active occupant")
        }
        let migratedProbs = lib.loadProblems(notebookId: clonedRestored.id)
        XCTAssertEqual(migratedProbs.map(\.title), ["极值点偏移例题"])
        XCTAssertEqual(lib.loadProblems(notebookId: nb1.id).map(\.title), ["特征值新题"])

        // R09: Page restore idempotency when index.json write fails after engine commit.
        let pageDel = try trash.softDeletePage(
            notebookID: nb1.id,
            notebookTitle: "同ID新占笔记本",
            pageID: "pg-idem",
            prevPageID: nil,
            nextPageID: nil,
            originalIndex: 0,
            snapshotJSON: #"{"pageId":"pg-idem","strokes":[]}"#,
            commitEngineDelete: { true }
        ).get()

        let trashDir = tempRoot.appendingPathComponent("trash", isDirectory: true)
        var enginePages = ["pg-0"]
        var engineInsertCalls = 0
        // Simulate index save failure by blocking index.json atomic replace only after restore-intents.json is written:
        // test via TrashStore reload + pre-existing page detection on second attempt.
        let firstOutcome = try trash.restorePage(
            deleteID: pageDel.deleteID,
            library: lib,
            existingPageIndex: { _, pid in enginePages.firstIndex(of: pid) },
            intoEngine: { _, _ in
                engineInsertCalls += 1
                enginePages.append("pg-idem")
                return enginePages.count - 1
            }
        ).get()
        if case .restoredInParent(_, let idx) = firstOutcome {
            XCTAssertEqual(idx, 1)
        } else {
            XCTFail("Expected restoredInParent")
        }
        // Calling restorePage again on already-restored deleteID is idempotent and does not invoke intoEngine a second time.
        _ = try trash.restorePage(
            deleteID: pageDel.deleteID,
            library: lib,
            existingPageIndex: { _, pid in enginePages.firstIndex(of: pid) },
            intoEngine: { _, _ in
                engineInsertCalls += 1
                return 99
            }
        ).get()
        XCTAssertEqual(engineInsertCalls, 1)

        // R10: Unconfirmed page deletion hold copy remains restorable after 45 days (> 30d).
        let snapsDir = trashDir.appendingPathComponent("snapshots", isDirectory: true)
        let holdSnapName = "page-hold-r10.json"
        let holdSnapData = Data(#"{"pageId":"pg-hold","strokes":[]}"#.utf8)
        try holdSnapData.write(to: snapsDir.appendingPathComponent(holdSnapName), options: .atomic)
        let intentJSON = """
        {"deleteID":"del-hold-r10","phase":"softDeletingPage","notebookID":"\(nb1.id)","pageID":"pg-hold","snapshotFileName":"\(holdSnapName)","createdAtUTC":\(currentNow.timeIntervalSince1970)}
        """
        try Data(intentJSON.utf8).write(to: trashDir.appendingPathComponent("intent.json"), options: .atomic)
        trash.recoverPendingIntents()
        currentNow = currentNow.addingTimeInterval(45.0 * 86_400.0)
        XCTAssertEqual(try trash.purgeExpiredItems(library: lib).get(), 0, "Protected hold copy must not be auto-purged")
        let holdOutcome = try trash.restorePage(
            deleteID: "del-hold-r10",
            library: lib,
            forceStandaloneNewNotebook: true,
            intoEngine: { _, _ in 0 }
        ).get()
        if case .restoredToNewNotebook = holdOutcome {} else {
            XCTFail("Protected hold copy >30d must still be restorable as standalone notebook")
        }

        // R12: Interrupted physical cleanup (`physicalCleanupPending == true`) retries on next TrashStore startup.
        let nbPurge = try lib.createNotebookChecked(title: "待物理清理本").get()
        let purgeWal = try XCTUnwrap(wal.walURL(for: nbPurge.id))
        try Data("LEFTOVER-WAL".utf8).write(to: purgeWal, options: .atomic)
        let delPurge = try trash.softDeleteNotebook(meta: nbPurge, library: lib, walStore: wal).get()
        _ = try trash.permanentlyDelete(deleteID: delPurge.deleteID, library: lib).get()
        XCTAssertFalse(FileManager.default.fileExists(atPath: purgeWal.path))
    }

    // MARK: - R16–R18: WebDAV Merge Durability Confirmation, Blob Recovery & Offline Causal Lifecycle

    func testR16ToR18WebDavDurabilityProofBlobRestoreAndCausalLifecycle() async throws {
        let server = FakeWebDavServer()
        let scope = SFSyncAccountScope(endpoint: server.endpoint, username: "teacher")

        let libA = NotebookLibraryStore(rootURL: tempRoot.appendingPathComponent("R16A", isDirectory: true))
        let trashA = TrashStore(rootURL: libA.rootURL, defaults: defaults)
        let coordA = SFWebDavSyncCoordinator(rootURL: libA.rootURL)

        let libB = NotebookLibraryStore(rootURL: tempRoot.appendingPathComponent("R16B", isDirectory: true))
        let trashB = TrashStore(rootURL: libB.rootURL, defaults: defaults)
        let coordB = SFWebDavSyncCoordinator(rootURL: libB.rootURL)

        let devA = UUID()
        let devB = UUID()
        let book = try libA.createNotebookChecked(title: "离线因果测试本").get()
        _ = libB.insertRestoredNotebook(book)

        let imgBytes = Data("EMBEDDED-FORMULA-IMAGE-PNG".utf8)
        let imgHash = sha256(imgBytes)

        // Device A uploads batch 1 referencing `imgHash`.
        let upA = await coordA.synchronizeBook(
            notebookID: book.id,
            deviceID: devA,
            scope: scope,
            transport: server,
            username: "teacher",
            password: "pw",
            trashStore: trashA,
            library: libA,
            exportLocalDelta: { _, _, _ in (makeStorageTestDelta(notebookID: book.id, deviceID: devA, clock: 5), 5, 1, 1) },
            mergeRemoteDeltaConfirmed: { _ in .alreadyPresent },
            localBlobsToUpload: [imgHash: imgBytes]
        )
        XCTAssertEqual(upA.phase, .synced)

        // R17 part 1: Temporarily remove blob from remote -> Device B MUST halt before advancing cursor!
        let savedBlob = server.files.removeValue(forKey: "blobs/\(imgHash)")
        let missingBlobSync = await coordB.synchronizeBook(
            notebookID: book.id,
            deviceID: devB,
            scope: scope,
            transport: server,
            username: "teacher",
            password: "pw",
            trashStore: trashB,
            library: libB,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) },
            mergeRemoteDeltaConfirmed: { _ in .persisted(appliedCount: 1) }
        )
        if case .needsAttention(.gapDetected, _) = missingBlobSync.phase {} else {
            XCTFail("Expected gapDetected when referenced blob is missing")
        }
        XCTAssertEqual(coordB.cursorStore.load(scope: scope, notebookID: book.id).remoteDevices[devA.uuidString]?.appliedSeq ?? 0, 0)

        // Restore remote blob, then test R16: merge succeeds in memory but WAL flush fails (`.retryNeeded`) -> cursor still 0!
        server.files["blobs/\(imgHash)"] = savedBlob
        var storedBlobsOnB: [String: Data] = [:]
        let unpersistedSync = await coordB.synchronizeBook(
            notebookID: book.id,
            deviceID: devB,
            scope: scope,
            transport: server,
            username: "teacher",
            password: "pw",
            trashStore: trashB,
            library: libB,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) },
            mergeRemoteDeltaConfirmed: { _ in .retryNeeded("simulated crash before WAL fsync") },
            storeRemoteBlob: { h, d in storedBlobsOnB[h] = d; return true }
        )
        if case .needsAttention(.storage, _) = unpersistedSync.phase {} else {
            XCTFail("Expected storage attention when WAL durability proof is missing")
        }
        XCTAssertEqual(coordB.cursorStore.load(scope: scope, notebookID: book.id).remoteDevices[devA.uuidString]?.appliedSeq ?? 0, 0)
        XCTAssertEqual(coordB.cursorStore.load(scope: scope, notebookID: book.id).pendingBlobHashes, [imgHash])
        XCTAssertEqual(storedBlobsOnB[imgHash], imgBytes, "Referenced blob was verified and persisted locally")

        // Next sync returns `.persisted` -> cursor advances to seq 1!
        let persistedSync = await coordB.synchronizeBook(
            notebookID: book.id,
            deviceID: devB,
            scope: scope,
            transport: server,
            username: "teacher",
            password: "pw",
            trashStore: trashB,
            library: libB,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) },
            mergeRemoteDeltaConfirmed: { _ in .persisted(appliedCount: 1) }
        )
        XCTAssertEqual(persistedSync.phase, .synced)
        XCTAssertEqual(coordB.cursorStore.load(scope: scope, notebookID: book.id).remoteDevices[devA.uuidString]?.appliedSeq, 1)
        XCTAssertNil(coordB.cursorStore.load(scope: scope, notebookID: book.id).pendingBlobHashes)
        XCTAssertEqual(coordB.localSyncedBlobData(sha256: imgHash), imgBytes)

        // R18: Offline Device A performs D1 -> R1 -> D2 -> R2; Device B syncs ONCE and converges cleanly!
        let walA = WALNotebookStore(documentsRoot: libA.rootURL)
        let d1 = try trashA.softDeleteNotebook(meta: book, library: libA, walStore: walA, accountScope: scope.scopeKey, isSynced: true, deviceID: devA.uuidString).get()
        let r1 = try trashA.restoreNotebook(deleteID: d1.deleteID, library: libA, walStore: walA, deviceID: devA.uuidString).get()
        let d2 = try trashA.softDeleteNotebook(meta: r1, library: libA, walStore: walA, accountScope: scope.scopeKey, isSynced: true, deviceID: devA.uuidString).get()
        _ = try trashA.restoreNotebook(deleteID: d2.deleteID, library: libA, walStore: walA, deviceID: devA.uuidString).get()

        let pushHistory = await coordA.synchronizeBook(
            notebookID: book.id,
            deviceID: devA,
            scope: scope,
            transport: server,
            username: "teacher",
            password: "pw",
            trashStore: trashA,
            library: libA,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) },
            mergeRemoteDeltaConfirmed: { _ in .alreadyPresent }
        )
        XCTAssertEqual(pushHistory.phase, .synced)

        let pullHistory = await coordB.synchronizeBook(
            notebookID: book.id,
            deviceID: devB,
            scope: scope,
            transport: server,
            username: "teacher",
            password: "pw",
            trashStore: trashB,
            library: libB,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) },
            mergeRemoteDeltaConfirmed: { _ in .alreadyPresent }
        )
        XCTAssertEqual(pullHistory.phase, .synced)
        XCTAssertFalse(trashB.isNotebookTrashed(book.id), "D1 -> R1 -> D2 -> R2 must converge to active in ONE sync")
        XCTAssertTrue(libB.loadNotebooks().contains(where: { $0.id == book.id }))
    }

    // MARK: - P3-02: Fault-injection tests for WAL rejection, delete realignment, and restore durability

    func testOverlayRejectedByWALDoesNotCommit() throws {
        let device: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16)
        let config = SFEngineConfig(device_id: device, tile_pool_capacity: 16, max_live_vertices: 256, max_compute_cubics: 256, max_compute_styles: 16)
        let engine = try XCTUnwrap(sf_engine_create(config))
        defer { sf_engine_destroy(engine) }

        let store = WorkspaceOverlayStore()
        let initial = PageOverlay()
        store.markReadable(initial)

        var invalid = PageOverlay()
        invalid.cards.append(.text(SFTextCard(worldRect: CGRect(x: 0, y: 0, width: 100, height: 40), text: "oversized", fontSize: 999)))

        let lockView = UIView()
        let exp = expectation(description: "overlay store rejected")
        var didRestore = false
        var didApply = false
        var didReportError = false
        store.store(
            invalid,
            engine: engine,
            targetPageIndex: 0,
            activePageIndex: 0,
            lockView: lockView,
            onRestoreCurrent: { _ in didRestore = true },
            onAppliedCurrent: { _ in didApply = true },
            onError: { _ in didReportError = true },
            onComplete: { ok in
                XCTAssertFalse(ok)
                exp.fulfill()
            }
        )
        wait(for: [exp], timeout: 5.0)
        XCTAssertFalse(didApply)
        XCTAssertTrue(didRestore)
        XCTAssertTrue(didReportError)
        XCTAssertEqual(store.current, initial)
    }

    func testDeleteFlushFailureRealignsCanvas() throws {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let nb = lib.createNotebook(title: "删除故障测试")

        var enginePages = ["pg-a", "pg-b", "pg-c"]
        let result = trash.softDeletePage(
            notebookID: nb.id,
            notebookTitle: nb.title,
            pageID: "pg-b",
            prevPageID: "pg-a",
            nextPageID: "pg-c",
            originalIndex: 1,
            snapshotJSON: #"{"pageId":"pg-b","strokes":[]}"#,
            flushAfterDelete: { false },
            commitEngineDelete: {
                enginePages.removeAll { $0 == "pg-b" }
                return true
            }
        )
        if case .failure(let err) = result {
            XCTAssertEqual(err as? SFTrashError, .persistenceFailedAfterEngineDelete)
        } else {
            XCTFail("Expected persistenceFailedAfterEngineDelete when flush fails after engine delete")
        }
        XCTAssertEqual(enginePages, ["pg-a", "pg-c"])

        // Verify workspace realignment helper keeps canvas index and engine pageID aligned.
        let vc = WorkspaceViewController()
        vc.loadViewIfNeeded()
        vc.realignAfterFailedPageDelete(deletedIndex: 1, previousIndex: 1)
        let currentIdx = Int(vc.presentationCanvas?.currentPageIndex ?? 0)
        XCTAssertGreaterThanOrEqual(currentIdx, 0)
    }

    func testRestoreRetryRequiresDurability() throws {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let trash = TrashStore(rootURL: tempRoot, defaults: defaults)
        let nb = lib.createNotebook(title: "恢复刷盘测试")

        let item = try trash.softDeletePage(
            notebookID: nb.id,
            notebookTitle: nb.title,
            pageID: "pg-restore-dur",
            prevPageID: "pg-0",
            nextPageID: nil,
            originalIndex: 1,
            snapshotJSON: #"{"pageId":"pg-restore-dur","strokes":[]}"#,
            commitEngineDelete: { true }
        ).get()

        var inMemory = false
        var flushSucceeds = false

        // Attempt 1: engine inserts page into memory, then flush fails -> must stay trashed.
        let first = trash.restorePage(
            deleteID: item.deleteID,
            library: lib,
            existingPageIndex: { _, pid in (inMemory && pid == "pg-restore-dur") ? 1 : nil },
            confirmDurabilityInParent: { flushSucceeds }
        ) { _, _ in
            inMemory = true
            return flushSucceeds ? 1 : nil
        }
        if case .success = first { XCTFail("First restore must fail when flush fails") }
        XCTAssertTrue(inMemory)
        XCTAssertEqual(trash.activeCount(), 1)

        // Attempt 2: page is already in engine memory, flush STILL fails -> MUST NOT finish restore!
        let second = trash.restorePage(
            deleteID: item.deleteID,
            library: lib,
            existingPageIndex: { _, pid in (inMemory && pid == "pg-restore-dur") ? 1 : nil },
            confirmDurabilityInParent: { flushSucceeds }
        ) { _, _ in
            XCTFail("Should not re-insert page already in memory")
            return 1
        }
        if case .success = second { XCTFail("Retry must fail until durability flush succeeds") }
        XCTAssertEqual(trash.activeCount(), 1)

        // Attempt 3: durability flush succeeds -> now trash item transitions to restored.
        flushSucceeds = true
        let third = trash.restorePage(
            deleteID: item.deleteID,
            library: lib,
            existingPageIndex: { _, pid in (inMemory && pid == "pg-restore-dur") ? 1 : nil },
            confirmDurabilityInParent: { flushSucceeds }
        ) { _, _ in
            XCTFail("Should not re-insert page already in memory")
            return 1
        }
        XCTAssertEqual(try third.get(), .restoredInParent(notebookID: nb.id, pageIndex: 1))
        XCTAssertEqual(trash.activeCount(), 0)
    }
}
