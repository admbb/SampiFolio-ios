import Foundation

/// Incremental framing shared by URLSession and the byte-by-byte regression tests.
struct AITutorResponseParser {
    struct Event: Equatable {
        let text: String?
        let finished: Bool
        let interrupted: Bool

        init(_ text: String? = nil, finished: Bool = false, interrupted: Bool = false) {
            self.text = text
            self.finished = finished
            self.interrupted = interrupted
        }
    }

    private static let maxEvent = 256 * 1024
    private let validateChat: Bool
    private let jsonBody: Bool
    private var line = Data()
    private var afterCR = false
    private var firstLine = true
    private var eventName = ""
    private var payload = ""
    private var hasData = false
    private var eventBytes = 0
    private var totalBytes = 0
    private var answerBytes = 0

    init(validateChat: Bool, mimeType: String?) throws {
        self.validateChat = validateChat
        let mime = mimeType?.lowercased()
        jsonBody = validateChat && (mime == "application/json" || mime?.hasSuffix("+json") == true)
        if validateChat, let mime, mime != "text/event-stream", !jsonBody {
            throw AITutorError.invalidResponse
        }
    }

    mutating func consume(_ byte: UInt8) throws -> Event? {
        totalBytes += 1
        guard totalBytes <= 8 * 1024 * 1024 else {
            throw AITutorError.serverErrorEvent("响应过大，已停止接收")
        }
        if jsonBody {
            guard line.count < 1024 * 1024 else { throw AITutorError.invalidResponse }
            line.append(byte)
            return nil
        }
        if byte == 10 && afterCR { afterCR = false; return nil }
        afterCR = byte == 13
        if byte == 10 || byte == 13 { return try consumeLine() }
        guard line.count < Self.maxEvent else { throw AITutorError.invalidResponse }
        line.append(byte)
        return nil
    }

    mutating func finish() throws -> Event? {
        if jsonBody {
            let data = line
            return try decodeChat(data, completeBody: true)
        }
        if !line.isEmpty, let event = try consumeLine() { return event }
        return try flush()
    }

    private mutating func consumeLine() throws -> Event? {
        defer { line.removeAll(keepingCapacity: true) }
        if firstLine {
            firstLine = false
            if line.starts(with: [0xef, 0xbb, 0xbf]) { line.removeFirst(3) }
        }
        if line.isEmpty { return try flush() }
        guard let value = String(data: line, encoding: .utf8) else { throw AITutorError.invalidResponse }
        if value.hasPrefix(":") { return nil }
        let colon = value.firstIndex(of: ":") ?? value.endIndex
        let field = value[..<colon]
        var raw = value[colon...].dropFirst()
        if raw.first == " " { raw = raw.dropFirst() }
        switch field {
        case "event":
            eventName = raw.trimmingCharacters(in: .whitespaces)
        case "data":
            eventBytes += line.count
            guard eventBytes <= Self.maxEvent else { throw AITutorError.invalidResponse }
            if hasData { payload.append("\n") }
            hasData = true
            payload.append(contentsOf: raw)
        default:
            if validateChat && (value.hasPrefix("{") || value.hasPrefix("<")) {
                throw AITutorError.invalidResponse
            }
        }
        return nil
    }

    private mutating func flush() throws -> Event? {
        defer {
            eventName = ""
            payload = ""
            hasData = false
            eventBytes = 0
        }
        if eventName == "error" {
            throw AITutorError.serverErrorEvent(validateChat || payload.isEmpty
                ? "AI 服务返回错误，请检查配置或稍后重试" : payload)
        }
        guard hasData else { return nil }
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "[DONE]" { return Event(finished: true) }
        if !validateChat { return Event(payload) }
        if trimmed.isEmpty || eventName == "ping" || eventName == "keepalive" { return nil }
        let data = Data(payload.utf8)
        return try decodeChat(data, completeBody: false)
    }

    private mutating func decodeChat(_ data: Data, completeBody: Bool) throws -> Event? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AITutorError.invalidResponse
        }
        if let error = json["error"], !(error is NSNull) {
            throw AITutorError.serverErrorEvent("服务拒绝生成，请检查权限、额度和模型名称")
        }
        guard let choices = json["choices"] as? [[String: Any]] else { throw AITutorError.invalidResponse }
        guard let choice = choices.first else {
            if completeBody { throw AITutorError.invalidResponse }
            return nil // usage-only chunk
        }
        let message = choice["message"] as? [String: Any]
        let delta = choice["delta"] as? [String: Any]
        let reason = choice["finish_reason"] as? String
        if let raw = choice["finish_reason"], !(raw is NSNull), reason == nil {
            throw AITutorError.invalidResponse
        }
        guard message != nil || delta != nil || reason != nil else { throw AITutorError.invalidResponse }
        let raw = (message ?? delta)?["content"]
        if let raw, !(raw is NSNull), !(raw is String) { throw AITutorError.invalidResponse }
        let text = raw as? String
        if let text {
            answerBytes += text.utf8.count
            guard answerBytes <= Self.maxEvent else {
                throw AITutorError.serverErrorEvent("回答过长，已保留部分内容")
            }
        }
        if completeBody && message == nil { throw AITutorError.invalidResponse }
        let terminal = reason?.isEmpty == false
        let finished = completeBody || terminal
        guard finished || text?.isEmpty == false else { return nil }
        return Event(text, finished: finished, interrupted: terminal && reason != "stop")
    }
}
