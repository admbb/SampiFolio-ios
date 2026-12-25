import Foundation
import CryptoKit
import SFModel
import CSampiFolioCore

/// Scopes cursors, heads, and caches strictly by `(endpoint, rootPath, username)` (V30 §4.1, `S13`).
public struct SFSyncAccountScope: Codable, Equatable, Hashable {
    public let endpointString: String
    public let username: String
    public let scopeKey: String

    public init(endpoint: URL, username: String) {
        let normEndpoint = endpoint.absoluteString.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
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

    public init() {}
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
        self.conditionalWriteSupported = conditionalWriteSupported
    }
}

public final class SFSyncCursorStore {
    private let baseDir: URL
    private let queue = DispatchQueue(label: "org.sampifolio.sync.cursor")

    public init(rootURL: URL) {
        self.baseDir = rootURL.appendingPathComponent("sync-cursors", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
    }

    private func fileURL(scope: SFSyncAccountScope, notebookID: String) -> URL {
        let dir = baseDir.appendingPathComponent(scope.scopeKey, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(notebookID).json")
    }

    public func load(scope: SFSyncAccountScope, notebookID: String) -> SFSyncBookCursor {
        queue.sync {
            let url = fileURL(scope: scope, notebookID: notebookID)
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return SFSyncBookCursor()
            } catch {
                preserveCorruptBackup(at: url)
                NSLog("SFSyncCursorStore: failed to read %@: %@", url.lastPathComponent, error.localizedDescription)
                return SFSyncBookCursor()
            }
            do {
                return try JSONDecoder().decode(SFSyncBookCursor.self, from: data)
            } catch {
                preserveCorruptBackup(at: url)
                NSLog("SFSyncCursorStore: failed to decode %@: %@", url.lastPathComponent, error.localizedDescription)
                return SFSyncBookCursor()
            }
        }
    }

    private func preserveCorruptBackup(at url: URL) {
        let backupURL = URL(fileURLWithPath: url.path + ".corrupt-backup")
        if !FileManager.default.fileExists(atPath: backupURL.path) {
            try? FileManager.default.copyItem(at: url, to: backupURL)
        }
    }

    @discardableResult
    public func save(_ cursor: SFSyncBookCursor, scope: SFSyncAccountScope, notebookID: String) -> Bool {
        queue.sync {
            do {
                let data = try JSONEncoder().encode(cursor)
                try data.write(to: fileURL(scope: scope, notebookID: notebookID), options: [.atomic])
                return true
            } catch {
                NSLog("SFSyncCursorStore: save failed: %@", error.localizedDescription)
                return false
            }
        }
    }

    public func enabledNotebookIDs(scope: SFSyncAccountScope) -> Set<String> {
        queue.sync {
            let url = baseDir.appendingPathComponent("enabled-\(scope.scopeKey).json")
            guard let data = try? Data(contentsOf: url),
                  let arr = try? JSONDecoder().decode([String].self, from: data) else {
                return []
            }
            return Set(arr)
        }
    }

    public func setNotebookEnabled(_ enabled: Bool, notebookID: String, scope: SFSyncAccountScope) {
        queue.sync {
            let url = baseDir.appendingPathComponent("enabled-\(scope.scopeKey).json")
            var current: Set<String> = []
            if let data = try? Data(contentsOf: url),
               let arr = try? JSONDecoder().decode([String].self, from: data) {
                current = Set(arr)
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
    private final class Flights: @unchecked Sendable {
        let lock = NSLock()
        var keys = Set<String>()
    }
    private static let flights = Flights()
    public private(set) var lastStatus = SFSyncStatusSnapshot()

    public init(rootURL: URL) {
        self.cursorStore = SFSyncCursorStore(rootURL: rootURL)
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

    /// Executes one full bidirectional incremental cycle strictly following V30 §4.2:
    /// 1) Account lifecycle events -> 2) Pull missing remote delta batches -> 3) Upload blobs + immutable delta batch + conditional head.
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
        nowProvider: () -> Date = { Date() }
    ) async -> SFSyncStatusSnapshot {
        guard WALNotebookStore.isSafeIdentifier(notebookID) else {
            return SFSyncStatusSnapshot(phase: .needsAttention(.corrupt, "笔记本 ID 无效"))
        }
        let flightKey = "\(scope.scopeKey)|\(notebookID)"
        let flights = Self.flights
        let acquired = flights.lock.withLock { flights.keys.insert(flightKey).inserted }
        guard acquired else {
            return SFSyncStatusSnapshot(phase: .syncing, pendingCount: trashStore.pendingLifecycleEvents().count)
        }
        defer {
            flights.lock.withLock { _ = flights.keys.remove(flightKey) }
        }

        var status = SFSyncStatusSnapshot(phase: .syncing, pendingCount: trashStore.pendingLifecycleEvents().count)
        let devString = deviceID.uuidString
        let devBytes = withUnsafeBytes(of: deviceID.uuid) { Array($0) }
        var cursor = cursorStore.load(scope: scope, notebookID: notebookID)

        // 1. Account-level shelf lifecycle sync (always precedes content merge so deletes are never resurrected).
        do {
            let accountDevicesDir = "sync-v1/account/devices/"
            let accountDevs = try await transport.listDirectory(remotePath: accountDevicesDir, username: username, password: password)
            var incoming: [SFShelfLifecycleEvent] = []
            for remoteDev in accountDevs where remoteDev != devString {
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
                incoming.append(contentsOf: shelfHead.events)
            }
            // Resolve each deletion before applying restores from other devices.
            for action in [SFShelfLifecycleEvent.Action.softDelete, .restore, .purge] {
                for event in incoming where event.action == action {
                    trashStore.applyRemoteLifecycleEvent(event, library: library)
                }
            }

            let pendingEvents = trashStore.pendingLifecycleEvents()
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
                guard trashStore.markLifecycleEventsSynced(Set(pendingEvents.map(\.eventID))) else {
                    status.phase = .needsAttention(.storage, "书架事件已上传，本地确认失败，暂缓清理")
                    lastStatus = status
                    return status
                }
            }
            trashStore.finalizeAcknowledgedPurges(library: library)
        } catch {
            status.phase = .needsAttention(.network, error.localizedDescription)
            lastStatus = status
            return status
        }

        // If this notebook is currently trashed or purged, DO NOT push ordinary edits that could resurrect it (`S06`).
        if trashStore.isNotebookTrashed(notebookID) || trashStore.isNotebookPurged(notebookID) {
            status.phase = .synced
            status.lastSuccessAt = nowProvider()
            status.pendingCount = trashStore.pendingLifecycleEvents().count
            lastStatus = status
            return status
        }

        // 2. Pull missing incremental batches from remote devices.
        do {
            let bookDevicesDir = "sync-v1/books/\(notebookID)/devices/"
            let remoteDevs = try await transport.listDirectory(remotePath: bookDevicesDir, username: username, password: password)
            for remoteDev in remoteDevs where remoteDev != devString {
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
                      head.latestSeq >= 0, head.latestSeq < Int.max,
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
                    guard let batch = try? JSONDecoder().decode(SFDeltaBatchEnvelope.self, from: bResp.data),
                          batch.formatVersion == 1, batch.deviceID == remoteDev, batch.epoch == head.epoch,
                          seq != head.latestSeq || Self.sha256Hex(bResp.data) == head.latestBatchSHA256,
                          batch.accountScopeKey == scope.scopeKey,
                          batch.notebookID == notebookID,
                          batch.seq == seq,
                          batch.prevBatchSHA256 == devCursor.lastBatchSHA256,
                          let rawDelta = Data(base64Encoded: batch.walDeltaBase64),
                          rawDelta.count == batch.walByteLength,
                          Self.sha256Hex(rawDelta) == batch.walSHA256 else {
                        status.phase = .needsAttention(.corrupt, "远端批次校验或 CRC 失败（seq \(seq)）")
                        lastStatus = status
                        return status
                    }
                    let appliedCount: Int
                    do {
                        appliedCount = try await mergeRemoteDelta(rawDelta)
                    } catch {
                        status.phase = .needsAttention(.corrupt, "远端批次合并失败（seq \(seq)）：\(error.localizedDescription)")
                        lastStatus = status
                        return status
                    }
                    status.logicalRecordsApplied += appliedCount
                    devCursor.appliedSeq = seq
                    devCursor.lastBatchSHA256 = Self.sha256Hex(bResp.data)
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

        // 3. Export strictly local delta (0 B when unchanged -> skip batch & head upload completely, `S02`).
        let localDelta = await exportLocalDelta(devBytes, cursor.uploadAckClock, cursor.uploadAckOpSeq)
        if localDelta.recordCount > 0 && !localDelta.data.isEmpty {
            do {
                // Content-addressed blob dedup: upload each unique blob ONLY if HEAD says missing (`S04`).
                var uploadedBlobHashes: [String] = []
                for (hash, blobData) in localBlobsToUpload.sorted(by: { $0.key < $1.key }) {
                    let blobPath = "blobs/\(hash)"
                    let headResp = try await transport.head(remotePath: blobPath, username: username, password: password)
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
                        } else if putBlob.statusCode != 412 {
                            let c = Self.classifyHTTP(putBlob.statusCode)
                            status.phase = .needsAttention(c.0, c.1)
                            lastStatus = status
                            return status
                        }
                    }
                    uploadedBlobHashes.append(hash)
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
                let headPut = try await transport.put(
                    data: headData,
                    remotePath: headPath,
                    ifMatch: cursor.uploadHeadETag,
                    ifNoneMatch: cursor.uploadHeadETag == nil ? "*" : nil,
                    username: username,
                    password: password
                )
                if headPut.statusCode == 412 {
                    let current = try await transport.get(remotePath: headPath, username: username, password: password)
                    guard (200...299).contains(current.statusCode),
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
                    guard (200...299).contains(headPut.statusCode) else {
                        let c = Self.classifyHTTP(headPut.statusCode)
                        status.phase = .needsAttention(c.0, c.1)
                        lastStatus = status
                        return status
                    }
                    status.uploadedBytes += headData.count
                    cursor.uploadHeadETag = headPut.etag
                }
                guard cursor.uploadHeadETag?.isEmpty == false else {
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
                if receipt.clock == localDelta.lastClock && receipt.opSeq == localDelta.lastSeq {
                    status.logicalRecordsUploaded = localDelta.recordCount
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

        status.pendingCount = trashStore.pendingLifecycleEvents().count
        status.phase = status.conditionalWriteSupported
            ? .synced
            : .needsAttention(.capabilityDowngraded, "服务端不支持条件写，已禁用自动清除并建议手动备份")
        status.lastSuccessAt = nowProvider()
        lastStatus = status
        return status
    }
}
