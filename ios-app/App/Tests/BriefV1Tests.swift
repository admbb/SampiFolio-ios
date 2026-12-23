import XCTest
import UIKit
import SFUIKitDesign
import SFModel
@testable import SFStorage
import SFNotebookFeature
@testable import SampiFolioApp

@MainActor
final class BriefV1Tests: XCTestCase {
    // MARK: - AC-02: Brand Blue Tokens & Ink Palette Unchanged
    func testBrandBlueTokensAndPreservedInkPalette() {
        let light = UITraitCollection(userInterfaceStyle: .light)
        let dark = UITraitCollection(userInterfaceStyle: .dark)

        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        SFDesignTokens.brandAccent.resolvedColor(with: light).getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, 0x00 / 255.0, accuracy: 0.01)
        XCTAssertEqual(g, 0x7A / 255.0, accuracy: 0.01)
        XCTAssertEqual(b, 0xFF / 255.0, accuracy: 0.01)

        SFDesignTokens.brandAccent.resolvedColor(with: dark).getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, 0x40 / 255.0, accuracy: 0.01)
        XCTAssertEqual(g, 0x9C / 255.0, accuracy: 0.01)
        XCTAssertEqual(b, 0xFF / 255.0, accuracy: 0.01)

        SFDesignTokens.primaryFill.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, 0x00 / 255.0, accuracy: 0.01)
        XCTAssertEqual(g, 0x5F / 255.0, accuracy: 0.01)
        XCTAssertEqual(b, 0xCC / 255.0, accuracy: 0.01)

        // Writing ink colors remain unchanged.
        XCTAssertEqual(SFDesignTokens.inkPalette.count, 6)
        XCTAssertEqual(SFDesignTokens.inkPalette.first, 0xFF0F172A)
    }

    // MARK: - AC-05: Legal & Illegal State Machine Transitions
    func testStateMachineTransitions() {
        let safe = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let rec = SFFloatingWindowRecord(mode: .expanded, lastExpandedFrame: CGRect(x: 200, y: 120, width: 360, height: 420))

        // Maximize saves preMaximizeFrame.
        let maxed = SFFloatingStateMachine.apply(.toggleMaximize(available: safe), to: rec).record
        XCTAssertTrue(maxed.isMaximized)
        XCTAssertEqual(maxed.preMaximizeFrame, rec.lastExpandedFrame)

        // Minimize while maximized preserves preMaximizeFrame.
        let tabbed = SFFloatingStateMachine.apply(.minimizeToTab(side: .left), to: maxed).record
        XCTAssertEqual(tabbed.mode, .tab)
        XCTAssertEqual(tabbed.dockSide, .left)
        XCTAssertEqual(tabbed.preMaximizeFrame, rec.lastExpandedFrame)

        // Illegal maximize while tabbed is a no-op.
        let illegalMax = SFFloatingStateMachine.apply(.toggleMaximize(available: safe), to: tabbed)
        XCTAssertFalse(illegalMax.changedMode)
        XCTAssertEqual(illegalMax.record, tabbed)

        // Cancel gesture leaves record untouched.
        let cancelled = SFFloatingStateMachine.apply(.cancelGesture, to: tabbed)
        XCTAssertFalse(cancelled.changedMode)
        XCTAssertEqual(cancelled.record, tabbed)

        // Expand then restore recovers preMaximizeFrame.
        let expanded = SFFloatingStateMachine.apply(.expand, to: tabbed).record
        XCTAssertEqual(expanded.mode, .expanded)
        let restored = SFFloatingStateMachine.apply(.toggleMaximize(available: safe), to: expanded).record
        XCTAssertFalse(restored.isMaximized)
        XCTAssertEqual(restored.lastExpandedFrame, rec.lastExpandedFrame)
    }

    // MARK: - AC-06: Exact 27/28/29pt Snap & 39/40/41pt Pull-Out Boundaries
    func testExactThresholdBoundaries() {
        let safe = CGRect(x: 0, y: 0, width: 1000, height: 700)
        XCTAssertEqual(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 27, y: 100, width: 200, height: 200), within: safe), .left)
        XCTAssertNil(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 28, y: 100, width: 200, height: 200), within: safe))
        XCTAssertNil(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 29, y: 100, width: 200, height: 200), within: safe))

        XCTAssertEqual(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 773, y: 100, width: 200, height: 200), within: safe), .right)
        XCTAssertNil(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 772, y: 100, width: 200, height: 200), within: safe))
        XCTAssertNil(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 771, y: 100, width: 200, height: 200), within: safe))

        XCTAssertFalse(SFFloatingStateMachine.shouldPullTabToBubble(inwardDelta: 39))
        XCTAssertFalse(SFFloatingStateMachine.shouldPullTabToBubble(inwardDelta: 40))
        XCTAssertTrue(SFFloatingStateMachine.shouldPullTabToBubble(inwardDelta: 41))
    }

    // MARK: - AC-07: Flick vs Slow Pull-Out Mutual Exclusion & Direction Lock
    func testFlickAndPullOutNeverCollide() {
        let safe = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let tab = SFFloatingWindowRecord(mode: .tab, dockSide: .right)

        // Vertical dominant movement >= 8pt locks to reorder, never expands.
        XCTAssertEqual(SFFloatingStateMachine.resolveTabPanAxis(current: .undecided, inwardDelta: 3, verticalDelta: 10), .verticalReorder)
        let reorder = SFFloatingStateMachine.apply(.tabPanEnded(lockedAxis: .verticalReorder, inwardTranslation: 0, inwardVelocity: 900, verticalCenter: 200, within: safe), to: tab)
        XCTAssertEqual(reorder.record.mode, .tab)

        // Once pull-out locked (>40pt), even high velocity goes to bubble, NEVER expand.
        let pulled = SFFloatingStateMachine.apply(.tabPanEnded(lockedAxis: .horizontalPullOut, inwardTranslation: 45, inwardVelocity: 900, verticalCenter: 200, within: safe), to: tab)
        XCTAssertEqual(pulled.record.mode, .bubble)

        // Fast inward flick without pull-out expands cleanly.
        let flicked = SFFloatingStateMachine.apply(.tabPanEnded(lockedAxis: .undecided, inwardTranslation: 18, inwardVelocity: 700, verticalCenter: 200, within: safe), to: tab)
        XCTAssertEqual(flicked.record.mode, .expanded)
    }

    // MARK: - AC-08: 100x Minimize / Restore Stability
    func testHundredMinimizeRestoreCycles() {
        let orig = CGRect(x: 160, y: 120, width: 380, height: 440)
        var rec = SFFloatingWindowRecord(mode: .expanded, lastExpandedFrame: orig)
        for i in 0..<100 {
            let minEvent: SFFloatingStateMachine.Event = (i % 2 == 0) ? .minimizeToTab(side: .right) : .minimizeToBubble(center: nil)
            rec = SFFloatingStateMachine.apply(minEvent, to: rec).record
            XCTAssertNotEqual(rec.mode, .expanded)
            rec = SFFloatingStateMachine.apply(.expand, to: rec).record
            XCTAssertEqual(rec.mode, .expanded)
            XCTAssertEqual(rec.lastExpandedFrame, orig)
        }
    }

    // MARK: - AC-09: Legacy Layout Migration & Extreme Coordinate Recovery
    func testLegacyMigrationAndNaNRecovery() {
        let safe = CGRect(x: 0, y: 0, width: 375, height: 320)
        let bad = SFFloatingWindowRecord.migratingLegacy(frame: CGRect(x: .nan, y: -.infinity, width: 9999, height: -50))
        let clamped = SFFloatingStateMachine.clampExpanded(bad.lastExpandedFrame, within: safe)
        XCTAssertTrue(SFFloatingWindowRecord.isValidFiniteRect(clamped))
        XCTAssertTrue(safe.contains(clamped))
    }

    // MARK: - AC-10 / AC-12 / AC-15: Tab Metrics, Overflow Grouping & Scene Isolation
    func testTabLayoutOverflowAndSceneIsolation() {
        XCTAssertEqual(SFFloatingThresholds.bubbleSize, 44)
        XCTAssertEqual(SFFloatingThresholds.tabProtrusion, 28)
        XCTAssertEqual(SFFloatingThresholds.tabSpacing, 8)

        let compactBand = CGRect(x: 0, y: 68, width: 320, height: 150)
        let res = SFFloatingTabLayout.layout(count: 6, side: .right, within: compactBand)
        XCTAssertNotNil(res.overflowGroupFrame)
        XCTAssertFalse(res.overflowIndices.isEmpty)
        XCTAssertEqual(res.slots.count + res.overflowIndices.count, 6)

        let ws1 = SFFloatingWindowID(workspaceId: "scene-A", kind: .calculator)
        let ws2 = SFFloatingWindowID(workspaceId: "scene-B", kind: .calculator)
        XCTAssertNotEqual(ws1.storageKey, ws2.storageKey)
        let multi1 = SFFloatingWindowID(workspaceId: "scene-A", kind: .refPDF, instanceKey: "a.pdf")
        let multi2 = SFFloatingWindowID(workspaceId: "scene-A", kind: .refPDF, instanceKey: "b.pdf")
        XCTAssertNotEqual(multi1.storageKey, multi2.storageKey)
    }

    // MARK: - AC-24: Async Task Provenance Guard
    func testAsyncTaskContextRejectsStaleTarget() {
        let rev = UUID()
        let ctx = SFAsyncTaskContext(workspaceId: "w1", notebookId: "nb1", pageId: "p1", requestId: UUID(), revision: rev)
        XCTAssertTrue(ctx.matches(workspaceId: "w1", notebookId: "nb1", pageId: "p1", revision: rev))
        XCTAssertFalse(ctx.matches(workspaceId: "w1", notebookId: "nb2", pageId: "p1"))
        XCTAssertFalse(ctx.matches(workspaceId: "w1", notebookId: "nb1", pageId: "p2"))
        XCTAssertFalse(ctx.matches(workspaceId: "w1", notebookId: "nb1", pageId: "p1", revision: UUID()))
    }

    // MARK: - AC-33: Safe Legacy Problem Migration & Backup
    func testLegacyProblemMigrationCreatesBackup() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sf-prob-mig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = NotebookLibraryStore(rootURL: tmp)
        let nbId = "legacy-book"
        let legacyURL = tmp.appendingPathComponent("problems-\(nbId).json")
        let legacyJSON = """
        [{"id":"p1","title":"求导","knowledgeTag":"导数","difficulty":4,"isMistake":true,"stage":"高中","pageIndex":2,"answerHint":"SECRET_HINT_999"}]
        """
        try Data(legacyJSON.utf8).write(to: legacyURL)

        let loaded = store.loadProblems(notebookId: nbId)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].answerHint, "SECRET_HINT_999")
        XCTAssertEqual(loaded[0].effectiveTags, ["导数"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyURL.path + ".v1.bak"))
    }

    // MARK: - AC-36 / AC-37: Handout PDF Pagination & Student Edition Answer Isolation
    func testHandoutPDFPaginationAndStudentEditionHidesAnswers() {
        let probs = (1...3).map { i in
            SFProblemMeta(
                id: "q\(i)",
                title: "测试题目 \(i)",
                knowledgeTag: "函数",
                difficulty: i,
                isMistake: i == 1,
                stage: .example,
                pageIndex: 0,
                answerHint: "HINT_SECRET_\(i)",
                answer: "ANSWER_SECRET_\(i)",
                solution: "SOLUTION_SECRET_\(i)"
            )
        }
        let studentData = HandoutPDFGenerator.generatePDF(
            problems: probs,
            imageLoader: { _ in nil },
            options: HandoutPDFGenerator.HandoutOptions(problemsPerPage: 2, isTeacherEdition: false, title: "随堂练习", includeSolutions: false)
        )
        XCTAssertGreaterThan(studentData.count, 500)
        guard let studentProvider = CGDataProvider(data: studentData as CFData),
              let studentDoc = CGPDFDocument(studentProvider) else {
            return XCTFail("Invalid student PDF")
        }
        XCTAssertEqual(studentDoc.numberOfPages, 2)
        let rawStudent = String(decoding: studentData, as: UTF8.self)
        for i in 1...3 {
            XCTAssertFalse(rawStudent.contains("ANSWER_SECRET_\(i)"))
            XCTAssertFalse(rawStudent.contains("SOLUTION_SECRET_\(i)"))
            XCTAssertFalse(rawStudent.contains("HINT_SECRET_\(i)"))
        }

        let teacherData = HandoutPDFGenerator.generatePDF(
            problems: probs,
            imageLoader: { _ in nil },
            options: HandoutPDFGenerator.HandoutOptions(problemsPerPage: 2, isTeacherEdition: true, title: "教师讲义", includeSolutions: true)
        )
        guard let teacherProvider = CGDataProvider(data: teacherData as CFData),
              let teacherDoc = CGPDFDocument(teacherProvider) else {
            return XCTFail("Invalid teacher PDF")
        }
        XCTAssertEqual(teacherDoc.numberOfPages, 2)
    }
}
