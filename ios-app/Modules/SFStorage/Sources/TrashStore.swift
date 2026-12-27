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
    case persistenceFailedAfterEngineDelete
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
        case .persistenceFailedAfterEngineDelete: return "页面已从内存移除，但持久化刷盘或回收站目录保存失败，已转为受保护恢复快照。"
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
    public var accountScope: String?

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
        title: String = "",
        accountScope: String? = nil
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
        self.accountScope = accountScope
    }
}

public struct SFTrashItem: Codable, Equatable, Identifiable {
    public static let retentionSeconds: TimeInterval = 30.0 * 24.0 * 3600.0
    public var id: String { deleteID }

    public let deleteID: String
    public let kind: SFTrashItemKind
    public var lifecycle: SFTrashLifecycle
    public var accountScope: String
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
    public var problemsSnapshotFileName: String?
    public var problemsSnapshotSHA256: String?
    public var thumbnailFileName: String?
    public var referencedBlobHashes: [String]
    public var syncState: SFTrashSyncState
    public var purgeHoldReason: String?
    public var physicalCleanupPending: Bool?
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
        problemsSnapshotFileName: String? = nil,
        problemsSnapshotSHA256: String? = nil,
        thumbnailFileName: String? = nil,
        referencedBlobHashes: [String] = [],
        syncState: SFTrashSyncState = .localOnly,
        purgeHoldReason: String? = nil,
        physicalCleanupPending: Bool? = nil,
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
        self.problemsSnapshotFileName = problemsSnapshotFileName
        self.problemsSnapshotSHA256 = problemsSnapshotSHA256
        self.thumbnailFileName = thumbnailFileName
        self.referencedBlobHashes = referencedBlobHashes
        self.syncState = syncState
        self.purgeHoldReason = purgeHoldReason
        self.physicalCleanupPending = physicalCleanupPending
        self.observedDeleteIDs = observedDeleteIDs
        self.notebookMeta = notebookMeta
        self.savedPaperDensity = savedPaperDensity
        self.savedHideGridInPdf = savedHideGridInPdf
        self.updatedAtUTC = updatedAtUTC ?? deletedAtUTC
    }

    /// Unconfirmed deletion recovery copies are protected from ordinary 30-day retention expiry (`P1-04`).
    public var isProtectedRecoveryHold: Bool {
        guard lifecycle == .trashed else { return false }
        return syncState == .restorePendingConfirm || (purgeHoldReason?.isEmpty == false && syncState != .pendingPurge)
    }

    /// Remaining retention days rounded UP from exact UTC delta (never affected by timezone or retries).
    public func remainingDays(now: Date) -> Int {
        let secs = expiresAtUTC - now.timeIntervalSince1970
        guard secs > 0 else { return 0 }
        return Int(exactly: ceil(secs / 86_400.0)) ?? Int.max
    }

    public func isExpiringWithin24Hours(now: Date) -> Bool {
        if isProtectedRecoveryHold { return false }
        let secs = expiresAtUTC - now.timeIntervalSince1970
        return secs > 0 && secs <= 86_400.0
    }

    public func isExpired(now: Date) -> Bool {
        now.timeIntervalSince1970 >= expiresAtUTC
    }
}

struct SFTrashIndexFile: Codable {
    var schemaVersion: Int = 1
    var highWaterUTC: TimeInterval = 0
    var items: [SFTrashItem] = []
    var pendingLifecycleEvents: [SFShelfLifecycleEvent] = []
    var purgedDeleteIDs: Set<String> = []
    var appliedEvents: Set<String>?

    var isValid: Bool {
        schemaVersion == 1 && items.allSatisfy(TrashStore.validItem) &&
        Set(items.map(\.deleteID)).count == items.count
    }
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

private struct SFRestoreTransaction: Codable, Equatable {
    let deleteID: String
    let kind: SFTrashItemKind
    var targetNotebookMeta: SFNotebookMeta
    var clonedFromCollision: Bool
    var restoredPageID: String?
    var restoredPageIndex: Int?
    var engineCommitted: Bool
    var catalogCommitted: Bool
    let deviceID: String
    let startedAtUTC: TimeInterval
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
    private let restoreIntentsURL: URL
    private let defaults: UserDefaults
    private let transactions = SFStorageTransactions.shared
    private var generation: UInt64?
    private var indexStamp: SFStorageFile.Stamp?

    private func transaction<T>(_ body: () -> T) -> T {
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        do {
            guard SFStorageFile.isDirectory(trashDir) else { throw CocoaError(.fileReadUnknown) }
            let stamp = try SFStorageFile.stampIfPresent(indexURL)
            if generation != transactions.trashGeneration || stamp != indexStamp {
                loadIndexLocked()
                indexStamp = stamp
                generation = transactions.trashGeneration
            }
        } catch {
            generation = nil
            readOnly = true
            index = SFTrashIndexFile()
        }
        return body()
    }
    public var nowProvider: () -> Date

    private var index = SFTrashIndexFile()
    private var readOnly = false
    private var clockAnomaly = false
    public private(set) var isIndexReadOnlyDueToCorruption: Bool {
        get { transactions.lock.withLock { readOnly } }
        set { transactions.lock.withLock { readOnly = newValue } }
    }
    public private(set) var clockAnomalyDetected: Bool {
        get { transactions.lock.withLock { clockAnomaly } }
        set { transactions.lock.withLock { clockAnomaly = newValue } }
    }

    public init(
        rootURL: URL? = nil,
        defaults: UserDefaults = .standard,
        nowProvider: @escaping () -> Date = { Date() }
    ) {
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
            self.rootURL = base.appendingPathComponent("SampiFolioNotebooks", isDirectory: true)
        }
        self.trashDir = self.rootURL.appendingPathComponent("trash", isDirectory: true)
        self.snapshotsDir = self.trashDir.appendingPathComponent("snapshots", isDirectory: true)
        self.thumbsDir = self.trashDir.appendingPathComponent("thumbnails", isDirectory: true)
        self.indexURL = self.trashDir.appendingPathComponent("index.json")
        self.intentURL = self.trashDir.appendingPathComponent("intent.json")
        self.restoreIntentsURL = self.trashDir.appendingPathComponent("restore-intents.json")
        self.defaults = defaults
        self.nowProvider = nowProvider
        try? FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        if SFStorageFile.isDirectory(trashDir) {
            try? FileManager.default.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: thumbsDir, withIntermediateDirectories: true)
        }
        recoverPendingIntents()
        _ = retryPendingPhysicalCleanups(library: NotebookLibraryStore(rootURL: self.rootURL))
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256FileHex(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 1_048_576) }), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func eventClock(_ seconds: TimeInterval) -> UInt64 {
        UInt64(exactly: max(1.0, (seconds * 1_000).rounded(.towardZero))) ?? 1
    }

    private static func stableToken(from raw: String) -> String {
        let filtered = raw.lowercased().filter {
            ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "z")
        }
        if filtered.count >= 12 {
            return String(filtered.prefix(20))
        }
        return SHA256.hash(data: Data(raw.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    private static func rewriteSnapshotPageID(_ snapshotJSON: String, to targetPageID: String) -> String {
        guard let data = snapshotJSON.data(using: .utf8),
              var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return snapshotJSON
        }
        obj["pageId"] = targetPageID
        guard let out = try? JSONSerialization.data(withJSONObject: obj),
              let str = String(data: out, encoding: .utf8) else {
            return snapshotJSON
        }
        return str
    }

    private static func validArtifactName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && !name.contains("..") &&
        !name.contains("/") && !name.contains("\\") && !name.utf8.contains(0)
    }

    fileprivate static func validItem(_ item: SFTrashItem) -> Bool {
        WALNotebookStore.isSafeIdentifier(item.notebookID) && UInt32(exactly: item.originalPageIndex) != nil &&
        [item.snapshotFileName, item.problemsSnapshotFileName, item.thumbnailFileName]
            .compactMap { $0 }.allSatisfy(validArtifactName)
    }

    private func loadRestoreTransactionsLocked() -> [String: SFRestoreTransaction]? {
        do {
            guard try SFStorageFile.stampIfPresent(restoreIntentsURL) != nil else { return [:] }
            let data = try Data(contentsOf: restoreIntentsURL)
            let map = try JSONDecoder().decode([String: SFRestoreTransaction].self, from: data)
            guard map.allSatisfy({ key, tx in
                key == tx.deleteID && WALNotebookStore.isSafeIdentifier(tx.targetNotebookMeta.id) &&
                (tx.restoredPageIndex.map { UInt32(exactly: $0) != nil } ?? true) &&
                (tx.restoredPageID.map(WALNotebookStore.isSafeIdentifier) ?? true)
            }) else { return nil }
            return map
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return [:]
        } catch {
            // Never discard an earlier durable engine receipt on a read failure.
            return nil
        }
    }

    @discardableResult
    private func saveRestoreTransactionsLocked(_ map: [String: SFRestoreTransaction]) -> Bool {
        do {
            if map.isEmpty {
                return SFStorageFile.removeIfPresent(restoreIntentsURL)
            }
            try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(map)
            try data.write(to: restoreIntentsURL, options: [.atomic])
            return true
        } catch {
            NSLog("TrashStore: failed to write restore-intents.json: %@", error.localizedDescription)
            return false
        }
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
            guard index.isValid else {
                throw SFTrashError.invalidIdentifier
            }
            // Backfill legacy pending events ONLY when their trash item already carries an explicit non-local accountScope.
            // Truly unscoped legacy events stay isolated in pending-migration state until explicitly adopted.
            for idx in index.pendingLifecycleEvents.indices where index.pendingLifecycleEvents[idx].accountScope == nil {
                let delID = index.pendingLifecycleEvents[idx].deleteID
                if let ownerScope = index.items.first(where: { $0.deleteID == delID })?.accountScope,
                   !ownerScope.isEmpty, ownerScope != "local" {
                    index.pendingLifecycleEvents[idx].accountScope = ownerScope
                }
            }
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
            // An engine callback or external file replacement can invalidate an
            // in-flight edit. Never overwrite a different or damaged index.
            guard generation == transactions.trashGeneration,
                  try SFStorageFile.stampIfPresent(indexURL) == indexStamp else {
                generation = nil
                return false
            }
            let data = try JSONEncoder().encode(index)
            try data.write(to: indexURL, options: [.atomic])
            transactions.trashGeneration &+= 1
            indexStamp = try? SFStorageFile.stampIfPresent(indexURL)
            generation = indexStamp == nil ? nil : transactions.trashGeneration
            return true
        } catch {
            generation = nil // Discard speculative in-memory changes on next access.
            NSLog("TrashStore: failed to write index.json: %@", error.localizedDescription)
            return false
        }
    }

    private func updateClockAnomalyLocked(now: TimeInterval) {
        // Detect wall clock jumping backward more than 5 minutes behind recorded high-water UTC.
        if !now.isFinite || (index.highWaterUTC > 0 && now + 300.0 < index.highWaterUTC) {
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
        guard !isIndexReadOnlyDueToCorruption, try SFStorageFile.stampIfPresent(intentURL) == nil else {
            throw SFTrashError.catalogUnavailable
        }
        let data = try JSONEncoder().encode(intent)
        try data.write(to: intentURL, options: [.atomic])
        // A crash or failed index write can leave this intent as the only
        // reference to a newly created snapshot.
        transactions.mediaGeneration &+= 1
    }

    private func clearIntentLocked() {
        _ = SFStorageFile.removeIfPresent(intentURL)
    }

    /// Reconciles any incomplete soft-delete intent left behind by a crash or process kill (`T13`).
    public func recoverPendingIntents() {
        transaction {
            guard !isIndexReadOnlyDueToCorruption else { return }
            guard (try? SFStorageFile.stampIfPresent(intentURL)) != nil,
                  let data = try? Data(contentsOf: intentURL),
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
                guard Self.validItem(recovered), recovered.deleteID == intent.deleteID,
                      recovered.notebookID == intent.notebookID else { return }
                if recovered.kind == .notebook {
                    let library = NotebookLibraryStore(rootURL: rootURL)
                    let books = library.loadNotebooks()
                    guard !library.isCatalogReadOnlyDueToCorruption else { return }
                    if books.contains(where: { $0.id == intent.notebookID }) {
                        let owned = [recovered.snapshotFileName, recovered.problemsSnapshotFileName].compactMap { $0 }
                        for name in owned {
                            guard intent.phase == .softDeletingNotebook,
                                  name == "nb-\(intent.deleteID).sfwal" || name == "problems-\(intent.deleteID).json",
                                  SFStorageFile.isDirectory(snapshotsDir),
                                  !index.items.contains(where: { $0.snapshotFileName == name || $0.problemsSnapshotFileName == name })
                            else { return }
                            let file = snapshotsDir.appendingPathComponent(name)
                            do {
                                if try SFStorageFile.stampIfPresent(file) != nil {
                                    try FileManager.default.removeItem(at: file)
                                }
                            } catch { return } // Retry from the intent on next launch.
                        }
                        clearIntentLocked()
                        return
                    }
                    if recovered.syncState == .pendingSync {
                        index.pendingLifecycleEvents.append(SFShelfLifecycleEvent(
                            deleteID: intent.deleteID, action: .softDelete, kind: .notebook,
                            notebookID: intent.notebookID, deviceID: intent.deviceID ?? "local-device",
                            lamportClock: 1, occurredAtUTC: intent.createdAtUTC, expiresAtUTC: recovered.expiresAtUTC,
                            observedDeleteIDs: recovered.observedDeleteIDs, title: recovered.title,
                            accountScope: recovered.accountScope))
                    }
                } else {
                    guard snapshotData(for: recovered) != nil else { return }
                    recovered.syncState = .restorePendingConfirm
                    recovered.purgeHoldReason = "删除结果未确认，保留恢复副本"
                }
                index.items.append(recovered)
                guard saveIndexLocked() else { return }
            }
            clearIntentLocked()
        }
        reconcilePendingRestoreTransactions()
    }

    private func reconcilePendingRestoreTransactions() {
        transaction {
            guard !isIndexReadOnlyDueToCorruption else { return }
            guard var map = loadRestoreTransactionsLocked(), !map.isEmpty else { return }
            let library = NotebookLibraryStore(rootURL: rootURL)
            let activeIDs = Set(library.loadNotebooks().map(\.id))
            guard !library.isCatalogReadOnlyDueToCorruption else { return }
            var restoredItems: [SFTrashItem] = []
            var dirtyIndex = false
            var dirtyMap = false

            for (delID, tx) in map {
                guard let idx = index.items.firstIndex(where: { $0.deleteID == delID }) else {
                    map.removeValue(forKey: delID)
                    dirtyMap = true
                    continue
                }
                let item = index.items[idx]
                if item.lifecycle != .trashed {
                    map.removeValue(forKey: delID)
                    dirtyMap = true
                    continue
                }
                let targetID = tx.targetNotebookMeta.id
                guard tx.kind == item.kind, tx.catalogCommitted, activeIDs.contains(targetID),
                      tx.clonedFromCollision || targetID == item.notebookID else { continue }
                // A receipt without its destination must not retire the last recovery copy.
                if item.kind == .page || item.snapshotFileName != nil {
                    let wal = rootURL.appendingPathComponent("\(targetID).sfwal")
                    guard let file = try? SFStorageFile.stampIfPresent(wal), file.size >= 64 else { continue }
                }
                if item.kind == .page && !tx.engineCommitted { continue }
                if item.problemsSnapshotFileName != nil {
                    guard let target = library.problemFileURL(notebookId: targetID),
                          (try? SFStorageFile.stampIfPresent(target)) != nil else { continue }
                }
                let now = nowProvider().timeIntervalSince1970
                index.items[idx].lifecycle = .restored
                if tx.kind == .notebook { index.items[idx].notebookMeta = tx.targetNotebookMeta }
                if let pageIndex = tx.restoredPageIndex { index.items[idx].originalPageIndex = pageIndex }
                index.items[idx].updatedAtUTC = now
                if item.syncState != .localOnly && item.syncState != .restorePendingConfirm {
                    index.items[idx].syncState = .pendingSync
                    if !index.pendingLifecycleEvents.contains(where: { $0.deleteID == delID && $0.action == .restore }) {
                        index.pendingLifecycleEvents.append(SFShelfLifecycleEvent(
                            deleteID: delID,
                            action: .restore,
                            kind: item.kind,
                            notebookID: item.notebookID,
                            pageID: item.pageID,
                            deviceID: tx.deviceID,
                            lamportClock: Self.eventClock(now),
                            occurredAtUTC: now,
                            observedDeleteIDs: item.observedDeleteIDs,
                            title: item.kind == .notebook ? tx.targetNotebookMeta.title : item.title,
                            accountScope: item.accountScope
                        ))
                    }
                }
                restoredItems.append(item)
                dirtyIndex = true
                map.removeValue(forKey: delID)
                dirtyMap = true
            }

            if dirtyIndex {
                guard saveIndexLocked() else { return }
            }
            for item in restoredItems { releaseRestoredArtifactsLocked(item) }
            if dirtyMap {
                _ = saveRestoreTransactionsLocked(map)
            }
        }
    }

    public func checkClockHealth() -> Bool {
        transaction {
            let now = nowProvider().timeIntervalSince1970
            updateClockAnomalyLocked(now: now)
            if !clockAnomalyDetected && now > index.highWaterUTC {
                index.highWaterUTC = now
                guard saveIndexLocked() else { return false }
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

    func canSyncNotebookContent(_ notebookID: String) -> Bool {
        transaction {
            !readOnly && !index.items.contains {
                $0.kind == .notebook && $0.notebookID == notebookID && $0.lifecycle != .restored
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

    public func pendingLifecycleEvents(accountScope: String? = nil) -> [SFShelfLifecycleEvent] {
        transaction {
            guard let scope = accountScope else {
                return index.pendingLifecycleEvents
            }
            return index.pendingLifecycleEvents.filter { $0.accountScope == scope }
        }
    }

    /// Historical pending events without an explicit account scope (`nil` or `"local"`), held in
    /// pending-migration state so syncing another account can never upload or acknowledge them.
    public func unscopedPendingLifecycleEvents() -> [SFShelfLifecycleEvent] {
        transaction {
            index.pendingLifecycleEvents.filter {
                guard let s = $0.accountScope, !s.isEmpty else { return true }
                return s == "local"
            }
        }
    }

    /// Explicitly binds historical unscoped lifecycle events (and their matching items) to a verified `accountScope`.
    @discardableResult
    public func adoptUnscopedLifecycleEvents(accountScope: String, deleteIDs: Set<String>? = nil) -> Int {
        guard !accountScope.isEmpty, accountScope != "local" else { return 0 }
        let count = transaction { () -> Int in
            guard !isIndexReadOnlyDueToCorruption else { return 0 }
            var adoptedIDs = Set<String>()
            var updated = 0
            for idx in index.pendingLifecycleEvents.indices {
                let current = index.pendingLifecycleEvents[idx].accountScope
                guard current == nil || current == "" || current == "local" else { continue }
                let delID = index.pendingLifecycleEvents[idx].deleteID
                if let filter = deleteIDs, !filter.contains(delID) { continue }
                index.pendingLifecycleEvents[idx].accountScope = accountScope
                adoptedIDs.insert(delID)
                updated += 1
            }
            guard updated > 0 else { return 0 }
            for idx in index.items.indices where adoptedIDs.contains(index.items[idx].deleteID) {
                if index.items[idx].accountScope.isEmpty || index.items[idx].accountScope == "local" {
                    index.items[idx].accountScope = accountScope
                }
            }
            return saveIndexLocked() ? updated : 0
        }
        if count > 0 { postDidChange() }
        return count
    }

    // Purge cleanup is retryable after a crash between remote acknowledgement and local removal,
    // strictly scoped to the account that owns the item.
    func finalizeAcknowledgedPurges(library: NotebookLibraryStore, accountScope: String? = nil) {
        let ready = transaction {
            index.items.filter { item in
                if let scope = accountScope, item.accountScope != scope {
                    return false
                }
                return item.syncState == .pendingPurge && item.lifecycle == .purged &&
                    !index.pendingLifecycleEvents.contains { $0.deleteID == item.deleteID && $0.action == .purge }
            }
        }
        for item in ready {
            _ = permanentlyDelete(
                deleteID: item.deleteID,
                library: library,
                isRemotePurgeCommitted: true,
                confirmedAccountScope: accountScope
            )
        }
        _ = retryPendingPhysicalCleanups(library: library)
    }

    @discardableResult
    public func markLifecycleEventsSynced(_ eventIDs: Set<String>, accountScope: String? = nil) -> Bool {
        guard !eventIDs.isEmpty else { return true }
        let saved = transaction {
            guard !isIndexReadOnlyDueToCorruption else { return false }
            if index.pendingLifecycleEvents.contains(where: {
                eventIDs.contains($0.eventID) && $0.action == .purge &&
                (accountScope == nil || $0.accountScope != accountScope)
            }) { return false }
            index.pendingLifecycleEvents.removeAll { event in
                guard eventIDs.contains(event.eventID) else { return false }
                if let scope = accountScope {
                    return event.accountScope == scope
                }
                return true
            }
            for i in index.items.indices where index.items[i].syncState == .pendingSync {
                if let scope = accountScope, index.items[i].accountScope != scope {
                    continue
                }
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
        guard let name = item.snapshotFileName, Self.validArtifactName(name),
              SFStorageFile.isDirectory(trashDir), SFStorageFile.isDirectory(snapshotsDir) else { return nil }
        let url = snapshotsDir.appendingPathComponent(name)
        guard (try? SFStorageFile.stampIfPresent(url)) != nil,
              let data = try? Data(contentsOf: url) else { return nil }
        if let expected = item.snapshotSHA256, !expected.isEmpty, Self.sha256Hex(data) != expected {
            return nil
        }
        return data
    }

    /// Returns a validated local file URL for a trash thumbnail (Sendable-safe for async loading).
    public func thumbnailURL(for item: SFTrashItem) -> URL? {
        guard let name = item.thumbnailFileName, Self.validArtifactName(name),
              SFStorageFile.isDirectory(trashDir), SFStorageFile.isDirectory(thumbsDir) else { return nil }
        let url = thumbsDir.appendingPathComponent(name)
        return (try? SFStorageFile.stampIfPresent(url)) == nil ? nil : url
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
        walStore: WALNotebookStore? = nil,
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
            guard !isIndexReadOnlyDueToCorruption, !library.isCatalogReadOnlyDueToCorruption,
                  SFStorageFile.isDirectory(snapshotsDir) else { return .failure(SFTrashError.catalogUnavailable) }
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

            // Freeze generation-specific WAL and problem bank snapshots so a later same-ID collision
            // never clones another active notebook's files or loses associated problems (`P1-05`).
            let effectiveWalStore = walStore ?? WALNotebookStore(documentsRoot: rootURL)
            var walSnapName: String? = nil
            var walSnapHash: String? = nil
            var probSnapName: String? = nil
            var probSnapHash: String? = nil
            let fm = FileManager.default
            if let liveWalURL = effectiveWalStore.walURL(for: meta.id),
               fm.fileExists(atPath: liveWalURL.path) {
                let name = "nb-\(deleteID).sfwal"
                let dst = snapshotsDir.appendingPathComponent(name)
                do {
                    try WebDavSyncClient.replaceFileAtomically(from: liveWalURL, to: dst)
                    walSnapHash = try Self.sha256FileHex(dst)
                    walSnapName = name
                } catch {
                    try? fm.removeItem(at: dst)
                    return .failure(SFTrashError.snapshotWriteFailed(error.localizedDescription))
                }
            }
            if let liveProbURL = library.problemFileURL(notebookId: meta.id),
               fm.fileExists(atPath: liveProbURL.path) {
                let name = "problems-\(deleteID).json"
                let dst = snapshotsDir.appendingPathComponent(name)
                do {
                    try WebDavSyncClient.replaceFileAtomically(from: liveProbURL, to: dst)
                    probSnapHash = try Self.sha256FileHex(dst)
                    probSnapName = name
                } catch {
                    if let walSnapName { try? fm.removeItem(at: snapshotsDir.appendingPathComponent(walSnapName)) }
                    try? fm.removeItem(at: dst)
                    return .failure(SFTrashError.snapshotWriteFailed(error.localizedDescription))
                }
            }

            func cleanupArchivedGenerationFiles() {
                if let walSnapName { try? fm.removeItem(at: snapshotsDir.appendingPathComponent(walSnapName)) }
                if let probSnapName { try? fm.removeItem(at: snapshotsDir.appendingPathComponent(probSnapName)) }
            }

            let item = SFTrashItem(
                deleteID: deleteID,
                kind: .notebook,
                lifecycle: .trashed,
                accountScope: accountScope,
                notebookID: meta.id,
                title: meta.title,
                subject: meta.subject,
                deletedAtUTC: now,
                snapshotFileName: walSnapName,
                snapshotSHA256: walSnapHash,
                problemsSnapshotFileName: probSnapName,
                problemsSnapshotSHA256: probSnapHash,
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
                    snapshotFileName: walSnapName,
                    createdAtUTC: now, item: item, deviceID: deviceID
                ))
            } catch {
                cleanupArchivedGenerationFiles()
                return .failure(SFTrashError.snapshotWriteFailed(error.localizedDescription))
            }
            // Hide from catalog FIRST only after intent is durable; if save fails, roll back cleanly.
            guard let _ = library.hideNotebookFromCatalog(id: meta.id) else {
                clearIntentLocked()
                cleanupArchivedGenerationFiles()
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
                    lamportClock: Self.eventClock(now),
                    occurredAtUTC: now,
                    expiresAtUTC: item.expiresAtUTC,
                    observedDeleteIDs: item.observedDeleteIDs,
                    title: meta.title,
                    accountScope: accountScope
                ))
            }
            guard saveIndexLocked() else {
                // Roll back catalog visibility so the notebook is never lost!
                index.items.removeAll { $0.deleteID == deleteID }
                index.pendingLifecycleEvents.removeAll { $0.deleteID == deleteID }
                if library.insertRestoredNotebook(meta) {
                    clearIntentLocked()
                    cleanupArchivedGenerationFiles()
                }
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
        guard WALNotebookStore.isSafeIdentifier(notebookID), WALNotebookStore.isSafeIdentifier(pageID),
              UInt32(exactly: originalIndex) != nil, !snapshotJSON.isEmpty else {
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
            guard let snapshot = (try? JSONSerialization.jsonObject(with: snapData)) as? [String: Any],
                  snapshot["pageId"] as? String == pageID,
                  snapshot["notebookId"] == nil || snapshot["notebookId"] as? String == notebookID else {
                return .failure(SFTrashError.snapshotCorrupted)
            }
            let snapHash = Self.sha256Hex(snapData)
            let snapName = "page-\(deleteID).json"
            let snapURL = snapshotsDir.appendingPathComponent(snapName)
            var thumbName: String? = nil
            let item: SFTrashItem
            do {
                guard !isIndexReadOnlyDueToCorruption, SFStorageFile.isDirectory(snapshotsDir),
                      thumbnailPNG == nil || SFStorageFile.isDirectory(thumbsDir) else {
                    return .failure(SFTrashError.catalogUnavailable)
                }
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
                return .failure(SFTrashError.persistenceFailedAfterEngineDelete)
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
                    lamportClock: Self.eventClock(now),
                    occurredAtUTC: now,
                    expiresAtUTC: item.expiresAtUTC,
                    observedDeleteIDs: [deleteID],
                    title: item.title,
                    accountScope: accountScope
                ))
            }
            guard saveIndexLocked() else {
                recoverPendingIntents()
                return .failure(SFTrashError.persistenceFailedAfterEngineDelete)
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
            guard !isIndexReadOnlyDueToCorruption else { return .failure(SFTrashError.catalogUnavailable) }
            if item.lifecycle == .purged || index.purgedDeleteIDs.contains(deleteID) {
                return .failure(SFTrashError.conflictPurgedRemotely(deleteID: deleteID))
            }
            if library.isCatalogReadOnlyDueToCorruption {
                return .failure(SFTrashError.catalogUnavailable)
            }
            let existing = library.loadNotebooks()
            guard !library.isCatalogReadOnlyDueToCorruption else {
                return .failure(SFTrashError.catalogUnavailable)
            }
            if item.lifecycle == .restored {
                let restoredID = item.notebookMeta?.id ?? item.notebookID
                if let already = existing.first(where: { $0.id == restoredID }) ?? item.notebookMeta {
                    return .success(already)
                }
                return .failure(SFTrashError.catalogUnavailable)
            }
            guard var restoreMap = loadRestoreTransactionsLocked() else {
                return .failure(SFTrashError.catalogUnavailable)
            }
            if item.isExpired(now: nowProvider()) && !allowExpiredAsCopy && !item.isProtectedRecoveryHold && restoreMap[deleteID] == nil {
                return .failure(SFTrashError.alreadyExpired)
            }

            let fm = FileManager.default
            var archivedWalURL: URL? = nil
            if let snapName = item.snapshotFileName, !snapName.contains("/"), !snapName.contains("..") {
                let candidate = snapshotsDir.appendingPathComponent(snapName)
                guard SFStorageFile.isDirectory(snapshotsDir), (try? SFStorageFile.stampIfPresent(candidate)) != nil,
                      let actualHash = try? Self.sha256FileHex(candidate),
                      item.snapshotSHA256 == nil || item.snapshotSHA256 == actualHash else {
                    return .failure(SFTrashError.snapshotCorrupted)
                }
                archivedWalURL = candidate
            }
            var archivedProblemsData: Data? = nil
            if let probName = item.problemsSnapshotFileName, !probName.contains("/"), !probName.contains("..") {
                let candidate = snapshotsDir.appendingPathComponent(probName)
                guard SFStorageFile.isDirectory(snapshotsDir), (try? SFStorageFile.stampIfPresent(candidate)) != nil,
                      let data = try? Data(contentsOf: candidate),
                      item.problemsSnapshotSHA256 == nil || Self.sha256Hex(data) == item.problemsSnapshotSHA256 else {
                    return .failure(SFTrashError.snapshotCorrupted)
                }
                archivedProblemsData = data
            }

            var tx: SFRestoreTransaction
            if let prior = restoreMap[deleteID], prior.kind == .notebook {
                tx = prior
            } else {
                var baseMeta = item.notebookMeta ?? SFNotebookMeta(
                    id: item.notebookID,
                    title: item.title,
                    subject: item.subject.isEmpty ? "数学" : item.subject
                )
                guard baseMeta.id == item.notebookID else { return .failure(SFTrashError.invalidIdentifier) }
                let collides = existing.contains(where: { $0.id == baseMeta.id })
                if collides {
                    let newID = "nb-restored-\(Self.stableToken(from: deleteID))"
                    guard !existing.contains(where: { $0.id == newID }),
                          let target = walStore.walURL(for: newID), !fm.fileExists(atPath: target.path),
                          let problems = library.problemFileURL(notebookId: newID), !fm.fileExists(atPath: problems.path)
                    else { return .failure(SFTrashError.duplicateIDBlocked) }
                    baseMeta = SFNotebookMeta(
                        id: newID,
                        title: Self.deduplicatedTitle(baseMeta.title, existingTitles: Set(existing.map(\.title))),
                        subject: baseMeta.subject,
                        cover: baseMeta.cover,
                        pageCount: baseMeta.pageCount,
                        updatedAt: nowProvider(),
                        paperTheme: baseMeta.paperTheme,
                        paperStyle: baseMeta.paperStyle,
                        canvasMode: baseMeta.canvasMode,
                        customCoverImageName: baseMeta.customCoverImageName,
                        isFavorite: baseMeta.isFavorite
                    )
                } else {
                    let titles = Set(existing.map(\.title))
                    if titles.contains(baseMeta.title) {
                        baseMeta.title = Self.deduplicatedTitle(baseMeta.title, existingTitles: titles)
                    }
                }
                tx = SFRestoreTransaction(
                    deleteID: deleteID,
                    kind: .notebook,
                    targetNotebookMeta: baseMeta,
                    clonedFromCollision: collides,
                    restoredPageID: nil,
                    restoredPageIndex: nil,
                    engineCommitted: false,
                    catalogCommitted: false,
                    deviceID: deviceID,
                    startedAtUTC: nowProvider().timeIntervalSince1970
                )
                restoreMap[deleteID] = tx
                guard saveRestoreTransactionsLocked(restoreMap) else {
                    return .failure(SFTrashError.catalogUnavailable)
                }
            }

            var meta = tx.targetNotebookMeta
            let occupant = existing.first(where: { $0.id == meta.id })
            if let occupant, !tx.catalogCommitted, occupant != meta {
                return .failure(SFTrashError.duplicateIDBlocked)
            }
            if occupant == nil {
                var clonedWalURL: URL?
                var clonedCoverName: String?
                var migratedProblemsURL: URL?
                func rollbackClonedArtifacts() {
                    if let clonedWalURL { try? fm.removeItem(at: clonedWalURL) }
                    if let clonedCoverName { library.deleteCoverImage(fileName: clonedCoverName) }
                    if let migratedProblemsURL { try? fm.removeItem(at: migratedProblemsURL) }
                }

                if tx.clonedFromCollision {
                    // A live file at the old ID belongs to the new occupant.
                    if archivedWalURL == nil, let live = walStore.walURL(for: item.notebookID),
                       fm.fileExists(atPath: live.path) {
                        return .failure(SFTrashError.duplicateIDBlocked)
                    }
                    guard let target = walStore.walURL(for: meta.id), !fm.fileExists(atPath: target.path),
                          let problems = library.problemFileURL(notebookId: meta.id), !fm.fileExists(atPath: problems.path)
                    else { return .failure(SFTrashError.duplicateIDBlocked) }
                    if let srcWal = archivedWalURL {
                        do {
                            try WALNotebookStore.cloneWalRewritingNotebookID(from: srcWal, to: target, newNotebookId: meta.id)
                            clonedWalURL = target
                        } catch {
                            restoreMap.removeValue(forKey: deleteID)
                            _ = saveRestoreTransactionsLocked(restoreMap)
                            return .failure(SFTrashError.snapshotWriteFailed(error.localizedDescription))
                        }
                    }
                    let origCoverName = item.notebookMeta?.customCoverImageName
                    if let srcCover = library.coverImageURL(fileName: origCoverName),
                       let data = try? Data(contentsOf: srcCover) {
                        guard let destination = library.coverImageURL(fileName: "cover-\(meta.id).jpg"),
                              !fm.fileExists(atPath: destination.path) else {
                            rollbackClonedArtifacts()
                            return .failure(SFTrashError.duplicateIDBlocked)
                        }
                        if let saved = library.saveCoverImageData(data, for: meta.id) {
                            clonedCoverName = saved
                            meta.customCoverImageName = saved
                            tx.targetNotebookMeta = meta
                        }
                    }
                    if let probData = archivedProblemsData {
                        guard let decoded = try? JSONDecoder().decode([SFProblemMeta].self, from: probData) else {
                            rollbackClonedArtifacts()
                            return .failure(SFTrashError.snapshotCorrupted)
                        }
                        let rewritten = decoded.map { p -> SFProblemMeta in
                            var copy = p
                            copy.notebookId = meta.id
                            return copy
                        }
                        guard library.saveProblems(rewritten, notebookId: meta.id) else {
                            rollbackClonedArtifacts()
                            return .failure(SFTrashError.snapshotWriteFailed("无法迁移题库索引"))
                        }
                        migratedProblemsURL = library.problemFileURL(notebookId: meta.id)
                    }
                } else {
                    if let archivedWalURL,
                       let dstWal = walStore.walURL(for: meta.id) {
                        do {
                            // A WAL that changed since deletion may hold more recent edits.
                            if fm.fileExists(atPath: dstWal.path) {
                                let expected = try item.snapshotSHA256 ?? Self.sha256FileHex(archivedWalURL)
                                guard try Self.sha256FileHex(dstWal) == expected else {
                                    return .failure(SFTrashError.duplicateIDBlocked)
                                }
                            } else {
                                try WebDavSyncClient.replaceFileAtomically(from: archivedWalURL, to: dstWal)
                            }
                        } catch {
                            return .failure(SFTrashError.snapshotWriteFailed(error.localizedDescription))
                        }
                    }
                    if let probData = archivedProblemsData,
                       let dstProb = library.problemFileURL(notebookId: meta.id) {
                        do {
                            if fm.fileExists(atPath: dstProb.path) {
                                guard try Data(contentsOf: dstProb) == probData else {
                                    return .failure(SFTrashError.duplicateIDBlocked)
                                }
                            } else {
                                try probData.write(to: dstProb, options: [.atomic])
                            }
                        } catch {
                            return .failure(SFTrashError.snapshotWriteFailed(error.localizedDescription))
                        }
                    }
                }

                guard library.insertRestoredNotebook(meta) else {
                    rollbackClonedArtifacts()
                    return .failure(SFTrashError.duplicateIDBlocked)
                }
            }

            tx.catalogCommitted = true
            tx.targetNotebookMeta = meta
            restoreMap[deleteID] = tx
            _ = saveRestoreTransactionsLocked(restoreMap)

            if let d = item.savedPaperDensity {
                defaults.set(d, forKey: "sf.paper.density.\(meta.id)")
            }
            if let h = item.savedHideGridInPdf {
                defaults.set(h, forKey: "sf.paper.hideGridInPdf.\(meta.id)")
            }

            let now = nowProvider().timeIntervalSince1970
            index.items[idx].lifecycle = .restored
            index.items[idx].notebookMeta = meta
            index.items[idx].updatedAtUTC = now
            if index.items[idx].syncState != .localOnly && index.items[idx].syncState != .restorePendingConfirm {
                index.items[idx].syncState = .pendingSync
                if !index.pendingLifecycleEvents.contains(where: { $0.deleteID == deleteID && $0.action == .restore }) {
                    index.pendingLifecycleEvents.append(SFShelfLifecycleEvent(
                        deleteID: deleteID,
                        action: .restore,
                        kind: .notebook,
                        notebookID: item.notebookID,
                        deviceID: deviceID,
                        lamportClock: Self.eventClock(now),
                        occurredAtUTC: now,
                        observedDeleteIDs: item.observedDeleteIDs,
                        title: meta.title,
                        accountScope: item.accountScope
                    ))
                }
            }
            guard saveIndexLocked() else { return .failure(SFTrashError.catalogUnavailable) }
            restoreMap.removeValue(forKey: deleteID)
            _ = saveRestoreTransactionsLocked(restoreMap)
            releaseRestoredArtifactsLocked(item)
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
        forceStandaloneNewNotebook: Bool = false,
        deviceID: String = "local-device",
        existingPageIndex: ((_ notebookID: String, _ pageID: String) -> Int?)? = nil,
        confirmDurabilityInParent: (() -> Bool)? = nil,
        commitToNewNotebook: ((_ meta: SFNotebookMeta, _ snapshot: String) -> Bool)? = nil,
        intoEngine: (_ item: SFTrashItem, _ snapshotJSON: String) -> Int?
    ) -> Result<SFPageRestoreOutcome, Error> {
        let result: Result<SFPageRestoreOutcome, Error> = transaction {
            guard let idx = index.items.firstIndex(where: { $0.deleteID == deleteID && $0.kind == .page }) else {
                return .failure(SFTrashError.notFound)
            }
            let item = index.items[idx]
            guard !isIndexReadOnlyDueToCorruption else { return .failure(SFTrashError.catalogUnavailable) }
            if item.lifecycle == .purged || index.purgedDeleteIDs.contains(deleteID) {
                return .failure(SFTrashError.conflictPurgedRemotely(deleteID: deleteID))
            }
            if library.isCatalogReadOnlyDueToCorruption {
                return .failure(SFTrashError.catalogUnavailable)
            }
            let activeBooks = library.loadNotebooks()
            guard !library.isCatalogReadOnlyDueToCorruption else { return .failure(SFTrashError.catalogUnavailable) }

            if item.lifecycle == .restored {
                let fallbackBookID = "nb-restored-\(Self.stableToken(from: deleteID))"
                if let standalone = activeBooks.first(where: { $0.id == fallbackBookID }) {
                    return .success(.restoredToNewNotebook(meta: standalone))
                }
                return .success(.restoredInParent(notebookID: item.notebookID, pageIndex: item.originalPageIndex))
            }
            guard var restoreMap = loadRestoreTransactionsLocked() else {
                return .failure(SFTrashError.catalogUnavailable)
            }
            if item.isExpired(now: nowProvider()) && !item.isProtectedRecoveryHold && restoreMap[deleteID] == nil {
                return .failure(SFTrashError.alreadyExpired)
            }
            guard let snapData = snapshotData(for: item),
                  let snapJSON = String(data: snapData, encoding: .utf8) else {
                return .failure(SFTrashError.snapshotCorrupted)
            }

            // If parent notebook is currently in Trash (and caller did not ask to save as standalone copy), prompt parent restore first (`T07`).
            if !forceStandaloneNewNotebook,
               let parentTrash = index.items.first(where: {
                   $0.kind == .notebook && $0.notebookID == item.notebookID && $0.lifecycle == .trashed
               }) {
                return .success(.needsParentRestore(parentDeleteID: parentTrash.deleteID, parentNotebookID: item.notebookID))
            }

            func finishRestore(at pageIndex: Int) -> Bool {
                guard let position = index.items.firstIndex(where: { $0.deleteID == deleteID && $0.lifecycle == .trashed }) else { return false }
                let now = nowProvider().timeIntervalSince1970
                index.items[position].lifecycle = .restored
                index.items[position].originalPageIndex = pageIndex
                index.items[position].purgeHoldReason = nil
                index.items[position].updatedAtUTC = now
                if item.syncState != .localOnly && item.syncState != .restorePendingConfirm {
                    index.items[position].syncState = .pendingSync
                    if !index.pendingLifecycleEvents.contains(where: { $0.deleteID == deleteID && $0.action == .restore }) {
                        index.pendingLifecycleEvents.append(SFShelfLifecycleEvent(
                            deleteID: deleteID, action: .restore, kind: .page, notebookID: item.notebookID,
                            pageID: item.pageID, deviceID: deviceID, lamportClock: Self.eventClock(now),
                            occurredAtUTC: now, observedDeleteIDs: item.observedDeleteIDs, title: item.title,
                            accountScope: item.accountScope))
                    }
                }
                guard saveIndexLocked() else { return false }
                restoreMap.removeValue(forKey: deleteID)
                _ = saveRestoreTransactionsLocked(restoreMap)
                releaseRestoredArtifactsLocked(item)
                return true
            }

            let parentExists = !forceStandaloneNewNotebook && activeBooks.contains(where: { $0.id == item.notebookID })
            if !parentExists {
                guard allowPurgedParentToNewBook || forceStandaloneNewNotebook else {
                    return .failure(SFTrashError.notFound)
                }
                var tx: SFRestoreTransaction
                if let prior = restoreMap[deleteID], prior.kind == .page, prior.clonedFromCollision {
                    tx = prior
                } else {
                    let newBookID = "nb-restored-\(Self.stableToken(from: deleteID))"
                    guard !activeBooks.contains(where: { $0.id == newBookID }),
                          !FileManager.default.fileExists(atPath: rootURL.appendingPathComponent("\(newBookID).sfwal").path)
                    else { return .failure(SFTrashError.duplicateIDBlocked) }
                    let recoveredMeta = SFNotebookMeta(
                        id: newBookID,
                        title: Self.deduplicatedTitle(item.subject.isEmpty ? "已恢复页面" : item.subject, existingTitles: Set(activeBooks.map(\.title))),
                        subject: "恢复页面"
                    )
                    tx = SFRestoreTransaction(
                        deleteID: deleteID,
                        kind: .page,
                        targetNotebookMeta: recoveredMeta,
                        clonedFromCollision: true,
                        restoredPageID: "pg-r-\(Self.stableToken(from: deleteID))",
                        restoredPageIndex: 0,
                        engineCommitted: false,
                        catalogCommitted: false,
                        deviceID: deviceID,
                        startedAtUTC: nowProvider().timeIntervalSince1970
                    )
                    restoreMap[deleteID] = tx
                    guard saveRestoreTransactionsLocked(restoreMap) else {
                        return .failure(SFTrashError.catalogUnavailable)
                    }
                }

                let recoveredMeta = tx.targetNotebookMeta
                let preparedSnap = Self.rewriteSnapshotPageID(snapJSON, to: tx.restoredPageID ?? "pg-r-\(Self.stableToken(from: deleteID))")
                let candidateWal = rootURL.appendingPathComponent("\(recoveredMeta.id).sfwal")
                if tx.engineCommitted {
                    guard let file = try? SFStorageFile.stampIfPresent(candidateWal), file.size >= 64 else {
                        return .failure(SFTrashError.engineCommitFailed)
                    }
                }
                if !tx.engineCommitted {
                    // An unknown or newly occupied WAL must never be deleted on retry.
                    guard !activeBooks.contains(where: { $0.id == recoveredMeta.id }),
                          !FileManager.default.fileExists(atPath: candidateWal.path) else {
                        return .failure(SFTrashError.duplicateIDBlocked)
                    }
                    if let commitToNewNotebook {
                        guard commitToNewNotebook(recoveredMeta, preparedSnap),
                              let file = try? SFStorageFile.stampIfPresent(candidateWal), file.size >= 64 else {
                            _ = SFStorageFile.removeIfPresent(candidateWal)
                            return .failure(SFTrashError.engineCommitFailed)
                        }
                    } else {
                        var target = item
                        target.notebookID = recoveredMeta.id
                        guard let inserted = intoEngine(target, preparedSnap), inserted >= 0 else {
                            _ = SFStorageFile.removeIfPresent(candidateWal)
                            return .failure(SFTrashError.engineCommitFailed)
                        }
                    }
                    tx.engineCommitted = true
                    restoreMap[deleteID] = tx
                    _ = saveRestoreTransactionsLocked(restoreMap)
                }

                if !activeBooks.contains(where: { $0.id == recoveredMeta.id }) {
                    guard library.insertRestoredNotebook(recoveredMeta) else {
                        return .failure(SFTrashError.catalogUnavailable)
                    }
                }
                tx.catalogCommitted = true
                restoreMap[deleteID] = tx
                _ = saveRestoreTransactionsLocked(restoreMap)

                guard finishRestore(at: 0) else { return .failure(SFTrashError.catalogUnavailable) }
                return .success(.restoredToNewNotebook(meta: recoveredMeta))
            }

            // Restoring into existing parent notebook (`P1-03` idempotency via deterministic restoredPageID).
            var tx: SFRestoreTransaction
            if let prior = restoreMap[deleteID], prior.kind == .page, !prior.clonedFromCollision {
                tx = prior
            } else {
                let targetPageID: String
                if !item.isProtectedRecoveryHold,
                   let origID = item.pageID,
                   WALNotebookStore.isSafeIdentifier(origID),
                   existingPageIndex?(item.notebookID, origID) == nil {
                    targetPageID = origID
                } else {
                    targetPageID = "pg-r-\(Self.stableToken(from: deleteID))"
                }
                let parentMeta = activeBooks.first(where: { $0.id == item.notebookID })
                    ?? SFNotebookMeta(id: item.notebookID, title: item.subject)
                tx = SFRestoreTransaction(
                    deleteID: deleteID,
                    kind: .page,
                    targetNotebookMeta: parentMeta,
                    clonedFromCollision: false,
                    restoredPageID: targetPageID,
                    restoredPageIndex: nil,
                    engineCommitted: false,
                    catalogCommitted: true,
                    deviceID: deviceID,
                    startedAtUTC: nowProvider().timeIntervalSince1970
                )
                restoreMap[deleteID] = tx
                guard saveRestoreTransactionsLocked(restoreMap) else {
                    return .failure(SFTrashError.catalogUnavailable)
                }
            }

            let targetPageID = tx.restoredPageID ?? "pg-r-\(Self.stableToken(from: deleteID))"
            let alreadyPresentIdx = existingPageIndex?(item.notebookID, targetPageID)
            let insertedIndex: Int
            if let alreadyPresentIdx {
                guard UInt32(exactly: alreadyPresentIdx) != nil, confirmDurabilityInParent?() ?? true else {
                    return .failure(SFTrashError.engineCommitFailed)
                }
                insertedIndex = alreadyPresentIdx
                tx.engineCommitted = true
                tx.restoredPageIndex = alreadyPresentIdx
                restoreMap[deleteID] = tx
                _ = saveRestoreTransactionsLocked(restoreMap)
            } else if existingPageIndex == nil, tx.engineCommitted, let recordedIdx = tx.restoredPageIndex {
                let wal = rootURL.appendingPathComponent("\(item.notebookID).sfwal")
                guard let file = try? SFStorageFile.stampIfPresent(wal), file.size >= 64,
                      confirmDurabilityInParent?() ?? true else {
                    return .failure(SFTrashError.engineCommitFailed)
                }
                insertedIndex = recordedIdx
            } else {
                let preparedSnap = (targetPageID == item.pageID) ? snapJSON : Self.rewriteSnapshotPageID(snapJSON, to: targetPageID)
                guard let idxInParent = intoEngine(item, preparedSnap), UInt32(exactly: idxInParent) != nil,
                      confirmDurabilityInParent?() ?? true else {
                    return .failure(SFTrashError.engineCommitFailed)
                }
                insertedIndex = idxInParent
                tx.engineCommitted = true
                tx.restoredPageIndex = idxInParent
                restoreMap[deleteID] = tx
                _ = saveRestoreTransactionsLocked(restoreMap)
            }

            guard finishRestore(at: insertedIndex) else { return .failure(SFTrashError.catalogUnavailable) }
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
        for item in index.items where item.deleteID != excludingDeleteID && (item.lifecycle == .trashed || item.syncState == .pendingPurge) {
            refs.formUnion(item.referencedBlobHashes)
            if let cover = item.notebookMeta?.customCoverImageName { refs.insert(cover) }
        }
        return refs
    }

    // Release local recovery files only after both the restore and the index are durable.
    // A remote restore event alone does not prove the page WAL has arrived.
    private func releaseRestoredArtifactsLocked(_ item: SFTrashItem) {
        for name in [item.snapshotFileName, item.problemsSnapshotFileName].compactMap({ $0 }) {
            _ = removeTrashArtifactEnsuringAbsentLocked(snapshotsDir.appendingPathComponent(name))
        }
        if let thumb = item.thumbnailFileName {
            _ = removeTrashArtifactEnsuringAbsentLocked(thumbsDir.appendingPathComponent(thumb))
        }
    }

    private func removeTrashArtifactEnsuringAbsentLocked(_ url: URL) -> Bool {
        SFStorageFile.isDirectory(trashDir) && SFStorageFile.isDirectory(url.deletingLastPathComponent()) &&
        SFStorageFile.removeIfPresent(url)
    }

    private func performPhysicalCleanupLocked(
        for item: SFTrashItem,
        library: NotebookLibraryStore,
        extraPreservedBlobs: Set<String> = []
    ) -> Bool {
        var allClean = true
        let preserved = referencedBlobsLocked(
            library: library,
            excludingDeleteID: item.deleteID,
            extraPreservedBlobs: extraPreservedBlobs
        )
        if item.kind == .notebook {
            let activeHasSameID = library.loadNotebooks().contains(where: { $0.id == item.notebookID })
            let otherTrashedSameID = index.items.contains(where: {
                $0.kind == .notebook && $0.notebookID == item.notebookID && $0.deleteID != item.deleteID && $0.lifecycle == .trashed
            })
            guard !library.isCatalogReadOnlyDueToCorruption else { return false }
            if !activeHasSameID && !otherTrashedSameID {
                if !library.permanentlyPurgeNotebookFiles(
                    id: item.notebookID,
                    preservingSharedBlobs: preserved,
                    customCoverFileName: item.notebookMeta?.customCoverImageName
                ) {
                    allClean = false
                }
            }
        }
        for name in [item.snapshotFileName, item.problemsSnapshotFileName].compactMap({ $0 }) {
            if Self.validArtifactName(name) {
                if !removeTrashArtifactEnsuringAbsentLocked(snapshotsDir.appendingPathComponent(name)) {
                    allClean = false
                }
            }
        }
        if let thumb = item.thumbnailFileName, !thumb.contains("/"), !thumb.contains("..") {
            if !removeTrashArtifactEnsuringAbsentLocked(thumbsDir.appendingPathComponent(thumb)) {
                allClean = false
            }
        }
        return allClean
    }

    /// Retries any `.purged` records whose physical file deletion was interrupted or failed (`P1-06`).
    @discardableResult
    public func retryPendingPhysicalCleanups(
        library: NotebookLibraryStore,
        extraPreservedBlobs: Set<String> = []
    ) -> Int {
        transaction {
            guard !isIndexReadOnlyDueToCorruption else { return 0 }
            var completed = 0
            for idx in index.items.indices {
                let item = index.items[idx]
                guard item.lifecycle == .purged,
                      item.syncState != .pendingPurge,
                      item.physicalCleanupPending == true else { continue }
                if performPhysicalCleanupLocked(for: item, library: library, extraPreservedBlobs: extraPreservedBlobs) {
                    index.items[idx].physicalCleanupPending = false
                    completed += 1
                }
            }
            if completed > 0 && !saveIndexLocked() { return 0 }
            return completed
        }
    }

    @discardableResult
    public func permanentlyDelete(
        deleteID: String,
        library: NotebookLibraryStore,
        isRemotePurgeCommitted: Bool = false,
        confirmedAccountScope: String? = nil,
        deviceID: String = "local-device",
        extraPreservedBlobs: Set<String> = []
    ) -> Result<Void, Error> {
        let result: Result<Void, Error> = transaction {
            guard let idx = index.items.firstIndex(where: { $0.deleteID == deleteID }) else {
                return .failure(SFTrashError.notFound)
            }
            let item = index.items[idx]
            guard var restoreMap = loadRestoreTransactionsLocked() else { return .failure(SFTrashError.catalogUnavailable) }
            let isRetryOfPendingCleanup = (item.lifecycle == .purged && item.syncState != .pendingPurge && item.physicalCleanupPending == true)
            guard !isIndexReadOnlyDueToCorruption,
                  item.lifecycle == .trashed || (item.syncState == .pendingPurge && isRemotePurgeCommitted) || isRetryOfPendingCleanup else {
                return .failure(SFTrashError.notFound)
            }
            // Only an acknowledgment from the item's own accountScope may authorize physical purge.
            if item.syncState != .localOnly && item.syncState != .restorePendingConfirm && isRemotePurgeCommitted {
                guard let confirmedAccountScope, item.accountScope == confirmedAccountScope,
                      !item.accountScope.isEmpty, item.accountScope != "local",
                      item.syncState == .pendingPurge,
                      !index.pendingLifecycleEvents.contains(where: { $0.deleteID == deleteID && $0.action == .purge }) else {
                    return .failure(SFTrashError.catalogUnavailable)
                }
            }
            if item.kind == .notebook && !isRetryOfPendingCleanup {
                let books = library.loadNotebooks()
                guard !library.isCatalogReadOnlyDueToCorruption,
                      !index.items.contains(where: { $0.kind == .notebook && $0.notebookID == item.notebookID && $0.deleteID != deleteID && $0.lifecycle == .trashed }) else {
                    return .failure(SFTrashError.catalogUnavailable)
                }
                // If an active book already re-occupied the same ID, only delete this generation's snapshots (`performPhysicalCleanupLocked` guards live WAL).
                if books.contains(where: { $0.id == item.notebookID }) && item.snapshotFileName == nil {
                    return .failure(SFTrashError.catalogUnavailable)
                }
            }
            let now = nowProvider().timeIntervalSince1970
            index.items[idx].lifecycle = .purged
            index.items[idx].updatedAtUTC = now
            index.purgedDeleteIDs.insert(deleteID)

            // Retain the restore receipt until the purge marker itself is durable.
            func finishPurgeIntent() {
                if restoreMap.removeValue(forKey: deleteID) != nil {
                    _ = saveRestoreTransactionsLocked(restoreMap)
                }
            }

            let isLocalOnlyItem = (item.syncState == .localOnly || item.syncState == .restorePendingConfirm)
            if !isLocalOnlyItem && item.syncState != .pendingPurge && !isRetryOfPendingCleanup {
                index.pendingLifecycleEvents.append(SFShelfLifecycleEvent(
                    deleteID: deleteID,
                    action: .purge,
                    kind: item.kind,
                    notebookID: item.notebookID,
                    pageID: item.pageID,
                    deviceID: deviceID,
                    lamportClock: Self.eventClock(now),
                    occurredAtUTC: now,
                    observedDeleteIDs: item.observedDeleteIDs,
                    title: item.title,
                    accountScope: item.accountScope
                ))
            }

            // Defer physical file removal if synced item hasn't committed its purge tombstone remotely yet.
            if !isLocalOnlyItem && !isRemotePurgeCommitted && !isRetryOfPendingCleanup {
                index.items[idx].syncState = .pendingPurge
                index.items[idx].purgeHoldReason = "等待远端同步确认清除标记"
                index.items[idx].physicalCleanupPending = true
                guard saveIndexLocked() else { return .failure(SFTrashError.catalogUnavailable) }
                finishPurgeIntent()
                return .success(Void())
            }

            // Two-phase physical purge (`P1-06`): commit `physicalCleanupPending = true` first,
            // then mark `false` only after all files are confirmed removed or absent.
            index.items[idx].syncState = isLocalOnlyItem ? .localOnly : .synced
            index.items[idx].purgeHoldReason = nil
            index.items[idx].physicalCleanupPending = true
            guard saveIndexLocked() else { return .failure(SFTrashError.catalogUnavailable) }

            finishPurgeIntent()
            if performPhysicalCleanupLocked(
                for: index.items[idx],
                library: library,
                extraPreservedBlobs: extraPreservedBlobs
            ) {
                index.items[idx].physicalCleanupPending = false
                _ = saveIndexLocked()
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
            return .failure(clockAnomalyDetected ? SFTrashError.clockAnomalyPaused : SFTrashError.catalogUnavailable)
        }
        let now = nowProvider()
        let candidates = transaction { () -> [SFTrashItem]? in
            guard !isIndexReadOnlyDueToCorruption, let restoring = loadRestoreTransactionsLocked() else { return nil }
            return index.items.filter {
                $0.lifecycle == .trashed && !$0.isProtectedRecoveryHold && $0.purgeHoldReason == nil &&
                $0.isExpired(now: now) && restoring[$0.deleteID] == nil
            }
        }
        guard let candidates else { return .failure(SFTrashError.catalogUnavailable) }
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
        _ = retryPendingPhysicalCleanups(library: library, extraPreservedBlobs: extraPreservedBlobs)
        return .success(purged)
    }

    // MARK: - Remote Lifecycle Conflict Resolution (`S06`, `S07`, `S08`, `S09`)

    public func applyRemoteLifecycleEvent(
        _ event: SFShelfLifecycleEvent,
        accountScope: String = "local",
        library: NotebookLibraryStore
    ) {
        _ = applyRemoteLifecycleEventChecked(event, accountScope: accountScope, library: library)
    }

    /// Idempotent replays and superseded actions are successful no-ops. Persistence
    /// failures must stop the sync cycle before an ordinary content upload.
    func applyRemoteLifecycleEventChecked(
        _ event: SFShelfLifecycleEvent,
        accountScope: String,
        library: NotebookLibraryStore
    ) -> Bool {
        var changed = false
        let success = transaction { () -> Bool in
            guard !isIndexReadOnlyDueToCorruption,
                  WALNotebookStore.isSafeIdentifier(event.notebookID),
                  WALNotebookStore.isSafeIdentifier(event.deleteID),
                  WALNotebookStore.isSafeIdentifier(event.eventID),
                  (event.kind == .notebook ? event.pageID == nil : event.pageID.map(WALNotebookStore.isSafeIdentifier) == true)
            else { return false }
            let effectiveScope = event.accountScope ?? accountScope
            if let evScope = event.accountScope, !accountScope.isEmpty, accountScope != "local", evScope != accountScope {
                return false
            }
            var wroteIntent = false
            let known = index.items.first { $0.deleteID == event.deleteID }
            if let known {
                if known.kind != event.kind || known.notebookID != event.notebookID || known.pageID != event.pageID {
                    return false
                }
                if known.accountScope != effectiveScope {
                    return false
                }
            }
            if index.appliedEvents?.contains(event.eventID) == true { return known != nil || index.purgedDeleteIDs.contains(event.deleteID) }
            switch event.action {
            case .softDelete:
                if known != nil || index.purgedDeleteIDs.contains(event.deleteID) {
                    return true
                }
                if event.kind == .notebook {
                    let hidden = library.loadNotebooks().first { $0.id == event.notebookID }
                    guard !library.isCatalogReadOnlyDueToCorruption else { return false }
                    let mergedObserved = Array(Set(event.observedDeleteIDs + [event.deleteID])).sorted()
                    let item = SFTrashItem(
                        deleteID: event.deleteID,
                        kind: .notebook,
                        lifecycle: .trashed,
                        accountScope: effectiveScope,
                        notebookID: event.notebookID,
                        title: hidden?.title ?? event.title,
                        subject: hidden?.subject ?? "",
                        deletedAtUTC: event.occurredAtUTC,
                        expiresAtUTC: event.expiresAtUTC ?? (event.occurredAtUTC + SFTrashItem.retentionSeconds),
                        syncState: .synced,
                        observedDeleteIDs: mergedObserved,
                        notebookMeta: hidden,
                        updatedAtUTC: event.occurredAtUTC
                    )
                    if hidden != nil {
                        do {
                            try writeIntentLocked(SFTrashIntent(deleteID: event.deleteID, phase: .softDeletingNotebook,
                                notebookID: event.notebookID, pageID: nil, snapshotFileName: nil,
                                createdAtUTC: event.occurredAtUTC, item: item, deviceID: event.deviceID))
                        } catch { return false }
                        guard library.hideNotebookFromCatalog(id: event.notebookID) != nil else {
                            clearIntentLocked()
                            return false
                        }
                        wroteIntent = true
                    }
                    index.items.append(item)
                } else {
                    // The page content itself is applied by the WAL merge.
                    let mergedObserved = Array(Set(event.observedDeleteIDs + [event.deleteID])).sorted()
                    index.items.append(SFTrashItem(deleteID: event.deleteID, kind: .page,
                        accountScope: effectiveScope,
                        notebookID: event.notebookID, pageID: event.pageID, title: event.title,
                        deletedAtUTC: event.occurredAtUTC, expiresAtUTC: event.expiresAtUTC,
                        syncState: .synced, observedDeleteIDs: mergedObserved))
                }

            case .restore:
                // Rule V30 §3.4: Purge ALWAYS beats concurrent restore on the same deleteID.
                if index.purgedDeleteIDs.contains(event.deleteID) {
                    return true
                }
                let observedSet = Set(event.observedDeleteIDs).union([event.deleteID])
                // Rule V30 §3.4 (`S07`): An older restore MUST NOT cancel a newer unobserved delete on the same notebook/page.
                let newerUnobservedDeletes = index.items.filter {
                    $0.kind == event.kind &&
                    $0.notebookID == event.notebookID &&
                    $0.pageID == event.pageID &&
                    $0.lifecycle == .trashed &&
                    !observedSet.contains($0.deleteID)
                }
                if !newerUnobservedDeletes.isEmpty {
                    return true
                }
                if let idx = index.items.firstIndex(where: { $0.deleteID == event.deleteID }),
                   index.items[idx].lifecycle != .purged {
                    var restoredMeta: SFNotebookMeta? = index.items[idx].notebookMeta
                    // Consistently reconcile all observed prior `.trashed` generations on the same target (`P1-12`).
                    for i in index.items.indices where
                        index.items[i].accountScope == effectiveScope &&
                        index.items[i].kind == event.kind &&
                        index.items[i].notebookID == event.notebookID &&
                        index.items[i].pageID == event.pageID &&
                        index.items[i].lifecycle == .trashed &&
                        observedSet.contains(index.items[i].deleteID) &&
                        !index.purgedDeleteIDs.contains(index.items[i].deleteID) {
                        if restoredMeta == nil {
                            restoredMeta = index.items[i].notebookMeta
                        }
                        index.items[i].lifecycle = .restored
                        index.items[i].syncState = .synced
                        index.items[i].updatedAtUTC = max(index.items[i].updatedAtUTC, event.occurredAtUTC)
                    }
                    index.items[idx].lifecycle = .restored
                    index.items[idx].syncState = .synced
                    index.items[idx].updatedAtUTC = event.occurredAtUTC
                    if index.items[idx].kind == .notebook {
                        let meta = restoredMeta ?? SFNotebookMeta(
                            id: event.notebookID,
                            title: event.title.isEmpty ? index.items[idx].title : event.title,
                            subject: index.items[idx].subject.isEmpty ? "数学" : index.items[idx].subject
                        )
                        let active = library.loadNotebooks()
                        guard !library.isCatalogReadOnlyDueToCorruption else { generation = nil; return false }
                        if !active.contains(where: { $0.id == meta.id }),
                           !library.insertRestoredNotebook(meta) { generation = nil; return false }
                    }
                } else { return false }

            case .purge:
                guard known?.lifecycle != .restored else { return true }
                index.purgedDeleteIDs.insert(event.deleteID)
                if let idx = index.items.firstIndex(where: { $0.deleteID == event.deleteID }) {
                    index.items[idx].lifecycle = .purged
                    index.items[idx].syncState = .synced
                    index.items[idx].purgeHoldReason = nil
                    index.items[idx].physicalCleanupPending = true
                    index.items[idx].updatedAtUTC = event.occurredAtUTC
                } else if event.kind == .notebook {
                    // No matching local delete generation: retain the WAL for reconciliation.
                    guard !library.loadNotebooks().contains(where: { $0.id == event.notebookID }),
                          !library.isCatalogReadOnlyDueToCorruption else { generation = nil; return false }
                    let tomb = SFTrashItem(
                        deleteID: event.deleteID,
                        kind: .notebook,
                        lifecycle: .purged,
                        accountScope: effectiveScope,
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
            guard saveIndexLocked() else { return false }
            changed = true
            if wroteIntent { clearIntentLocked() }
            if event.action == .purge,
               let purgedIdx = index.items.firstIndex(where: { $0.deleteID == event.deleteID }),
               index.items[purgedIdx].physicalCleanupPending == true {
                if performPhysicalCleanupLocked(for: index.items[purgedIdx], library: library) {
                    index.items[purgedIdx].physicalCleanupPending = false
                    _ = saveIndexLocked()
                }
            }
            return true
        }
        if changed { postDidChange() }
        return success
    }
}
