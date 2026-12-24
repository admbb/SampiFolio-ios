import Foundation

// MARK: - 可用性状态

/// Coarse-grained availability buckets for the on-device assistant.
///
/// Maps to `SystemLanguageModel.Availability` reasons on the real implementation, and to a
/// single `.unsupportedSystem` bucket on the no-FoundationModels fallback (iOS 16 / old SDK).
public enum LocalAssistantAvailabilityState: Equatable, Sendable {
    /// The on-device model is ready to serve requests.
    case available
    /// The OS predates iPadOS 26, or the SDK has no FoundationModels module.
    case unsupportedSystem
    /// The device is not eligible for Apple Intelligence hardware.
    case unsupportedDevice
    /// Apple Intelligence is turned off in Settings.
    case appleIntelligenceOff
    /// The model is still downloading / preparing.
    case modelPreparing
    /// The model does not support the current locale / language.
    case languageUnsupported
    /// The model is unavailable for an unrecognized reason.
    case unknown

    /// `true` when the assistant can accept requests.
    public var isUsable: Bool { self == .available }
}

/// Full availability report, including the image-input capability that must be reported
/// independently (never inferred from the OS version alone).
public struct LocalAssistantAvailability: Equatable, Sendable {
    public let state: LocalAssistantAvailabilityState
    /// Whether the on-device model can take an image attachment for the *current* device/SDK.
    /// Reported separately; the fallback and pre-iOS-26 implementations always return `false`.
    public let imageInputSupported: Bool
    /// Human-readable, non-sensitive explanation suitable for a settings / retry hint.
    public let message: String

    public init(state: LocalAssistantAvailabilityState, imageInputSupported: Bool, message: String) {
        self.state = state
        self.imageInputSupported = imageInputSupported
        self.message = message
    }

    public static let unsupportedSystem = LocalAssistantAvailability(
        state: .unsupportedSystem,
        imageInputSupported: false,
        message: "本机系统暂不支持本地模型，可改用已配置的云端助教。"
    )

    public static let unavailableUnknown = LocalAssistantAvailability(
        state: .unknown,
        imageInputSupported: false,
        message: "本地模型当前不可用，请稍后重试。"
    )
}

// MARK: - 输入

/// Immutable, Sendable-friendly input for the "tag a mistake problem" task.
///
/// Images are carried as pre-compressed `Data` (long edge ≤ 1024 px, JPEG/PNG) so they can cross
/// concurrency boundaries safely. Text may come from a typed title, existing LaTeX, or local OCR.
public struct ProblemAssistantInput: Sendable {
    /// Stable identity of the problem being tagged (binds the request to its source).
    public let problemID: String
    public let notebookID: String
    /// Draft version at the moment the request was created (used for conflict detection).
    public let draftVersion: Int
    public let title: String?
    public let latex: String?
    public let ocrText: String?
    public let imageData: Data?

    public init(
        problemID: String,
        notebookID: String,
        draftVersion: Int = 0,
        title: String? = nil,
        latex: String? = nil,
        ocrText: String? = nil,
        imageData: Data? = nil
    ) {
        self.problemID = problemID
        self.notebookID = notebookID
        self.draftVersion = draftVersion
        self.title = title
        self.latex = latex
        self.ocrText = ocrText
        self.imageData = imageData
    }

    /// Combined non-empty text payload, in a stable order (typed title → LaTeX → OCR).
    public var combinedText: String {
        [title, latex, ocrText]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    public var hasText: Bool { !combinedText.isEmpty }
    public var hasImage: Bool { imageData != nil && !(imageData?.isEmpty ?? true) }
    /// Requests with neither text nor image must not reach the model.
    public var isEmpty: Bool { !hasText && !hasImage }
}

/// Input for the "summarize this page" task.
public struct PageAssistantInput: Sendable {
    public enum Scope: String, Sendable {
        case fullPage
        case visibleArea
        case selection
    }

    public let notebookID: String
    public let pageID: String
    public let pageRevision: Int
    /// Text cards present on the page (already extracted, no raw stroke data).
    public let textCards: [String]
    /// LaTeX of formula items on the page.
    public let formulaLatex: [String]
    public let imageData: Data?
    public let scope: Scope

    public init(
        notebookID: String,
        pageID: String,
        pageRevision: Int = 0,
        textCards: [String] = [],
        formulaLatex: [String] = [],
        imageData: Data? = nil,
        scope: Scope = .fullPage
    ) {
        self.notebookID = notebookID
        self.pageID = pageID
        self.pageRevision = pageRevision
        self.textCards = textCards
        self.formulaLatex = formulaLatex
        self.imageData = imageData
        self.scope = scope
    }

    /// `true` when the request only reflects what is currently visible, not the full page.
    public var basedOnVisibleOnly: Bool { scope != .fullPage }

    public var hasContent: Bool {
        textCards.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || formulaLatex.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || (imageData != nil && !(imageData?.isEmpty ?? true))
    }
}

// MARK: - 输出

/// Suggested classification for a mistake problem. All fields are preview-only until the user
/// confirms; `grade` must never be persisted into a model that has no grade field.
public struct ProblemTagSuggestion: Sendable {
    public var title: String?
    public var grade: String?
    public var knowledgeTag: String?
    /// 2–4 knowledge/test points.
    public var topics: [String]
    /// 1–5.
    public var difficulty: Int?
    public var mistakeHint: String?
    /// Non-sensitive notes about fields that were left blank or uncertain.
    public var warnings: [String]

    public init(
        title: String? = nil,
        grade: String? = nil,
        knowledgeTag: String? = nil,
        topics: [String] = [],
        difficulty: Int? = nil,
        mistakeHint: String? = nil,
        warnings: [String] = []
    ) {
        self.title = title
        self.grade = grade
        self.knowledgeTag = knowledgeTag
        self.topics = topics
        self.difficulty = difficulty
        self.mistakeHint = mistakeHint
        self.warnings = warnings
    }
}

/// Suggested page title and talking points.
public struct PageSummarySuggestion: Sendable {
    public var title: String?
    /// 3–5 key points.
    public var keyPoints: [String]
    public var focusHint: String?
    public var basedOnVisibleOnly: Bool
    public var warnings: [String]

    public init(
        title: String? = nil,
        keyPoints: [String] = [],
        focusHint: String? = nil,
        basedOnVisibleOnly: Bool = false,
        warnings: [String] = []
    ) {
        self.title = title
        self.keyPoints = keyPoints
        self.focusHint = focusHint
        self.basedOnVisibleOnly = basedOnVisibleOnly
        self.warnings = warnings
    }
}

/// Class of the "one-line command" interpretation result.
public enum CanvasCommandKind: String, Sendable, CaseIterable {
    case plotGeoGebra
    case insertFormula
    case insertNote
    case unknown
}

/// Suggested canvas action for a natural-language command.
public struct CanvasCommandSuggestion: Sendable {
    public let kind: CanvasCommandKind
    /// Short, human-facing description of what will happen.
    public var title: String?
    /// Present when `kind == .insertFormula` (already sanitized for length/renderability).
    public var formulaLatex: String?
    /// Present when `kind == .insertNote`.
    public var noteText: String?
    /// Present when `kind == .plotGeoGebra`; one whitelisted command per entry, parameterized.
    public var ggbCommands: [String]
    public var explanation: String
    public var warnings: [String]

    public init(
        kind: CanvasCommandKind,
        title: String? = nil,
        formulaLatex: String? = nil,
        noteText: String? = nil,
        ggbCommands: [String] = [],
        explanation: String = "",
        warnings: [String] = []
    ) {
        self.kind = kind
        self.title = title
        self.formulaLatex = formulaLatex
        self.noteText = noteText
        self.ggbCommands = ggbCommands
        self.explanation = explanation
        self.warnings = warnings
    }
}

// MARK: - 错误

/// Categorized failure surface for the local assistant. Each case maps to a user-actionable
/// explanation and preserves the original user data for retry.
public enum LocalAssistantError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedSystem
    case unsupportedDevice
    case appleIntelligenceOff
    case modelPreparing
    case languageUnsupported
    /// Image input is not available on this device/SDK.
    case imageInputUnavailable
    /// Input was empty or otherwise invalid.
    case invalidInput(String)
    /// The request exceeds the model context budget.
    case contextTooLarge
    /// Output was blocked by a guardrail.
    case guardrailViolation
    /// The model refused the request.
    case refusal
    case rateLimited
    case resourcesUnavailable
    /// Generation succeeded but the result failed validation / parsing.
    case generationFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unsupportedSystem:
            return "本机系统暂不支持本地模型。"
        case .unsupportedDevice:
            return "此设备不支持 Apple 智能，无法使用本地模型。"
        case .appleIntelligenceOff:
            return "请先在“设置”中开启 Apple 智能。"
        case .modelPreparing:
            return "本地模型正在准备，请稍后再试。"
        case .languageUnsupported:
            return "本地模型暂不支持当前语言。"
        case .imageInputUnavailable:
            return "此设备暂不支持图片输入，请改用本地 OCR 或手动输入文字。"
        case .invalidInput(let reason):
            return "输入不完整：\(reason)"
        case .contextTooLarge:
            return "内容过长，已超出本地模型处理范围。"
        case .guardrailViolation:
            return "内容未通过安全校验，无法生成。"
        case .refusal:
            return "模型拒绝了本次请求。"
        case .rateLimited:
            return "请求过于频繁，请稍后再试。"
        case .resourcesUnavailable:
            return "模型资源暂不可用，请稍后重试。"
        case .generationFailed(let reason):
            return "生成失败：\(reason)"
        case .cancelled:
            return "已取消。"
        }
    }
}
