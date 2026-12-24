import XCTest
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
}
