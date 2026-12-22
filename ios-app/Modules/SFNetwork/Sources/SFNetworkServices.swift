import Foundation
import Network
import Security

/// Bonjour/mDNS LAN discovery for `_sampifolio._tcp` (compatible with Android collab-server TCP 8787).
public final class LanDiscoveryService {
    private var browser: NWBrowser?
    public var onServersChanged: (([String]) -> Void)?

    public init() {}

    public func start() {
        let desc = NWBrowser.Descriptor.bonjour(type: "_sampifolio._tcp", domain: nil)
        let params = NWParameters.tcp
        let browser = NWBrowser(for: desc, using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case let .service(name, _, _, _) = result.endpoint {
                    return name
                }
                return nil
            }
            DispatchQueue.main.async {
                self?.onServersChanged?(names)
            }
        }
        browser.start(queue: .global(qos: .utility))
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }
}

/// Keychain helper for API keys, WebDAV passwords, and LAN pairing tokens.
public enum KeychainStore {
    public static func save(key: String, value: String, service: String = "com.sampifolio.ipad") {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        SecItemAdd(attrs as CFDictionary, nil)
    }

    public static func read(key: String, service: String = "com.sampifolio.ipad") -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

/// Minimal WebSocket collaboration client speaking the Android 8787 JSON protocol.
public final class CollabWebSocketClient {
    private var task: URLSessionWebSocketTask?
    public var onMessage: ((String) -> Void)?

    public init() {}

    public func connect(to url: URL) {
        let task = URLSession.shared.webSocketTask(with: url)
        self.task = task
        task.resume()
        receiveLoop()
    }

    public func send(_ text: String) {
        task?.send(.string(text)) { _ in }
    }

    public func disconnect() {
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    private func receiveLoop() {
        task?.receive { [weak self] result in
            if case let .success(.string(msg)) = result {
                DispatchQueue.main.async { self?.onMessage?(msg) }
                self?.receiveLoop()
            }
        }
    }
}
