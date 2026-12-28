import XCTest
import WebKit
import UIKit
import Metal
import CSampiFolioCore
import SFUIKitDesign
import SFMediaWindowFeature
import SFMetalRenderer

@MainActor
final class SFBrowserEnhancementTests: XCTestCase {
    func testSitePreferencesAndReset() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SFBrowserSettingsStore(defaults: defaults)
        XCTAssertFalse(settings.copySnapshotToClipboard)
        settings.setZoom(0.85, for: nil)
        settings.setZoom(0.1, for: "ZH.WIKIPEDIA.ORG")
        settings.setZoom(9, for: "two.org")
        settings.setContentMode(.mobile, for: "Two.ORG")
        settings.copySnapshotToClipboard = true
        let restored = SFBrowserSettingsStore(defaults: defaults)
        XCTAssertEqual(restored.effectiveZoom(for: "zh.wikipedia.org"), 0.5)
        XCTAssertEqual(restored.effectiveZoom(for: "two.org"), 1.5)
        XCTAssertEqual(restored.effectiveZoom(for: "other.org"), 0.85)
        XCTAssertEqual(restored.effectiveContentMode(for: "two.org"), .mobile)
        XCTAssertTrue(restored.copySnapshotToClipboard)
        restored.clear("two.ORG")
        XCTAssertEqual(restored.effectiveContentMode(for: "two.org"), .desktop)
        XCTAssertEqual(restored.effectiveZoom(for: "two.org"), 0.85)
        restored.resetSites()
        XCTAssertTrue(restored.hosts.isEmpty)
        XCTAssertEqual(restored.defaultPageZoom, 1)
        XCTAssertTrue(restored.copySnapshotToClipboard)
    }

    func testBoundedPreferenceHistory() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SFBrowserSettingsStore(defaults: defaults)
        for n in 0..<200 { store.setZoom(0.75, for: "\(n).example.org") }
        store.setContentMode(.mobile, for: "0.example.org")
        store.setZoom(1.25, for: "new.example.org")
        XCTAssertEqual(store.hosts.count, 200)
        XCTAssertEqual(store.effectiveZoom(for: "1.example.org"), 1)
        XCTAssertEqual(store.effectiveZoom(for: "0.example.org"), 0.75)
        XCTAssertEqual(store.effectiveZoom(for: "new.example.org"), 1.25)
    }

    func testNormalizedCropAtRetinaScales() throws {
        let bounds = CGRect(x: 0, y: 0, width: 120, height: 80)
        let config = SFWebSnapshotCropper.makeSnapshotConfiguration(for: bounds)
        XCTAssertEqual(config.rect, bounds)
        XCTAssertEqual(config.snapshotWidth?.intValue, 120)
        for scale in [2, 3] {
            let format = UIGraphicsImageRendererFormat()
            format.scale = CGFloat(scale)
            let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { renderer in
                UIColor.red.setFill()
                renderer.fill(CGRect(x: 30, y: 20, width: 60, height: 40))
            }
            let region = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            let crop = try XCTUnwrap(SFWebSnapshotCropper.cropNormalizedRegion(region, from: image)?.cgImage)
            XCTAssertEqual(crop.width, scale * 60)
            XCTAssertEqual(crop.height, scale * 40)
            let context = try XCTUnwrap(CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            XCTAssertTrue((0..<(crop.width * crop.height)).allSatisfy { index in
                let pixel = index * 4
                return bytes[pixel] >= 250 && bytes[pixel + 1] <= 5 && bytes[pixel + 2] <= 5 && bytes[pixel + 3] == 255
            })
            for rect in [CGRect.zero, CGRect(x: 2, y: 0, width: 1, height: 1),
                         CGRect(x: 0, y: 0, width: 0.0001, height: 1)] {
                XCTAssertNil(SFWebSnapshotCropper.cropNormalizedRegion(rect, from: image))
            }
        }
    }

    private func waitForPage(in browser: FloatingBrowserWindowView, web: WKWebView, url: URL) async throws {
        let deadline = Date().addingTimeInterval(30)
        while (browser.projectionWebView !== web || web.url != url) && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(web.url, url)
        XCTAssertTrue(browser.projectionWebView === web)
    }

    private func loadPage(in browser: FloatingBrowserWindowView, web: WKWebView, url: URL) async throws -> WKNavigation {
        let before = browser.contentRevision
        let navigation = try XCTUnwrap(web.loadSimulatedRequest(
            URLRequest(url: url), responseHTML: "<html><body>Projection</body></html>"))
        try await waitForPage(in: browser, web: web, url: url)
        XCTAssertGreaterThan(browser.contentRevision, before)
        return navigation
    }

    private func makeLoadedBrowser() async throws -> (FloatingBrowserWindowView, WKNavigation, URL) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let browser = FloatingBrowserWindowView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 420),
            store: SFBrowserBookmarkStore(defaults: defaults), settings: SFBrowserSettingsStore(defaults: defaults))
        let main = browser.webViewForTesting
        XCTAssertNil(browser.projectionWebView)
        let url = try XCTUnwrap(URL(string: "https://example.invalid/main"))
        browser.loadURL(url)
        XCTAssertNil(browser.projectionWebView)
        main.stopLoading()
        let navigation = try await loadPage(in: browser, web: main, url: url)
        return (browser, navigation, url)
    }

    func testBrowserProjectionIgnoresSupersededNavigations() async throws {
        let (browser, previous, url) = try await makeLoadedBrowser()
        let main = browser.webViewForTesting
        let current = try await loadPage(in: browser, web: main, url: url.appendingPathComponent("current"))
        let afterFinish = browser.contentRevision
        browser.webView(main, didFailProvisionalNavigation: previous, withError: URLError(.cancelled))
        browser.webView(main, didFail: previous, withError: URLError(.timedOut))
        XCTAssertEqual(browser.contentRevision, afterFinish)
        XCTAssertTrue(browser.projectionWebView === main)

        // Replay overlapping callbacks with distinct WebKit navigation identities.
        browser.webView(main, didStartProvisionalNavigation: current)
        let afterStart = browser.contentRevision
        browser.webView(main, didCommit: previous)
        browser.webView(main, didFinish: previous)
        browser.webView(main, didFailProvisionalNavigation: previous, withError: URLError(.timedOut))
        browser.webView(main, didFail: previous, withError: URLError(.cancelled))
        XCTAssertEqual(browser.contentRevision, afterStart)
        XCTAssertNil(browser.projectionWebView)
        browser.webView(main, didCommit: current)
        browser.webView(main, didFinish: current)
        XCTAssertTrue(browser.projectionWebView === main)
    }

    func testBrowserProjectionAcceptsNilTerminalOnlyDuringNavigation() async throws {
        let (browser, navigation, _) = try await makeLoadedBrowser()
        let main = browser.webViewForTesting
        XCTAssertFalse(main.isLoading)
        let idle = browser.contentRevision
        browser.webView(main, didFinish: nil)
        browser.webView(main, didFailProvisionalNavigation: nil, withError: URLError(.timedOut))
        XCTAssertEqual(browser.contentRevision, idle)
        XCTAssertTrue(browser.projectionWebView === main)

        browser.webView(main, didStartProvisionalNavigation: navigation)
        XCTAssertNil(browser.projectionWebView)
        let loading = browser.contentRevision
        browser.webView(main, didFinish: nil)
        XCTAssertGreaterThan(browser.contentRevision, loading)
        XCTAssertTrue(browser.projectionWebView === main)

        browser.webView(main, didStartProvisionalNavigation: navigation)
        let beforeFailure = browser.contentRevision
        browser.webView(main, didFail: nil, withError: URLError(.timedOut))
        XCTAssertGreaterThan(browser.contentRevision, beforeFailure)
        let failed = browser.contentRevision
        browser.webView(main, didFinish: navigation)
        XCTAssertEqual(browser.contentRevision, failed)
        XCTAssertNil(browser.projectionWebView)
    }

    func testBrowserProjectionRestoresCommittedPageAfterStop() async throws {
        let (browser, previous, url) = try await makeLoadedBrowser()
        let main = browser.webViewForTesting
        let current = try await loadPage(in: browser, web: main, url: url.appendingPathComponent("next"))
        browser.webView(main, didStartProvisionalNavigation: current)
        XCTAssertNil(browser.projectionWebView)
        let loading = browser.contentRevision
        browser.webView(main, didFailProvisionalNavigation: current, withError: URLError(.cancelled))
        XCTAssertGreaterThan(browser.contentRevision, loading)
        XCTAssertTrue(browser.projectionWebView === main)
        let stopped = browser.contentRevision
        browser.webView(main, didFail: current, withError: URLError(.timedOut))
        browser.webView(main, didFail: previous, withError: URLError(.cancelled))
        XCTAssertEqual(browser.contentRevision, stopped)
        XCTAssertTrue(browser.projectionWebView === main)

        // Commit supplies the missing identity, so a stale cancellation must not end this load.
        browser.webView(main, didStartProvisionalNavigation: nil)
        let anonymousStart = browser.contentRevision
        browser.webView(main, didFail: previous, withError: URLError(.cancelled))
        XCTAssertEqual(browser.contentRevision, anonymousStart)
        browser.webView(main, didCommit: current)
        let committed = browser.contentRevision
        browser.webView(main, didFail: previous, withError: URLError(.cancelled))
        XCTAssertEqual(browser.contentRevision, committed)
        XCTAssertNil(browser.projectionWebView)
        browser.webView(main, didFail: nil, withError: URLError(.cancelled))
        XCTAssertGreaterThan(browser.contentRevision, committed)
        XCTAssertTrue(browser.projectionWebView === main)
    }

    func testBrowserProjectionRestoresPageCancelledWhileHiddenOnHome() async throws {
        let (browser, navigation, _) = try await makeLoadedBrowser()
        let main = browser.webViewForTesting
        browser.webView(main, didStartProvisionalNavigation: navigation)
        browser.showHomePage()
        XCTAssertTrue(main.isHidden)
        browser.webView(main, didFailProvisionalNavigation: navigation, withError: URLError(.cancelled))
        XCTAssertTrue(browser.isShowingHome)
        XCTAssertNil(browser.projectionWebView)

        let back = try XCTUnwrap(browser.headerView.subviews.first { $0.accessibilityLabel == "后退" } as? UIButton)
        back.sendActions(for: .touchUpInside)
        XCTAssertFalse(main.isHidden)
        XCTAssertTrue(browser.projectionWebView === main)
    }

    func testBrowserProjectionStopWithoutCommittedPageStaysUnavailable() throws {
        let browser = FloatingBrowserWindowView()
        let main = browser.webViewForTesting
        browser.loadURL(try XCTUnwrap(URL(string: "https://example.invalid/first")))
        main.stopLoading()
        browser.webView(main, didStartProvisionalNavigation: nil)
        let loading = browser.contentRevision
        browser.webView(main, didFailProvisionalNavigation: nil, withError: URLError(.cancelled))
        XCTAssertGreaterThan(browser.contentRevision, loading)
        let stopped = browser.contentRevision
        browser.webView(main, didFinish: nil)
        XCTAssertEqual(browser.contentRevision, stopped)
        XCTAssertNil(browser.projectionWebView)
    }

    func testBrowserProjectionRevisesOnAddressEditingTransitions() async throws {
        let (browser, _, _) = try await makeLoadedBrowser()
        let main = browser.webViewForTesting
        let pill = try XCTUnwrap(browser.headerView.subviews.first { $0.accessibilityIdentifier == "browser.addressPill" })
        let field = try XCTUnwrap(pill.subviews.compactMap { $0 as? UITextField }.first)
        let beforeEditing = browser.contentRevision
        browser.textFieldDidBeginEditing(field)
        XCTAssertEqual(browser.displayMode, .editingAddress)
        XCTAssertGreaterThan(browser.contentRevision, beforeEditing)
        XCTAssertTrue(browser.projectionWebView === main)
        let whileEditing = browser.contentRevision
        browser.textFieldDidEndEditing(field)
        let editingDeadline = Date().addingTimeInterval(2)
        while browser.displayMode == .editingAddress && Date() < editingDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(browser.displayMode, .browsing)
        XCTAssertGreaterThan(browser.contentRevision, whileEditing)
        XCTAssertTrue(browser.projectionWebView === main)
        let beforeHome = browser.contentRevision
        browser.showHomePage()
        XCTAssertGreaterThan(browser.contentRevision, beforeHome)
        XCTAssertNil(browser.projectionWebView)
        browser.textFieldDidBeginEditing(field)
        XCTAssertEqual(browser.displayMode, .editingAddress)
        browser.textFieldDidBeginEditing(field)
        XCTAssertNil(browser.projectionWebView)

        browser.showHomePage()
        let back = try XCTUnwrap(browser.headerView.subviews.first { $0.accessibilityLabel == "后退" } as? UIButton)
        back.sendActions(for: .touchUpInside)
        XCTAssertTrue(browser.projectionWebView === main)
        let beforeTermination = browser.contentRevision
        browser.webViewWebContentProcessDidTerminate(main)
        XCTAssertGreaterThan(browser.contentRevision, beforeTermination)
        XCTAssertNil(browser.projectionWebView)
        main.stopLoading()
    }

    func testBrowserProjectionTracksVisiblePageAndPopup() async throws {
        let (browser, _, url) = try await makeLoadedBrowser()
        let main = browser.webViewForTesting
        let beforeFragment = browser.contentRevision
        _ = try await main.evaluateJavaScript("location.hash = 'next'")
        let deadline = Date().addingTimeInterval(15)
        while browser.contentRevision == beforeFragment && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertGreaterThan(browser.contentRevision, beforeFragment)
        XCTAssertTrue(browser.projectionWebView === main)

        let beforePopup = browser.contentRevision
        _ = try await main.evaluateJavaScript("window.open('about:blank', '_blank') !== null")
        let popup = try XCTUnwrap(browser.subviews.flatMap { $0.subviews }.compactMap { $0 as? WKWebView }.first)
        XCTAssertGreaterThan(browser.contentRevision, beforePopup)
        let blank = try XCTUnwrap(URL(string: "about:blank"))
        if popup.url == nil { popup.load(URLRequest(url: blank)) }
        try await waitForPage(in: browser, web: popup, url: blank)
        XCTAssertFalse(popup.isHidden)
        XCTAssertFalse(popup.isLoading)

        // Cancelling the first navigation away from about:blank restores the visible popup.
        browser.webView(popup, didStartProvisionalNavigation: nil)
        XCTAssertNil(browser.projectionWebView)
        let beforeBlankCancellation = browser.contentRevision
        browser.webView(popup, didFailProvisionalNavigation: nil, withError: URLError(.cancelled))
        XCTAssertGreaterThan(browser.contentRevision, beforeBlankCancellation)
        XCTAssertEqual(popup.url, blank)
        XCTAssertTrue(browser.projectionWebView === popup)

        let popupNavigation = try await loadPage(in: browser, web: popup, url: url.appendingPathComponent("popup"))
        browser.webView(popup, didStartProvisionalNavigation: popupNavigation)
        XCTAssertNil(browser.projectionWebView)
        browser.webView(popup, didFail: popupNavigation, withError: URLError(.cancelled))
        XCTAssertTrue(browser.projectionWebView === popup)
        browser.webView(popup, didStartProvisionalNavigation: popupNavigation)
        let beforeFailure = browser.contentRevision
        browser.webView(popup, didFail: popupNavigation, withError: URLError(.cannotConnectToHost))
        XCTAssertGreaterThan(browser.contentRevision, beforeFailure)
        XCTAssertNil(browser.projectionWebView)
        let beforeClose = browser.contentRevision
        browser.webViewDidClose(popup)
        XCTAssertGreaterThan(browser.contentRevision, beforeClose)
        XCTAssertTrue(browser.projectionWebView === main)
    }

    func testHeaderModesAndUserAgent() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SFBrowserSettingsStore(defaults: defaults)
        let browser = FloatingBrowserWindowView(frame: CGRect(x: 0, y: 0, width: 640, height: 420), settings: settings)
        let header = browser.headerView
        let pill = try XCTUnwrap(header.subviews.first { $0.accessibilityIdentifier == "browser.addressPill" })
        let field = try XCTUnwrap(pill.subviews.compactMap { $0 as? UITextField }.first)
        let aa = try XCTUnwrap(header.subviews.first { $0.accessibilityIdentifier == "browser.aa" })
        let crop = try XCTUnwrap(header.subviews.first { $0.accessibilityIdentifier == "browser.crop" })
        for width: CGFloat in [210, 320, 380, 620] {
            header.frame = CGRect(x: 0, y: 0, width: width, height: 52)
            browser.setNeedsLayout()
            browser.layoutIfNeeded()
            XCTAssertEqual(pill.bounds.width, 34)
            XCTAssertFalse(aa.isHidden)
            XCTAssertEqual(crop.isHidden, width < 380)
            browser.textFieldDidBeginEditing(field)
            XCTAssertEqual(browser.displayMode, .editingAddress)
            XCTAssertGreaterThanOrEqual(field.bounds.width, 92)
            XCTAssertFalse(pill.frame.intersects(aa.frame))
            browser.showHomePage()
        }
        let url = try XCTUnwrap(URL(string: "https://example.invalid/"))
        let desktopAgent = try XCTUnwrap(browser.webViewForTesting.customUserAgent)
        XCTAssertTrue(desktopAgent.contains("Macintosh"))
        let reference = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        reference.customUserAgent = desktopAgent
        reference.customUserAgent = nil
        // WebKit may bridge the cleared override back to Swift as an empty string.
        XCTAssertTrue(reference.customUserAgent?.isEmpty ?? true)
        settings.setContentMode(.mobile, for: "example.invalid")
        browser.loadURL(url)
        XCTAssertEqual(browser.displayMode, .browsing)
        XCTAssertEqual(pill.bounds.width, 34)
        XCTAssertEqual(browser.webViewForTesting.customUserAgent ?? "", reference.customUserAgent ?? "")
        settings.setContentMode(.desktop, for: "example.invalid")
        browser.loadURL(url)
        XCTAssertEqual(browser.webViewForTesting.customUserAgent, desktopAgent)
        browser.webViewForTesting.stopLoading()
    }

    func testPageScissorClampsAllEdgesAndSkipsInfiniteCanvas() throws {
        var camera = SFGpuCameraUniform()
        camera.viewport_size = sf_float2_t(x: 200, y: 160)
        camera.scale = 0.5
        camera.page_size = sf_float2_t(x: 200, y: 200)
        func clip(_ x: Float, _ y: Float) -> MTLScissorRect? {
            camera.offset = sf_float2_t(x: x, y: y)
            return FrameCompositor.a4PageScissorRect(camera: camera, textureWidth: 400, textureHeight: 480)
        }
        let center = try XCTUnwrap(clip(20, 10))
        XCTAssertEqual([center.x, center.y, center.width, center.height], [40, 30, 200, 300])
        for (x, y): (Float, Float) in [(-20, 0), (0, -20), (180, 0), (0, 130)] {
            let r = try XCTUnwrap(clip(x, y))
            XCTAssertGreaterThan(r.width, 0)
            XCTAssertGreaterThan(r.height, 0)
            XCTAssertLessThanOrEqual(r.x + r.width, 400)
            XCTAssertLessThanOrEqual(r.y + r.height, 480)
        }
        XCTAssertNil(clip(-100, 0))
        XCTAssertNil(clip(200, 0))
        XCTAssertNil(clip(0, -100))
        XCTAssertNil(clip(0, 160))
        camera.canvas_mode = 1
        XCTAssertNil(clip(0, 0))
    }
}
