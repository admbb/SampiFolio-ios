import Foundation
import CryptoKit

public enum SFMediaBlobError: LocalizedError, Equatable {
    case emptyData
    case exceedsMaxSize(actual: Int, limit: Int)
    case invalidHash(String)
    case hashMismatch(expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .emptyData:
            return "图片内容为空，无法写入本地存储。"
        case .exceedsMaxSize(let actual, let limit):
            return "图片体积（\(actual) 字节）超过单张上限（\(limit) 字节）。"
        case .invalidHash(let hash):
            return "无效的资源哈希：\(hash)"
        case .hashMismatch(let expected, let actual):
            return "资源摘要校验失败（期望 \(expected.prefix(12))，实际 \(actual.prefix(12))）。"
        }
    }
}

/// Content-addressed (SHA-256) external blob store reusing `<library.rootURL>/sync-blobs/<sha256>`.
/// Single source of truth for `.image` and `.geogebra` preview binary payloads.
public final class SFMediaBlobStore: @unchecked Sendable {
    public static let maxBlobBytes = 12 * 1024 * 1024
    public let blobsDir: URL
    private let memoryCache = NSCache<NSString, NSData>()

    public init(rootURL: URL) {
        self.blobsDir = rootURL.appendingPathComponent("sync-blobs", isDirectory: true)
        self.memoryCache.totalCostLimit = 48 * 1024 * 1024
        try? FileManager.default.createDirectory(at: self.blobsDir, withIntermediateDirectories: true)
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Strict 64-character lowercase hexadecimal SHA-256 validation.
    public static func isValidHash(_ hash: String) -> Bool {
        hash.count == 64 && hash.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66)
        }
    }

    @discardableResult
    public func put(_ data: Data) throws -> String {
        guard !data.isEmpty else { throw SFMediaBlobError.emptyData }
        guard data.count <= Self.maxBlobBytes else {
            throw SFMediaBlobError.exceedsMaxSize(actual: data.count, limit: Self.maxBlobBytes)
        }
        let hash = Self.sha256Hex(data)
        try writeAtomicallyIfMissing(data: data, hash: hash)
        memoryCache.setObject(data as NSData, forKey: hash as NSString, cost: data.count)
        return hash
    }

    public func putVerified(_ data: Data, expectedHash: String) throws {
        let norm = expectedHash.lowercased()
        guard Self.isValidHash(norm) else { throw SFMediaBlobError.invalidHash(expectedHash) }
        guard !data.isEmpty else { throw SFMediaBlobError.emptyData }
        guard data.count <= Self.maxBlobBytes else {
            throw SFMediaBlobError.exceedsMaxSize(actual: data.count, limit: Self.maxBlobBytes)
        }
        let actual = Self.sha256Hex(data)
        guard actual == norm else {
            throw SFMediaBlobError.hashMismatch(expected: norm, actual: actual)
        }
        try writeAtomicallyIfMissing(data: data, hash: norm)
        memoryCache.setObject(data as NSData, forKey: norm as NSString, cost: data.count)
    }

    public func load(hash: String, verifyChecksum: Bool = false) -> Data? {
        let norm = hash.lowercased()
        guard Self.isValidHash(norm) else { return nil }
        let key = norm as NSString
        // Integrity checks must inspect the durable copy, including after an
        // external overwrite or deletion while this instance still has a cache.
        if !verifyChecksum, let cached = memoryCache.object(forKey: key) {
            return cached as Data
        }
        let target = blobsDir.appendingPathComponent(norm)
        guard let data = Self.readBounded(target), Self.sha256Hex(data) == norm else {
            memoryCache.removeObject(forKey: key)
            return nil
        }
        memoryCache.setObject(data as NSData, forKey: key, cost: data.count)
        return data
    }

    public func resolve(assetHash: String?, fallbackInline: Data) -> Data? {
        if let hash = assetHash, let disk = load(hash: hash) {
            return disk
        }
        return fallbackInline.isEmpty ? nil : fallbackInline
    }

    public func exists(hash: String) -> Bool {
        guard let url = blobURL(for: hash) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    public func blobURL(for hash: String) -> URL? {
        let norm = hash.lowercased()
        guard Self.isValidHash(norm) else { return nil }
        return blobsDir.appendingPathComponent(norm)
    }

    public func purgeMemoryCache() {
        memoryCache.removeAllObjects()
    }

    static func readBounded(_ url: URL) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1...maxBlobBytes).contains(size),
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: size + 1), data.count == size else { return nil }
        return data
    }

    private func writeAtomicallyIfMissing(data: Data, hash: String) throws {
        let transactions = SFStorageTransactions.shared
        transactions.lock.lock()
        defer { transactions.lock.unlock() }
        transactions.mediaGeneration &+= 1
        let fm = FileManager.default
        let target = blobsDir.appendingPathComponent(hash)
        var directory: ObjCBool = false
        let targetExists = fm.fileExists(atPath: target.path, isDirectory: &directory)
        guard !directory.boolValue else { throw CocoaError(.fileWriteUnknown) }
        if targetExists,
           let existing = Self.readBounded(target), existing == data {
            // Reusing an old orphan gives its new WAL reference time to commit.
            try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
            return
        }
        try fm.createDirectory(at: blobsDir, withIntermediateDirectories: true)
        let tmp = blobsDir.appendingPathComponent(".\(hash).\(UUID().uuidString).tmp")
        do {
            fm.createFile(atPath: tmp.path, contents: nil)
            let handle = try FileHandle(forWritingTo: tmp)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            if targetExists {
                _ = try fm.replaceItemAt(target, withItemAt: tmp)
            } else {
                do {
                    try fm.moveItem(at: tmp, to: target)
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    _ = try fm.replaceItemAt(target, withItemAt: tmp)
                }
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }
}
