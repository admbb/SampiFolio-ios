import Foundation

/// Streaming SSE client contract for Gemini / OpenAI / Orca LAN math tutor.
public final class AITutorSSEClient {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func streamPrompt(
        endpoint: URL,
        apiKey: String,
        bodyJSON: Data,
        onDelta: @escaping (String) -> Void
    ) async throws {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = bodyJSON

        let (bytes, _) = try await session.bytes(for: req)
        for try await line in bytes.lines where line.hasPrefix("data:") {
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            onDelta(payload)
        }
    }
}
