import Foundation
import SFNetwork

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

/// Spec-compliant SSE streaming client with HTTP validation, multi-line event assembly,
/// timeout, and cancellation checks (M2 fix).
public final class AITutorSSEClient {
    private let session: URLSession
    private let timeoutInterval: TimeInterval

    public init(session: URLSession = .shared, timeoutInterval: TimeInterval = 90) {
        self.session = session
        self.timeoutInterval = timeoutInterval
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

    func streamPrompt(
        endpoint: URL,
        apiKey: String,
        bodyJSON: Data,
        validateChat: Bool,
        onDelta: @escaping (String) async -> Void
    ) async throws {
        guard let scheme = endpoint.scheme?.lowercased(),
              let host = endpoint.host?.lowercased(),
              scheme == "https" || (scheme == "http" && CollabSecurityPolicy.isTrustedLocalHost(host)) else {
            throw URLError(.secureConnectionFailed)
        }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = timeoutInterval
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = bodyJSON

        let (bytes, response) = try await session.bytes(for: req)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else {
            throw AITutorError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw AITutorError.httpStatus(http.statusCode)
        }

        if validateChat, let mime = http.mimeType?.lowercased(), mime != "text/event-stream" {
            throw AITutorError.invalidResponse
        }

        let start = ProcessInfo.processInfo.systemUptime
        var lastContent = start
        var eventName: String?
        var lines: [String] = []
        var eventBytes = 0
        var totalBytes = 0
        var answerBytes = 0
        var line = Data()
        let maxEvent = 256 * 1024

        func flush() async throws -> Bool {
            defer {
                lines.removeAll(keepingCapacity: true)
                eventName = nil
                eventBytes = 0
            }
            guard !lines.isEmpty else { return false }
            let payload = lines.joined(separator: "\n")
            if eventName == "error" {
                throw AITutorError.serverErrorEvent(validateChat ? "AI 服务返回错误，请检查配置或稍后重试" : payload)
            }
            if payload.trimmingCharacters(in: .whitespaces) == "[DONE]" { return true }
            guard validateChat else {
                lastContent = ProcessInfo.processInfo.systemUptime
                await onDelta(payload)
                return false
            }
            guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
                throw AITutorError.invalidResponse
            }
            if let error = json["error"], !(error is NSNull) {
                throw AITutorError.serverErrorEvent("服务拒绝生成，请检查权限、额度和模型名称")
            }
            guard let choices = json["choices"] as? [[String: Any]] else { throw AITutorError.invalidResponse }
            guard let choice = choices.first else { return false }
            if let delta = choice["delta"] as? [String: Any], let content = delta["content"] as? String, !content.isEmpty {
                answerBytes += content.utf8.count
                guard answerBytes <= 256 * 1024 else { throw AITutorError.serverErrorEvent("回答过长，已保留部分内容") }
                lastContent = ProcessInfo.processInfo.systemUptime
                await onDelta(content)
            }
            if let reason = choice["finish_reason"] as? String, !reason.isEmpty {
                guard reason == "stop" else { throw AITutorError.serverErrorEvent("生成提前结束，回答可能不完整") }
                return true
            }
            return false
        }

        func consumeLine() async throws -> Bool {
            defer { line.removeAll(keepingCapacity: true) }
            if line.isEmpty { return try await flush() }
            guard let value = String(data: line, encoding: .utf8) else { throw AITutorError.invalidResponse }
            if value.hasPrefix("event:") {
                eventName = value.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if value.hasPrefix("data:") {
                eventBytes += line.count
                guard eventBytes <= maxEvent else { throw AITutorError.invalidResponse }
                let raw = value.dropFirst(5)
                lines.append(String(raw.first == " " ? raw.dropFirst() : raw))
            } else if validateChat && (value.hasPrefix("{") || value.hasPrefix("<")) {
                throw AITutorError.invalidResponse
            }
            return false
        }

        var afterCR = false
        for try await byte in bytes {
            totalBytes += 1
            try Task.checkCancellation()
            let now = ProcessInfo.processInfo.systemUptime
            guard now - start < 300, now - lastContent < timeoutInterval else { throw URLError(.timedOut) }
            guard totalBytes <= 8 * 1024 * 1024 else { throw AITutorError.serverErrorEvent("响应过大，已停止接收") }
            if byte == 10 && afterCR { afterCR = false; continue }
            afterCR = byte == 13
            if byte == 10 || byte == 13 {
                if try await consumeLine() { return }
            } else {
                guard line.count < maxEvent else { throw AITutorError.invalidResponse }
                line.append(byte)
            }
        }
        if !line.isEmpty, try await consumeLine() { return }
        if try await flush() { return }
        if validateChat { throw AITutorError.serverErrorEvent("连接提前结束，回答可能不完整，请重试") }
    }
}
