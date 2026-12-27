import XCTest
import UIKit
import CryptoKit
import Network
@testable import SFCollabFeature
@testable import SampiFolioApp

@MainActor
final class CollabLiveViewerTests: XCTestCase {
    func testTransferRatesHandleCounterResetAndDecay() {
        var meter = CollabTransferRateMeter()
        _ = meter.sample(sent: 1_000, received: 2_000, timestamp: 0)
        let rate = meter.sample(sent: 2_000, received: 4_000, timestamp: 1)
        XCTAssertEqual(rate.0, 400, accuracy: 0.01)
        XCTAssertEqual(rate.1, 800, accuracy: 0.01)
        let reset = meter.sample(sent: 50, received: 100, timestamp: 2)
        XCTAssertGreaterThanOrEqual(reset.0, 0)
        XCTAssertGreaterThanOrEqual(reset.1, 0)
        var lastRate = reset
        for index in 3...30 { lastRate = meter.sample(sent: 50, received: 100, timestamp: Double(index)) }
        XCTAssertEqual(lastRate.0, 0)
        XCTAssertEqual(lastRate.1, 0)
    }

    func testTransferRateFormatting() {
        XCTAssertEqual(CollabTransferRateMeter.formatRate(0), "0 B/s")
        XCTAssertEqual(CollabTransferRateMeter.formatRate(1024), "1.0 KB/s")
        XCTAssertEqual(CollabTransferRateMeter.formatRate(1_048_576), "1.0 MB/s")
    }
    func testParseJoinPayloadSupportsAllThreeFormatsAndRejectsUnsafeURLs() {
        // 1. External relay URL (single port)
        let relay = CollabRoomViewController.parseJoinPayload("http://192.168.1.50:8787/r/123456")
        XCTAssertEqual(relay?.wsURL, "ws://192.168.1.50:8787/")
        XCTAssertEqual(relay?.room, "123456")

        let secureRelay = CollabRoomViewController.parseJoinPayload("https://relay.example.com/r/654321")
        XCTAssertEqual(secureRelay?.wsURL, "wss://relay.example.com/")
        XCTAssertEqual(secureRelay?.room, "654321")

        // 2. Embedded iPad direct URL (dual port HTTP 8788 + WS 8787)
        let direct = CollabRoomViewController.parseJoinPayload("http://192.168.100.12:8788/r/112233?ws=8787")
        XCTAssertEqual(direct?.wsURL, "ws://192.168.100.12:8787/")
        XCTAssertEqual(direct?.room, "112233")

        // 3. Legacy JSON payload
        let legacy = CollabRoomViewController.parseJoinPayload(#"{"url":"ws://192.168.1.8:8787/","room":"998877","proto":"sf-wal-v1"}"#)
        XCTAssertEqual(legacy?.wsURL, "ws://192.168.1.8:8787/")
        XCTAssertEqual(legacy?.room, "998877")

        // Reject untrusted cleartext public WS or invalid room code
        XCTAssertNil(CollabRoomViewController.parseJoinPayload("http://public.example.com:8787/r/123456"))
        XCTAssertNil(CollabRoomViewController.parseJoinPayload("https://relay.example.com/r/abc"))
        XCTAssertNil(CollabRoomViewController.parseJoinPayload("not a valid payload"))
    }

    func testPairingRejectsAmbiguousPortsAndCredentials() {
        for suffix in ["-1", "0", "65536", "oops", "8787&ws=8788", ""] {
            XCTAssertNil(CollabRoomViewController.parseJoinPayload("http://127.0.0.1/r/123456?ws=\(suffix)"))
        }
        XCTAssertNil(CollabRoomViewController.parseJoinPayload("https://user:pass@relay.example/r/123456"))
        let valid = CollabRoomViewController.parseJoinPayload("http://127.0.0.1:8788/r/012345?ws=65535&t=viewer")
        XCTAssertEqual(valid?.wsURL, "ws://127.0.0.1:65535/")
        XCTAssertEqual(valid?.room, "012345")
    }

    func testActiveSessionRejectsAnotherScanAndResetsPermissionOnDisconnect() throws {
        let panel = CollabRoomViewController()
        panel.loadViewIfNeeded()
        func permission(in root: UIView) -> UISwitch? {
            if let control = root as? UISwitch, control.accessibilityLabel == "允许成员编辑" { return control }
            for child in root.subviews {
                if let found = permission(in: child) { return found }
            }
            return nil
        }
        let toggle = try XCTUnwrap(permission(in: panel.view))
        panel.updateSessionConnected(room: "123456", isHost: true, memberCount: 1, webViewers: 0)
        toggle.isOn = true
        toggle.sendActions(for: .valueChanged)
        XCTAssertTrue(panel.permitRoomEdits)
        panel.applyJoinPayloadForTesting("http://127.0.0.1:8788/r/000001?ws=8787")
        XCTAssertEqual(panel.roomCode, "123456")
        panel.disconnect()
        panel.updateMemberCount(99, webViewers: 99)
        XCTAssertEqual(panel.sessionState, .idle)
        XCTAssertFalse(panel.permitRoomEdits)
        XCTAssertFalse(toggle.isOn)
    }

    func testInvalidHostPortFailsWithoutPublishingCredentials() async {
        let server = EmbeddedCollabHostServer()
        let failed = expectation(description: "startup failed")
        server.onStartFailed = { _ in
            XCTAssertTrue(Thread.isMainThread)
            failed.fulfill()
        }
        server.start(port: 0, httpPort: 0)
        await fulfillment(of: [failed], timeout: 3)
        XCTAssertFalse(server.isRunning)
        XCTAssertTrue(server.hostSecret.isEmpty)
        XCTAssertTrue(server.viewToken.isEmpty)
        XCTAssertNil(server.info)
    }

    func testRoomSyncSkipsWebEventsWhenZeroViewers() {
        let vc = CollabRoomViewController()
        let sync = RoomSync(vc)
        XCTAssertEqual(sync.webViewerCount, 0)
        // Must be a silent no-op when no browser viewers are connected.
        sync.sendWebEvent(["type": "web_stroke_live", "seq": 1])
        sync.publishWebPageSnapshot(pageIndex: 0, revision: 1, worldSize: CGSize(width: 1190, height: 1684), jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]))
        sync.stop()
    }

    func testEmbeddedHostServerHTTPAndWSIntegration() async throws {
        let server = EmbeddedCollabHostServer()
        let configuredEpoch = server.switchNotebookSession(notebookID: "configured-before-start")
        let started = expectation(description: "embedded host started")
        var hostInfo: EmbeddedCollabHostServer.HostInfo?
        server.onStarted = { info in
            hostInfo = info
            started.fulfill()
        }
        server.start(port: 18787, httpPort: 18788)
        defer { server.stop() }
        await fulfillment(of: [started], timeout: 20)
        let info = try XCTUnwrap(hostInfo)
        XCTAssertEqual(server.currentNotebookEpoch, configuredEpoch)
        XCTAssertEqual(info.httpPort, 18788)
        XCTAssertFalse(info.viewToken.isEmpty)
        XCTAssertTrue(info.webViewerURLString.contains(":18788/r/\(info.roomCode)?ws=18787&t=\(info.viewToken)"))

        // 1. Viewer HTML route
        let htmlURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/r/\(info.roomCode)?ws=18787&t=\(info.viewToken)"))
        let (htmlData, htmlResp) = try await URLSession.shared.data(from: htmlURL)
        XCTAssertEqual((htmlResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: htmlData, as: UTF8.self).contains("SampiFolio"))

        // 2. Wrong room -> 404 (prevents enumeration)
        let badURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/api/rooms/000000/pages/0"))
        let (_, badResp) = try await URLSession.shared.data(from: badURL)
        XCTAssertEqual((badResp as? HTTPURLResponse)?.statusCode, 404)

        // 3. Missing/wrong viewToken -> 404
        let noTokenURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/api/rooms/\(info.roomCode)/pages/0"))
        let (_, noTokenResp) = try await URLSession.shared.data(from: noTokenURL)
        XCTAssertEqual((noTokenResp as? HTTPURLResponse)?.statusCode, 404)

        let badTokenURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/api/rooms/\(info.roomCode)/pages?t=invalid"))
        let (_, badTokenResp) = try await URLSession.shared.data(from: badTokenURL)
        XCTAssertEqual((badTokenResp as? HTTPURLResponse)?.statusCode, 404)

        // 4. Empty page with valid token -> 204
        let authedPageURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/api/rooms/\(info.roomCode)/pages/0?t=\(info.viewToken)"))
        let (_, emptyResp) = try await URLSession.shared.data(from: authedPageURL)
        XCTAssertEqual((emptyResp as? HTTPURLResponse)?.statusCode, 204)

        // 5. Cached page -> 200 image/jpeg with private, no-store & rev check
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xD9])
        server.updatePageSnapshot(pageIndex: 0, revision: 2, worldWidth: 1190, worldHeight: 1684, jpegData: jpeg, notebookEpoch: configuredEpoch)
        server.updatePageSnapshot(pageIndex: 0, revision: 1, worldWidth: 1, worldHeight: 1, jpegData: Data([0]), notebookEpoch: configuredEpoch)

        let wrongRevURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/api/rooms/\(info.roomCode)/pages/0?rev=1&t=\(info.viewToken)"))
        let (_, wrongRevResp) = try await URLSession.shared.data(from: wrongRevURL)
        XCTAssertEqual((wrongRevResp as? HTTPURLResponse)?.statusCode, 404)

        let (pageData, pageResp) = try await URLSession.shared.data(from: authedPageURL)
        let httpPageResp = try XCTUnwrap(pageResp as? HTTPURLResponse)
        XCTAssertEqual(httpPageResp.statusCode, 200)
        let cacheControl = httpPageResp.value(forHTTPHeaderField: "Cache-Control") ?? ""
        XCTAssertTrue(cacheControl.contains("no-store"))
        XCTAssertFalse(cacheControl.contains("public"))
        XCTAssertEqual(pageData, jpeg)

        for invalid in ["rev=oops", "e=-1"] {
            let url = try XCTUnwrap(URL(string: authedPageURL.absoluteString + "&" + invalid))
            let (_, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404)
        }
        let sliced = Data([1, 2, 0x89, 0x50, 0x4E, 0x47, 0]).dropFirst(2)
        server.updatePageSnapshot(pageIndex: 1, revision: 3, worldWidth: 1, worldHeight: 1, jpegData: sliced)
        let pngURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/api/rooms/\(info.roomCode)/pages/1?t=\(info.viewToken)"))
        let (png, pngResponse) = try await URLSession.shared.data(from: pngURL)
        XCTAssertEqual(png, sliced)
        XCTAssertEqual(pngResponse.mimeType, "image/png")

        // 6. Pages list JSON with valid token
        let listURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/api/rooms/\(info.roomCode)/pages?t=\(info.viewToken)"))
        let (listData, listResp) = try await URLSession.shared.data(from: listURL)
        XCTAssertEqual((listResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: listData, as: UTF8.self).contains("\"rev\":2"))

        // 7. WebSocket repeated join privilege escalation rejected
        let wsURL = try XCTUnwrap(URL(string: "ws://127.0.0.1:18787/"))
        let ws = URLSession.shared.webSocketTask(with: wsURL)
        ws.resume()
        defer { ws.cancel(with: .goingAway, reason: nil) }
        try await ws.send(.string("{\"type\":\"join\",\"room\":\"\(info.roomCode)\",\"client\":\"web\",\"viewToken\":\"\(info.viewToken)\"}"))
        guard case .string(let joinReplyText) = try await ws.receive() else {
            return XCTFail("Expected text joined frame")
        }
        XCTAssertTrue(joinReplyText.contains("\"host\":false"))
        _ = try await ws.receive() // members frame
        // Attempt second join claiming ipad + create:true -> must be ignored (no second joined reply)
        try await ws.send(.string("{\"type\":\"join\",\"room\":\"\(info.roomCode)\",\"client\":\"ipad\",\"create\":true}"))
        // Verify connection still does not accept host-only policy mutation
        try await ws.send(.string("{\"type\":\"policy\",\"edit\":true}"))
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertFalse(server.allowEdits)
    }

    func testR20AndP203HostSwitchNotebookEpochAndHttpRetry() async throws {
        // Start with HTTP port disabled (`0`) so WS 18897 comes up independently while HTTP viewer is unready (`P2-03`),
        // then recover HTTP live viewer via `retryHTTPViewerServer(httpPort: 18898)` without restarting the room.
        let server = EmbeddedCollabHostServer()
        let started = expectation(description: "ws host started while http unready")
        var initialInfo: EmbeddedCollabHostServer.HostInfo?
        server.onStarted = { info in
            initialInfo = info
            started.fulfill()
        }
        server.start(port: 18897, httpPort: 0)
        defer { server.stop() }
        await fulfillment(of: [started], timeout: 15)
        let firstInfo = try XCTUnwrap(initialInfo)
        XCTAssertTrue(server.isWebSocketReady)
        XCTAssertFalse(server.isHTTPViewerReady)

        let httpRecovered = expectation(description: "http viewer recovered")
        var recoveredInfo: EmbeddedCollabHostServer.HostInfo?
        server.onHTTPViewerStateChanged = { ready, updated, _ in
            if ready {
                recoveredInfo = updated
                httpRecovered.fulfill()
            }
        }
        server.retryHTTPViewerServer(httpPort: 18898)
        await fulfillment(of: [httpRecovered], timeout: 15)
        XCTAssertTrue(server.isHTTPViewerReady)
        let info = recoveredInfo ?? server.info ?? firstInfo
        XCTAssertEqual(info.httpPort, 18898)

        // R20 / P1-14: Notebook A publishes page 0 at rev = 100, then switches to Notebook B with page 0 at rev = 20.
        let epochA = server.switchNotebookSession(notebookID: "book-A")
        let jpegA = Data([0xFF, 0xD8, 0xAA, 0xFF, 0xD9])
        server.updatePageSnapshot(pageIndex: 0, revision: 100, worldWidth: 1190, worldHeight: 1684, jpegData: jpegA, notebookEpoch: epochA)
        try await Task.sleep(nanoseconds: 100_000_000)

        let epochB = server.switchNotebookSession(notebookID: "book-B")
        XCTAssertGreaterThan(epochB, epochA)

        // Old Notebook A pages must be purged immediately after switching.
        let listAfterSwitchURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18898/api/rooms/\(info.roomCode)/pages?t=\(info.viewToken)"))
        let (emptyListData, _) = try await URLSession.shared.data(from: listAfterSwitchURL)
        XCTAssertTrue(String(decoding: emptyListData, as: UTF8.self).contains("\"pages\":[]"))

        // Stale render from epochA must be rejected; lower revision (rev = 20) in epochB must be accepted!
        server.updatePageSnapshot(pageIndex: 0, revision: 101, worldWidth: 1190, worldHeight: 1684, jpegData: jpegA, notebookEpoch: epochA)
        let jpegB = Data([0xFF, 0xD8, 0xBB, 0xFF, 0xD9])
        server.updatePageSnapshot(pageIndex: 0, revision: 20, worldWidth: 1190, worldHeight: 1684, jpegData: jpegB, notebookEpoch: epochB)
        try await Task.sleep(nanoseconds: 100_000_000)

        let oldEpochPageURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18898/api/rooms/\(info.roomCode)/pages/0?e=\(epochA)&t=\(info.viewToken)"))
        let (_, oldEpochResp) = try await URLSession.shared.data(from: oldEpochPageURL)
        XCTAssertEqual((oldEpochResp as? HTTPURLResponse)?.statusCode, 404)

        let newPageURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18898/api/rooms/\(info.roomCode)/pages/0?e=\(epochB)&t=\(info.viewToken)"))
        let (newPageData, newPageResp) = try await URLSession.shared.data(from: newPageURL)
        XCTAssertEqual((newPageResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(newPageData, jpegB)
    }

    func testRejoiningHostReplacesOldSocketAndWebViewerOnlyReceivesRenderedEvents() async throws {
        let server = EmbeddedCollabHostServer()
        let started = expectation(description: "host ready")
        server.onStarted = { _ in started.fulfill() }
        server.start(port: 18917, httpPort: 0)
        defer { server.stop() }
        await fulfillment(of: [started], timeout: 10)
        let info = try XCTUnwrap(server.info)
        let url = try XCTUnwrap(URL(string: "ws://127.0.0.1:18917/"))
        func receive(_ socket: URLSessionWebSocketTask) async throws -> [String: Any] {
            let reply = try await socket.receive()
            guard case .string(let text) = reply else { throw URLError(.cannotDecodeContentData) }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        }
        let original = URLSession.shared.webSocketTask(with: url)
        let replacement = URLSession.shared.webSocketTask(with: url)
        let viewer = URLSession.shared.webSocketTask(with: url)
        defer {
            for socket in [original, replacement, viewer] { socket.cancel(with: .goingAway, reason: nil) }
        }
        for socket in [original, replacement] {
            socket.resume()
            try await socket.send(.string(#"{"type":"join","client":"ipad","room":"\#(info.roomCode)","hostSecret":"\#(server.hostSecret)"}"#))
            let joined = try await receive(socket)
            XCTAssertEqual(joined["host"] as? Bool, true)
            let members = try await receive(socket)
            let list = try XCTUnwrap(members["list"] as? [[String: String]])
            XCTAssertEqual(list.map { $0["role"] ?? "" }, ["HOST"])
        }
        viewer.resume()
        try await viewer.send(.string(#"{"type":"join","client":"web","room":"\#(info.roomCode)","viewToken":"\#(info.viewToken)"}"#))
        let joined = try await receive(viewer)
        XCTAssertEqual(joined["host"] as? Bool, false)
        _ = try await receive(viewer) // members
        _ = try await receive(viewer) // reset
        try await replacement.send(.string(#"{"type":"sync_vector","body":"native-only"}"#))
        try await replacement.send(.string(#"{"type":"room_asset","body":"native-only"}"#))
        try await replacement.send(.string(#"{"type":"delta_batch","body":"native-only"}"#))
        try await replacement.send(.string(#"{"type":"viewport_sync","body":"visible"}"#))
        let visible = try await receive(viewer)
        XCTAssertEqual(visible["type"] as? String, "viewport_sync")
        try await replacement.send(.string(#"{"type":"policy","edit":true}"#))
        let policy = try await receive(viewer)
        XCTAssertEqual(policy["edit"] as? Bool, true)
        server.stop()
        XCTAssertFalse(server.allowEdits) // getter drains the server queue
        XCTAssertFalse(server.isRunning)
    }

    func testP204ViewerHTMLIncludesEpochResetAndOutOfOrderImageGuard() {
        let html = CollabWebViewerHTML.content
        XCTAssertFalse(html.contains("query.get('ws')"))
        XCTAssertTrue(html.contains("__SF_WS_PORT__"))
        XCTAssertTrue(html.contains("web_notebook_reset"))
        XCTAssertTrue(html.contains("latestRequestedRevByPage"))
        XCTAssertTrue(html.contains("reqEpoch !== currentEpoch"))
        XCTAssertTrue(html.contains("rev < newestRequested"))
    }

    func testR19AndR23RoomSyncTwoStageReceiptAndAssetSpillBeyondEight() async throws {
        let server = EmbeddedCollabHostServer()
        let started = expectation(description: "relay server started")
        var hostInfo: EmbeddedCollabHostServer.HostInfo?
        server.onStarted = { info in
            hostInfo = info
            started.fulfill()
        }
        server.start(port: 18907, httpPort: 18908)
        defer { server.stop() }
        await fulfillment(of: [started], timeout: 10)
        let info = try XCTUnwrap(hostInfo)
        server.allowEdits = true

        // Spin up Host panel + RoomSync via localhost WS
        let hostPanel = CollabRoomViewController()
        hostPanel.loadViewIfNeeded()
        let hostSync = RoomSync(hostPanel)
        defer {
            hostSync.stop()
            hostPanel.disconnect()
        }
        hostSync.configure(notebook: "nb-collab-suite")

        var hostRev: UInt64 = 1
        let sampleSnapshot = Data("SAMPLE-WAL-PAYLOAD".utf8)
        hostSync.revision = { hostRev }
        hostSync.snapshot = { (hostRev, sampleSnapshot) }

        let hostJoined = expectation(description: "host joined")
        hostSync.onRoomJoined = { _, _ in hostJoined.fulfill() }
        hostPanel.applyJoinPayloadForTesting("http://127.0.0.1:18908/r/\(info.roomCode)?ws=18907")
        await fulfillment(of: [hostJoined], timeout: 10)
        // Wait until the initial `members` frame grants EDITOR writer role before broadcasting assets.
        let writerReadyDeadline = Date().addingTimeInterval(5.0)
        while Date() < writerReadyDeadline {
            if case .connectedMember(_, let memberCount, _) = hostPanel.sessionState, memberCount != nil {
                break
            }
            try await Task.sleep(nanoseconds: 30_000_000)
        }

        // R23 / P2-06: Broadcast 10 distinct assets (> 8 in-memory LRU limit) BEFORE peer joins!
        var expectedAssets: [String: Data] = [:]
        for idx in 0..<10 {
            let bytes = Data("ASSET-IMAGE-\(idx)".utf8)
            let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            expectedAssets[hash] = bytes
            hostSync.broadcastAsset(hash: hash, name: "img-\(idx).png", data: bytes)
        }

        // Now connect late-joining Peer panel + RoomSync:
        // 1) First delta merge attempt returns `.failed` (R19 / P1-13) -> host MUST retry!
        // 2) Second delta merge attempt returns `.merged` -> host marks peer synced!
        // 3) Peer must also receive all 10 historical assets despite 8-slot RAM cache!
        let peerPanel = CollabRoomViewController()
        peerPanel.loadViewIfNeeded()
        let peerSync = RoomSync(peerPanel)
        defer {
            peerSync.stop()
            peerPanel.disconnect()
        }
        peerSync.configure(notebook: "nb-collab-suite")

        var mergeCalls = 0
        let secondMergeConfirmed = expectation(description: "peer retried and merged after initial failure")
        peerSync.receiveAndConfirm = { data, confirm in
            XCTAssertEqual(data, sampleSnapshot)
            mergeCalls += 1
            if mergeCalls == 1 {
                confirm(.failed)
            } else {
                confirm(.merged)
                if mergeCalls == 2 {
                    secondMergeConfirmed.fulfill()
                }
            }
        }

        var receivedAssets: [String: Data] = [:]
        let allTenAssetsReceived = expectation(description: "late peer received all 10 assets")
        peerSync.onReceiveAsset = { hash, _, data in
            receivedAssets[hash] = data
            if receivedAssets.count == 10 {
                allTenAssetsReceived.fulfill()
            }
        }

        peerPanel.applyJoinPayloadForTesting("http://127.0.0.1:18908/r/\(info.roomCode)?ws=18907")
        await fulfillment(of: [secondMergeConfirmed, allTenAssetsReceived], timeout: 15)
        XCTAssertGreaterThanOrEqual(mergeCalls, 2)
        XCTAssertEqual(receivedAssets, expectedAssets)
    }
}
