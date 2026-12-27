import UIKit
import XCTest
import SFModel
import SFNotebookFeature
import SFStorage

@MainActor
final class NotebookFeatureRegressionTests: XCTestCase {
    private func controls<T: UIView>(_ type: T.Type, in root: UIView) -> [T] {
        root.subviews.flatMap { child -> [T] in
            if let match = child as? T { return [match] }
            return controls(type, in: child)
        }
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func testPaperOpacityHonorsScopeAndMissingModeIsIgnored() throws {
        let panel = NotebookShelfViewController()
        var pages: [UInt8] = []
        var books: [UInt8] = []
        panel.onSelectPaper = { _, _, opacity in pages.append(opacity) }
        panel.onApplyWholeBook = { _, _, opacity in books.append(opacity) }
        panel.onSelectMode = { _ in XCTFail("No mode selected") }
        panel.loadViewIfNeeded()
        let segments = controls(UISegmentedControl.self, in: panel.view)
        let mode = try XCTUnwrap(segments.first { $0.titleForSegment(at: 0) == SFCanvasMode.a4Paged.displayName })
        mode.selectedSegmentIndex = UISegmentedControl.noSegment
        mode.sendActions(for: .valueChanged)
        let scope = try XCTUnwrap(segments.first { $0.titleForSegment(at: 0) == "仅当前页" })
        let slider = try XCTUnwrap(controls(UISlider.self, in: panel.view).first)
        slider.value = 32
        slider.sendActions(for: .valueChanged)
        scope.selectedSegmentIndex = 1
        scope.sendActions(for: .valueChanged)
        slider.value = 67
        slider.sendActions(for: .valueChanged)
        XCTAssertEqual(pages, [32])
        XCTAssertEqual(books, [67])
    }

    func testLargePageManagerLoadsOnlyCurrentWindowAndSparseBookmarks() throws {
        let panel = PageManagerSheetViewController()
        panel.pageCount = 50_001
        panel.currentPageIndex = 50_000
        panel.bookmarkedPages = [2, 50_000]
        var requests: [Int] = []
        panel.thumbnailProvider = { page, _ in requests.append(page) }
        panel.loadViewIfNeeded()
        XCTAssertEqual(requests, [50_000])
        requests.removeAll()
        let filter = try XCTUnwrap(controls(UISegmentedControl.self, in: panel.view).first {
            $0.titleForSegment(at: 1)?.hasPrefix("仅书签") == true
        })
        filter.selectedSegmentIndex = 1
        filter.sendActions(for: .valueChanged)
        XCTAssertEqual(requests, [2, 50_000])
    }

    func testBookmarkDuplicateAndFailedCallbacksCannotCommitNewerRequest() async throws {
        let panel = PageManagerSheetViewController()
        panel.pageCount = 2
        panel.bookmarkedPages = [-1, 1, 2]
        var callbacks: [(Bool) -> Void] = []
        panel.onSetBookmark = { page, desired, finish in
            XCTAssertEqual(page, 0)
            XCTAssertTrue(desired)
            callbacks.append(finish)
        }
        panel.loadViewIfNeeded()
        XCTAssertEqual(panel.bookmarkedPages, [1])
        func star() throws -> UIButton {
            try XCTUnwrap(controls(UIButton.self, in: panel.view).first { $0.accessibilityLabel == "为第 1 页添加书签" })
        }
        let first = try star()
        first.sendActions(for: .touchUpInside)
        XCTAssertFalse(first.isEnabled)
        let stale = try XCTUnwrap(callbacks.first)
        stale(false)
        await drainMainQueue()
        try star().sendActions(for: .touchUpInside)
        XCTAssertEqual(callbacks.count, 2)
        stale(true)
        await drainMainQueue()
        XCTAssertEqual(panel.bookmarkedPages, [1])
        XCTAssertFalse(try star().isEnabled)
        let finish = try XCTUnwrap(callbacks.last)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                finish(true)
                continuation.resume()
            }
        }
        await drainMainQueue()
        XCTAssertEqual(panel.bookmarkedPages, [0, 1])
    }

    func testProblemBankDropsStaleNotebookAndHidesTrashedProblems() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = NotebookLibraryStore(rootURL: root)
        let a = library.createNotebook(title: "A")
        let b = library.createNotebook(title: "B")
        for book in [a, b] {
            let problem = SFProblemMeta(id: "same-id", title: "Problem-\(book.title)", notebookId: book.id)
            XCTAssertTrue(library.saveProblems([problem], notebookId: book.id))
        }
        let panel = ProblemBankViewController()
        panel.library = library
        panel.notebookId = a.id
        panel.loadViewIfNeeded()
        panel.updateContext(notebook: b.id, page: 0)
        func hasLabel(_ text: String) -> Bool {
            controls(UILabel.self, in: panel.view).contains { $0.text == text }
        }
        func waitForLabel(_ text: String) async throws {
            let deadline = Date().addingTimeInterval(4)
            while !hasLabel(text), Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertTrue(hasLabel(text))
        }
        try await waitForLabel("Problem-B")
        XCTAssertFalse(hasLabel("Problem-A"))
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let trash = TrashStore(rootURL: root, defaults: defaults)
        _ = try trash.softDeleteNotebook(meta: b, library: library).get()
        panel.refreshLibrary()
        try await waitForLabel("暂无归档题目")
        XCTAssertFalse(hasLabel("Problem-B"))
    }

    func testWebDAVAccountChangesClearPasswordAndRejectInvalidScope() throws {
        let panel = WebDavSettingsViewController()
        panel.isDeltaSyncEnabledForBook = true
        panel.onDeltaSyncEnabledChanged = { _ in XCTFail("Invalid scope must not be committed") }
        panel.loadViewIfNeeded()
        let fields = controls(UITextField.self, in: panel.view)
        let user = try XCTUnwrap(fields.first { $0.accessibilityLabel == "WebDAV 用户名" })
        let pass = try XCTUnwrap(fields.first { $0.isSecureTextEntry })
        let address = try XCTUnwrap(fields.first { $0.accessibilityLabel == "WebDAV 服务器地址" })
        let toggle = try XCTUnwrap(controls(UISwitch.self, in: panel.view).first {
            $0.accessibilityLabel == "当前笔记本自动增量同步"
        })
        XCTAssertTrue(toggle.isOn)
        pass.text = "test-only"
        user.text = UUID().uuidString
        user.sendActions(for: .editingChanged)
        XCTAssertTrue((pass.text ?? "").isEmpty)
        XCTAssertFalse(toggle.isOn)
        address.text = "http://invalid.example/"
        address.sendActions(for: .editingChanged)
        panel.isDeltaSyncEnabledForBook = true
        toggle.isOn = false
        toggle.sendActions(for: .valueChanged)
        XCTAssertTrue(toggle.isOn)
        XCTAssertTrue(panel.isDeltaSyncEnabledForBook)
    }
}
