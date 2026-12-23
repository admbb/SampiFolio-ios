import Foundation
import SFModel

/// Persistent multi-notebook library catalog backed by JSON inside Documents/SampiFolioNotebooks.
public final class NotebookLibraryStore {
    public let rootURL: URL
    private let catalogURL: URL
    private let problemsURL: URL

    public init(rootURL: URL? = nil) {
        if let r = rootURL {
            self.rootURL = r
        } else {
            let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            self.rootURL = base.appendingPathComponent("SampiFolioNotebooks", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
        self.catalogURL = self.rootURL.appendingPathComponent("catalog.json")
        self.problemsURL = self.rootURL.appendingPathComponent("problems.json")
    }

    public func loadNotebooks() -> [SFNotebookMeta] {
        guard let data = try? Data(contentsOf: catalogURL),
              let list = try? JSONDecoder().decode([SFNotebookMeta].self, from: data),
              !list.isEmpty else {
            let initial = [SFNotebookMeta(id: "default-ipad-notebook", title: "数学讲义", subject: "高等数学", cover: .navy)]
            saveNotebooks(initial)
            return initial
        }
        return list
    }

    public func saveNotebooks(_ list: [SFNotebookMeta]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: catalogURL, options: [.atomic])
    }

    @discardableResult
    public func createNotebook(title: String, subject: String = "数学", cover: SFBookCover = .navy, style: SFPaperStyle = .grid, theme: SFPaperTheme = .warmIvory) -> SFNotebookMeta {
        var list = loadNotebooks()
        let safeId = "nb-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6).lowercased())"
        let meta = SFNotebookMeta(id: safeId, title: title.isEmpty ? "新建笔记" : title, subject: subject, cover: cover, pageCount: 1, updatedAt: Date(), paperTheme: theme, paperStyle: style)
        list.insert(meta, at: 0)
        saveNotebooks(list)
        return meta
    }

    public func deleteNotebook(id: String) {
        guard WALNotebookStore.isSafeIdentifier(id) else { return }
        var list = loadNotebooks()
        list.removeAll { $0.id == id }
        if list.isEmpty {
            list.append(SFNotebookMeta(id: "default-ipad-notebook", title: "数学讲义"))
        }
        saveNotebooks(list)
        let wal = rootURL.appendingPathComponent("\(id).sfwal")
        try? FileManager.default.removeItem(at: wal)
    }

    public func loadProblems() -> [SFProblemMeta] {
        guard let data = try? Data(contentsOf: problemsURL),
              let list = try? JSONDecoder().decode([SFProblemMeta].self, from: data) else {
            return []
        }
        return list
    }

    public func saveProblems(_ list: [SFProblemMeta]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: problemsURL, options: [.atomic])
    }
}
