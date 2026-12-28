import Foundation

/// Inject a separate credential store in tests. No secrets are cached here.
public struct SFSettingsCredentials {
    public enum Failure: LocalizedError {
        case unavailable, invalid, stale
        public var errorDescription: String? {
            switch self {
            case .unavailable: return "无法访问钥匙串，请解锁设备后重试。"
            case .invalid: return "密钥格式无效，请检查空格、换行及特殊字符。"
            case .stale: return "配置已在其他窗口更改，请重新载入后再编辑。"
            }
        }
    }

    public let read: (String) throws -> String?
    private let write: (String, String?) -> Bool

    public init(read: @escaping (String) throws -> String?, write: @escaping (String, String?) -> Bool) {
        self.read = read
        self.write = write
    }

    public static let live = Self(read: { try KeychainStore.readChecked(key: $0) }) { key, value in
        if let value { return KeychainStore.save(key: key, value: value) }
        return KeychainStore.delete(key: key)
    }

    /// nil explicitly removes an item. Empty form submissions never call this method.
    public func replace(_ key: String, with value: String?) throws {
        if let value, value.isEmpty || !value.utf8.allSatisfy({ (33...126).contains($0) }) {
            throw Failure.invalid
        }
        guard write(key, value) else { throw Failure.unavailable }
    }
}
