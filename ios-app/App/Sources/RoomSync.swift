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
        var message: String?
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
        var supportsReceipts: Bool?
        var version: UInt64?
        var receipt: UInt64?
        var transfer: String?
        var part: Int?
        var count: Int?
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
    private struct Pending {
        let version: UInt64
        let id: String
        var deadline: TimeInterval
    }
    private struct Assembly {
        let id: String
        let version: UInt64
        let count: Int
        var next = 0
        var bytes = Data()
        var deadline: TimeInterval
    }
    private static let chunkBytes = 700 * 1024
    private static let maxParts = 24
    private var assemblies: [String: Assembly] = [:]
    private var sent: [String: UInt64] = [:]
    private var sending: [String: Pending] = [:]
    private var modernPeers = Set<String>()
    private var blockedVersion: UInt64?
    private var legacyBlocked: [String: UInt64] = [:]
    private var previousTarget: String?
    private var queuedDecodeBytes = 0
    private var webUploads = Set<Int>()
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
    private var assets: [String: (name: String, data: Data)] = [:]
    private var assetOrder: [String] = []
    private var sentAssets: [String: Set<String>] = [:]
    private var sendingAssets = Set<String>()
    private var receivedAssetHashes = Set<String>()

    init(_ panel: CollabRoomViewController) {
        self.panel = panel
        panel.onConnected = { [weak self] code in self?.join(code) }
        panel.onDisconnected = { [weak self] in self?.stop() }
        panel.onRemoteEnvelope = { [weak self] raw in self?.decode(raw) }
    }

    func configure(notebook: String) {
        guard book != notebook else { return }
        book = notebook
        if room != nil {
            resetTransfers()
            peers.removeAll()
            send(Frame(type: "sync_vector"), packet: Packet(sfWalV1: book, supportsReceipts: true))
        }
    }

    private func resetTransfers() {
        session = UUID()
        assemblies.removeAll()
        sent.removeAll()
        sending.removeAll()
        blockedVersion = nil
        legacyBlocked.removeAll()
        previousTarget = nil
        modernPeers.removeAll()
        assets.removeAll()
        assetOrder.removeAll()
        sentAssets.removeAll()
        sendingAssets.removeAll()
        receivedAssetHashes.removeAll()
        webUploads.removeAll()
        latestUploadedRevByPage.removeAll()
    }

    func stop() {
        resetTransfers()
        timer?.invalidate()
        timer = nil
        room = nil
        isHost = false
        hostID = nil
        hostSecret = nil
        webViewerCount = 0
        panel.setExternalRelayHostActive(false, roomCode: "")
        onWebViewerCountChanged?(0)
        lastViewportSentAt = 0
        peers.removeAll()
        writers.removeAll()
    }

    deinit { timer?.invalidate() }

    private func join(_ code: String) {
        stop()
        clientID = UUID().uuidString
        panel.showStatus("正在申请加入房间…")
        let secret = panel.embeddedHostSecret ?? savedHostSecretByRoom[code]
        send(Frame(type: "join", room: code, id: clientID, create: code.isEmpty,
                   name: "SampiFolio iPad", client: "ipad", encrypted: false, hostSecret: secret))
        let key = session
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.session == key, self.room == nil else { return }
            self.panel.joinFailed("加入房间超时，请检查网络和房间码")
        }
    }

    private func send(_ frame: Frame, packet: Packet? = nil, completion: ((Bool) -> Void)? = nil) {
        let key = session
        codec.async {
            var value = frame
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            if let packet {
                guard let payload = try? encoder.encode(packet) else {
                    DispatchQueue.main.async { completion?(false) }
                    return
                }
                value.body = String(decoding: payload, as: UTF8.self)
            }
            guard let raw = try? encoder.encode(value) else {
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
                self.panel.send(raw, completion: completion)
            }
        }
    }

    private func decode(_ raw: Data) {
        let key = session
        let size = raw.count
        guard queuedDecodeBytes + size <= 16 * 1024 * 1024 else {
            panel.showStatus("协作消息积压，正在等待重传")
            return
        }
        queuedDecodeBytes += size
        codec.async { [weak self] in
            defer {
                DispatchQueue.main.async { [weak self] in self?.queuedDecodeBytes -= size }
            }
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

    nonisolated private static func sanitizeAssetName(_ raw: String) -> String {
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
        if frame.type == "error", room == nil {
            panel.joinFailed(frame.message ?? "加入房间失败")
            return
        }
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
            modernPeers.formIntersection(peers)
            legacyBlocked = legacyBlocked.filter { peers.contains($0.key) }
            sent = sent.filter { peers.contains($0.key) }
            sending = sending.filter { peers.contains($0.key) }
            assemblies = assemblies.filter { peers.contains($0.key) }
            sentAssets = sentAssets.filter { peers.contains($0.key) }
            let nextWebCount = frame.webViewers ?? 0
            if nextWebCount != webViewerCount {
                webViewerCount = nextWebCount
                onWebViewerCountChanged?(nextWebCount)
            }
            panel.updateMemberCount(members.count, webViewers: nextWebCount)
            let viewerSuffix = nextWebCount > 0 ? " · 观看 \(nextWebCount)" : ""
            panel.showStatus("房间 \(room) · \(members.count) 人\(viewerSuffix) · \(writers.contains(clientID) ? "可编辑" : "只读")")
            send(Frame(type: "sync_vector"), packet: Packet(sfWalV1: book, supportsReceipts: true))
            return
        }
        guard let peer = frame.from, peer != clientID, let packet, packet.sfWalV1 == book else { return }
        if let target = frame.to, !target.isEmpty, target != clientID { return }
        if frame.type == "sync_vector" {
            if let receipt = packet.receipt {
                guard let pending = sending[peer],
                      pending.version == receipt, pending.id == packet.transfer else { return }
                sent[peer] = receipt
                sending[peer] = nil
                return
            }
            if packet.supportsReceipts == true {
                modernPeers.insert(peer)
                legacyBlocked[peer] = nil
            }
            if peers.insert(peer).inserted {
                // Reply once so a peer changing notebooks also discovers us.
                send(Frame(type: "sync_vector", to: peer), packet: Packet(sfWalV1: book, supportsReceipts: true))
            }
        } else if frame.type == "delta_batch", writers.contains(peer), let data = packet.data {
            guard let receive else { return }
            if let id = packet.transfer {
                guard let version = packet.version, let count = packet.count, let part = packet.part,
                      (1...Self.maxParts).contains(count), (0..<count).contains(part),
                      data.count <= Self.chunkBytes else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if part == 0 {
                    assemblies[peer] = Assembly(id: id, version: version, count: count, deadline: now + 30)
                }
                guard assemblies[peer]?.id == id, assemblies[peer]?.version == version,
                      assemblies[peer]?.count == count, assemblies[peer]?.next == part,
                      assemblies.values.reduce(0, { $0 + $1.bytes.count }) + data.count <= 32 * 1024 * 1024 else { return }
                assemblies[peer]?.bytes.append(data)
                assemblies[peer]?.next += 1
                assemblies[peer]?.deadline = now + 30
                guard part + 1 == count, let complete = assemblies.removeValue(forKey: peer) else { return }
                receive(complete.bytes)
                // Receipt means delivered to the local callback, not disk durability.
                send(Frame(type: "sync_vector", to: peer),
                     packet: Packet(sfWalV1: book, receipt: version, transfer: id))
            } else {
                receive(data)
            }
        } else if frame.type == "viewport_sync", !isHost, isFollowingViewport, peer == hostID, let vp = packet.viewport,
                  vp.scale.isFinite, vp.scale >= 0.1, vp.scale <= 8.0, vp.centerX.isFinite, vp.centerY.isFinite {
            onReceiveViewport?(vp)
        } else if frame.type == "room_asset", writers.contains(peer),
                  let hash = packet.assetHash, let name = packet.assetName, let data = packet.data,
                  data.count <= 1_200_000, !receivedAssetHashes.contains(hash), let onReceiveAsset {
            onReceiveAsset(hash, name, data)
            receivedAssetHashes.insert(hash)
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
        guard worldSize.width.isFinite, worldSize.height.isFinite,
              worldSize.width <= CGFloat(Int32.max), worldSize.height <= CGFloat(Int32.max),
              worldSize.width > 0, worldSize.height > 0 else { return }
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
        guard webUploads.count < 3, webUploads.insert(pageIndex).inserted else { return }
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
            Task { @MainActor [weak self] in
                guard let self, self.session == expectedSession else { return }
                self.webUploads.remove(pageIndex)
                guard error == nil, let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode) else { return }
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
        guard writers.contains(clientID), room != nil, data.count <= 1_200_000 else { return }
        if assets[hash] == nil {
            while assetOrder.count >= 8 {
                let old = assetOrder.removeFirst()
                assets[old] = nil
                for peer in peers { sentAssets[peer]?.remove(old) }
            }
            assets[hash] = (name, data)
            assetOrder.append(hash)
        }
        publishAssets()
    }

    private func publishAssets() {
        for peer in peers {
            for hash in assetOrder {
                guard sendingAssets.count < 3 else { return }
                let key = peer + ":" + hash
                guard sentAssets[peer]?.contains(hash) != true, let asset = assets[hash],
                      sendingAssets.insert(key).inserted else { continue }
                let generation = session
                send(Frame(type: "room_asset", to: peer),
                     packet: Packet(sfWalV1: book, data: asset.data, assetHash: hash, assetName: asset.name)) { [weak self] ok in
                    guard let self, self.session == generation else { return }
                    self.sendingAssets.remove(key)
                    if ok && self.peers.contains(peer) { self.sentAssets[peer, default: []].insert(hash) }
                }
            }
        }
    }

    private func sendPart(_ data: Data, to peer: String, pending: Pending, part: Int, count: Int, modern: Bool) {
        guard sending[peer]?.id == pending.id else { return }
        var packet = Packet(sfWalV1: book)
        if modern {
            let start = part * Self.chunkBytes
            packet.data = data.subdata(in: start..<min(start + Self.chunkBytes, data.count))
            packet.transfer = pending.id
            packet.version = pending.version
            packet.part = part
            packet.count = count
        } else {
            packet.data = data
        }
        send(Frame(type: "delta_batch", to: peer), packet: packet) { [weak self] ok in
            guard let self, self.sending[peer]?.id == pending.id else { return }
            guard ok else { self.sending[peer] = nil; return }
            if !modern {
                self.sent[peer] = pending.version
                self.sending[peer] = nil
            } else if part + 1 < count {
                self.sending[peer]?.deadline = ProcessInfo.processInfo.systemUptime + 30
                self.sendPart(data, to: peer, pending: pending, part: part + 1, count: count, modern: true)
            }
        }
    }

    private func publish() {
        let now = ProcessInfo.processInfo.systemUptime
        assemblies = assemblies.filter { $0.value.deadline > now }
        sending = sending.filter { $0.value.deadline > now }
        guard writers.contains(clientID), !peers.isEmpty else { return }
        publishAssets()
        guard let current = revision?(), current != blockedVersion, sending.count < 3 else { return }
        var targets = peers.filter {
            sent[$0] != current && sending[$0] == nil && legacyBlocked[$0] != current
        }.sorted()
        if let previousTarget, let pivot = targets.firstIndex(where: { $0 > previousTarget }) {
            targets = Array(targets[pivot...]) + Array(targets[..<pivot])
        }
        guard !targets.isEmpty, let (version, data) = snapshot?() else { return }
        guard data.count <= Self.maxParts * Self.chunkBytes else {
            blockedVersion = version
            panel.showStatus("协作数据超出分片上限，未发送")
            return
        }
        for peer in targets.prefix(3 - sending.count) {
            previousTarget = peer
            let modern = modernPeers.contains(peer)
            if !modern && data.count > 1_300_000 {
                legacyBlocked[peer] = version
                panel.showStatus("旧版成员不支持大笔记分片，请升级后重新加入")
                continue
            }
            let pending = Pending(version: version, id: UUID().uuidString, deadline: now + 30)
            sending[peer] = pending
            let count = max(1, (data.count + Self.chunkBytes - 1) / Self.chunkBytes)
            sendPart(data, to: peer, pending: pending, part: 0, count: count, modern: modern)
        }
    }
}
