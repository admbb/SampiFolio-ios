import Foundation

public enum SFModalPythonError: LocalizedError, Equatable {
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

/// HTTPS client executing Python source against a private Modal FastAPI endpoint protected by Proxy Auth.
/// Returns the exact same `SFPythonResult` schema (`stdout` / `stderr` / `latex` / `svgs`) as offline `sf_runner.py`.
public final class SFModalPythonExecutor: SFPythonExecutor {
    public static let requestTimeoutSeconds: TimeInterval = 25
    public static let maxSourceBytes = 16 * 1024
    public static let maxResponseBytes = 4 * 1024 * 1024

    public let config: SFModalPythonConfig
    private let urlSession: URLSession
    private let lock = NSLock()
    private var sessionID = UUID().uuidString
    private var requestToken: UInt64 = 0
    private var currentTask: Task<Void, Never>?

    public init(config: SFModalPythonConfig = .shared, urlSession: URLSession? = nil) {
        self.config = config
        if let urlSession {
            self.urlSession = urlSession
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = Self.requestTimeoutSeconds
            configuration.timeoutIntervalForResource = Self.requestTimeoutSeconds
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.urlSession = URLSession(configuration: configuration)
        }
    }

    deinit { currentTask?.cancel() }

    public func execute(_ code: String, completion: @escaping (SFPythonResult) -> Void) {
        let destination = config.validEndpointURL
        // Register before validation. Reset and replacement must also invalidate
        // results that fail locally or are waiting for the main queue.
        lock.lock()
        requestToken &+= 1
        let token = requestToken
        let session = sessionID
        let previous = currentTask
        currentTask = Task { [weak self, config, urlSession] in
            let result = await Self.run(code, session: session, destination: destination,
                                        config: config, transport: urlSession)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                guard token == self.requestToken, let task = self.currentTask else {
                    self.lock.unlock()
                    return
                }
                self.currentTask = nil
                self.lock.unlock()
                completion(task.isCancelled ? Self.errorResult("已取消云端运行") : result)
            }
        }
        lock.unlock()
        previous?.cancel()
    }

    public func cancelCurrentRequest() {
        lock.lock()
        let task = currentTask
        lock.unlock()
        task?.cancel()
    }

    public func reset() {
        lock.lock()
        requestToken &+= 1
        sessionID = UUID().uuidString
        let task = currentTask
        currentTask = nil
        lock.unlock()
        task?.cancel()
    }

    private static func run(_ code: String, session: String, destination: URL?,
                            config: SFModalPythonConfig, transport: URLSession) async -> SFPythonResult {
        guard code.utf8.count <= maxSourceBytes else {
            return errorResult("源码超过 16 KB 上限，请精简后重试")
        }
        guard let settings = config.requestConfiguration(), settings.endpoint == destination else {
            return errorResult("请先配置 Modal 地址与 Proxy Token")
        }
        guard let request = buildRequest(endpoint: settings.endpoint, key: settings.key,
                                         secret: settings.secret, source: code, session: session) else {
            return errorResult("无法构建云端请求，请检查源码内容")
        }
        return await send(request, using: transport)
    }

    @discardableResult
    public func testConnection(
        endpoint: String,
        key: String,
        secret: String,
        completion: @escaping (Result<Int, Error>) -> Void
    ) -> Task<Void, Never> {
        Task { [urlSession] in
            let start = ProcessInfo.processInfo.systemUptime
            let keyValue = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let secretValue = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            let result: Result<Int, Error>
            if let url = SFModalPythonConfig.validatedEndpointURL(endpoint),
               SFModalPythonConfig.validToken(keyValue), SFModalPythonConfig.validToken(secretValue),
               let request = Self.buildRequest(endpoint: url, key: keyValue, secret: secretValue,
                                               source: "1+1", session: "connection-test-\(UUID().uuidString)") {
                let output = await Self.send(request, using: urlSession)
                let ms = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
                result = output.stderr.isEmpty ? .success(max(1, ms)) : .failure(SFModalPythonError.message(output.stderr))
            } else {
                result = .failure(SFModalPythonError.message("请检查 HTTPS 地址与 Proxy Token"))
            }
            await MainActor.run {
                if !Task.isCancelled { completion(result) }
            }
        }
    }

    private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func send(_ request: URLRequest, using transport: URLSession) async -> SFPythonResult {
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await transport.bytes(for: request, delegate: RejectRedirects())
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return mapResponse(data: nil, response: response, error: nil)
            }
            let tooLarge = errorResult("Modal 返回结果过大，请减少采样点或输出")
            guard response.expectedContentLength <= Int64(maxResponseBytes) else { return tooLarge }
            var data = Data()
            for try await byte in bytes {
                guard data.count < maxResponseBytes else { return tooLarge }
                if data.count % 4096 == 0 { try Task.checkCancellation() }
                data.append(byte)
            }
            return mapResponse(data: data, response: response, error: nil)
        } catch {
            return mapResponse(data: nil, response: nil, error: error)
        }
    }

    private static func buildRequest(
        endpoint: URL,
        key: String,
        secret: String,
        source: String,
        session: String
    ) -> URLRequest? {
        let payload: [String: String] = [
            "source": source,
            "session": session
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = Self.requestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "Modal-Key")
        request.setValue(secret, forHTTPHeaderField: "Modal-Secret")
        request.httpBody = body
        return request
    }

    private static func mapResponse(data: Data?, response: URLResponse?, error: Error?) -> SFPythonResult {
        if error is CancellationError { return errorResult("已取消云端运行") }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return Self.errorResult("已取消云端运行")
            case .timedOut:
                return Self.errorResult("云端执行超时（>25 秒），请简化计算或重试")
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
                 .cannotFindHost, .dnsLookupFailed, .dataNotAllowed:
                return Self.errorResult("网络不可用，可切回离线 CPython 模式")
            default:
                return Self.errorResult("云端请求失败：\(urlError.localizedDescription)")
            }
        }
        if let error {
            return Self.errorResult("云端请求失败：\(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            return Self.errorResult("未收到有效的云端响应")
        }
        switch http.statusCode {
        case 200...299:
            guard let data, !data.isEmpty else {
                return Self.errorResult("无法解析 Modal 云端返回数据")
            }
            guard data.count <= Self.maxResponseBytes else {
                return Self.errorResult("Modal 返回结果过大，请减少采样点或输出")
            }
            guard let decoded = try? JSONDecoder().decode(SFPythonResult.self, from: data) else {
                return Self.errorResult("无法解析 Modal 云端返回数据")
            }
            guard decoded.latex.utf8.count <= 65536,
                  decoded.svgs.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 2_000_000 }) else {
                return errorResult("图形或公式过大，请简化输出")
            }
            return decoded.limitingTerminalOutput()
        case 300...399:
            return errorResult("已拒绝云端重定向，请填写最终 HTTPS 地址")
        case 401, 403:
            return Self.errorResult("Modal 鉴权失败（\(http.statusCode)），请检查 Modal-Key 与 Modal-Secret")
        case 404:
            return Self.errorResult("未找到 Modal 接口（404），请核对部署 URL")
        case 429:
            return Self.errorResult("Modal 请求过于频繁（429），请稍后重试")
        default:
            return Self.errorResult("Modal 云端服务异常（\(http.statusCode)），请稍后重试或切回离线模式")
        }
    }

    private static func errorResult(_ message: String) -> SFPythonResult {
        SFPythonResult(stdout: "", stderr: message, latex: "", svgs: [])
    }
}
