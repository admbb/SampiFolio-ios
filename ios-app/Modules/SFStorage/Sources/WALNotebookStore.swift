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

    public func walURL(for notebookId: String) -> URL {
        documentsRoot.appendingPathComponent("\(notebookId).sfwal")
    }

    @discardableResult
    public func openNotebook(engine: OpaquePointer, notebookId: String) -> Bool {
        let path = walURL(for: notebookId).path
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

/// WebDAV sync client stub aligned with Android `WebDavBackupManager` paths
/// (`blobs/<sha256>`, `notebooks/<id>/manifest.json`, `notebooks/<id>/wal/<device_id>.sfwal`).
public final class WebDavSyncClient {
    public let endpoint: URL
    private let session: URLSession

    public init(endpoint: URL, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.session = session
    }

    public func checkReachable() async -> Bool {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "PROPFIND"
        req.setValue("0", forHTTPHeaderField: "Depth")
        do {
            let (_, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse {
                return (200...299).contains(http.statusCode) || http.statusCode == 401
            }
            return false
        } catch {
            return false
        }
    }
}
