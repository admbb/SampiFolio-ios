import Foundation
import SFPythonBridge

public struct SFPythonResult: Decodable, Sendable {
    public let stdout: String
    public let stderr: String
    public let latex: String
    public let svgs: [String]

    public init(stdout: String, stderr: String, latex: String, svgs: [String]) {
        self.stdout = stdout
        self.stderr = stderr
        self.latex = latex
        self.svgs = svgs
    }

    func limitingTerminalOutput() -> Self {
        func limit(_ text: String) -> String {
            let budget = 32 * 1024
            guard text.utf8.count > budget else { return text }
            let suffix = "\n…（输出已截断）"
            let bytes = text.utf8
            var end = bytes.index(bytes.startIndex, offsetBy: budget - suffix.utf8.count)
            // Back up to a scalar boundary, including when the cutoff falls inside an emoji.
            while bytes[end] & 0xC0 == 0x80 { bytes.formIndex(before: &end) }
            return String(decoding: bytes[..<end], as: UTF8.self) + suffix
        }
        return Self(stdout: limit(stdout), stderr: limit(stderr), latex: latex, svgs: svgs)
    }
}

public protocol SFPythonExecutor: AnyObject {
    func execute(_ code: String, completion: @escaping (SFPythonResult) -> Void)
    func reset()
}

public final class SFOfflinePythonExecutor: SFPythonExecutor {
    private let session = UUID().uuidString
    private let lock = NSLock()
    private var generation = SFPythonCancellation()
    private let decodeQueue = DispatchQueue(label: "com.sampifolio.python.decode", qos: .userInitiated)

    public init() {
        // Warm the interpreter without running a notebook or a card.
        reset()
    }

    public func execute(_ code: String, completion: @escaping (SFPythonResult) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        let token = generation
        SFRunPythonCancellable(code, session, false, token) { [decodeQueue] payload in
            decodeQueue.async {
                guard !token.isCancelled else { return }
                let result = (try? JSONDecoder().decode(SFPythonResult.self, from: Data(payload.utf8)))
                    ?? SFPythonResult(stdout: "", stderr: "无法读取 Python 输出", latex: "", svgs: [])
                let limited = result.limitingTerminalOutput()
                DispatchQueue.main.async {
                    guard !token.isCancelled else { return }
                    completion(limited)
                }
            }
        }
    }

    public func cancelCurrentRequest() {
        invalidate(resetSession: false)
    }

    public func reset() {
        invalidate(resetSession: true)
    }

    private func invalidate(resetSession: Bool) {
        // Cancel both queued and executing work, then order cleanup before the next submission.
        lock.lock()
        defer { lock.unlock() }
        generation.isCancelled = true
        generation = SFPythonCancellation()
        if resetSession { SFRunPython("", session, true) { _ in } }
    }

    deinit { reset() }
}
