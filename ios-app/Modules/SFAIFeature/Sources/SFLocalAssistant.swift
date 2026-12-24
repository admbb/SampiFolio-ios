import Foundation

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

// MARK: - 工厂

/// Builds the default assistant implementation for the current build environment.
///
/// With the FoundationModels SDK (Xcode 17+) the real on-device implementation is used on
/// iPadOS 26+; older OS versions and older SDKs fall back to `UnsupportedLocalAssistantService`,
/// which always reports `.unsupportedSystem` and never crashes.
public enum SFLocalAssistantFactory {
    public static func makeDefault() -> LocalAssistantService {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return SystemModelLocalAssistantService()
        }
        return UnsupportedLocalAssistantService()
        #else
        return UnsupportedLocalAssistantService()
        #endif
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
        }
        if topics.count > maxTopics { topics = Array(topics.prefix(maxTopics)) }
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
        }
        if points.count > maxKeyPoints { points = Array(points.prefix(maxKeyPoints)) }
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
        }
        if commands.count > maxGGBCommands { commands = Array(commands.prefix(maxGGBCommands)) }
        s.ggbCommands = commands
        return s
    }

    /// Whitelist + blacklist check for a single GeoGebra command string.
    public static func isAllowedGeoGebraCommand(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= maxGGBCommandLength else { return false }
        let lower = s.lowercased()
        if forbiddenSubstrings.contains(where: { lower.contains($0) }) { return false }

        // Named command like `Circle((0,0),1)` or `Point(...)` → the command family must be whitelisted.
        if let commandName = leadingGeoGebraCommandName(in: s) {
            return allowedGeoGebraCommands.contains(commandName)
        }
        // Otherwise treat as an assignment expression (`A=(1,2)`, `f(x)=x^2`) — allowed only if it
        // declares a plain identifier / function and passed the blacklist above.
        return looksLikeAssignmentExpression(s)
    }

    private static func leadingGeoGebraCommandName(in s: String) -> String? {
        // A GeoGebra command starts at the beginning and is followed by `(` or `[`.
        guard let first = s.first, first.isLetter, first.isUppercase else { return nil }
        var name = ""
        for ch in s {
            if ch == "(" || ch == "[" { break }
            if ch.isWhitespace || ch == "=" { return nil }
            name.append(ch)
        }
        return name.isEmpty ? nil : name.lowercased()
    }

    private static func looksLikeAssignmentExpression(_ s: String) -> Bool {
        guard s.contains("=") else { return false }
        guard let lhs = s.split(separator: "=", maxSplits: 1).first else { return false }
        let name = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = name.first, first.isLetter else { return false }
        // Allow letters, digits, underscore and the function parenthesis `(...)`.
        let allowed = CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "_()"))
        return !name.isEmpty && name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    // MARK: Helpers

    private static func trimmed(_ value: String?, max: Int) -> String? {
        guard let value else { return nil }
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return String(t.prefix(max))
    }
}

// MARK: - 取消辅助

extension LocalAssistantService {
    /// Throws `.cancelled` if the surrounding task has been cancelled.
    func checkCancellation() throws {
        try Task.checkCancellation()
    }
}
