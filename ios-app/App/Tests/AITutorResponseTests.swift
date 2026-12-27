import XCTest
import Foundation
@testable import SFAIFeature

/// One ephemeral session per test, no shared handler or network access.
private final class TutorURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: url.path == "/denied" ? 401 : 200,
                                             httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let line = "data: {\"choices\":[{\"delta\":{\"content\":\"首段\"}}]}\r\n\r\n"
        let wire = url.path == "/partial" ? line : line + line + "data: [DONE]\n\n"
        client?.urlProtocol(self, didLoad: Data(wire.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class AITutorResponseTests: XCTestCase {
    private typealias Event = AITutorResponseParser.Event

    private func parse(_ input: String, mime: String? = "text/event-stream", chat: Bool = true) throws -> [Event] {
        var parser = try AITutorResponseParser(validateChat: chat, mimeType: mime)
        var events: [Event] = []
        for byte in input.utf8 {
            if let event = try parser.consume(byte) {
                events.append(event)
                if event.finished { return events }
            }
        }
        if let event = try parser.finish() { events.append(event) }
        return events
    }

    func testBOMMixedLineEndingsMultilineUTF8AndUnterminatedDone() throws {
        let wire = "\u{FEFF}: hello\r\nid: 1\rretry: 30\r\n"
            + "data: {\"choices\":\r\ndata: [{\"delta\":{\"content\":\"π≈三🧮\"}}]}\r\r"
            + "data: [DONE]"
        XCTAssertEqual(try parse(wire), [Event("π≈三🧮"), Event(finished: true)])
    }

    func testRawSSEPreservesWhitespaceAndEmptyDataFields() throws {
        let raw = "data:  one\ndata\ndata: two:three\n\ndata:\n\ndata: [DONE]\n\ndata: ignored"
        XCTAssertEqual(try parse(raw, chat: false), [Event(" one\n\ntwo:three"), Event(""), Event(finished: true)])
    }

    func testHeartbeatsRoleUsageAndTerminalContent() throws {
        let wire = "event: ping\ndata: ping\n\ndata:\n\n"
            + "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\",\"content\":null}}]}\n\n"
            + "data: {\"choices\":[],\"usage\":{}}\n\n"
            + "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"},\"finish_reason\":\"stop\"}]}"
        XCTAssertEqual(try parse(wire, mime: nil), [Event("完成", finished: true)])
    }

    func testPartialOutputIsNeverMarkedSuccessfulAtEOFOrLengthLimit() throws {
        let partial = "data: {\"choices\":[{\"delta\":{\"content\":\"片段\"}}]}"
        XCTAssertEqual(try parse(partial), [Event("片段")])
        let cutoff = "data: {\"choices\":[{\"delta\":{\"content\":\"末段\"},\"finish_reason\":\"length\"}]}"
        XCTAssertEqual(try parse(cutoff), [Event("末段", finished: true, interrupted: true)])
    }

    func testCompleteJSONAndInvalidResponses() throws {
        let json = #"{"choices":[{"message":{"content":"多行\n答案"},"finish_reason":"stop"}]}"#
        XCTAssertEqual(try parse(json, mime: "application/json"), [Event("多行\n答案", finished: true)])
        XCTAssertThrowsError(try parse(json, mime: "text/html"))
        XCTAssertThrowsError(try parse("{}", mime: "application/json"))
        XCTAssertThrowsError(try parse(#"{"choices":[]}"#, mime: "application/json"))
        XCTAssertThrowsError(try parse("data: nope\n\n"))
        XCTAssertThrowsError(try parse(#"data: {"choices":[{"delta":{"content":17}}]}"#))
        XCTAssertThrowsError(try parse(#"data: {"choices":[{"delta":{},"finish_reason":42}]}"#))
    }

    func testServerErrorsDoNotEchoPrivatePayloads() {
        for wire in ["event: error\ndata: private-data\n\n", "event: error\n\n",
                     "data: {\"error\":{\"message\":\"private-data\"}}\n\n"] {
            XCTAssertThrowsError(try parse(wire)) { error in
                XCTAssertTrue(error is AITutorError)
                XCTAssertFalse(error.localizedDescription.contains("private-data"))
            }
        }
    }

    func testMalformedUTF8AndSizeBudgets() throws {
        var parser = try AITutorResponseParser(validateChat: true, mimeType: nil)
        _ = try parser.consume(0xff)
        XCTAssertThrowsError(try parser.consume(10))
        let line = String(repeating: "a", count: 132_000)
        XCTAssertThrowsError(try parse("data: \(line)\ndata: \(line)\n\n", chat: false))
        let chunk = "data: {\"choices\":[{\"delta\":{\"content\":\"\(line)\"}}]}\n\n"
        XCTAssertThrowsError(try parse(chunk + chunk))
    }

    func testHTTPFailureAndEarlyEOFLeavePartialOutputRecoverable() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TutorURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = AITutorSSEClient(session: session)
        let base = try XCTUnwrap(URL(string: "https://example.invalid"))
        var output = ""
        do {
            try await client.streamPrompt(endpoint: base.appendingPathComponent("denied"), apiKey: "",
                                          bodyJSON: Data(), validateChat: true) { output += $0 }
            XCTFail("HTTP error should not be parsed")
        } catch AITutorError.httpStatus(let status) {
            XCTAssertEqual(status, 401)
        }
        XCTAssertEqual(output, "")
        do {
            try await client.streamPrompt(endpoint: base.appendingPathComponent("partial"), apiKey: "",
                                          bodyJSON: Data(), validateChat: true) { output += $0 }
            XCTFail("Missing terminal event")
        } catch AITutorError.serverErrorEvent(let message) {
            XCTAssertTrue(message.contains("提前结束"))
        }
        XCTAssertEqual(output, "首段")
    }

    func testCancellationDuringDeliveryStopsBufferedDeltas() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TutorURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = AITutorSSEClient(session: session)
        let url = try XCTUnwrap(URL(string: "https://example.invalid/stream"))
        let worker = Task { () throws -> [String] in
            var delivered: [String] = []
            do {
                try await client.streamPrompt(endpoint: url, apiKey: "", bodyJSON: Data(), validateChat: true) { text in
                    delivered.append(text)
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                XCTFail("Cancelled stream completed")
            } catch is CancellationError {
                return delivered
            }
            return delivered
        }
        let result = try await worker.value
        XCTAssertEqual(result, ["首段"])
    }

    func testEndpointAndBearerValidationIsSharedByRequestAndSettings() throws {
        let client = AITutorSSEClient(timeoutInterval: .nan)
        let cloud = SFAIModelCatalogStore.openAIPreset().endpoint
        XCTAssertThrowsError(try SFAIModelCatalogStore.requestKey(" ", endpoint: cloud))
        XCTAssertEqual(try SFAIModelCatalogStore.requestKey("", endpoint: "http://localhost:8080/chat"), "")
        for raw in ["https://user:pass@example.org/v1", "https://example.org/path?token=abc",
                    "https://example.org/#fragment", "http://example.org/v1", "https://example.org:0/v1"] {
            XCTAssertFalse(SFAIServiceProfile(alias: "test", endpoint: raw).hasValidEndpoint, raw)
            if let url = URL(string: raw) {
                XCTAssertThrowsError(try client.makeRequest(endpoint: url, apiKey: "", bodyJSON: Data()))
            }
        }
        let url = try XCTUnwrap(URL(string: "http://localhost:8080/chat"))
        let request = try client.makeRequest(endpoint: url, apiKey: " demo \n", bodyJSON: Data())
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer demo")
        XCTAssertEqual(request.timeoutInterval, 90)
        XCTAssertFalse(request.httpShouldHandleCookies)
        let noKey = try client.makeRequest(endpoint: url, apiKey: " \n", bodyJSON: Data())
        XCTAssertNil(noKey.value(forHTTPHeaderField: "Authorization"))
        XCTAssertThrowsError(try client.makeRequest(endpoint: url, apiKey: "a\r\nX-Test:b", bodyJSON: Data()))
        XCTAssertThrowsError(try client.makeRequest(endpoint: url, apiKey: "a b", bodyJSON: Data()))
    }

    func testLegacyMigrationKeepsSelectionAndStableIDs() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let endpoint = "https://example.org/chat"
        defaults.set("  \(endpoint) ", forKey: "sf.ai.endpoint")
        defaults.set("my-model", forKey: "sf.ai.model." + endpoint)
        let first = try XCTUnwrap(SFAIModelCatalogStore.resolveCurrent(defaults: defaults))
        let second = try XCTUnwrap(SFAIModelCatalogStore.resolveCurrent(defaults: defaults))
        XCTAssertEqual(first.profile.endpoint, endpoint)
        XCTAssertEqual(first.model.modelID, "my-model")
        XCTAssertEqual(first.model.vision, .unknown)
        XCTAssertEqual(first.profile.id, second.profile.id)
        XCTAssertEqual(first.model.id, second.model.id)
    }

    func testDamagedOrRemovedConfigurationDoesNotRedirectToDefaultProvider() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data([0xff]), forKey: SFAIModelCatalogStore.profilesKey)
        XCTAssertNil(SFAIModelCatalogStore.resolveCurrent(defaults: defaults))
        SFAIModelCatalogStore.saveProfiles([], defaults: defaults)
        XCTAssertTrue(SFAIModelCatalogStore.loadProfiles(defaults: defaults).isEmpty)
        SFAIModelCatalogStore.saveProfiles([SFAIModelCatalogStore.openAIPreset()], defaults: defaults)
        defaults.set(Data([0xff]), forKey: SFAIModelCatalogStore.selectionKey)
        XCTAssertNil(SFAIModelCatalogStore.resolveCurrent(defaults: defaults))
        SFAIModelCatalogStore.saveSelection(.init(profileID: "deleted", modelEntryID: "missing"), defaults: defaults)
        XCTAssertNil(SFAIModelCatalogStore.resolveCurrent(defaults: defaults))
    }

    func testUnknownVisionOmitsImageAndBlankModelIsRejected() throws {
        let body = try SFAIModelCatalogStore.buildChatRequestBody(
            modelID: " model ", systemPrompt: "sys", history: [], userText: "question",
            attachImage: true, vision: .unknown, jpegBase64: "AAAA"
        )
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "model")
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("image_url"))
        XCTAssertThrowsError(try SFAIModelCatalogStore.buildChatRequestBody(
            modelID: " ", systemPrompt: "", history: [], userText: "q",
            attachImage: false, vision: .unknown, jpegBase64: nil
        ))
    }
}
