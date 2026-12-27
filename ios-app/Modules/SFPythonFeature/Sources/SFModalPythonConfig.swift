import Foundation
import SFNetwork

public extension Notification.Name {
    static let sfModalPythonConfigDidChange = Notification.Name("sf.python.modal.configDidChange")
}

/// Execution engine selection for the Python math workbench.
public enum SFPythonExecutionMode: String, CaseIterable, Equatable {
    case offline
    case modalCloud
}

/// Abstraction over Keychain storage so unit tests can run deterministically without host Keychain entitlements.
public protocol SFModalCredentialStoring: AnyObject {
    @discardableResult
    func save(key: String, value: String) -> Bool
    func read(key: String) -> String?
    @discardableResult
    func delete(key: String) -> Bool
}

public final class SFKeychainModalCredentialStore: SFModalCredentialStoring {
    public let service: String

    public init(service: String = "com.sampifolio.ipad.python.modal") {
        self.service = service
    }

    @discardableResult
    public func save(key: String, value: String) -> Bool {
        KeychainStore.save(key: key, value: value, service: service)
    }

    public func read(key: String) -> String? {
        KeychainStore.read(key: key, service: service)
    }

    @discardableResult
    public func delete(key: String) -> Bool {
        KeychainStore.delete(key: key, service: service)
    }
}

/// Persistent configuration and Keychain-backed credentials for Modal cloud Python execution.
/// Secrets (`Modal-Key` / `Modal-Secret`) are strictly stored in Keychain, never in `UserDefaults` or logs.
public final class SFModalPythonConfig {
    public static let shared = SFModalPythonConfig()

    public static let executionModeKey = "sf.python.executionMode"
    public static let endpointKey = "sf.python.modal.endpoint"
    public static let modalKeyAccount = "sf.python.modal.key"
    public static let modalSecretAccount = "sf.python.modal.secret"

    private let defaults: UserDefaults
    private let credentialStore: SFModalCredentialStoring
    private let lock = NSLock()

    public init(
        defaults: UserDefaults = .standard,
        credentialStore: SFModalCredentialStoring = SFKeychainModalCredentialStore()
    ) {
        self.defaults = defaults
        self.credentialStore = credentialStore
    }

    /// Validates that an endpoint string is a well-formed `https://` URL without embedded credentials or fragments.
    public static func validatedEndpointURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\\"),
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https",
              let host = components.host,
              !host.isEmpty,
              (1...65535).contains(components.port ?? 443),
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let url = components.url else {
            return nil
        }
        return url
    }

    public var executionMode: SFPythonExecutionMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let raw = defaults.string(forKey: Self.executionModeKey),
                  let mode = SFPythonExecutionMode(rawValue: raw) else {
                return .offline
            }
            return mode
        }
        set {
            lock.lock()
            defaults.set(newValue.rawValue, forKey: Self.executionModeKey)
            lock.unlock()
            postConfigDidChange()
        }
    }

    public var endpointURLString: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return (defaults.string(forKey: Self.endpointKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            lock.lock()
            if trimmed.isEmpty {
                defaults.removeObject(forKey: Self.endpointKey)
            } else {
                defaults.set(trimmed, forKey: Self.endpointKey)
            }
            lock.unlock()
            postConfigDidChange()
        }
    }

    public var validEndpointURL: URL? {
        Self.validatedEndpointURL(endpointURLString)
    }

    public var modalKey: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return (credentialStore.read(key: Self.modalKeyAccount) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            lock.lock()
            if trimmed.isEmpty {
                _ = credentialStore.delete(key: Self.modalKeyAccount)
            } else {
                _ = credentialStore.save(key: Self.modalKeyAccount, value: trimmed)
            }
            lock.unlock()
            postConfigDidChange()
        }
    }

    public var modalSecret: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return (credentialStore.read(key: Self.modalSecretAccount) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            lock.lock()
            if trimmed.isEmpty {
                _ = credentialStore.delete(key: Self.modalSecretAccount)
            } else {
                _ = credentialStore.save(key: Self.modalSecretAccount, value: trimmed)
            }
            lock.unlock()
            postConfigDidChange()
        }
    }

    static func validToken(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.allSatisfy { (33...126).contains($0) }
    }

    // Read all three fields under the same lock so a save cannot pair new
    // credentials with the old destination (or vice versa).
    func requestConfiguration() -> (endpoint: URL, key: String, secret: String)? {
        lock.lock()
        defer { lock.unlock() }
        return lockedConfiguration()
    }

    private func lockedConfiguration() -> (endpoint: URL, key: String, secret: String)? {
        guard let endpoint = Self.validatedEndpointURL(defaults.string(forKey: Self.endpointKey) ?? ""),
              let key = credentialStore.read(key: Self.modalKeyAccount),
              let secret = credentialStore.read(key: Self.modalSecretAccount),
              Self.validToken(key), Self.validToken(secret) else { return nil }
        return (endpoint, key, secret)
    }

    public var isConfigured: Bool { requestConfiguration() != nil }

    /// Attempts to persist the selected mode. Refuses switching to `.modalCloud` when credentials/URL are incomplete.
    @discardableResult
    public func selectMode(_ mode: SFPythonExecutionMode) -> Bool {
        lock.lock()
        if mode == .modalCloud && lockedConfiguration() == nil {
            lock.unlock()
            return false
        }
        defaults.set(mode.rawValue, forKey: Self.executionModeKey)
        lock.unlock()
        postConfigDidChange()
        return true
    }

    /// Commit the endpoint only after both Keychain writes succeed.
    @discardableResult
    public func saveConfiguration(endpoint: String, key: String, secret: String) -> Bool {
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validatedEndpointURL(trimmedEndpoint) != nil,
              Self.validToken(trimmedKey), Self.validToken(trimmedSecret) else {
            return false
        }
        lock.lock()
        let oldKey = credentialStore.read(key: Self.modalKeyAccount)
        guard credentialStore.save(key: Self.modalKeyAccount, value: trimmedKey) else {
            lock.unlock()
            return false
        }
        guard credentialStore.save(key: Self.modalSecretAccount, value: trimmedSecret) else {
            let restored = oldKey.map { credentialStore.save(key: Self.modalKeyAccount, value: $0) }
                ?? credentialStore.delete(key: Self.modalKeyAccount)
            if !restored {
                defaults.removeObject(forKey: Self.endpointKey)
                defaults.set(SFPythonExecutionMode.offline.rawValue, forKey: Self.executionModeKey)
            }
            lock.unlock()
            if !restored { postConfigDidChange() }
            return false
        }
        defaults.set(trimmedEndpoint, forKey: Self.endpointKey)
        lock.unlock()
        postConfigDidChange()
        return true
    }

    /// Removes Keychain proxy credentials (and optionally the saved endpoint URL) and resets mode to `.offline`.
    @discardableResult
    public func clearCredentials(clearEndpoint: Bool = false) -> Bool {
        lock.lock()
        let keyDeleted = credentialStore.delete(key: Self.modalKeyAccount)
        let secretDeleted = credentialStore.delete(key: Self.modalSecretAccount)
        let cleared = keyDeleted && secretDeleted
        if clearEndpoint || !cleared {
            defaults.removeObject(forKey: Self.endpointKey)
        }
        defaults.set(SFPythonExecutionMode.offline.rawValue, forKey: Self.executionModeKey)
        lock.unlock()
        postConfigDidChange()
        return cleared
    }

    private func postConfigDidChange() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .sfModalPythonConfigDidChange, object: self)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .sfModalPythonConfigDidChange, object: self)
            }
        }
    }
}
