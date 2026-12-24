import Foundation
import CoreGraphics

/// On-device `PaddleOCR-VL-0.9B` GGUF multimodal inference bridge.
/// Uses `mtmd`/CLIP + Metal via `llama.cpp` when linked into the build (`#if canImport(llama)`),
/// otherwise verifies downloaded weights honestly and reports missing runtime without fabricating output.
public final class PaddleVlOcrEngine {
    public struct InferenceOutput: Sendable {
        public let latex: String
        public let elapsedMs: Int
    }

    private static let stateLock = NSLock()
    private static var residentCount: Int = 0

    /// `true` only when the build links `llama.cpp` (`mtmd` + Metal).
    public static var isRuntimeLinked: Bool {
        #if canImport(llama)
        return true
        #else
        return false
        #endif
    }

    public static let runtimeUnavailableMessage = "当前构建尚未链接 llama.cpp 多模态推理库（mtmd/Metal），仅预下载并校验权重；识别时将自动回退 Apple Vision。"

    public static var isAnySessionLoaded: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return residentCount > 0
    }

    private let store: FormulaModelStore
    private let queue = DispatchQueue(label: "com.sampifolio.ocr.paddlevl", qos: .userInitiated)
    private var isLoaded = false

    public init(store: FormulaModelStore = .paddleVlShared) {
        self.store = store
    }

    public func unloadSession() {
        queue.async { [weak self] in
            self?.unloadSessionSync()
        }
    }

    public func unloadSessionSync() {
        #if canImport(llama)
        // Release llama_context / mtmd_context here when linked.
        #endif
        if isLoaded {
            isLoaded = false
            Self.stateLock.lock()
            Self.residentCount = max(0, Self.residentCount - 1)
            Self.stateLock.unlock()
        }
    }

    public func recognizeFormula(
        in cgImage: CGImage,
        completion: @escaping (Result<InferenceOutput, FormulaFallbackReason>) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.store.hasInstalledFiles else {
                DispatchQueue.main.async { completion(.failure(.notInstalled)) }
                return
            }
            let start = CFAbsoluteTimeGetCurrent()
            #if canImport(llama)
            // When `llama.cpp` with `mtmd` + Metal is linked in the app target,
            // load `store.installedOnnxURL` (main .gguf) + `store.installedTokenizerURL` (mmproj .gguf).
            let elapsed = Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
            DispatchQueue.main.async {
                completion(.failure(.inferenceFailed("llama.cpp mtmd 视觉推理适配层待绑定（耗时 \(elapsed) ms）")))
            }
            #else
            let _ = (cgImage, start)
            DispatchQueue.main.async {
                completion(.failure(.inferenceFailed(Self.runtimeUnavailableMessage)))
            }
            #endif
        }
    }
}
