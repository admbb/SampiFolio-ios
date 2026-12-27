import Foundation

public struct SFMediaBlobGCReport: Equatable, Sendable {
    public var scannedBlobCount: Int = 0
    public var liveHashCount: Int = 0
    public var deletedCount: Int = 0
    public var freedBytes: Int64 = 0
    public var skippedGracePeriodCount: Int = 0
    public var abortedDueToScanError: Bool = false

    public init() {}
}

/// Safe Mark-and-Sweep garbage collector for `sync-blobs/<sha256>`.
///
/// Safety rules:
/// - NEVER invoke during card delete, page delete, or Undo/Redo.
/// - Trigger ONLY after emptying trash or explicit cache cleanup in the background.
/// - If any `.sfwal`, trash snapshot, or sync cursor fails to scan, abort and delete nothing.
/// - Preserve every unreferenced blob whose modification time is newer than `gracePeriod` (default 24h).
public final class SFMediaBlobGC {
    public static let defaultGracePeriod: TimeInterval = 24 * 60 * 60

    private static let chunkSize = 1_048_576
    public static func collectGarbage(
        rootURL: URL,
        blobStore: SFMediaBlobStore,
        extraLiveHashes: Set<String> = [],
        gracePeriod: TimeInterval = defaultGracePeriod,
        nowProvider: () -> Date = { Date() }
    ) -> SFMediaBlobGCReport {
        var report = SFMediaBlobGCReport()
        let fm = FileManager.default
        let transactions = SFStorageTransactions.shared
        let generations = transactions.lock.withLock { (transactions.mediaGeneration, transactions.trashGeneration) }
        guard gracePeriod.isFinite, gracePeriod >= 0,
              blobStore.blobsDir.standardizedFileURL.path == rootURL.appendingPathComponent("sync-blobs").standardizedFileURL.path,
              (try? blobStore.blobsDir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else {
            report.abortedDueToScanError = true
            return report
        }
        var liveHashes = Set<String>()

        for raw in extraLiveHashes {
            let norm = raw.lowercased()
            if SFMediaBlobStore.isValidHash(norm) {
                liveHashes.insert(norm)
            }
        }

        // 1. Recovery copies and compacted snapshots may be the last owners of a blob.
        guard let rootEntries = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            report.abortedDueToScanError = true
            return report
        }

        for url in rootEntries {
            let name = url.lastPathComponent.lowercased()
            guard name.hasSuffix(".sfwal") || name.hasSuffix(".sfsnap") ||
                  name.hasSuffix(".sfwal.precompact-backup") || name.contains(".sfwal.corrupt-backup") else { continue }
            guard scanFile(at: url, into: &liveHashes) else {
                report.abortedDueToScanError = true
                return report
            }
        }

        // 2. Scan all regular files under rootURL/trash/ (including snapshots/ and index.json).
        let trashDir = rootURL.appendingPathComponent("trash", isDirectory: true)
        if fm.fileExists(atPath: trashDir.path) {
            guard let files = regularFilesRecursively(in: trashDir, fm: fm) else {
                report.abortedDueToScanError = true
                return report
            }
            for url in files {
                if url.lastPathComponent == "index.json" {
                    guard let data = try? Data(contentsOf: url),
                          let index = try? JSONDecoder().decode(SFTrashIndexFile.self, from: data) else {
                        report.abortedDueToScanError = true
                        return report
                    }
                    for item in index.items where item.lifecycle == .trashed || item.physicalCleanupPending == true {
                        for raw in item.referencedBlobHashes where SFMediaBlobStore.isValidHash(raw.lowercased()) {
                            liveHashes.insert(raw.lowercased())
                        }
                    }
                    continue
                }
                guard scanFile(at: url, into: &liveHashes) else {
                    report.abortedDueToScanError = true
                    return report
                }
            }
        }

        // 3. Both account preferences and book cursors can be present here.
        let cursorsDir = rootURL.appendingPathComponent("sync-cursors", isDirectory: true)
        if fm.fileExists(atPath: cursorsDir.path) {
            guard let files = regularFilesRecursively(in: cursorsDir, fm: fm) else {
                report.abortedDueToScanError = true
                return report
            }
            for url in files where url.pathExtension.lowercased() == "json" {
                guard let data = try? Data(contentsOf: url) else {
                    report.abortedDueToScanError = true
                    return report
                }
                if url.deletingLastPathComponent().standardizedFileURL.path == cursorsDir.standardizedFileURL.path,
                   url.lastPathComponent.hasPrefix("enabled-") {
                    guard (try? JSONDecoder().decode([String].self, from: data)) != nil else {
                        report.abortedDueToScanError = true
                        return report
                    }
                    continue
                }
                guard let cursor = try? JSONDecoder().decode(SFSyncBookCursor.self, from: data) else {
                    report.abortedDueToScanError = true
                    return report
                }
                for raw in cursor.pendingBlobHashes ?? [] {
                    let hash = raw.lowercased()
                    guard SFMediaBlobStore.isValidHash(hash) else {
                        report.abortedDueToScanError = true
                        return report
                    }
                    liveHashes.insert(hash)
                }
            }
        }

        report.liveHashCount = liveHashes.count

        // Scan without holding the store lock. A concurrent writer invalidates
        // this pass instead of racing deletion with a newly published reference.
        let now = nowProvider()
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        guard generations == (transactions.mediaGeneration, transactions.trashGeneration) else {
            report.abortedDueToScanError = true
            return report
        }
        // 4. Sweep unreferenced blobs older than gracePeriod.
        guard let blobEntries = try? fm.contentsOfDirectory(
            at: blobStore.blobsDir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            report.abortedDueToScanError = true
            return report
        }

        for url in blobEntries {
            let name = url.lastPathComponent
            guard SFMediaBlobStore.isValidHash(name) else { continue }
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                  vals.isRegularFile == true else {
                continue
            }
            report.scannedBlobCount += 1
            if liveHashes.contains(name) {
                continue
            }
            guard let mtime = vals.contentModificationDate else {
                report.skippedGracePeriodCount += 1
                continue
            }
            if now.timeIntervalSince(mtime) < gracePeriod {
                report.skippedGracePeriodCount += 1
                continue
            }
            let size = Int64(vals.fileSize ?? 0)
            do {
                try fm.removeItem(at: url)
                report.deletedCount += 1
                report.freedBytes += size
            } catch {
                NSLog("SFMediaBlobGC: failed to remove orphan blob %@: %@", name, error.localizedDescription)
            }
        }

        if report.deletedCount > 0 { blobStore.purgeMemoryCache() }
        return report
    }

    private static func regularFilesRecursively(in dir: URL, fm: FileManager) -> [URL]? {
        var didFail = false
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [],
            errorHandler: { _, _ in
                didFail = true
                return false
            }
        ) else {
            return nil
        }
        var results: [URL] = []
        for case let url as URL in enumerator {
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey]) else {
                return nil
            }
            if vals.isRegularFile == true {
                results.append(url)
            }
        }
        return didFail ? nil : results
    }

    // Match quoted digests across arbitrary chunk boundaries, including both
    // GeoGebra fields, arrays of references and JSON with long whitespace.
    private static func scanFile(at url: URL, into out: inout Set<String>) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var carry = Data()
        do {
            while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
                carry.append(chunk)
                let end = carry.count - 65
                if end > 0 {
                    carry.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                        for i in 0..<end where buffer[i] == 34 && buffer[i + 65] == 34 {
                            let bytes = buffer[(i + 1)..<(i + 65)]
                            guard bytes.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { continue }
                            out.insert(String(decoding: bytes, as: UTF8.self).lowercased())
                        }
                    }
                    carry = Data(carry.suffix(65))
                }
            }
            return true
        } catch {
            return false
        }
    }
}
