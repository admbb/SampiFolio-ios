import Foundation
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

    public func flush(engine: OpaquePointer) {
        _ = sf_wal_flush(engine)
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

/// WebDAV sync client aligned with Android `WebDavBackupManager` paths
/// (`blobs/<sha256>`, `notebooks/<id>/manifest.json`, `notebooks/<id>/wal/<device_id>.sfwal`).
public final class WebDavSyncClient {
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
        let data = try Data(contentsOf: localURL)
        let (_, resp) = try await session.upload(for: req, from: data)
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
}
