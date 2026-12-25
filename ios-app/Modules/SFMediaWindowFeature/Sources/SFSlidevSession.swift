import UIKit
import WebKit
import PencilKit

@MainActor
public enum SFSlidevDisplayMode: String, Codable, Equatable {
    case closed
    case splitDock
    case float
    case edgeTab
}

@MainActor
public enum SFSlidevDockPosition: String, Codable, Equatable {
    case top   // 竖屏默认
    case left  // 横屏默认
}

@MainActor
public struct SFSlidevSessionState: Equatable {
    public var currentURL: URL?
    public var currentSlideIndex: Int = 1          // 1-based，优先从 URL 路径/Hash 解析
    public var totalSlides: Int? = nil             // 无法读取时为 nil，胶囊降级显示 "P\(currentSlideIndex)"
    public var displayMode: SFSlidevDisplayMode = .closed
    public var lastExpandedMode: SFSlidevDisplayMode = .splitDock // 仅允许 .splitDock / .float
    public var dockPosition: SFSlidevDockPosition = .left
    public var dockRatio: CGFloat = 0.35           // 限制在 0.25...0.50
    public var aspectRatioLocked: Bool = true      // float 态是否锁 16:9
    public var isAnnotationEnabled: Bool = false   // 是否开启 Pencil 临时批注

    public init(
        currentURL: URL? = nil,
        currentSlideIndex: Int = 1,
        totalSlides: Int? = nil,
        displayMode: SFSlidevDisplayMode = .closed,
        lastExpandedMode: SFSlidevDisplayMode = .splitDock,
        dockPosition: SFSlidevDockPosition = .left,
        dockRatio: CGFloat = 0.35,
        aspectRatioLocked: Bool = true,
        isAnnotationEnabled: Bool = false
    ) {
        self.currentURL = currentURL
        self.currentSlideIndex = max(1, currentSlideIndex)
        if let totalSlides, totalSlides > 0 {
            self.totalSlides = totalSlides
        } else {
            self.totalSlides = nil
        }
        self.displayMode = displayMode
        self.lastExpandedMode = (lastExpandedMode == .float) ? .float : .splitDock
        self.dockPosition = dockPosition
        self.dockRatio = dockRatio.isFinite ? max(0.25, min(0.50, dockRatio)) : 0.35
        self.aspectRatioLocked = aspectRatioLocked
        self.isAnnotationEnabled = isAnnotationEnabled
    }

    /// Compact slide indicator badge for edge PiP tabs and URL pills.
    /// Degrades gracefully to `"P5"` when `totalSlides` cannot be determined (never `"0/0"`).
    public var badgeText: String? {
        guard currentURL != nil else { return nil }
        if let totalSlides, totalSlides > 0 {
            return "\(max(1, currentSlideIndex))/\(totalSlides)"
        }
        return "P\(max(1, currentSlideIndex))"
    }
}

/// URL validator & normalizer for Slidev decks.
/// Permits HTTPS for any valid host and HTTP for trusted loopback/LAN RFC1918 addresses.
public enum SFSlidevURLResolver {
    public static func isTrustedLocalHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h == "127.0.0.1" || h == "::1" || h.hasSuffix(".local") {
            return true
        }
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4, labels.allSatisfy({ label in
            !label.isEmpty && label.count <= 3 && (label.count == 1 || label.first != "0") &&
                label.utf8.allSatisfy { (48...57).contains($0) }
        }) else {
            return false
        }
        let parts = labels.compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else {
            return false
        }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        return false
    }

    public static func isAllowedURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        if scheme == "https" { return true }
        if scheme == "http" { return isTrustedLocalHost(host) }
        return false
    }

    public static func resolve(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            guard let url = URL(string: trimmed), isAllowedURL(url) else { return nil }
            return url
        }

        // Reject explicit non-HTTP(S) schemes like javascript:, file:, data:, mailto:
        if let colon = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colon])
            let slash = trimmed.firstIndex(of: "/") ?? trimmed.endIndex
            let hasPortDigitsOnly = {
                let afterColon = trimmed[trimmed.index(after: colon)..<slash]
                return !afterColon.isEmpty && afterColon.utf8.allSatisfy { (48...57).contains($0) }
            }()
            if !hasPortDigitsOnly && !prefix.contains(".") && prefix != "localhost" {
                return nil
            }
        }

        let hostCandidate = trimmed.split(separator: "/", maxSplits: 1)[0]
            .split(separator: "?", maxSplits: 1)[0]
            .split(separator: "#", maxSplits: 1)[0]
            .split(separator: ":", maxSplits: 1)[0]
        let scheme = isTrustedLocalHost(String(hostCandidate)) ? "http" : "https"
        guard let url = URL(string: "\(scheme)://\(trimmed)"), isAllowedURL(url) else {
            return nil
        }
        return url
    }
}

/// Persists the most recent 5 deduplicated Slidev URLs (skipping sensitive tokens).
public final class SFSlidevURLHistoryStore {
    public static let defaultsKey = "sf.slidev.recentURLs.v1"
    public static let maxItems = 5

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func loadURLs() -> [URL] {
        guard let list = defaults.stringArray(forKey: Self.defaultsKey) else { return [] }
        return list.compactMap { SFSlidevURLResolver.resolve($0) }
    }

    public func record(_ url: URL) {
        guard SFSlidevURLResolver.isAllowedURL(url),
              !SFBrowserURLPolicy.isSensitiveURL(url.absoluteString) else { return }
        let targetKey = SFBrowserURLPolicy.canonicalKey(for: url.absoluteString) ?? url.absoluteString
        var existing = loadURLs().filter {
            (SFBrowserURLPolicy.canonicalKey(for: $0.absoluteString) ?? $0.absoluteString) != targetKey
        }
        existing.insert(url, at: 0)
        if existing.count > Self.maxItems {
            existing = Array(existing.prefix(Self.maxItems))
        }
        defaults.set(existing.map(\.absoluteString), forKey: Self.defaultsKey)
    }

    public func remove(_ url: URL) {
        let targetKey = SFBrowserURLPolicy.canonicalKey(for: url.absoluteString) ?? url.absoluteString
        let filtered = loadURLs().filter {
            (SFBrowserURLPolicy.canonicalKey(for: $0.absoluteString) ?? $0.absoluteString) != targetKey
        }
        defaults.set(filtered.map(\.absoluteString), forKey: Self.defaultsKey)
    }

    public func clear() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}

private final class WeakSlidevScriptHandler: NSObject, WKScriptMessageHandler {
    weak var owner: SFSlidevSession?
    init(owner: SFSlidevSession) {
        self.owner = owner
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        Task { @MainActor [weak owner] in
            owner?.handleNavigationMessage(message.body)
        }
    }
}

/// Keeps a single `WKWebView` alive across `splitDock`, `float`, and `edgeTab` transitions
/// without reloading or destroying slide state / `v-click` progress, and caches per-slide `PKDrawing`.
@MainActor
public final class SFSlidevSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static let scriptChannelName = "sfSlidevNav"
    private static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    public static let minDockRatio: CGFloat = 0.25
    public static let maxDockRatio: CGFloat = 0.50

    public private(set) var state: SFSlidevSessionState = SFSlidevSessionState() {
        didSet {
            if state != oldValue {
                onStateChanged?(state)
            }
        }
    }
    public private(set) var webView: WKWebView?
    public let historyStore: SFSlidevURLHistoryStore

    private var drawingsBySlide: [Int: PKDrawing] = [:]
    private var offscreenInkCache: [Int: UIImage] = [:]
    nonisolated(unsafe) private var urlObserver: NSKeyValueObservation?
    nonisolated(unsafe) private var progressObserver: NSKeyValueObservation?
    nonisolated(unsafe) private var memoryObserver: NSObjectProtocol?
    private var scriptHandler: WeakSlidevScriptHandler?

    public var onStateChanged: ((SFSlidevSessionState) -> Void)?
    public var onSlideChanged: ((_ slideIndex: Int, _ drawing: PKDrawing) -> Void)?
    public var onProgressChanged: ((_ progress: Double, _ isLoading: Bool) -> Void)?
    public var onResignFocusRequested: (() -> Void)?

    public init(historyStore: SFSlidevURLHistoryStore = SFSlidevURLHistoryStore()) {
        self.historyStore = historyStore
        super.init()
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMemoryWarning()
            }
        }
    }

    deinit {
        urlObserver?.invalidate()
        progressObserver?.invalidate()
        if let memoryObserver {
            NotificationCenter.default.removeObserver(memoryObserver)
        }
    }

    // MARK: - Lifecycle & Three-State Transitions

    public func open(initialURL: URL? = nil, defaultDockPosition: SFSlidevDockPosition = .left) {
        let wasClosed = (state.displayMode == .closed)
        ensureWebView()
        if wasClosed {
            state.dockPosition = defaultDockPosition
            let target = (state.lastExpandedMode == .float) ? SFSlidevDisplayMode.float : .splitDock
            setDisplayMode(target)
        } else if state.displayMode == .edgeTab {
            restoreFromEdgeTab()
        }
        if let initialURL {
            loadURL(initialURL)
        }
    }

    public func toggleFromToolbox(defaultDockPosition: SFSlidevDockPosition = .left) {
        switch state.displayMode {
        case .closed:
            open(initialURL: nil, defaultDockPosition: defaultDockPosition)
        case .edgeTab:
            restoreFromEdgeTab()
        case .splitDock, .float:
            setDisplayMode(.edgeTab)
        }
    }

    public func restoreFromEdgeTab() {
        let target: SFSlidevDisplayMode = (state.lastExpandedMode == .float) ? .float : .splitDock
        ensureWebView()
        setDisplayMode(target)
    }

    public func setDisplayMode(_ mode: SFSlidevDisplayMode) {
        if mode == .closed {
            close()
            return
        }
        let previous = state.displayMode
        guard previous != mode else { return }

        ensureWebView()
        var next = state
        next.displayMode = mode
        if mode == .splitDock || mode == .float {
            next.lastExpandedMode = mode
        }
        state = next

        if mode == .edgeTab {
            suspendForBackgroundTab()
        } else if previous == .edgeTab {
            resumeFromBackgroundTab()
        }
    }

    public func setDockPosition(_ position: SFSlidevDockPosition) {
        guard state.dockPosition != position else { return }
        state.dockPosition = position
    }

    public func setDockRatio(_ ratio: CGFloat) {
        let clamped = ratio.isFinite ? max(Self.minDockRatio, min(Self.maxDockRatio, ratio)) : 0.35
        guard abs(state.dockRatio - clamped) > 0.0001 else { return }
        state.dockRatio = clamped
    }

    public func setAspectRatioLocked(_ locked: Bool) {
        guard state.aspectRatioLocked != locked else { return }
        state.aspectRatioLocked = locked
    }

    public func setAnnotationEnabled(_ enabled: Bool) {
        guard state.isAnnotationEnabled != enabled else { return }
        state.isAnnotationEnabled = enabled
    }

    public func loadURL(_ url: URL) {
        guard SFSlidevURLResolver.isAllowedURL(url) else { return }
        let wv = ensureWebView()
        let parsedIndex = Self.parseSlideIndex(from: url)
        let shouldResetTotal = state.currentURL?.host != url.host || state.currentURL?.port != url.port
        var next = state
        next.currentURL = url
        next.currentSlideIndex = parsedIndex
        if shouldResetTotal { next.totalSlides = nil }
        state = next
        historyStore.record(url)
        onSlideChanged?(parsedIndex, drawing(for: parsedIndex))
        wv.load(URLRequest(url: url))
    }

    public func close() {
        let preservedMode: SFSlidevDisplayMode = (state.lastExpandedMode == .float) ? .float : .splitDock
        let preservedDock = state.dockPosition
        let preservedRatio = state.dockRatio
        let preservedAspect = state.aspectRatioLocked

        onResignFocusRequested?()
        if let wv = webView {
            wv.endEditing(true)
            wv.resignFirstResponder()
            wv.stopLoading()
            wv.evaluateJavaScript("document.querySelectorAll('video,audio').forEach(m=>{try{m.pause();}catch(e){}});", completionHandler: nil)
            wv.configuration.userContentController.removeScriptMessageHandler(forName: Self.scriptChannelName)
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
            wv.removeFromSuperview()
        }
        urlObserver?.invalidate()
        urlObserver = nil
        progressObserver?.invalidate()
        progressObserver = nil
        scriptHandler = nil
        webView = nil
        drawingsBySlide.removeAll()
        offscreenInkCache.removeAll()

        state = SFSlidevSessionState(
            currentURL: nil,
            currentSlideIndex: 1,
            totalSlides: nil,
            displayMode: .closed,
            lastExpandedMode: preservedMode,
            dockPosition: preservedDock,
            dockRatio: preservedRatio,
            aspectRatioLocked: preservedAspect,
            isAnnotationEnabled: false
        )
    }

    // MARK: - Background Focus & Media Control

    public func suspendForBackgroundTab() {
        onResignFocusRequested?()
        guard let wv = webView else { return }
        wv.endEditing(true)
        wv.resignFirstResponder()
        let js = """
        (function(){
          try { if (document.activeElement && document.activeElement.blur) { document.activeElement.blur(); } } catch (e) {}
          document.querySelectorAll('video,audio').forEach(function(m){
            try { if (!m.paused) { m.dataset.sfPaused = '1'; m.pause(); } } catch (e) {}
          });
        })();
        """
        wv.evaluateJavaScript(js, completionHandler: nil)
    }

    public func resumeFromBackgroundTab() {
        guard let wv = webView else { return }
        let js = """
        (function(){
          document.querySelectorAll('video[data-sf-paused="1"],audio[data-sf-paused="1"]').forEach(function(m){
            try { delete m.dataset.sfPaused; var p = m.play(); if (p && p.catch) { p.catch(function(){}); } } catch (e) {}
          });
        })();
        """
        wv.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - Per-Slide Temporary PencilKit Ink Cache

    public func drawing(for slideIndex: Int) -> PKDrawing {
        drawingsBySlide[max(1, slideIndex)] ?? PKDrawing()
    }

    public var currentDrawing: PKDrawing {
        drawing(for: state.currentSlideIndex)
    }

    public var hasCurrentSlideInk: Bool {
        !(drawingsBySlide[state.currentSlideIndex]?.strokes.isEmpty ?? true)
    }

    public func setDrawing(_ drawing: PKDrawing, for slideIndex: Int? = nil) {
        let key = max(1, slideIndex ?? state.currentSlideIndex)
        if drawing.strokes.isEmpty {
            drawingsBySlide.removeValue(forKey: key)
        } else {
            drawingsBySlide[key] = drawing
        }
        offscreenInkCache.removeValue(forKey: key)
    }

    public func clearCurrentSlideInk() {
        let key = state.currentSlideIndex
        drawingsBySlide.removeValue(forKey: key)
        offscreenInkCache.removeValue(forKey: key)
        onSlideChanged?(key, PKDrawing())
    }

    public func cachedInkImage(for slideIndex: Int) -> UIImage? {
        offscreenInkCache[max(1, slideIndex)]
    }

    public func setCachedInkImage(_ image: UIImage?, for slideIndex: Int) {
        let key = max(1, slideIndex)
        if let image {
            offscreenInkCache[key] = image
        } else {
            offscreenInkCache.removeValue(forKey: key)
        }
    }

    public var offscreenCacheSlideIndicesForTesting: Set<Int> {
        Set(offscreenInkCache.keys)
    }

    /// Drops offscreen raster caches for non-current slides while keeping vector `PKDrawing` data intact.
    public func handleMemoryWarning() {
        let current = state.currentSlideIndex
        offscreenInkCache = offscreenInkCache.filter { $0.key == current }
    }

    // MARK: - Slide Index Parsing & JS Bridge

    public static func parseSlideIndex(from url: URL) -> Int {
        if let fragment = url.fragment, !fragment.isEmpty {
            let pathOnly = fragment.split(separator: "?", maxSplits: 1).first.map(String.init) ?? fragment
            if let num = lastPositiveIntegerSegment(in: pathOnly) {
                return num
            }
        }
        if let num = lastPositiveIntegerSegment(in: url.path) {
            return num
        }
        return 1
    }

    private static func lastPositiveIntegerSegment(in path: String) -> Int? {
        let parts = path.split(separator: "/").reversed()
        for part in parts {
            let s = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty, s.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(s), value > 0 {
                return value
            }
        }
        return nil
    }

    fileprivate func handleNavigationMessage(_ body: Any) {
        guard let dict = body as? [String: Any] else { return }
        var updated = state
        var slideChanged = false

        if let href = dict["url"] as? String, let parsedURL = URL(string: href) {
            let idx = Self.parseSlideIndex(from: parsedURL)
            if idx != updated.currentSlideIndex {
                updated.currentSlideIndex = idx
                slideChanged = true
            }
        }
        if let totalNum = dict["total"] as? NSNumber {
            let total = totalNum.intValue
            updated.totalSlides = total > 0 ? total : nil
        } else if dict["total"] is NSNull {
            updated.totalSlides = nil
        }
        state = updated
        if slideChanged {
            onSlideChanged?(updated.currentSlideIndex, drawing(for: updated.currentSlideIndex))
        }
    }

    private func probeSlidevTotalSlides() {
        guard let wv = webView else { return }
        let js = """
        (function(){
          var t = null;
          try {
            if (window.$slidev && window.$slidev.nav && typeof window.$slidev.nav.total === 'number') {
              t = window.$slidev.nav.total;
            }
          } catch (e) {}
          return { url: location.href, total: t };
        })();
        """
        wv.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self, let result else { return }
            self.handleNavigationMessage(result)
        }
    }

    // MARK: - WKWebView Setup & Process Recovery

    @discardableResult
    private func ensureWebView() -> WKWebView {
        if let existing = webView { return existing }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop

        let handler = WeakSlidevScriptHandler(owner: self)
        self.scriptHandler = handler
        config.userContentController.add(handler, name: Self.scriptChannelName)

        // Hide floating Netlify badges/widgets cleanly inside Slidev presentations.
        let hideNetlifyJS = """
        (function() {
          var css = document.createElement('style');
          css.textContent = 'a[href*="netlify.com"], .netlify-badge, [class*="netlify-badge"], #netlify-identity-widget, iframe[src*="netlify"] { display: none !important; visibility: hidden !important; pointer-events: none !important; }';
          (document.head || document.documentElement).appendChild(css);
          function purge() {
            document.querySelectorAll('a[href*="netlify.com"], .netlify-badge, [class*="netlify-badge"], #netlify-identity-widget').forEach(function(el){ el.remove(); });
          }
          purge();
          var obs = new MutationObserver(purge);
          obs.observe(document.documentElement, { childList: true, subtree: true });
        })();
        """
        config.userContentController.addUserScript(
            WKUserScript(source: hideNetlifyJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        )

        // Observe SPA history changes (pushState / replaceState / popstate / hashchange) to track slide index & total.
        let navObserverJS = """
        (function() {
          if (window.__sfSlidevNavHooked) return;
          window.__sfSlidevNavHooked = true;
          function notify() {
            try {
              var t = (window.$slidev && window.$slidev.nav && typeof window.$slidev.nav.total === 'number')
                ? window.$slidev.nav.total : null;
              window.webkit.messageHandlers.\(Self.scriptChannelName).postMessage({ url: location.href, total: t });
            } catch (e) {}
          }
          ['pushState', 'replaceState'].forEach(function(fn) {
            var orig = history[fn];
            if (typeof orig === 'function') {
              history[fn] = function() {
                var ret = orig.apply(this, arguments);
                setTimeout(notify, 0);
                return ret;
              };
            }
          });
          window.addEventListener('popstate', notify);
          window.addEventListener('hashchange', notify);
          setTimeout(notify, 200);
        })();
        """
        config.userContentController.addUserScript(
            WKUserScript(source: navObserverJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = Self.desktopUserAgent
        wv.allowsBackForwardNavigationGestures = false
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        self.webView = wv

        urlObserver = wv.observe(\.url, options: [.new]) { [weak self] _, change in
            guard let self, let newURL = change.newValue ?? nil else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let idx = Self.parseSlideIndex(from: newURL)
                if idx != self.state.currentSlideIndex {
                    self.state.currentSlideIndex = idx
                    self.onSlideChanged?(idx, self.drawing(for: idx))
                }
                self.probeSlidevTotalSlides()
            }
        }
        progressObserver = wv.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            Task { @MainActor [weak self] in
                self?.onProgressChanged?(view.estimatedProgress, view.isLoading)
            }
        }
        return wv
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onProgressChanged?(1.0, false)
        if let url = webView.url {
            let idx = Self.parseSlideIndex(from: url)
            if idx != state.currentSlideIndex {
                state.currentSlideIndex = idx
                onSlideChanged?(idx, drawing(for: idx))
            }
        }
        probeSlidevTotalSlides()
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onProgressChanged?(1.0, false)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if let url = state.currentURL ?? webView.url {
            webView.load(URLRequest(url: url))
        }
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" || scheme == "blob" || scheme == "data" {
            decisionHandler(navigationAction.targetFrame?.isMainFrame == true ? .cancel : .allow)
            return
        }
        if SFSlidevURLResolver.isAllowedURL(url) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    // MARK: - WKUIDelegate

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil,
           let url = navigationAction.request.url,
           SFSlidevURLResolver.isAllowedURL(url) {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}
