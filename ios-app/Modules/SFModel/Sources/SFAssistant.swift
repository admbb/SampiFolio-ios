import Foundation

// -----------------------------------------------------------------------------
// SFAssistant — V31 本地小助理的对外协议与纯值类型
// -----------------------------------------------------------------------------
// 这些类型刻意不依赖 UIKit / FoundationModels，放在 SFModel 层，使 SFAIFeature（实现）、
// SFNotebookFeature（题库打标入口）与 App 层（组装注入）都能 import 而不引入循环依赖。
// -----------------------------------------------------------------------------

// MARK: - 服务协议

/// Async surface for the on-device "free assistant", deliberately exposing no FoundationModels
/// types so callers (App layer, future modules) depend only on this protocol.
///
/// Implementations must:
/// - report availability (including the image capability) before serving,
/// - throw a categorized `LocalAssistantError` on every failure, preserving user data for retry,
/// - honor task cancellation,
/// - never perform network I/O and never log user content.
public protocol LocalAssistantService: AnyObject {
    func availability() async -> LocalAssistantAvailability
    func tagProblem(_ input: ProblemAssistantInput) async throws -> ProblemTagSuggestion
    func summarizePage(_ input: PageAssistantInput) async throws -> PageSummarySuggestion
    func interpretCommand(_ text: String) async throws -> CanvasCommandSuggestion
}

// MARK: - OCR 识别器

/// 本地 OCR：识别图片（JPEG/PNG `Data`）中的文字，返回识别文本；失败或无法识别返回 nil。
/// 由 App 层桥接到 `SFOCRFeature` 的本地 Vision 引擎，避免题库模块直接依赖 OCR 模块。
public typealias LocalOCRRecognizer = (Data) async -> String?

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
    /// 页面内容版本标识（用于生成期间页面变化的冲突检测）。
    public let pageRevision: String
    /// Text cards present on the page (already extracted, no raw stroke data).
    public let textCards: [String]
    /// LaTeX of formula items on the page.
    public let formulaLatex: [String]
    public let imageData: Data?
    public let scope: Scope

    public init(
        notebookID: String,
        pageID: String,
        pageRevision: String = "",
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

// MARK: - 输出校验

/// Pure, FoundationModels-free validation/normalization for assistant outputs.
///
/// Enforces the field length, count, enum and format budgets required by the task brief so that a
/// malformed model response can never reach persistence or the canvas. Kept standalone so it is
/// unit-testable on any SDK (including the CI SDK that has no FoundationModels).
public enum SFLocalAssistantValidator {
    // Budgets (first-version quality/performance budgets; adjustable after verification).
    public static let maxTitleLength = 120
    public static let maxGradeLength = 40
    public static let maxKnowledgeTagLength = 60
    public static let maxMistakeHintLength = 300
    public static let minTopics = 2
    public static let maxTopics = 4
    public static let maxTopicLength = 40
    public static let minDifficulty = 1
    public static let maxDifficulty = 5
    public static let minKeyPoints = 3
    public static let maxKeyPoints = 5
    public static let maxKeyPointLength = 200
    public static let maxFocusHintLength = 200
    public static let maxGGBCommands = 20
    public static let maxGGBCommandLength = 200
    public static let maxFormulaLength = 2000
    public static let maxNoteTextLength = 2000

    // Whitelisted GeoGebra object/plot command families. Anything else is rejected so model output
    // cannot inject scripts, links, file/network operations, or destructive resets.
    private static let allowedGeoGebraCommands: Set<String> = [
        "point", "segment", "line", "ray", "circle", "polygon", "function", "curve",
        "vector", "perpendicularline", "parallelline", "midpoint", "intersect", "tangent",
        "slope", "integral", "derivative", "root", "extremum", "min", "max", "length",
        "angle", "area", "distance", "slider", "show", "hide", "setvisible",
        "setlabelvisible", "setpointsize", "setlinethickness", "setcolor", "setlinestyle",
        "setfilling", "zoomin", "zoomout", "setaxesratio", "center", "radius", "text"
    ]

    private static let forbiddenSubstrings = [
        "http", "https", "file:", "import", "export", "exec", "eval(", "javascript",
        "script", "delete", "remove", "clear", "reset", "<", ">", "`", "$("
    ]

    // MARK: Problem tag

    public static func validate(_ suggestion: ProblemTagSuggestion) -> ProblemTagSuggestion {
        var s = suggestion
        s.title = trimmed(s.title, max: maxTitleLength)
        s.grade = trimmed(s.grade, max: maxGradeLength)
        s.knowledgeTag = trimmed(s.knowledgeTag, max: maxKnowledgeTagLength)
        s.mistakeHint = trimmed(s.mistakeHint, max: maxMistakeHintLength)

        var topics: [String] = []
        var seen: Set<String> = []
        for raw in s.topics {
            let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(trimmedRaw.prefix(maxTopicLength))
            guard !value.isEmpty, !seen.contains(value) else { continue }
            seen.insert(value)
            topics.append(value)
            if topics.count == maxTopics { break }
        }
        s.topics = topics

        if let d = s.difficulty {
            s.difficulty = max(minDifficulty, min(maxDifficulty, d))
        }
        return s
    }

    // MARK: Page summary

    public static func validate(_ suggestion: PageSummarySuggestion) -> PageSummarySuggestion {
        var s = suggestion
        s.title = trimmed(s.title, max: maxTitleLength)
        s.focusHint = trimmed(s.focusHint, max: maxFocusHintLength)

        var points: [String] = []
        var seen: Set<String> = []
        for raw in s.keyPoints {
            let value = trimmed(raw, max: maxKeyPointLength)
            guard let value, !seen.contains(value) else { continue }
            seen.insert(value)
            points.append(value)
            if points.count == maxKeyPoints { break }
        }
        s.keyPoints = points
        return s
    }

    // MARK: Canvas command

    public static func validate(_ suggestion: CanvasCommandSuggestion) -> CanvasCommandSuggestion {
        var s = suggestion
        s.title = trimmed(s.title, max: maxTitleLength)
        s.formulaLatex = trimmed(s.formulaLatex, max: maxFormulaLength)
        s.noteText = trimmed(s.noteText, max: maxNoteTextLength)

        var commands: [String] = []
        for raw in s.ggbCommands {
            let c = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !c.isEmpty, c.count <= maxGGBCommandLength, isAllowedGeoGebraCommand(c) else { continue }
            commands.append(c)
            if commands.count == maxGGBCommands { break }
        }
        s.ggbCommands = commands
        return s
    }

    /// Whitelist + blacklist check for a single GeoGebra command string.
    public static func isAllowedGeoGebraCommand(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= maxGGBCommandLength else { return false }
        let lower = s.lowercased()
        if forbiddenSubstrings.contains(where: { lower.contains($0) }) { return false }

        // A whitelisted outer command must not hide a second command or a script.
        guard s.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              !s.contains(";"), !s.contains("\\") else { return false }
        let parts = s.split(separator: "=", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return false }
        let assignment = parts.count == 2
        if assignment {
            let lhs = parts[0].trimmingCharacters(in: .whitespaces)
            guard lhs.range(of: #"^\p{L}[\p{L}\p{N}_]*(?:\(\p{L}[\p{L}\p{N}_]*\))?$"#,
                            options: .regularExpression) != nil else { return false }
        }
        let expression = parts[parts.count - 1].trimmingCharacters(in: .whitespaces)
        guard !expression.isEmpty else { return false }
        var closing: [Character] = []
        var quoted = false
        var word = ""
        var sawCommand = false
        for ch in expression {
            if sawCommand && closing.isEmpty { return false }
            if ch == "\"" { quoted.toggle(); word = ""; continue }
            if quoted || ch.isWhitespace { continue }
            if ch.isLetter || ch.isNumber || ch == "_" {
                word.append(ch)
                continue
            }
            if ch == "(" || ch == "[" || ch == "{" {
                if !assignment && closing.isEmpty {
                    guard !sawCommand, expression.hasPrefix(word),
                          allowedGeoGebraCommands.contains(word.lowercased()) else { return false }
                    sawCommand = true
                } else if word.first?.isLetter == true {
                    let name = word.lowercased()
                    guard allowedGeoGebraCommands.contains(name) || mathFunctions.contains(name)
                            || word.count == 1 else { return false }
                }
                closing.append(ch == "(" ? ")" : (ch == "[" ? "]" : "}"))
            } else if ch == ")" || ch == "]" || ch == "}" {
                guard closing.popLast() == ch else { return false }
            } else if !assignment && closing.isEmpty {
                return false
            }
            word = ""
        }
        return !quoted && closing.isEmpty && (assignment || (sawCommand && word.isEmpty))
    }

    private static let mathFunctions: Set<String> = [
        "sin", "cos", "tan", "asin", "acos", "atan", "sqrt", "exp", "abs",
        "ln", "log", "floor", "ceil", "round", "sinh", "cosh", "tanh"
    ]

    // MARK: Helpers

    private static func trimmed(_ value: String?, max: Int) -> String? {
        guard let value else { return nil }
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return String(t.prefix(max))
    }
}
