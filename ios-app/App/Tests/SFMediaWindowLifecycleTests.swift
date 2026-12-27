import XCTest
import UIKit
import WebKit
import SFMediaWindowFeature

@MainActor
final class SFMediaWindowLifecycleTests: XCTestCase {
    @MainActor
    private final class CancelledSchemeTask: NSObject, WKURLSchemeTask {
        let request = URLRequest(url: OfflineGeoGebraSchemeHandler.hostURL())
        func didReceive(_ response: URLResponse) { XCTFail("Response after stop") }
        func didReceive(_ data: Data) { XCTFail("Data after stop") }
        func didFinish() { XCTFail("Finish after stop") }
        func didFailWithError(_ error: Error) { XCTFail("Failure after stop") }
    }

    func testOfflineAssetStopBeforeMainActorYields() async {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let handler = OfflineGeoGebraSchemeHandler()
        let task = CancelledSchemeTask()
        handler.webView(web, start: task)
        handler.webView(web, stop: task)
        await Task.yield()
        withExtendedLifetime(handler) {}
    }

    func testStageDetachesOnlyItsOwnWebViewAndRepairsReparenting() throws {
        let stage = SFSlidevStageView(frame: .zero)
        let first = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let second = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        stage.reparentWebView(first)
        let container = try XCTUnwrap(first.superview)
        stage.reparentWebView(second)
        XCTAssertNil(first.superview)
        XCTAssertTrue(second.superview === container)
        let other = UIView()
        other.addSubview(second)
        stage.reparentWebView(second)
        XCTAssertTrue(second.superview === container)
        other.addSubview(second)
        stage.reparentWebView(nil)
        XCTAssertTrue(second.superview === other)
        stage.reparentWebView(first)
        stage.reparentWebView(nil)
        XCTAssertNil(first.superview)
    }

    func testReopenedSessionIgnoresCallbacksFromClosedWebView() throws {
        let session = SFSlidevSession()
        session.open()
        session.setAspectRatioLocked(false)
        let old = try XCTUnwrap(session.webView)
        session.close()
        XCTAssertNil(old.navigationDelegate)
        XCTAssertNil(old.uiDelegate)
        session.open()
        defer { session.close() }
        let current = try XCTUnwrap(session.webView)
        XCTAssertFalse(old === current)
        XCTAssertFalse(session.state.aspectRatioLocked)
        let revision = session.contentRevision
        var progressEvents = 0
        session.onProgressChanged = { _, _ in progressEvents += 1 }
        session.webView(old, didFinish: nil)
        session.webViewWebContentProcessDidTerminate(old)
        session.webView(old, didFailProvisionalNavigation: nil, withError: URLError(.timedOut))
        XCTAssertEqual(session.contentRevision, revision)
        XCTAssertEqual(progressEvents, 0)
        session.webView(current, didFailProvisionalNavigation: nil, withError: URLError(.cancelled))
        XCTAssertEqual(progressEvents, 0)
        session.webView(current, didFailProvisionalNavigation: nil, withError: URLError(.timedOut))
        XCTAssertEqual(progressEvents, 1)
    }

    func testAddressPickerDismissesPreviousCrop() {
        let stage = SFSlidevStageView(frame: .zero)
        stage.setCropMode(true)
        XCTAssertFalse(stage.cropOverlay.isHidden)
        stage.showAddressPicker(historyStore: SFSlidevURLHistoryStore(), bookmarkStore: SFSlidevBookmarkStore(),
                                currentURL: nil, focusInput: false)
        stage.hideAddressPicker()
        XCTAssertTrue(stage.cropOverlay.isHidden)
    }

    func testSensitiveFragmentsAndLegacyHistoryFiltering() throws {
        let suite = "media.history.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sensitive = ["https://example.org/#access_token=x", "https://example.org/#/4?%63ode=x",
                         "https://example.org/#/1?a=b&API_KEY=x"]
        for url in sensitive { XCTAssertTrue(SFBrowserURLPolicy.isSensitiveURL(url)) }
        let deck = "https://example.org/#/1?clicks=3"
        XCTAssertFalse(SFBrowserURLPolicy.isSensitiveURL(deck))
        let history = SFSlidevURLHistoryStore(defaults: defaults)
        let urls = sensitive + [deck, deck] + (2...9).map { "https://example.org/#/\($0)" }
        defaults.set(urls, forKey: SFSlidevURLHistoryStore.defaultsKey)
        XCTAssertEqual(history.loadURLs().count, 5)
        XCTAssertEqual(history.loadURLs().first?.absoluteString, deck)
        XCTAssertEqual(history.loadURLs().last?.fragment, "/5")
        let visits = (sensitive + [deck]).map { SFBrowserHistoryItem(title: "deck", urlString: $0) }
        defaults.set(try JSONEncoder().encode(visits), forKey: SFBrowserBookmark.historyDefaultsKey)
        let browser = SFBrowserBookmarkStore(defaults: defaults)
        XCTAssertEqual(browser.history.map(\.urlString), [deck])
        XCTAssertFalse(browser.toggleBookmark(title: "login", url: sensitive[0]))
    }

    func testBrowserPreservesEncodedPathAndLocalhostPort() throws {
        XCTAssertNotEqual(SFBrowserURLPolicy.canonicalKey(for: "https://example.org/a%2Fb"),
                          SFBrowserURLPolicy.canonicalKey(for: "https://example.org/a/b"))
        let local = try XCTUnwrap(URL(string: "https://localhost:3030/7"))
        XCTAssertEqual(SFBrowserInputParser.resolve("localhost:3030/7"), .url(local))
    }

    func testNarrowFavoritesGridFitsEveryRowAndIgnoresStaleSelection() throws {
        let home = BrowserHomeView(frame: CGRect(x: 0, y: 0, width: 260, height: 480))
        home.reload(bookmarks: SFBrowserBookmark.defaultBookmarks, history: [])
        home.layoutIfNeeded()
        func collection(in view: UIView) -> UICollectionView? {
            if let grid = view as? UICollectionView { return grid }
            for child in view.subviews {
                if let grid = collection(in: child) { return grid }
            }
            return nil
        }
        let grid = try XCTUnwrap(collection(in: home))
        let layout = try XCTUnwrap(grid.collectionViewLayout as? UICollectionViewFlowLayout)
        XCTAssertEqual(layout.itemSize.width, 107)
        let height = try XCTUnwrap(grid.constraints.first { $0.firstAttribute == .height && $0.secondItem == nil })
        XCTAssertGreaterThanOrEqual(height.constant, 296)
        home.reload(bookmarks: [], history: [])
        let stale = IndexPath(item: 1, section: 0)
        home.collectionView(grid, didSelectItemAt: stale)
        XCTAssertNil(home.collectionView(grid, contextMenuConfigurationForItemAt: stale, point: .zero))
    }

    func testGeoGebraFileSupersedesCardAndInvalidatesPendingExport() {
        let geo = GeoGebraWindowView(frame: .zero)
        geo.loadCardForEditing(cardID: "old", ggbBase64: "YQ==", mode: "geometry", aspectPreset: "window")
        geo.setGeoReadyForTesting(true)
        geo.requestCardExport()
        XCTAssertEqual(geo.pendingExportTargetForTesting, "old")
        geo.loadGgbBase64("Yg==")
        XCTAssertNil(geo.pendingCardForTesting)
        XCTAssertFalse(geo.hasPendingCardExportForTesting)
        geo.requestCardExport()
        XCTAssertTrue(geo.hasPendingCardExportForTesting)
        XCTAssertNil(geo.pendingExportTargetForTesting)
        geo.setMode("3d")
        XCTAssertFalse(geo.hasPendingCardExportForTesting)
    }

    func testRejectsInvalidPlotGenerationsAndImageBudgets() {
        for value in ["1.25", "1e40", "-1"] {
            let json = #"{"valid":true,"viewportWidth":600,"viewportHeight":500,"x":0,"y":0,"width":600,"height":500,"mode":"graphing","generation":\#(value)}"#
            XCTAssertNil(GeoGebraPlotRectReport.decode(from: json))
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 6)).image { _ in }
        XCTAssertNil(SFSlidevCanvasIngestion.prepareCanvasImagePayload(image: image, slideIndex: 1, maxPixelDimension: .nan))
        XCTAssertNil(SFSlidevCanvasIngestion.prepareCanvasImagePayload(image: image, slideIndex: 1, jpegQuality: 2))
    }
}
