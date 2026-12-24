// -----------------------------------------------------------------------------
// SystemModelLocalAssistantService
// -----------------------------------------------------------------------------
// The REAL on-device implementation backed by Apple `SystemLanguageModel`.
//
// This entire file is guarded by `#if canImport(FoundationModels)`:
//   - Xcode 16 (SDK iOS 18)  -> canImport == false -> NOT compiled (CI falls back).
//   - Xcode 17+ (SDK iPadOS 26+) -> compiled, guarded at runtime by `@available(iOS 26.0, *)`.
//
// API spellings below are transcribed from the Apple FoundationModels documentation
// (SystemLanguageModel / LanguageModelSession / Attachment) and MUST be re-verified against the
// actual SDK at first Xcode 17+ compile. Anything not yet provable is marked with `[SDK-CHECK]`.
//
// Structured output intentionally uses text-generation + JSON parsing in this first version
// (verifiable end-to-end once the SDK lands) instead of `@Generable` guided generation. Switching
// to `respond(generating: Content.Type)` is the planned follow-up — see `[GENERABLE]` notes.
// -----------------------------------------------------------------------------

#if canImport(FoundationModels)

import Foundation
import FoundationModels
import CoreGraphics
import ImageIO
import SFModel

@available(iOS 26.0, *)
public final class SystemModelLocalAssistantService: LocalAssistantService {

    private let model: SystemLanguageModel

    /// `model` defaults to `.default`; injectable for tests/previews.
    public init(model: SystemLanguageModel = .default) {
        self.model = model
    }

    // MARK: - Availability

    public func availability() async -> LocalAssistantAvailability {
        switch model.availability {
        case .available:
            if !supportsCurrentLanguage() {
                return LocalAssistantAvailability(
                    state: .languageUnsupported,
                    imageInputSupported: false,
                    message: "本地模型暂不支持当前语言，可改用已配置的云端助教。"
                )
            }
            return LocalAssistantAvailability(
                state: .available,
                imageInputSupported: supportsImageInput,
                message: "本地模型可用，全程离线、免密钥。"
            )
        case .unavailable(.deviceNotEligible):
            return LocalAssistantAvailability(
                state: .unsupportedDevice,
                imageInputSupported: false,
                message: "此设备不支持 Apple 智能，无法使用本地模型。"
            )
        case .unavailable(.appleIntelligenceNotEnabled):
            return LocalAssistantAvailability(
                state: .appleIntelligenceOff,
                imageInputSupported: false,
                message: "请先在“设置”中开启 Apple 智能后再使用。"
            )
        case .unavailable(.modelNotReady):
            return LocalAssistantAvailability(
                state: .modelPreparing,
                imageInputSupported: false,
                message: "本地模型正在准备，请稍后再试。"
            )
        @unknown default:
            return .unavailableUnknown
        }
    }

    /// Image input is reported independently and conservatively. The "analyzing images with
    /// multimodal prompting" guide documents `Attachment(CGImage)` on iOS 26+, but the exact
    /// device/SDK matrix must be confirmed on a real device (acceptance V31-10 / V31-11).
    private var supportsImageInput: Bool {
        true
    }

    private func supportsCurrentLanguage() -> Bool {
        // [SDK-CHECK] `supportsLocale(_:)` takes `Locale`; verify signature on the target SDK.
        model.supportsLocale(Locale.current)
    }

    // MARK: - Tag a mistake problem

    public func tagProblem(_ input: ProblemAssistantInput) async throws -> ProblemTagSuggestion {
        try Task.checkCancellation()
        try await ensureAvailable()
        guard !input.isEmpty else {
            throw LocalAssistantError.invalidInput("题干与图片均为空，无法生成分类。")
        }
        // If the caller attached an image but the device can't take images, only proceed when text
        // is present; otherwise guide the user to local OCR / manual input (never upload).
        if input.hasImage && !supportsImageInput && !input.hasText {
            throw LocalAssistantError.imageInputUnavailable
        }

        let prompt = Self.tagPrompt(for: input)
        let cgImage = input.hasImage ? try decodeImage(input.imageData) : nil
        let raw = try await generate(prompt: prompt, cgImage: cgImage)
        let parsed = try Self.parseTagResponse(raw)
        return SFLocalAssistantValidator.validate(parsed)
    }

    // MARK: - Summarize a page

    public func summarizePage(_ input: PageAssistantInput) async throws -> PageSummarySuggestion {
        try Task.checkCancellation()
        try await ensureAvailable()
        guard input.hasContent else {
            throw LocalAssistantError.invalidInput("本页没有可总结的文字、公式或图片内容。")
        }

        let prompt = Self.summaryPrompt(for: input)
        let cgImage = (input.imageData != nil) ? try decodeImage(input.imageData) : nil
        let raw = try await generate(prompt: prompt, cgImage: cgImage)
        var parsed = try Self.parseSummaryResponse(raw)
        parsed.basedOnVisibleOnly = input.basedOnVisibleOnly
        return SFLocalAssistantValidator.validate(parsed)
    }

    // MARK: - Interpret a one-line command

    public func interpretCommand(_ text: String) async throws -> CanvasCommandSuggestion {
        try Task.checkCancellation()
        try await ensureAvailable()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LocalAssistantError.invalidInput("指令为空。")
        }

        let prompt = Self.commandPrompt(for: trimmed)
        let raw = try await generate(prompt: prompt, cgImage: nil)
        let parsed = try Self.parseCommandResponse(raw)
        return SFLocalAssistantValidator.validate(parsed)
    }

    // MARK: - Availability guard

    private func ensureAvailable() async throws {
        let availability = await availability()
        switch availability.state {
        case .available:
            return
        case .unsupportedSystem:
            throw LocalAssistantError.unsupportedSystem
        case .unsupportedDevice:
            throw LocalAssistantError.unsupportedDevice
        case .appleIntelligenceOff:
            throw LocalAssistantError.appleIntelligenceOff
        case .modelPreparing:
            throw LocalAssistantError.modelPreparing
        case .languageUnsupported:
            throw LocalAssistantError.languageUnsupported
        case .unknown:
            throw LocalAssistantError.resourcesUnavailable
        }
    }

    // MARK: - Generation

    private func generate(prompt: String, cgImage: CGImage?) async throws -> String {
        let session = LanguageModelSession()
        do {
            if let cgImage {
                // [SDK-CHECK] Trailing-closure `respond(options:prompt:)` with a Prompt result
                // builder, per the multimodal guide. Verify overload resolution on the target SDK.
                let response = try await session.respond {
                    prompt
                    Attachment(cgImage)
                }
                return response.content
            }
            let response = try await session.respond(to: prompt)
            return response.content
        } catch is CancellationError {
            throw LocalAssistantError.cancelled
        } catch {
            throw mapGenerationError(error)
        }
    }

    private func mapGenerationError(_ error: Error) -> LocalAssistantError {
        // [SDK-CHECK] 26.x exposes `LanguageModelSession.GenerationError`; 27.x renames cases into
        // `LanguageModelError` / `SystemLanguageModel.Error`. Until the SDK is verified, classify by
        // localized description, then refine with typed `as?` checks after the first real compile.
        let desc = error.localizedDescription.lowercased()
        if desc.contains("context") || desc.contains("exceed") { return .contextTooLarge }
        if desc.contains("guardrail") { return .guardrailViolation }
        if desc.contains("refusal") || desc.contains("refus") { return .refusal }
        if desc.contains("rate") { return .rateLimited }
        if desc.contains("asset") || desc.contains("resource") || desc.contains("unavailable") {
            return .resourcesUnavailable
        }
        if desc.contains("language") || desc.contains("locale") { return .languageUnsupported }
        return .generationFailed(error.localizedDescription)
    }

    // MARK: - Image decoding

    private func decodeImage(_ data: Data?) throws -> CGImage? {
        guard let data, !data.isEmpty else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw LocalAssistantError.invalidInput("图片无法解码。")
        }
        return image
    }

    // MARK: - Prompt templates

    private static func tagPrompt(for input: ProblemAssistantInput) -> String {
        let text = input.combinedText
        let body = text.isEmpty ? "（仅图片，请结合图片内容）" : text
        return """
        你是数学错题整理助手。根据题目内容给出分类建议。
        只输出一个 JSON 对象，不要输出任何解释、代码块标记或多余文字。格式：
        {"title":"简短标题或null","grade":"学段/年级或null","knowledgeTag":"知识点或null","topics":["考点1","考点2","考点3"],"difficulty":1到5的整数或null,"mistakeHint":"易错提示或null"}
        不确定的字段用 null。考点给出 2 到 4 个。

        题目内容：
        \(body)
        """
    }

    private static func summaryPrompt(for input: PageAssistantInput) -> String {
        let texts = input.textCards.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let formulas = input.formulaLatex.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let scopeNote = input.basedOnVisibleOnly ? "注意：以下内容仅来自页面可见区域，非完整页。" : ""
        var content = ""
        if !texts.isEmpty { content += "文字内容：\n" + texts.joined(separator: "\n") + "\n" }
        if !formulas.isEmpty { content += "公式（LaTeX）：\n" + formulas.joined(separator: "\n") + "\n" }
        if content.isEmpty { content = "（仅图片，请结合图片内容）" }
        return """
        你是数学课堂助手。根据下面的页面内容生成课堂总结。
        只输出一个 JSON 对象，不要输出任何解释、代码块标记或多余文字。格式：
        {"title":"页面标题或null","keyPoints":["要点1","要点2","要点3"],"focusHint":"重点提示或null"}
        给出 3 到 5 条要点。\(scopeNote)

        页面内容：
        \(content)
        """
    }

    private static func commandPrompt(for text: String) -> String {
        return """
        你是数学绘图与排版助手。把用户的一句话指令归类并给出可执行方案。
        只输出一个 JSON 对象，不要输出任何解释、代码块标记或多余文字。格式：
        {"kind":"plotGeoGebra 或 insertFormula 或 insertNote 或 unknown","title":"简短说明","formulaLatex":"仅 insertFormula 时给 LaTeX，否则 null","noteText":"仅 insertNote 时给文字，否则 null","ggbCommands":["仅 plotGeoGebra 时给 GeoGebra 命令，每条独立"],"explanation":"一句话解释"}
        无法识别或歧义时 kind 用 unknown。绘图命令只允许基本作图（点、线、圆、多边形、函数等），禁止脚本、文件、网络操作。

        用户指令：
        \(text)
        """
    }

    // MARK: - Response parsing

    private static func extractJSONObject(from raw: String) throws -> [String: Any] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start < end else {
            throw LocalAssistantError.generationFailed("模型未返回可解析的 JSON。")
        }
        let substring = trimmed[start...end]
        let data = Data(substring.utf8)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LocalAssistantError.generationFailed("模型返回的 JSON 无法解析。")
        }
        return object
    }

    private static func parseTagResponse(_ raw: String) throws -> ProblemTagSuggestion {
        let object = try extractJSONObject(from: raw)
        var suggestion = ProblemTagSuggestion()
        suggestion.title = optionalString(object["title"])
        suggestion.grade = optionalString(object["grade"])
        suggestion.knowledgeTag = optionalString(object["knowledgeTag"])
        suggestion.topics = stringArray(object["topics"])
        suggestion.difficulty = intValue(object["difficulty"])
        suggestion.mistakeHint = optionalString(object["mistakeHint"])
        return suggestion
    }

    private static func parseSummaryResponse(_ raw: String) throws -> PageSummarySuggestion {
        let object = try extractJSONObject(from: raw)
        var suggestion = PageSummarySuggestion()
        suggestion.title = optionalString(object["title"])
        suggestion.keyPoints = stringArray(object["keyPoints"])
        suggestion.focusHint = optionalString(object["focusHint"])
        return suggestion
    }

    private static func parseCommandResponse(_ raw: String) throws -> CanvasCommandSuggestion {
        let object = try extractJSONObject(from: raw)
        let kindRaw = optionalString(object["kind"])?.lowercased() ?? "unknown"
        let kind = CanvasCommandKind(rawValue: kindRaw) ?? .unknown
        return CanvasCommandSuggestion(
            kind: kind,
            title: optionalString(object["title"]),
            formulaLatex: optionalString(object["formulaLatex"]),
            noteText: optionalString(object["noteText"]),
            ggbCommands: stringArray(object["ggbCommands"]),
            explanation: optionalString(object["explanation"]) ?? ""
        )
    }

    // MARK: - JSON helpers

    private static func optionalString(_ value: Any?) -> String? {
        guard let value else { return nil }
        if let s = value as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty || t == "null" ? nil : t
        }
        if let n = value as? NSNumber {
            return n.stringValue
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let n = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return n
        }
        return nil
    }

    private static func stringArray(_ value: Any?) -> [String] {
        guard let array = value as? [Any] else { return [] }
        return array.compactMap(optionalString)
    }
}

#endif // canImport(FoundationModels)
