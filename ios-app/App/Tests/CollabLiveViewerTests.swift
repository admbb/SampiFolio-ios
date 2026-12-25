import XCTest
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
        server.updatePageSnapshot(pageIndex: 0, revision: 2, worldWidth: 1190, worldHeight: 1684, jpegData: jpeg)
        try await Task.sleep(nanoseconds: 120_000_000)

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
        // Occupy HTTP port 18898 temporarily to verify P2-03 independent WS readiness + HTTP retry.
        let blocker = try NWListener(using: .tcp, on: 18898)
        let blockerReady = expectation(description: "blocker ready")
        blocker.stateUpdateHandler = { state in
            if case .ready = state { blockerReady.fulfill() }
        }
        blocker.start(queue: .global())
        await fulfillment(of: [blockerReady], timeout: 5)

        let server = EmbeddedCollabHostServer()
        let started = expectation(description: "ws host started")
        var hostInfo: EmbeddedCollabHostServer.HostInfo?
        server.onStarted = { info in
            hostInfo = info
            started.fulfill()
        }
        server.start(port: 18897, httpPort: 18898)
        defer {
            blocker.cancel()
            server.stop()
        }
        await fulfillment(of: [started], timeout: 10)
        let info = try XCTUnwrap(hostInfo)
        XCTAssertTrue(server.isWebSocketReady)

        if !server.isHTTPViewerReady {
            let httpRecovered = expectation(description: "http viewer recovered")
            server.onHTTPViewerStateChanged = { ready, _, _ in
                if ready { httpRecovered.fulfill() }
            }
            blocker.cancel()
            try await Task.sleep(nanoseconds: 150_000_000)
            server.retryHTTPViewerServer(httpPort: 18898)
            await fulfillment(of: [httpRecovered], timeout: 10)
        } else {
            blocker.cancel()
        }
        XCTAssertTrue(server.isHTTPViewerReady)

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

    func testP204ViewerHTMLIncludesEpochResetAndOutOfOrderImageGuard() {
        let html = CollabWebViewerHTML.content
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
