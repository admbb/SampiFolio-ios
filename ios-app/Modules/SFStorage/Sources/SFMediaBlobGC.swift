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
    private static let overlapSize = 160
    private static let assetHashNeedle = Array("\"assetHash\"".utf8)

    public static func collectGarbage(
        rootURL: URL,
        blobStore: SFMediaBlobStore,
        extraLiveHashes: Set<String> = [],
        gracePeriod: TimeInterval = defaultGracePeriod,
        nowProvider: () -> Date = { Date() }
    ) -> SFMediaBlobGCReport {
        var report = SFMediaBlobGCReport()
        let fm = FileManager.default
        var liveHashes = Set<String>()

        for raw in extraLiveHashes {
            let norm = raw.lowercased()
            if SFMediaBlobStore.isValidHash(norm) {
                liveHashes.insert(norm)
            }
        }

        // 1. Scan all active .sfwal files directly inside rootURL.
        guard let rootEntries = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            report.abortedDueToScanError = true
            return report
        }

        for url in rootEntries where url.pathExtension.lowercased() == "sfwal" {
            guard scanFile(at: url, mode: .assetHashField, into: &liveHashes) else {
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
                guard scanFile(at: url, mode: .assetHashField, into: &liveHashes) else {
                    report.abortedDueToScanError = true
                    return report
                }
            }
        }

        // 3. Scan all .json files under rootURL/sync-cursors/ (pendingBlobHashes + fallback hex scan).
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
                if let cursor = try? JSONDecoder().decode(SFSyncBookCursor.self, from: data),
                   let pending = cursor.pendingBlobHashes {
                    for h in pending {
                        let norm = h.lowercased()
                        if SFMediaBlobStore.isValidHash(norm) {
                            liveHashes.insert(norm)
                        }
                    }
                }
                extractAnyHex64Hashes(from: data, into: &liveHashes)
            }
        }

        report.liveHashCount = liveHashes.count

        // 4. Sweep unreferenced blobs older than gracePeriod.
        guard let blobEntries = try? fm.contentsOfDirectory(
            at: blobStore.blobsDir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return report
        }

        let now = nowProvider()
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

        return report
    }

    private enum ScanMode {
        case assetHashField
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

    private static func scanFile(at url: URL, mode: ScanMode, into out: inout Set<String>) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var carry: [UInt8] = []
        do {
            while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
                var buffer = carry
                buffer.reserveCapacity(carry.count + chunk.count)
                buffer.append(contentsOf: chunk)
                switch mode {
                case .assetHashField:
                    extractAssetHashes(from: buffer, needle: assetHashNeedle, into: &out)
                    extractAssetHashes(from: buffer, needle: Array("\"ggbAssetHash\"".utf8), into: &out)
                }
                if buffer.count > overlapSize {
                    carry = Array(buffer[(buffer.count - overlapSize)...])
                } else {
                    carry = buffer
                }
            }
            return true
        } catch {
            return false
        }
    }

    private static func isHexByte(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46)
    }

    private static func extractAssetHashes(from bytes: [UInt8], needle: [UInt8], into out: inout Set<String>) {
        let n = bytes.count
        let m = needle.count
        guard n >= m + 67 else { return }

        var i = 0
        while i <= n - m {
            var matched = true
            for j in 0..<m where bytes[i + j] != needle[j] {
                matched = false
                break
            }
            if matched {
                var p = i + m
                while p < n && (bytes[p] == 0x20 || bytes[p] == 0x09 || bytes[p] == 0x0A || bytes[p] == 0x0D) { p += 1 }
                if p < n && bytes[p] == 0x3A { // ':'
                    p += 1
                    while p < n && (bytes[p] == 0x20 || bytes[p] == 0x09 || bytes[p] == 0x0A || bytes[p] == 0x0D) { p += 1 }
                    if p < n && bytes[p] == 0x22 { // '"'
                        p += 1
                        if p + 64 <= n {
                            var ok = true
                            for k in 0..<64 where !isHexByte(bytes[p + k]) {
                                ok = false
                                break
                            }
                            if ok, let str = String(bytes: bytes[p..<(p + 64)], encoding: .ascii) {
                                out.insert(str.lowercased())
                                i = p + 64
                                continue
                            }
                        }
                    }
                }
            }
            i += 1
        }
    }

    private static func extractAnyHex64Hashes(from data: Data, into out: inout Set<String>) {
        let bytes = Array(data)
        let n = bytes.count
        var i = 0
        while i < n {
            if isHexByte(bytes[i]) {
                let start = i
                while i < n && isHexByte(bytes[i]) { i += 1 }
                if i - start == 64, let str = String(bytes: bytes[start..<i], encoding: .ascii) {
                    out.insert(str.lowercased())
                }
            } else {
                i += 1
            }
        }
    }
}
