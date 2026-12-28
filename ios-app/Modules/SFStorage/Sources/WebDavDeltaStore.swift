import Foundation
import CryptoKit
import SFModel
import CSampiFolioCore

/// Scopes cursors, heads, and caches strictly by `(endpoint, rootPath, username)` (V30 §4.1, `S13`).
public struct SFSyncAccountScope: Codable, Equatable, Hashable {
    public let endpointString: String
    public let username: String
    public let scopeKey: String

    private static func normalizedEndpointKey(_ raw: String) -> String {
        var trimmed = raw
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(),
              let host = parts.host, !host.isEmpty else { return trimmed }
        parts.scheme = scheme
        parts.host = host.lowercased()
        if (scheme == "http" && parts.port == 80) || (scheme == "https" && parts.port == 443) {
            parts.port = nil
        }
        return parts.string ?? trimmed
    }

    public init(endpoint: URL, username: String) {
        let normEndpoint = Self.normalizedEndpointKey(endpoint.absoluteString)
        let normUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.endpointString = normEndpoint
        self.username = normUser
        let raw = "\(normEndpoint)|\(normUser)"
        self.scopeKey = SHA256.hash(data: Data(raw.utf8))
            .prefix(12)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

public struct SFRemoteDeviceCursor: Codable, Equatable {
    public var epoch: Int
    public var appliedSeq: Int
    public var lastBatchSHA256: String

    public init(epoch: Int = 1, appliedSeq: Int = 0, lastBatchSHA256: String = "") {
        self.epoch = epoch
        self.appliedSeq = appliedSeq
        self.lastBatchSHA256 = lastBatchSHA256
    }
}

public struct SFSyncBookCursor: Codable, Equatable {
    public var epoch: Int = 1
    public var uploadAckSeq: Int = 0
    public var uploadAckClock: UInt64 = 0
    public var uploadAckOpSeq: UInt64 = 0
    public var uploadLastBatchSHA256: String = ""
    public var uploadHeadETag: String? = nil
    public var remoteDevices: [String: SFRemoteDeviceCursor] = [:]

    // Durable receipt for the immutable batch, before publishing its head.
    struct PendingUpload: Codable, Equatable {
        let hash: String
        let clock: UInt64
        let opSeq: UInt64
    }
    var pendingUpload: PendingUpload?
    /// Referenced remote content-addressed blobs still awaiting verified local persistence (`P1-11`).
    public var pendingBlobHashes: [String]?

    public init() {}
}

/// Explicit durability & compatibility proof returned by `mergeRemoteDeltaConfirmed` (`P1-10`).
public enum SFDeltaMergeOutcome: Equatable, Sendable {
    case persisted(appliedCount: Int)
    case alreadyPresent
    case retryNeeded(String)
    case incompatible(String)
}

/// Immutable per-device incremental batch written under `sync-v1/books/<bookID>/devices/<devID>/`.
public struct SFDeltaBatchEnvelope: Codable, Equatable {
    public let formatVersion: Int
    public let accountScopeKey: String
    public let notebookID: String
    public let deviceID: String
    public let epoch: Int
    public let seq: Int
    public let prevBatchSHA256: String
    public let walDeltaBase64: String
    public let walByteLength: Int
    public let walSHA256: String
    public let logicalRecordCount: Int
    public let blobHashes: [String]
    public let createdAtUTC: TimeInterval

    public init(
        formatVersion: Int = 1,
        accountScopeKey: String,
        notebookID: String,
        deviceID: String,
        epoch: Int,
        seq: Int,
        prevBatchSHA256: String,
        walDeltaBase64: String,
        walByteLength: Int,
        walSHA256: String,
        logicalRecordCount: Int,
        blobHashes: [String],
        createdAtUTC: TimeInterval
    ) {
        self.formatVersion = formatVersion
        self.accountScopeKey = accountScopeKey
        self.notebookID = notebookID
        self.deviceID = deviceID
        self.epoch = epoch
        self.seq = seq
        self.prevBatchSHA256 = prevBatchSHA256
        self.walDeltaBase64 = walDeltaBase64
        self.walByteLength = walByteLength
        self.walSHA256 = walSHA256
        self.logicalRecordCount = logicalRecordCount
        self.blobHashes = blobHashes
        self.createdAtUTC = createdAtUTC
    }
}

public struct SFDeviceHead: Codable, Equatable {
    public let formatVersion: Int
    public let accountScopeKey: String
    public let notebookID: String
    public let deviceID: String
    public let epoch: Int
    public let latestSeq: Int
    public let latestBatchSHA256: String
    public let updatedAtUTC: TimeInterval

    public init(
        formatVersion: Int = 1,
        accountScopeKey: String,
        notebookID: String,
        deviceID: String,
        epoch: Int,
        latestSeq: Int,
        latestBatchSHA256: String,
        updatedAtUTC: TimeInterval
    ) {
        self.formatVersion = formatVersion
        self.accountScopeKey = accountScopeKey
        self.notebookID = notebookID
        self.deviceID = deviceID
        self.epoch = epoch
        self.latestSeq = latestSeq
        self.latestBatchSHA256 = latestBatchSHA256
        self.updatedAtUTC = updatedAtUTC
    }
}

public struct SFShelfEventsHead: Codable, Equatable {
    public let formatVersion: Int
    public let accountScopeKey: String
    public let deviceID: String
    public let events: [SFShelfLifecycleEvent]
    public let updatedAtUTC: TimeInterval
}

public enum SFSyncErrorKind: String, Equatable {
    case auth
    case storageFull
    case storage
    case corrupt
    case network
    case gapDetected
    case capabilityDowngraded
}

public enum SFSyncPhase: Equatable {
    case offline
    case syncing
    case synced
    case needsAttention(SFSyncErrorKind, String)
}

public struct SFSyncStatusSnapshot: Equatable {
    public var phase: SFSyncPhase
    public var lastSuccessAt: Date?
    public var pendingCount: Int
    public var uploadedBytes: Int
    public var downloadedBytes: Int
    public var logicalRecordsApplied: Int
    public var logicalRecordsUploaded: Int
    public var blobsUploaded: Int
    public var blobsDownloaded: Int
    public var conditionalWriteSupported: Bool

    public init(
        phase: SFSyncPhase = .offline,
        lastSuccessAt: Date? = nil,
        pendingCount: Int = 0,
        uploadedBytes: Int = 0,
        downloadedBytes: Int = 0,
        logicalRecordsApplied: Int = 0,
        logicalRecordsUploaded: Int = 0,
        blobsUploaded: Int = 0,
        blobsDownloaded: Int = 0,
        conditionalWriteSupported: Bool = true
    ) {
        self.phase = phase
        self.lastSuccessAt = lastSuccessAt
        self.pendingCount = pendingCount
        self.uploadedBytes = uploadedBytes
        self.downloadedBytes = downloadedBytes
        self.logicalRecordsApplied = logicalRecordsApplied
        self.logicalRecordsUploaded = logicalRecordsUploaded
        self.blobsUploaded = blobsUploaded
        self.blobsDownloaded = blobsDownloaded
        self.conditionalWriteSupported = conditionalWriteSupported
    }
}

public final class SFSyncCursorStore {
    private let baseDir: URL
    private let transactions = SFStorageTransactions.shared

    public init(rootURL: URL) {
        self.baseDir = rootURL.appendingPathComponent("sync-cursors", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
    }

    private func fileURL(scope: SFSyncAccountScope, notebookID: String) -> URL? {
        guard SFStorageFile.isDirectory(baseDir), WALNotebookStore.isSafeIdentifier(scope.scopeKey),
              WALNotebookStore.isSafeIdentifier(notebookID) else { return nil }
        let dir = baseDir.appendingPathComponent(scope.scopeKey, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard SFStorageFile.isDirectory(dir) else { return nil }
        return dir.appendingPathComponent("\(notebookID).json")
    }

    public func load(scope: SFSyncAccountScope, notebookID: String) -> SFSyncBookCursor {
        loadChecked(scope: scope, notebookID: notebookID) ?? SFSyncBookCursor()
    }

    fileprivate func loadChecked(scope: SFSyncAccountScope, notebookID: String) -> SFSyncBookCursor? {
        transactions.lock.withLock {
            guard let url = fileURL(scope: scope, notebookID: notebookID) else { return nil }
            do {
                guard try SFStorageFile.stampIfPresent(url) != nil else { return SFSyncBookCursor() }
                let data = try Data(contentsOf: url)
                let cursor = try JSONDecoder().decode(SFSyncBookCursor.self, from: data)
                guard Self.isValid(cursor) else { throw URLError(.cannotDecodeRawData) }
                return cursor
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return SFSyncBookCursor()
            } catch {
                preserveCorruptBackup(at: url)
                return nil
            }
        }
    }

    static func isValid(_ cursor: SFSyncBookCursor) -> Bool {
        func validChain(_ seq: Int, _ hash: String) -> Bool {
            seq == 0 ? hash.isEmpty : (seq > 0 && seq < Int.max && SFMediaBlobStore.isValidHash(hash))
        }
        guard cursor.epoch > 0, validChain(cursor.uploadAckSeq, cursor.uploadLastBatchSHA256),
              (cursor.pendingBlobHashes ?? []).allSatisfy({ SFMediaBlobStore.isValidHash($0.lowercased()) }) else { return false }
        if let pending = cursor.pendingUpload {
            guard SFMediaBlobStore.isValidHash(pending.hash),
                  (pending.clock, pending.opSeq) > (cursor.uploadAckClock, cursor.uploadAckOpSeq) else { return false }
        }
        return cursor.remoteDevices.allSatisfy { key, remote in
            WALNotebookStore.isSafeIdentifier(key) && remote.epoch > 0 &&
            validChain(remote.appliedSeq, remote.lastBatchSHA256)
        }
    }

    private func preserveCorruptBackup(at url: URL) {
        let backupURL = URL(fileURLWithPath: url.path + ".corrupt-backup")
        if (try? SFStorageFile.stampIfPresent(url)) != nil, !FileManager.default.fileExists(atPath: backupURL.path) {
            try? FileManager.default.copyItem(at: url, to: backupURL)
        }
    }

    @discardableResult
    public func save(_ cursor: SFSyncBookCursor, scope: SFSyncAccountScope, notebookID: String) -> Bool {
        transactions.lock.withLock {
            do {
                guard Self.isValid(cursor), let url = fileURL(scope: scope, notebookID: notebookID),
                      loadChecked(scope: scope, notebookID: notebookID) != nil else { return false }
                let data = try JSONEncoder().encode(cursor)
                try data.write(to: url, options: [.atomic])
                transactions.mediaGeneration &+= 1
                return true
            } catch {
                NSLog("SFSyncCursorStore: save failed: %@", error.localizedDescription)
                return false
            }
        }
    }

    public func enabledNotebookIDs(scope: SFSyncAccountScope) -> Set<String> {
        transactions.lock.withLock {
            guard SFStorageFile.isDirectory(baseDir), WALNotebookStore.isSafeIdentifier(scope.scopeKey) else { return [] }
            let url = baseDir.appendingPathComponent("enabled-\(scope.scopeKey).json")
            guard let data = try? Data(contentsOf: url),
                  let arr = try? JSONDecoder().decode([String].self, from: data) else {
                return []
            }
            return Set(arr.filter(WALNotebookStore.isSafeIdentifier))
        }
    }

    public func setNotebookEnabled(_ enabled: Bool, notebookID: String, scope: SFSyncAccountScope) {
        transactions.lock.withLock {
            let url = baseDir.appendingPathComponent("enabled-\(scope.scopeKey).json")
            guard SFStorageFile.isDirectory(baseDir), WALNotebookStore.isSafeIdentifier(scope.scopeKey),
                  WALNotebookStore.isSafeIdentifier(notebookID) else { return }
            var current: Set<String>
            do {
                current = Set(try JSONDecoder().decode([String].self, from: Data(contentsOf: url)))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                current = []
            } catch {
                preserveCorruptBackup(at: url)
                return
            }
            if enabled { current.insert(notebookID) } else { current.remove(notebookID) }
            if let out = try? JSONEncoder().encode(Array(current).sorted()) {
                try? out.write(to: url, options: [.atomic])
            }
        }
    }
}

/// Coordinates single-flight incremental WebDAV `sync-v1` synchronization without touching
/// the legacy `notebooks/<id>/wal/<dev>.sfwal` full-file backup path (V30 §4).
public final class SFWebDavSyncCoordinator {
    public let cursorStore: SFSyncCursorStore
    public let blobsDir: URL
    private final class Flights: @unchecked Sendable {
        let lock = NSLock()
        var keys = Set<String>()
    }
    private static let flights = Flights()
    private let statusLock = NSLock()
    private var storedStatus = SFSyncStatusSnapshot()
    public private(set) var lastStatus: SFSyncStatusSnapshot {
        get { statusLock.withLock { storedStatus } }
        set { statusLock.withLock { storedStatus = newValue } }
    }
    private let mediaStore: SFMediaBlobStore

    public init(rootURL: URL) {
        self.cursorStore = SFSyncCursorStore(rootURL: rootURL)
        self.mediaStore = SFMediaBlobStore(rootURL: rootURL)
        self.blobsDir = rootURL.appendingPathComponent("sync-blobs", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.blobsDir, withIntermediateDirectories: true)
    }

    public func localSyncedBlobURL(sha256: String) -> URL? {
        mediaStore.blobURL(for: sha256)
    }

    public func localSyncedBlobData(sha256: String) -> Data? {
        mediaStore.load(hash: sha256, verifyChecksum: true)
    }

    /// Causally merges per-device lifecycle streams while preserving each device's internal sequence
    /// and respecting `observedDeleteIDs` dependencies across devices (`P1-12`).
    public static func causallyOrderedLifecycleEvents(
        from perDeviceStreams: [[SFShelfLifecycleEvent]]
    ) -> [SFShelfLifecycleEvent] {
        let nonEmpty = perDeviceStreams.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return [] }

        var availableSoftDeletes = Set<String>()
        for stream in nonEmpty {
            for ev in stream where ev.action == .softDelete {
                availableSoftDeletes.insert(ev.deleteID)
            }
        }

        var emittedSoftDeletes = Set<String>()
        var cursors = Array(repeating: 0, count: nonEmpty.count)
        let total = nonEmpty.reduce(0) { $0 + $1.count }
        var result: [SFShelfLifecycleEvent] = []
        result.reserveCapacity(total)

        func actionRank(_ action: SFShelfLifecycleEvent.Action) -> Int {
            switch action {
            case .softDelete: return 0
            case .purge: return 1
            case .restore: return 2
            }
        }

        func isReady(_ ev: SFShelfLifecycleEvent) -> Bool {
            if ev.action != .softDelete && availableSoftDeletes.contains(ev.deleteID) && !emittedSoftDeletes.contains(ev.deleteID) {
                return false
            }
            for dep in ev.observedDeleteIDs where dep != ev.deleteID {
                if availableSoftDeletes.contains(dep) && !emittedSoftDeletes.contains(dep) {
                    return false
                }
            }
            return true
        }

        while result.count < total {
            var bestStream: Int? = nil
            for sIdx in nonEmpty.indices where cursors[sIdx] < nonEmpty[sIdx].count {
                let candidate = nonEmpty[sIdx][cursors[sIdx]]
                guard isReady(candidate) else { continue }
                if let currentBest = bestStream {
                    let bestEv = nonEmpty[currentBest][cursors[currentBest]]
                    let lhs = (candidate.lamportClock, candidate.occurredAtUTC, actionRank(candidate.action), candidate.deviceID, candidate.eventID)
                    let rhs = (bestEv.lamportClock, bestEv.occurredAtUTC, actionRank(bestEv.action), bestEv.deviceID, bestEv.eventID)
                    if lhs < rhs {
                        bestStream = sIdx
                    }
                } else {
                    bestStream = sIdx
                }
            }
            // Cycle fallback: advance the earliest head event by Lamport clock so progress never stalls.
            if bestStream == nil {
                for sIdx in nonEmpty.indices where cursors[sIdx] < nonEmpty[sIdx].count {
                    if let currentBest = bestStream {
                        let c = nonEmpty[sIdx][cursors[sIdx]]
                        let b = nonEmpty[currentBest][cursors[currentBest]]
                        if (c.lamportClock, c.occurredAtUTC, actionRank(c.action)) < (b.lamportClock, b.occurredAtUTC, actionRank(b.action)) {
                            bestStream = sIdx
                        }
                    } else {
                        bestStream = sIdx
                    }
                }
            }
            guard let chosen = bestStream else { break }
            let ev = nonEmpty[chosen][cursors[chosen]]
            cursors[chosen] += 1
            if ev.action == .softDelete {
                emittedSoftDeletes.insert(ev.deleteID)
            }
            result.append(ev)
        }
        return result
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func classifyHTTP(_ code: Int) -> (SFSyncErrorKind, String) {
        switch code {
        case 401, 403: return (.auth, "认证失败（HTTP \(code)），请核对 WebDAV 用户名/密码")
        case 507: return (.storageFull, "远端存储空间不足（HTTP 507）")
        default: return (.network, "服务器响应异常（HTTP \(code)）")
        }
    }

    public func synchronizeBook(
        notebookID: String,
        deviceID: UUID,
        scope: SFSyncAccountScope,
        transport: WebDavTransport,
        username: String?,
        password: String?,
        trashStore: TrashStore,
        library: NotebookLibraryStore,
        exportLocalDelta: (_ deviceBytes: [UInt8], _ afterClock: UInt64, _ afterSeq: UInt64) async -> (data: Data, lastClock: UInt64, lastSeq: UInt64, recordCount: Int),
        mergeRemoteDelta: (_ data: Data) async throws -> Int,
        localBlobsToUpload: [String: Data] = [:],
        hasLocalBlob: ((_ sha256: String) -> Bool)? = nil,
        storeRemoteBlob: ((_ sha256: String, _ data: Data) throws -> Bool)? = nil,
        nowProvider: () -> Date = { Date() }
    ) async -> SFSyncStatusSnapshot {
        await synchronizeBook(
            notebookID: notebookID,
            deviceID: deviceID,
            scope: scope,
            transport: transport,
            username: username,
            password: password,
            trashStore: trashStore,
            library: library,
            exportLocalDelta: exportLocalDelta,
            mergeRemoteDeltaConfirmed: { data in
                let applied = try await mergeRemoteDelta(data)
                guard applied >= 0 else { return .retryNeeded("合并未确认") }
                return applied > 0 ? .persisted(appliedCount: applied) : .alreadyPresent
            },
            localBlobsToUpload: localBlobsToUpload,
            hasLocalBlob: hasLocalBlob,
            storeRemoteBlob: storeRemoteBlob,
            nowProvider: nowProvider
        )
    }

    /// Executes one full bidirectional incremental cycle strictly following V30 §4.2 with durability
    /// confirmation (`P1-10`), referenced blob recovery (`P1-11`), and causal lifecycle merge (`P1-12`).
    public func synchronizeBook(
        notebookID: String,
        deviceID: UUID,
        scope: SFSyncAccountScope,
        transport: WebDavTransport,
        username: String?,
        password: String?,
        trashStore: TrashStore,
        library: NotebookLibraryStore,
        exportLocalDelta: (_ deviceBytes: [UInt8], _ afterClock: UInt64, _ afterSeq: UInt64) async -> (data: Data, lastClock: UInt64, lastSeq: UInt64, recordCount: Int),
        mergeRemoteDeltaConfirmed: (_ data: Data) async throws -> SFDeltaMergeOutcome,
        localBlobsToUpload: [String: Data] = [:],
        hasLocalBlob: ((_ sha256: String) -> Bool)? = nil,
        storeRemoteBlob: ((_ sha256: String, _ data: Data) throws -> Bool)? = nil,
        nowProvider: () -> Date = { Date() }
    ) async -> SFSyncStatusSnapshot {
        guard WALNotebookStore.isSafeIdentifier(notebookID) else {
            return SFSyncStatusSnapshot(phase: .needsAttention(.corrupt, "笔记本 ID 无效"))
        }
        guard SFSyncAccountScope(endpoint: transport.endpoint, username: scope.username) == scope else {
            return SFSyncStatusSnapshot(phase: .needsAttention(.corrupt, "同步账户与服务地址不匹配"))
        }
        if let username, username.trimmingCharacters(in: .whitespacesAndNewlines) != scope.username {
            return SFSyncStatusSnapshot(phase: .needsAttention(.auth, "同步账户与当前用户名不匹配"))
        }
        let flightKey = "\(scope.scopeKey)|\(notebookID)"
        let flights = Self.flights
        let acquired = flights.lock.withLock { flights.keys.insert(flightKey).inserted }
        guard acquired else {
            return SFSyncStatusSnapshot(phase: .syncing, pendingCount: trashStore.pendingLifecycleEvents(accountScope: scope.scopeKey).count)
        }
        defer {
            flights.lock.withLock { _ = flights.keys.remove(flightKey) }
        }

        var status = SFSyncStatusSnapshot(phase: .syncing, pendingCount: trashStore.pendingLifecycleEvents(accountScope: scope.scopeKey).count)
        let devString = deviceID.uuidString
        let devBytes = withUnsafeBytes(of: deviceID.uuid) { Array($0) }
        guard var cursor = cursorStore.loadChecked(scope: scope, notebookID: notebookID),
              !trashStore.isIndexReadOnlyDueToCorruption else {
            status.phase = .needsAttention(.corrupt, "同步游标或回收站索引不可用")
            lastStatus = status
            return status
        }

        // 1. Account-level shelf lifecycle sync (always precedes content merge so deletes are never resurrected).
        do {
            let accountDevicesDir = "sync-v1/account/devices/"
            let accountDevs = try await transport.listDirectory(remotePath: accountDevicesDir, username: username, password: password)
            var incomingStreams: [[SFShelfLifecycleEvent]] = []
            for remoteDev in accountDevs.sorted() where remoteDev != devString && WALNotebookStore.isSafeIdentifier(remoteDev) {
                let headPath = "\(accountDevicesDir)\(remoteDev)/shelf-head.json"
                let resp = try await transport.get(remotePath: headPath, username: username, password: password)
                if resp.statusCode == 404 { continue }
                guard (200...299).contains(resp.statusCode) else {
                    let c = Self.classifyHTTP(resp.statusCode)
                    status.phase = .needsAttention(c.0, c.1)
                    lastStatus = status
                    return status
                }
                status.downloadedBytes += resp.data.count
                guard let shelfHead = try? JSONDecoder().decode(SFShelfEventsHead.self, from: resp.data),
                      shelfHead.formatVersion == 1, shelfHead.deviceID == remoteDev,
                      shelfHead.accountScopeKey == scope.scopeKey else {
                    status.phase = .needsAttention(.corrupt, "远端书架事件头校验失败")
                    lastStatus = status
                    return status
                }
                incomingStreams.append(shelfHead.events)
            }
            // Preserve per-device sequence and cross-device causal `observedDeleteIDs` order (`P1-12`).
            for event in Self.causallyOrderedLifecycleEvents(from: incomingStreams) {
                guard trashStore.applyRemoteLifecycleEventChecked(event, accountScope: scope.scopeKey, library: library) else {
                    status.phase = .needsAttention(.storage, "书架事件校验或保存失败，已暂停内容同步")
                    lastStatus = status
                    return status
                }
            }

            let pendingEvents = trashStore.pendingLifecycleEvents(accountScope: scope.scopeKey)
            if !pendingEvents.isEmpty {
                let path = "sync-v1/account/devices/\(devString)/shelf-head.json"
                let previous = try await transport.get(remotePath: path, username: username, password: password)
                var events: [SFShelfLifecycleEvent] = []
                if previous.statusCode != 404 {
                    guard (200...299).contains(previous.statusCode),
                          let old = try? JSONDecoder().decode(SFShelfEventsHead.self, from: previous.data),
                          old.formatVersion == 1, old.accountScopeKey == scope.scopeKey, old.deviceID == devString,
                          previous.etag?.isEmpty == false else {
                        status.phase = .needsAttention(.network, "无法安全更新书架历史，已保留待同步操作")
                        lastStatus = status
                        return status
                    }
                    events = old.events
                }
                var byID: [String: SFShelfLifecycleEvent] = [:]
                for event in events + pendingEvents {
                    if let existing = byID[event.eventID], existing != event {
                        status.phase = .needsAttention(.corrupt, "书架事件 ID 冲突，已保留待同步操作")
                        lastStatus = status
                        return status
                    }
                    byID[event.eventID] = event
                }
                var ids = Set(events.map(\.eventID))
                events.append(contentsOf: pendingEvents.filter { ids.insert($0.eventID).inserted })
                let payload = SFShelfEventsHead(
                    formatVersion: 1,
                    accountScopeKey: scope.scopeKey,
                    deviceID: devString,
                    events: events,
                    updatedAtUTC: nowProvider().timeIntervalSince1970
                )
                let encoded = try JSONEncoder().encode(payload)
                guard encoded.count <= 24 * 1024 * 1024 else {
                    status.phase = .needsAttention(.storage, "书架历史超出接收上限，已保留待同步操作")
                    lastStatus = status
                    return status
                }
                let putResp = try await transport.put(
                    data: encoded,
                    remotePath: path,
                    ifMatch: previous.statusCode == 404 ? nil : previous.etag,
                    ifNoneMatch: previous.statusCode == 404 ? "*" : nil,
                    username: username,
                    password: password
                )
                guard (200...299).contains(putResp.statusCode) else {
                    let c = Self.classifyHTTP(putResp.statusCode)
                    status.phase = .needsAttention(c.0, c.1)
                    lastStatus = status
                    return status
                }
                status.uploadedBytes += encoded.count
                // A successful HTTP status alone must never authorize irreversible removal.
                let readback = try await transport.get(remotePath: path, username: username, password: password)
                status.downloadedBytes += readback.data.count
                guard readback.statusCode == 200,
                      let saved = try? JSONDecoder().decode(SFShelfEventsHead.self, from: readback.data),
                      saved == payload else {
                    status.phase = .needsAttention(.network, "无法确认远端书架历史，暂缓清理")
                    lastStatus = status
                    return status
                }
                guard trashStore.markLifecycleEventsSynced(Set(pendingEvents.map(\.eventID)), accountScope: scope.scopeKey) else {
                    status.phase = .needsAttention(.storage, "书架事件已上传，本地确认失败，暂缓清理")
                    lastStatus = status
                    return status
                }
            }
            trashStore.finalizeAcknowledgedPurges(library: library, accountScope: scope.scopeKey)
        } catch {
            status.phase = .needsAttention(.network, error.localizedDescription)
            lastStatus = status
            return status
        }

        // If this notebook is currently trashed or purged, DO NOT push ordinary edits that could resurrect it (`S06`).
        if trashStore.isNotebookTrashed(notebookID) || trashStore.isNotebookPurged(notebookID) {
            status.phase = .synced
            status.lastSuccessAt = nowProvider()
            status.pendingCount = trashStore.pendingLifecycleEvents(accountScope: scope.scopeKey).count
            lastStatus = status
            return status
        }

        var confirmedBlobs = Set<String>()
        func ensureRemoteBlobsRestored(_ rawHashes: [String]) async throws -> SFSyncPhase? {
            guard !rawHashes.isEmpty else { return nil }
            var normalized: [String] = []
            var seen = Set<String>()
            for raw in rawHashes {
                let h = raw.lowercased()
                guard SFMediaBlobStore.isValidHash(h) else {
                    return .needsAttention(.corrupt, "批次关联资源哈希格式无效")
                }
                if seen.insert(h).inserted {
                    normalized.append(h)
                }
            }
            // Pin the entire set until the WAL merge is durable. A failed
            // download or merge must leave the receipt intact for GC and retry.
            let pending = Set(cursor.pendingBlobHashes ?? []).union(normalized).sorted()
            if cursor.pendingBlobHashes != pending {
                cursor.pendingBlobHashes = pending
                guard cursorStore.save(cursor, scope: scope, notebookID: notebookID) else {
                    return .needsAttention(.storage, "无法保存待下载资源列表")
                }
            }
            for h in normalized where confirmedBlobs.insert(h).inserted {
                if hasLocalBlob?(h) == true { continue }
                if let local = localSyncedBlobData(sha256: h) {
                    if let storeRemoteBlob {
                        do {
                            guard try storeRemoteBlob(h, local) else {
                                return .needsAttention(.storage, "本地资源尚未确认")
                            }
                        } catch { return .needsAttention(.storage, error.localizedDescription) }
                    }
                    continue
                }
                let blobResp = try await transport.get(remotePath: "blobs/\(h)", username: username, password: password)
                if blobResp.statusCode == 404 {
                    return .needsAttention(.gapDetected, "远端缺失批次关联资源（\(h.prefix(12))），已暂停游标推进")
                }
                guard (200...299).contains(blobResp.statusCode) else {
                    let c = Self.classifyHTTP(blobResp.statusCode)
                    return .needsAttention(c.0, c.1)
                }
                status.downloadedBytes += blobResp.data.count
                do {
                    try mediaStore.putVerified(blobResp.data, expectedHash: h)
                } catch is SFMediaBlobError {
                    return .needsAttention(.corrupt, "远端关联资源校验失败")
                } catch {
                    return .needsAttention(.storage, error.localizedDescription)
                }
                if let storeRemoteBlob {
                    do {
                        guard try storeRemoteBlob(h, blobResp.data) else {
                            return .needsAttention(.storage, "写入本地资源库未成功（\(h.prefix(12))）")
                        }
                    } catch {
                        return .needsAttention(.storage, "写入本地资源库失败（\(h.prefix(12))）：\(error.localizedDescription)")
                    }
                }
                status.blobsDownloaded += 1
            }
            return nil
        }

        // 2. Pull missing incremental batches (and retry any previously unfinished blobs) from remote devices.
        do {
            if let existingPending = cursor.pendingBlobHashes, !existingPending.isEmpty {
                if let failPhase = try await ensureRemoteBlobsRestored(existingPending) {
                    status.phase = failPhase
                    lastStatus = status
                    return status
                }
            }
            let bookDevicesDir = "sync-v1/books/\(notebookID)/devices/"
            let remoteDevs = try await transport.listDirectory(remotePath: bookDevicesDir, username: username, password: password)
            for remoteDev in remoteDevs where remoteDev != devString && WALNotebookStore.isSafeIdentifier(remoteDev) {
                let headPath = "\(bookDevicesDir)\(remoteDev)/head.json"
                let headResp = try await transport.get(remotePath: headPath, username: username, password: password)
                if headResp.statusCode == 404 { continue }
                guard (200...299).contains(headResp.statusCode) else {
                    let c = Self.classifyHTTP(headResp.statusCode)
                    status.phase = .needsAttention(c.0, c.1)
                    lastStatus = status
                    return status
                }
                status.downloadedBytes += headResp.data.count
                guard let head = try? JSONDecoder().decode(SFDeviceHead.self, from: headResp.data),
                      head.formatVersion == 1, head.deviceID == remoteDev,
                      head.epoch > 0, head.latestSeq >= 0, head.latestSeq < Int.max,
                      head.latestSeq == 0 || SFMediaBlobStore.isValidHash(head.latestBatchSHA256),
                      head.accountScopeKey == scope.scopeKey,
                      head.notebookID == notebookID else {
                    status.phase = .needsAttention(.corrupt, "远端设备 head 校验失败")
                    lastStatus = status
                    return status
                }

                var devCursor = cursor.remoteDevices[remoteDev] ?? SFRemoteDeviceCursor(epoch: head.epoch, appliedSeq: 0, lastBatchSHA256: "")
                if head.epoch != devCursor.epoch {
                    status.phase = .needsAttention(.gapDetected, "远端已换代重建基线，已保护本地改动")
                    lastStatus = status
                    return status
                }
                guard head.latestSeq >= devCursor.appliedSeq,
                      head.latestSeq != devCursor.appliedSeq || head.latestBatchSHA256 == devCursor.lastBatchSHA256 else {
                    status.phase = .needsAttention(.gapDetected, "远端版本回退或已确认批次变化")
                    lastStatus = status
                    return status
                }
                guard head.latestSeq > devCursor.appliedSeq else { continue }

                var seq = devCursor.appliedSeq + 1
                while seq <= head.latestSeq {
                    let batchPath = "\(bookDevicesDir)\(remoteDev)/batch-\(head.epoch)-\(seq).json"
                    let bResp = try await transport.get(remotePath: batchPath, username: username, password: password)
                    if bResp.statusCode == 404 {
                        status.phase = .needsAttention(.gapDetected, "远端批次缺失（seq \(seq)），已暂停游标推进")
                        lastStatus = status
                        return status
                    }
                    guard (200...299).contains(bResp.statusCode) else {
                        let c = Self.classifyHTTP(bResp.statusCode)
                        status.phase = .needsAttention(c.0, c.1)
                        lastStatus = status
                        return status
                    }
                    status.downloadedBytes += bResp.data.count
                    guard bResp.data.count <= 24 * 1024 * 1024 else {
                        status.phase = .needsAttention(.corrupt, "远端批次体积超出安全上限（seq \(seq)）")
                        lastStatus = status
                        return status
                    }
                    let batchEnvelopeSHA = Self.sha256Hex(bResp.data)
                    let decodedBatch: (rawDelta: Data, blobHashes: [String])? = autoreleasepool {
                        guard let batch = try? JSONDecoder().decode(SFDeltaBatchEnvelope.self, from: bResp.data),
                              batch.formatVersion == 1, batch.deviceID == remoteDev, batch.epoch == head.epoch,
                              seq != head.latestSeq || batchEnvelopeSHA == head.latestBatchSHA256,
                              batch.accountScopeKey == scope.scopeKey,
                              batch.notebookID == notebookID,
                              batch.seq == seq,
                              batch.prevBatchSHA256 == devCursor.lastBatchSHA256,
                              let raw = Data(base64Encoded: batch.walDeltaBase64),
                              !raw.isEmpty, raw.count == batch.walByteLength,
                              Self.sha256Hex(raw) == batch.walSHA256,
                              WALNotebookStore.validateDelta(raw, notebookID: notebookID, recordCount: batch.logicalRecordCount) else {
                            return nil
                        }
                        return (raw, batch.blobHashes)
                    }
                    guard let (rawDelta, batchBlobs) = decodedBatch else {
                        status.phase = .needsAttention(.corrupt, "远端批次校验或 CRC 失败（seq \(seq)）")
                        lastStatus = status
                        return status
                    }
                    // Restore & verify all referenced blobs BEFORE committing or advancing download cursor (`P1-11`).
                    if let blobFailPhase = try await ensureRemoteBlobsRestored(batchBlobs) {
                        status.phase = blobFailPhase
                        lastStatus = status
                        return status
                    }
                    let mergeOutcome: SFDeltaMergeOutcome
                    do {
                        mergeOutcome = try await mergeRemoteDeltaConfirmed(rawDelta)
                    } catch {
                        status.phase = .needsAttention(.corrupt, "远端批次合并失败（seq \(seq)）：\(error.localizedDescription)")
                        lastStatus = status
                        return status
                    }
                    switch mergeOutcome {
                    case .persisted(let appliedCount):
                        status.logicalRecordsApplied += max(0, appliedCount)
                    case .alreadyPresent:
                        break
                    case .retryNeeded(let reason):
                        status.phase = .needsAttention(.storage, "远端批次未完成持久化确认（seq \(seq)）：\(reason)")
                        lastStatus = status
                        return status
                    case .incompatible(let reason):
                        status.phase = .needsAttention(.corrupt, "远端批次不兼容（seq \(seq)）：\(reason)")
                        lastStatus = status
                        return status
                    }
                    let mergedHashes = Set(batchBlobs.map { $0.lowercased() })
                    let remaining = (cursor.pendingBlobHashes ?? []).filter { !mergedHashes.contains($0.lowercased()) }
                    cursor.pendingBlobHashes = remaining.isEmpty ? nil : remaining
                    devCursor.appliedSeq = seq
                    devCursor.lastBatchSHA256 = batchEnvelopeSHA
                    cursor.remoteDevices[remoteDev] = devCursor
                    guard cursorStore.save(cursor, scope: scope, notebookID: notebookID) else {
                        status.phase = .needsAttention(.storage, "同步游标保存失败，已暂停游标推进")
                        lastStatus = status
                        return status
                    }
                    seq += 1
                }
            }
        } catch {
            status.phase = .needsAttention(.network, error.localizedDescription)
            lastStatus = status
            return status
        }

        // 3. Export strictly local delta in capacity-bounded batches (0 B when unchanged -> skip batch & head upload completely, `S02`, `P1-09`).
        guard cursor.pendingBlobHashes?.isEmpty != false else {
            status.phase = .needsAttention(.gapDetected, "待合并资源对应的远端批次尚未确认")
            lastStatus = status
            return status
        }
        var uploadedBlobHashes: [String] = []
        var didUploadBlobsInCycle = false
        var batchIterations = 0
        while true {
            let localDelta = await exportLocalDelta(devBytes, cursor.uploadAckClock, cursor.uploadAckOpSeq)
            guard trashStore.canSyncNotebookContent(notebookID) else {
                status.phase = .needsAttention(.storage, "同步期间书架状态发生变化，已暂停上传")
                lastStatus = status
                return status
            }
            let hasNewDelta = localDelta.recordCount > 0 && !localDelta.data.isEmpty &&
                (localDelta.lastClock, localDelta.lastSeq) > (cursor.uploadAckClock, cursor.uploadAckOpSeq)
            guard hasNewDelta || cursor.pendingUpload != nil else { break }
            guard batchIterations < 64 else {
                status.pendingCount += 1
                status.phase = .needsAttention(.network, "仍有增量批次待同步")
                lastStatus = status
                return status
            }
            guard localDelta.data.count <= 18 * 1024 * 1024 else {
                status.phase = .needsAttention(.storage, "增量批次超出接收上限")
                lastStatus = status
                return status
            }
            if hasNewDelta && !WALNotebookStore.validateDelta(localDelta.data, notebookID: notebookID, recordCount: localDelta.recordCount) {
                status.phase = .needsAttention(.corrupt, "本地增量 WAL 帧校验失败")
                lastStatus = status
                return status
            }
            batchIterations += 1
            do {
                // Content-addressed blob dedup: upload each unique blob ONLY if HEAD says missing (`S04`).
                if hasNewDelta && !didUploadBlobsInCycle {
                    for (hash, blobData) in localBlobsToUpload.sorted(by: { $0.key < $1.key }) {
                        guard SFMediaBlobStore.isValidHash(hash), !blobData.isEmpty,
                              blobData.count <= SFMediaBlobStore.maxBlobBytes, Self.sha256Hex(blobData) == hash else {
                            status.phase = .needsAttention(.corrupt, "本地资源校验失败")
                            lastStatus = status
                            return status
                        }
                        let blobPath = "blobs/\(hash)"
                        let headResp = try await transport.head(remotePath: blobPath, username: username, password: password)
                        guard headResp.exists || headResp.statusCode == 404 else {
                            let failure = Self.classifyHTTP(headResp.statusCode)
                            status.phase = .needsAttention(failure.0, failure.1)
                            lastStatus = status
                            return status
                        }
                        if headResp.exists, let size = headResp.contentLength, size != blobData.count {
                            status.phase = .needsAttention(.corrupt, "远端资源长度不符")
                            lastStatus = status
                            return status
                        }
                        if !headResp.exists {
                            let putBlob = try await transport.put(
                                data: blobData,
                                remotePath: blobPath,
                                ifMatch: nil,
                                ifNoneMatch: "*",
                                username: username,
                                password: password
                            )
                            if (200...299).contains(putBlob.statusCode) {
                                status.uploadedBytes += blobData.count
                                status.blobsUploaded += 1
                            } else if putBlob.statusCode == 412 {
                                let concurrent = try await transport.get(remotePath: blobPath, username: username, password: password)
                                guard (200...299).contains(concurrent.statusCode), concurrent.data == blobData else {
                                    status.phase = .needsAttention(.corrupt, "无法确认并发上传的资源")
                                    lastStatus = status
                                    return status
                                }
                            } else {
                                let c = Self.classifyHTTP(putBlob.statusCode)
                                status.phase = .needsAttention(c.0, c.1)
                                lastStatus = status
                                return status
                            }
                        }
                        uploadedBlobHashes.append(hash)
                    }
                    didUploadBlobsInCycle = true
                }

                guard cursor.uploadAckSeq >= 0, cursor.uploadAckSeq < Int.max - 1 else {
                    status.phase = .needsAttention(.gapDetected, "上传序号无效")
                    lastStatus = status
                    return status
                }
                let nextSeq = cursor.uploadAckSeq + 1
                let batch = SFDeltaBatchEnvelope(
                    accountScopeKey: scope.scopeKey,
                    notebookID: notebookID,
                    deviceID: devString,
                    epoch: cursor.epoch,
                    seq: nextSeq,
                    prevBatchSHA256: cursor.uploadLastBatchSHA256,
                    walDeltaBase64: localDelta.data.base64EncodedString(),
                    walByteLength: localDelta.data.count,
                    walSHA256: Self.sha256Hex(localDelta.data),
                    logicalRecordCount: localDelta.recordCount,
                    blobHashes: uploadedBlobHashes,
                    createdAtUTC: nowProvider().timeIntervalSince1970
                )
                let batchData = try JSONEncoder().encode(batch)
                let batchPath = "sync-v1/books/\(notebookID)/devices/\(devString)/batch-\(cursor.epoch)-\(nextSeq).json"
                let prior = try await transport.get(remotePath: batchPath, username: username, password: password)
                let receipt: SFSyncBookCursor.PendingUpload
                if prior.statusCode == 404 {
                    guard hasNewDelta, batchData.count <= 24 * 1024 * 1024 else {
                        status.phase = .needsAttention(.gapDetected, "待提交批次缺失或超出接收上限")
                        lastStatus = status
                        return status
                    }
                    receipt = .init(hash: Self.sha256Hex(batchData), clock: localDelta.lastClock, opSeq: localDelta.lastSeq)
                    cursor.pendingUpload = receipt
                    guard cursorStore.save(cursor, scope: scope, notebookID: notebookID) else {
                        status.phase = .needsAttention(.storage, "无法保存待上传批次，已暂停")
                        lastStatus = status
                        return status
                    }
                    let batchPut = try await transport.put(
                        data: batchData,
                        remotePath: batchPath,
                        ifMatch: nil,
                        ifNoneMatch: "*",
                        username: username,
                        password: password
                    )
                    guard (200...299).contains(batchPut.statusCode) else {
                        if [400, 501].contains(batchPut.statusCode) {
                            status.conditionalWriteSupported = false
                            status.phase = .needsAttention(.capabilityDowngraded, "服务器不支持条件写，已保留本地待同步记录")
                            lastStatus = status
                            return status
                        }
                        let c = Self.classifyHTTP(batchPut.statusCode)
                        status.phase = .needsAttention(c.0, c.1)
                        lastStatus = status
                        return status
                    }
                    status.uploadedBytes += batchData.count
                } else if (200...299).contains(prior.statusCode), let pending = cursor.pendingUpload,
                          Self.sha256Hex(prior.data) == pending.hash {
                    // Retry even if new edits arrived after the original request.
                    receipt = pending
                } else {
                    status.phase = .needsAttention(.gapDetected, "远端批次已存在且无法确认归属，已停止覆盖")
                    lastStatus = status
                    return status
                }
                let batchSHA = receipt.hash
                let newHead = SFDeviceHead(
                    accountScopeKey: scope.scopeKey,
                    notebookID: notebookID,
                    deviceID: devString,
                    epoch: cursor.epoch,
                    latestSeq: nextSeq,
                    latestBatchSHA256: batchSHA,
                    updatedAtUTC: nowProvider().timeIntervalSince1970
                )
                let headData = try JSONEncoder().encode(newHead)
                let headPath = "sync-v1/books/\(notebookID)/devices/\(devString)/head.json"
                // A delete can commit while blob or batch PUTs are suspended.
                // Leave the immutable batch receipt for a later restore.
                guard trashStore.canSyncNotebookContent(notebookID) else {
                    status.phase = .needsAttention(.storage, "同步期间书架状态发生变化，已暂停提交")
                    lastStatus = status
                    return status
                }
                let headPut = try await transport.put(
                    data: headData,
                    remotePath: headPath,
                    ifMatch: cursor.uploadHeadETag,
                    ifNoneMatch: cursor.uploadHeadETag == nil ? "*" : nil,
                    username: username,
                    password: password
                )
                let accepted = (200...299).contains(headPut.statusCode)
                if accepted { status.uploadedBytes += headData.count }
                if headPut.statusCode == 412 || (accepted && headPut.etag?.isEmpty != false) {
                    // Some WebDAV servers return the new ETag only on GET.
                    let current = try await transport.get(remotePath: headPath, username: username, password: password)
                    status.downloadedBytes += current.data.count
                    guard current.statusCode == 200,
                          let remote = try? JSONDecoder().decode(SFDeviceHead.self, from: current.data),
                          remote.formatVersion == 1, remote.accountScopeKey == scope.scopeKey,
                          remote.notebookID == notebookID, remote.deviceID == devString,
                          remote.epoch == cursor.epoch, remote.latestSeq == nextSeq,
                          remote.latestBatchSHA256 == batchSHA else {
                        status.phase = .needsAttention(.network, "远端提交与本次批次不一致，已暂停同步")
                        lastStatus = status
                        return status
                    }
                    cursor.uploadHeadETag = current.etag
                } else if headPut.statusCode == 400 || headPut.statusCode == 501 {
                    status.conditionalWriteSupported = false
                    status.phase = .needsAttention(.capabilityDowngraded, "服务器不支持条件写，已保留本地待同步记录")
                    lastStatus = status
                    return status
                } else {
                    guard accepted else {
                        let c = Self.classifyHTTP(headPut.statusCode)
                        status.phase = .needsAttention(c.0, c.1)
                        lastStatus = status
                        return status
                    }
                    cursor.uploadHeadETag = headPut.etag
                }
                guard cursor.uploadHeadETag?.isEmpty == false else {
                    status.conditionalWriteSupported = false
                    status.phase = .needsAttention(.capabilityDowngraded, "服务器未提供 ETag，无法确认后续条件写")
                    lastStatus = status
                    return status
                }
                // Commit upload cursor strictly AFTER both batch & head succeeded (`S10`).
                cursor.uploadAckSeq = nextSeq
                cursor.uploadAckClock = receipt.clock
                cursor.uploadAckOpSeq = receipt.opSeq
                cursor.pendingUpload = nil
                cursor.uploadLastBatchSHA256 = batchSHA
                guard cursorStore.save(cursor, scope: scope, notebookID: notebookID) else {
                    status.phase = .needsAttention(.storage, "同步游标保存失败，已暂停游标推进")
                    lastStatus = status
                    return status
                }
                if !hasNewDelta { break }
                if receipt.clock == localDelta.lastClock && receipt.opSeq == localDelta.lastSeq {
                    status.logicalRecordsUploaded += localDelta.recordCount
                } else {
                    status.phase = .needsAttention(.network, "上次批次已确认，仍有新修改待同步")
                    lastStatus = status
                    return status
                }
            } catch {
                status.phase = .needsAttention(.network, error.localizedDescription)
                lastStatus = status
                return status
            }
        }

        status.pendingCount = trashStore.pendingLifecycleEvents(accountScope: scope.scopeKey).count
        status.phase = status.conditionalWriteSupported
            ? .synced
            : .needsAttention(.capabilityDowngraded, "服务端不支持条件写，已禁用自动清除并建议手动备份")
        status.lastSuccessAt = nowProvider()
        lastStatus = status
        return status
    }
}
