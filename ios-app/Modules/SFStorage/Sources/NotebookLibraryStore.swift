import Foundation
import SFModel

// All stores share the same read/modify/write boundary, including nested catalog calls.
final class SFStorageTransactions: @unchecked Sendable {
    static let shared = SFStorageTransactions()
    let lock = NSRecursiveLock()
    var trashGeneration: UInt64 = 0
    var mediaGeneration: UInt64 = 0
    var unreadableProblems = Set<URL>()
}

public enum SFNotebookCatalogError: LocalizedError, Equatable {
    case catalogReadOnlyDueToCorruption
    case persistenceFailed

    public var errorDescription: String? {
        switch self {
        case .catalogReadOnlyDueToCorruption:
            return "书架目录处于损坏保护只读模式，无法新建笔记。"
        case .persistenceFailed:
            return "无法保存书架目录，请检查设备剩余存储空间。"
        }
    }
}

/// Persistent multi-notebook library catalog backed by JSON inside Documents/SampiFolioNotebooks.
public final class NotebookLibraryStore {
    private let transactions = SFStorageTransactions.shared
    public let rootURL: URL
    public let coversRootURL: URL
    public let problemImagesRootURL: URL
    private let catalogURL: URL
    private let problemsURL: URL
    private var backupURL: URL?
    private var readOnly = false
    public var lastCatalogCorruptedBackupURL: URL? {
        transactions.lock.withLock { backupURL }
    }
    public var isCatalogReadOnlyDueToCorruption: Bool {
        transactions.lock.withLock { readOnly }
    }

    public init(rootURL: URL? = nil, problemImagesURL: URL? = nil) {
        if let r = rootURL {
            self.rootURL = r
        } else {
            let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootURL = base.appendingPathComponent("SampiFolioNotebooks", isDirectory: true)
        }
        self.coversRootURL = self.rootURL.appendingPathComponent("covers", isDirectory: true)
        if let customImages = problemImagesURL {
            self.problemImagesRootURL = customImages
        } else if let r = rootURL {
            self.problemImagesRootURL = r.appendingPathComponent("SampiFolioProblems/images", isDirectory: true)
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.problemImagesRootURL = appSupport.appendingPathComponent("SampiFolioProblems/images", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: self.coversRootURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: self.problemImagesRootURL, withIntermediateDirectories: true)
        self.catalogURL = self.rootURL.appendingPathComponent("catalog.json")
        self.problemsURL = self.rootURL.appendingPathComponent("problems.json")
    }

    public func loadNotebooks() -> [SFNotebookMeta] {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        let data: Data
        do {
            data = try Data(contentsOf: catalogURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            readOnly = false
            backupURL = nil
            let initial = [SFNotebookMeta(id: "default-ipad-notebook", title: "数学讲义", subject: "高等数学", cover: .navy)]
            saveNotebooks(initial)
            return initial
        } catch {
            preserveCorruptCatalogBackup()
            readOnly = true
            NSLog("NotebookLibraryStore: failed to read catalog.json: %@", error.localizedDescription)
            return [SFNotebookMeta(id: "default-ipad-notebook", title: "数学讲义", subject: "高等数学", cover: .navy)]
        }

        do {
            let list = try Self.decodeCatalog(data)
            readOnly = false
            backupURL = nil
            return list
        } catch {
            let backupURL = preserveCorruptCatalogBackup()
            readOnly = true
            NSLog("NotebookLibraryStore: failed to decode catalog.json (backed up to %@): %@", backupURL?.lastPathComponent ?? "none", error.localizedDescription)
            return [SFNotebookMeta(id: "default-ipad-notebook", title: "数学讲义", subject: "高等数学", cover: .navy)]
        }
    }

    private static func validCatalog(_ list: [SFNotebookMeta]) -> Bool {
        list.allSatisfy { WALNotebookStore.isSafeIdentifier($0.id) } && Set(list.map(\.id)).count == list.count
    }

    private static func decodeCatalog(_ data: Data) throws -> [SFNotebookMeta] {
        let list = try JSONDecoder().decode([SFNotebookMeta].self, from: data)
        guard validCatalog(list) else { throw SFNotebookCatalogError.catalogReadOnlyDueToCorruption }
        return list
    }

    @discardableResult
    private func preserveCorruptCatalogBackup() -> URL? {
        guard FileManager.default.fileExists(atPath: catalogURL.path) else { return nil }
        if let existing = lastCatalogCorruptedBackupURL, FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }
        let timestamp = Int(Date().timeIntervalSince1970)
        let backupURL = rootURL.appendingPathComponent("catalog.json.corrupt-\(timestamp)-\(UUID().uuidString)")
        if !FileManager.default.fileExists(atPath: backupURL.path) {
            do {
                try FileManager.default.copyItem(at: catalogURL, to: backupURL)
            } catch {
                NSLog("NotebookLibraryStore: failed to back up corrupt catalog.json: %@", error.localizedDescription)
                return nil
            }
        }
        self.backupURL = backupURL
        return backupURL
    }

    @discardableResult
    public func saveNotebooks(_ list: [SFNotebookMeta]) -> Bool {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        if isCatalogReadOnlyDueToCorruption {
            NSLog(
                "NotebookLibraryStore: refusing to overwrite corrupt catalog.json (backup: %@)",
                lastCatalogCorruptedBackupURL?.lastPathComponent ?? "none"
            )
            return false
        }
        // A different instance may have loaded the damaged catalog, or it may
        // have changed since our last read. Only explicit reset can replace it.
        do {
            _ = try Self.decodeCatalog(Data(contentsOf: catalogURL, options: .mappedIfSafe))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // First save.
        } catch {
            readOnly = true
            preserveCorruptCatalogBackup()
            return false
        }
        return writeCatalogLocked(list)
    }

    private func writeCatalogLocked(_ list: [SFNotebookMeta]) -> Bool {
        guard Self.validCatalog(list) else { return false }
        do {
            let data = try JSONEncoder().encode(list)
            try data.write(to: catalogURL, options: [.atomic])
            return true
        } catch {
            NSLog("NotebookLibraryStore: failed to save catalog.json: %@", error.localizedDescription)
            return false
        }
    }

    /// Explicitly clears corruption read-only protection and replaces `catalog.json`.
    @discardableResult
    public func resetCorruptedCatalog(with list: [SFNotebookMeta]) -> Bool {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        guard writeCatalogLocked(list) else { return false }
        readOnly = false
        backupURL = nil
        return true
    }

    /// Creates and persists a new notebook entry, failing explicitly if catalog persistence does not succeed (`P1-01`).
    public func createNotebookChecked(
        title: String,
        subject: String = "数学",
        cover: SFBookCover = .navy,
        style: SFPaperStyle = .grid,
        theme: SFPaperTheme = .warmIvory,
        customCoverImageName: String? = nil,
        isFavorite: Bool = false
    ) -> Result<SFNotebookMeta, Error> {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        if isCatalogReadOnlyDueToCorruption {
            return .failure(SFNotebookCatalogError.catalogReadOnlyDueToCorruption)
        }
        var list = loadNotebooks()
        if isCatalogReadOnlyDueToCorruption {
            return .failure(SFNotebookCatalogError.catalogReadOnlyDueToCorruption)
        }
        let safeId = "nb-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6).lowercased())"
        let meta = SFNotebookMeta(
            id: safeId,
            title: title.isEmpty ? "新建笔记" : title,
            subject: subject,
            cover: cover,
            pageCount: 1,
            updatedAt: Date(),
            paperTheme: theme,
            paperStyle: style,
            customCoverImageName: customCoverImageName,
            isFavorite: isFavorite
        )
        list.insert(meta, at: 0)
        guard saveNotebooks(list) else {
            NSLog("NotebookLibraryStore: notebook metadata was not persisted")
            return .failure(SFNotebookCatalogError.persistenceFailed)
        }
        return .success(meta)
    }

    @discardableResult
    public func createNotebook(
        title: String,
        subject: String = "数学",
        cover: SFBookCover = .navy,
        style: SFPaperStyle = .grid,
        theme: SFPaperTheme = .warmIvory,
        customCoverImageName: String? = nil,
        isFavorite: Bool = false
    ) -> SFNotebookMeta {
        if case .success(let meta) = createNotebookChecked(
            title: title,
            subject: subject,
            cover: cover,
            style: style,
            theme: theme,
            customCoverImageName: customCoverImageName,
            isFavorite: isFavorite
        ) {
            return meta
        }
        let safeId = "nb-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6).lowercased())"
        return SFNotebookMeta(
            id: safeId,
            title: title.isEmpty ? "新建笔记" : title,
            subject: subject,
            cover: cover,
            pageCount: 1,
            updatedAt: Date(),
            paperTheme: theme,
            paperStyle: style,
            customCoverImageName: customCoverImageName,
            isFavorite: isFavorite
        )
    }

    @discardableResult
    public func updateNotebook(_ meta: SFNotebookMeta) -> Bool {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        guard WALNotebookStore.isSafeIdentifier(meta.id) else { return false }
        var list = loadNotebooks()
        guard let idx = list.firstIndex(where: { $0.id == meta.id }) else { return false }
        list[idx] = meta
        return saveNotebooks(list)
    }

    @discardableResult
    public func saveCoverImageData(_ jpegData: Data, for notebookId: String) -> String? {
        guard !jpegData.isEmpty, WALNotebookStore.isSafeIdentifier(notebookId) else { return nil }
        let fileName = "cover-\(notebookId).jpg"
        guard let url = coverImageURL(fileName: fileName) else { return nil }
        do {
            try FileManager.default.createDirectory(at: coversRootURL, withIntermediateDirectories: true)
            try jpegData.write(to: url, options: [.atomic])
            return fileName
        } catch {
            NSLog("NotebookLibraryStore: failed to save cover image %@: %@", fileName, error.localizedDescription)
            return nil
        }
    }

    public func coverImageURL(fileName: String?) -> URL? {
        guard let fileName, Self.isSafeImageFileName(fileName) else { return nil }
        let root = coversRootURL.standardizedFileURL
        let candidate = root.appendingPathComponent(fileName).standardizedFileURL
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard candidate.path.hasPrefix(rootPrefix) else { return nil }
        return candidate
    }

    public func deleteCoverImage(fileName: String?) {
        guard let url = coverImageURL(fileName: fileName) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Atomically removes `id` from `catalog.json` WITHOUT touching `.sfwal`, covers, problems, or prefs (V30 soft delete).
    @discardableResult
    public func hideNotebookFromCatalog(id: String) -> SFNotebookMeta? {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        guard WALNotebookStore.isSafeIdentifier(id), !isCatalogReadOnlyDueToCorruption else { return nil }
        var list = loadNotebooks()
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = list.remove(at: idx)
        guard saveNotebooks(list) else { return nil }
        return removed
    }

    /// Inserts a restored notebook metadata entry without overwriting any existing notebook ID.
    @discardableResult
    public func insertRestoredNotebook(_ meta: SFNotebookMeta) -> Bool {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        guard WALNotebookStore.isSafeIdentifier(meta.id), !isCatalogReadOnlyDueToCorruption else { return false }
        var list = loadNotebooks()
        guard !list.contains(where: { $0.id == meta.id }) else { return false }
        list.insert(meta, at: 0)
        return saveNotebooks(list)
    }

    /// Internal / permanent physical cleanup skipping any cover or blob filename still referenced elsewhere.
    /// Returns `true` only when every target file is confirmed deleted or already absent (`P1-06`).
    @discardableResult
    public func permanentlyPurgeNotebookFiles(
        id: String,
        preservingSharedBlobs: Set<String> = [],
        customCoverFileName: String? = nil
    ) -> Bool {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        guard WALNotebookStore.isSafeIdentifier(id) else { return false }
        let list = loadNotebooks()
        guard !isCatalogReadOnlyDueToCorruption, !list.contains(where: { $0.id == id }) else { return false }
        let fm = FileManager.default
        var allRemoved = true

        func removeEnsuringAbsent(_ url: URL) {
            var directory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &directory) else { return }
            guard !directory.boolValue else { allRemoved = false; return }
            do {
                try fm.removeItem(at: url)
            } catch let err as CocoaError where err.code == .fileNoSuchFile {
                return
            } catch {
                NSLog("NotebookLibraryStore: failed to remove %@: %@", url.lastPathComponent, error.localizedDescription)
                allRemoved = false
                return
            }
            if fm.fileExists(atPath: url.path) {
                allRemoved = false
            }
        }

        let preservingSharedBlobs = preservingSharedBlobs.union(list.compactMap(\.customCoverImageName))
        let defaultCover = "cover-\(id).jpg"
        if !preservingSharedBlobs.contains(defaultCover), let coverURL = coverImageURL(fileName: defaultCover) {
            removeEnsuringAbsent(coverURL)
        }
        if let customCoverFileName, customCoverFileName != defaultCover,
           !preservingSharedBlobs.contains(customCoverFileName),
           let customURL = coverImageURL(fileName: customCoverFileName) {
            removeEnsuringAbsent(customURL)
        }
        let wal = rootURL.appendingPathComponent("\(id).sfwal")
        for suffix in ["", ".precompact-backup", ".compact-tmp", ".corrupt-backup"] {
            removeEnsuringAbsent(URL(fileURLWithPath: wal.path + suffix))
        }
        let corruptPrefix = "\(id).sfwal.corrupt-backup"
        if let files = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent.hasPrefix(corruptPrefix + ".") {
                let suffix = file.lastPathComponent.dropFirst(corruptPrefix.count + 1)
                let parts = suffix.split(separator: "-", omittingEmptySubsequences: false)
                if parts.count == 2 && parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) {
                    removeEnsuringAbsent(file)
                }
            }
        } else {
            allRemoved = false
        }
        if let file = problemURL(notebookId: id) {
            removeEnsuringAbsent(file)
        }
        if allRemoved {
            let defaults = UserDefaults.standard
            defaults.removeObject(forKey: "sf.paper.density.\(id)")
            defaults.removeObject(forKey: "sf.paper.hideGridInPdf.\(id)")
            defaults.removeObject(forKey: "sf.webdav.lastBlobHash.\(id)")
            let scopedHashPrefix = "sf.webdav.lastBlobHash.\(id)."
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(scopedHashPrefix) {
                defaults.removeObject(forKey: key)
            }
        }
        return allRemoved
    }

    @available(*, deprecated, message: "请统一通过 TrashStore 软删除，避免绕过回收站直接物理删除")
    @discardableResult
    public func deleteNotebook(id: String) -> Bool {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        guard WALNotebookStore.isSafeIdentifier(id), !isCatalogReadOnlyDueToCorruption else { return false }
        var list = loadNotebooks()
        guard !isCatalogReadOnlyDueToCorruption else { return false }
        let removed = list.filter { $0.id == id }
        list.removeAll { $0.id == id }
        guard saveNotebooks(list) else { return false }
        guard let item = removed.first else { return false }
        return permanentlyPurgeNotebookFiles(id: id, customCoverFileName: item.customCoverImageName)
    }

    public func problemFileURL(notebookId: String) -> URL? {
        problemURL(notebookId: notebookId)
    }

    private func problemURL(notebookId: String) -> URL? {
        guard WALNotebookStore.isSafeIdentifier(notebookId) else { return nil }
        if notebookId == "default-ipad-notebook" { return problemsURL }
        return rootURL.appendingPathComponent("problems-\(notebookId).json")
    }

    public func loadProblems(notebookId: String = "default-ipad-notebook") -> [SFProblemMeta] {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        guard let url = problemURL(notebookId: notebookId) else { return [] }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            transactions.unreadableProblems.remove(url)
            return []
        } catch {
            transactions.unreadableProblems.insert(url)
            NSLog("NotebookLibraryStore: failed to read problems for %@: %@", notebookId, error.localizedDescription)
            return []
        }

        let decoded: [SFProblemMeta]
        do {
            decoded = try JSONDecoder().decode([SFProblemMeta].self, from: data)
        } catch {
            // Never overwrite existing file if decoding or migration fails.
            transactions.unreadableProblems.insert(url)
            NSLog("NotebookLibraryStore: failed to decode problems for %@ (preserving original file): %@", notebookId, error.localizedDescription)
            return []
        }

        transactions.unreadableProblems.remove(url)
        let needsMigration = decoded.contains { $0.schemaVersion < 2 }
        var normalized = decoded.map { item -> SFProblemMeta in
            var copy = item
            if copy.notebookId.isEmpty || (copy.schemaVersion < 2 && notebookId != "default-ipad-notebook") {
                copy.notebookId = notebookId
            }
            if copy.topic.isEmpty {
                copy.topic = copy.knowledgeTag
            }
            if copy.tags.isEmpty && !copy.knowledgeTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                copy.tags = [copy.knowledgeTag]
            }
            copy.difficulty = max(1, min(5, copy.difficulty))
            if !SFProblemMeta.validSourceStatuses.contains(copy.sourceStatus) {
                copy.sourceStatus = "linked"
            }
            copy.schemaVersion = max(2, copy.schemaVersion)
            return copy
        }

        if needsMigration {
            let backupURL = URL(fileURLWithPath: url.path + ".v1.bak")
            if !FileManager.default.fileExists(atPath: backupURL.path) {
                do {
                    try data.write(to: backupURL, options: [.atomic])
                } catch {
                    NSLog("NotebookLibraryStore: failed to create .v1.bak for %@ (skipping migration write): %@", notebookId, error.localizedDescription)
                    return normalized
                }
            }
            // Persist migrated v2 records idempotently only after backup exists.
            _ = saveProblems(normalized, notebookId: notebookId)
        }

        // Ensure notebookId is consistently populated for cross-notebook queries.
        for idx in normalized.indices where normalized[idx].notebookId.isEmpty {
            normalized[idx].notebookId = notebookId
        }
        return normalized
    }

    private struct MinimalTrashIndexProbe: Decodable {
        struct Entry: Decodable {
            let kind: SFTrashItemKind
            let lifecycle: SFTrashLifecycle
            let notebookID: String
        }
        let items: [Entry]
    }

    private func inactiveTrashNotebookIDsLocked(activeIDs: Set<String>) -> Set<String> {
        let trashIndexURL = rootURL.appendingPathComponent("trash/index.json")
        guard let data = try? Data(contentsOf: trashIndexURL),
              let decoded = try? JSONDecoder().decode(MinimalTrashIndexProbe.self, from: data) else {
            return []
        }
        var excluded: Set<String> = []
        for entry in decoded.items where entry.kind == .notebook && !activeIDs.contains(entry.notebookID) {
            if entry.lifecycle == .trashed || entry.lifecycle == .purged {
                excluded.insert(entry.notebookID)
            }
        }
        return excluded
    }

    /// Loads problems strictly from active catalog notebooks (plus non-trashed default notebook) so soft-deleted
    /// notebooks in Trash never leak back into cross-notebook problem queries (`P1-07`).
    public func loadAllProblems() -> [SFProblemMeta] {
        let orderedNotebookIds: [String] = {
            transactions.lock.lock()
            defer { transactions.lock.unlock() }
            var ids: [String] = []
            var seen: Set<String> = []
            let active = loadNotebooks()
            let activeSet = Set(active.map(\.id))
            let inactiveTrash = inactiveTrashNotebookIDsLocked(activeIDs: activeSet)

            func appendNotebookId(_ id: String) {
                guard WALNotebookStore.isSafeIdentifier(id),
                      !seen.contains(id),
                      !inactiveTrash.contains(id) else { return }
                seen.insert(id)
                ids.append(id)
            }

            for nb in active {
                appendNotebookId(nb.id)
            }
            appendNotebookId("default-ipad-notebook")
            return ids
        }()

        var all: [SFProblemMeta] = []
        for nbId in orderedNotebookIds {
            let items = loadProblems(notebookId: nbId).map { item -> SFProblemMeta in
                var copy = item
                if copy.notebookId.isEmpty {
                    copy.notebookId = nbId
                }
                return copy
            }
            all.append(contentsOf: items)
        }
        return all.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Explicit recovery scan for orphaned `problems-*.json` files on disk, excluding active catalog books
    /// and any trashed/purged notebooks recorded in Trash (`P1-07`).
    public func recoverOrphanedProblems(excludingNotebookIDs: Set<String> = []) -> [SFProblemMeta] {
        let orphanIds: [String] = {
            transactions.lock.lock()
            defer { transactions.lock.unlock() }
            let activeSet = Set(loadNotebooks().map(\.id)).union(["default-ipad-notebook"])
            let excluded = activeSet
                .union(inactiveTrashNotebookIDsLocked(activeIDs: activeSet))
                .union(excludingNotebookIDs)
            guard let files = try? FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) else {
                return []
            }
            var ids: [String] = []
            for file in files {
                let name = file.lastPathComponent
                if name.hasPrefix("problems-"), name.hasSuffix(".json") {
                    let start = name.index(name.startIndex, offsetBy: "problems-".count)
                    let end = name.index(name.endIndex, offsetBy: -".json".count)
                    let nbId = String(name[start..<end])
                    if WALNotebookStore.isSafeIdentifier(nbId), !excluded.contains(nbId) {
                        ids.append(nbId)
                    }
                }
            }
            return ids.sorted()
        }()

        var recovered: [SFProblemMeta] = []
        for nbId in orphanIds {
            recovered.append(contentsOf: loadProblems(notebookId: nbId))
        }
        return recovered.sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    public func saveProblems(_ list: [SFProblemMeta], notebookId: String = "default-ipad-notebook") -> Bool {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        guard let url = problemURL(notebookId: notebookId) else { return false }
        guard !transactions.unreadableProblems.contains(url) else { return false }
        // A newly constructed store may not have loaded this file yet.
        do {
            let existing = try Data(contentsOf: url, options: .mappedIfSafe)
            _ = try JSONDecoder().decode([SFProblemMeta].self, from: existing)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // First save.
        } catch {
            transactions.unreadableProblems.insert(url)
            return false
        }
        let normalized = list.map { item -> SFProblemMeta in
            var copy = item
            if copy.notebookId.isEmpty {
                copy.notebookId = notebookId
            }
            copy.difficulty = max(1, min(5, copy.difficulty))
            copy.pageIndex = max(0, copy.pageIndex)
            if !SFProblemMeta.validSourceStatuses.contains(copy.sourceStatus) {
                copy.sourceStatus = "linked"
            }
            copy.schemaVersion = max(2, copy.schemaVersion)
            return copy
        }
        do {
            let data = try JSONEncoder().encode(normalized)
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            NSLog("NotebookLibraryStore: failed to save problems for %@: %@", notebookId, error.localizedDescription)
            return false
        }
    }

    private static func isSafeImageFileName(_ fileName: String) -> Bool {
        guard !fileName.isEmpty, fileName.utf8.count <= 140 else { return false }
        guard !fileName.contains("/"), !fileName.contains("\\"), !fileName.contains("..") else { return false }
        let allowedExtensions: Set<String> = ["png", "jpg", "jpeg"]
        let ns = fileName as NSString
        let ext = ns.pathExtension.lowercased()
        let base = ext.isEmpty ? fileName : ns.deletingPathExtension
        if !ext.isEmpty && !allowedExtensions.contains(ext) {
            return false
        }
        return WALNotebookStore.isSafeIdentifier(base)
    }

    private func validatedProblemImageURL(fileName: String) -> URL? {
        guard Self.isSafeImageFileName(fileName) else { return nil }
        let root = problemImagesRootURL.standardizedFileURL
        let candidate = root.appendingPathComponent(fileName).standardizedFileURL
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard candidate.path.hasPrefix(rootPrefix) else { return nil }
        return candidate
    }

    /// Saves a problem image under `Application Support/SampiFolioProblems/images/` and returns its safe fileName.
    @discardableResult
    public func saveProblemImage(_ data: Data, id: String) -> String? {
        guard !data.isEmpty, WALNotebookStore.isSafeIdentifier(id) else { return nil }
        let ext: String
        if data.starts(with: [0xFF, 0xD8, 0xFF]) {
            ext = "jpg"
        } else {
            ext = "png"
        }
        let fileName = "\(id).\(ext)"
        guard let url = validatedProblemImageURL(fileName: fileName) else { return nil }
        do {
            try FileManager.default.createDirectory(at: problemImagesRootURL, withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic])
            return fileName
        } catch {
            NSLog("NotebookLibraryStore: failed to save problem image %@: %@", fileName, error.localizedDescription)
            return nil
        }
    }

    /// Returns a validated local file URL for a saved problem image (Sendable-safe for async loading).
    public func problemImageURL(fileName: String) -> URL? {
        validatedProblemImageURL(fileName: fileName)
    }

    /// Loads a previously saved problem image by safe fileName.
    public func loadProblemImage(fileName: String) -> Data? {
        guard let url = validatedProblemImageURL(fileName: fileName) else { return nil }
        return try? Data(contentsOf: url)
    }
}
