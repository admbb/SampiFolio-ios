import UIKit
import Foundation
import CoreGraphics
import SFPix2TextORT

/// Image preprocessing tailored to `strangelab/pix2text-mfr-1.5-onnx-cache`
/// (DeiT encoder: RGB `[1, 3, 384, 384]`, mean/std `[0.5, 0.5, 0.5]`, white-padded crop).
public enum Pix2TextPreprocessor {
    /// Converts a `CGImage` into a row-major CHW `[1, 3, 384, 384]` `Float32` tensor.
    /// Automatically detects dark/blackboard backgrounds and inverts to black-on-white.
    /// Returns `nil` if the image is completely blank.
    public static func makeInputTensor(from cgImage: CGImage) -> [Float]? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else { return nil }

        let maxWorkDim = 1536
        let workScale = min(1.0, Double(maxWorkDim) / Double(max(srcW, srcH)))
        let workW = max(1, Int((Double(srcW) * workScale).rounded()))
        let workH = max(1, Int((Double(srcH) * workScale).rounded()))

        // 1. Render onto pure white backing so transparent strokes are dark ink on white paper.
        let bytesPerRow = workW * 4
        var rgba = [UInt8](repeating: 255, count: bytesPerRow * workH)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ok = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: workW,
                height: workH,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: workW, height: workH))
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: workW, height: workH))
            return true
        }
        guard ok else { return nil }

        // 2. Grayscale + dark-background detection (chalk on blackboard auto-invert).
        var gray = [UInt8](repeating: 255, count: workW * workH)
        for i in 0..<(workW * workH) {
            let luma = 0.299 * Float(rgba[i * 4]) + 0.587 * Float(rgba[i * 4 + 1]) + 0.114 * Float(rgba[i * 4 + 2])
            gray[i] = UInt8(max(0, min(255, Int(luma.rounded()))))
        }

        var borderSamples: [UInt8] = []
        borderSamples.reserveCapacity((workW + workH) * 2)
        let stepX = max(1, workW / 32)
        let stepY = max(1, workH / 32)
        for x in stride(from: 0, to: workW, by: stepX) {
            borderSamples.append(gray[x])
            borderSamples.append(gray[(workH - 1) * workW + x])
        }
        for y in stride(from: 0, to: workH, by: stepY) {
            borderSamples.append(gray[y * workW])
            borderSamples.append(gray[y * workW + workW - 1])
        }
        let sortedBorder = borderSamples.sorted()
        let isDarkBackground = !sortedBorder.isEmpty && sortedBorder[sortedBorder.count / 2] < 110
        if isDarkBackground {
            for i in 0..<gray.count {
                gray[i] = 255 - gray[i]
            }
        }

        // 3. Tight ink bounding box (with gentle 6% white breathing margin so edge symbols stay intact).
        var minVal: UInt8 = 255
        var maxVal: UInt8 = 0
        for v in gray {
            if v < minVal { minVal = v }
            if v > maxVal { maxVal = v }
        }
        guard maxVal > minVal else { return nil }

        let span = Float(maxVal - minVal)
        var minX = workW
        var minY = workH
        var maxX = -1
        var maxY = -1
        for y in 0..<workH {
            let row = y * workW
            for x in 0..<workW {
                let stretched = (Float(gray[row + x] - minVal) / span) * 255.0
                if stretched < 200.0 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }

        let rawCropW = maxX - minX + 1
        let rawCropH = maxY - minY + 1
        let pad = max(4, min(28, Int((Double(max(rawCropW, rawCropH)) * 0.04).rounded())))
        let cropX = max(0, minX - pad)
        let cropY = max(0, minY - pad)
        let cropX2 = min(workW - 1, maxX + pad)
        let cropY2 = min(workH - 1, maxY + pad)
        let cropW = cropX2 - cropX + 1
        let cropH = cropY2 - cropY + 1

        // Preserve grayscale ink inside RGB channels (clean uniform white paper, zero tint).
        var croppedGray = [UInt8](repeating: 255, count: cropW * cropH)
        for y in 0..<cropH {
            let srcStart = (cropY + y) * workW + cropX
            let dstStart = y * cropW
            croppedGray.replaceSubrange(dstStart..<(dstStart + cropW), with: gray[srcStart..<(srcStart + cropW)])
        }

        let graySpace = CGColorSpaceCreateDeviceGray()
        guard let provider = CGDataProvider(data: Data(croppedGray) as CFData),
              let croppedCG = CGImage(
                width: cropW,
                height: cropH,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: cropW,
                space: graySpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else { return nil }

        // 4. Aspect-preserving resize to 384x384 centered on pure white (255) canvas.
        let target = Pix2TextModelSpec.inputSize
        let longEdge = max(cropW, cropH)
        let fitScale = Double(target) / Double(longEdge)
        let drawW = max(1, min(target, Int((Double(cropW) * fitScale).rounded())))
        let drawH = max(1, min(target, Int((Double(cropH) * fitScale).rounded())))
        let padX = (target - drawW) / 2
        let padY = (target - drawH) / 2

        var canvas = [UInt8](repeating: 255, count: target * target)
        let drawn = canvas.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: target,
                height: target,
                bitsPerComponent: 8,
                bytesPerRow: target,
                space: graySpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.setFillColor(gray: 1.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: target, height: target))
            ctx.interpolationQuality = .high
            ctx.draw(croppedCG, in: CGRect(x: padX, y: target - padY - drawH, width: drawW, height: drawH))
            return true
        }
        guard drawn else { return nil }

        // 5. Normalize to CHW [1, 3, 384, 384]: (x / 255 - 0.5) / 0.5 == x / 127.5 - 1.0
        let planeSize = target * target
        var tensor = [Float](repeating: 0, count: planeSize * 3)
        let invHalf: Float = 1.0 / 127.5
        for i in 0..<planeSize {
            let v = Float(canvas[i]) * invHalf - 1.0
            tensor[i] = v
            tensor[planeSize + i] = v
            tensor[planeSize * 2 + i] = v
        }
        return tensor
    }
}

/// On-device ONNX Runtime KV-cached encoder-decoder engine for
/// `strangelab/pix2text-mfr-1.5-onnx-cache` (~114 MB, MIT license).
/// Uses the official ONNX Runtime C API via `SFPix2TextORT` so `use_cache_branch`
/// can be passed natively as `ONNX_TENSOR_ELEMENT_DATA_TYPE_BOOL` (omitted from `OnnxRuntimeBindings`).
public final class Pix2TextMFR15Engine {
    public let idleTimeoutSeconds: TimeInterval

    private let queue = DispatchQueue(label: "com.sampifolio.ocr.pix2text15", qos: .userInitiated)
    private let queueKey = DispatchSpecificKey<Void>()
    private let store: FormulaModelStore
    private static let residentLock = NSLock()
    private static var residentCount = 0

    public static var isAnySessionLoaded: Bool {
        residentLock.lock()
        defer { residentLock.unlock() }
        return residentCount > 0
    }

    // Guarded exclusively by `queue`.
    private var nativeSession: OpaquePointer?
    private var tokenizer: UniMERNetTokenizer?
    private var loadedModelStamp: String?
    private var idleUnloadWork: DispatchWorkItem?
    private var isResidentTracked = false
    private var memoryObserver: NSObjectProtocol?

    public init(store: FormulaModelStore = .pix2textShared, idleTimeoutSeconds: TimeInterval = 105) {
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
        // Capture `nativeSession` directly in deinit — never rely on `[weak self]` here.
        if let session = nativeSession {
            nativeSession = nil
            sf_p2t_destroy(session)
        }
        tokenizer = nil
        loadedModelStamp = nil
        if isResidentTracked {
            isResidentTracked = false
            Self.residentLock.lock()
            Self.residentCount = max(0, Self.residentCount - 1)
            Self.residentLock.unlock()
        }
    }

    public func unloadSession() {
        queue.async { [weak self] in
            self?.clearLoadedStateLocked()
        }
    }

    public func unloadSessionSync() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            clearLoadedStateLocked()
        } else {
            queue.sync {
                self.clearLoadedStateLocked()
            }
        }
    }

    public func recognizeFormula(
        in cgImage: CGImage,
        completion: @escaping (Result<(latex: String, elapsedMs: Int), FormulaFallbackReason>) -> Void
    ) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let start = CFAbsoluteTimeGetCurrent()

            guard let meta = self.store.readMetadata(),
                  let encURL = self.store.installedONNXURL,
                  let decURL = self.store.installedDecoderURL,
                  let tokURL = self.store.installedTokenizerURL else {
                self.clearLoadedStateLocked()
                DispatchQueue.main.async { completion(.failure(.notInstalled)) }
                return
            }

            guard let pixelValues = Pix2TextPreprocessor.makeInputTensor(from: cgImage) else {
                DispatchQueue.main.async { completion(.failure(.blankInput)) }
                return
            }

            do {
                self.cancelIdleUnloadLocked()
                try self.ensureSessionsLoadedLocked(meta: meta, encURL: encURL, decURL: decURL, tokURL: tokURL)
                guard let nativeSession = self.nativeSession,
                      let tokenizer = self.tokenizer else {
                    throw FormulaModelError.installFailed("Pix2Text 推理会话未就绪")
                }

                let maxTokens = Pix2TextModelSpec.maxNewTokens
                var outTokens = [Int64](repeating: 0, count: maxTokens)
                var errBuf = [CChar](repeating: 0, count: 512)

                let count = pixelValues.withUnsafeBufferPointer { pxPtr -> Int32 in
                    outTokens.withUnsafeMutableBufferPointer { tokPtr -> Int32 in
                        errBuf.withUnsafeMutableBufferPointer { errPtr -> Int32 in
                            sf_p2t_run(
                                nativeSession,
                                pxPtr.baseAddress,
                                pxPtr.count,
                                Int32(Pix2TextModelSpec.inputSize),
                                Pix2TextModelSpec.bosTokenID,
                                Pix2TextModelSpec.eosTokenID,
                                Int32(maxTokens),
                                tokPtr.baseAddress,
                                Int32(tokPtr.count),
                                errPtr.baseAddress,
                                errPtr.count
                            )
                        }
                    }
                }

                guard count >= 0 else {
                    let msg = String(cString: errBuf)
                    throw FormulaFallbackReason.inferenceFailed(msg.isEmpty ? "Pix2Text 推理失败" : msg)
                }

                let slice = Array(outTokens.prefix(Int(count)))
                let latex = tokenizer.decode(tokenIDs: slice)
                let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
                self.scheduleIdleUnloadLocked()
                DispatchQueue.main.async {
                    completion(.success((latex: latex, elapsedMs: elapsedMs)))
                }
            } catch let reason as FormulaFallbackReason {
                self.clearLoadedStateLocked()
                DispatchQueue.main.async { completion(.failure(reason)) }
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

    private func ensureSessionsLoadedLocked(
        meta: FormulaModelMetadata,
        encURL: URL,
        decURL: URL,
        tokURL: URL
    ) throws {
        let stamp = "\(meta.onnxSHA256)|\(meta.decoderSHA256 ?? "")|\(meta.tokenizerSHA256)|\(encURL.path)"
        if nativeSession != nil && tokenizer != nil && loadedModelStamp == stamp {
            return
        }
        clearLoadedStateLocked()

        let fm = FileManager.default
        let encSize = ((try fm.attributesOfItem(atPath: encURL.path))[.size] as? NSNumber)?.int64Value ?? 0
        let decSize = ((try fm.attributesOfItem(atPath: decURL.path))[.size] as? NSNumber)?.int64Value ?? 0
        guard encSize == meta.onnxSizeBytes, encSize > 1024 * 1024 else {
            throw FormulaModelError.missingFilesInFolder("编码器文件大小与元数据不符")
        }
        if let expectedDec = meta.decoderSizeBytes {
            guard decSize == expectedDec, decSize > 1024 * 1024 else {
                throw FormulaModelError.missingFilesInFolder("解码器文件大小与元数据不符")
            }
        }

        let loadedTokenizer = try UniMERNetTokenizer.load(from: tokURL)
        let threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2)))
        var errBuf = [CChar](repeating: 0, count: 512)

        let created = encURL.path.withCString { encC in
            decURL.path.withCString { decC in
                errBuf.withUnsafeMutableBufferPointer { errPtr in
                    sf_p2t_create(
                        encC,
                        decC,
                        threads,
                        Int32(Pix2TextModelSpec.decoderLayers),
                        Int32(Pix2TextModelSpec.decoderAttentionHeads),
                        Int32(Pix2TextModelSpec.decoderHeadDim),
                        errPtr.baseAddress,
                        errPtr.count
                    )
                }
            }
        }

        guard let created = created else {
            let msg = String(cString: errBuf)
            throw FormulaModelError.installFailed(msg.isEmpty ? "Pix2Text 会话初始化失败" : msg)
        }

        self.nativeSession = created
        self.tokenizer = loadedTokenizer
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
        guard nativeSession != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.clearLoadedStateLocked()
        }
        idleUnloadWork = work
        queue.asyncAfter(deadline: .now() + idleTimeoutSeconds, execute: work)
    }

    private func clearLoadedStateLocked() {
        cancelIdleUnloadLocked()
        if let session = nativeSession {
            sf_p2t_destroy(session)
            nativeSession = nil
        }
        tokenizer = nil
        loadedModelStamp = nil
        if isResidentTracked {
            isResidentTracked = false
            Self.residentLock.lock()
            Self.residentCount = max(0, Self.residentCount - 1)
            Self.residentLock.unlock()
        }
    }
}
