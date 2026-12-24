import XCTest
import SFCollabFeature
@testable import SampiFolioApp

@MainActor
final class CollabLiveViewerTests: XCTestCase {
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
        XCTAssertTrue(info.webViewerURLString.contains(":18788/r/\(info.roomCode)?ws=18787"))

        // 1. Viewer HTML route
        let htmlURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/r/\(info.roomCode)?ws=18787"))
        let (htmlData, htmlResp) = try await URLSession.shared.data(from: htmlURL)
        XCTAssertEqual((htmlResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: htmlData, as: UTF8.self).contains("SampiFolio"))

        // 2. Wrong room -> 403
        let badURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/api/rooms/000000/pages/0"))
        let (_, badResp) = try await URLSession.shared.data(from: badURL)
        XCTAssertEqual((badResp as? HTTPURLResponse)?.statusCode, 403)

        // 3. Empty page -> 204
        let emptyURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/api/rooms/\(info.roomCode)/pages/0"))
        let (_, emptyResp) = try await URLSession.shared.data(from: emptyURL)
        XCTAssertEqual((emptyResp as? HTTPURLResponse)?.statusCode, 204)

        // 4. Cached page -> 200 image/jpeg
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xD9])
        server.updatePageSnapshot(pageIndex: 0, revision: 2, worldWidth: 1190, worldHeight: 1684, jpegData: jpeg)
        try await Task.sleep(nanoseconds: 120_000_000)
        let (pageData, pageResp) = try await URLSession.shared.data(from: emptyURL)
        XCTAssertEqual((pageResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(pageData, jpeg)

        // 5. Pages list JSON
        let listURL = try XCTUnwrap(URL(string: "http://127.0.0.1:18788/api/rooms/\(info.roomCode)/pages"))
        let (listData, listResp) = try await URLSession.shared.data(from: listURL)
        XCTAssertEqual((listResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: listData, as: UTF8.self).contains("\"rev\":2"))
    }
}
