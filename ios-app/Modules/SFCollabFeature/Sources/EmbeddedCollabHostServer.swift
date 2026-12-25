import Foundation
import Darwin
import UIKit
import Network
import CoreImage
import Security
import SFNetwork

/// Native zero-dependency embedded collaboration server:
/// - WebSocket relay on TCP `8787` (`_sampifolio._tcp` Bonjour)
/// - Pure TCP HTTP read-only live viewer server on TCP `8788`
/// Speaks the exact same protocol as `sampifolio-relay` so `viewer.html` and `RoomSync` never fork.
public final class EmbeddedCollabHostServer {
    private let trafficLock = NSLock()
    private var totalBytesSent: UInt64 = 0
    private var totalBytesReceived: UInt64 = 0
    func trafficSnapshot() -> (sent: UInt64, received: UInt64) {
        trafficLock.lock(); defer { trafficLock.unlock() }
        return (totalBytesSent, totalBytesReceived)
    }
    func resetTrafficCounters() {
        trafficLock.lock(); defer { trafficLock.unlock() }
        totalBytesSent = 0; totalBytesReceived = 0
    }
    private func recordTraffic(sent: Int = 0, received: Int = 0) {
        trafficLock.lock(); defer { trafficLock.unlock() }
        totalBytesSent &+= UInt64(sent); totalBytesReceived &+= UInt64(received)
    }
    public struct HostInfo: Equatable {
        public let port: UInt16
        public let httpPort: UInt16
        public let roomCode: String
        public let lanIP: String
        public let urlString: String
        public let webViewerURLString: String
        public let viewToken: String
        public let qrPayloadJSON: String
    }

    public struct PageSnapshotMeta: Equatable {
        public let page: Int
        public let rev: UInt64
        public let width: Int
        public let height: Int
    }

    private struct CachedPage {
        let meta: PageSnapshotMeta
        let jpeg: Data
    }

    private final class ClientConn {
        let key = UUID()
        let connection: NWConnection
        var memberID: String?
        var name: String = "Guest"
        var isHost: Bool = false
        var isBrowserViewer: Bool = false
        var didJoin: Bool = false

        init(connection: NWConnection) {
            self.connection = connection
        }
    }

    public static let defaultPort: UInt16 = 8787
    public static let defaultHttpPort: UInt16 = 8788
    private static let maxCachedPages = 15
    private static let maxHTTPHeaderBytes = 8 * 1024
    private static let maxLiveStrokes = 64
    private static let maxPointsPerStroke = 4096

    public private(set) var isRunning = false
    public private(set) var info: HostInfo?
    public private(set) var hostSecret: String = ""
    public private(set) var viewToken: String = ""
    public var allowEdits: Bool {
        get { queue.sync { allowEditsState } }
        set {
            queue.async { [weak self] in
                guard let self else { return }
                self.allowEditsState = newValue
                self.broadcastMembers()
            }
        }
    }
    private var allowEditsState = false

    public var onStatusChanged: ((String) -> Void)?
    public var onMemberCountChanged: ((Int) -> Void)?
    public var onBrowserViewerCountChanged: ((Int) -> Void)?
    public var onStarted: ((HostInfo) -> Void)?
    public var onStopped: (() -> Void)?

    private let queue = DispatchQueue(label: "com.sampifolio.collab.host", qos: .userInitiated)
    private var listener: NWListener?
    private var httpListener: NWListener?
    private var clients: [UUID: ClientConn] = [:]
    private var roomCode: String = ""
    private var hostMemberAssigned = false
    private var pages: [Int: CachedPage] = [:]
    private var pageLRU: [Int] = []
    private var activePageIndex: Int?
    private var liveStrokes: [UInt64: [String: Any]] = [:]
    private var liveStrokeOrder: [UInt64] = []
    private var lastViewportFrame: [String: Any]?

    public init() {}

    public func start(port: UInt16 = defaultPort, httpPort: UInt16 = defaultHttpPort) {
        queue.async { [weak self] in
            guard let self, !self.isRunning else { return }
            let code = Self.generateSixDigitCode()
            self.roomCode = code
            self.hostSecret = Self.generateHostSecret()
            self.viewToken = Self.generateHostSecret()
            self.hostMemberAssigned = false
            self.pages.removeAll()
            self.pageLRU.removeAll()
            self.activePageIndex = nil
            self.liveStrokes.removeAll()
            self.liveStrokeOrder.removeAll()
            self.lastViewportFrame = nil

            let wsOptions = NWProtocolWebSocket.Options()
            wsOptions.autoReplyPing = true
            wsOptions.maximumMessageSize = CollabSecurityPolicy.maxMessageBytes

            let wsParams = NWParameters.tcp
            wsParams.allowLocalEndpointReuse = true
            wsParams.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

            guard let nwPort = NWEndpoint.Port(rawValue: port),
                  let nwHttpPort = NWEndpoint.Port(rawValue: httpPort) else {
                self.notifyStatus("端口无效：\(port)/\(httpPort)")
                return
            }

            do {
                let wsListener = try NWListener(using: wsParams, on: nwPort)
                wsListener.service = NWListener.Service(name: "SampiFolio-\(code)", type: "_sampifolio._tcp")

                let httpParams = NWParameters.tcp
                httpParams.allowLocalEndpointReuse = true
                let httpListener = try NWListener(using: httpParams, on: nwHttpPort)

                let ip = Self.localIPv4Address() ?? "127.0.0.1"
                let urlString = "ws://\(ip):\(port)/"
                let token = self.viewToken
                let webViewerURL = "http://\(ip):\(httpPort)/r/\(code)?ws=\(port)&t=\(token)"
                let qrPayload = Self.makeQRPayload(url: urlString, room: code)
                let hostInfo = HostInfo(
                    port: port,
                    httpPort: httpPort,
                    roomCode: code,
                    lanIP: ip,
                    urlString: urlString,
                    webViewerURLString: webViewerURL,
                    viewToken: token,
                    qrPayloadJSON: qrPayload
                )

                wsListener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.info = hostInfo
                        DispatchQueue.main.async {
                            self.onStarted?(hostInfo)
                            self.onStatusChanged?("主机运行中 · \(webViewerURL)")
                            self.onMemberCountChanged?(0)
                            self.onBrowserViewerCountChanged?(0)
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

                httpListener.stateUpdateHandler = { [weak self] state in
                    if case .failed(let error) = state {
                        self?.notifyStatus("HTTP 观看端启动失败：\(error.localizedDescription)")
                    }
                }

                wsListener.newConnectionHandler = { [weak self] connection in
                    self?.acceptWS(connection)
                }
                httpListener.newConnectionHandler = { [weak self] connection in
                    self?.acceptHTTP(connection)
                }

                self.listener = wsListener
                self.httpListener = httpListener
                wsListener.start(queue: self.queue)
                httpListener.start(queue: self.queue)
            } catch {
                self.notifyStatus("无法监听 TCP \(port)/\(httpPort)：\(error.localizedDescription)")
            }
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    /// Thread-safe snapshot cache update (LRU max 15 pages). Automatically broadcasts `web_page_meta` to browser viewers.
    public func updatePageSnapshot(
        pageIndex: Int,
        revision: UInt64,
        worldWidth: Int,
        worldHeight: Int,
        jpegData: Data
    ) {
        queue.async { [weak self] in
            guard let self, self.isRunning, !self.roomCode.isEmpty else { return }
            if let cached = self.pages[pageIndex], revision == cached.meta.rev {
                self.activePageIndex = pageIndex
                return
            }
            if let existing = self.pages[pageIndex], revision <= existing.meta.rev {
                return
            }
            let meta = PageSnapshotMeta(
                page: pageIndex,
                rev: revision,
                width: max(1, worldWidth),
                height: max(1, worldHeight)
            )
            self.pages[pageIndex] = CachedPage(meta: meta, jpeg: jpegData)
            self.pageLRU.removeAll { $0 == pageIndex }
            self.pageLRU.append(pageIndex)
            while self.pageLRU.count > Self.maxCachedPages {
                let evicted = self.pageLRU.removeFirst()
                self.pages.removeValue(forKey: evicted)
            }
            self.activePageIndex = pageIndex

            // Prune ended live strokes baked into this revision.
            self.liveStrokes = self.liveStrokes.filter { _, entry in
                let stPage = (entry["page"] as? Int) ?? -1
                guard let stRev = Self.unsignedValue(entry["rev"]) else { return true }
                let ended = (entry["_ended"] as? Bool) ?? false
                return !(stPage == pageIndex && ended && stRev <= revision)
            }
            self.liveStrokeOrder.removeAll { self.liveStrokes[$0] == nil }

            let metaPayload = self.makePageMetaPayload(meta)
            self.broadcastToBrowserViewers(metaPayload)
        }
    }

    private static func unsignedValue(_ value: Any?) -> UInt64? {
        if let unsigned = value as? UInt64 { return unsigned }
        guard let integer = value as? Int else { return nil }
        return UInt64(exactly: integer)
    }

    private func makePageMetaPayload(_ meta: PageSnapshotMeta) -> [String: Any] {
        [
            "type": "web_page_meta",
            "page": meta.page,
            "rev": meta.rev,
            "width": meta.width,
            "height": meta.height,
            "url": "/api/rooms/\(roomCode)/pages/\(meta.page)?rev=\(meta.rev)&t=\(viewToken)"
        ]
    }

    private func stopLocked() {
        resetTrafficCounters()
        let wasRunning = isRunning || listener != nil || httpListener != nil
        isRunning = false
        info = nil
        roomCode = ""
        hostSecret = ""
        viewToken = ""
        hostMemberAssigned = false
        pages.removeAll()
        pageLRU.removeAll()
        activePageIndex = nil
        liveStrokes.removeAll()
        liveStrokeOrder.removeAll()
        lastViewportFrame = nil
        listener?.cancel()
        listener = nil
        httpListener?.cancel()
        httpListener = nil
        for (_, client) in clients {
            client.connection.cancel()
        }
        clients.removeAll()
        if wasRunning {
            DispatchQueue.main.async { [weak self] in
                self?.onMemberCountChanged?(0)
                self?.onBrowserViewerCountChanged?(0)
                self?.onStopped?()
                self?.onStatusChanged?("协作主机已停止")
            }
        }
    }

    // MARK: - HTTP 8788 Read-Only Viewer Server

    private func acceptHTTP(_ connection: NWConnection) {
        let timeoutItem = DispatchWorkItem { [weak connection] in
            connection?.cancel()
        }
        queue.asyncAfter(deadline: .now() + 5.0, execute: timeoutItem)

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                self.readHTTPRequest(connection: connection, buffer: Data(), timeout: timeoutItem)
            case .failed, .cancelled:
                timeoutItem.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func readHTTPRequest(connection: NWConnection, buffer: Data, timeout: DispatchWorkItem) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak connection] content, _, isComplete, error in
            guard let self, let connection else { return }
            if error != nil {
                timeout.cancel()
                connection.cancel()
                return
            }
            var acc = buffer
            if let content { acc.append(content) }
            if acc.count > Self.maxHTTPHeaderBytes {
                self.sendHTTPResponse(connection: connection, status: "431 Request Header Fields Too Large", contentType: "text/plain", cacheControl: "no-store", body: Data(), timeout: timeout)
                return
            }
            if acc.range(of: Data("\r\n\r\n".utf8)) != nil || isComplete {
                self.routeHTTPRequest(data: acc, connection: connection, timeout: timeout)
                return
            }
            self.readHTTPRequest(connection: connection, buffer: acc, timeout: timeout)
        }
    }

    private func routeHTTPRequest(data: Data, connection: NWConnection, timeout: DispatchWorkItem) {
        guard let text = String(data: data, encoding: .utf8),
              let firstLine = text.components(separatedBy: "\r\n").first else {
            sendHTTPResponse(connection: connection, status: "400 Bad Request", contentType: "text/plain", cacheControl: "no-store", body: Data(), timeout: timeout)
            return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else {
            sendHTTPResponse(connection: connection, status: "405 Method Not Allowed", contentType: "text/plain", cacheControl: "no-store", body: Data(), timeout: timeout)
            return
        }
        let rawTarget = String(parts[1])
        let targetSplit = rawTarget.split(separator: "?", maxSplits: 1)
        let pathOnly = targetSplit.first.map(String.init) ?? rawTarget
        let queryParams = Self.parseQuery(targetSplit.count > 1 ? String(targetSplit[1]) : "")
        let headers = Self.parseHeaders(text)
        let comps = pathOnly.split(separator: "/").map(String.init)

        let queryToken = queryParams["t"] ?? ""
        let headerSecret = headers["x-host-secret"] ?? ""
        let isAuthorized = (!viewToken.isEmpty && !queryToken.isEmpty && Self.constantTimeEquals(queryToken, viewToken))
            || (!hostSecret.isEmpty && !headerSecret.isEmpty && Self.constantTimeEquals(headerSecret, hostSecret))

        // GET /r/{room}
        if comps.count == 2, comps[0] == "r", comps[1].count == 6, comps[1].allSatisfy({ $0.isASCII && $0.isNumber }) {
            let body = Data(CollabWebViewerHTML.content.utf8)
            sendHTTPResponse(connection: connection, status: "200 OK", contentType: "text/html; charset=utf-8", cacheControl: "no-store", body: body, timeout: timeout)
            return
        }

        // GET /api/rooms/{room}/pages
        if comps.count == 4, comps[0] == "api", comps[1] == "rooms", comps[3] == "pages" {
            guard !roomCode.isEmpty, comps[2] == roomCode, isAuthorized else {
                sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", cacheControl: "no-store", body: Data("not found".utf8), timeout: timeout)
                return
            }
            let list = pages.values
                .sorted { $0.meta.page < $1.meta.page }
                .map { ["page": $0.meta.page, "rev": $0.meta.rev, "width": $0.meta.width, "height": $0.meta.height] as [String: Any] }
            let body = (try? JSONSerialization.data(withJSONObject: ["pages": list])) ?? Data("{\"pages\":[]}".utf8)
            sendHTTPResponse(connection: connection, status: "200 OK", contentType: "application/json; charset=utf-8", cacheControl: "private, no-store", body: body, timeout: timeout)
            return
        }

        // GET /api/rooms/{room}/pages/{page}?rev={rev}&t={viewToken}
        if comps.count == 5, comps[0] == "api", comps[1] == "rooms", comps[3] == "pages", let pageIdx = Int(comps[4]) {
            guard !roomCode.isEmpty, comps[2] == roomCode, isAuthorized else {
                sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", cacheControl: "no-store", body: Data("not found".utf8), timeout: timeout)
                return
            }
            if let cached = pages[pageIdx] {
                if let revStr = queryParams["rev"], let reqRev = UInt64(revStr), reqRev != cached.meta.rev {
                    sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", cacheControl: "no-store", body: Data("not found".utf8), timeout: timeout)
                    return
                }
                let isPNG = cached.jpeg.count >= 4
                    && cached.jpeg[0] == 0x89 && cached.jpeg[1] == 0x50
                    && cached.jpeg[2] == 0x4E && cached.jpeg[3] == 0x47
                let mime = isPNG ? "image/png" : "image/jpeg"
                sendHTTPResponse(connection: connection, status: "200 OK", contentType: mime, cacheControl: "private, no-store", body: cached.jpeg, timeout: timeout)
            } else {
                sendHTTPResponse(connection: connection, status: "204 No Content", contentType: "text/plain", cacheControl: "no-store", body: Data(), timeout: timeout)
            }
            return
        }

        sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", cacheControl: "no-store", body: Data(), timeout: timeout)
    }

    private func sendHTTPResponse(
        connection: NWConnection,
        status: String,
        contentType: String,
        cacheControl: String,
        body: Data,
        timeout: DispatchWorkItem
    ) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nCache-Control: \(cacheControl)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(body)
        recordTraffic(sent: packet.count)
        connection.send(content: packet, isComplete: true, completion: .contentProcessed { _ in
            timeout.cancel()
            connection.cancel()
        })
    }

    // MARK: - WebSocket 8787 Relay

    private func acceptWS(_ connection: NWConnection) {
        let client = ClientConn(connection: connection)
        clients[client.key] = client
        connection.stateUpdateHandler = { [weak self, weak client] state in
            guard let self, let client else { return }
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
            guard let self, let client else { return }
            self.recordTraffic(received: content?.count ?? 0)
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

        if type == "join" {
            // Connection-level guard: ignore repeated join frames to prevent role escalation.
            guard !sender.didJoin else { return }
            let requestedRoom = (obj["room"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isLoopback = Self.isLoopbackEndpoint(sender.connection.endpoint)
            let providedSecret = (obj["hostSecret"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let providedViewToken = ((obj["viewToken"] as? String) ?? (obj["t"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let clientKind = (obj["client"] as? String)?.lowercased() ?? "ipad"
            let isWeb = (clientKind == "web")

            if isLoopback && !isWeb {
                guard requestedRoom.isEmpty || requestedRoom == roomCode || (!hostSecret.isEmpty && Self.constantTimeEquals(providedSecret, hostSecret)) else {
                    sendJSON(["type": "error", "message": "房间码不匹配"], to: sender)
                    return
                }
            } else {
                guard !roomCode.isEmpty, !requestedRoom.isEmpty, requestedRoom == roomCode else {
                    sendJSON(["type": "error", "message": "房间码不匹配或不能为空"], to: sender)
                    return
                }
            }
            if isWeb {
                guard !viewToken.isEmpty, !providedViewToken.isEmpty, Self.constantTimeEquals(providedViewToken, viewToken) else {
                    sendJSON(["type": "error", "message": "观看凭证无效"], to: sender)
                    return
                }
            }

            let rawID = (obj["id"] as? String) ?? ""
            var assignedID = Self.sanitizeIdentifier(rawID) ?? UUID().uuidString
            let usedIDs = Set(clients.values.compactMap { $0.memberID })
            if usedIDs.contains(assignedID) {
                assignedID = UUID().uuidString
            }
            let safeName = String(((obj["name"] as? String) ?? "Guest").prefix(48))
            sender.memberID = assignedID
            sender.name = safeName
            sender.isBrowserViewer = isWeb
            sender.didJoin = true
            // Require explicit hostSecret match (never auto-promote anonymous loopback clients).
            if !isWeb && !hostSecret.isEmpty && !providedSecret.isEmpty && Self.constantTimeEquals(providedSecret, hostSecret) {
                sender.isHost = true
                hostMemberAssigned = true
            }
            var joined: [String: Any] = [
                "type": "joined",
                "room": roomCode,
                "id": assignedID,
                "host": sender.isHost
            ]
            if sender.isHost {
                joined["hostSecret"] = hostSecret
                joined["viewToken"] = viewToken
            }
            sendJSON(joined, to: sender)
            broadcastMembers()

            // Immediately catch up newly joined browser viewer.
            if isWeb {
                if let activePage = activePageIndex, let cached = pages[activePage] {
                    sendJSON(makePageMetaPayload(cached.meta), to: sender)
                }
                for entry in liveStrokes.values {
                    var copy = entry
                    copy.removeValue(forKey: "_ended")
                    sendJSON(copy, to: sender)
                }
                if let vp = lastViewportFrame {
                    sendJSON(vp, to: sender)
                }
            }
            return
        }

        // Strict WEB_VIEWER read-only isolation.
        if sender.isBrowserViewer {
            return
        }

        switch type {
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

        case "delta_batch", "room_asset":
            guard let senderID = sender.memberID, sender.isHost || allowEditsState else { return }
            obj["from"] = senderID
            if let targetID = obj["to"] as? String, !targetID.isEmpty {
                if let target = clients.values.first(where: { $0.memberID == targetID && !$0.isBrowserViewer }) {
                    sendJSON(obj, to: target)
                }
            } else {
                relay(obj, excluding: sender.key)
            }

        case "viewport_sync":
            guard sender.isHost, let senderID = sender.memberID else { return }
            obj["from"] = senderID
            lastViewportFrame = obj
            relay(obj, excluding: sender.key)

        case "web_stroke_live":
            guard sender.isHost else { return }
            if let seqVal = Self.unsignedValue(obj["seq"]) {
                if var stored = liveStrokes[seqVal] {
                    if let incoming = obj["points"] as? [[Any]] {
                        var existing = (stored["points"] as? [[Any]]) ?? []
                        let remaining = max(0, Self.maxPointsPerStroke - existing.count)
                        if remaining > 0 {
                            existing.append(contentsOf: incoming.prefix(remaining))
                        }
                        stored["points"] = existing
                    }
                    if let rev = obj["rev"] { stored["rev"] = rev }
                    liveStrokes[seqVal] = stored
                } else {
                    while liveStrokes.count >= Self.maxLiveStrokes {
                        if let oldest = liveStrokeOrder.first {
                            liveStrokeOrder.removeFirst()
                            liveStrokes.removeValue(forKey: oldest)
                        } else {
                            break
                        }
                    }
                    var stored = obj
                    if let incoming = obj["points"] as? [[Any]] {
                        stored["points"] = Array(incoming.prefix(Self.maxPointsPerStroke))
                    }
                    liveStrokes[seqVal] = stored
                    liveStrokeOrder.append(seqVal)
                }
            }
            broadcastToBrowserViewers(obj)

        case "web_stroke_end":
            guard sender.isHost else { return }
            if let seqVal = Self.unsignedValue(obj["seq"]) {
                if var stored = liveStrokes[seqVal] {
                    stored["_ended"] = true
                    if let rev = Self.unsignedValue(obj["rev"]) { stored["rev"] = rev }
                    liveStrokes[seqVal] = stored
                }
            }
            broadcastToBrowserViewers(obj)

        case "web_laser":
            guard sender.isHost else { return }
            broadcastToBrowserViewers(obj)

        default:
            break
        }
    }

    private func relay(_ obj: [String: Any], excluding excludedKey: UUID) {
        for (key, client) in clients where key != excludedKey && client.memberID != nil {
            sendJSON(obj, to: client)
        }
    }

    private func broadcastToBrowserViewers(_ obj: [String: Any]) {
        for client in clients.values where client.memberID != nil && client.isBrowserViewer {
            sendJSON(obj, to: client)
        }
    }

    private func broadcastMembers() {
        var joined: [[String: String]] = []
        var webCount = 0
        for client in clients.values {
            guard let id = client.memberID else { continue }
            if client.isBrowserViewer {
                webCount += 1
                continue
            }
            let role = client.isHost ? "HOST" : (allowEditsState ? "EDITOR" : "VIEWER")
            joined.append(["id": id, "name": client.name, "role": role])
        }
        let payload: [String: Any] = [
            "type": "members",
            "list": joined,
            "edit": allowEditsState,
            "follow": true,
            "webViewers": webCount
        ]
        for client in clients.values where client.memberID != nil {
            sendJSON(payload, to: client)
        }
        let count = joined.count
        DispatchQueue.main.async { [weak self] in
            self?.onMemberCountChanged?(count)
            self?.onBrowserViewerCountChanged?(webCount)
        }
    }

    private func sendJSON(_ obj: [String: Any], to client: ClientConn) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              data.count <= CollabSecurityPolicy.maxMessageBytes else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "ws-text", metadata: [meta])
        recordTraffic(sent: data.count)
        client.connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self, weak client] error in
            if error != nil, let client {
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
        httpListener?.cancel()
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

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count {
            diff |= ab[i] ^ bb[i]
        }
        return diff == 0
    }

    private static func parseQuery(_ query: String) -> [String: String] {
        var out: [String: String] = [:]
        guard !query.isEmpty else { return out }
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard let rawKey = kv.first else { continue }
            let key = String(rawKey).removingPercentEncoding ?? String(rawKey)
            let val = kv.count > 1 ? (String(kv[1]).removingPercentEncoding ?? String(kv[1])) : ""
            out[key] = val
        }
        return out
    }

    private static func parseHeaders(_ requestText: String) -> [String: String] {
        var out: [String: String] = [:]
        let lines = requestText.components(separatedBy: "\r\n")
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            out[key] = val
        }
        return out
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
