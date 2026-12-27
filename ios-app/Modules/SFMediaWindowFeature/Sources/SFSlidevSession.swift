import UIKit
import WebKit
import SFUIKitDesign

public enum SFSlidevDisplayMode: String, Codable, Equatable, Sendable {
    case closed
    case float
    case edgeTab
}

public enum SFSlidevDrawingMode: String, CaseIterable, Sendable {
    case stylus, line, arrow, rectangle, ellipse, eraseLine
}

public enum SFSlidevDrauuCommand {
    case toggleDrawing(Bool), setMode(SFSlidevDrawingMode), setColor(Int), setWidth(Int), undo, redo, clear

    fileprivate var script: String {
        switch self {
        case .toggleDrawing(let value): return "toggleDrawing(\(value))"
        case .setMode(let mode): return "setMode('\(mode.rawValue)')"
        case .setColor(let index): return "setColor(\(index))"
        case .setWidth(let size): return "setWidth(\(size))"
        case .undo: return "undo()"
        case .redo: return "redo()"
        case .clear: return "clear()"
        }
    }
}

public struct SFSlidevDrauuState: Equatable, Sendable {
    public let isAvailable, isEnabled, canUndo, canRedo, canClear: Bool
    public let mode: SFSlidevDrawingMode
    public let colorIndex: Int

    public init(message: [String: Any] = [:]) {
        isAvailable = message["available"] as? Bool == true
        isEnabled = isAvailable && message["enabled"] as? Bool == true
        mode = SFSlidevDrawingMode(rawValue: message["mode"] as? String ?? "") ?? .stylus
        let index = message["colorIndex"] as? Int ?? 0
        colorIndex = (0...6).contains(index) ? index : 0
        canUndo = isEnabled && message["canUndo"] as? Bool == true
        canRedo = isEnabled && message["canRedo"] as? Bool == true
        canClear = isEnabled && message["canClear"] as? Bool == true
    }
}

public struct SFSlidevSessionState: Equatable, Sendable {
    public var currentURL: URL?
    public var currentSlideIndex: Int = 1          // 1-based，优先从 URL 路径/Hash 解析
    public var totalSlides: Int? = nil             // 无法读取时为 nil，胶囊降级显示 "P\(currentSlideIndex)"
    public var displayMode: SFSlidevDisplayMode = .closed
    public var aspectRatioLocked: Bool = true      // float 态是否锁 16:9
    public var drauu = SFSlidevDrauuState()
    public var isCurrentURLBookmarked = false
    public var currentBookmarkTitle: String? = nil

    public init(
        currentURL: URL? = nil,
        currentSlideIndex: Int = 1,
        totalSlides: Int? = nil,
        displayMode: SFSlidevDisplayMode = .closed,
        aspectRatioLocked: Bool = true,
        isCurrentURLBookmarked: Bool = false,
        currentBookmarkTitle: String? = nil
    ) {
        self.currentURL = currentURL
        self.currentSlideIndex = max(1, currentSlideIndex)
        if let totalSlides, totalSlides > 0 {
            self.totalSlides = totalSlides
        } else {
            self.totalSlides = nil
        }
        self.displayMode = displayMode
        self.aspectRatioLocked = aspectRatioLocked
        self.isCurrentURLBookmarked = isCurrentURLBookmarked
        self.currentBookmarkTitle = currentBookmarkTitle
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

        // Only the authority can contain a host:port pair. Paths and queries may contain colons.
        let authority = trimmed.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        guard !authority.isEmpty else { return nil }
        let host = authority.prefix { $0 != ":" }
        guard !host.isEmpty else { return nil }
        if host.count < authority.count {
            let port = authority.dropFirst(host.count + 1)
            guard !port.isEmpty, port.utf8.allSatisfy({ (48...57).contains($0) }),
                  UInt16(port) != nil else { return nil }
        }
        let scheme = isTrustedLocalHost(String(host)) ? "http" : "https"
        guard let url = URL(string: "\(scheme)://\(trimmed)"), isAllowedURL(url) else {
            return nil
        }
        return url
    }
}

@MainActor
public final class SFSlidevBookmarkStore {
    public struct Item {
        public let url: URL
        public let title: String
    }

    private let defaults: UserDefaults
    private let storageKey = "sf.slidev.bookmarks.v1"
    public private(set) var items: [Item] = []

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var seen = Set<String>()
        for row in defaults.array(forKey: storageKey) as? [[String: String]] ?? [] {
            guard let url = URL(string: row["url"] ?? ""), let key = key(url),
                  seen.insert(key).inserted else { continue }
            items.append(Item(url: url, title: row["title"] ?? url.absoluteString))
        }
    }

    private func key(_ url: URL) -> String? {
        guard SFSlidevURLResolver.isAllowedURL(url),
              !SFBrowserURLPolicy.isSensitiveURL(url.absoluteString) else { return nil }
        return SFBrowserURLPolicy.canonicalKey(for: url.absoluteString)
    }

    private func index(_ url: URL) -> Int? {
        guard let target = key(url) else { return nil }
        return items.firstIndex { key($0.url) == target }
    }

    public func contains(_ url: URL) -> Bool { index(url) != nil }

    public func title(for url: URL) -> String? {
        guard let i = index(url) else { return nil }
        return items[i].title
    }

    private func persist() {
        defaults.set(items.map { ["url": $0.url.absoluteString, "title": $0.title] }, forKey: storageKey)
    }

    @discardableResult
    public func toggle(_ url: URL, title: String? = nil) -> Bool? {
        guard key(url) != nil else { return nil }
        if let i = index(url) {
            items.remove(at: i)
            persist()
            return false
        }
        var name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.hasSuffix(" - Slidev") { name.removeLast(" - Slidev".count) }
        items.insert(Item(url: url, title: name.isEmpty ? (url.host ?? "") + url.path : name), at: 0)
        persist()
        return true
    }

    public func rename(_ url: URL, title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = index(url) else { return }
        items[i] = Item(url: items[i].url, title: name)
        persist()
    }
}

/// Persists the most recent 5 deduplicated Slidev URLs (skipping sensitive tokens).
public final class SFSlidevURLHistoryStore {
    public static let defaultsKey = "sf.slidev.recentURLs.v1"
    public static let maxItems = 5

    fileprivate let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func loadURLs() -> [URL] {
        guard let list = defaults.stringArray(forKey: Self.defaultsKey) else { return [] }
        var seen = Set<String>()
        var urls: [URL] = []
        for raw in list {
            guard let url = SFSlidevURLResolver.resolve(raw),
                  !SFBrowserURLPolicy.isSensitiveURL(url.absoluteString),
                  let key = SFBrowserURLPolicy.canonicalKey(for: url.absoluteString),
                  seen.insert(key).inserted else { continue }
            urls.append(url)
            if urls.count == Self.maxItems { break }
        }
        return urls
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
        guard message.frameInfo.isMainFrame else { return }
        Task { @MainActor [weak owner] in
            guard let owner, let source = message.webView, source === owner.webView else { return }
            owner.handleNavigationMessage(message.body)
        }
    }
}

/// Keeps a single `WKWebView` alive across `float` and `edgeTab` transitions
/// without reloading or losing slide progress and SVG drawings.
@MainActor
public final class SFSlidevSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static let scriptChannelName = "sfSlidevNav"
    private static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    public private(set) var contentRevision: UInt64 = 0
    public private(set) var state: SFSlidevSessionState = SFSlidevSessionState() {
        didSet {
            if state != oldValue {
                if state.currentURL != oldValue.currentURL
                    || state.currentSlideIndex != oldValue.currentSlideIndex
                    || state.drauu != oldValue.drauu {
                    contentRevision &+= 1
                }
                onStateChanged?(state)
            }
        }
    }
    public private(set) var webView: WKWebView?
    public let historyStore: SFSlidevURLHistoryStore

    public let bookmarkStore: SFSlidevBookmarkStore
    nonisolated(unsafe) private var urlObserver: NSKeyValueObservation?
    nonisolated(unsafe) private var progressObserver: NSKeyValueObservation?
    private var lastRecovery = -Double.infinity

    public var onStateChanged: ((SFSlidevSessionState) -> Void)?
    public var onProgressChanged: ((_ progress: Double, _ isLoading: Bool) -> Void)?
    public var onResignFocusRequested: (() -> Void)?

    public init(historyStore: SFSlidevURLHistoryStore = SFSlidevURLHistoryStore()) {
        self.historyStore = historyStore
        self.bookmarkStore = SFSlidevBookmarkStore(defaults: historyStore.defaults)
        super.init()
    }

    deinit {
        urlObserver?.invalidate()
        progressObserver?.invalidate()
    }

    // MARK: - Lifecycle & Pure Float Transitions

    public func open(initialURL: URL? = nil) {
        let wasClosed = (state.displayMode == .closed)
        ensureWebView()
        if wasClosed || state.displayMode == .edgeTab {
            setDisplayMode(.float)
        }
        if let initialURL {
            loadURL(initialURL)
        }
    }

    public func toggleFromToolbox() {
        switch state.displayMode {
        case .closed:
            open(initialURL: nil)
        case .edgeTab:
            restoreFromEdgeTab()
        case .float:
            setDisplayMode(.edgeTab)
        }
    }

    public func restoreFromEdgeTab() {
        ensureWebView()
        setDisplayMode(.float)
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
        state = next

        if mode == .edgeTab {
            suspendForBackgroundTab()
        } else if previous == .edgeTab {
            resumeFromBackgroundTab()
        }
    }

    public func setAspectRatioLocked(_ locked: Bool) {
        guard state.aspectRatioLocked != locked else { return }
        state.aspectRatioLocked = locked
    }

    public func refreshBookmarkMetadata() {
        var next = state
        if let url = next.currentURL {
            next.isCurrentURLBookmarked = bookmarkStore.contains(url)
            next.currentBookmarkTitle = bookmarkStore.title(for: url)
        } else {
            next.isCurrentURLBookmarked = false
            next.currentBookmarkTitle = nil
        }
        state = next
    }

    public func toggleCurrentURLBookmark() -> Bool? {
        guard let url = state.currentURL else { return nil }
        return toggleBookmark(url)
    }

    public func toggleBookmark(_ url: URL) -> Bool? {
        let result = bookmarkStore.toggle(url, title: webView?.url == url ? webView?.title : nil)
        refreshBookmarkMetadata()
        return result
    }

    public func send(_ command: SFSlidevDrauuCommand) {
        webView?.evaluateJavaScript("window.__sfDrauuBridge?.\(command.script)", completionHandler: nil)
    }

    public var pencilOnly = true {
        didSet {
            webView?.evaluateJavaScript("window.__sfDrauuPencilOnly = \(pencilOnly)", completionHandler: nil)
        }
    }

    public func loadURL(_ url: URL) {
        guard SFSlidevURLResolver.isAllowedURL(url) else { return }
        let wv = ensureWebView()
        let parsedIndex = Self.parseSlideIndex(from: url)
        contentRevision &+= 1
        var next = state
        next.currentURL = url
        next.isCurrentURLBookmarked = bookmarkStore.contains(url)
        next.currentBookmarkTitle = bookmarkStore.title(for: url)
        next.drauu = SFSlidevDrauuState()
        next.currentSlideIndex = parsedIndex
        next.totalSlides = nil
        state = next
        historyStore.record(url)
        wv.load(URLRequest(url: url))
    }

    public func close() {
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
        lastRecovery = -Double.infinity
        webView = nil

        state = SFSlidevSessionState(
            currentURL: nil,
            currentSlideIndex: 1,
            totalSlides: nil,
            displayMode: .closed,
            aspectRatioLocked: preservedAspect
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
        guard let dict = body as? [String: Any],
              let href = dict["url"] as? String, let parsedURL = URL(string: href),
              parsedURL == webView?.url else { return }
        if dict["type"] as? String == "drauuState" {
            let next = SFSlidevDrauuState(message: dict)
            if next != state.drauu { state.drauu = next }
            return
        }
        var updated = state
        guard parsedURL == state.currentURL else { return }
        updated.currentSlideIndex = Self.parseSlideIndex(from: parsedURL)
        if let totalNum = dict["total"] as? NSNumber {
            let total = totalNum.intValue
            updated.totalSlides = total > 0 ? total : nil
        } else if dict["total"] is NSNull {
            updated.totalSlides = nil
        }
        state = updated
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
        wv.evaluateJavaScript(js) { [weak self, weak wv] result, _ in
            guard let self, let wv, self.webView === wv, let result else { return }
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
        config.userContentController.add(handler, name: Self.scriptChannelName)

        // Block Netlify edge-injected HUD badges via WKContentRuleList + DOM fallback.
        SFWebBadgeBlocker.install(on: config.userContentController)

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
        config.userContentController.addUserScript(
            WKUserScript(source: Self.drauuBridge, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )

        // Scope to Slidev's player, including its inline black letterbox background.
        let playerMargins = """
        (() => {
          const style = document.createElement('style')
          style.textContent = `
            html:has(#page-root #slide-container #slide-content),
            body:has(#page-root #slide-container #slide-content),
            #app:has(#page-root #slide-container #slide-content),
            #page-root:has(#slide-container #slide-content),
            #page-root #slide-container:has(#slide-content) {
              background-color: transparent !important;
            }`
          document.head.appendChild(style)
        })()
        """
        config.userContentController.addUserScript(
            WKUserScript(source: playerMargins, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.underPageBackgroundColor = .clear
        wv.customUserAgent = Self.desktopUserAgent
        wv.allowsBackForwardNavigationGestures = false
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        self.webView = wv

        urlObserver = wv.observe(\.url, options: [.new]) { [weak self] view, change in
            guard let newURL = change.newValue ?? nil else { return }
            Task { @MainActor [weak self, weak view] in
                guard let self, let view, self.webView === view, view.url == newURL, SFSlidevURLResolver.isAllowedURL(newURL) else { return }
                var next = self.state
                next.currentURL = newURL
                next.isCurrentURLBookmarked = self.bookmarkStore.contains(newURL)
                next.currentBookmarkTitle = self.bookmarkStore.title(for: newURL)
                next.currentSlideIndex = Self.parseSlideIndex(from: newURL)
                self.state = next
                self.probeSlidevTotalSlides()
            }
        }
        progressObserver = wv.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            Task { @MainActor [weak self, weak view] in
                guard let self, let view, self.webView === view else { return }
                self.onProgressChanged?(view.estimatedProgress, view.isLoading)
            }
        }
        return wv
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard self.webView === webView else { return }
        contentRevision &+= 1
        var next = state
        next.totalSlides = nil
        next.drauu = SFSlidevDrauuState()
        state = next
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard self.webView === webView else { return }
        onProgressChanged?(1.0, false)
        webView.evaluateJavaScript("window.__sfDrauuPencilOnly = \(pencilOnly)", completionHandler: nil)
        if state.displayMode == .edgeTab { suspendForBackgroundTab() }
        if let url = webView.url {
            let idx = Self.parseSlideIndex(from: url)
            if idx != state.currentSlideIndex {
                state.currentSlideIndex = idx
            }
        }
        contentRevision &+= 1
        probeSlidevTotalSlides()
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard self.webView === webView, (error as NSError).code != NSURLErrorCancelled else { return }
        onProgressChanged?(1.0, false)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        contentRevision &+= 1
        state.drauu = SFSlidevDrauuState()
        let now = CACurrentMediaTime()
        guard now - lastRecovery > 15, let url = state.currentURL ?? webView.url,
              SFSlidevURLResolver.isAllowedURL(url) else {
            onProgressChanged?(1.0, false)
            return
        }
        lastRecovery = now
        webView.load(URLRequest(url: url))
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
        if self.webView === webView, navigationAction.targetFrame == nil,
           let url = navigationAction.request.url,
           SFSlidevURLResolver.isAllowedURL(url) {
            webView.load(navigationAction.request)
        }
        return nil
    }
}

private extension SFSlidevSession {
    static let drauuBridge = #"""
    (() => {
      if (window.__sfDrauuBridge) return
      window.__sfDrauuPencilOnly = true
      const modes = {
        stylus: 'Draw with stylus', line: 'Draw a line', arrow: 'Draw an arrow',
        rectangle: 'Draw a rectangle', ellipse: 'Draw an ellipse', eraseLine: 'Erase'
      }
      const button = (title, root = document) => root?.querySelector('button[title="' + title + '"]')
      const toolbar = () => button(modes.stylus)?.closest('.fixed') ?? null
      const colors = bar => [...bar.querySelectorAll('button[title="Set brush color"]')]
      const close = bar => button('Drawing unpinned', bar) || button('Drawing pinned', bar)
      const usable = b => b && !b.disabled && !b.classList.contains('disabled')
      const hide = el => {
        if (!el) return
        for (const [key, value] of Object.entries({opacity:'0', 'pointer-events':'none', left:'-9999px', top:'-9999px'}))
          if (el.style.getPropertyValue(key) !== value || el.style.getPropertyPriority(key) !== 'important')
            el.style.setProperty(key, value, 'important')
      }
      let previous = '', colorIndex = 0
      function sync() {
        const bar = toolbar()
        hide(bar)
        const available = !!(bar || button('Show drawing toolbar') || button('Hide drawing toolbar'))
        const enabled = !!(bar && (close(bar) || button('Hide drawing toolbar')))
        const mode = Object.keys(modes).find(k => {
          const b = button(modes[k], bar)
          return b && !b.classList.contains('shallow')
        }) || 'stylus'
        if (bar) {
          const selected = colors(bar).findIndex(b => b.classList.contains('active'))
          if (selected >= 0) colorIndex = selected
        }
        const can = title => !!(enabled && usable(button(title, bar)))
        const state = {type:'drauuState', url:location.href, available, enabled, mode, colorIndex,
          canUndo:can('Undo'), canRedo:can('Redo'), canClear:can('Delete')}
        const json = JSON.stringify(state)
        if (previous !== json) {
          previous = json
          window.webkit.messageHandlers.sfSlidevNav.postMessage(state)
        }
      }
      // Ignore stroke path mutations. Vue can also replace the entire toolbar.
      new MutationObserver(records => {
        if (records.some(r => r.target.closest?.('.fixed') || r.target.matches?.('button[title]') ||
          (r.type === 'childList' && [...r.addedNodes, ...r.removedNodes].some(n =>
            n.matches?.('button,.fixed') || n.querySelector?.('button[title]'))))) sync()
      }).observe(document.documentElement, {subtree:true, childList:true, attributes:true,
        attributeFilter:['class','disabled','title','style']})

      // 51.8.2 DrawingLayer is an unlabelled SVG mounted on the slide container.
      const layer = 'svg#drauu,svg.drauu,svg[data-drauu],.slidev-slide-content > svg.absolute.w-full.h-full.top-0'
      function filterPointer(e) {
        if (window.__sfDrauuPencilOnly && e.pointerType === 'touch' && e.target.closest?.(layer))
          e.stopImmediatePropagation()
      }
      for (const name of ['pointerdown','pointermove','pointerup'])
        document.addEventListener(name, filterPointer, true)

      // Floating Vue teleports the width slider outside the draggable toolbar.
      let widthRequest = 0
      function setWidth(size) {
        const trigger = button('Adjust stroke width', toolbar()) ||
            toolbar()?.querySelector('button[data-original-title="Adjust stroke width"]')
        if (!trigger) return
        const id = ++widthRequest
        const selector = 'input[type="range"][min="1"][max="15"]'
        const existing = new Set(document.querySelectorAll(selector))
        trigger.dispatchEvent(new MouseEvent('mouseenter'))
        trigger.click()
        function apply(retries) {
          if (id !== widthRequest) return
          const popper = document.getElementById(trigger.getAttribute('aria-describedby') || '')
          const slider = popper?.querySelector(selector) || toolbar()?.querySelector(selector) ||
            [...document.querySelectorAll(selector)].find(s => !existing.has(s) && s.closest('.v-popper__popper'))
          if (!slider && retries) return requestAnimationFrame(() => apply(retries - 1))
          if (slider) {
            hide(slider.closest('.v-popper__popper'))
            slider.value = Math.min(15, Math.max(1, size))
            for (const kind of ['input','change']) slider.dispatchEvent(new Event(kind, {bubbles:true}))
          }
          trigger.dispatchEvent(new MouseEvent('mouseleave'))
        }
        apply(45)
      }
      const action = name => {
        const b = button(name, toolbar())
        if (usable(b)) b.click()
      }
      window.__sfDrauuBridge = {
        toggleDrawing(enable) {
          const off = close(toolbar()) || button('Hide drawing toolbar')
          if (!!off === enable) return
          const target = enable ? button('Show drawing toolbar') : off
          if (target) target.click()
          else document.dispatchEvent(new KeyboardEvent('keydown', {key:'d',code:'KeyD',bubbles:true}))
        },
        setMode: mode => { if (Object.hasOwn(modes, mode)) action(modes[mode]) },
        setColor(value) {
          const bar = toolbar()
          if (!bar) return
          const list = colors(bar)
          if (Number.isInteger(value)) return list[value]?.click()
          if (!/^#[0-9a-f]{6}$/i.test(value)) return
          const rgb = 'rgb(' + value.slice(1).match(/../g).map(x => parseInt(x,16)).join(', ') + ')'
          list.find(b => getComputedStyle(b.lastElementChild).backgroundColor === rgb)?.click()
        },
        setWidth, undo:() => action('Undo'), redo:() => action('Redo'), clear:() => action('Delete')
      }
      sync()
    })()
    """#
}
