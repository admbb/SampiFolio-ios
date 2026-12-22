import Foundation
import Network
import Security
import CryptoKit

public struct DiscoveredCollabService: Equatable {
    public let name: String
    public let type: String
    public let domain: String
    public let requiresUserVerification: Bool

    public init(name: String, type: String, domain: String, requiresUserVerification: Bool = true) {
        self.name = name
        self.type = type
        self.domain = domain
        self.requiresUserVerification = requiresUserVerification
    }
}

/// Bonjour/mDNS LAN discovery for `_sampifolio._tcp` (compatible with Android collab-server TCP 8787).
/// Discovery alone never auto-connects: users must verify and explicitly select a room (H3 fix).
public final class LanDiscoveryService {
    private var browser: NWBrowser?
    public var onServersChanged: (([DiscoveredCollabService]) -> Void)?

    public init() {}

    public func start() {
        let desc = NWBrowser.Descriptor.bonjour(type: "_sampifolio._tcp", domain: nil)
        let params = NWParameters.tcp
        let browser = NWBrowser(for: desc, using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let services = results.compactMap { result -> DiscoveredCollabService? in
                if case let .service(name, type, domain, _) = result.endpoint {
                    return DiscoveredCollabService(name: name, type: type, domain: domain)
                }
                return nil
            }
            DispatchQueue.main.async {
                self?.onServersChanged?(services)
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

/// Keychain helper using explicit `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
/// and atomic update-then-add semantics (M1 fix).
public enum KeychainStore {
    @discardableResult
    public static func save(key: String, value: String, service: String = "com.sampifolio.ipad") -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        guard updateStatus == errSecItemNotFound else {
            return false
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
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

    @discardableResult
    public static func delete(key: String, service: String = "com.sampifolio.ipad") -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Transport and payload security policy for LAN/WAN collaboration (H3 fix).
public enum CollabSecurityPolicy {
    public static let maxMessageBytes = 4 * 1024 * 1024

    public static func isAllowedEndpoint(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            return false
        }
        if scheme == "wss" { return true }
        guard scheme == "ws" else { return false }
        return isTrustedLocalHost(host)
    }

    public static func isTrustedLocalHost(_ host: String) -> Bool {
        if host == "localhost" || host == "127.0.0.1" || host == "::1" {
            return true
        }
        if host.hasSuffix(".local") || host.hasSuffix(".ts.net") {
            return true
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else {
            return false
        }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        return false
    }

    /// Optional AES-256-GCM framing matching Android encrypted room mode.
    public static func sealAESGCM(plaintext: Data, keyData: Data) throws -> Data {
        let key = SymmetricKey(data: keyData)
        let box = try AES.GCM.seal(plaintext, using: key)
        guard let combined = box.combined else { throw CryptoKitError.authenticationFailure }
        return combined
    }

    public static func openAESGCM(combined: Data, keyData: Data) throws -> Data {
        let key = SymmetricKey(data: keyData)
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(box, using: key)
    }

    public static func isValidJsonEnvelope(_ text: String) -> Bool {
        let bytes = text.utf8.count
        guard bytes > 0, bytes <= maxMessageBytes,
              let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let type = obj["type"] as? String, type.isEmpty || type.count > 64 {
            return false
        }
        return true
    }
}

/// Hardened WebSocket collaboration client speaking Android 8787 JSON protocol (H3 fix).
public final class CollabWebSocketClient: NSObject, URLSessionDelegate {
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var pinnedCertSha256Hex: String?
    public var onMessage: ((String) -> Void)?
    public var onError: ((String) -> Void)?

    public override init() {
        super.init()
    }

    @discardableResult
    public func connect(
        to url: URL,
        authToken: String? = nil,
        pinnedCertSha256Hex: String? = nil
    ) -> Bool {
        guard CollabSecurityPolicy.isAllowedEndpoint(url) else {
            onError?("Refused insecure non-LAN WebSocket endpoint")
            return false
        }
        self.pinnedCertSha256Hex = pinnedCertSha256Hex?.lowercased()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session

        var request = URLRequest(url: url)
        if let token = authToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = CollabSecurityPolicy.maxMessageBytes
        self.task = task
        task.resume()
        receiveLoop()
        return true
    }

    public func send(_ text: String) {
        guard CollabSecurityPolicy.isValidJsonEnvelope(text) else {
            onError?("Refused invalid or oversized collaboration payload")
            return
        }
        task?.send(.string(text)) { [weak self] err in
            if let err = err {
                DispatchQueue.main.async { self?.onError?(err.localizedDescription) }
            }
        }
    }

    public func disconnect() {
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard let expectedPin = pinnedCertSha256Hex,
              challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let certData = SecCertificateCopyData(leaf) as Data
        let digestHex = SHA256.hash(data: certData).map { String(format: "%02x", $0) }.joined()
        if digestHex == expectedPin {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    private func receiveLoop() {
        task?.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(.string(let msg)):
                guard CollabSecurityPolicy.isValidJsonEnvelope(msg) else {
                    DispatchQueue.main.async { self.onError?("Dropped malformed collaboration frame") }
                    self.receiveLoop()
                    return
                }
                DispatchQueue.main.async { self.onMessage?(msg) }
                self.receiveLoop()
            case .success(.data):
                self.receiveLoop()
            case .failure(let err):
                DispatchQueue.main.async { self.onError?(err.localizedDescription) }
            @unknown default:
                self.receiveLoop()
            }
        }
    }
}
