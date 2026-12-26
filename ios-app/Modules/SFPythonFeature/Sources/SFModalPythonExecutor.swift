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
    private var currentTask: URLSessionDataTask?

    public init(config: SFModalPythonConfig = .shared, urlSession: URLSession? = nil) {
        self.config = config
        if let urlSession {
            self.urlSession = urlSession
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = Self.requestTimeoutSeconds
            configuration.timeoutIntervalForResource = 30
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.urlSession = URLSession(configuration: configuration)
        }
    }

    deinit {
        cancelInternal(bumpToken: true)
    }

    public func execute(_ code: String, completion: @escaping (SFPythonResult) -> Void) {
        guard let endpoint = config.validEndpointURL else {
            deliver(Self.errorResult("请先配置 Modal 地址与 Proxy Token"), to: completion)
            return
        }
        let modalKey = config.modalKey
        let modalSecret = config.modalSecret
        guard !modalKey.isEmpty, !modalSecret.isEmpty else {
            deliver(Self.errorResult("请先配置 Modal 地址与 Proxy Token"), to: completion)
            return
        }
        guard code.utf8.count <= Self.maxSourceBytes else {
            deliver(Self.errorResult("源码超过 16 KB 上限，请精简后重试"), to: completion)
            return
        }

        let (token, activeSession, previousTask) = beginRequest()
        previousTask?.cancel()

        guard let request = buildRequest(
            endpoint: endpoint,
            key: modalKey,
            secret: modalSecret,
            source: code,
            session: activeSession
        ) else {
            deliverIfCurrent(token: token, result: Self.errorResult("无法构建云端请求，请检查源码内容"), to: completion)
            return
        }

        let task = urlSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            self.clearCurrentTaskIfMatching(token: token)
            let result = self.mapResponse(data: data, response: response, error: error)
            self.deliverIfCurrent(token: token, result: result, to: completion)
        }
        storeCurrentTask(task, token: token)
        task.resume()
    }

    /// Cancels the active cloud request while preserving its `requestToken` so the caller receives a single `"已取消云端运行"` result.
    public func cancelCurrentRequest() {
        cancelInternal(bumpToken: false)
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

    /// Probes the given endpoint and proxy credentials using `"1+1"` and returns round-trip latency in milliseconds.
    public func testConnection(
        endpoint: String,
        key: String,
        secret: String,
        completion: @escaping (Result<Int, Error>) -> Void
    ) {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = SFModalPythonConfig.validatedEndpointURL(endpoint) else {
            DispatchQueue.main.async {
                completion(.failure(SFModalPythonError.message("请输入有效的 HTTPS 地址（例如 https://...modal.run）")))
            }
            return
        }
        guard !trimmedKey.isEmpty, !trimmedSecret.isEmpty else {
            DispatchQueue.main.async {
                completion(.failure(SFModalPythonError.message("请先配置 Modal 地址与 Proxy Token")))
            }
            return
        }
        guard let request = buildRequest(
            endpoint: url,
            key: trimmedKey,
            secret: trimmedSecret,
            source: "1+1",
            session: "connection-test-\(UUID().uuidString)"
        ) else {
            DispatchQueue.main.async {
                completion(.failure(SFModalPythonError.message("无法构建测试请求")))
            }
            return
        }

        let start = ProcessInfo.processInfo.systemUptime
        let task = urlSession.dataTask(with: request) { [weak self] data, response, error in
            let elapsedMs = max(1, Int(((ProcessInfo.processInfo.systemUptime - start) * 1000.0).rounded()))
            guard let self else { return }
            let mapped = self.mapResponse(data: data, response: response, error: error)
            DispatchQueue.main.async {
                if !mapped.stderr.isEmpty {
                    completion(.failure(SFModalPythonError.message(mapped.stderr)))
                } else {
                    completion(.success(elapsedMs))
                }
            }
        }
        task.resume()
    }

    // MARK: - Private helpers

    private func buildRequest(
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

    private func mapResponse(data: Data?, response: URLResponse?, error: Error?) -> SFPythonResult {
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
            return decoded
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

    private func beginRequest() -> (UInt64, String, URLSessionDataTask?) {
        lock.lock()
        requestToken &+= 1
        let token = requestToken
        let activeSession = sessionID
        let previous = currentTask
        currentTask = nil
        lock.unlock()
        return (token, activeSession, previous)
    }

    private func storeCurrentTask(_ task: URLSessionDataTask, token: UInt64) {
        lock.lock()
        let matches = (token == requestToken)
        if matches {
            currentTask = task
        }
        lock.unlock()
        if !matches {
            task.cancel()
        }
    }

    private func clearCurrentTaskIfMatching(token: UInt64) {
        lock.lock()
        if token == requestToken {
            currentTask = nil
        }
        lock.unlock()
    }

    private func cancelInternal(bumpToken: Bool) {
        lock.lock()
        if bumpToken {
            requestToken &+= 1
        }
        let task = currentTask
        currentTask = nil
        lock.unlock()
        task?.cancel()
    }

    private func deliver(_ result: SFPythonResult, to completion: @escaping (SFPythonResult) -> Void) {
        DispatchQueue.main.async {
            completion(result)
        }
    }

    private func deliverIfCurrent(token: UInt64, result: SFPythonResult, to completion: @escaping (SFPythonResult) -> Void) {
        lock.lock()
        let isCurrent = (token == requestToken)
        lock.unlock()
        guard isCurrent else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillCurrent = (token == self.requestToken)
            self.lock.unlock()
            guard stillCurrent else { return }
            completion(result)
        }
    }
}
