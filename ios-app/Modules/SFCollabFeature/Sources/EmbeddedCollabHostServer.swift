import Foundation
import Darwin
import UIKit
import Network
import CoreImage
import Security
import SFNetwork

/// Native zero-dependency embedded WebSocket relay server listening on TCP port 8787,
/// advertising `_sampifolio._tcp` via Bonjour and speaking the exact `RoomSync` JSON protocol.
/// Runs strictly on LAN (never exposes tokens in plaintext or logs).
public final class EmbeddedCollabHostServer {
    public struct HostInfo: Equatable {
        public let port: UInt16
        public let roomCode: String
        public let lanIP: String
        public let urlString: String
        public let qrPayloadJSON: String
    }

    private final class ClientConn {
        let key = UUID()
        let connection: NWConnection
        var memberID: String?
        var name: String = "Guest"
        var isHost: Bool = false

        init(connection: NWConnection) {
            self.connection = connection
        }
    }

    public static let defaultPort: UInt16 = 8787

    public private(set) var isRunning = false
    public private(set) var info: HostInfo?
    public private(set) var hostSecret: String = ""
    public var allowEdits: Bool {
        get { queue.sync { allowEditsState } }
        set {
            queue.async { [weak self] in
                guard let self = self else { return }
                self.allowEditsState = newValue
                self.broadcastMembers()
            }
        }
    }
    private var allowEditsState = false

    public var onStatusChanged: ((String) -> Void)?
    public var onMemberCountChanged: ((Int) -> Void)?
    public var onStarted: ((HostInfo) -> Void)?
    public var onStopped: (() -> Void)?

    private let queue = DispatchQueue(label: "com.sampifolio.collab.host", qos: .userInitiated)
    private var listener: NWListener?
    private var clients: [UUID: ClientConn] = [:]
    private var roomCode: String = ""
    private var hostMemberAssigned = false

    public init() {}

    public func start(port: UInt16 = defaultPort) {
        queue.async { [weak self] in
            guard let self = self, !self.isRunning else { return }
            let code = Self.generateSixDigitCode()
            self.roomCode = code
            self.hostSecret = Self.generateHostSecret()
            self.hostMemberAssigned = false

            let wsOptions = NWProtocolWebSocket.Options()
            wsOptions.autoReplyPing = true
            wsOptions.maximumMessageSize = CollabSecurityPolicy.maxMessageBytes

            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                self.notifyStatus("端口无效：\(port)")
                return
            }

            do {
                let listener = try NWListener(using: params, on: nwPort)
                listener.service = NWListener.Service(name: "SampiFolio-\(code)", type: "_sampifolio._tcp")

                let ip = Self.localIPv4Address() ?? "127.0.0.1"
                let urlString = "ws://\(ip):\(port)/"
                let qrPayload = Self.makeQRPayload(url: urlString, room: code)
                let hostInfo = HostInfo(port: port, roomCode: code, lanIP: ip, urlString: urlString, qrPayloadJSON: qrPayload)

                listener.stateUpdateHandler = { [weak self] state in
                    guard let self = self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.info = hostInfo
                        DispatchQueue.main.async {
                            self.onStarted?(hostInfo)
                            self.onStatusChanged?("主机运行中 · \(urlString) · 房间 \(code)")
                            self.onMemberCountChanged?(0)
                        }
                    case .failed(let error):
                        self.stopLocked()
                        self.notifyStatus("主机启动失败：\(error.localizedDescription)")
                    case .cancelled:
                        break
                    default:
                        break
                    }
                }

                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }

                self.listener = listener
                listener.start(queue: self.queue)
            } catch {
                self.notifyStatus("无法监听 TCP \(port)：\(error.localizedDescription)")
            }
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    private func stopLocked() {
        let wasRunning = isRunning || listener != nil
        isRunning = false
        info = nil
        roomCode = ""
        hostSecret = ""
        hostMemberAssigned = false
        listener?.cancel()
        listener = nil
        for (_, client) in clients {
            client.connection.cancel()
        }
        clients.removeAll()
        if wasRunning {
            DispatchQueue.main.async { [weak self] in
                self?.onMemberCountChanged?(0)
                self?.onStopped?()
                self?.onStatusChanged?("协作主机已停止")
            }
        }
    }

    private func accept(_ connection: NWConnection) {
        let client = ClientConn(connection: connection)
        clients[client.key] = client
        connection.stateUpdateHandler = { [weak self, weak client] state in
            guard let self = self, let client = client else { return }
            switch state {
            case .ready:
                self.receiveNext(from: client)
            case .failed, .cancelled:
                self.remove(client)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func remove(_ client: ClientConn) {
        guard clients.removeValue(forKey: client.key) != nil else { return }
        if client.isHost { hostMemberAssigned = false }
        client.connection.cancel()
        broadcastMembers()
    }

    private func receiveNext(from client: ClientConn) {
        client.connection.receiveMessage { [weak self, weak client] content, context, isComplete, error in
            guard let self = self, let client = client else { return }
            if error != nil {
                self.remove(client)
                return
            }
            if isComplete, let data = content, !data.isEmpty {
                let isClose = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                    .flatMap { $0 as? NWProtocolWebSocket.Metadata }
                    .map { $0.opcode == .close } ?? false
                if isClose {
                    self.remove(client)
                    return
                }
                if data.count <= CollabSecurityPolicy.maxMessageBytes,
                   let text = String(data: data, encoding: .utf8),
                   CollabSecurityPolicy.isValidJsonEnvelope(text) {
                    self.handleFrame(text: text, from: client)
                }
            }
            self.receiveNext(from: client)
        }
    }

    private func handleFrame(text: String, from sender: ClientConn) {
        guard let data = text.data(using: .utf8),
              var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return
        }

        switch type {
        case "join":
            let requestedRoom = (obj["room"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isLoopback = Self.isLoopbackEndpoint(sender.connection.endpoint)
            let providedSecret = (obj["hostSecret"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if isLoopback {
                guard requestedRoom.isEmpty || requestedRoom == roomCode || (!hostSecret.isEmpty && providedSecret == hostSecret) else {
                    sendJSON(["type": "error", "message": "房间码不匹配"], to: sender)
                    return
                }
            } else {
                guard !roomCode.isEmpty, !requestedRoom.isEmpty, requestedRoom == roomCode else {
                    sendJSON(["type": "error", "message": "房间码不匹配或不能为空"], to: sender)
                    return
                }
            }
            let rawID = (obj["id"] as? String) ?? UUID().uuidString
            let safeID = Self.sanitizeIdentifier(rawID) ?? UUID().uuidString
            let safeName = String(((obj["name"] as? String) ?? "Guest").prefix(48))
            sender.memberID = safeID
            sender.name = safeName
            if isLoopback && !hostMemberAssigned && (providedSecret == nil || (!hostSecret.isEmpty && providedSecret == hostSecret)) {
                sender.isHost = true
                hostMemberAssigned = true
            }
            sendJSON([
                "type": "joined",
                "room": roomCode,
                "host": sender.isHost
            ], to: sender)
            broadcastMembers()

        case "policy":
            guard sender.isHost else { return }
            if let edit = obj["edit"] as? Bool {
                allowEditsState = edit
            }
            broadcastMembers()

        case "sync_vector":
            guard let senderID = sender.memberID else { return }
            obj["from"] = senderID
            relay(obj, excluding: sender.key)

        case "delta_batch":
            guard let senderID = sender.memberID, sender.isHost || allowEditsState else { return }
            obj["from"] = senderID
            if let targetID = obj["to"] as? String, !targetID.isEmpty {
                if let target = clients.values.first(where: { $0.memberID == targetID }) {
                    sendJSON(obj, to: target)
                }
            } else {
                relay(obj, excluding: sender.key)
            }

        default:
            break
        }
    }

    private func relay(_ obj: [String: Any], excluding excludedKey: UUID) {
        for (key, client) in clients where key != excludedKey && client.memberID != nil {
            sendJSON(obj, to: client)
        }
    }

    private func broadcastMembers() {
        let joined = clients.values.compactMap { client -> [String: String]? in
            guard let id = client.memberID else { return nil }
            let role = client.isHost ? "HOST" : (allowEditsState ? "EDITOR" : "VIEWER")
            return ["id": id, "name": client.name, "role": role]
        }
        let payload: [String: Any] = [
            "type": "members",
            "list": joined,
            "edit": allowEditsState,
            "follow": true
        ]
        for client in clients.values where client.memberID != nil {
            sendJSON(payload, to: client)
        }
        let count = joined.count
        DispatchQueue.main.async { [weak self] in
            self?.onMemberCountChanged?(count)
        }
    }

    private func sendJSON(_ obj: [String: Any], to client: ClientConn) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              data.count <= CollabSecurityPolicy.maxMessageBytes else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "ws-text", metadata: [meta])
        client.connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self, weak client] error in
            if error != nil, let client = client {
                self?.remove(client)
            }
        })
    }

    private func notifyStatus(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onStatusChanged?(text)
        }
    }

    deinit {
        listener?.cancel()
        clients.values.forEach { $0.connection.cancel() }
    }

    // MARK: - Helpers

    private static func generateSixDigitCode() -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let value = bytes.reduce(0 as UInt32) { ($0 << 8) | UInt32($1) }
        return String(format: "%06d", value % 1_000_000)
    }

    private static func generateHostSecret() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func isLoopbackEndpoint(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        let raw = "\(host)".split(separator: "%").first.map(String.init) ?? "\(host)"
        return raw == "127.0.0.1" || raw == "::1" || raw == "::ffff:127.0.0.1" || raw == "localhost"
    }

    private static func sanitizeIdentifier(_ raw: String) -> String? {
        guard !raw.isEmpty, raw.count <= 128 else { return nil }
        let allowed = raw.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (48...57).contains(v) || (65...90).contains(v) || (97...122).contains(v) || v == 45 || v == 95
        }
        return allowed ? raw : nil
    }

    private static func makeQRPayload(url: String, room: String) -> String {
        let dict: [String: String] = [
            "url": url,
            "room": room,
            "proto": "sf-wal-v1"
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else {
            return "\(url)#\(room)"
        }
        return text
    }

    public static func localIPv4Address() -> String? {
        var addrList: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrList) == 0, let first = addrList else { return nil }
        defer { freeifaddrs(addrList) }

        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            guard name != "lo0" else { continue }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            ) == 0 else { continue }

            let ip = String(cString: hostBuffer)
            guard CollabSecurityPolicy.isTrustedLocalHost(ip) else { continue }
            if name == "en0" { return ip }
            if fallback == nil { fallback = ip }
        }
        return fallback
    }
}

/// Pure CoreImage QR code generator (sharp nearest-neighbor rendering, zero external deps).
public enum CollabQRCodeGenerator {
    public static func makeImage(from text: String, size: CGFloat = 220) -> UIImage? {
        guard let data = text.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }

        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = max(1, (size / max(extent.width, extent.height)).rounded(.up))
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
