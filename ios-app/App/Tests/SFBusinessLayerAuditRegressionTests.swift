import XCTest
import UIKit
import SFModel
import SFStorage
import SFInkCanvas
import SFCalculatorFeature
import SFNotebookFeature
import CSampiFolioCore
@testable import SampiFolioApp

private final class AuditStubWebDavServer: WebDavTransport {
    let endpoint = URL(string: "https://dav.audit.local/sampifolio/")!
    private let lock = NSLock()
    private var files: [String: (data: Data, etag: String)] = [:]

    func checkReachability(username: String?, password: String?) async -> WebDavReachability {
        .reachable
    }

    func head(remotePath: String, username: String?, password: String?) async throws -> WebDavHeadResponse {
        lock.withLock {
            if let entry = files[remotePath] {
                return WebDavHeadResponse(exists: true, statusCode: 200, etag: entry.etag, contentLength: entry.data.count)
            }
            return WebDavHeadResponse(exists: false, statusCode: 404, etag: nil, contentLength: nil)
        }
    }

    func get(remotePath: String, username: String?, password: String?) async throws -> WebDavGetResponse {
        lock.withLock {
            if let entry = files[remotePath] {
                return WebDavGetResponse(statusCode: 200, data: entry.data, etag: entry.etag)
            }
            return WebDavGetResponse(statusCode: 404, data: Data(), etag: nil)
        }
    }

    func put(
        data: Data,
        remotePath: String,
        ifMatch: String?,
        ifNoneMatch: String?,
        username: String?,
        password: String?
    ) async throws -> WebDavPutResponse {
        lock.withLock {
            if let ifNoneMatch, ifNoneMatch == "*", files[remotePath] != nil {
                return WebDavPutResponse(statusCode: 412, etag: nil)
            }
            if let ifMatch, files[remotePath]?.etag != ifMatch {
                return WebDavPutResponse(statusCode: 412, etag: nil)
            }
            let etag = "\"\(UUID().uuidString.prefix(8))\""
            files[remotePath] = (data, etag)
            return WebDavPutResponse(statusCode: 201, etag: etag)
        }
    }

    func listDirectory(remotePath: String, username: String?, password: String?) async throws -> [String] {
        let prefix = remotePath.hasSuffix("/") ? remotePath : remotePath + "/"
        return lock.withLock {
            var children = Set<String>()
            for key in files.keys where key.hasPrefix(prefix) {
                let rest = key.dropFirst(prefix.count)
                if let first = rest.split(separator: "/").first {
                    children.insert(String(first))
                }
            }
            return children.sorted()
        }
    }

    func ensureDirectory(remotePath: String, username: String?, password: String?) async throws {}
}

/// Regression tests for Round 3 Batch A & Batch B Swift business-layer audit fixes.
@MainActor
final class SFBusinessLayerAuditRegressionTests: XCTestCase {
    private var tempRoot: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sf-audit-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        suiteName = "sf.audit.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempRoot {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempRoot.path)
            try? FileManager.default.removeItem(at: tempRoot)
        }
        NotebookCoverThumbnailView.clearCache()
    }

    // MARK: - SW-A02: deleteNotebook blocked when catalog is corrupt

    func testDeleteNotebookBlockedWhenCatalogCorrupt() throws {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let wal = WALNotebookStore(documentsRoot: tempRoot)
        let nb = lib.createNotebook(title: "Protected")
        let walURL = try XCTUnwrap(wal.walURL(for: nb.id))
        try Data("wal-bytes".utf8).write(to: walURL)

        let catalogURL = tempRoot.appendingPathComponent("catalog.json")
        try Data("{corrupt-json".utf8).write(to: catalogURL)

        let result = lib.deleteNotebook(id: nb.id)
        XCTAssertFalse(result)
        XCTAssertTrue(lib.isCatalogReadOnlyDueToCorruption)
        XCTAssertTrue(FileManager.default.fileExists(atPath: walURL.path))
    }

    // MARK: - SW-A08: TrashStore corrupt index is read-only and preserves pending snapshots

    func testTrashStoreCorruptIndexIsReadOnlyAndBacksUp() throws {
        let trashDir = tempRoot.appendingPathComponent("trash", isDirectory: true)
        let snapshotsDir = trashDir.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)

        let indexURL = trashDir.appendingPathComponent("index.json")
        let corruptData = Data("not-valid-json{{{".utf8)
        try corruptData.write(to: indexURL)

        let orphanSnap = snapshotsDir.appendingPathComponent("pending.snap")
        try Data("precious-snapshot".utf8).write(to: orphanSnap)

        let intentURL = trashDir.appendingPathComponent("intent.json")
        let intentJSON = #"{"deleteID":"d-pending","snapshotFileName":"pending.snap"}"#
        try Data(intentJSON.utf8).write(to: intentURL)

        let store = TrashStore(rootURL: tempRoot, defaults: defaults)
        XCTAssertTrue(store.isIndexReadOnlyDueToCorruption)

        let backupURL = trashDir.appendingPathComponent("index.json.corrupt-backup")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
        XCTAssertEqual(try Data(contentsOf: backupURL), corruptData)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanSnap.path), "Corrupt index must not delete snapshots during intent recovery")

        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let nb = lib.createNotebook(title: "NoOverwrite")
        let softDeleteRes = store.softDeleteNotebook(meta: nb, library: lib)
        if case .failure = softDeleteRes {} else {
            XCTFail("Expected softDeleteNotebook to fail while trash index is read-only")
        }
        XCTAssertEqual(try Data(contentsOf: indexURL), corruptData)
    }

    // MARK: - SW-A03: TrashStore conflict restore copy failure leaves item trashed

    func testTrashStoreConflictRestoreFailureKeepsItemTrashed() throws {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let walDocs = tempRoot.appendingPathComponent("wal-docs", isDirectory: true)
        try FileManager.default.createDirectory(at: walDocs, withIntermediateDirectories: true)
        let wal = WALNotebookStore(documentsRoot: walDocs)
        let store = TrashStore(rootURL: tempRoot, defaults: defaults)

        let nb = lib.createNotebook(title: "ConflictBook")
        let trashed = try store.softDeleteNotebook(meta: nb, library: lib).get()

        // Re-insert same ID with an existing WAL file so restore hits the conflict clone branch.
        XCTAssertTrue(lib.insertRestoredNotebook(nb))
        let srcWal = try XCTUnwrap(wal.walURL(for: nb.id))
        try Data("source-wal-data".utf8).write(to: srcWal)

        // Make WAL parent directory read-only so copyItem to dstWal fails (non-root runner).
        let walParent = srcWal.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: walParent.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: walParent.path)
        }

        // Skip cleanly if running with elevated privileges that bypass POSIX 0555.
        let probe = walParent.appendingPathComponent(".write-probe")
        if (try? Data([1]).write(to: probe)) != nil {
            try? FileManager.default.removeItem(at: probe)
            throw XCTSkip("Environment ignores POSIX 0555 directory permissions")
        }

        let res = store.restoreNotebook(deleteID: trashed.deleteID, library: lib, walStore: wal)
        if case .failure = res {} else {
            XCTFail("Expected conflict restore to fail when destination WAL directory is unwritable")
        }
        XCTAssertEqual(store.activeCount(), 1)
    }

    // MARK: - SW-A04 & SW-A08: WebDAV throwing merge halts cursor & corrupt cursor backs up

    func testWebDavDeltaStoreThrowingMergeHaltsCursorAndCorruptCursorBacksUp() async throws {
        let server = AuditStubWebDavServer()
        let scope = SFSyncAccountScope(endpoint: server.endpoint, username: "teacher")

        let rootA = tempRoot.appendingPathComponent("devA", isDirectory: true)
        let rootB = tempRoot.appendingPathComponent("devB", isDirectory: true)
        let libA = NotebookLibraryStore(rootURL: rootA)
        let libB = NotebookLibraryStore(rootURL: rootB)
        let trashA = TrashStore(rootURL: rootA, defaults: defaults)
        let trashB = TrashStore(rootURL: rootB, defaults: defaults)
        let coordA = SFWebDavSyncCoordinator(rootURL: rootA)
        let coordB = SFWebDavSyncCoordinator(rootURL: rootB)

        // Corrupt cursor backup check
        let cursorDir = rootB
            .appendingPathComponent("sync-cursors", isDirectory: true)
            .appendingPathComponent(scope.scopeKey, isDirectory: true)
        try FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
        let cursorFile = cursorDir.appendingPathComponent("nb-corrupt.json")
        try Data("{broken".utf8).write(to: cursorFile)
        _ = coordB.cursorStore.load(scope: scope, notebookID: "nb-corrupt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cursorFile.path + ".corrupt-backup"))

        let nb = libA.createNotebook(title: "SyncBook")
        let devA = UUID()
        let devB = UUID()
        let up = await coordA.synchronizeBook(
            notebookID: nb.id,
            deviceID: devA,
            scope: scope,
            transport: server,
            username: "teacher",
            password: "pw",
            trashStore: trashA,
            library: libA,
            exportLocalDelta: { _, _, _ in (Data("delta-1".utf8), 1, 1, 1) },
            mergeRemoteDelta: { _ in 0 }
        )
        XCTAssertEqual(up.phase, .synced)

        struct MergeBoom: LocalizedError {
            var errorDescription: String? { "merge boom" }
        }

        let down = await coordB.synchronizeBook(
            notebookID: nb.id,
            deviceID: devB,
            scope: scope,
            transport: server,
            username: "teacher",
            password: "pw",
            trashStore: trashB,
            library: libB,
            exportLocalDelta: { _, c, s in (Data(), c, s, 0) },
            mergeRemoteDelta: { _ in throw MergeBoom() }
        )
        if case .needsAttention(.corrupt, _) = down.phase {} else {
            XCTFail("Expected .needsAttention(.corrupt, ...), got \(down.phase)")
        }
        let cursorAfter = coordB.cursorStore.load(scope: scope, notebookID: nb.id)
        let appliedSeq = cursorAfter.remoteDevices[devA.uuidString]?.appliedSeq ?? 0
        XCTAssertEqual(appliedSeq, 0, "appliedSeq must not advance when mergeRemoteDelta throws")
    }

    // MARK: - SW-A05 & SW-A09: FormulaEditor in-place highlight preserves undo & offset

    func testFormulaEditorInPlaceHighlightPreservesUndoAndOffset() {
        let vc = FormulaEditorViewController()
        vc.isEmbedded = true
        vc.onSendToGeoGebra = { _ in }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 420, height: 600))
        window.rootViewController = vc
        window.makeKeyAndVisible()
        vc.loadViewIfNeeded()
        vc.view.layoutIfNeeded()

        let tv = vc.latexTextViewForTesting
        defer {
            tv.resignFirstResponder()
            window.isHidden = true
            window.rootViewController = nil
        }

        let longLines = (0..<20).map { "\\frac{x_{\($0)}}{y^{\($0)}}" }.joined(separator: "\n")
        tv.becomeFirstResponder()
        tv.insertText(longLines)
        tv.layoutIfNeeded()

        let beforeCount = vc.highlightInvocationCountForTesting
        vc.insertSnippetForTesting("\\sqrt{x}", cursorBack: 1)
        XCTAssertEqual(vc.highlightInvocationCountForTesting - beforeCount, 1, "insertSnippet must trigger highlight strictly once")
        XCTAssertTrue(tv.undoManager?.canUndo ?? false)

        tv.contentOffset = CGPoint(x: 0, y: 40)
        let savedOffset = tv.contentOffset

        vc.textViewDidChange(tv)
        XCTAssertTrue(tv.undoManager?.canUndo ?? false)
        XCTAssertEqual(tv.contentOffset.y, savedOffset.y, accuracy: 0.5)
    }

    // MARK: - SW-A06 & SW-A07: CanvasMetalView sample sanitizer & coalesced end phases

    func testCanvasMetalViewSanitizedSampleAndCoalescedEndPhases() {
        let badSamples: [(CGFloat, CGFloat, CGFloat, CGVector, TimeInterval)] = [
            (-1, 1, -1, CGVector(dx: .nan, dy: .infinity), -5),
            (5, 1, 10, CGVector(dx: -.infinity, dy: .nan), .nan),
            (.nan, 0, .nan, CGVector(dx: 0.5, dy: -0.5), .infinity)
        ]
        for (force, maxF, alt, az, ts) in badSamples {
            let s = CanvasMetalView.makeSanitizedInputSample(
                x: 10,
                y: 20,
                force: force,
                maxForce: maxF,
                altitude: alt,
                azimuth: az,
                timestamp: ts,
                fallbackTimestamp: 12.5,
                estimationIndex: 0,
                strokeSeq: 7,
                phase: UInt8(SF_SAMPLE_PHASE_MOVED),
                flags: UInt8(SF_SAMPLE_FLAG_IS_PENCIL)
            )
            XCTAssertTrue(s.force.isFinite && s.force >= 0.0 && s.force <= 1.0)
            XCTAssertTrue(s.altitude.isFinite && s.altitude >= 0.0 && s.altitude <= Float.pi * 0.5)
            XCTAssertTrue(s.azimuth_x.isFinite && s.azimuth_y.isFinite)
            XCTAssertEqual(s.timestamp_ns, 12_500_000_000)
        }

        let phases = CanvasMetalView.coalescedEndPhases(count: 4)
        XCTAssertEqual(phases.count, 4)
        for i in 0..<3 {
            XCTAssertEqual(phases[i].phase, UInt8(SF_SAMPLE_PHASE_MOVED))
            XCTAssertEqual(phases[i].extraFlags, UInt8(SF_SAMPLE_FLAG_IS_COALESCED))
        }
        XCTAssertEqual(phases[3].phase, UInt8(SF_SAMPLE_PHASE_ENDED))
        XCTAssertEqual(phases[3].extraFlags, 0)
    }

    // MARK: - SW-B01: WorkspaceViewController releases after dark-paper observer registration

    func testPaperFollowSystemDarkObserverDoesNotRetainWorkspace() {
        weak var weakVC: WorkspaceViewController?
        autoreleasepool {
            let vc = WorkspaceViewController()
            vc.loadViewIfNeeded()
            weakVC = vc
            if WorkspaceViewController.presentationSource === vc {
                WorkspaceViewController.presentationSource = nil
            }
        }
        XCTAssertNil(weakVC, "WorkspaceViewController must not be retained by notification observers")
        NotificationCenter.default.post(name: .sfPaperFollowSystemDarkDidChange, object: nil)
    }

    // MARK: - SW-B05: Chinese / full-width / combining diacritic search

    func testLocalizedStandardSearchFullWidthAndCombiningDiacritics() throws {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let store = TrashStore(rootURL: tempRoot, defaults: defaults)
        let nbMath = lib.createNotebook(title: "Math1", subject: "代数")
        let nbCafe = lib.createNotebook(title: "Café Notes", subject: "数学")
        _ = try store.softDeleteNotebook(meta: nbMath, library: lib).get()
        _ = try store.softDeleteNotebook(meta: nbCafe, library: lib).get()

        XCTAssertEqual(store.activeTrashItems(searchQuery: "ＭＡＴＨ１").count, 1)
        XCTAssertEqual(store.activeTrashItems(searchQuery: "cafe\u{0301}").count, 1)

        let books = [nbMath, nbCafe]
        XCTAssertEqual(BookshelfDrawerView.filterAndSortNotebooks(books, query: "ＭＡＴＨ１", sortMode: .nameAsc).map(\.id), [nbMath.id])
        XCTAssertEqual(BookshelfDrawerView.filterAndSortNotebooks(books, query: "cafe\u{0301}", sortMode: .nameAsc).map(\.id), [nbCafe.id])

        let p1 = SFProblemMeta(title: "Math1 Exercise")
        let p2 = SFProblemMeta(title: "Café Lemma")
        XCTAssertTrue(ProblemBankViewController.matchesSearchQuery(p1, query: "ＭＡＴＨ１"))
        XCTAssertTrue(ProblemBankViewController.matchesSearchQuery(p2, query: "cafe\u{0301}"))
    }

    // MARK: - SW-B06: Rename validation, truncation, duplicates, and read-only failure

    func testApplyNotebookRenameValidationTruncationDuplicatesAndFailure() throws {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let nb1 = lib.createNotebook(title: "Original", subject: "代数")
        let nb2 = lib.createNotebook(title: "Other", subject: "几何")
        let origUpdated = nb1.updatedAt

        if case .failure(.emptyTitle) = WorkspaceViewController.applyNotebookRename(
            id: nb1.id, rawTitle: "   \n\t ", rawSubject: "数学", in: lib
        ) {} else {
            XCTFail("Expected emptyTitle failure")
        }
        let reloadedAfterEmpty = lib.loadNotebooks().first { $0.id == nb1.id }
        XCTAssertEqual(reloadedAfterEmpty?.title, "Original")
        XCTAssertEqual(reloadedAfterEmpty?.updatedAt, origUpdated)

        let longTitle = String(repeating: "高", count: 100)
        let truncRes = WorkspaceViewController.applyNotebookRename(
            id: nb1.id, rawTitle: longTitle, rawSubject: String(repeating: "数", count: 40), in: lib
        )
        let renamed1 = try truncRes.get()
        XCTAssertEqual(renamed1.title.count, 80)
        XCTAssertEqual(renamed1.subject.count, 30)

        // Duplicate titles allowed in different subjects
        let dupRes = WorkspaceViewController.applyNotebookRename(
            id: nb2.id, rawTitle: renamed1.title, rawSubject: "物理", in: lib
        )
        XCTAssertEqual(try dupRes.get().title, renamed1.title)

        // Corrupt catalog -> saveFailed
        try Data("{bad".utf8).write(to: tempRoot.appendingPathComponent("catalog.json"))
        if case .failure(.saveFailed) = WorkspaceViewController.applyNotebookRename(
            id: nb1.id, rawTitle: "Valid", rawSubject: "代数", in: lib
        ) {} else {
            // Note: loadNotebooks() returns fallback empty/default when corrupt; accept either saveFailed or notFound.
            let check = WorkspaceViewController.applyNotebookRename(
                id: nb1.id, rawTitle: "Valid", rawSubject: "代数", in: lib
            )
            if case .failure = check {} else {
                XCTFail("Expected failure when catalog is corrupt")
            }
        }
    }

    // MARK: - SW-B07: Cover thumbnail cache invalidation

    func testNotebookCoverThumbnailCacheInvalidation() throws {
        let lib = NotebookLibraryStore(rootURL: tempRoot)
        let nb = lib.createNotebook(title: "CoverBook")

        func makeSolidJPEG(_ color: UIColor) throws -> Data {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16))
            let img = renderer.image { ctx in
                color.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            }
            return try XCTUnwrap(img.jpegData(compressionQuality: 0.9))
        }

        let name = try XCTUnwrap(lib.saveCoverImageData(try makeSolidJPEG(.systemRed), for: nb.id))
        let url = try XCTUnwrap(lib.coverImageURL(fileName: name))

        let view = NotebookCoverThumbnailView(frame: CGRect(x: 0, y: 0, width: 40, height: 56))
        view.configure(cover: .navy, paperStyle: .grid, customImageFileName: name, library: lib)

        let cachedExp = expectation(description: "Initial cover cached")
        let deadline = Date().addingTimeInterval(2.0)
        func pollCache() {
            if NotebookCoverThumbnailView.cachedImageForTesting(for: url) != nil {
                cachedExp.fulfill()
            } else if Date() < deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: pollCache)
            }
        }
        pollCache()
        wait(for: [cachedExp], timeout: 3.0)

        _ = try XCTUnwrap(lib.saveCoverImageData(try makeSolidJPEG(.systemBlue), for: nb.id))
        NotebookCoverThumbnailView.invalidateCache(forPath: url.path)
        XCTAssertNil(NotebookCoverThumbnailView.cachedImageForTesting(for: url))

        view.configure(cover: .navy, paperStyle: .grid, customImageFileName: name, library: lib)
        let reloadedExp = expectation(description: "Updated cover cached")
        let deadline2 = Date().addingTimeInterval(2.0)
        func pollReload() {
            if NotebookCoverThumbnailView.cachedImageForTesting(for: url) != nil {
                reloadedExp.fulfill()
            } else if Date() < deadline2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: pollReload)
            }
        }
        pollReload()
        wait(for: [reloadedExp], timeout: 3.0)
    }

    // MARK: - SW-B08: Stable sorting with empty subjects last

    func testBookshelfStableSortAndEmptySubjectsLast() {
        let t1 = Date(timeIntervalSince1970: 1000)
        let t2 = Date(timeIntervalSince1970: 2000)
        let bEmpty = SFNotebookMeta(id: "id-empty", title: "A", subject: "   ", updatedAt: t2)
        let bGeo = SFNotebookMeta(id: "id-geo", title: "Z", subject: "几何", updatedAt: t1)
        let bAlgOld = SFNotebookMeta(id: "id-alg-2", title: "函数", subject: "代数", updatedAt: t1)
        let bAlgNew = SFNotebookMeta(id: "id-alg-1", title: "函数", subject: "代数", updatedAt: t2)

        let bySubject = BookshelfDrawerView.filterAndSortNotebooks(
            [bEmpty, bAlgOld, bGeo, bAlgNew],
            query: "",
            sortMode: .subjectAsc
        )
        XCTAssertEqual(bySubject.last?.id, "id-empty", "Empty/whitespace subject must sort last")
        let bySubjectRev = BookshelfDrawerView.filterAndSortNotebooks(
            [bGeo, bAlgNew, bEmpty, bAlgOld],
            query: "",
            sortMode: .subjectAsc
        )
        XCTAssertEqual(bySubject.map(\.id), bySubjectRev.map(\.id), "Sort order must be deterministic")

        let byName = BookshelfDrawerView.filterAndSortNotebooks(
            [bAlgOld, bAlgNew],
            query: "",
            sortMode: .nameAsc
        )
        XCTAssertEqual(byName.map(\.id), ["id-alg-1", "id-alg-2"])

        let bSameTimeB = SFNotebookMeta(id: "id-b", title: "B", subject: "数学", updatedAt: t1)
        let bSameTimeA = SFNotebookMeta(id: "id-a", title: "A", subject: "数学", updatedAt: t1)
        let byUpdated = BookshelfDrawerView.filterAndSortNotebooks(
            [bSameTimeB, bSameTimeA],
            query: "",
            sortMode: .updatedDesc
        )
        XCTAssertEqual(byUpdated.map(\.id), ["id-a", "id-b"])
    }
}
