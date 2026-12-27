import Foundation
import SFNetwork

/// OCR recognition mode separating plain handwriting text (Apple Vision)
/// from mathematical formula recognition (on-device ONNX models with Vision fallback).
public enum SFOCRMode: Int, Sendable {
    case formula = 0
    case text = 1
}

/// Supported on-demand local ONNX math formula recognition models (zero bundled weights).
public enum FormulaModelID: String, CaseIterable, Codable, Sendable {
    case ppFormulaNetPlusM = "PP-FormulaNet_plus-M"
    case pix2textMFR15 = "Pix2Text-MFR-1.5-Cache"
    case paddleOCRVL09B = "PaddleOCR-VL-0.9B"

    public var displayName: String {
        switch self {
        case .ppFormulaNetPlusM: return "PP-FormulaNet_plus-M"
        case .pix2textMFR15: return "Pix2Text-MFR-1.5"
        case .paddleOCRVL09B: return "PaddleOCR-VL-0.9B"
        }
    }

    public var shortName: String {
        switch self {
        case .ppFormulaNetPlusM: return "PP-FormulaNet (~566 MB)"
        case .pix2textMFR15: return "Pix2Text 1.5 (~114 MB)"
        case .paddleOCRVL09B: return "PaddleOCR-VL (\(PaddleVlModelSpec.tierSizeLabel))"
        }
    }

    public var repositoryID: String {
        switch self {
        case .ppFormulaNetPlusM: return FormulaModelSpec.repositoryID
        case .pix2textMFR15: return Pix2TextModelSpec.repositoryID
        case .paddleOCRVL09B: return PaddleVlModelSpec.repositoryID
        }
    }

    public var summary: String {
        switch self {
        case .ppFormulaNetPlusM:
            return "单图端到端 UniMERNet 架构，复杂多行公式与长式精度高，约 566 MB。"
        case .pix2textMFR15:
            return "DeiT + KV-Cache 解码器（FP32），约 114 MB，轻量快速常驻推荐。"
        case .paddleOCRVL09B:
            return "0.9B 多模态视觉语言模型（GGUF + mmproj），支持图文混合与复杂版面识别。"
        }
    }

    public var allFiles: [FormulaModelFileSpec] {
        switch self {
        case .ppFormulaNetPlusM: return FormulaModelSpec.allFiles
        case .pix2textMFR15: return Pix2TextModelSpec.allFiles
        case .paddleOCRVL09B: return PaddleVlModelSpec.allFiles
        }
    }

    public var totalExpectedBytes: Int64 {
        allFiles.reduce(0) { $0 + $1.expectedSize }
    }

    public var onnxFile: FormulaModelFileSpec {
        switch self {
        case .ppFormulaNetPlusM: return FormulaModelSpec.onnxFile
        case .pix2textMFR15: return Pix2TextModelSpec.encoderFile
        case .paddleOCRVL09B: return PaddleVlModelSpec.mainGGUFFile
        }
    }

    public var decoderFile: FormulaModelFileSpec? {
        switch self {
        case .ppFormulaNetPlusM: return nil
        case .pix2textMFR15: return Pix2TextModelSpec.decoderFile
        case .paddleOCRVL09B: return nil
        }
    }

    public var tokenizerFile: FormulaModelFileSpec {
        switch self {
        case .ppFormulaNetPlusM: return FormulaModelSpec.configFile
        case .pix2textMFR15: return Pix2TextModelSpec.tokenizerFile
        case .paddleOCRVL09B: return PaddleVlModelSpec.mmprojFile
        }
    }

    public var hasModelScopeSource: Bool {
        allFiles.allSatisfy { $0.modelScopeURL != nil }
    }

    public var defaultSource: FormulaModelSource {
        hasModelScopeSource ? .modelScopeWithFallback : .hfMirrorWithFallback
    }

    public var tokenizerEOSID: Int64 {
        switch self {
        case .ppFormulaNetPlusM: return FormulaModelSpec.eosTokenID
        case .pix2textMFR15: return Pix2TextModelSpec.eosTokenID
        case .paddleOCRVL09B: return 2
        }
    }
}

/// Verified descriptor for a single file belonging to a local formula recognition model.
public struct FormulaModelFileSpec: Equatable, Sendable {
    public let fileName: String
    public let repoRelativePath: String
    public let expectedSize: Int64
    public let expectedSHA256: String
    public let modelScopeURL: URL?
    public let huggingFaceURL: URL
    public let isTokenizer: Bool
    public let isDecoder: Bool

    public init(
        fileName: String,
        repoRelativePath: String,
        expectedSize: Int64,
        expectedSHA256: String,
        modelScopeURL: URL?,
        huggingFaceURL: URL,
        isTokenizer: Bool,
        isDecoder: Bool = false
    ) {
        self.fileName = fileName
        self.repoRelativePath = repoRelativePath
        self.expectedSize = expectedSize
        self.expectedSHA256 = expectedSHA256
        self.modelScopeURL = modelScopeURL
        self.huggingFaceURL = huggingFaceURL
        self.isTokenizer = isTokenizer
        self.isDecoder = isDecoder
    }
}

/// Download source selector for local formula models.
public enum FormulaModelSource: Equatable, Sendable {
    /// ModelScope primary with automatic fallback to HF-Mirror then Hugging Face.
    case modelScopeWithFallback
    /// HF-Mirror (`hf-mirror.com`) primary with automatic fallback to Hugging Face.
    case hfMirrorWithFallback
    /// Hugging Face direct source.
    case huggingFace
    /// User-supplied HTTPS mirror or trusted LAN HTTP endpoint.
    case customMirror(URL)

    public var displayName: String {
        switch self {
        case .modelScopeWithFallback:
            return "ModelScope（备援 HF-Mirror / 官方）"
        case .hfMirrorWithFallback:
            return "HF-Mirror 国内镜像（备援官方）"
        case .huggingFace:
            return "Hugging Face 官方"
        case .customMirror(let url):
            return "自定义镜像（\(url.host ?? url.absoluteString)）"
        }
    }
}

/// Verified model specifications sourced directly from `OpenDataLab/MinerU-4_models_onnx/manifest.json`.
public enum FormulaModelSpec {
    public static let modelID = "PP-FormulaNet_plus-M"
    public static let repositoryID = "OpenDataLab/MinerU-4_models_onnx"
    public static let minimumONNXRuntimeVersion = "1.20.1"

    // Tensor contract verified from manifest.json
    public static let inputTensorName = "encoder/image"
    public static let inputSize = 384
    public static let inputShape: [NSNumber] = [1, 1, 384, 384]
    public static let normalizationMean: Float = 0.7931
    public static let normalizationStd: Float = 0.1738

    public static let outputTensorName = "token_ids"
    public static let bosTokenID: Int64 = 0
    public static let padTokenID: Int64 = 1
    public static let eosTokenID: Int64 = 2
    public static let unkTokenID: Int64 = 3
    public static let maxNewTokens = 2560

    public static let onnxFile = FormulaModelFileSpec(
        fileName: "PP-FormulaNet_plus-M.onnx",
        repoRelativePath: "MFR/pp_formulanet_plus_m/PP-FormulaNet_plus-M.onnx",
        expectedSize: 591_263_297,
        expectedSHA256: "20a32595c2b30282dcd069e6295e9fad96115697beb66acb9b681b814006d193",
        modelScopeURL: URL(string: "https://modelscope.cn/models/OpenDataLab/MinerU-4_models_onnx/resolve/master/MFR/pp_formulanet_plus_m/PP-FormulaNet_plus-M.onnx")!,
        huggingFaceURL: URL(string: "https://huggingface.co/OpenDataLab/MinerU-4_models_onnx/resolve/main/MFR/pp_formulanet_plus_m/PP-FormulaNet_plus-M.onnx")!,
        isTokenizer: false
    )

    public static let configFile = FormulaModelFileSpec(
        fileName: "PP-FormulaNet_plus-M_inference.yml",
        repoRelativePath: "MFR/pp_formulanet_plus_m/PP-FormulaNet_plus-M_inference.yml",
        expectedSize: 2_244_564,
        expectedSHA256: "87b5f3d7f2b2fe553627d77b37f496608ca150ebd0ef62d362591edca47b5538",
        modelScopeURL: URL(string: "https://modelscope.cn/models/OpenDataLab/MinerU-4_models_onnx/resolve/master/MFR/pp_formulanet_plus_m/PP-FormulaNet_plus-M_inference.yml")!,
        huggingFaceURL: URL(string: "https://huggingface.co/OpenDataLab/MinerU-4_models_onnx/resolve/main/MFR/pp_formulanet_plus_m/PP-FormulaNet_plus-M_inference.yml")!,
        isTokenizer: true
    )

    public static let allFiles: [FormulaModelFileSpec] = [onnxFile, configFile]

    public static var totalExpectedBytes: Int64 {
        allFiles.reduce(0) { $0 + $1.expectedSize }
    }

    /// Validates a user-provided custom mirror URL.
    /// HTTPS is allowed for any valid host; plain HTTP is allowed ONLY for trusted LAN / loopback hosts.
    public static func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil else {
            return false
        }
        if scheme == "https" { return true }
        if scheme == "http" { return CollabSecurityPolicy.isTrustedLocalHost(host) }
        return false
    }

    /// Replaces `huggingface.co` with `hf-mirror.com` while preserving exact path/query.
    public static func hfMirrorURL(from original: URL) -> URL? {
        guard var components = URLComponents(url: original, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == "huggingface.co" else {
            return nil
        }
        components.host = "hf-mirror.com"
        return components.url
    }

    /// Preset quick-fill mirror endpoints for users in mainland China.
    public static let presetMirrors: [(label: String, url: String)] = [
        (label: "hf-mirror.com", url: "https://hf-mirror.com"),
        (label: "modelscope.cn", url: "https://modelscope.cn/models"),
        (label: "aliendao.cn", url: "https://aliendao.cn")
    ]

    /// Builds ordered candidate URLs for a given file and source.
    /// Custom mirrors support both HF reverse-proxy roots (`https://mirror.example.com`)
    /// and direct repository/flat-directory endpoints.
    public static func candidateURLs(for file: FormulaModelFileSpec, source: FormulaModelSource) -> [URL] {
        let hfMirror = hfMirrorURL(from: file.huggingFaceURL)
        var rawCandidates: [URL] = []
        switch source {
        case .modelScopeWithFallback:
            if let ms = file.modelScopeURL { rawCandidates.append(ms) }
            if let m = hfMirror { rawCandidates.append(m) }
            rawCandidates.append(file.huggingFaceURL)
        case .hfMirrorWithFallback:
            if let m = hfMirror { rawCandidates.append(m) }
            rawCandidates.append(file.huggingFaceURL)
        case .huggingFace:
            rawCandidates.append(file.huggingFaceURL)
        case .customMirror(let baseURL):
            let raw = baseURL.absoluteString
            if raw.lowercased().hasSuffix(file.fileName.lowercased()) {
                return [baseURL]
            }
            let normalized = raw.hasSuffix("/") ? baseURL : baseURL.appendingPathComponent("", isDirectory: true)
            let basePath = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if basePath.isEmpty {
                // Reverse-proxy root (e.g. https://hf-mirror.com or custom Worker): preserve full HF resolve path first.
                let hfRel = file.huggingFaceURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !hfRel.isEmpty {
                    rawCandidates.append(normalized.appendingPathComponent(hfRel))
                }
            }
            rawCandidates.append(normalized.appendingPathComponent(file.repoRelativePath))
            rawCandidates.append(normalized.appendingPathComponent(file.fileName))
        }
        var seen = Set<String>()
        return rawCandidates.filter { seen.insert($0.absoluteString).inserted }
    }
}

/// Verified model specifications for `strangelab/pix2text-mfr-1.5-onnx-cache`
/// (DeiT encoder + Optimum merged KV-cache TrOCR decoder, MIT license).
public enum Pix2TextModelSpec {
    public static let modelID = "Pix2Text-MFR-1.5-Cache"
    public static let repositoryID = "strangelab/pix2text-mfr-1.5-onnx-cache"
    public static let minimumONNXRuntimeVersion = "1.20.1"

    // Encoder tensor contract (verified from config.json / preprocessor_config.json / encoder_model.onnx)
    public static let encoderInputName = "pixel_values"
    public static let encoderOutputName = "last_hidden_state"
    public static let inputSize = 384
    public static let inputShape: [NSNumber] = [1, 3, 384, 384]
    public static let normalizationMean: Float = 0.5
    public static let normalizationStd: Float = 0.5

    // Decoder KV-cache contract (verified from config.json / generation_config.json / decoder_model_merged.onnx)
    public static let decoderLayers = 6
    public static let decoderAttentionHeads = 8
    public static let decoderHeadDim = 32 // d_model (256) / heads (8)
    public static let vocabSize = 1868
    public static let padTokenID: Int64 = 0
    public static let bosTokenID: Int64 = 1 // decoder_start_token_id
    public static let eosTokenID: Int64 = 2
    public static let unkTokenID: Int64 = 3
    public static let maskTokenID: Int64 = 4
    public static let maxNewTokens = 1024

    public static let encoderFile = FormulaModelFileSpec(
        fileName: "encoder_model.onnx",
        repoRelativePath: "encoder_model.onnx",
        expectedSize: 87_510_770,
        expectedSHA256: "080a3f660f08bc9ebcacdd96e34be6b6400f8c7e62d7cd0dd8251badc37f610b",
        modelScopeURL: nil,
        huggingFaceURL: URL(string: "https://huggingface.co/strangelab/pix2text-mfr-1.5-onnx-cache/resolve/main/encoder_model.onnx")!,
        isTokenizer: false,
        isDecoder: false
    )

    public static let decoderFile = FormulaModelFileSpec(
        fileName: "decoder_model_merged.onnx",
        repoRelativePath: "decoder_model_merged.onnx",
        expectedSize: 32_196_694,
        expectedSHA256: "bdaca28c930e12a3d1149cac5327047fc3e63f32ea62c3cd88f578b74199662f",
        modelScopeURL: nil,
        huggingFaceURL: URL(string: "https://huggingface.co/strangelab/pix2text-mfr-1.5-onnx-cache/resolve/main/decoder_model_merged.onnx")!,
        isTokenizer: false,
        isDecoder: true
    )

    public static let tokenizerFile = FormulaModelFileSpec(
        fileName: "tokenizer.json",
        repoRelativePath: "tokenizer.json",
        expectedSize: 113_168,
        expectedSHA256: "4ffbeb2143e6a38324bb6111b7a8109530d38a076a8439aa5777535f0a32758a",
        modelScopeURL: nil,
        huggingFaceURL: URL(string: "https://huggingface.co/strangelab/pix2text-mfr-1.5-onnx-cache/resolve/main/tokenizer.json")!,
        isTokenizer: true,
        isDecoder: false
    )

    public static let allFiles: [FormulaModelFileSpec] = [encoderFile, decoderFile, tokenizerFile]

    public static var totalExpectedBytes: Int64 {
        allFiles.reduce(0) { $0 + $1.expectedSize }
    }
}

/// Persisted metadata describing the currently installed model files.
public struct FormulaModelMetadata: Codable, Equatable, Sendable {
    public let modelID: String
    public let onnxFileName: String
    public let onnxSizeBytes: Int64
    public let onnxSHA256: String
    public let decoderFileName: String?
    public let decoderSizeBytes: Int64?
    public let decoderSHA256: String?
    public let tokenizerFileName: String
    public let tokenizerSizeBytes: Int64
    public let tokenizerSHA256: String
    public let sourceLabel: String
    public let isOfficialDigestVerified: Bool
    public let installedAt: Date

    public init(
        modelID: String,
        onnxFileName: String,
        onnxSizeBytes: Int64,
        onnxSHA256: String,
        decoderFileName: String? = nil,
        decoderSizeBytes: Int64? = nil,
        decoderSHA256: String? = nil,
        tokenizerFileName: String,
        tokenizerSizeBytes: Int64,
        tokenizerSHA256: String,
        sourceLabel: String,
        isOfficialDigestVerified: Bool,
        installedAt: Date
    ) {
        self.modelID = modelID
        self.onnxFileName = onnxFileName
        self.onnxSizeBytes = onnxSizeBytes
        self.onnxSHA256 = onnxSHA256
        self.decoderFileName = decoderFileName
        self.decoderSizeBytes = decoderSizeBytes
        self.decoderSHA256 = decoderSHA256
        self.tokenizerFileName = tokenizerFileName
        self.tokenizerSizeBytes = tokenizerSizeBytes
        self.tokenizerSHA256 = tokenizerSHA256
        self.sourceLabel = sourceLabel
        self.isOfficialDigestVerified = isOfficialDigestVerified
        self.installedAt = installedAt
    }

    public var totalSizeBytes: Int64 {
        onnxSizeBytes + (decoderSizeBytes ?? 0) + tokenizerSizeBytes
    }
}

public struct FormulaDownloadProgress: Equatable, Sendable {
    public enum Phase: String, Sendable {
        case preparing = "准备中"
        case downloadingModel = "下载模型"
        case downloadingDecoder = "下载解码器"
        case downloadingTokenizer = "下载词表"
        case verifying = "校验 SHA-256"
        case installing = "原子安装"
        case importing = "导入并校验"
    }

    public let phase: Phase
    public let fileName: String
    public let bytesCompleted: Int64
    public let bytesTotal: Int64
    public let bytesPerSecond: Double
    public let sourceHost: String?

    public var fractionCompleted: Double {
        guard bytesTotal > 0 else { return 0 }
        return min(1.0, max(0.0, Double(bytesCompleted) / Double(bytesTotal)))
    }
}

public enum FormulaModelError: LocalizedError, Sendable {
    case invalidMirrorURL(String)
    case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)
    case missingFilesInFolder(String)
    case downloadFailed(String)
    case checksumMismatch(fileName: String, expected: String, actual: String)
    case invalidTokenizer(String)
    case installFailed(String)
    case cancelled
    case paused

    public var errorDescription: String? {
        switch self {
        case .invalidMirrorURL(let detail):
            return "镜像地址无效：\(detail)"
        case .insufficientDiskSpace(let req, let avail):
            let reqMB = req / (1024 * 1024)
            let availMB = avail / (1024 * 1024)
            return "磁盘空间不足（需要约 \(reqMB) MB，当前可用 \(availMB) MB）。"
        case .missingFilesInFolder(let detail):
            return "所选文件夹缺少必要模型文件：\(detail)"
        case .downloadFailed(let detail):
            return "下载失败：\(detail)"
        case .checksumMismatch(let name, let expected, let actual):
            return "\(name) SHA-256 校验失败（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…）。"
        case .invalidTokenizer(let detail):
            return "词表文件解析失败：\(detail)"
        case .installFailed(let detail):
            return "原子安装失败：\(detail)"
        case .cancelled:
            return "已取消下载。"
        case .paused:
            return "已暂停下载，可随时断点续传。"
        }
    }
}

public enum FormulaFallbackReason: LocalizedError, Equatable, Sendable {
    case notInstalled
    case corrupted(String)
    case inferenceFailed(String)
    case blankInput

    public var errorDescription: String? { userHint }

    public var userHint: String {
        switch self {
        case .notInstalled:
            return "未安装本地公式模型，已临时使用 Apple Vision 识别…"
        case .corrupted(let detail):
            return "本地公式模型损坏或校验未通过（\(detail)），已降级为 Apple Vision。"
        case .inferenceFailed(let detail):
            return "本地公式推理异常（\(detail)），已自动降级为 Apple Vision。"
        case .blankInput:
            return "未检测到明显笔迹，已尝试使用 Apple Vision 识别。"
        }
    }

    public var shouldPromptModelManager: Bool {
        switch self {
        case .notInstalled, .corrupted, .inferenceFailed:
            return true
        case .blankInput:
            return false
        }
    }
}
