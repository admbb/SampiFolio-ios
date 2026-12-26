import Foundation
import SFPythonBridge

public struct SFPythonResult: Decodable {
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
}

public protocol SFPythonExecutor: AnyObject {
    func execute(_ code: String, completion: @escaping (SFPythonResult) -> Void)
    func reset()
}

public final class SFOfflinePythonExecutor: SFPythonExecutor {
    private let session = UUID().uuidString

    public init() {
        // Warm the interpreter without running a notebook or a card.
        reset()
    }

    public func execute(_ code: String, completion: @escaping (SFPythonResult) -> Void) {
        SFRunPython(code, session, false) { payload in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = (try? JSONDecoder().decode(SFPythonResult.self, from: Data(payload.utf8)))
                    ?? SFPythonResult(stdout: "", stderr: "无法读取 Python 输出", latex: "", svgs: [])
                DispatchQueue.main.async { completion(result) }
            }
        }
    }

    public func reset() {
        SFRunPython("", session, true) { _ in }
    }

    deinit { reset() }
}
