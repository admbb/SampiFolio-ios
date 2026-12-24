import Foundation
import SFModel

// MARK: - 降级实现

/// Fallback assistant for iPadOS 16 and SDKs without the FoundationModels module.
///
/// It never touches the model and never crashes: `availability()` reports `.unsupportedSystem` and
/// every request throws `.unsupportedSystem`. The App layer shows a clear downgrade state (and keeps
/// the existing cloud tutor fully functional).
public final class UnsupportedLocalAssistantService: LocalAssistantService {
    public init() {}

    public func availability() async -> LocalAssistantAvailability {
        .unsupportedSystem
    }

    public func tagProblem(_ input: ProblemAssistantInput) async throws -> ProblemTagSuggestion {
        try Task.checkCancellation()
        throw LocalAssistantError.unsupportedSystem
    }

    public func summarizePage(_ input: PageAssistantInput) async throws -> PageSummarySuggestion {
        try Task.checkCancellation()
        throw LocalAssistantError.unsupportedSystem
    }

    public func interpretCommand(_ text: String) async throws -> CanvasCommandSuggestion {
        try Task.checkCancellation()
        throw LocalAssistantError.unsupportedSystem
    }
}

// MARK: - 可注入 Fake（测试 / 预览）

/// Injectable fake for unit tests, UI previews, and the interactive prototype.
///
/// Callers configure canned availability and per-method results; the fake also records call counts
/// and the last input so tests can assert invocation behavior without any real model.
public final class SFFakeLocalAssistantService: LocalAssistantService {
    public var availabilityResult: LocalAssistantAvailability
    public var tagResult: Result<ProblemTagSuggestion, Error>
    public var summaryResult: Result<PageSummarySuggestion, Error>
    public var commandResult: Result<CanvasCommandSuggestion, Error>

    public private(set) var tagCallCount = 0
    public private(set) var summaryCallCount = 0
    public private(set) var commandCallCount = 0
    public private(set) var lastTagInput: ProblemAssistantInput?
    public private(set) var lastSummaryInput: PageAssistantInput?
    public private(set) var lastCommandText: String?

    public init(
        availabilityResult: LocalAssistantAvailability = .unsupportedSystem,
        tagResult: Result<ProblemTagSuggestion, Error> = .failure(LocalAssistantError.unsupportedSystem),
        summaryResult: Result<PageSummarySuggestion, Error> = .failure(LocalAssistantError.unsupportedSystem),
        commandResult: Result<CanvasCommandSuggestion, Error> = .failure(LocalAssistantError.unsupportedSystem)
    ) {
        self.availabilityResult = availabilityResult
        self.tagResult = tagResult
        self.summaryResult = summaryResult
        self.commandResult = commandResult
    }

    public func availability() async -> LocalAssistantAvailability {
        availabilityResult
    }

    public func tagProblem(_ input: ProblemAssistantInput) async throws -> ProblemTagSuggestion {
        try Task.checkCancellation()
        tagCallCount += 1
        lastTagInput = input
        return try tagResult.get()
    }

    public func summarizePage(_ input: PageAssistantInput) async throws -> PageSummarySuggestion {
        try Task.checkCancellation()
        summaryCallCount += 1
        lastSummaryInput = input
        return try summaryResult.get()
    }

    public func interpretCommand(_ text: String) async throws -> CanvasCommandSuggestion {
        try Task.checkCancellation()
        commandCallCount += 1
        lastCommandText = text
        return try commandResult.get()
    }
}
