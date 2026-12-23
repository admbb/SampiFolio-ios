import Foundation
import SFNetwork

/// OCR recognition mode separating plain handwriting text (Apple Vision)
/// from mathematical formula recognition (PP-FormulaNet_plus-M ONNX with Vision fallback).
public enum SFOCRMode: Int, Sendable {
    case formula = 0
    case text = 1
}

/// Verified descriptor for a single file belonging to `PP-FormulaNet_plus-M`.
public struct FormulaModelFileSpec: Equatable, Sendable {
    public let fileName: String
    public let repoRelativePath: String
    public let expectedSize: Int64
    public let expectedSHA256: String
    public let modelScopeURL: URL
    public let huggingFaceURL: URL
    public let isTokenizer: Bool

    public init(
        fileName: String,
        repoRelativePath: String,
        expectedSize: Int64,
        expectedSHA256: String,
        modelScopeURL: URL,
        huggingFaceURL: URL,
        isTokenizer: Bool
    ) {
        self.fileName = fileName
        self.repoRelativePath = repoRelativePath
        self.expectedSize = expectedSize
        self.expectedSHA256 = expectedSHA256
        self.modelScopeURL = modelScopeURL
        self.huggingFaceURL = huggingFaceURL
        self.isTokenizer = isTokenizer
    }
}

/// Download source selector for `PP-FormulaNet_plus-M`.
public enum FormulaModelSource: Equatable, Sendable {
    /// ModelScope primary with automatic fallback to Hugging Face.
    case modelScopeWithFallback
    /// Hugging Face direct source.
    case huggingFace
    /// User-supplied HTTPS mirror or trusted LAN HTTP endpoint.
    case customMirror(URL)

    public var displayName: String {
        switch self {
        case .modelScopeWithFallback:
            return "ModelScope（自动备援 Hugging Face）"
        case .huggingFace:
            return "Hugging Face"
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
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        if scheme == "http" { return CollabSecurityPolicy.isTrustedLocalHost(host) }
        return false
    }

    /// Builds ordered candidate URLs for a given file and source.
    /// Custom mirrors try repo-nested path first, then flat directory layout.
    public static func candidateURLs(for file: FormulaModelFileSpec, source: FormulaModelSource) -> [URL] {
        switch source {
        case .modelScopeWithFallback:
            return [file.modelScopeURL, file.huggingFaceURL]
        case .huggingFace:
            return [file.huggingFaceURL]
        case .customMirror(let baseURL):
            var urls: [URL] = []
            let raw = baseURL.absoluteString
            if raw.lowercased().hasSuffix(file.fileName.lowercased()) {
                urls.append(baseURL)
                return urls
            }
            let normalized = raw.hasSuffix("/") ? baseURL : baseURL.appendingPathComponent("", isDirectory: true)
            urls.append(normalized.appendingPathComponent(file.repoRelativePath))
            urls.append(normalized.appendingPathComponent(file.fileName))
            // Avoid duplicates while preserving order
            var seen = Set<String>()
            return urls.filter { seen.insert($0.absoluteString).inserted }
        }
    }
}

/// Persisted metadata describing the currently installed model files.
public struct FormulaModelMetadata: Codable, Equatable, Sendable {
    public let modelID: String
    public let onnxFileName: String
    public let onnxSizeBytes: Int64
    public let onnxSHA256: String
    public let tokenizerFileName: String
    public let tokenizerSizeBytes: Int64
    public let tokenizerSHA256: String
    public let sourceLabel: String
    public let isOfficialDigestVerified: Bool
    public let installedAt: Date

    public var totalSizeBytes: Int64 {
        onnxSizeBytes + tokenizerSizeBytes
    }
}

public struct FormulaDownloadProgress: Equatable, Sendable {
    public enum Phase: String, Sendable {
        case preparing = "准备中"
        case downloadingModel = "下载模型"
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
            return "未安装 PP-FormulaNet_plus-M 本地模型，已自动降级为 Apple Vision。"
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
