import Foundation
import SFNetwork

public enum AITutorError: Error, LocalizedError {
    case httpStatus(Int)
    case serverErrorEvent(String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code): return "AI service returned HTTP \(code)"
        case .serverErrorEvent(let msg): return "AI stream error: \(msg)"
        case .invalidResponse: return "Invalid HTTP response from AI service"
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
        guard let http = response as? HTTPURLResponse else {
            throw AITutorError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw AITutorError.httpStatus(http.statusCode)
        }

        var currentEvent: String?
        var dataLines: [String] = []

        func flushEvent() throws -> Bool {
            guard !dataLines.isEmpty else {
                currentEvent = nil
                return false
            }
            let payload = dataLines.joined(separator: "\n")
            dataLines.removeAll(keepingCapacity: true)
            let eventName = currentEvent
            currentEvent = nil

            if payload == "[DONE]" {
                return true
            }
            if eventName == "error" {
                throw AITutorError.serverErrorEvent(payload)
            }
            onDelta(payload)
            return false
        }

        for try await line in bytes.lines {
            try Task.checkCancellation()
            if line.isEmpty {
                if try flushEvent() { return }
                continue
            }
            if line.hasPrefix(":") {
                continue // SSE comment / heartbeat
            }
            if line.hasPrefix("event:") {
                currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                let raw = line.dropFirst(5)
                let piece = raw.first == " " ? String(raw.dropFirst()) : String(raw)
                dataLines.append(piece)
            }
        }
        _ = try flushEvent()
    }
}
