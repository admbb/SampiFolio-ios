import Foundation

public enum AITutorError: Error, LocalizedError {
    case httpStatus(Int)
    case serverErrorEvent(String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code): return "AI 服务请求失败（HTTP \(code)）"
        case .serverErrorEvent(let msg): return msg
        case .invalidResponse: return "AI 服务返回格式异常，请检查接口和模型配置"
        }
    }
}

/// Chat uploads may contain private screenshots. Require a direct endpoint, including for 307/308.
private final class AITutorRequestDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public final class AITutorSSEClient: Sendable {
    private let session: URLSession
    private let timeoutInterval: TimeInterval

    public init(session: URLSession = .shared, timeoutInterval: TimeInterval = 90) {
        self.session = session
        self.timeoutInterval = timeoutInterval.isFinite && timeoutInterval > 0 ? min(300, timeoutInterval) : 90
    }

    public func streamPrompt(
        endpoint: URL,
        apiKey: String,
        bodyJSON: Data,
        onDelta: @escaping (String) -> Void
    ) async throws {
        try await streamPrompt(endpoint: endpoint, apiKey: apiKey, bodyJSON: bodyJSON,
                               validateChat: false) { onDelta($0) }
    }

    func makeRequest(endpoint: URL, apiKey: String, bodyJSON: Data) throws -> URLRequest {
        guard SFAIServiceProfile.validatedURL(endpoint.absoluteString) != nil else {
            throw URLError(.secureConnectionFailed)
        }
        guard let key = SFAIModelCatalogStore.normalizedKey(apiKey) else {
            throw AITutorError.serverErrorEvent("密钥格式无效，请检查服务设置")
        }
        var req = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutInterval)
        req.httpMethod = "POST"
        req.httpShouldHandleCookies = false
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        req.httpBody = bodyJSON
        return req
    }

    func streamPrompt(
        endpoint: URL,
        apiKey: String,
        bodyJSON: Data,
        validateChat: Bool,
        onDelta: @escaping (String) async -> Void
    ) async throws {
        try Task.checkCancellation()
        var request = try makeRequest(endpoint: endpoint, apiKey: apiKey, bodyJSON: bodyJSON)
        if !validateChat { request.setValue("text/event-stream", forHTTPHeaderField: "Accept") }
        let (bytes, response) = try await session.bytes(for: request, delegate: AITutorRequestDelegate())
        let task = bytes.task
        defer { task.cancel() }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw AITutorError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw AITutorError.httpStatus(http.statusCode) }

        try await withTaskCancellationHandler {
            let start = ProcessInfo.processInfo.systemUptime
            var lastContent = start
            var parser = try AITutorResponseParser(validateChat: validateChat, mimeType: http.mimeType)

            func deliver(_ event: AITutorResponseParser.Event) async throws -> Bool {
                try Task.checkCancellation()
                if let text = event.text, !text.isEmpty || !validateChat {
                    lastContent = ProcessInfo.processInfo.systemUptime
                    await onDelta(text)
                    try Task.checkCancellation()
                }
                if event.interrupted { throw AITutorError.serverErrorEvent("生成提前结束，回答可能不完整") }
                return event.finished
            }

            for try await byte in bytes {
                try Task.checkCancellation()
                let now = ProcessInfo.processInfo.systemUptime
                guard now - start < 300, now - lastContent < timeoutInterval else { throw URLError(.timedOut) }
                if let event = try parser.consume(byte), try await deliver(event) { return }
            }
            try Task.checkCancellation()
            if let event = try parser.finish(), try await deliver(event) { return }
            if validateChat { throw AITutorError.serverErrorEvent("连接提前结束，回答可能不完整，请重试") }
        } onCancel: {
            task.cancel()
        }
    }
}
