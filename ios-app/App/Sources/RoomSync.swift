import UIKit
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
        var encrypted: Bool?
        var host: Bool?
        var edit: Bool?
        var from: String?
        var to: String?
        var body: String?
        var list: [Member]?
    }
    private struct Member: Codable {
        let id: String
        let role: String
    }
    private struct Packet: Codable {
        let sfWalV1: String
        var data: Data?
    }

    private let panel: CollabRoomViewController
    private var timer: Timer?
    private var clientID = ""
    private var room: String?
    private var book = ""
    private var peers = Set<String>()
    private var writers = Set<String>()
    private var sent: UInt64?
    private let codec = DispatchQueue(label: "org.sampifolio.room")
    private var session = UUID()
    var snapshot: (() -> (UInt64, Data)?)?
    var revision: (() -> UInt64?)?
    var receive: ((Data) -> Void)?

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
        sent = nil
        peers.removeAll()
        writers.removeAll()
    }

    deinit { timer?.invalidate() }

    private func join(_ code: String) {
        stop()
        clientID = UUID().uuidString
        panel.showStatus("正在申请加入房间…")
        send(Frame(type: "join", room: code, id: clientID, create: code.isEmpty,
                   name: "SampiFolio iPad", encrypted: false))
    }

    private func send(_ frame: Frame, packet: Packet? = nil) {
        let key = session
        codec.async {
            var value = frame
            if let packet, let payload = try? JSONEncoder().encode(packet) {
                value.body = String(decoding: payload, as: UTF8.self)
            }
            guard let raw = try? JSONEncoder().encode(value) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == key else { return }
                guard raw.count < 2 * 1024 * 1024 else {
                    self.panel.showStatus("当前笔记超出中继单条消息 2 MiB 上限，未发送。")
                    return
                }
                self.panel.send(raw)
            }
        }
    }

    private func decode(_ raw: Data) {
        let key = session
        codec.async {
            guard let frame = try? JSONDecoder().decode(Frame.self, from: raw) else { return }
            let packet = frame.body.flatMap { try? JSONDecoder().decode(Packet.self, from: Data($0.utf8)) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == key else { return }
                self.handle(frame, packet)
            }
        }
    }

    private func handle(_ frame: Frame, _ packet: Packet?) {
        if frame.type == "joined", room == nil, let code = frame.room, code.count == 6,
           panel.roomCode.isEmpty || code == panel.roomCode {
            room = code
            if frame.host == true && panel.permitRoomEdits { send(Frame(type: "policy", edit: true)) }
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.publish() }
            return
        }
        guard let room else { return }
        if frame.type == "members", let members = frame.list {
            writers = Set(members.filter { $0.role == "HOST" || $0.role == "EDITOR" }.map { $0.id })
            peers.formIntersection(members.map { $0.id })
            panel.showStatus("房间 \(room) · \(members.count) 人 · \(writers.contains(clientID) ? "可编辑" : "只读")")
            send(Frame(type: "sync_vector"), packet: Packet(sfWalV1: book))
            return
        }
        guard let peer = frame.from, peer != clientID, let packet, packet.sfWalV1 == book else { return }
        if frame.type == "sync_vector" {
            if peers.insert(peer).inserted { sent = nil }
        } else if frame.type == "delta_batch", writers.contains(peer), let data = packet.data {
            receive?(data)
        }
    }

    private func publish() {
        guard writers.contains(clientID), !peers.isEmpty, let current = revision?(), current != sent,
              let (version, data) = snapshot?() else { return }
        sent = version
        for peer in peers {
            send(Frame(type: "delta_batch", to: peer), packet: Packet(sfWalV1: book, data: data))
        }
    }
}
