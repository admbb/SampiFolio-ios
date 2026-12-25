import UIKit
import Foundation
import OnnxRuntimeBindings

public enum FormulaRecognitionOutcome: Sendable {
    case ppFormulaNet(latex: String, elapsedMs: Int)
    case pix2textMFR(latex: String, elapsedMs: Int)
    case paddleOCRVL(latex: String, elapsedMs: Int)
    case visionFallback(text: String, reason: FormulaFallbackReason)
    case visionText(text: String)
}

/// On-device ONNX Runtime inference engine for `PP-FormulaNet_plus-M`.
///
/// Key guarantees:
/// - Lazy session creation on a dedicated serial queue (never blocks main/render thread).
/// - Validates installed metadata & tokenizer integrity before loading.
/// - Releases `ORTSession` and tokenizer immediately on memory warning or model deletion/replacement.
public final class PPFormulaNetEngine {
    /// Automatically frees the ~600 MB ONNX Runtime session after this idle window.
    public let idleTimeoutSeconds: TimeInterval

    private let queue = DispatchQueue(label: "com.sampifolio.ocr.ppformulanet", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<Void>()
    private let store: FormulaModelStore
    private static let residentLock = NSLock()
    private static var residentCount = 0

    /// Lock-guarded snapshot suitable for zero-blocking reads from the Performance HUD.
    public static var isAnySessionLoaded: Bool {
        residentLock.lock()
        defer { residentLock.unlock() }
        return residentCount > 0
    }

    // Guarded exclusively by `queue`.
    private var env: ORTEnv?
    private var session: ORTSession?
    private var tokenizer: UniMERNetTokenizer?
    private var inputName: String = FormulaModelSpec.inputTensorName
    private var outputName: String = FormulaModelSpec.outputTensorName
    private var loadedModelStamp: String?
    private var idleUnloadWork: DispatchWorkItem?
    private var isResidentTracked = false
    private var memoryObserver: NSObjectProtocol?

    public init(store: FormulaModelStore = .shared, idleTimeoutSeconds: TimeInterval = 105) {
        self.store = store
        self.idleTimeoutSeconds = max(30, idleTimeoutSeconds)
        queue.setSpecific(key: queueKey, value: ())
        self.memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.unloadSession()
        }
    }

    deinit {
        if let observer = memoryObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        idleUnloadWork?.cancel()
        idleUnloadWork = nil
        session = nil
        tokenizer = nil
        loadedModelStamp = nil
        env = nil
        if isResidentTracked {
            isResidentTracked = false
            Self.residentLock.lock()
            Self.residentCount = max(0, Self.residentCount - 1)
            Self.residentLock.unlock()
        }
    }

    /// Runtime version string exposed by ONNX Runtime (e.g. `"1.24.2"`).
    public static var runtimeVersion: String {
        ORTVersion() ?? "unknown"
    }

    /// Asynchronously enqueues session teardown on the inference queue.
    public func unloadSession() {
        queue.async { [weak self] in
            self?.clearLoadedStateLocked()
        }
    }

    /// Synchronously waits for any in-flight inference to finish and releases `ORTSession`
    /// before files on disk are deleted or atomically replaced.
    public func unloadSessionSync() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            clearLoadedStateLocked()
        } else {
            queue.sync {
                self.clearLoadedStateLocked()
            }
        }
    }

    /// Returns whether an active `ORTSession` is currently resident in memory.
    public func isSessionLoaded(completion: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            let loaded = (self?.session != nil)
            DispatchQueue.main.async { completion(loaded) }
        }
    }

    /// Recognizes a formula image into LaTeX using `PP-FormulaNet_plus-M`.
    /// Calls `completion` on the main queue.
    public func recognizeFormula(
        in cgImage: CGImage,
        completion: @escaping (Result<(latex: String, elapsedMs: Int), FormulaFallbackReason>) -> Void
    ) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let start = CFAbsoluteTimeGetCurrent()

            guard let meta = self.store.readMetadata(),
                  let onnxURL = self.store.installedONNXURL,
                  let tokURL = self.store.installedTokenizerURL else {
                self.clearLoadedStateLocked()
                DispatchQueue.main.async { completion(.failure(.notInstalled)) }
                return
            }

            // Preprocess image into [1, 1, 384, 384] Float32 NCHW tensor.
            guard let tensorFloats = UniMERNetPreprocessor.makeInputTensor(from: cgImage) else {
                DispatchQueue.main.async { completion(.failure(.blankInput)) }
                return
            }

            do {
                self.cancelIdleUnloadLocked()
                try self.ensureSessionLoadedLocked(meta: meta, onnxURL: onnxURL, tokenizerURL: tokURL)
                guard let session = self.session, let tokenizer = self.tokenizer else {
                    throw FormulaModelError.installFailed("推理会话未就绪")
                }

                let byteCount = tensorFloats.count * MemoryLayout<Float>.stride
                let inputData = tensorFloats.withUnsafeBytes { raw -> NSMutableData in
                    let data = NSMutableData(capacity: byteCount) ?? NSMutableData()
                    if let base = raw.baseAddress {
                        data.append(base, length: byteCount)
                    }
                    return data
                }
                let inputValue = try ORTValue(
                    tensorData: inputData,
                    elementType: .float,
                    shape: FormulaModelSpec.inputShape
                )

                let outputs = try session.run(
                    withInputs: [self.inputName: inputValue],
                    outputNames: [self.outputName],
                    runOptions: nil
                )
                guard let outTensor = outputs[self.outputName] ?? outputs.values.first else {
                    throw FormulaModelError.downloadFailed("未获取到输出张量 \(self.outputName)")
                }

                let outInfo = try outTensor.tensorTypeAndShapeInfo()
                guard outInfo.elementType == .int64 else {
                    throw FormulaModelError.downloadFailed("输出张量类型不匹配（期望 INT64）")
                }

                let outData = try outTensor.tensorData()
                let totalElems = outData.length / MemoryLayout<Int64>.stride
                guard totalElems > 0 else {
                    throw FormulaModelError.downloadFailed("输出 token 序列为空")
                }

                // Handle either [1, length] or [length] output layouts cleanly.
                let shapeInts = outInfo.shape.map { $0.intValue }
                let seqLen: Int
                if shapeInts.count == 2 && shapeInts[0] >= 1 && shapeInts[1] > 0 {
                    seqLen = min(totalElems, shapeInts[1])
                } else {
                    seqLen = min(totalElems, FormulaModelSpec.maxNewTokens + 4)
                }

                var tokenIDs = [Int64](repeating: 0, count: seqLen)
                outData.getBytes(&tokenIDs, length: seqLen * MemoryLayout<Int64>.stride)

                let latex = tokenizer.decode(tokenIDs: tokenIDs)
                let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
                self.scheduleIdleUnloadLocked()
                DispatchQueue.main.async {
                    completion(.success((latex: latex, elapsedMs: elapsedMs)))
                }
            } catch let err as FormulaModelError {
                self.clearLoadedStateLocked()
                let reason: FormulaFallbackReason
                switch err {
                case .checksumMismatch, .invalidTokenizer, .missingFilesInFolder:
                    reason = .corrupted(err.localizedDescription)
                default:
                    reason = .inferenceFailed(err.localizedDescription)
                }
                DispatchQueue.main.async { completion(.failure(reason)) }
            } catch {
                self.clearLoadedStateLocked()
                DispatchQueue.main.async {
                    completion(.failure(.inferenceFailed(error.localizedDescription)))
                }
            }
        }
    }

    private func ensureSessionLoadedLocked(meta: FormulaModelMetadata, onnxURL: URL, tokenizerURL: URL) throws {
        let stamp = "\(meta.onnxSHA256)|\(meta.tokenizerSHA256)|\(onnxURL.path)"
        if session != nil && tokenizer != nil && loadedModelStamp == stamp {
            return
        }
        clearLoadedStateLocked()

        // Sanity size check against metadata to catch truncated files immediately.
        let attrs = try FileManager.default.attributesOfItem(atPath: onnxURL.path)
        let actualSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard actualSize == meta.onnxSizeBytes, actualSize > 1024 * 1024 else {
            throw FormulaModelError.missingFilesInFolder("模型文件大小与元数据不符")
        }

        let loadedTokenizer = try UniMERNetTokenizer.load(from: tokenizerURL)
        let ortEnv: ORTEnv
        if let existingEnv = env {
            ortEnv = existingEnv
        } else {
            ortEnv = try ORTEnv(loggingLevel: .warning)
        }
        let options = try ORTSessionOptions()
        let threads = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        try options.setIntraOpNumThreads(Int32(threads))
        try options.setGraphOptimizationLevel(.all)
        try options.setLogSeverityLevel(.warning)

        let ortSession = try ORTSession(env: ortEnv, modelPath: onnxURL.path, sessionOptions: options)

        let inNames = try ortSession.inputNames()
        let outNames = try ortSession.outputNames()
        guard let resolvedInput = inNames.contains(FormulaModelSpec.inputTensorName)
            ? FormulaModelSpec.inputTensorName
            : inNames.first else {
            throw FormulaModelError.installFailed("模型缺少有效输入节点")
        }
        guard let resolvedOutput = outNames.contains(FormulaModelSpec.outputTensorName)
            ? FormulaModelSpec.outputTensorName
            : outNames.first else {
            throw FormulaModelError.installFailed("模型缺少有效输出节点")
        }

        self.env = ortEnv
        self.session = ortSession
        self.tokenizer = loadedTokenizer
        self.inputName = resolvedInput
        self.outputName = resolvedOutput
        self.loadedModelStamp = stamp
        if !self.isResidentTracked {
            self.isResidentTracked = true
            Self.residentLock.lock()
            Self.residentCount += 1
            Self.residentLock.unlock()
        }
    }

    private func cancelIdleUnloadLocked() {
        idleUnloadWork?.cancel()
        idleUnloadWork = nil
    }

    private func scheduleIdleUnloadLocked() {
        cancelIdleUnloadLocked()
        guard session != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.clearLoadedStateLocked()
        }
        idleUnloadWork = work
        queue.asyncAfter(deadline: .now() + idleTimeoutSeconds, execute: work)
    }

    private func clearLoadedStateLocked() {
        cancelIdleUnloadLocked()
        session = nil
        tokenizer = nil
        loadedModelStamp = nil
        env = nil
        if isResidentTracked {
            isResidentTracked = false
            Self.residentLock.lock()
            Self.residentCount = max(0, Self.residentCount - 1)
            Self.residentLock.unlock()
        }
    }
}

/// Unified entry point coordinating local ONNX formula models (`PP-FormulaNet_plus-M`
/// and `Pix2Text-MFR-1.5-Cache`) plus `LocalVisionOCREngine` (for text mode and seamless fallback).
public final class FormulaRecognitionService {
    public static let shared = FormulaRecognitionService()
    public static let selectedModelDefaultsKey = "sf.ocr.selectedFormulaModel"

    public let modelStore: FormulaModelStore
    public let pix2textStore: FormulaModelStore
    public let paddleVlStore: FormulaModelStore
    public let formulaEngine: PPFormulaNetEngine
    public let pix2textEngine: Pix2TextMFR15Engine
    public let paddleVlEngine: PaddleVlOcrEngine
    public let visionEngine: LocalVisionOCREngine

    public var selectedModel: FormulaModelID {
        get {
            if let raw = UserDefaults.standard.string(forKey: Self.selectedModelDefaultsKey),
               let parsed = FormulaModelID(rawValue: raw) {
                return parsed
            }
            return .ppFormulaNetPlusM
        }
        set {
            guard selectedModel != newValue else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.selectedModelDefaultsKey)
            // Teardown runs on the individual engine queues, after any active inference.
            if newValue != .ppFormulaNetPlusM { formulaEngine.unloadSession() }
            if newValue != .pix2textMFR15 { pix2textEngine.unloadSession() }
            if newValue != .paddleOCRVL09B { paddleVlEngine.unloadSession() }
        }
    }

    public init(
        modelStore: FormulaModelStore = .shared,
        pix2textStore: FormulaModelStore = .pix2textShared,
        paddleVlStore: FormulaModelStore = .paddleVlShared,
        visionEngine: LocalVisionOCREngine = LocalVisionOCREngine()
    ) {
        self.modelStore = modelStore
        self.pix2textStore = pix2textStore
        self.paddleVlStore = paddleVlStore
        self.formulaEngine = PPFormulaNetEngine(store: modelStore)
        self.pix2textEngine = Pix2TextMFR15Engine(store: pix2textStore)
        self.paddleVlEngine = PaddleVlOcrEngine(store: paddleVlStore)
        self.visionEngine = visionEngine
        // Always release inference sessions synchronously before deleting or atomically swapping model files.
        self.modelStore.onWillModifyInstalledModel = { [weak formulaEngine] in
            formulaEngine?.unloadSessionSync()
        }
        self.pix2textStore.onWillModifyInstalledModel = { [weak pix2textEngine] in
            pix2textEngine?.unloadSessionSync()
        }
        self.paddleVlStore.onWillModifyInstalledModel = { [weak paddleVlEngine] in
            paddleVlEngine?.unloadSessionSync()
        }
    }

    public func store(for modelID: FormulaModelID) -> FormulaModelStore {
        switch modelID {
        case .ppFormulaNetPlusM: return modelStore
        case .pix2textMFR15: return pix2textStore
        case .paddleOCRVL09B: return paddleVlStore
        }
    }

    /// Returns the preferred model if installed, otherwise falls back to the other installed model, or `nil`.
    public func resolvedInstalledModel(preferring preferred: FormulaModelID? = nil) -> FormulaModelID? {
        let target = preferred ?? selectedModel
        if store(for: target).hasInstalledFiles { return target }
        for candidate in FormulaModelID.allCases where candidate != target {
            if store(for: candidate).hasInstalledFiles { return candidate }
        }
        return nil
    }

    public var isModelResident: Bool {
        PPFormulaNetEngine.isAnySessionLoaded || Pix2TextMFR15Engine.isAnySessionLoaded || PaddleVlOcrEngine.isAnySessionLoaded
    }

    public func releaseMemory() {
        formulaEngine.unloadSession()
        pix2textEngine.unloadSession()
        paddleVlEngine.unloadSession()
    }

    public func recognize(
        cgImage: CGImage,
        mode: SFOCRMode,
        preferredModel: FormulaModelID? = nil,
        completion: @escaping (FormulaRecognitionOutcome) -> Void
    ) {
        switch mode {
        case .text:
            visionEngine.recognizeText(in: cgImage) { result in
                switch result {
                case .success(let txt):
                    completion(.visionText(text: txt))
                case .failure:
                    completion(.visionText(text: ""))
                }
            }
        case .formula:
            guard let activeModel = resolvedInstalledModel(preferring: preferredModel) else {
                fallbackToVision(cgImage: cgImage, reason: .notInstalled, completion: completion)
                return
            }
            switch activeModel {
            case .ppFormulaNetPlusM:
                formulaEngine.recognizeFormula(in: cgImage) { [weak self] result in
                    switch result {
                    case .success(let out):
                        if out.latex.isEmpty {
                            self?.fallbackToVision(cgImage: cgImage, reason: .inferenceFailed("模型返回空公式"), completion: completion)
                        } else {
                            completion(.ppFormulaNet(latex: out.latex, elapsedMs: out.elapsedMs))
                        }
                    case .failure(let reason):
                        self?.fallbackToVision(cgImage: cgImage, reason: reason, completion: completion)
                    }
                }
            case .pix2textMFR15:
                pix2textEngine.recognizeFormula(in: cgImage) { [weak self] result in
                    switch result {
                    case .success(let out):
                        if out.latex.isEmpty {
                            self?.fallbackToVision(cgImage: cgImage, reason: .inferenceFailed("Pix2Text 返回空公式"), completion: completion)
                        } else {
                            completion(.pix2textMFR(latex: out.latex, elapsedMs: out.elapsedMs))
                        }
                    case .failure(let reason):
                        self?.fallbackToVision(cgImage: cgImage, reason: reason, completion: completion)
                    }
                }
            case .paddleOCRVL09B:
                paddleVlEngine.recognizeFormula(in: cgImage) { [weak self] result in
                    switch result {
                    case .success(let out):
                        if out.latex.isEmpty {
                            self?.fallbackToVision(cgImage: cgImage, reason: .inferenceFailed("PaddleOCR-VL 返回空公式"), completion: completion)
                        } else {
                            completion(.paddleOCRVL(latex: out.latex, elapsedMs: out.elapsedMs))
                        }
                    case .failure(let reason):
                        self?.fallbackToVision(cgImage: cgImage, reason: reason, completion: completion)
                    }
                }
            }
        }
    }

    private func fallbackToVision(
        cgImage: CGImage,
        reason: FormulaFallbackReason,
        completion: @escaping (FormulaRecognitionOutcome) -> Void
    ) {
        visionEngine.recognizeText(in: cgImage) { result in
            switch result {
            case .success(let text):
                completion(.visionFallback(text: text, reason: reason))
            case .failure:
                completion(.visionFallback(text: "", reason: reason))
            }
        }
    }
}
