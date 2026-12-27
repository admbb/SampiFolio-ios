import XCTest
import UIKit
import SFMath
import SFNetwork
import SFUIKitDesign

final class SFModuleBoundaryTests: XCTestCase {
    func testSingleSlotReservesOverflowEvenDuringDrag() {
        let tabs = [0.1, 0.5, 0.9].map { SFFloatingTabLayout.TabInput(desiredRatio: CGFloat($0)) }
        for side in [SFDockSide.left, .right] {
            let band = CGRect(x: 12, y: 40, width: 320, height: 56)
            let result = SFFloatingTabLayout.layout(tabs: tabs, side: side, within: band, preferredIndex: 2)
            XCTAssertTrue(result.slots.isEmpty)
            XCTAssertEqual(result.overflowIndices, [0, 1, 2])
            XCTAssertEqual(result.overflowGroupFrame?.minY, band.minY)

            let taller = CGRect(x: 12, y: 40, width: 320, height: 120)
            let two = SFFloatingTabLayout.layout(tabs: tabs, side: side, within: taller, preferredIndex: 2)
            XCTAssertEqual(two.slots.map(\.index), [2])
            XCTAssertEqual(two.overflowIndices, [0, 1])
            XCTAssertEqual(two.slots.first?.frame.maxY, taller.minY + 56)
        }
    }

    func testTabLayoutRejectsInvalidMetricsAndBoundsHugeCapacity() {
        let band = CGRect(x: 0, y: 0, width: 320, height: 180)
        let metrics: [(CGFloat, CGFloat)] = [(0, 0), (-10, 10), (.nan, 8), (56, -.infinity), (56, -1)]
        for (height, gap) in metrics {
            let result = SFFloatingTabLayout.layout(count: 2, side: .left, within: band,
                                                    itemHeight: height, spacing: gap)
            XCTAssertTrue(result.slots.isEmpty)
            XCTAssertNil(result.overflowGroupFrame)
            XCTAssertEqual(result.overflowIndices, [0, 1])
        }
        let huge = CGRect(x: 0, y: 0, width: 320, height: 1e24)
        XCTAssertEqual(SFFloatingTabLayout.layout(count: 1, side: .left, within: huge).slots.count, 1)
    }

    func testDecodedInvalidFramesRecoverWithoutLosingMetadata() throws {
        let bad = CGRect(x: 4, y: 5, width: -10, height: 120)
        let record = SFFloatingWindowRecord(mode: .tab, lastExpandedFrame: bad, preMaximizeFrame: .zero,
                                            tabEdgeRatio: 0.75, orderIndex: 7, resourceKey: "lesson")
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(SFFloatingWindowRecord.self, from: data)
        XCTAssertEqual(decoded.lastExpandedFrame, SFFloatingWindowRecord().lastExpandedFrame)
        XCTAssertNil(decoded.preMaximizeFrame)
        XCTAssertEqual(decoded.mode, .tab)
        XCTAssertEqual(decoded.tabEdgeRatio, 0.75)
        XCTAssertEqual(decoded.orderIndex, 7)
        XCTAssertEqual(decoded.resourceKey, "lesson")
    }

    @MainActor
    func testRendererRejectsUnrepresentablePixelsBeforeDrawing() {
        for width in [CGFloat.infinity, CGFloat.greatestFiniteMagnitude, CGFloat.nan] {
            XCTAssertNil(SFDesignTokens.renderSRGBImage(size: CGSize(width: width, height: 1)) { _ in
                XCTFail("Invalid dimensions reached the drawing callback")
            })
        }
    }

    func testMathInputsCannotBeTruncatedAtNUL() throws {
        XCTAssertThrowsError(try RustMathBridge.calculate("2+2\0+3", op: 1).get())
        XCTAssertThrowsError(try RustMathBridge.latexToGeoGebra("x\0+y").get())
        XCTAssertEqual(try RustMathBridge.calculate("2+2", op: 1).get(), "4")
    }

    func testLocalHostAndEndpointBoundaries() throws {
        for host in ["Teacher.LOCAL", "lab-2.local", "172.16.0.1", "172.31.255.255", "::1", "[::1]"] {
            XCTAssertTrue(CollabSecurityPolicy.isTrustedLocalHost(host), host)
        }
        for host in [".local", "x..local", "-x.local", "a/b.local", "172.32.0.1", "10.0.01.1"] {
            XCTAssertFalse(CollabSecurityPolicy.isTrustedLocalHost(host), host)
        }
        let loopback = try XCTUnwrap(URL(string: "ws://[::1]:8787/ws"))
        XCTAssertTrue(CollabSecurityPolicy.isAllowedEndpoint(loopback))
        for raw in ["wss://user@example.org/ws", "ws://localhost:0", "wss://example.org/ws#fragment"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(CollabSecurityPolicy.isAllowedEndpoint(url), raw)
        }
    }

    func testEnvelopeBoundsAndOptionalLegacyType() {
        XCTAssertTrue(CollabSecurityPolicy.isValidJsonEnvelope(" \n{\"version\":1}\t"))
        XCTAssertTrue(CollabSecurityPolicy.isValidJsonEnvelope(#"{"type":"joined"}"#))
        for raw in ["[]", "{", #"{"type":null}"#, #"{"type":7}"#, #"{"type":"  "}"#] {
            XCTAssertFalse(CollabSecurityPolicy.isValidJsonEnvelope(raw), raw)
        }
        let longType = String(repeating: "a", count: 65)
        XCTAssertFalse(CollabSecurityPolicy.isValidJsonEnvelope("{\"type\":\"\(longType)\"}"))
        let payload = String(repeating: "数", count: CollabSecurityPolicy.maxMessageBytes / 3)
        XCTAssertFalse(CollabSecurityPolicy.isValidJsonEnvelope("{\"data\":\"\(payload)\"}"))
    }

    @MainActor
    func testConnectionPreflightAndDisconnectedCompletion() throws {
        let client = CollabWebSocketClient()
        let local = try XCTUnwrap(URL(string: "ws://localhost:8787"))
        let secure = try XCTUnwrap(URL(string: "wss://example.org"))
        var errors = 0
        client.onError = { _ in errors += 1 }
        XCTAssertFalse(client.connect(to: local, authToken: "test"))
        XCTAssertFalse(client.connect(to: local, pinnedCertSha256Hex: String(repeating: "a", count: 64)))
        XCTAssertFalse(client.connect(to: secure, pinnedCertSha256Hex: String(repeating: "z", count: 64)))
        XCTAssertFalse(client.connect(to: secure, authToken: "a\r\nb"))
        XCTAssertEqual(errors, 4)
        var results: [Bool] = []
        client.send("") { results.append($0) }
        client.send("{}") { results.append($0) }
        client.disconnect()
        client.disconnect()
        XCTAssertEqual(results, [false, false])
        XCTAssertEqual(client.trafficSnapshot().sent, 0)
    }
}
