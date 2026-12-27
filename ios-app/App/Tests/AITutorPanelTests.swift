import XCTest
import UIKit
import SFModel
@testable import SFAIFeature

@MainActor
final class AITutorPanelTests: XCTestCase {
    private func textView(_ label: String, in view: UIView) -> UITextView? {
        if let text = view as? UITextView, text.accessibilityLabel == label { return text }
        for child in view.subviews {
            if let text = textView(label, in: child) { return text }
        }
        return nil
    }

    func testFirstDeltaVisibleAndCancellationFlushesBufferedText() throws {
        let tutor = AITutorViewController()
        tutor.workspaceID = UUID().uuidString
        defer { AssistantConversation.removeSession(for: tutor.workspaceID) }
        tutor.updateAttachmentSource(image: UIImage(), label: "选区")
        tutor.cancelPendingRequest()
        XCTAssertFalse(tutor.isViewLoaded)
        let id = tutor.beginPromptSubmission("提问")
        let answer = try XCTUnwrap(textView("助教回答", in: tutor.view))
        tutor.receiveDelta("首段", id: id)
        XCTAssertFalse(answer.isHidden)
        XCTAssertEqual(answer.text, "首段")
        XCTAssertFalse(tutor.responseModeControlForTesting.isEnabled)
        tutor.receiveDelta("🧮", id: id)
        tutor.cancelPendingRequest()
        tutor.receiveDelta("迟到", id: id)
        tutor.finishSubmission(id: id, provider: "p", error: nil)
        XCTAssertEqual(answer.text, "首段🧮")
        XCTAssertTrue(tutor.responseModeControlForTesting.isEnabled)
        XCTAssertTrue(AssistantConversation.session(for: tutor.workspaceID).messages.isEmpty)
    }

    func testWorkspaceChangeInvalidatesOldCallbacksAndClearsDraftAndImage() throws {
        let old = UUID().uuidString
        let new = UUID().uuidString
        defer {
            AssistantConversation.removeSession(for: old)
            AssistantConversation.removeSession(for: new)
        }
        let tutor = AITutorViewController()
        tutor.workspaceID = old
        let id = tutor.beginPromptSubmission("旧问题")
        tutor.appendOrPrefillPrompt("旧草稿", focus: false)
        tutor.attachedSnapshot = UIImage()
        tutor.receiveDelta("旧内容", id: id)
        tutor.workspaceID = new
        tutor.receiveDelta("迟到", id: id)
        tutor.finishSubmission(id: id, provider: "p", error: nil)
        XCTAssertNil(tutor.attachedSnapshot)
        XCTAssertEqual(try XCTUnwrap(textView("输入问题", in: tutor.view)).text, "")
        XCTAssertEqual(try XCTUnwrap(textView("助教回答", in: tutor.view)).text, "")
        XCTAssertFalse(tutor.emptyStateViewForTesting.isHidden)
        XCTAssertTrue(AssistantConversation.session(for: new).messages.isEmpty)
    }

    func testFailureRestoresDraftAndDuplicateCompletionCannotCommit() throws {
        let tutor = AITutorViewController()
        tutor.workspaceID = UUID().uuidString
        defer { AssistantConversation.removeSession(for: tutor.workspaceID) }
        let first = tutor.beginPromptSubmission("重试")
        tutor.finishSubmission(id: first, provider: "p", error: URLError(.timedOut))
        XCTAssertEqual(try XCTUnwrap(textView("输入问题", in: tutor.view)).text, "重试")
        let second = tutor.beginPromptSubmission("新问题")
        tutor.receiveDelta("旧内容", id: first)
        tutor.finishSubmission(id: first, provider: "p", error: nil)
        tutor.receiveDelta("新回答", id: second)
        tutor.finishSubmission(id: second, provider: "p", error: nil)
        tutor.finishSubmission(id: second, provider: "p", error: nil)
        let session = AssistantConversation.session(for: tutor.workspaceID)
        XCTAssertEqual(session.messages.map(\.text), ["新问题", "新回答"])
        XCTAssertEqual(session.latestAnswer, "新回答")
    }

    func testSessionCallbackCanReenterAndHistoryIgnoresIncompleteOrMismatchedPairs() {
        let id = UUID().uuidString
        let session = AssistantConversation.session(for: id)
        session.messages = [
            .init(isUser: true, text: "q", provider: "a", complete: true),
            .init(isUser: false, text: "a", provider: "b", complete: true),
            .init(isUser: true, text: "q", provider: "b", complete: false),
            .init(isUser: false, text: "a", provider: "b", complete: true),
            .init(isUser: true, text: "yes", provider: "b", complete: true),
            .init(isUser: false, text: "ok", provider: "b", complete: true)
        ]
        XCTAssertEqual(session.historyPayload(for: "b").compactMap { $0["content"] }, ["yes", "ok"])
        XCTAssertTrue(session.historyPayload(for: "b", maxTurns: -1).isEmpty)
        var replacement: AssistantConversation?
        session.onUpdated = { replacement = AssistantConversation.session(for: id) }
        AssistantConversation.removeSession(for: id)
        XCTAssertNotNil(replacement)
        XCTAssertTrue(replacement !== session)
        AssistantConversation.removeSession(for: id)
    }

    func testFallbackCanScrollLongFormulaCardsAndPreservesTrailingProse() throws {
        XCTAssertEqual(SFMarkdownParser.parseBlocks("$$x$$ 因此\n下一步"),
                       [.displayMath("x"), .paragraph("因此\n下一步")])
        XCTAssertEqual(SFMarkdownParser.parseBlocks("\\[\nx\n\\]。"),
                       [.displayMath("x"), .paragraph("。")])
        XCTAssertEqual(SFMarkdownParser.parseBlocks("$$x\n未闭合"), [.paragraph("$$x\n未闭合")])
        let view = MarkdownBlockStackView(frame: CGRect(x: 0, y: 0, width: 280, height: 100))
        view.render(markdown: String(repeating: "$$x^2$$\n", count: 6))
        view.layoutIfNeeded()
        let scroll = try XCTUnwrap(view.subviews.first { $0.accessibilityIdentifier == "ai.markdownScroll" } as? UIScrollView)
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        XCTAssertEqual(scroll.contentSize.width, scroll.bounds.width, accuracy: 0.5)
    }
}
