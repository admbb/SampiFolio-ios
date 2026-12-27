import XCTest
import UIKit
import SFModel
@testable import SFAIFeature

/// Unit tests for the V31 on-device assistant foundation: output validation, the unsupported
/// fallback, and the injectable fake. These run on the CI SDK (no FoundationModels required).
final class SFLocalAssistantTests: XCTestCase {

    // MARK: - Output validation: problem tag

    func testTagValidationClampsDifficulty() {
        let raw = ProblemTagSuggestion(difficulty: 99)
        let out = SFLocalAssistantValidator.validate(raw)
        XCTAssertEqual(out.difficulty, 5)
    }

    func testTagValidationCapsTopics() {
        let raw = ProblemTagSuggestion(topics: ["一", "二", "三", "四", "五", "六"])
        let out = SFLocalAssistantValidator.validate(raw)
        XCTAssertLessThanOrEqual(out.topics.count, SFLocalAssistantValidator.maxTopics)
        XCTAssertEqual(out.topics, ["一", "二", "三", "四"])
    }

    func testTagValidationTrimsAndDeduplicatesTopics() {
        let raw = ProblemTagSuggestion(topics: [" 函数 ", "函数", "  ", "导数"])
        let out = SFLocalAssistantValidator.validate(raw)
        XCTAssertEqual(out.topics, ["函数", "导数"])
    }

    func testTagValidationTrimsOverlongTitle() {
        let raw = ProblemTagSuggestion(title: String(repeating: "题", count: 500))
        let out = SFLocalAssistantValidator.validate(raw)
        XCTAssertEqual(out.title?.count, SFLocalAssistantValidator.maxTitleLength)
    }

    // MARK: - Output validation: page summary

    func testSummaryValidationCapsKeyPoints() {
        let raw = PageSummarySuggestion(keyPoints: ["1", "2", "3", "4", "5", "6", "7"])
        let out = SFLocalAssistantValidator.validate(raw)
        XCTAssertLessThanOrEqual(out.keyPoints.count, SFLocalAssistantValidator.maxKeyPoints)
    }

    // MARK: - Output validation: GeoGebra command whitelist

    func testGeoGebraCommandAllowsBasicPlotCommands() {
        XCTAssertTrue(SFLocalAssistantValidator.isAllowedGeoGebraCommand("f(x) = x^2"))
        XCTAssertTrue(SFLocalAssistantValidator.isAllowedGeoGebraCommand("Circle((0, 0), 1)"))
        XCTAssertTrue(SFLocalAssistantValidator.isAllowedGeoGebraCommand("A = (1, 2)"))
        XCTAssertTrue(SFLocalAssistantValidator.isAllowedGeoGebraCommand("Segment(A, B)"))
    }

    func testGeoGebraCommandRejectsScriptsAndNetwork() {
        XCTAssertFalse(SFLocalAssistantValidator.isAllowedGeoGebraCommand("Delete(f)"))
        XCTAssertFalse(SFLocalAssistantValidator.isAllowedGeoGebraCommand("Import(\"http://evil\")"))
        XCTAssertFalse(SFLocalAssistantValidator.isAllowedGeoGebraCommand("eval(\"alert(1)\")"))
        XCTAssertFalse(SFLocalAssistantValidator.isAllowedGeoGebraCommand("Reset()"))
        XCTAssertFalse(SFLocalAssistantValidator.isAllowedGeoGebraCommand("f(x)=<script>"))
    }

    func testGeoGebraValidatesNestedCallsAndSingleStatements() {
        for command in ["Circle(A,1)\nZoomIn(2)", "A = UnknownCommand[1]", "Point(A);Point(B)",
                        "Line(A, B", "A=", "=x", "A = (1,2))", "Circle(A,RunClickScript(B))"] {
            XCTAssertFalse(SFLocalAssistantValidator.isAllowedGeoGebraCommand(command), command)
        }
        for command in ["f(x)=sin(x)+sqrt(x)", "Circle(Midpoint(A,B),2)", "Text(\"(A)\", A)"] {
            XCTAssertTrue(SFLocalAssistantValidator.isAllowedGeoGebraCommand(command), command)
        }
    }

    func testGeoGebraCommandRejectsOverlong() {
        let long = String(repeating: "a", count: SFLocalAssistantValidator.maxGGBCommandLength + 1)
        XCTAssertFalse(SFLocalAssistantValidator.isAllowedGeoGebraCommand(long))
    }

    func testCommandValidationDropsForbiddenCommands() {
        let raw = CanvasCommandSuggestion(
            kind: .plotGeoGebra,
            ggbCommands: ["f(x)=x^2", "Delete(f)", "Circle((0,0),1)"]
        )
        let out = SFLocalAssistantValidator.validate(raw)
        XCTAssertEqual(out.ggbCommands, ["f(x)=x^2", "Circle((0,0),1)"])
    }

    func testLocalSummaryUsesAvailableTextButRejectsImageOnly() throws {
        let mixed = PageAssistantInput(notebookID: "n", pageID: "p", textCards: ["三角形"],
                                       formulaLatex: ["a+b"], imageData: Data([1]), scope: .visibleArea)
        let prompt = try SFLocalAssistantText.summaryPrompt(for: mixed)
        XCTAssertTrue(prompt.contains("三角形"))
        XCTAssertTrue(prompt.contains("a+b"))
        XCTAssertTrue(prompt.contains("可见区域"))
        let imageOnly = PageAssistantInput(notebookID: "n", pageID: "p", textCards: [" "], imageData: Data([1]))
        XCTAssertThrowsError(try SFLocalAssistantText.summaryPrompt(for: imageOnly)) { error in
            XCTAssertEqual(error as? LocalAssistantError, .imageInputUnavailable)
        }
    }

    func testLocalJSONRecognizesCamelCaseCommandsAndStillAppliesWhitelist() throws {
        for kind in CanvasCommandKind.allCases {
            let response = "输出\n{\"kind\":\"\(kind.rawValue)\",\"ggbCommands\":[\"A=(1,2)\",\"Delete(f)\"]}"
            let command = try SFLocalAssistantResponse.parseCommandResponse(response)
            XCTAssertEqual(command.kind, kind)
            if kind == .plotGeoGebra {
                XCTAssertEqual(SFLocalAssistantValidator.validate(command).ggbCommands, ["A=(1,2)"])
            }
        }
        let unknown = try SFLocalAssistantResponse.parseCommandResponse(#"{"kind":"unrecognized"}"#)
        XCTAssertEqual(unknown.kind, .unknown)
        XCTAssertThrowsError(try SFLocalAssistantResponse.parseCommandResponse("{"))
    }

    func testLocalJSONIgnoresNullBooleanAndNonStringSuggestions() throws {
        let tag = try SFLocalAssistantResponse.parseTagResponse(
            #"{"difficulty":true,"title":null,"topics":[" 代数 ",false,42,null,"null"]}"#
        )
        XCTAssertNil(tag.difficulty)
        XCTAssertNil(tag.title)
        XCTAssertEqual(tag.topics, ["代数"])
        let summary = try SFLocalAssistantResponse.parseSummaryResponse(
            #"{"keyPoints":["结论",null,3],"title":"  复习  "}"#
        )
        XCTAssertEqual(summary.keyPoints, ["结论"])
        XCTAssertEqual(summary.title, "复习")
        XCTAssertThrowsError(try SFLocalAssistantResponse.parseSummaryResponse("无法解析"))
    }

    // MARK: - Unsupported fallback

    func testUnsupportedServiceReportsUnsupported() async {
        let service = UnsupportedLocalAssistantService()
        let availability = await service.availability()
        XCTAssertEqual(availability.state, .unsupportedSystem)
        XCTAssertFalse(availability.imageInputSupported)
    }

    func testUnsupportedServiceThrowsOnRequest() async {
        let service = UnsupportedLocalAssistantService()
        do {
            _ = try await service.interpretCommand("画二次函数")
            XCTFail("expected unsupportedSystem error")
        } catch let error as LocalAssistantError {
            XCTAssertEqual(error, .unsupportedSystem)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    // MARK: - Injectable fake

    func testFakeServiceReturnsConfiguredAvailability() async {
        let availability = LocalAssistantAvailability(
            state: .available, imageInputSupported: true, message: "可用"
        )
        let fake = SFFakeLocalAssistantService(availabilityResult: availability)
        let result = await fake.availability()
        XCTAssertEqual(result.state, .available)
        XCTAssertTrue(result.imageInputSupported)
    }

    func testFakeServiceReturnsConfiguredTagResultAndRecordsInput() async throws {
        let suggestion = ProblemTagSuggestion(title: "二次函数", difficulty: 3)
        let fake = SFFakeLocalAssistantService(tagResult: .success(suggestion))

        let input = ProblemAssistantInput(
            problemID: "p1", notebookID: "nb1", title: "求顶点", ocrText: nil
        )
        let result = try await fake.tagProblem(input)

        XCTAssertEqual(result.title, "二次函数")
        XCTAssertEqual(fake.tagCallCount, 1)
        XCTAssertEqual(fake.lastTagInput?.problemID, "p1")
        XCTAssertEqual(fake.lastTagInput?.notebookID, "nb1")
    }

    func testFakeServicePropagatesFailure() async {
        let fake = SFFakeLocalAssistantService(
            commandResult: .failure(LocalAssistantError.contextTooLarge)
        )
        do {
            _ = try await fake.interpretCommand("画图")
            XCTFail("expected contextTooLarge")
        } catch let error as LocalAssistantError {
            XCTAssertEqual(error, .contextTooLarge)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    // MARK: - Input helpers

    func testProblemInputCombinesTextInStableOrder() {
        let input = ProblemAssistantInput(
            problemID: "p", notebookID: "nb",
            title: "求顶点", latex: "y=x^2", ocrText: "二次函数"
        )
        XCTAssertTrue(input.hasText)
        XCTAssertEqual(input.combinedText, "求顶点\ny=x^2\n二次函数")
        XCTAssertFalse(input.isEmpty)
    }

    func testProblemInputEmptyWithoutTextOrImage() {
        let input = ProblemAssistantInput(problemID: "p", notebookID: "nb")
        XCTAssertTrue(input.isEmpty)
        XCTAssertFalse(input.hasText)
        XCTAssertFalse(input.hasImage)
    }

    // MARK: - P3-02: Per-workspace AI conversation isolation

    @MainActor
    func testAssistantConversationIsolation() {
        defer { AssistantConversation.resetAllSessions() }
        AssistantConversation.resetAllSessions()

        let sessionA = AssistantConversation.session(for: "workspace-A")
        let sessionB = AssistantConversation.session(for: "workspace-B")
        XCTAssertTrue(sessionA !== sessionB)
        XCTAssertTrue(AssistantConversation.session(for: "default") === AssistantConversation.shared)

        sessionA.latestAnswer = "Answer for A"
        sessionA.messages.append(SFAIChatMessage(isUser: true, text: "Q-A", provider: "pA", complete: true))

        // Opening AI Tutor in workspace B must not restore A's latest answer.
        let tutorB = AITutorViewController()
        tutorB.isEmbedded = true
        tutorB.workspaceID = "workspace-B"
        tutorB.loadViewIfNeeded()
        XCTAssertEqual(sessionB.latestAnswer, "")
        XCTAssertTrue(sessionB.messages.isEmpty)

        // Clearing B must not wipe A's history or latest answer.
        sessionB.latestAnswer = "Answer for B"
        sessionB.clear()
        XCTAssertEqual(sessionA.latestAnswer, "Answer for A")
        XCTAssertEqual(sessionA.messages.count, 1)
    }
}
