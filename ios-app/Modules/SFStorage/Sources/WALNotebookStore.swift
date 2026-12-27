import Foundation
import CryptoKit
import CSampiFolioCore

/// Manages `.sfwal` append-only local persistence and Android `.mathnote` v2 import/export.
public final class WALNotebookStore {
    public let documentsRoot: URL

    public init(documentsRoot: URL? = nil) {
        if let root = documentsRoot {
            self.documentsRoot = root
        } else {
            let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
            self.documentsRoot = base.appendingPathComponent("SampiFolioNotebooks", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.documentsRoot, withIntermediateDirectories: true)
    }

    /// Mirrors Rust `is_safe_id`: `[A-Za-z0-9_-]{1,128}` to block path traversal (H2 fix).
    public static func isSafeIdentifier(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 128 else { return false }
        return id.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || // 0-9
            (b >= 0x41 && b <= 0x5A) || // A-Z
            (b >= 0x61 && b <= 0x7A) || // a-z
            b == 0x5F || b == 0x2D      // _ or -
        }
    }

    /// Returns a validated `.sfwal` URL strictly inside `documentsRoot`, or `nil` if `notebookId` is unsafe.
    public func walURL(for notebookId: String) -> URL? {
        guard Self.isSafeIdentifier(notebookId) else { return nil }
        let candidate = documentsRoot.appendingPathComponent("\(notebookId).sfwal").standardizedFileURL
        let rootPrefix = documentsRoot.standardizedFileURL.path + "/"
        guard candidate.path.hasPrefix(rootPrefix) else { return nil }
        return candidate
    }

    @discardableResult
    public func openNotebook(engine: OpaquePointer, notebookId: String) -> Bool {
        guard let url = walURL(for: notebookId) else { return false }
        do { _ = try SFStorageFile.stampIfPresent(url) } catch { return false }
        let path = url.path
        return path.withCString { p in
            notebookId.withCString { id in
                sf_wal_open(engine, p, id)
            }
        }
    }

    @discardableResult
    public func flush(engine: OpaquePointer) -> Bool {
        sf_wal_flush_interactive(engine)
    }

    public func exportMathnoteV2(engine: OpaquePointer) -> String? {
        let res = sf_export_mathnote_v2(engine)
        defer { sf_string_free(res.ptr) }
        guard res.ok, let ptr = res.ptr else { return nil }
        return String(cString: ptr)
    }

    @discardableResult
    public func importMathnoteV2(engine: OpaquePointer, json: String) -> Bool {
        guard !json.utf8.contains(0) else { return false }
        return json.withCString { sf_import_mathnote_v2(engine, $0) }
    }

    private static let crc32cTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var crc = UInt32(i)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? ((crc >> 1) ^ 0x82F6_3B78) : (crc >> 1)
            }
            return crc
        }
    }()

    public static func crc32c<S: Sequence>(_ bytes: S) -> UInt32 where S.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            let idx = Int((crc ^ UInt32(b)) & 0xFF)
            crc = crc32cTable[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    // A zero Rust merge count can mean either rejection or idempotent replay.
    // Reject damaged frames before the merge callback can acknowledge them.
    static func validateDelta(_ data: Data, notebookID: String, recordCount: Int) -> Bool {
        guard data.count >= 64, recordCount > 0 else { return false }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            func word(_ offset: Int) -> UInt32 {
                bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
            }
            let clockLimit: UInt64 = 9_007_199_254_740_990
            guard bytes.starts(with: [0x53, 0x46, 0x57, 0x4C]), word(4) == 1,
                  bytes[8..<24].elementsEqual(notebookIDBytes16(notebookID)),
                  bytes.loadUnaligned(fromByteOffset: 32, as: UInt64.self).littleEndian < clockLimit,
                  crc32c(bytes[..<60]) == word(60) else { return false }
            var offset = 64
            var frames = 0
            while offset < bytes.count {
                guard bytes.count - offset >= 8 else { return false }
                let length = Int(word(offset))
                let checksum = word(offset + 4)
                offset += 8
                guard (64...16 * 1024 * 1024).contains(length), length <= bytes.count - offset,
                      bytes.loadUnaligned(fromByteOffset: offset + 16, as: UInt64.self).littleEndian < clockLimit,
                      crc32c(bytes[offset..<(offset + length)]) == checksum else { return false }
                frames += 1
                offset += length
            }
            return frames == recordCount
        }
    }

    /// Mirrors Rust `sf_protocol::crdt::string_id_to_bytes16` byte-for-byte.
    public static func notebookIDBytes16(_ id: String) -> [UInt8] {
        let compact = id.filter { $0 != "-" }
        if compact.utf8.count == 32 {
            var decoded: [UInt8] = []
            decoded.reserveCapacity(16)
            let utf8 = Array(compact.utf8)
            var ok = true
            for i in 0..<16 {
                func nibble(_ c: UInt8) -> UInt8? {
                    switch c {
                    case 0x30...0x39: return c - 0x30
                    case 0x61...0x66: return c - 0x61 + 10
                    case 0x41...0x46: return c - 0x41 + 10
                    default: return nil
                    }
                }
                guard let hi = nibble(utf8[i * 2]), let lo = nibble(utf8[i * 2 + 1]) else {
                    ok = false
                    break
                }
                decoded.append((hi << 4) | lo)
            }
            if ok && decoded.count == 16 {
                return decoded
            }
        }
        return Array(SHA256.hash(data: Data(id.utf8)).prefix(16))
    }

    /// Atomically clones a `.sfwal` file to `dstURL` and rewrites its 64-byte `WalFileHeader`
    /// (`notebook_id` + Castagnoli CRC32C) so `sf_wal_open` accepts the new notebook identity.
    public static func cloneWalRewritingNotebookID(
        from srcURL: URL,
        to dstURL: URL,
        newNotebookId: String
    ) throws {
        guard isSafeIdentifier(newNotebookId), let source = try SFStorageFile.stampIfPresent(srcURL),
              srcURL.standardizedFileURL != dstURL.standardizedFileURL else {
            throw URLError(.badURL)
        }
        if let target = try SFStorageFile.stampIfPresent(dstURL), target.inode == source.inode {
            throw URLError(.badURL)
        }
        let fm = FileManager.default
        let parent = dstURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stagedURL = parent.appendingPathComponent(".\(dstURL.lastPathComponent).\(UUID().uuidString).clone")
        defer { try? fm.removeItem(at: stagedURL) }
        try fm.copyItem(at: srcURL, to: stagedURL)
        guard try SFStorageFile.stampIfPresent(stagedURL)?.size == source.size,
              try SFStorageFile.stampIfPresent(srcURL) == source else { throw URLError(.cannotDecodeRawData) }

        let handle = try FileHandle(forUpdating: stagedURL)
        do {
            let hdrData = try handle.read(upToCount: 64) ?? Data()
            guard hdrData.count == 64 else { throw URLError(.cannotDecodeRawData) }
            var hdr = Array(hdrData)
            let checksum = hdrData.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                raw.loadUnaligned(fromByteOffset: 60, as: UInt32.self).littleEndian
            }
            guard hdr.starts(with: [0x53, 0x46, 0x57, 0x4C, 1, 0, 0, 0]),
                  crc32c(hdr[..<60]) == checksum else { throw URLError(.cannotDecodeRawData) }
            // Validate the staged bytes before publishing the new identity.
            while let prefix = try autoreleasepool(invoking: { try handle.read(upToCount: 8) }), !prefix.isEmpty {
                guard prefix.count == 8 else { throw URLError(.cannotDecodeRawData) }
                let (length, checksum) = prefix.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    (Int(raw.loadUnaligned(as: UInt32.self).littleEndian),
                     raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian)
                }
                guard (64...16 * 1024 * 1024).contains(length),
                      let body = try autoreleasepool(invoking: { try handle.read(upToCount: length) }),
                      body.count == length, crc32c(body) == checksum else {
                    throw URLError(.cannotDecodeRawData)
                }
            }
            hdr.replaceSubrange(8..<24, with: notebookIDBytes16(newNotebookId))
            let updatedCRC = crc32c(hdr[..<60]).littleEndian
            withUnsafeBytes(of: updatedCRC) { hdr.replaceSubrange(60..<64, with: $0) }
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Data(hdr))
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        try SFStorageFile.publish(stagedURL, to: dstURL)
    }
}

public enum WebDavReachability: Equatable {
    case reachable
    case authRequired
    case unreachable(String)
}

public struct WebDavPutResponse: Equatable, Sendable {
    public let statusCode: Int
    public let etag: String?

    public init(statusCode: Int, etag: String?) {
        self.statusCode = statusCode
        self.etag = etag
    }
}

public struct WebDavGetResponse: Equatable, Sendable {
    public let statusCode: Int
    public let data: Data
    public let etag: String?

    public init(statusCode: Int, data: Data, etag: String?) {
        self.statusCode = statusCode
        self.data = data
        self.etag = etag
    }
}

public struct WebDavHeadResponse: Equatable, Sendable {
    public let exists: Bool
    public let statusCode: Int
    public let etag: String?
    public let contentLength: Int?

    public init(exists: Bool, statusCode: Int, etag: String?, contentLength: Int?) {
        self.exists = exists
        self.statusCode = statusCode
        self.etag = etag
        self.contentLength = contentLength
    }
}

public protocol WebDavTransport: AnyObject {
    var endpoint: URL { get }
    func checkReachability(username: String?, password: String?) async -> WebDavReachability
    func head(remotePath: String, username: String?, password: String?) async throws -> WebDavHeadResponse
    func get(remotePath: String, username: String?, password: String?) async throws -> WebDavGetResponse
    func put(data: Data, remotePath: String, ifMatch: String?, ifNoneMatch: String?, username: String?, password: String?) async throws -> WebDavPutResponse
    func listDirectory(remotePath: String, username: String?, password: String?) async throws -> [String]
    func ensureDirectory(remotePath: String, username: String?, password: String?) async throws
}

/// WebDAV sync client aligned with Android `WebDavBackupManager` paths
/// (`blobs/<sha256>`, `notebooks/<id>/manifest.json`, `notebooks/<id>/wal/<device_id>.sfwal`).
public final class WebDavSyncClient: WebDavTransport {
    /// Symmetric capacity limit shared by full-backup upload, blob verification, and file restore (512 MiB).
    public static let maxFullBackupBytes: Int = 512 * 1024 * 1024

    public let endpoint: URL
    private let session: URLSession

    public init(endpoint: URL, session: URLSession = .shared) {
        self.endpoint = endpoint.hasDirectoryPath ? endpoint : endpoint.appendingPathComponent("", isDirectory: true)
        self.session = session
    }

    private func remoteURL(_ path: String) -> URL? {
        guard endpoint.scheme?.lowercased() == "https", endpoint.host != nil,
              endpoint.user == nil, endpoint.password == nil, !path.hasPrefix("/"),
              !path.contains("%"), !path.contains("\\"), !path.contains("?"), !path.contains("#"),
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }),
              let relative = URL(string: path), relative.scheme == nil, relative.host == nil else { return nil }
        return URL(string: path, relativeTo: endpoint)?.absoluteURL
    }

    private func applyAuth(_ req: inout URLRequest, username: String?, password: String?) {
        guard let u = username, let p = password, !u.isEmpty else { return }
        let raw = Data("\(u):\(p)".utf8).base64EncodedString()
        req.setValue("Basic \(raw)", forHTTPHeaderField: "Authorization")
    }

    public func ensureDirectory(remotePath: String, username: String?, password: String?) async throws {
        let components = remotePath.split(separator: "/")
        guard !components.isEmpty else { return }
        var directory = ""
        for component in components {
            directory += String(component) + "/"
            guard let url = remoteURL(directory) else { throw URLError(.badURL) }
            var mkdir = URLRequest(url: url)
            mkdir.httpMethod = "MKCOL"
            mkdir.timeoutInterval = 30
            applyAuth(&mkdir, username: username, password: password)
            let (_, response) = try await session.data(for: mkdir)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) || http.statusCode == 405 else {
                throw URLError(.badServerResponse)
            }
        }
    }

    public func head(remotePath: String, username: String?, password: String?) async throws -> WebDavHeadResponse {
        guard let target = remoteURL(remotePath) else { throw URLError(.badURL) }
        var req = URLRequest(url: target)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 20
        applyAuth(&req, username: username, password: password)
        let (_, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let len = http.value(forHTTPHeaderField: "Content-Length").flatMap { Int($0) }
        let etag = http.value(forHTTPHeaderField: "ETag")
        if http.statusCode == 404 {
            return WebDavHeadResponse(exists: false, statusCode: 404, etag: nil, contentLength: nil)
        }
        return WebDavHeadResponse(exists: (200...299).contains(http.statusCode), statusCode: http.statusCode, etag: etag, contentLength: len)
    }

    // Keep untrusted responses off the heap until their size is known.
    private func boundedResponse(for request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        let (file, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200...299).contains(http.statusCode) else { return (Data(), http) }
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        return (try Data(contentsOf: file, options: .mappedIfSafe), http)
    }

    public func get(remotePath: String, username: String?, password: String?) async throws -> WebDavGetResponse {
        guard let target = remoteURL(remotePath) else { throw URLError(.badURL) }
        var req = URLRequest(url: target)
        req.httpMethod = "GET"
        req.timeoutInterval = 60
        applyAuth(&req, username: username, password: password)
        let limit = remotePath.hasSuffix("/manifest.json") ? 1_048_576 : 24 * 1024 * 1024
        let (data, http) = try await boundedResponse(for: req, limit: limit)
        if http.statusCode == 206 { throw URLError(.badServerResponse) }
        return WebDavGetResponse(statusCode: http.statusCode, data: data, etag: http.value(forHTTPHeaderField: "ETag"))
    }

    public func put(
        data: Data,
        remotePath: String,
        ifMatch: String?,
        ifNoneMatch: String?,
        username: String?,
        password: String?
    ) async throws -> WebDavPutResponse {
        guard let target = remoteURL(remotePath) else { throw URLError(.badURL) }
        let components = remotePath.split(separator: "/")
        if components.count > 1 {
            try await ensureDirectory(remotePath: components.dropLast().joined(separator: "/"), username: username, password: password)
        }
        var req = URLRequest(url: target)
        req.httpMethod = "PUT"
        req.httpBody = data
        req.timeoutInterval = 60
        if let ifMatch, !ifMatch.isEmpty {
            req.setValue(ifMatch, forHTTPHeaderField: "If-Match")
        }
        if let ifNoneMatch, !ifNoneMatch.isEmpty {
            req.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }
        applyAuth(&req, username: username, password: password)
        let (_, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return WebDavPutResponse(statusCode: http.statusCode, etag: http.value(forHTTPHeaderField: "ETag"))
    }

    /// Distinguishes reachable (2xx), authRequired (401), and unreachable states (L6 fix).
    public func checkReachability(username: String? = nil, password: String? = nil) async -> WebDavReachability {
        guard endpoint.scheme?.lowercased() == "https", endpoint.host != nil,
              endpoint.user == nil, endpoint.password == nil else { return .unreachable("HTTPS required") }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "PROPFIND"
        req.setValue("0", forHTTPHeaderField: "Depth")
        req.timeoutInterval = 15
        applyAuth(&req, username: username, password: password)
        do {
            let (_, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .unreachable("invalid response")
            }
            if (200...299).contains(http.statusCode) { return .reachable }
            if http.statusCode == 401 { return .authRequired }
            return .unreachable("HTTP \(http.statusCode)")
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }

    public static func makeImmutableBackupSnapshot(of localURL: URL) throws -> URL {
        guard let file = try SFStorageFile.stampIfPresent(localURL), file.size > 0 else {
            throw URLError(.zeroByteResource)
        }
        guard file.size <= UInt64(maxFullBackupBytes) else { throw URLError(.dataLengthExceedsMaximum) }
        let snapDir = FileManager.default.temporaryDirectory.appendingPathComponent("sf-backup-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: snapDir, withIntermediateDirectories: true)
        let snapURL = snapDir.appendingPathComponent("snap-\(UUID().uuidString).sfwal")
        do {
            try FileManager.default.copyItem(at: localURL, to: snapURL)
            guard try SFStorageFile.stampIfPresent(snapURL)?.size == file.size,
                  try SFStorageFile.stampIfPresent(localURL) == file else { throw URLError(.cannotDecodeRawData) }
            return snapURL
        } catch {
            try? FileManager.default.removeItem(at: snapURL)
            throw error
        }
    }

    public static func replaceFileAtomically(from sourceURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        guard let source = try SFStorageFile.stampIfPresent(sourceURL) else { throw CocoaError(.fileReadNoSuchFile) }
        let parent = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stagedURL = parent.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).part")
        defer { try? fm.removeItem(at: stagedURL) }
        try fm.copyItem(at: sourceURL, to: stagedURL)
        guard try SFStorageFile.stampIfPresent(stagedURL)?.size == source.size,
              try SFStorageFile.stampIfPresent(sourceURL) == source else { throw URLError(.cannotDecodeRawData) }
        try SFStorageFile.publish(stagedURL, to: destinationURL)
    }

    @discardableResult
    public func uploadFileWithResponse(
        localURL: URL,
        remotePath: String,
        ifMatch: String? = nil,
        ifNoneMatch: String? = nil,
        username: String?,
        password: String?
    ) async throws -> WebDavPutResponse {
        guard let target = remoteURL(remotePath) else {
            throw URLError(.badURL)
        }
        guard let file = try SFStorageFile.stampIfPresent(localURL),
              let size = Int(exactly: file.size), size <= Self.maxFullBackupBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        let components = remotePath.split(separator: "/")
        if components.count > 1 {
            try await ensureDirectory(
                remotePath: components.dropLast().joined(separator: "/"),
                username: username,
                password: password
            )
        }
        var req = URLRequest(url: target)
        req.httpMethod = "PUT"
        req.timeoutInterval = max(60, TimeInterval(size / (256 * 1024)) + 60)
        if let ifMatch, !ifMatch.isEmpty {
            req.setValue(ifMatch, forHTTPHeaderField: "If-Match")
        }
        if let ifNoneMatch, !ifNoneMatch.isEmpty {
            req.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }
        applyAuth(&req, username: username, password: password)
        let (_, resp) = try await session.upload(for: req, fromFile: localURL)
        guard let http = resp as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return WebDavPutResponse(statusCode: http.statusCode, etag: http.value(forHTTPHeaderField: "ETag"))
    }

    public func uploadFile(localURL: URL, remotePath: String, username: String?, password: String?) async throws {
        let resp = try await uploadFileWithResponse(
            localURL: localURL,
            remotePath: remotePath,
            username: username,
            password: password
        )
        guard (200...299).contains(resp.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }

    /// Streams a remote file to disk, verifies byte length and optional SHA-256 without whole-file RAM buffering,
    /// and atomically replaces `destinationURL`.
    public func downloadFile(
        remotePath: String,
        to destinationURL: URL,
        expectedSHA256: String? = nil,
        expectedByteCount: Int? = nil,
        username: String?,
        password: String?
    ) async throws {
        if let expectedByteCount {
            guard (1...Self.maxFullBackupBytes).contains(expectedByteCount) else {
                throw URLError(.dataLengthExceedsMaximum)
            }
        }
        if let expectedSHA256 {
            guard expectedSHA256.count == 64, expectedSHA256.allSatisfy({ $0.isHexDigit }) else {
                throw URLError(.badURL)
            }
        }
        guard let target = remoteURL(remotePath) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: target)
        req.httpMethod = "GET"
        req.timeoutInterval = 300
        applyAuth(&req, username: username, password: password)
        let (temporary, resp) = try await session.download(for: req)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...Self.maxFullBackupBytes).contains(size) else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        if let expectedByteCount, size != expectedByteCount {
            throw URLError(.cannotDecodeRawData)
        }
        if let expectedSHA256 {
            let (actualHex, actualBytes) = try Self.sha256Stream(fileURL: temporary)
            guard actualBytes == size, actualHex == expectedSHA256.lowercased() else {
                throw URLError(.cannotDecodeRawData)
            }
        }
        try Self.replaceFileAtomically(from: temporary, to: destinationURL)
    }

    public func downloadFile(remotePath: String, username: String?, password: String?) async throws -> Data {
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sf-dl-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: staging) }
        try await downloadFile(remotePath: remotePath, to: staging, username: username, password: password)
        return try Data(contentsOf: staging, options: .mappedIfSafe)
    }

    /// Lists direct child entry names inside a WebDAV directory using `PROPFIND` `Depth: 1`.
    public func listDirectory(remotePath: String, username: String?, password: String?) async throws -> [String] {
        let normalized = remotePath.hasSuffix("/") ? remotePath : remotePath + "/"
        guard let target = remoteURL(normalized) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: target)
        req.httpMethod = "PROPFIND"
        req.setValue("1", forHTTPHeaderField: "Depth")
        req.timeoutInterval = 20
        applyAuth(&req, username: username, password: password)
        let (data, http) = try await boundedResponse(for: req, limit: 24 * 1024 * 1024)
        if http.statusCode == 404 { return [] }
        guard http.statusCode == 207 || http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        guard let hrefs = WebDavPropfindParser.parseHrefs(data: data) else {
            throw URLError(.cannotParseResponse)
        }
        let targetPath = Self.normalizedDirectoryPath(target.standardized.path)
        var seen = Set<String>()
        var names: [String] = []
        for rawHref in hrefs {
            let trimmed = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard let resolved = URL(string: trimmed, relativeTo: target)?.absoluteURL.standardized,
                  resolved.scheme?.lowercased() == target.scheme?.lowercased(),
                  resolved.host?.lowercased() == target.host?.lowercased(),
                  (resolved.port ?? 443) == (target.port ?? 443),
                  Self.normalizedDirectoryPath(resolved.deletingLastPathComponent().path) == targetPath else { continue }
            let lastName = resolved.lastPathComponent
            guard !lastName.isEmpty, ![".", "..", "/"].contains(lastName),
                  !lastName.contains("/"), seen.insert(lastName).inserted else { continue }
            names.append(lastName)
        }
        return names.sorted()
    }

    private static func normalizedDirectoryPath(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func sha256Stream(fileURL: URL) throws -> (hex: String, byteCount: Int) {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        var totalBytes = 0
        let chunkSize = 1_048_576
        while true {
            let chunk: Data? = try autoreleasepool {
                try handle.read(upToCount: chunkSize)
            }
            guard let chunk = chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            totalBytes += chunk.count
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (hex, totalBytes)
    }

    /// Returns sorted valid device UUIDs that have uploaded `.sfwal` backups for `notebookId`.
    public func listRemoteDeviceIDs(notebookId: String, username: String?, password: String?) async throws -> [String] {
        guard WALNotebookStore.isSafeIdentifier(notebookId) else { throw URLError(.badURL) }
        let entries = try await listDirectory(remotePath: "notebooks/\(notebookId)/wal/", username: username, password: password)
        return entries.compactMap { name in
            guard name.lowercased().hasSuffix(".sfwal") else { return nil }
            let stem = String(name.dropLast(6))
            return UUID(uuidString: stem) != nil ? stem : nil
        }
    }

    public struct BackupManifest: Codable, Equatable {
        public let notebookId: String
        public let deviceId: String
        public let sha256: String
        public let byteCount: Int
        public let updatedAt: Double
    }

    /// Content-addressed incremental backup aligned with Android `WebDavBackupManager.kt`:
    /// snapshots `localURL` before hashing so concurrent appends cannot skew `blobs/<sha256>`,
    /// performs non-overwriting blob upload/verification, then commits `notebooks/<id>/manifest.json`.
    @discardableResult
    public func uploadContentAddressedBackup(
        localURL: URL,
        notebookId: String,
        deviceId: String,
        assumeImmutableSnapshot: Bool = false,
        username: String?,
        password: String?
    ) async throws -> (manifest: BackupManifest, deduplicated: Bool) {
        guard WALNotebookStore.isSafeIdentifier(notebookId), WALNotebookStore.isSafeIdentifier(deviceId) else {
            throw URLError(.badURL)
        }
        let ownedSnapshot: URL?
        let sourceURL: URL
        if assumeImmutableSnapshot {
            guard let file = try SFStorageFile.stampIfPresent(localURL), file.size > 0 else { throw URLError(.zeroByteResource) }
            guard file.size <= UInt64(Self.maxFullBackupBytes) else { throw URLError(.dataLengthExceedsMaximum) }
            ownedSnapshot = nil
            sourceURL = localURL
        } else {
            let snap = try Self.makeImmutableBackupSnapshot(of: localURL)
            ownedSnapshot = snap
            sourceURL = snap
        }
        defer {
            if let ownedSnapshot {
                try? FileManager.default.removeItem(at: ownedSnapshot)
            }
        }

        let (hash, byteCount) = try Self.sha256Stream(fileURL: sourceURL)
        guard (1...Self.maxFullBackupBytes).contains(byteCount) else {
            throw URLError(byteCount <= 0 ? .zeroByteResource : .dataLengthExceedsMaximum)
        }
        let blobPath = "blobs/\(hash)"
        let endpointHash = SHA256.hash(data: Data(endpoint.absoluteString.lowercased().utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
        let lastHashKey = "sf.webdav.lastBlobHash.\(notebookId).\(endpointHash)"

        var deduplicated = false
        let existingHead = try await head(remotePath: blobPath, username: username, password: password)
        guard existingHead.exists || existingHead.statusCode == 404 else { throw URLError(.badServerResponse) }
        if existingHead.exists {
            if let remoteLen = existingHead.contentLength, remoteLen != byteCount {
                throw URLError(.cannotDecodeRawData)
            }
            deduplicated = true
        } else {
            let putResp = try await uploadFileWithResponse(
                localURL: sourceURL,
                remotePath: blobPath,
                ifNoneMatch: "*",
                username: username,
                password: password
            )
            if (200...299).contains(putResp.statusCode) {
                deduplicated = false
            } else if putResp.statusCode == 412 {
                let verifyHead = try await head(remotePath: blobPath, username: username, password: password)
                guard verifyHead.exists, verifyHead.contentLength == nil || verifyHead.contentLength == byteCount else {
                    throw URLError(.cannotDecodeRawData)
                }
                deduplicated = true
            } else if putResp.statusCode == 400 || putResp.statusCode == 501 {
                // Fallback for WebDAV servers that reject If-None-Match on PUT: re-check HEAD before uploading immutable snapshot.
                let recheck = try await head(remotePath: blobPath, username: username, password: password)
                guard recheck.exists || recheck.statusCode == 404 else { throw URLError(.badServerResponse) }
            if recheck.exists {
                    if let remoteLen = recheck.contentLength, remoteLen != byteCount {
                        throw URLError(.cannotDecodeRawData)
                    }
                    deduplicated = true
                } else {
                    try await uploadFile(localURL: sourceURL, remotePath: blobPath, username: username, password: password)
                }
            } else {
                throw URLError(.badServerResponse)
            }
        }

        let manifest = BackupManifest(
            notebookId: notebookId,
            deviceId: deviceId,
            sha256: hash,
            byteCount: byteCount,
            updatedAt: Date().timeIntervalSince1970
        )
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("manifest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try JSONEncoder().encode(manifest).write(to: tmp, options: .atomic)
        // Upload manifest strictly after blob upload/verification succeeds so readers never observe a 404 or mismatched blob.
        try await uploadFile(localURL: tmp, remotePath: "notebooks/\(notebookId)/manifest.json", username: username, password: password)
        UserDefaults.standard.set(hash, forKey: lastHashKey)
        return (manifest, deduplicated)
    }

    /// Streams and verifies SHA-256 + optional byteCount of a content-addressed blob directly into `destinationURL`.
    public func downloadVerifiedBlob(
        sha256: String,
        expectedByteCount: Int? = nil,
        to destinationURL: URL,
        username: String?,
        password: String?
    ) async throws {
        guard sha256.count == 64, sha256.allSatisfy({ $0.isHexDigit }) else {
            throw URLError(.badURL)
        }
        try await downloadFile(
            remotePath: "blobs/\(sha256.lowercased())",
            to: destinationURL,
            expectedSHA256: sha256.lowercased(),
            expectedByteCount: expectedByteCount,
            username: username,
            password: password
        )
    }

    /// Downloads `notebooks/<notebookId>/manifest.json` and streams + verifies its content-addressed blob atomically to `destinationURL`.
    @discardableResult
    public func downloadVerifiedBackup(
        notebookId: String,
        to destinationURL: URL,
        username: String?,
        password: String?
    ) async throws -> BackupManifest {
        guard WALNotebookStore.isSafeIdentifier(notebookId) else {
            throw URLError(.badURL)
        }
        let manifestResp = try await get(
            remotePath: "notebooks/\(notebookId)/manifest.json",
            username: username,
            password: password
        )
        guard (200...299).contains(manifestResp.statusCode),
              manifestResp.data.count <= 1_048_576,
              let manifest = try? JSONDecoder().decode(BackupManifest.self, from: manifestResp.data),
              manifest.notebookId == notebookId,
              (1...Self.maxFullBackupBytes).contains(manifest.byteCount) else {
            throw URLError(.cannotDecodeRawData)
        }
        try await downloadVerifiedBlob(
            sha256: manifest.sha256,
            expectedByteCount: manifest.byteCount,
            to: destinationURL,
            username: username,
            password: password
        )
        return manifest
    }

    /// Downloads and verifies SHA-256 integrity of a content-addressed backup referenced by `manifest.json`.
    public func downloadVerifiedBlob(sha256: String, username: String?, password: String?) async throws -> Data {
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sf-verified-blob-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: staging) }
        try await downloadVerifiedBlob(sha256: sha256, to: staging, username: username, password: password)
        return try Data(contentsOf: staging, options: .mappedIfSafe)
    }
}

private final class WebDavPropfindParser: NSObject, XMLParserDelegate {
    private var isMultistatus = false
    private var elementStack: [String] = []
    private var currentHref: String?
    private var hrefs: [String] = []

    static func parseHrefs(data: Data) -> [String]? {
        let delegate = WebDavPropfindParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), delegate.isMultistatus else { return nil }
        return delegate.hrefs
    }

    private static func localName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...]).lowercased()
        }
        return elementName.lowercased()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = Self.localName(elementName)
        let parent = elementStack.last
        if parent == nil { isMultistatus = name == "multistatus" }
        elementStack.append(name)
        if name == "href", parent == "response" {
            currentHref = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentHref != nil {
            currentHref?.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = Self.localName(elementName)
        if name == "href", let value = currentHref {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                hrefs.append(trimmed)
            }
            currentHref = nil
        }
        if !elementStack.isEmpty {
            elementStack.removeLast()
        }
    }
}
