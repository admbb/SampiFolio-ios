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
            let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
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

    public func importMathnoteV2(engine: OpaquePointer, json: String) -> Bool {
        json.withCString { sf_import_mathnote_v2(engine, $0) }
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

    public func get(remotePath: String, username: String?, password: String?) async throws -> WebDavGetResponse {
        guard let target = remoteURL(remotePath) else { throw URLError(.badURL) }
        var req = URLRequest(url: target)
        req.httpMethod = "GET"
        req.timeoutInterval = 60
        applyAuth(&req, username: username, password: password)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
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
        guard endpoint.scheme?.lowercased() == "https", endpoint.host != nil else { return .unreachable("HTTPS required") }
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

    public func uploadFile(localURL: URL, remotePath: String, username: String?, password: String?) async throws {
        guard let target = remoteURL(remotePath) else {
            throw URLError(.badURL)
        }
        let components = remotePath.split(separator: "/")
        if components.count > 1 {
            var directory = ""
            for component in components.dropLast() {
                directory += String(component) + "/"
                guard let url = remoteURL(directory) else { throw URLError(.badURL) }
                var mkdir = URLRequest(url: url)
                mkdir.httpMethod = "MKCOL"
                mkdir.timeoutInterval = 30
                applyAuth(&mkdir, username: username, password: password)
                let (_, response) = try await session.data(for: mkdir)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) || http.statusCode == 405 else {
                    throw URLError(.badServerResponse)
                }
            }
        }
        var req = URLRequest(url: target)
        req.httpMethod = "PUT"
        req.timeoutInterval = 60
        applyAuth(&req, username: username, password: password)
        let (_, resp) = try await session.upload(for: req, fromFile: localURL)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }

    public func downloadFile(remotePath: String, username: String?, password: String?) async throws -> Data {
        guard let target = remoteURL(remotePath) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: target)
        req.httpMethod = "GET"
        req.timeoutInterval = 60
        applyAuth(&req, username: username, password: password)
        let (temporary, resp) = try await session.download(for: req)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...64 * 1024 * 1024).contains(size) else { throw URLError(.dataLengthExceedsMaximum) }
        return try Data(contentsOf: temporary, options: .mappedIfSafe)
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
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if http.statusCode == 404 { return [] }
        guard (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let hrefs = WebDavPropfindParser.parseHrefs(data: data)
        let targetPath = Self.normalizedDirectoryPath(target.standardized.path)
        var seen = Set<String>()
        var names: [String] = []
        for rawHref in hrefs {
            let trimmed = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let resolved = URL(string: trimmed, relativeTo: target)?.absoluteURL
            let resolvedPath: String
            let lastName: String
            if let resolved = resolved {
                resolvedPath = Self.normalizedDirectoryPath(resolved.standardized.path)
                lastName = resolved.lastPathComponent
            } else {
                let decoded = trimmed.removingPercentEncoding ?? trimmed
                resolvedPath = Self.normalizedDirectoryPath((decoded as NSString).standardizingPath)
                lastName = (resolvedPath as NSString).lastPathComponent
            }
            guard resolvedPath != targetPath,
                  !lastName.isEmpty,
                  lastName != "/",
                  seen.insert(lastName).inserted else { continue }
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
    /// uploads `blobs/<sha256>` only if missing or changed, then writes `notebooks/<id>/manifest.json`.
    @discardableResult
    public func uploadContentAddressedBackup(
        localURL: URL,
        notebookId: String,
        deviceId: String,
        username: String?,
        password: String?
    ) async throws -> (manifest: BackupManifest, deduplicated: Bool) {
        guard WALNotebookStore.isSafeIdentifier(notebookId), WALNotebookStore.isSafeIdentifier(deviceId) else {
            throw URLError(.badURL)
        }
        let (hash, byteCount) = try Self.sha256Stream(fileURL: localURL)
        let blobPath = "blobs/\(hash)"
        let endpointHash = SHA256.hash(data: Data(endpoint.absoluteString.lowercased().utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
        let lastHashKey = "sf.webdav.lastBlobHash.\(notebookId).\(endpointHash)"
        let previouslyUploaded = UserDefaults.standard.string(forKey: lastHashKey) == hash
        if !previouslyUploaded {
            try await uploadFile(localURL: localURL, remotePath: blobPath, username: username, password: password)
            UserDefaults.standard.set(hash, forKey: lastHashKey)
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
        // Upload manifest strictly after blob upload succeeds so readers never observe a 404 blob.
        try await uploadFile(localURL: tmp, remotePath: "notebooks/\(notebookId)/manifest.json", username: username, password: password)
        return (manifest, previouslyUploaded)
    }

    /// Downloads and verifies SHA-256 integrity of a content-addressed backup referenced by `manifest.json`.
    public func downloadVerifiedBlob(sha256: String, username: String?, password: String?) async throws -> Data {
        guard sha256.count == 64, sha256.allSatisfy({ $0.isHexDigit }) else {
            throw URLError(.badURL)
        }
        let data = try await downloadFile(remotePath: "blobs/\(sha256.lowercased())", username: username, password: password)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == sha256.lowercased() else {
            throw URLError(.cannotDecodeRawData)
        }
        return data
    }
}

private final class WebDavPropfindParser: NSObject, XMLParserDelegate {
    private var elementStack: [String] = []
    private var currentHref: String?
    private var hrefs: [String] = []

    static func parseHrefs(data: Data) -> [String] {
        let delegate = WebDavPropfindParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else { return [] }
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
