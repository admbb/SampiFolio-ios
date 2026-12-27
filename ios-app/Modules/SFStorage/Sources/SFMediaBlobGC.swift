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
/// - Run in the background at startup after recovery, after emptying trash or during explicit cache cleanup.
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
        guard let sources = recoveryFiles(in: rootURL) else {
            report.abortedDueToScanError = true
            return report
        }

        for url in sources.keys {
            guard scanFile(at: url, into: &liveHashes) else {
                report.abortedDueToScanError = true
                return report
            }
        }

        // 2. Scan all regular files under rootURL/trash/ (including snapshots/ and index.json).
        let trashDir = rootURL.appendingPathComponent("trash", isDirectory: true)
        if !isMissing(trashDir) {
            guard let files = regularFilesRecursively(in: trashDir, fm: fm) else {
                report.abortedDueToScanError = true
                return report
            }
            for url in files {
                if url.standardizedFileURL.path == trashDir.appendingPathComponent("index.json").standardizedFileURL.path {
                    guard let data = try? Data(contentsOf: url),
                          let index = try? JSONDecoder().decode(SFTrashIndexFile.self, from: data), index.isValid else {
                        report.abortedDueToScanError = true
                        return report
                    }
                    for item in index.items where item.lifecycle == .trashed || item.syncState == .pendingPurge || item.physicalCleanupPending == true {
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
        if !isMissing(cursorsDir) {
            guard let files = regularFilesRecursively(in: cursorsDir, fm: fm) else {
                report.abortedDueToScanError = true
                return report
            }
            for url in files {
                guard url.pathExtension.lowercased() == "json" else {
                    if url.lastPathComponent.hasSuffix(".json.corrupt-backup"), !scanFile(at: url, into: &liveHashes) {
                        report.abortedDueToScanError = true
                        return report
                    }
                    continue
                }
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
                guard let cursor = try? JSONDecoder().decode(SFSyncBookCursor.self, from: data),
                      SFSyncCursorStore.isValid(cursor) else {
                    report.abortedDueToScanError = true
                    return report
                }
                for raw in cursor.pendingBlobHashes ?? [] { liveHashes.insert(raw.lowercased()) }
            }
        }

        report.liveHashCount = liveHashes.count

        // Scan without holding the store lock. A concurrent writer invalidates
        // this pass instead of racing deletion with a newly published reference.
        let now = nowProvider()
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        // Rust can append or rotate WAL files without taking the Swift lock.
        guard now.timeIntervalSince1970.isFinite,
              generations == (transactions.mediaGeneration, transactions.trashGeneration),
              recoveryFiles(in: rootURL) == sources,
              SFStorageFile.isDirectory(blobStore.blobsDir) else {
            report.abortedDueToScanError = true
            return report
        }
        // 4. Sweep unreferenced blobs older than gracePeriod.
        guard let blobEntries = try? fm.contentsOfDirectory(
            at: blobStore.blobsDir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: []
        ) else {
            report.abortedDueToScanError = true
            return report
        }

        for url in blobEntries {
            let name = url.lastPathComponent
            let parts = name.split(separator: ".", omittingEmptySubsequences: false)
            let temporary = parts.count == 4 && parts[0].isEmpty && parts[3] == "tmp"
                && SFMediaBlobStore.isValidHash(String(parts[1])) && UUID(uuidString: String(parts[2])) != nil
            guard temporary || SFMediaBlobStore.isValidHash(name) else { continue }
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
            if now.timeIntervalSince(mtime) < (temporary ? max(86400, gracePeriod) : gracePeriod) {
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

    private static func recoveryFiles(in root: URL) -> [URL: SFStorageFile.Stamp]? {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return nil }
        var result: [URL: SFStorageFile.Stamp] = [:]
        for url in files {
            let name = url.lastPathComponent.lowercased()
            guard name.hasSuffix(".sfwal") || name.hasSuffix(".sfsnap") ||
                  name.hasSuffix(".sfwal.precompact-backup") || name.contains(".sfwal.corrupt-backup") else { continue }
            guard let stamp = try? SFStorageFile.stampIfPresent(url) else { return nil }
            result[url] = stamp
        }
        return result
    }

    private static func isMissing(_ url: URL) -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return false
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return true
        } catch {
            return false
        }
    }

    private static func regularFilesRecursively(in dir: URL, fm: FileManager) -> [URL]? {
        guard SFStorageFile.isDirectory(dir) else { return nil }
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
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]),
                  vals.isSymbolicLink == false else { return nil }
            if vals.isRegularFile == true {
                results.append(url)
            } else if vals.isDirectory != true {
                return nil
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
            while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: chunkSize) }), !chunk.isEmpty {
                carry.append(chunk)
                let end = carry.count - 65
                if end > 0 {
                    carry.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                        // Rust page snapshots store overlayJson as a JSON string.
                        // Its closing quote is escaped, possibly in the next chunk.
                        for i in 0..<end where buffer[i] == 34 && (buffer[i + 65] == 34 || buffer[i + 65] == 92) {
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
