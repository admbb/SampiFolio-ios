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
        stop()
        let desc = NWBrowser.Descriptor.bonjour(type: "_sampifolio._tcp", domain: nil)
        let params = NWParameters.tcp
        let browser = NWBrowser(for: desc, using: params)
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            let services = results.compactMap { result -> DiscoveredCollabService? in
                if case let .service(name, type, domain, _) = result.endpoint {
                    return DiscoveredCollabService(name: name, type: type, domain: domain)
                }
                return nil
            }
            DispatchQueue.main.async {
                guard let self, let browser, self.browser === browser else { return }
                self.onServersChanged?(services)
            }
        }
        self.browser = browser
        browser.start(queue: .global(qos: .utility))
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }

    deinit { stop() }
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
    public static let maxMessageBytes = 8 * 1024 * 1024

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
        if host.hasSuffix(".local") {
            return true
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4, labels.allSatisfy({ label in
            !label.isEmpty && label.count <= 3 && (label.count == 1 || label.first != "0") &&
                label.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return false }
        let parts = labels.compactMap { Int($0) }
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
        let utf8 = text.utf8
        guard !utf8.isEmpty, utf8.count <= maxMessageBytes else {
            return false
        }
        // Fast structural check before allocating/parsing JSON.
        let isWhitespace: (UInt8) -> Bool = { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
        guard let first = utf8.first(where: { !isWhitespace($0) }), first == 0x7B,
              let last = utf8.reversed().first(where: { !isWhitespace($0) }), last == 0x7D else {
            return false
        }
        let data = Data(utf8)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let type = obj["type"] as? String, type.isEmpty || type.count > 64 {
            return false
        }
        return true
    }
}

/// Hardened WebSocket collaboration client speaking Android 8787 JSON protocol (H3 fix).
public final class CollabWebSocketClient: NSObject {
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var pinnedCertSha256Hex: String?
    private var connectionID = UUID()
    private var connected = false
    private let trafficLock = NSLock()
    private var totalBytesSent: UInt64 = 0
    private var totalBytesReceived: UInt64 = 0
    public func trafficSnapshot() -> (sent: UInt64, received: UInt64) {
        trafficLock.lock(); defer { trafficLock.unlock() }
        return (totalBytesSent, totalBytesReceived)
    }
    public func resetTrafficCounters() {
        trafficLock.lock(); defer { trafficLock.unlock() }
        totalBytesSent = 0; totalBytesReceived = 0
    }
    public var onMessage: ((String) -> Void)?
    public var onError: ((String) -> Void)?
    public var onWarning: ((String) -> Void)?
    public var onConnected: (() -> Void)?
    public var onDisconnected: (() -> Void)?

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
        guard url.scheme?.lowercased() == "wss" || (authToken ?? "").isEmpty else {
            onError?("Bearer token requires wss")
            return false
        }
        disconnect()
        let id = UUID()
        connectionID = id
        self.pinnedCertSha256Hex = pinnedCertSha256Hex?.isEmpty == false ? pinnedCertSha256Hex?.lowercased() : nil
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        let delegate = CollabTrustDelegate(pin: self.pinnedCertSha256Hex)
        delegate.onOpen = { [weak self] in DispatchQueue.main.async {
            guard let self = self, self.connectionID == id else { return }
            self.connected = true
            self.onConnected?()
        } }
        delegate.onClose = { [weak self] in DispatchQueue.main.async {
            guard let self, self.connectionID == id else { return }
            self.transportClosed()
        } }
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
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

    private func transportClosed() {
        connectionID = UUID()
        connected = false
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        onDisconnected?()
    }

    public func send(_ text: String, completion: ((Bool) -> Void)? = nil) {
        guard CollabSecurityPolicy.isValidJsonEnvelope(text) else {
            onWarning?("Refused invalid or oversized collaboration payload")
            completion?(false)
            return
        }
        guard let task, connected else { completion?(false); return }
        let id = connectionID
        trafficLock.lock(); totalBytesSent &+= UInt64(text.utf8.count); trafficLock.unlock()
        task.send(.string(text)) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.connectionID == id else { completion?(false); return }
                completion?(error == nil)
                if let error, self.connectionID == id {
                    self.onError?(error.localizedDescription)
                    self.transportClosed()
                }
            }
        }
    }

    public func disconnect() {
        resetTrafficCounters()
        connectionID = UUID()
        if connected { connected = false; onDisconnected?() }
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func receiveLoop() {
        guard let currentTask = task else { return }
        currentTask.receive { [weak self, weak currentTask] result in
            // Validate large JSON envelopes off the main thread before hopping to main.
            let prevalidatedMessage: String?
            let droppedMalformed: Bool
            if case .success(.string(let msg)) = result {
                if CollabSecurityPolicy.isValidJsonEnvelope(msg) {
                    prevalidatedMessage = msg
                    droppedMalformed = false
                } else {
                    prevalidatedMessage = nil
                    droppedMalformed = true
                }
            } else {
                prevalidatedMessage = nil
                droppedMalformed = false
            }
            DispatchQueue.main.async {
                guard let self = self, let currentTask = currentTask, self.task === currentTask else { return }
                self.trafficLock.lock()
                switch result {
                case .success(.string(let text)): self.totalBytesReceived &+= UInt64(text.utf8.count)
                case .success(.data(let data)): self.totalBytesReceived &+= UInt64(data.count)
                default: break
                }
                self.trafficLock.unlock()
                switch result {
                case .success(.string):
                    if droppedMalformed {
                        self.onWarning?("Dropped malformed collaboration frame")
                    } else if let msg = prevalidatedMessage {
                        self.onMessage?(msg)
                    }
                    self.receiveLoop()
                case .success(.data):
                    self.receiveLoop()
                case .failure(let err):
                    self.onError?(err.localizedDescription)
                    self.transportClosed()
                @unknown default:
                    self.receiveLoop()
                }
            }
        }
    }

    deinit { disconnect() }
}

private final class CollabTrustDelegate: NSObject, URLSessionWebSocketDelegate {
    private let pin: String?
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?
    init(pin: String?) { self.pin = pin }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) { onOpen?() }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) { onClose?() }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard let expectedPin = pin, challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        // Verify explicit leaf SHA-256 pin first so pinned self-signed LAN certs are not rejected
        // prematurely by default system CA evaluation.
        let certData = SecCertificateCopyData(leaf) as Data
        let digestHex = SHA256.hash(data: certData).map { String(format: "%02x", $0) }.joined()
        guard digestHex == expectedPin.lowercased() else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        // Accept if system trust passes (valid CA-signed cert within validity period).
        if SecTrustEvaluateWithError(trust, nil) {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        // Otherwise verify leaf certificate validity dates and signature against the pinned leaf
        // (or presented chain root) using a basic X.509 policy for self-signed LAN classroom certs.
        var pinnedTrust: SecTrust?
        let status = SecTrustCreateWithCertificates(chain as CFArray, SecPolicyCreateBasicX509(), &pinnedTrust)
        guard status == errSecSuccess, let evalTrust = pinnedTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let anchor = chain.count > 1 ? chain.last! : leaf
        SecTrustSetAnchorCertificates(evalTrust, [anchor] as CFArray)
        SecTrustSetAnchorCertificatesOnly(evalTrust, true)
        if SecTrustEvaluateWithError(evalTrust, nil) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

}
