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
        if let cached = memoryCache.object(forKey: key) {
            let data = cached as Data
            if verifyChecksum && Self.sha256Hex(data) != norm {
                memoryCache.removeObject(forKey: key)
                return nil
            }
            return data
        }
        let target = blobsDir.appendingPathComponent(norm)
        guard let data = try? Data(contentsOf: target),
              !data.isEmpty,
              data.count <= Self.maxBlobBytes else {
            return nil
        }
        if verifyChecksum && Self.sha256Hex(data) != norm {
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

    private func writeAtomicallyIfMissing(data: Data, hash: String) throws {
        let fm = FileManager.default
        let target = blobsDir.appendingPathComponent(hash)
        let targetExists = fm.fileExists(atPath: target.path)
        if targetExists,
           let existing = try? Data(contentsOf: target),
           existing.count == data.count,
           Self.sha256Hex(existing) == hash {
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
