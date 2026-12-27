import Foundation

/// FileManager attributes use the directory entry itself, without following
/// a final symlink or reusing cached URL resource values.
enum SFStorageFile {
    struct Stamp: Equatable {
        let inode: UInt64
        let size: UInt64
        let modified: Date
    }

    /// Only ENOENT is absence. A directory, symlink or unreadable file is an error.
    static func stampIfPresent(_ url: URL) throws -> Stamp? {
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let inode = attrs[.systemFileNumber] as? NSNumber,
              let size = attrs[.size] as? NSNumber,
              let date = attrs[.modificationDate] as? Date else {
            throw CocoaError(.fileReadUnknown)
        }
        return Stamp(inode: inode.uint64Value, size: size.uint64Value, modified: date)
    }

    static func isDirectory(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return attrs[.type] as? FileAttributeType == .typeDirectory
    }

    /// Delete files only. In particular, never recursively remove a directory
    /// that happens to have the name of a WAL, thumbnail or cover.
    static func removeIfPresent(_ url: URL) -> Bool {
        do {
            guard try stampIfPresent(url) != nil else { return true }
            try FileManager.default.removeItem(at: url)
            return try stampIfPresent(url) == nil
        } catch {
            return false
        }
    }

    static func publish(_ staged: URL, to destination: URL) throws {
        let fm = FileManager.default
        guard try stampIfPresent(staged) != nil else { throw CocoaError(.fileReadNoSuchFile) }
        if try stampIfPresent(destination) != nil {
            _ = try fm.replaceItemAt(destination, withItemAt: staged, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: staged, to: destination)
        }
    }
}
