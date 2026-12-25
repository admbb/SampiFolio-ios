import Foundation
import CryptoKit
import SFModel

public extension Notification.Name {
    static let sfTrashDidChange = Notification.Name("sf.trash.didChange")
}

public enum SFTrashItemKind: String, Codable, Equatable {
    case notebook
    case page
}

public enum SFTrashLifecycle: String, Codable, Equatable {
    case trashed
    case restored
    case purged
}

public enum SFTrashSyncState: String, Codable, Equatable {
    case localOnly
    case pendingSync
    case synced
    case pendingPurge
    case restorePendingConfirm
}

public enum SFTrashFilter: Int, Equatable {
    case all = 0
    case notebooks = 1
    case pages = 2
}

public enum SFTrashError: LocalizedError, Equatable {
    case notFound
    case alreadyExpired
    case catalogUnavailable
    case snapshotWriteFailed(String)
    case snapshotCorrupted
    case engineCommitFailed
    case clockAnomalyPaused
    case conflictPurgedRemotely(deleteID: String)
    case duplicateIDBlocked
    case invalidIdentifier

    public var errorDescription: String? {
        switch self {
        case .notFound: return "未找到对应的回收站项目。"
        case .alreadyExpired: return "该项目已超过 30 天保留期，无法常规恢复。"
        case .catalogUnavailable: return "书架索引暂不可写，已中止操作以保护原文件。"
        case .snapshotWriteFailed(let msg): return "写入恢复快照失败：\(msg)"
        case .snapshotCorrupted: return "恢复快照校验失败，已保留原状态。"
        case .engineCommitFailed: return "引擎未确认提交，已保留恢复快照。"
        case .clockAnomalyPaused: return "检测到系统时间异常回退，已暂停不可逆到期清理，请先校准时间。"
        case .conflictPurgedRemotely: return "远端已彻底清除该删除代次，仅允许另存为新 ID。"
        case .duplicateIDBlocked: return "检测到同 ID 现存笔记本，已阻止覆盖。"
        case .invalidIdentifier: return "标识符无效。"
        }
    }
}

public enum SFPageRestoreOutcome: Equatable {
    case restoredInParent(notebookID: String, pageIndex: Int)
    case needsParentRestore(parentDeleteID: String, parentNotebookID: String)
    case restoredToNewNotebook(meta: SFNotebookMeta)
}

/// Account-level shelf lifecycle event exchanged via `sync-v1/account/...` (V30 §3–§4).
public struct SFShelfLifecycleEvent: Codable, Equatable {
    public enum Action: String, Codable, Equatable {
        case softDelete
        case restore
        case purge
    }

    public let eventID: String
    public let deleteID: String
    public let action: Action
    public let kind: SFTrashItemKind
    public let notebookID: String
    public let pageID: String?
    public let deviceID: String
    public let lamportClock: UInt64
    public let occurredAtUTC: TimeInterval
    public let expiresAtUTC: TimeInterval?
    public let observedDeleteIDs: [String]
    public let title: String

    public init(
        eventID: String = UUID().uuidString,
        deleteID: String,
        action: Action,
        kind: SFTrashItemKind,
        notebookID: String,
        pageID: String? = nil,
        deviceID: String,
        lamportClock: UInt64,
        occurredAtUTC: TimeInterval,
        expiresAtUTC: TimeInterval? = nil,
        observedDeleteIDs: [String] = [],
        title: String = ""
    ) {
        self.eventID = eventID
        self.deleteID = deleteID
        self.action = action
        self.kind = kind
        self.notebookID = notebookID
        self.pageID = pageID
        self.deviceID = deviceID
        self.lamportClock = lamportClock
        self.occurredAtUTC = occurredAtUTC
        self.expiresAtUTC = expiresAtUTC
        self.observedDeleteIDs = observedDeleteIDs
        self.title = title
    }
}

public struct SFTrashItem: Codable, Equatable, Identifiable {
    public static let retentionSeconds: TimeInterval = 30.0 * 24.0 * 3600.0
    public var id: String { deleteID }

    public let deleteID: String
    public let kind: SFTrashItemKind
    public var lifecycle: SFTrashLifecycle
    public let accountScope: String
    public fileprivate(set) var notebookID: String
    public let pageID: String?
    public var title: String
    public var subject: String
    public var originalFolder: String?
    public var prevPageID: String?
    public var nextPageID: String?
    public var originalPageIndex: Int
    public let deletedAtUTC: TimeInterval
    public let expiresAtUTC: TimeInterval
    public var snapshotFileName: String?
    public var snapshotSHA256: String?
    public var thumbnailFileName: String?
    public var referencedBlobHashes: [String]
    public var syncState: SFTrashSyncState
    public var purgeHoldReason: String?
    public var observedDeleteIDs: [String]
    public var notebookMeta: SFNotebookMeta?
    public var savedPaperDensity: Float?
    public var savedHideGridInPdf: Bool?
    public var updatedAtUTC: TimeInterval

    public init(
        deleteID: String = UUID().uuidString,
        kind: SFTrashItemKind,
        lifecycle: SFTrashLifecycle = .trashed,
        accountScope: String = "local",
        notebookID: String,
        pageID: String? = nil,
        title: String,
        subject: String = "",
        originalFolder: String? = nil,
        prevPageID: String? = nil,
        nextPageID: String? = nil,
        originalPageIndex: Int = 0,
        deletedAtUTC: TimeInterval,
        expiresAtUTC: TimeInterval? = nil,
        snapshotFileName: String? = nil,
        snapshotSHA256: String? = nil,
        thumbnailFileName: String? = nil,
        referencedBlobHashes: [String] = [],
        syncState: SFTrashSyncState = .localOnly,
        purgeHoldReason: String? = nil,
        observedDeleteIDs: [String] = [],
        notebookMeta: SFNotebookMeta? = nil,
        savedPaperDensity: Float? = nil,
        savedHideGridInPdf: Bool? = nil,
        updatedAtUTC: TimeInterval? = nil
    ) {
        self.deleteID = deleteID
        self.kind = kind
        self.lifecycle = lifecycle
        self.accountScope = accountScope
        self.notebookID = notebookID
        self.pageID = pageID
        self.title = title
        self.subject = subject
        self.originalFolder = originalFolder
        self.prevPageID = prevPageID
        self.nextPageID = nextPageID
        self.originalPageIndex = max(0, originalPageIndex)
        self.deletedAtUTC = deletedAtUTC
        self.expiresAtUTC = expiresAtUTC ?? (deletedAtUTC + Self.retentionSeconds)
        self.snapshotFileName = snapshotFileName
        self.snapshotSHA256 = snapshotSHA256
        self.thumbnailFileName = thumbnailFileName
        self.referencedBlobHashes = referencedBlobHashes
        self.syncState = syncState
        self.purgeHoldReason = purgeHoldReason
        self.observedDeleteIDs = observedDeleteIDs
        self.notebookMeta = notebookMeta
        self.savedPaperDensity = savedPaperDensity
        self.savedHideGridInPdf = savedHideGridInPdf
        self.updatedAtUTC = updatedAtUTC ?? deletedAtUTC
    }

    /// Remaining retention days rounded UP from exact UTC delta (never affected by timezone or retries).
    public func remainingDays(now: Date) -> Int {
        let secs = expiresAtUTC - now.timeIntervalSince1970
        guard secs > 0 else { return 0 }
        return Int(ceil(secs / 86_400.0))
    }

    public func isExpiringWithin24Hours(now: Date) -> Bool {
        let secs = expiresAtUTC - now.timeIntervalSince1970
        return secs > 0 && secs <= 86_400.0
    }

    public func isExpired(now: Date) -> Bool {
        now.timeIntervalSince1970 >= expiresAtUTC
    }
}

private struct SFTrashIndexFile: Codable {
    var schemaVersion: Int = 1
    var highWaterUTC: TimeInterval = 0
    var items: [SFTrashItem] = []
    var pendingLifecycleEvents: [SFShelfLifecycleEvent] = []
    var purgedDeleteIDs: Set<String> = []
    var appliedEvents: Set<String>?
}

private struct SFTrashIntent: Codable {
    enum Phase: String, Codable {
        case softDeletingNotebook
        case softDeletingPage
    }
    let deleteID: String
    let phase: Phase
    let notebookID: String
    let pageID: String?
    let snapshotFileName: String?
    let createdAtUTC: TimeInterval
    var item: SFTrashItem?
    var deviceID: String?
}

/// Crash-safe, 30-day UTC Trash store with intent recovery, shared-blob refcounting,
/// and deterministic conflict resolution against remote WebDAV lifecycle events (V30 §2–§3).
public final class TrashStore {
    public let rootURL: URL
    private let trashDir: URL
    private let snapshotsDir: URL
    private let thumbsDir: URL
    private let indexURL: URL
    private let intentURL: URL
    private let defaults: UserDefaults
    private let transactions = SFStorageTransactions.shared
    private var generation: UInt64?

    private func transaction<T>(_ body: () -> T) -> T {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        if generation != transactions.trashGeneration {
            loadIndexLocked()
            generation = transactions.trashGeneration
        }
        return body()
    }
    public var nowProvider: () -> Date

    private var index = SFTrashIndexFile()
    public private(set) var isIndexReadOnlyDueToCorruption = false
    public private(set) var clockAnomalyDetected = false

    public init(
        rootURL: URL? = nil,
        defaults: UserDefaults = .standard,
        nowProvider: @escaping () -> Date = { Date() }
    ) {
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            self.rootURL = base.appendingPathComponent("SampiFolioNotebooks", isDirectory: true)
        }
        self.trashDir = self.rootURL.appendingPathComponent("trash", isDirectory: true)
        self.snapshotsDir = self.trashDir.appendingPathComponent("snapshots", isDirectory: true)
        self.thumbsDir = self.trashDir.appendingPathComponent("thumbnails", isDirectory: true)
        self.indexURL = self.trashDir.appendingPathComponent("index.json")
        self.intentURL = self.trashDir.appendingPathComponent("intent.json")
        self.defaults = defaults
        self.nowProvider = nowProvider
        try? FileManager.default.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: thumbsDir, withIntermediateDirectories: true)
        recoverPendingIntents()
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func loadIndexLocked() {
        let data: Data
        do {
            data = try Data(contentsOf: indexURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            isIndexReadOnlyDueToCorruption = false
            index = SFTrashIndexFile()
            return
        } catch {
            preserveCorruptIndexBackupLocked()
            isIndexReadOnlyDueToCorruption = true
            index = SFTrashIndexFile()
            NSLog("TrashStore: failed to read index.json: %@", error.localizedDescription)
            return
        }
        do {
            index = try JSONDecoder().decode(SFTrashIndexFile.self, from: data)
            isIndexReadOnlyDueToCorruption = false
            updateClockAnomalyLocked(now: nowProvider().timeIntervalSince1970)
        } catch {
            preserveCorruptIndexBackupLocked()
            isIndexReadOnlyDueToCorruption = true
            index = SFTrashIndexFile()
            NSLog("TrashStore: failed to decode index.json: %@", error.localizedDescription)
        }
    }

    private func preserveCorruptIndexBackupLocked() {
        let backupURL = trashDir.appendingPathComponent("index.json.corrupt-backup")
        if !FileManager.default.fileExists(atPath: backupURL.path) {
            try? FileManager.default.copyItem(at: indexURL, to: backupURL)
        }
    }

    @discardableResult
    private func saveIndexLocked() -> Bool {
        guard !isIndexReadOnlyDueToCorruption else {
            NSLog("TrashStore: refusing to overwrite corrupt index.json")
            return false
        }
        let now = nowProvider().timeIntervalSince1970
        updateClockAnomalyLocked(now: now)
        if !clockAnomalyDetected && now > index.highWaterUTC {
            index.highWaterUTC = now
        }
        do {
            try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(index)
            try data.write(to: indexURL, options: [.atomic])
            transactions.trashGeneration &+= 1
            generation = transactions.trashGeneration
            return true
        } catch {
            generation = nil // Discard speculative in-memory changes on next access.
            NSLog("TrashStore: failed to write index.json: %@", error.localizedDescription)
            return false
        }
    }

    private func updateClockAnomalyLocked(now: TimeInterval) {
        // Detect wall clock jumping backward more than 5 minutes behind recorded high-water UTC.
        if index.highWaterUTC > 0 && now + 300.0 < index.highWaterUTC {
            clockAnomalyDetected = true
        } else {
            clockAnomalyDetected = false
        }
    }

    private func postDidChange() {
        let post = { NotificationCenter.default.post(name: .sfTrashDidChange, object: self) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }

    private func writeIntentLocked(_ intent: SFTrashIntent) throws {
        guard !isIndexReadOnlyDueToCorruption, !FileManager.default.fileExists(atPath: intentURL.path) else {
            throw SFTrashError.catalogUnavailable
        }
        let data = try JSONEncoder().encode(intent)
        try data.write(to: intentURL, options: [.atomic])
    }

    private func clearIntentLocked() {
        try? FileManager.default.removeItem(at: intentURL)
    }

    /// Reconciles any incomplete soft-delete intent left behind by a crash or process kill (`T13`).
    public func recoverPendingIntents() {
        transaction {
            guard !isIndexReadOnlyDueToCorruption else { return }
            guard let data = try? Data(contentsOf: intentURL),
                  let intent = try? JSONDecoder().decode(SFTrashIntent.self, from: data) else {
                return
            }
            if !index.items.contains(where: { $0.deleteID == intent.deleteID }) {
                // An interrupted engine commit has an unknown outcome. Keep a local
                // recovery copy, without publishing an unconfirmed page deletion.
                var recovered = intent.item ?? SFTrashItem(
                    deleteID: intent.deleteID, kind: intent.phase == .softDeletingPage ? .page : .notebook,
                    notebookID: intent.notebookID, pageID: intent.pageID, title: "中断恢复",
                    deletedAtUTC: intent.createdAtUTC, snapshotFileName: intent.snapshotFileName,
                    observedDeleteIDs: [intent.deleteID])
                if recovered.kind == .notebook {
                    let library = NotebookLibraryStore(rootURL: rootURL)
                    let books = library.loadNotebooks()
                    guard !library.isCatalogReadOnlyDueToCorruption else { return }
                    if books.contains(where: { $0.id == intent.notebookID }) {
                        clearIntentLocked()
                        return
                    }
                    if recovered.syncState == .pendingSync {
                        index.pendingLifecycleEvents.append(SFShelfLifecycleEvent(
                            deleteID: intent.deleteID, action: .softDelete, kind: .notebook,
                            notebookID: intent.notebookID, deviceID: intent.deviceID ?? "local-device",
                            lamportClock: 1, occurredAtUTC: intent.createdAtUTC, expiresAtUTC: recovered.expiresAtUTC,
                            observedDeleteIDs: recovered.observedDeleteIDs, title: recovered.title))
                    }
                } else {
                    guard snapshotData(for: recovered) != nil else { return }
                    recovered.syncState = .localOnly
                    recovered.purgeHoldReason = "删除结果未确认，保留恢复副本"
                }
                index.items.append(recovered)
                guard saveIndexLocked() else { return }
            }
            clearIntentLocked()
        }
    }

    public func checkClockHealth() -> Bool {
        transaction {
            let now = nowProvider().timeIntervalSince1970
            updateClockAnomalyLocked(now: now)
            if !clockAnomalyDetected && now > index.highWaterUTC {
                index.highWaterUTC = now
                _ = saveIndexLocked()
            }
            return !clockAnomalyDetected
        }
    }

    // MARK: - Queries

    public func allRecords() -> [SFTrashItem] {
        transaction { index.items }
    }

    public func isNotebookTrashed(_ notebookID: String) -> Bool {
        transaction {
            index.items.contains {
                $0.kind == .notebook && $0.notebookID == notebookID && $0.lifecycle == .trashed
            }
        }
    }

    public func isNotebookPurged(_ notebookID: String) -> Bool {
        transaction {
            index.items.contains {
                $0.kind == .notebook && $0.notebookID == notebookID && $0.lifecycle == .purged
            }
        }
    }

    public func activeNotebookDeleteID(for notebookID: String) -> String? {
        transaction {
            index.items.first {
                $0.kind == .notebook && $0.notebookID == notebookID && $0.lifecycle == .trashed
            }?.deleteID
        }
    }

    public func pendingLifecycleEvents() -> [SFShelfLifecycleEvent] {
        transaction { index.pendingLifecycleEvents }
    }

    // Purge cleanup is retryable after a crash between remote acknowledgement and local removal.
    func finalizeAcknowledgedPurges(library: NotebookLibraryStore) {
        let ready = transaction {
            index.items.filter { item in
                item.syncState == .pendingPurge && item.lifecycle == .purged &&
                !index.pendingLifecycleEvents.contains { $0.deleteID == item.deleteID && $0.action == .purge }
            }
        }
        for item in ready {
            _ = permanentlyDelete(deleteID: item.deleteID, library: library, isRemotePurgeCommitted: true)
        }
    }

    @discardableResult
    public func markLifecycleEventsSynced(_ eventIDs: Set<String>) -> Bool {
        guard !eventIDs.isEmpty else { return true }
        let saved = transaction {
            index.pendingLifecycleEvents.removeAll { eventIDs.contains($0.eventID) }
            for i in index.items.indices where index.items[i].syncState == .pendingSync {
                if !index.pendingLifecycleEvents.contains(where: { $0.deleteID == index.items[i].deleteID }) {
                    index.items[i].syncState = .synced
                }
            }
            return saveIndexLocked()
        }
        if saved { postDidChange() }
        return saved
    }

    /// Returns active `.trashed` items sorted newest-deleted first.
    /// Pages belonging to a trashed parent notebook remain individually listed ONLY if trashed earlier with their own deadline (`T07`).
    public func activeTrashItems(filter: SFTrashFilter = .all, searchQuery: String = "") -> [SFTrashItem] {
        transaction {
            let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            return index.items
                .filter { item in
                    guard item.lifecycle == .trashed else { return false }
                    switch filter {
                    case .all: break
                    case .notebooks: if item.kind != .notebook { return false }
                    case .pages: if item.kind != .page { return false }
                    }
                    if !trimmed.isEmpty {
                        let hay = "\(item.title) \(item.subject) \(item.notebookID)"
                        if hay.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current) == nil { return false }
                    }
                    return true
                }
                .sorted { $0.deletedAtUTC > $1.deletedAtUTC }
        }
    }

    public func activeCount() -> Int {
        transaction { index.items.filter { $0.lifecycle == .trashed }.count }
    }

    public func snapshotData(for item: SFTrashItem) -> Data? {
        guard let name = item.snapshotFileName, !name.contains("/"), !name.contains("..") else { return nil }
        let url = snapshotsDir.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let expected = item.snapshotSHA256, !expected.isEmpty, Self.sha256Hex(data) != expected {
            return nil
        }
        return data
    }

    /// Returns a validated local file URL for a trash thumbnail (Sendable-safe for async loading).
    public func thumbnailURL(for item: SFTrashItem) -> URL? {
        guard let name = item.thumbnailFileName, !name.contains("/"), !name.contains("..") else { return nil }
        return thumbsDir.appendingPathComponent(name)
    }

    public func thumbnailData(for item: SFTrashItem) -> Data? {
        guard let url = thumbnailURL(for: item) else { return nil }
        return try? Data(contentsOf: url)
    }

    // MARK: - Soft Delete Notebook

    @discardableResult
    public func softDeleteNotebook(
        meta: SFNotebookMeta,
        library: NotebookLibraryStore,
        accountScope: String = "local",
        isSynced: Bool = false,
        deviceID: String = "local-device",
        referencedBlobHashes: [String] = []
    ) -> Result<SFTrashItem, Error> {
        guard WALNotebookStore.isSafeIdentifier(meta.id) else {
            return .failure(SFTrashError.invalidIdentifier)
        }
        let result: Result<SFTrashItem, Error> = transaction {
            // Deduplicate repeated clicks for the same already-trashed notebook (`T01`).
            if let existing = index.items.first(where: {
                $0.kind == .notebook && $0.notebookID == meta.id && $0.lifecycle == .trashed
            }) {
                return .success(existing)
            }
            if library.isCatalogReadOnlyDueToCorruption {
                return .failure(SFTrashError.catalogUnavailable)
            }
            let now = nowProvider().timeIntervalSince1970
            let deleteID = UUID().uuidString
            let priorDeletes = index.items
                .filter { $0.kind == .notebook && $0.notebookID == meta.id }
                .map(\.deleteID)


            let savedDensity = defaults.object(forKey: "sf.paper.density.\(meta.id)") as? Float
            let savedHideGrid = defaults.object(forKey: "sf.paper.hideGridInPdf.\(meta.id)") as? Bool
            var blobs = referencedBlobHashes
            if let cover = meta.customCoverImageName, !cover.isEmpty {
                blobs.append(cover)
            }
            blobs.append("cover-\(meta.id).jpg")

            let item = SFTrashItem(
                deleteID: deleteID,
                kind: .notebook,
                lifecycle: .trashed,
                accountScope: accountScope,
                notebookID: meta.id,
                title: meta.title,
                subject: meta.subject,
                deletedAtUTC: now,
                referencedBlobHashes: Array(Set(blobs)),
                syncState: isSynced ? .pendingSync : .localOnly,
                observedDeleteIDs: priorDeletes + [deleteID],
                notebookMeta: meta,
                savedPaperDensity: savedDensity,
                savedHideGridInPdf: savedHideGrid,
                updatedAtUTC: now
            )

            do {
                try writeIntentLocked(SFTrashIntent(
                    deleteID: deleteID,
                    phase: .softDeletingNotebook,
                    notebookID: meta.id,
                    pageID: nil,
                    snapshotFileName: nil,
                    createdAtUTC: now, item: item, deviceID: deviceID
                ))
            } catch {
                return .failure(SFTrashError.snapshotWriteFailed(error.localizedDescription))
            }
            // Hide from catalog FIRST only after intent is durable; if save fails, roll back cleanly.
            guard let _ = library.hideNotebookFromCatalog(id: meta.id) else {
                clearIntentLocked()
                return .failure(SFTrashError.catalogUnavailable)
            }
            index.items.append(item)
            if isSynced {
                index.pendingLifecycleEvents.append(SFShelfLifecycleEvent(
                    deleteID: deleteID,
                    action: .softDelete,
                    kind: .notebook,
                    notebookID: meta.id,
                    deviceID: deviceID,
                    lamportClock: UInt64(max(1, Int64(now * 1000.0))),
                    occurredAtUTC: now,
                    expiresAtUTC: item.expiresAtUTC,
                    observedDeleteIDs: item.observedDeleteIDs,
                    title: meta.title
                ))
            }
            guard saveIndexLocked() else {
                // Roll back catalog visibility so the notebook is never lost!
                index.items.removeAll { $0.deleteID == deleteID }
                index.pendingLifecycleEvents.removeAll { $0.deleteID == deleteID }
                if library.insertRestoredNotebook(meta) { clearIntentLocked() }
                return .failure(SFTrashError.snapshotWriteFailed("无法写入回收站索引"))
            }
            clearIntentLocked()
            return .success(item)
        }
        if case .success = result { postDidChange() }
        return result
    }

    // MARK: - Soft Delete Page

    @discardableResult
    public func softDeletePage(
        notebookID: String,
        notebookTitle: String,
        pageID: String,
        prevPageID: String?,
        nextPageID: String?,
        originalIndex: Int,
        snapshotJSON: String,
        thumbnailPNG: Data? = nil,
        accountScope: String = "local",
        isSynced: Bool = false,
        deviceID: String = "local-device",
        referencedBlobHashes: [String] = [],
        flushAfterDelete: () -> Bool = { true },
        commitEngineDelete: () -> Bool
    ) -> Result<SFTrashItem, Error> {
        guard WALNotebookStore.isSafeIdentifier(notebookID), !pageID.isEmpty, !snapshotJSON.isEmpty else {
            return .failure(SFTrashError.invalidIdentifier)
        }
        let result: Result<SFTrashItem, Error> = transaction {
            if let existing = index.items.first(where: {
                $0.kind == .page && $0.notebookID == notebookID && $0.pageID == pageID && $0.lifecycle == .trashed && $0.purgeHoldReason == nil
            }) {
                return .success(existing)
            }
            let now = nowProvider().timeIntervalSince1970
            let deleteID = UUID().uuidString
            let snapData = Data(snapshotJSON.utf8)
            let snapHash = Self.sha256Hex(snapData)
            let snapName = "page-\(deleteID).json"
            let snapURL = snapshotsDir.appendingPathComponent(snapName)
            var thumbName: String? = nil
            let item: SFTrashItem
            do {
                try FileManager.default.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)
                try snapData.write(to: snapURL, options: [.atomic])
                // Verify written bytes match SHA-256 before mutating engine state.
                let verify = try Data(contentsOf: snapURL)
                guard Self.sha256Hex(verify) == snapHash else {
                    try? FileManager.default.removeItem(at: snapURL)
                    return .failure(SFTrashError.snapshotCorrupted)
                }
                if let thumbnailPNG, !thumbnailPNG.isEmpty {
                    let tn = "thumb-\(deleteID).png"
                    try thumbnailPNG.write(to: thumbsDir.appendingPathComponent(tn), options: [.atomic])
                    thumbName = tn
                }
                item = SFTrashItem(
                    deleteID: deleteID,
                    kind: .page,
                    lifecycle: .trashed,
                    accountScope: accountScope,
                    notebookID: notebookID,
                    pageID: pageID,
                    title: "第 \(originalIndex + 1) 页",
                    subject: notebookTitle,
                    prevPageID: prevPageID,
                    nextPageID: nextPageID,
                    originalPageIndex: originalIndex,
                    deletedAtUTC: now,
                    snapshotFileName: snapName,
                    snapshotSHA256: snapHash,
                    thumbnailFileName: thumbName,
                    referencedBlobHashes: referencedBlobHashes,
                    syncState: isSynced ? .pendingSync : .localOnly,
                    observedDeleteIDs: [deleteID],
                    updatedAtUTC: now
                )
                try writeIntentLocked(SFTrashIntent(
                    deleteID: deleteID,
                    phase: .softDeletingPage,
                    notebookID: notebookID,
                    pageID: pageID,
                    snapshotFileName: snapName,
                    createdAtUTC: now, item: item, deviceID: deviceID
                ))
            } catch {
                try? FileManager.default.removeItem(at: snapURL)
                if let thumbName { try? FileManager.default.removeItem(at: thumbsDir.appendingPathComponent(thumbName)) }
                return .failure(SFTrashError.snapshotWriteFailed(error.localizedDescription))
            }

            // A refused mutation leaves the original intact. A failed flush is ambiguous.
            guard commitEngineDelete() else {
                clearIntentLocked()
                try? FileManager.default.removeItem(at: snapURL)
                if let thumbName { try? FileManager.default.removeItem(at: thumbsDir.appendingPathComponent(thumbName)) }
                return .failure(SFTrashError.engineCommitFailed)
            }
            guard flushAfterDelete() else {
                recoverPendingIntents()
                return .failure(SFTrashError.engineCommitFailed)
            }

            index.items.append(item)
            if isSynced {
                index.pendingLifecycleEvents.append(SFShelfLifecycleEvent(
                    deleteID: deleteID,
                    action: .softDelete,
                    kind: .page,
                    notebookID: notebookID,
                    pageID: pageID,
                    deviceID: deviceID,
                    lamportClock: UInt64(max(1, Int64(now * 1000.0))),
                    occurredAtUTC: now,
                    expiresAtUTC: item.expiresAtUTC,
                    observedDeleteIDs: [deleteID],
                    title: item.title
                ))
            }
            guard saveIndexLocked() else {
                recoverPendingIntents()
                return .failure(SFTrashError.catalogUnavailable)
            }
            clearIntentLocked()
            return .success(item)
        }
        if case .success = result { postDidChange() }
        return result
    }

    // MARK: - Restore Notebook / Page

    @discardableResult
    public func restoreNotebook(
        deleteID: String,
        library: NotebookLibraryStore,
        walStore: WALNotebookStore,
        deviceID: String = "local-device",
        allowExpiredAsCopy: Bool = false
    ) -> Result<SFNotebookMeta, Error> {
        let result: Result<SFNotebookMeta, Error> = transaction {
            guard let idx = index.items.firstIndex(where: { $0.deleteID == deleteID && $0.kind == .notebook }) else {
                return .failure(SFTrashError.notFound)
            }
            let item = index.items[idx]
            guard item.lifecycle != .restored, !isIndexReadOnlyDueToCorruption else { return .failure(SFTrashError.catalogUnavailable) }
            if item.lifecycle == .purged || index.purgedDeleteIDs.contains(deleteID) {
                return .failure(SFTrashError.conflictPurgedRemotely(deleteID: deleteID))
            }
            if item.isExpired(now: nowProvider()) && !allowExpiredAsCopy {
                return .failure(SFTrashError.alreadyExpired)
            }
            if library.isCatalogReadOnlyDueToCorruption {
                return .failure(SFTrashError.catalogUnavailable)
            }

            let existing = library.loadNotebooks()
            var meta = item.notebookMeta ?? SFNotebookMeta(
                id: item.notebookID,
                title: item.title,
                subject: item.subject.isEmpty ? "数学" : item.subject
            )

            // Resolve same-ID collision by cloning files to a brand new safe ID (never overwrite existing book, `T09`).
            var clonedWalURL: URL?
            if existing.contains(where: { $0.id == meta.id }) {
                let newID = "nb-restored-\(Int(nowProvider().timeIntervalSince1970))-\(UUID().uuidString.prefix(6).lowercased())"
                if let srcWal = walStore.walURL(for: meta.id),
                   FileManager.default.fileExists(atPath: srcWal.path),
                   let dstWal = walStore.walURL(for: newID) {
                    do {
                        try FileManager.default.copyItem(at: srcWal, to: dstWal)
                        clonedWalURL = dstWal
                    } catch {
                        try? FileManager.default.removeItem(at: dstWal)
                        return .failure(SFTrashError.snapshotWriteFailed(error.localizedDescription))
                    }
                }
                if let srcCover = library.coverImageURL(fileName: meta.customCoverImageName),
                   let data = try? Data(contentsOf: srcCover) {
                    meta.customCoverImageName = library.saveCoverImageData(data, for: newID)
                }
                meta = SFNotebookMeta(
                    id: newID,
                    title: Self.deduplicatedTitle(meta.title, existingTitles: Set(existing.map(\.title))),
                    subject: meta.subject,
                    cover: meta.cover,
                    pageCount: meta.pageCount,
                    updatedAt: nowProvider(),
                    paperTheme: meta.paperTheme,
                    paperStyle: meta.paperStyle,
                    canvasMode: meta.canvasMode,
                    customCoverImageName: meta.customCoverImageName,
                    isFavorite: meta.isFavorite
                )
            } else {
                // Resolve same-title collision cleanly with （已恢复） / （已恢复 N）
                let titles = Set(existing.map(\.title))
                if titles.contains(meta.title) {
                    meta.title = Self.deduplicatedTitle(meta.title, existingTitles: titles)
                }
            }

            guard library.insertRestoredNotebook(meta) else {
                if let clonedWalURL {
                    try? FileManager.default.removeItem(at: clonedWalURL)
                }
                return .failure(SFTrashError.duplicateIDBlocked)
            }
            if let d = item.savedPaperDensity {
                defaults.set(d, forKey: "sf.paper.density.\(meta.id)")
            }
            if let h = item.savedHideGridInPdf {
                defaults.set(h, forKey: "sf.paper.hideGridInPdf.\(meta.id)")
            }

            let now = nowProvider().timeIntervalSince1970
            index.items[idx].lifecycle = .restored
            index.items[idx].updatedAtUTC = now
            if index.items[idx].syncState != .localOnly {
                index.items[idx].syncState = .pendingSync
                index.pendingLifecycleEvents.append(SFShelfLifecycleEvent(
                    deleteID: deleteID,
                    action: .restore,
                    kind: .notebook,
                    notebookID: item.notebookID,
                    deviceID: deviceID,
                    lamportClock: UInt64(max(1, Int64(now * 1000.0))),
                    occurredAtUTC: now,
                    observedDeleteIDs: item.observedDeleteIDs,
                    title: meta.title
                ))
            }
            guard saveIndexLocked() else { return .failure(SFTrashError.catalogUnavailable) }
            return .success(meta)
        }
        if case .success = result { postDidChange() }
        return result
    }

    public static func deduplicatedTitle(_ title: String, existingTitles: Set<String>) -> String {
        let base = "\(title)（已恢复）"
        if !existingTitles.contains(base) { return base }
        var n = 2
        while existingTitles.contains("\(title)（已恢复 \(n)）") { n += 1 }
        return "\(title)（已恢复 \(n)）"
    }

    @discardableResult
    public func restorePage(
        deleteID: String,
        library: NotebookLibraryStore,
        allowPurgedParentToNewBook: Bool = true,
        deviceID: String = "local-device",
        commitToNewNotebook: ((_ meta: SFNotebookMeta, _ snapshot: String) -> Bool)? = nil,
        intoEngine: (_ item: SFTrashItem, _ snapshotJSON: String) -> Int?
    ) -> Result<SFPageRestoreOutcome, Error> {
        let result: Result<SFPageRestoreOutcome, Error> = transaction {
            guard let idx = index.items.firstIndex(where: { $0.deleteID == deleteID && $0.kind == .page }) else {
                return .failure(SFTrashError.notFound)
            }
            let item = index.items[idx]
            guard item.lifecycle != .restored, !isIndexReadOnlyDueToCorruption else { return .failure(SFTrashError.catalogUnavailable) }
            if item.lifecycle == .purged || index.purgedDeleteIDs.contains(deleteID) {
                return .failure(SFTrashError.conflictPurgedRemotely(deleteID: deleteID))
            }
            if item.isExpired(now: nowProvider()) {
                return .failure(SFTrashError.alreadyExpired)
            }
            guard let snapData = snapshotData(for: item),
                  let snapJSON = String(data: snapData, encoding: .utf8) else {
                return .failure(SFTrashError.snapshotCorrupted)
            }

            // If parent notebook is currently in Trash, ask user to restore parent first (`T07`).
            if let parentTrash = index.items.first(where: {
                $0.kind == .notebook && $0.notebookID == item.notebookID && $0.lifecycle == .trashed
            }) {
                return .success(.needsParentRestore(parentDeleteID: parentTrash.deleteID, parentNotebookID: item.notebookID))
            }

            // If parent notebook was permanently purged (or missing from catalog), allow restoring into a standalone new notebook (`T08`).
            let activeBooks = library.loadNotebooks()
            guard !library.isCatalogReadOnlyDueToCorruption else { return .failure(SFTrashError.catalogUnavailable) }
            func finishRestore() -> Bool {
                guard let position = index.items.firstIndex(where: { $0.deleteID == deleteID && $0.lifecycle == .trashed }) else { return false }
                let now = nowProvider().timeIntervalSince1970
                index.items[position].lifecycle = .restored
                index.items[position].updatedAtUTC = now
                if item.syncState != .localOnly {
                    index.items[position].syncState = .pendingSync
                    index.pendingLifecycleEvents.append(SFShelfLifecycleEvent(
                        deleteID: deleteID, action: .restore, kind: .page, notebookID: item.notebookID,
                        pageID: item.pageID, deviceID: deviceID, lamportClock: UInt64(max(1, now * 1000)),
                        occurredAtUTC: now, observedDeleteIDs: item.observedDeleteIDs, title: item.title))
                }
                return saveIndexLocked()
            }
            let parentExists = activeBooks.contains(where: { $0.id == item.notebookID })
            if !parentExists {
                guard allowPurgedParentToNewBook else {
                    return .failure(SFTrashError.notFound)
                }
                let recoveredMeta = SFNotebookMeta(
                    id: "nb-restored-" + UUID().uuidString,
                    title: Self.deduplicatedTitle(item.subject.isEmpty ? "已恢复页面" : item.subject, existingTitles: Set(activeBooks.map(\.title))),
                    subject: "恢复页面")
                if let commitToNewNotebook {
                    guard commitToNewNotebook(recoveredMeta, snapJSON) else { return .failure(SFTrashError.engineCommitFailed) }
                } else {
                    // A generic engine adapter must commit into the destination ID.
                    var target = item
                    target.notebookID = recoveredMeta.id
                    guard let inserted = intoEngine(target, snapJSON), inserted >= 0 else {
                        return .failure(SFTrashError.engineCommitFailed)
                    }
                }
                guard library.insertRestoredNotebook(recoveredMeta), finishRestore() else { return .failure(SFTrashError.catalogUnavailable) }
                return .success(.restoredToNewNotebook(meta: recoveredMeta))
            }

            guard let insertedIndex = intoEngine(item, snapJSON) else {
                return .failure(SFTrashError.engineCommitFailed)
            }
            guard finishRestore() else { return .failure(SFTrashError.catalogUnavailable) }
            return .success(.restoredInParent(notebookID: item.notebookID, pageIndex: insertedIndex))
        }
        if case .success = result { postDidChange() }
        return result
    }

    // MARK: - Permanent Purge & Shared-Blob Refcount (`T14`)

    public func referencedBlobsAcrossAllLiveSources(
        library: NotebookLibraryStore,
        excludingDeleteID: String? = nil,
        extraPreservedBlobs: Set<String> = []
    ) -> Set<String> {
        transaction {
            referencedBlobsLocked(library: library, excludingDeleteID: excludingDeleteID, extraPreservedBlobs: extraPreservedBlobs)
        }
    }

    private func referencedBlobsLocked(library: NotebookLibraryStore, excludingDeleteID: String?, extraPreservedBlobs: Set<String> = []) -> Set<String> {
        var refs = extraPreservedBlobs
        for nb in library.loadNotebooks() {
            if let cover = nb.customCoverImageName { refs.insert(cover) }
            refs.insert("cover-\(nb.id).jpg")
        }
        for item in index.items where item.deleteID != excludingDeleteID && item.lifecycle == .trashed {
            for b in item.referencedBlobHashes { refs.insert(b) }
        }
        return refs
    }

    @discardableResult
    public func permanentlyDelete(
        deleteID: String,
        library: NotebookLibraryStore,
        isRemotePurgeCommitted: Bool = false,
        deviceID: String = "local-device",
        extraPreservedBlobs: Set<String> = []
    ) -> Result<Void, Error> {
        let result: Result<Void, Error> = transaction {
            guard let idx = index.items.firstIndex(where: { $0.deleteID == deleteID }) else {
                return .failure(SFTrashError.notFound)
            }
            let item = index.items[idx]
            guard !isIndexReadOnlyDueToCorruption,
                  item.lifecycle == .trashed || (item.syncState == .pendingPurge && isRemotePurgeCommitted) else {
                return .failure(SFTrashError.notFound)
            }
            if item.kind == .notebook {
                let books = library.loadNotebooks()
                guard !library.isCatalogReadOnlyDueToCorruption, !books.contains(where: { $0.id == item.notebookID }),
                      !index.items.contains(where: { $0.kind == .notebook && $0.notebookID == item.notebookID && $0.deleteID != deleteID && $0.lifecycle == .trashed }) else {
                    return .failure(SFTrashError.catalogUnavailable)
                }
            }
            let now = nowProvider().timeIntervalSince1970
            index.items[idx].lifecycle = .purged
            index.items[idx].updatedAtUTC = now
            index.purgedDeleteIDs.insert(deleteID)

            if item.syncState != .localOnly && item.syncState != .pendingPurge {
                index.pendingLifecycleEvents.append(SFShelfLifecycleEvent(
                    deleteID: deleteID,
                    action: .purge,
                    kind: item.kind,
                    notebookID: item.notebookID,
                    pageID: item.pageID,
                    deviceID: deviceID,
                    lamportClock: UInt64(max(1, Int64(now * 1000.0))),
                    occurredAtUTC: now,
                    observedDeleteIDs: item.observedDeleteIDs,
                    title: item.title
                ))
            }

            // Defer physical file removal if synced item hasn't committed its purge tombstone remotely yet.
            if item.syncState != .localOnly && !isRemotePurgeCommitted {
                index.items[idx].syncState = .pendingPurge
                index.items[idx].purgeHoldReason = "等待远端同步确认清除标记"
                guard saveIndexLocked() else { return .failure(SFTrashError.catalogUnavailable) }
                return .success(Void())
            }

            index.items[idx].syncState = item.syncState == .localOnly ? .localOnly : .synced
            index.items[idx].purgeHoldReason = nil
            guard saveIndexLocked() else { return .failure(SFTrashError.catalogUnavailable) }
            let preserved = referencedBlobsLocked(
                library: library,
                excludingDeleteID: deleteID,
                extraPreservedBlobs: extraPreservedBlobs
            )
            if item.kind == .notebook {
                library.permanentlyPurgeNotebookFiles(id: item.notebookID, preservingSharedBlobs: preserved)
            }
            if let snap = item.snapshotFileName {
                try? FileManager.default.removeItem(at: snapshotsDir.appendingPathComponent(snap))
            }
            if let thumb = item.thumbnailFileName {
                try? FileManager.default.removeItem(at: thumbsDir.appendingPathComponent(thumb))
            }
            return .success(Void())
        }
        if case .success = result { postDidChange() }
        return result
    }

    /// Purges expired items safely. Pauses on clock anomaly; checks remote restores first (`S08`).
    @discardableResult
    public func purgeExpiredItems(
        library: NotebookLibraryStore,
        extraPreservedBlobs: Set<String> = [],
        remoteRestoredDeleteIDs: Set<String> = []
    ) -> Result<Int, Error> {
        guard checkClockHealth() else {
            return .failure(SFTrashError.clockAnomalyPaused)
        }
        let now = nowProvider()
        let candidates = transaction {
            index.items.filter { $0.lifecycle == .trashed && $0.purgeHoldReason == nil && $0.isExpired(now: now) }
        }
        var purged = 0
        for item in candidates {
            if remoteRestoredDeleteIDs.contains(item.deleteID) {
                continue
            }
            if case .success = permanentlyDelete(
                deleteID: item.deleteID,
                library: library,
                isRemotePurgeCommitted: item.syncState == .localOnly,
                extraPreservedBlobs: extraPreservedBlobs
            ) {
                purged += 1
            }
        }
        return .success(purged)
    }

    // MARK: - Remote Lifecycle Conflict Resolution (`S06`, `S07`, `S08`, `S09`)

    public func applyRemoteLifecycleEvent(
        _ event: SFShelfLifecycleEvent,
        library: NotebookLibraryStore
    ) {
        var changed = false
        transaction {
            guard !isIndexReadOnlyDueToCorruption, index.appliedEvents?.contains(event.eventID) != true,
                  WALNotebookStore.isSafeIdentifier(event.notebookID) else { return }
            var wroteIntent = false
            let known = index.items.first { $0.deleteID == event.deleteID }
            if let known, known.kind != event.kind || known.notebookID != event.notebookID || known.pageID != event.pageID { return }
            switch event.action {
            case .softDelete:
                if known != nil || index.purgedDeleteIDs.contains(event.deleteID) {
                    return
                }
                if event.kind == .notebook {
                    let hidden = library.loadNotebooks().first { $0.id == event.notebookID }
                    guard !library.isCatalogReadOnlyDueToCorruption else { return }
                    let item = SFTrashItem(
                        deleteID: event.deleteID,
                        kind: .notebook,
                        lifecycle: .trashed,
                        notebookID: event.notebookID,
                        title: hidden?.title ?? event.title,
                        subject: hidden?.subject ?? "",
                        deletedAtUTC: event.occurredAtUTC,
                        expiresAtUTC: event.expiresAtUTC ?? (event.occurredAtUTC + SFTrashItem.retentionSeconds),
                        syncState: .synced,
                        observedDeleteIDs: [event.deleteID],
                        notebookMeta: hidden,
                        updatedAtUTC: event.occurredAtUTC
                    )
                    if hidden != nil {
                        do {
                            try writeIntentLocked(SFTrashIntent(deleteID: event.deleteID, phase: .softDeletingNotebook,
                                notebookID: event.notebookID, pageID: nil, snapshotFileName: nil,
                                createdAtUTC: event.occurredAtUTC, item: item, deviceID: event.deviceID))
                        } catch { return }
                        guard library.hideNotebookFromCatalog(id: event.notebookID) != nil else {
                            clearIntentLocked()
                            return
                        }
                        wroteIntent = true
                    }
                    index.items.append(item)
                } else {
                    // The page content itself is applied by the WAL merge.
                    index.items.append(SFTrashItem(deleteID: event.deleteID, kind: .page,
                        notebookID: event.notebookID, pageID: event.pageID, title: event.title,
                        deletedAtUTC: event.occurredAtUTC, expiresAtUTC: event.expiresAtUTC,
                        syncState: .synced, observedDeleteIDs: [event.deleteID]))
                }

            case .restore:
                // Rule V30 §3.4: Purge ALWAYS beats concurrent restore on the same deleteID.
                if index.purgedDeleteIDs.contains(event.deleteID) {
                    return
                }
                // Rule V30 §3.4 (`S07`): An older restore MUST NOT cancel a newer unobserved delete on the same notebook.
                let newerUnobservedDeletes = index.items.filter {
                    $0.kind == event.kind &&
                    $0.notebookID == event.notebookID &&
                    $0.pageID == event.pageID &&
                    $0.lifecycle == .trashed &&
                    !event.observedDeleteIDs.contains($0.deleteID)
                }
                if !newerUnobservedDeletes.isEmpty {
                    return
                }
                if let idx = index.items.firstIndex(where: { $0.deleteID == event.deleteID }),
                   index.items[idx].lifecycle != .purged {
                    index.items[idx].lifecycle = .restored
                    index.items[idx].syncState = .synced
                    index.items[idx].updatedAtUTC = event.occurredAtUTC
                    if let meta = index.items[idx].notebookMeta, index.items[idx].kind == .notebook {
                        if !library.loadNotebooks().contains(where: { $0.id == meta.id }),
                           !library.insertRestoredNotebook(meta) { generation = nil; return }
                    }
                } else { return }

            case .purge:
                guard known?.lifecycle != .restored else { return }
                index.purgedDeleteIDs.insert(event.deleteID)
                if let idx = index.items.firstIndex(where: { $0.deleteID == event.deleteID }) {
                    index.items[idx].lifecycle = .purged
                    index.items[idx].syncState = .synced
                    index.items[idx].purgeHoldReason = nil
                    index.items[idx].updatedAtUTC = event.occurredAtUTC
                } else if event.kind == .notebook {
                    // No matching local delete generation: retain the WAL for reconciliation.
                    guard !library.loadNotebooks().contains(where: { $0.id == event.notebookID }),
                          !library.isCatalogReadOnlyDueToCorruption else { generation = nil; return }
                    let tomb = SFTrashItem(
                        deleteID: event.deleteID,
                        kind: .notebook,
                        lifecycle: .purged,
                        notebookID: event.notebookID,
                        title: event.title,
                        deletedAtUTC: event.occurredAtUTC,
                        syncState: .synced,
                        observedDeleteIDs: [event.deleteID],
                        updatedAtUTC: event.occurredAtUTC
                    )
                    index.items.append(tomb)
                }
            }
            if index.appliedEvents == nil { index.appliedEvents = [] }
            index.appliedEvents?.insert(event.eventID)
            guard saveIndexLocked() else { return }
            changed = true
            if wroteIntent { clearIntentLocked() }
            if event.action == .purge, event.kind == .notebook, known?.lifecycle == .trashed,
               !index.items.contains(where: { $0.kind == .notebook && $0.notebookID == event.notebookID && $0.lifecycle == .trashed }) {
                let preserved = referencedBlobsLocked(library: library, excludingDeleteID: event.deleteID)
                library.permanentlyPurgeNotebookFiles(id: event.notebookID, preservingSharedBlobs: preserved)
            }
        }
        if changed { postDidChange() }
    }
}
