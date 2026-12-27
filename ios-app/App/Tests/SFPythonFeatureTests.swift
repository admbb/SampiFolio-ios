import XCTest
import UIKit
import SFPythonFeature
import SFModel
import SFUIKitDesign

final class SFPythonFeatureTests: XCTestCase {
    private lazy var executor = SFOfflinePythonExecutor()

    private func runCode(_ code: String) async throws -> SFPythonResult {
        let done = expectation(description: "Python callback")
        var output: SFPythonResult?
        executor.execute(code) { result in
            XCTAssertTrue(Thread.isMainThread)
            output = result
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 30)
        return try XCTUnwrap(output)
    }

    func testSolve() async throws {
        let result = try await runCode("sp.solve(x**2 - 5*x + 6, x)")
        XCTAssertEqual(result.stderr, "")
        XCTAssertTrue(result.latex.contains("2") && result.latex.contains("3"))
    }

    func testOCR() async throws {
        let ocr = try await runCode("from sympy.parsing.latex import parse_latex\nsp.simplify(parse_latex('x+x'))")
        XCTAssertEqual(ocr.stderr, "")
        XCTAssertEqual(ocr.latex, "2 x")
    }

    func testChinesePlot() async throws {
        let result = try await runCode("plt.plot([-2, 0, 2], [4, 0, 4])\nplt.title('二次函数')")
        XCTAssertEqual(result.stderr, "")
        let svg = try XCTUnwrap(result.svgs.first)
        XCTAssertTrue(svg.contains("<svg") && svg.contains("二次函数") && svg.contains("</svg>"))
        XCTAssertFalse(svg.contains("�"))
        XCTAssertTrue(svg.contains("font-family"))
        XCTAssertFalse(svg.contains("−"))
    }

    func testBoundedClassroomCode() async throws {
        let result = try await runCode("a,b=0,1\nfor i in range(10):\n a,b=b,a+b\nprint(a, [i if i>0 else -i for i in range(-1,2)])")
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(result.stdout, "55 [1, 0, 1]\n")
        let denied = try await runCode("for i in range(10**8): pass")
        XCTAssertTrue(denied.stderr.contains("2000"))
    }

    func testRestrictedModules() async throws {
        for module in ["ctypes", "socket", "subprocess", "urllib", "http", "pip"] {
            let result = try await runCode("import " + module)
            XCTAssertTrue(result.stderr.contains("禁用"), module)
        }
    }

    func testTimeoutAndRecovery() async throws {
        _ = try await runCode("1")
        let start = ProcessInfo.processInfo.systemUptime
        let heartbeat = expectation(description: "main queue remains responsive")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 4)
            heartbeat.fulfill()
        }
        let result = try await runCode("while True: pass")
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertTrue(result.stderr.contains("TimeoutError"))
        XCTAssertGreaterThanOrEqual(elapsed, 4.8)
        XCTAssertLessThan(elapsed, 12.0)
        await fulfillment(of: [heartbeat], timeout: 1)
        let recovery = try await runCode("1+2")
        XCTAssertEqual(recovery.latex, "3")
    }

    func testOfflineByteLimitsAndCapabilities() async throws {
        let oversized = try await runCode(String(repeating: "数", count: 5462))
        XCTAssertTrue(oversized.stderr.contains("16 KB"))
        let denied = try await runCode("f = sp.solve")
        XCTAssertTrue(denied.stderr.contains("PermissionError"))
        let output = try await runCode("for i in range(2000): print('数学课堂演算')")
        XCTAssertTrue(output.stderr.contains("已截断"))
        XCTAssertLessThanOrEqual(output.stdout.utf8.count, 32768)
        XCTAssertGreaterThan(output.stdout.utf8.count, 32764)
        XCTAssertFalse(output.stdout.contains("�"))
    }

    func testOfflineCancelSkipsPendingCodeAndResetClearsVariables() async throws {
        _ = try await runCode("saved = 12")
        executor.execute("while True: pass") { _ in XCTFail("cancelled callback") }
        executor.execute("saved = 13") { _ in XCTFail("queued callback") }
        executor.cancelCurrentRequest()
        let retained = try await runCode("saved")
        XCTAssertEqual(retained.latex, "12")
        executor.reset()
        let cleared = try await runCode("saved")
        XCTAssertTrue(cleared.stderr.contains("NameError"))
    }

    func testCardRoundTripAndLegacyDecoding() throws {
        let rect = CGRect(x: 10, y: 15, width: 240, height: 160)
        let formula = SFFormulaItem(worldRect: rect, latex: "x", pythonSource: "x")
        let image = SFImageCard(worldRect: rect, fileName: "Python.png", pythonSource: "plt.grid()", pythonSVG: "<svg/>")
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(SFFormulaItem.self, from: encoder.encode(formula)), formula)
        XCTAssertEqual(try decoder.decode(SFImageCard.self, from: encoder.encode(image)), image)
        let old = SFFormulaItem(worldRect: rect, latex: "1")
        XCTAssertNil(try decoder.decode(SFFormulaItem.self, from: encoder.encode(old)).pythonSource)
    }
}

// MARK: - Modal Cloud Python Tests

private final class InMemoryModalCredentialStore: SFModalCredentialStoring {
    private var storage: [String: String] = [:]
    var rejectWrite: ((String, String) -> Bool)?
    var rejectDelete = false

    func save(key: String, value: String) -> Bool {
        if rejectWrite?(key, value) == true { return false }
        storage[key] = value
        return true
    }

    func read(key: String) -> String? {
        storage[key]
    }

    func delete(key: String) -> Bool {
        guard !rejectDelete else { return false }
        storage.removeValue(forKey: key)
        return true
    }
}

private final class StubOfflinePythonExecutor: SFPythonExecutor {
    var pending: [(SFPythonResult) -> Void] = []

    func execute(_ code: String, completion: @escaping (SFPythonResult) -> Void) {
        pending.append(completion)
    }

    func reset() {}
}

private final class MockModalURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    static var delayedHandler: ((URLRequest, @escaping (Result<(HTTPURLResponse, Data), Error>) -> Void) -> Void)?
    private var cancelled = false
    private let stateLock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let delayed = Self.delayedHandler {
            delayed(request) { [weak self] outcome in
                guard let self else { return }
                self.stateLock.lock()
                let isCancelled = self.cancelled
                self.stateLock.unlock()
                guard !isCancelled else { return }
                switch outcome {
                case .success(let (response, data)):
                    self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    self.client?.urlProtocol(self, didLoad: data)
                    self.client?.urlProtocolDidFinishLoading(self)
                case .failure(let error):
                    self.client?.urlProtocol(self, didFailWithError: error)
                }
            }
            return
        }
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        stateLock.lock()
        cancelled = true
        stateLock.unlock()
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }
}

final class SFModalPythonTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var credentials: InMemoryModalCredentialStore!
    private var config: SFModalPythonConfig!
    private var session: URLSession!
    private var executor: SFModalPythonExecutor!

    override func setUpWithError() throws {
        suiteName = "com.sampifolio.tests.modal.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        credentials = InMemoryModalCredentialStore()
        config = SFModalPythonConfig(defaults: defaults, credentialStore: credentials)

        let urlConfig = URLSessionConfiguration.ephemeral
        urlConfig.protocolClasses = [MockModalURLProtocol.self]
        session = URLSession(configuration: urlConfig)
        executor = SFModalPythonExecutor(config: config, urlSession: session)

        MockModalURLProtocol.handler = nil
        MockModalURLProtocol.delayedHandler = nil
    }

    override func tearDownWithError() throws {
        MockModalURLProtocol.handler = nil
        MockModalURLProtocol.delayedHandler = nil
        session.invalidateAndCancel()
        if let suiteName { defaults.removePersistentDomain(forName: suiteName) }
    }

    private func configureValidCredentials() {
        XCTAssertTrue(config.saveConfiguration(
            endpoint: "https://example-user--sampifolio-math-runner-run-math.modal.run",
            key: "wk-test-key",
            secret: "ws-test-secret"
        ))
    }

    private func bodyData(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read > 0 { data.append(buffer, count: read) }
            else { break }
        }
        return data
    }

    func testModalConfigValidationPersistenceAndClear() {
        XCTAssertNil(SFModalPythonConfig.validatedEndpointURL("http://insecure.modal.run"))
        XCTAssertNil(SFModalPythonConfig.validatedEndpointURL("https://user:pass@example.modal.run"))
        XCTAssertNil(SFModalPythonConfig.validatedEndpointURL("not-a-url"))
        XCTAssertNotNil(SFModalPythonConfig.validatedEndpointURL("https://demo.modal.run"))

        // Cannot switch to cloud mode before configuring URL + Key + Secret.
        XCTAssertEqual(config.executionMode, .offline)
        XCTAssertFalse(config.isConfigured)
        XCTAssertFalse(config.selectMode(.modalCloud))
        XCTAssertEqual(config.executionMode, .offline)

        configureValidCredentials()
        XCTAssertTrue(config.isConfigured)
        // Secrets must never be written to UserDefaults.
        XCTAssertNil(defaults.string(forKey: SFModalPythonConfig.modalKeyAccount))
        XCTAssertNil(defaults.string(forKey: SFModalPythonConfig.modalSecretAccount))

        XCTAssertTrue(config.selectMode(.modalCloud))
        let reloaded = SFModalPythonConfig(defaults: defaults, credentialStore: credentials)
        XCTAssertEqual(reloaded.executionMode, .modalCloud)
        XCTAssertTrue(reloaded.isConfigured)

        reloaded.clearCredentials()
        XCTAssertFalse(reloaded.isConfigured)
        XCTAssertEqual(reloaded.executionMode, .offline)
        XCTAssertEqual(reloaded.modalKey, "")
        XCTAssertEqual(reloaded.modalSecret, "")
    }

    func testInvalidHeaderAndEndpointDoNotReplaceWorkingCredentials() {
        configureValidCredentials()
        let original = config.endpointURLString
        for value in ["https://example.org:0", "https://example.org:65536",
                      "https://example.org/path bad", "https://example.org/#fragment"] {
            XCTAssertNil(SFModalPythonConfig.validatedEndpointURL(value))
        }
        for value in ["wk-test\r\nX-Header: bad", "wk test", "wk-\u{0}x"] {
            XCTAssertFalse(config.saveConfiguration(endpoint: "https://other.example", key: value, secret: "s"))
            XCTAssertFalse(config.saveConfiguration(endpoint: "https://other.example", key: "k", secret: value))
        }
        XCTAssertEqual(config.endpointURLString, original)
        XCTAssertEqual(config.modalKey, "wk-test-key")
        XCTAssertEqual(config.modalSecret, "ws-test-secret")
    }

    func testFailedCredentialWriteRollsBackOrDisablesCloud() {
        configureValidCredentials()
        XCTAssertTrue(config.selectMode(.modalCloud))
        let original = config.endpointURLString
        credentials.rejectWrite = { account, _ in account == SFModalPythonConfig.modalSecretAccount }
        XCTAssertFalse(config.saveConfiguration(endpoint: "https://other.example", key: "new", secret: "secret"))
        XCTAssertEqual(config.modalKey, "wk-test-key")
        XCTAssertEqual(config.modalSecret, "ws-test-secret")
        XCTAssertEqual(config.endpointURLString, original)
        credentials.rejectWrite = { _, value in value != "new" }
        XCTAssertFalse(config.saveConfiguration(endpoint: "https://other.example", key: "new", secret: "secret"))
        XCTAssertFalse(config.isConfigured)
        XCTAssertEqual(config.executionMode, .offline)
    }

    func testFailedCredentialRemovalDisablesCloud() {
        configureValidCredentials()
        XCTAssertTrue(config.selectMode(.modalCloud))
        credentials.rejectDelete = true
        XCTAssertFalse(config.clearCredentials())
        XCTAssertFalse(config.isConfigured)
        XCTAssertEqual(config.executionMode, .offline)
    }

    func testModalExecutorSendsPostAuthHeadersAndDecodesResult() async throws {
        configureValidCredentials()
        var capturedRequest: URLRequest?
        var capturedBody: [String: String]?

        MockModalURLProtocol.handler = { [weak self] request in
            capturedRequest = request
            if let data = self?.bodyData(from: request) {
                capturedBody = try JSONSerialization.jsonObject(with: data) as? [String: String]
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let payload = #"{"stdout":"42\n","stderr":"","latex":"x^{2}","svgs":["<svg></svg>"]}"#
            return (response, Data(payload.utf8))
        }

        let done = expectation(description: "modal execute")
        var received: SFPythonResult?
        executor.execute("sp.expand(x**2)") { result in
            XCTAssertTrue(Thread.isMainThread)
            received = result
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)

        XCTAssertEqual(capturedRequest?.httpMethod, "POST")
        XCTAssertEqual(capturedRequest?.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(capturedRequest?.value(forHTTPHeaderField: "Modal-Key"), "wk-test-key")
        XCTAssertEqual(capturedRequest?.value(forHTTPHeaderField: "Modal-Secret"), "ws-test-secret")
        XCTAssertEqual(capturedBody?["source"], "sp.expand(x**2)")
        XCTAssertNotNil(capturedBody?["session"])

        let result = try XCTUnwrap(received)
        XCTAssertEqual(result.stdout, "42\n")
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(result.latex, "x^{2}")
        XCTAssertEqual(result.svgs, ["<svg></svg>"])
    }

    func testModalExecutorUnconfiguredIntercept() async throws {
        let done = expectation(description: "unconfigured error")
        var output: SFPythonResult?
        executor.execute("1+1") { result in
            XCTAssertTrue(Thread.isMainThread)
            output = result
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(output?.stderr, "请先配置 Modal 地址与 Proxy Token")
    }

    func testModalExecutorErrorMappings() async throws {
        configureValidCredentials()
        let cases: [(Int?, URLError.Code?, String)] = [
            (307, nil, "重定向"),
            (401, nil, "401"),
            (404, nil, "404"),
            (429, nil, "429"),
            (nil, .timedOut, "超时"),
            (nil, .notConnectedToInternet, "网络不可用")
        ]

        for (status, urlCode, expectedToken) in cases {
            MockModalURLProtocol.handler = { request in
                if let urlCode { throw URLError(urlCode) }
                let response = HTTPURLResponse(url: request.url!, statusCode: status ?? 500, httpVersion: nil, headerFields: nil)!
                return (response, Data())
            }
            let done = expectation(description: "error \(expectedToken)")
            var result: SFPythonResult?
            executor.execute("1+1") { res in
                XCTAssertTrue(Thread.isMainThread)
                result = res
                done.fulfill()
            }
            await fulfillment(of: [done], timeout: 5)
            XCTAssertTrue(result?.stderr.contains(expectedToken) == true, "Expected \(expectedToken), got \(result?.stderr ?? "")")
        }
    }

    func testResponseLimitsAndUnicodeTruncation() async throws {
        configureValidCredentials()
        let longText = String(repeating: "中文🙂", count: 5000)
        let json = try JSONSerialization.data(withJSONObject: [
            "stdout": longText, "stderr": longText, "latex": "x", "svgs": [String]()
        ] as [String: Any])
        for declaredLength in [true, false] {
            MockModalURLProtocol.handler = { request in
                let headers = declaredLength ? ["Content-Length": String(SFModalPythonExecutor.maxResponseBytes + 1)] : [:]
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!, json)
            }
            let done = expectation(description: "bounded output")
            executor.execute("print(1)") { result in
                if declaredLength {
                    XCTAssertTrue(result.stderr.contains("过大"))
                } else {
                    for text in [result.stdout, result.stderr] {
                        XCTAssertLessThanOrEqual(text.utf8.count, 32768)
                        XCTAssertTrue(text.contains("已截断"))
                        XCTAssertFalse(text.contains("�"))
                    }
                    XCTAssertEqual(result.latex, "x")
                }
                done.fulfill()
            }
            await fulfillment(of: [done], timeout: 5)
        }
    }

    @MainActor
    func testResetSuppressesLocalValidationCallback() async {
        let old = expectation(description: "reset validation")
        old.isInverted = true
        executor.execute("1") { _ in old.fulfill() }
        executor.reset()
        let next = expectation(description: "current validation")
        executor.execute(String(repeating: "数", count: 5462)) { result in
            XCTAssertTrue(result.stderr.contains("16 KB"))
            next.fulfill()
        }
        await fulfillment(of: [old, next], timeout: 1)
    }

    func testModalExecutorCancelAndStaleTokenProtection() async throws {
        configureValidCredentials()

        // 1. User-initiated cancel reports cancellation cleanly.
        let started = expectation(description: "cancel request started")
        let cancelled = expectation(description: "cancel callback received")
        MockModalURLProtocol.delayedHandler = { _, _ in
            started.fulfill()
        }
        var cancelResult: SFPythonResult?
        executor.execute("import time; time.sleep(10)") { res in
            cancelResult = res
            cancelled.fulfill()
        }
        await fulfillment(of: [started], timeout: 5)
        executor.cancelCurrentRequest()
        await fulfillment(of: [cancelled], timeout: 5)
        XCTAssertEqual(cancelResult?.stderr, "已取消云端运行")

        // 2. Stale response from an earlier request must never overwrite a newer request.
        let replyLock = NSLock()
        var firstCompletion: ((Result<(HTTPURLResponse, Data), Error>) -> Void)?
        var secondCompletion: ((Result<(HTTPURLResponse, Data), Error>) -> Void)?
        let firstStarted = expectation(description: "first request started")
        let secondStarted = expectation(description: "second request started")
        MockModalURLProtocol.delayedHandler = { [weak self] request, reply in
            var source: String?
            if let body = self?.bodyData(from: request),
               let dict = (try? JSONSerialization.jsonObject(with: body)) as? [String: String] {
                source = dict["source"]
            }
            replyLock.lock()
            if source == "first" {
                firstCompletion = reply
                replyLock.unlock()
                firstStarted.fulfill()
            } else {
                secondCompletion = reply
                replyLock.unlock()
                secondStarted.fulfill()
            }
        }
        var callbacks: [String] = []
        let secondDone = expectation(description: "second callback received")
        executor.execute("first") { res in callbacks.append(res.stdout) }
        await fulfillment(of: [firstStarted], timeout: 5)
        executor.execute("second") { res in
            callbacks.append(res.stdout)
            secondDone.fulfill()
        }
        await fulfillment(of: [secondStarted], timeout: 5)
        let url = try XCTUnwrap(config.validEndpointURL)
        let okResp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        replyLock.lock()
        let firstReply = firstCompletion
        let secondReply = secondCompletion
        replyLock.unlock()
        secondReply?(.success((okResp, Data(#"{"stdout":"SECOND","stderr":"","latex":"","svgs":[]}"#.utf8))))
        firstReply?(.success((okResp, Data(#"{"stdout":"FIRST","stderr":"","latex":"","svgs":[]}"#.utf8))))
        await fulfillment(of: [secondDone], timeout: 5)
        XCTAssertEqual(callbacks, ["SECOND"])
    }

    func testModalTestConnectionReturnsLatency() async throws {
        MockModalURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"stdout":"","stderr":"","latex":"2","svgs":[]}"#.utf8))
        }
        let done = expectation(description: "test connection")
        var latency: Int?
        executor.testConnection(
            endpoint: "https://example.modal.run",
            key: "wk-1",
            secret: "ws-1"
        ) { result in
            if case .success(let ms) = result { latency = ms }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertNotNil(latency)
        XCTAssertGreaterThanOrEqual(latency ?? 0, 1)
    }

    @MainActor
    func testEditStopAndSwitchDiscardStaleOfflineResults() throws {
        configureValidCredentials()
        let offline = StubOfflinePythonExecutor()
        let vc = SFPythonFloatingViewController(config: config, offlineExecutor: offline, modalExecutor: executor)
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 360, height: 420)
        vc.view.layoutIfNeeded()
        func descendants(_ root: UIView) -> [UIView] {
            [root] + root.subviews.flatMap { descendants($0) }
        }
        let run = try XCTUnwrap(vc.headerView.arrangedSubviews.first { $0.accessibilityLabel == "运行代码" } as? UIButton)
        let editor = try XCTUnwrap(descendants(vc.view).first { $0.accessibilityLabel == "Python 源码" } as? UITextView)
        let stale = SFPythonResult(stdout: "obsolete", stderr: "", latex: "", svgs: [])
        run.sendActions(for: .touchUpInside)
        XCTAssertEqual(run.accessibilityLabel, "停止离线运行")
        editor.text = "print(2)"
        vc.textViewDidChange(editor)
        XCTAssertEqual(run.accessibilityLabel, "运行代码")
        run.sendActions(for: .touchUpInside)
        let first = try XCTUnwrap(offline.pending.first)
        first(stale)
        XCTAssertEqual(run.accessibilityLabel, "停止离线运行")
        run.sendActions(for: .touchUpInside)
        XCTAssertTrue(vc.terminalAttributedTextForTesting.string.contains("已取消"))
        run.sendActions(for: .touchUpInside)
        vc.switchModeForTesting(.modalCloud)
        XCTAssertEqual(offline.pending.count, 3)
        for callback in offline.pending { callback(stale) }
        XCTAssertEqual(vc.terminalAttributedTextForTesting.string, "")
        XCTAssertEqual(run.accessibilityLabel, "运行代码")
        config.clearCredentials()
        XCTAssertEqual(vc.executionModeForTesting, .offline)
        XCTAssertEqual(editor.text, "print(2)")
    }

    @MainActor
    func testFloatingControllerSnippetsAndNoPlatterHover() {
        configureValidCredentials()
        let vc = SFPythonFloatingViewController(
            config: config,
            offlineExecutor: StubOfflinePythonExecutor(),
            modalExecutor: executor
        )
        vc.loadViewIfNeeded()
        XCTAssertEqual(vc.executionModeForTesting, .offline)
        XCTAssertEqual(vc.snippetTitlesForTesting.count, 6)

        vc.switchModeForTesting(.modalCloud)
        XCTAssertEqual(vc.executionModeForTesting, .modalCloud)
        XCTAssertEqual(vc.snippetTitlesForTesting.count, 9)
        XCTAssertTrue(vc.snippetTitlesForTesting.contains("SciPy 积分"))
        XCTAssertTrue(vc.snippetTitlesForTesting.contains("pandas 统计"))
        XCTAssertTrue(vc.snippetTitlesForTesting.contains("sklearn 拟合"))

        let engineBtn = vc.engineButtonForTesting
        XCTAssertTrue(engineBtn.isPointerInteractionEnabled)
        XCTAssertNotNil(engineBtn.pointerStyleProvider)
        if #available(iOS 17.0, *) {
            XCTAssertNil(engineBtn.hoverStyle)
        }

        // Single-layer glass: controller view hierarchy must NOT embed SFGlassMaterialView.
        func descendants(_ root: UIView) -> [UIView] {
            [root] + root.subviews.flatMap { descendants($0) }
        }
        XCTAssertEqual(vc.view.backgroundColor, .clear)
        XCTAssertFalse(descendants(vc.view).contains { $0 is SFGlassMaterialView })
        XCTAssertFalse(vc.emptyPreviewHiddenForTesting)

        for case let button as UIButton in descendants(vc.view) + descendants(vc.headerView) {
            XCTAssertTrue(button.isPointerInteractionEnabled, button.accessibilityLabel ?? "")
            XCTAssertNotNil(button.pointerStyleProvider, button.accessibilityLabel ?? "")
            if #available(iOS 17.0, *) {
                XCTAssertNil(button.hoverStyle, button.accessibilityLabel ?? "")
            }
        }
    }
}
