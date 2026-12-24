import UIKit
import CryptoKit
import SFCollabFeature
import CSampiFolioCore

/// The relay routes opaque bodies. Exchange WAL only with peers announcing the same
/// extension and notebook. An Android delta batch is never interpreted as a WAL.
@MainActor
final class RoomSync {
    private struct Frame: Codable {
        let type: String
        var room: String?
        var id: String?
        var create: Bool?
        var name: String?
        var client: String?
        var encrypted: Bool?
        var host: Bool?
        var hostSecret: String?
        var viewToken: String?
        var edit: Bool?
        var from: String?
        var to: String?
        var body: String?
        var webViewers: Int?
        var list: [Member]?
    }
    private struct Member: Codable {
        let id: String
        let role: String
    }
    private struct Packet: Codable {
        let sfWalV1: String
        var data: Data?
        var viewport: ViewportSync?
        var assetHash: String?
        var assetName: String?
    }

    struct ViewportSync: Codable, Equatable {
        let pageIndex: UInt32
        let centerX: Double
        let centerY: Double
        let scale: Double
    }

    private let panel: CollabRoomViewController
    private var timer: Timer?
    private var clientID = ""
    private var room: String?
    private var book = ""
    private var peers = Set<String>()
    private var writers = Set<String>()
    private var sent: UInt64?
    private var sendingVersion: UInt64?
    private let codec = DispatchQueue(label: "org.sampifolio.room")
    private var session = UUID()
    var snapshot: (() -> (UInt64, Data)?)?
    var revision: (() -> UInt64?)?
    var receive: ((Data) -> Void)?
    var isFollowingViewport = true
    var onReceiveViewport: ((ViewportSync) -> Void)?
    var onReceiveAsset: ((String, String, Data) -> Void)?
    var onRoomJoined: ((String, Bool) -> Void)?
    var onWebViewerCountChanged: ((Int) -> Void)?

    private var isHost = false
    private var hostID: String?
    private(set) var webViewerCount = 0
    private var hostSecret: String?
    private var savedHostSecretByRoom: [String: String] = [:]
    private var latestUploadedRevByPage: [Int: UInt64] = [:]
    var hosting: Bool { isHost }
    private var lastViewportSentAt: CFTimeInterval = 0
    private var sentAssetHashes = Set<String>()
    private var receivedAssetHashes = Set<String>()

    init(_ panel: CollabRoomViewController) {
        self.panel = panel
        panel.onConnected = { [weak self] code in self?.join(code) }
        panel.onDisconnected = { [weak self] in self?.stop() }
        panel.onRemoteEnvelope = { [weak self] raw in self?.decode(raw) }
    }

    func configure(notebook: String) { book = notebook }

    func stop() {
        session = UUID()
        timer?.invalidate()
        timer = nil
        room = nil
        isHost = false
        hostID = nil
        hostSecret = nil
        webViewerCount = 0
        latestUploadedRevByPage.removeAll()
        panel.setExternalRelayHostActive(false, roomCode: "")
        onWebViewerCountChanged?(0)
        lastViewportSentAt = 0
        sent = nil
        sendingVersion = nil
        peers.removeAll()
        writers.removeAll()
        sentAssetHashes.removeAll()
        receivedAssetHashes.removeAll()
    }

    deinit { timer?.invalidate() }

    private func join(_ code: String) {
        stop()
        clientID = UUID().uuidString
        panel.showStatus("正在申请加入房间…")
        let secret = panel.embeddedHostSecret ?? savedHostSecretByRoom[code]
        send(Frame(type: "join", room: code, id: clientID, create: code.isEmpty,
                   name: "SampiFolio iPad", client: "ipad", encrypted: false, hostSecret: secret))
    }

    private func send(_ frame: Frame, packet: Packet? = nil, completion: ((Bool) -> Void)? = nil) {
        let key = session
        codec.async {
            var value = frame
            if let packet, let payload = try? JSONEncoder().encode(packet) {
                value.body = String(decoding: payload, as: UTF8.self)
            }
            guard let raw = try? JSONEncoder().encode(value) else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == key else {
                    completion?(false)
                    return
                }
                guard raw.count < 2 * 1024 * 1024 else {
                    self.panel.showStatus("当前笔记超出中继单条消息 2 MiB 上限，未发送。")
                    completion?(false)
                    return
                }
                self.panel.send(raw)
                completion?(true)
            }
        }
    }

    private func decode(_ raw: Data) {
        let key = session
        codec.async {
            guard let frame = try? JSONDecoder().decode(Frame.self, from: raw) else { return }
            var packet = frame.body.flatMap { try? JSONDecoder().decode(Packet.self, from: Data($0.utf8)) }
            if frame.type == "room_asset", var assetPacket = packet {
                guard let rawHash = assetPacket.assetHash?.lowercased(),
                      let data = assetPacket.data,
                      data.count <= 1_200_000,
                      rawHash.count == 64,
                      rawHash.allSatisfy({ $0.isHexDigit }) else { return }
                let actualHash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard actualHash == rawHash else { return }
                assetPacket.assetHash = rawHash
                assetPacket.assetName = Self.sanitizeAssetName(assetPacket.assetName ?? "")
                packet = assetPacket
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == key else { return }
                self.handle(frame, packet)
            }
        }
    }

    private static func sanitizeAssetName(_ raw: String) -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
        let cleaned = base
            .replacingOccurrences(of: "..", with: "_")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = cleaned.unicodeScalars.filter { scalar in
            let v = scalar.value
            return v >= 0x20 && v != 0x7F && scalar != ":" && scalar != "*" && scalar != "?" && scalar != "\"" && scalar != "<" && scalar != ">" && scalar != "|"
        }
        let result = String(String.UnicodeScalarView(allowed)).trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isEmpty || result == "." || result == ".." {
            return "asset-\(UUID().uuidString.prefix(8))"
        }
        return String(result.prefix(128))
    }

    private func handle(_ frame: Frame, _ packet: Packet?) {
        if frame.type == "joined", room == nil, let code = frame.room, code.count == 6,
           panel.roomCode.isEmpty || code == panel.roomCode {
            room = code
            if let assigned = frame.id, !assigned.isEmpty {
                clientID = assigned
            }
            isHost = (frame.host == true)
            hostSecret = frame.hostSecret
            if isHost, let secret = frame.hostSecret, !secret.isEmpty {
                savedHostSecretByRoom[code] = secret
            }
            panel.setExternalRelayHostActive(isHost, roomCode: code, viewToken: frame.viewToken ?? "")
            panel.updateSessionConnected(room: code, isHost: isHost, memberCount: nil, webViewers: webViewerCount)
            onRoomJoined?(code, isHost)
            if isHost && panel.permitRoomEdits { send(Frame(type: "policy", edit: true)) }
            timer?.invalidate()
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.publish() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            return
        }
        guard let room else { return }
        if frame.type == "members", let members = frame.list {
            hostID = members.first(where: { $0.role == "HOST" })?.id
            writers = Set(members.filter { $0.role == "HOST" || $0.role == "EDITOR" }.map { $0.id })
            peers.formIntersection(members.map { $0.id })
            let nextWebCount = frame.webViewers ?? 0
            if nextWebCount != webViewerCount {
                webViewerCount = nextWebCount
                onWebViewerCountChanged?(nextWebCount)
            }
            panel.updateMemberCount(members.count, webViewers: nextWebCount)
            let viewerSuffix = nextWebCount > 0 ? " · 观看 \(nextWebCount)" : ""
            panel.showStatus("房间 \(room) · \(members.count) 人\(viewerSuffix) · \(writers.contains(clientID) ? "可编辑" : "只读")")
            send(Frame(type: "sync_vector"), packet: Packet(sfWalV1: book))
            return
        }
        guard let peer = frame.from, peer != clientID, let packet, packet.sfWalV1 == book else { return }
        if frame.type == "sync_vector" {
            if peers.insert(peer).inserted {
                sent = nil
                sendingVersion = nil
            }
        } else if frame.type == "delta_batch", writers.contains(peer), let data = packet.data {
            receive?(data)
        } else if frame.type == "viewport_sync", !isHost, isFollowingViewport, peer == hostID, let vp = packet.viewport,
                  vp.scale.isFinite, vp.scale >= 0.1, vp.scale <= 8.0, vp.centerX.isFinite, vp.centerY.isFinite {
            onReceiveViewport?(vp)
        } else if frame.type == "room_asset", writers.contains(peer),
                  let hash = packet.assetHash, let name = packet.assetName, let data = packet.data,
                  data.count <= 1_200_000, !receivedAssetHashes.contains(hash) {
            receivedAssetHashes.insert(hash)
            onReceiveAsset?(hash, name, data)
        }
    }

    /// Sends a real-time browser viewer event (`web_stroke_live` / `web_stroke_end` / `web_laser`).
    /// Zero network traffic when `webViewerCount == 0` or not hosting.
    func sendWebEvent(_ payload: [String: Any]) {
        guard isHost, webViewerCount > 0, room != nil else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              data.count <= 2 * 1024 * 1024 else { return }
        panel.send(data)
    }

    /// Publishes a compressed JPEG page snapshot to browser viewers:
    /// - Embedded host mode: direct zero-copy memory write to `EmbeddedCollabHostServer`.
    /// - External relay mode: async `PUT /api/rooms/{room}/pages/{page}?rev={rev}&w={w}&h={h}` with `X-Host-Secret`.
    func publishWebPageSnapshot(pageIndex: Int, revision: UInt64, worldSize: CGSize, jpegData: Data) {
        guard isHost, let room else { return }
        let w = max(1, Int(worldSize.width.rounded()))
        let h = max(1, Int(worldSize.height.rounded()))
        if panel.isEmbeddedHostRunning {
            panel.updateEmbeddedPageSnapshot(pageIndex: pageIndex, revision: revision, worldWidth: w, worldHeight: h, jpegData: jpegData)
            return
        }
        guard let base = panel.activeRelayHTTPBaseURL,
              let secret = hostSecret, !secret.isEmpty,
              let url = URL(string: "\(base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/api/rooms/\(room)/pages/\(pageIndex)?rev=\(revision)&w=\(w)&h=\(h)") else {
            return
        }
        if let latest = latestUploadedRevByPage[pageIndex], revision <= latest {
            return
        }
        let isPNG = jpegData.count >= 4
            && jpegData[0] == 0x89 && jpegData[1] == 0x50
            && jpegData[2] == 0x4E && jpegData[3] == 0x47
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue(isPNG ? "image/png" : "image/jpeg", forHTTPHeaderField: "Content-Type")
        req.setValue(secret, forHTTPHeaderField: "X-Host-Secret")
        req.httpBody = jpegData
        let expectedSession = session
        URLSession.shared.dataTask(with: req) { [weak self] _, response, error in
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.session == expectedSession else { return }
                let prev = self.latestUploadedRevByPage[pageIndex] ?? 0
                if revision > prev {
                    self.latestUploadedRevByPage[pageIndex] = revision
                }
            }
        }.resume()
    }

    /// 60 ms throttled host camera relay aligned with Android `ViewportRelay.kt`.
    func broadcastViewport(_ vp: ViewportSync) {
        guard isHost, room != nil, (!peers.isEmpty || webViewerCount > 0) else { return }
        let now = CACurrentMediaTime()
        guard now - lastViewportSentAt >= 0.06 else { return }
        lastViewportSentAt = now
        send(Frame(type: "viewport_sync"), packet: Packet(sfWalV1: book, viewport: vp))
    }

    /// Deduplicated room asset transfer aligned with Android `RoomAssets.kt`.
    func broadcastAsset(hash: String, name: String, data: Data) {
        guard writers.contains(clientID), room != nil, !peers.isEmpty,
              data.count <= 1_200_000, sentAssetHashes.insert(hash).inserted else { return }
        for peer in peers {
            send(Frame(type: "room_asset", to: peer), packet: Packet(sfWalV1: book, data: data, assetHash: hash, assetName: name))
        }
    }

    private func publish() {
        guard writers.contains(clientID), !peers.isEmpty, let current = revision?(), current != sent,
              current != sendingVersion,
              let (version, data) = snapshot?() else { return }
        sendingVersion = version
        var remaining = peers.count
        var anySucceeded = false
        let key = session
        for peer in peers {
            send(Frame(type: "delta_batch", to: peer), packet: Packet(sfWalV1: book, data: data)) { [weak self] ok in
                guard let self, self.session == key else { return }
                if ok { anySucceeded = true }
                remaining -= 1
                if remaining == 0 {
                    if self.sendingVersion == version { self.sendingVersion = nil }
                    if anySucceeded, (self.sent == nil || version > self.sent!) {
                        self.sent = version
                    }
                }
            }
        }
    }
}
