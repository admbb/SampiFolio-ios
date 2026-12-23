import UIKit

/// Excalidraw official library catalog & local installation store
/// mirroring Android `OfficialMarket.kt` / `ExcalidrawLibStore.kt`.
final class ExcalidrawMarketStore {
    struct OfficialLibrary: Codable, Equatable {
        let name: String
        let description: String
        let source: String
        let preview: String
        let updated: String?
    }

    struct InstalledLibrary: Codable, Equatable {
        let id: String
        let name: String
        let fileName: String
        let installedAt: Date
    }

    private static let catalogFile = "catalog.json"
    private static let installedFile = "installed.json"

    static var baseDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("SampiFolioExcalidrawLibs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func catalogURL(useMirror: Bool) -> URL {
        if useMirror {
            return URL(string: "https://cdn.jsdelivr.net/gh/excalidraw/excalidraw-libraries@main/libraries.json")!
        }
        return URL(string: "https://libraries.excalidraw.com/libraries.json")!
    }

    static func downloadURL(for source: String, useMirror: Bool) -> URL? {
        guard !source.contains(".."), !source.hasPrefix("/") else { return nil }
        if useMirror {
            return URL(string: "https://cdn.jsdelivr.net/gh/excalidraw/excalidraw-libraries@main/libraries/\(source)")
        }
        return URL(string: "https://libraries.excalidraw.com/libraries/\(source)")
    }

    static func previewURL(for preview: String, useMirror: Bool) -> URL? {
        guard !preview.contains(".."), !preview.isEmpty else { return nil }
        if preview.hasPrefix("https://") { return URL(string: preview) }
        if useMirror {
            return URL(string: "https://cdn.jsdelivr.net/gh/excalidraw/excalidraw-libraries@main/libraries/\(preview)")
        }
        return URL(string: "https://libraries.excalidraw.com/libraries/\(preview)")
    }

    static func cachedCatalog() -> [OfficialLibrary] {
        let url = baseDir.appendingPathComponent(catalogFile)
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([OfficialLibrary].self, from: data) else {
            return []
        }
        return items
    }

    static func fetchCatalog(useMirror: Bool) async throws -> [OfficialLibrary] {
        var req = URLRequest(url: catalogURL(useMirror: useMirror))
        req.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              data.count <= 8 * 1024 * 1024 else {
            throw URLError(.badServerResponse)
        }
        let items = try JSONDecoder().decode([OfficialLibrary].self, from: data)
        try? data.write(to: baseDir.appendingPathComponent(catalogFile), options: .atomic)
        return items
    }

    static func loadInstalled() -> [InstalledLibrary] {
        let url = baseDir.appendingPathComponent(installedFile)
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([InstalledLibrary].self, from: data) else {
            return []
        }
        return list
    }

    private static func saveInstalled(_ list: [InstalledLibrary]) {
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: baseDir.appendingPathComponent(installedFile), options: .atomic)
        }
    }

    static func install(_ lib: OfficialLibrary, useMirror: Bool) async throws -> InstalledLibrary {
        guard let url = downloadURL(for: lib.source, useMirror: useMirror) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              data.count > 0, data.count <= 16 * 1024 * 1024 else {
            throw URLError(.badServerResponse)
        }
        // Basic JSON sanity check
        _ = try JSONSerialization.jsonObject(with: data)
        let id = UUID().uuidString
        let fileName = "\(id).excalidrawlib"
        try data.write(to: baseDir.appendingPathComponent(fileName), options: .atomic)
        var list = loadInstalled()
        list.removeAll { $0.name == lib.name }
        let entry = InstalledLibrary(id: id, name: lib.name, fileName: fileName, installedAt: Date())
        list.insert(entry, at: 0)
        saveInstalled(list)
        return entry
    }

    static func uninstall(id: String) {
        var list = loadInstalled()
        if let idx = list.firstIndex(where: { $0.id == id }) {
            let fileURL = baseDir.appendingPathComponent(list[idx].fileName)
            try? FileManager.default.removeItem(at: fileURL)
            list.remove(at: idx)
            saveInstalled(list)
        }
    }

    static func data(for installed: InstalledLibrary) -> Data? {
        try? Data(contentsOf: baseDir.appendingPathComponent(installed.fileName))
    }
}
