import UIKit
import WebKit
import SFModel

/// Strongly typed, collision-free cache key for offscreen KaTeX formula thumbnails.
public struct SFFormulaRenderKey: Hashable {
    public let latex: String
    public let fontSize: Int
    public let isDark: Bool
    /// Floored to a 16pt bucket (minimum 16pt) so minor width jitter reuses cached bitmaps.
    public let maxWidth: Int
    public let displayMode: Bool

    public init(latex: String, fontSize: Int, isDark: Bool, maxWidth: Int, displayMode: Bool) {
        self.latex = latex
        self.fontSize = max(1, fontSize)
        self.isDark = isDark
        let clampedWidth = max(16, maxWidth)
        self.maxWidth = (clampedWidth / 16) * 16
        self.displayMode = displayMode
    }

    /// Length-prefixed cache key string so formulas containing `|` or `:` never collide.
    public var cacheKeyString: NSString {
        "\(fontSize):\(isDark ? 1 : 0):\(maxWidth):\(displayMode ? 1 : 0):\(latex.utf8.count):\(latex)" as NSString
    }
}

/// Shared offscreen single-WKWebView serial KaTeX renderer with bounded `NSCache`
/// and automatic WebContent crash recovery (100% pure UIKit, never uses `pageZoom`).
@MainActor
public final class SFFormulaThumbnailRenderer: NSObject, WKNavigationDelegate {
    private static let initialCanvasSize = CGSize(width: 1200, height: 240)
    private static let maxCanvasWidth: CGFloat = 1400
    private static let maxCanvasHeight: CGFloat = 360

    private let webView: WKWebView
    private let cache = NSCache<NSString, UIImage>()
    private var isReady = false
    private var didStartLoading = false
    private var isUnavailable = false
    private var isRendering = false
    private var renderTicket = UUID()
    private var inFlightKey: SFFormulaRenderKey?
    private var queue: [SFFormulaRenderKey] = []
    private var callbacks: [SFFormulaRenderKey: [(UIImage?) -> Void]] = [:]
    private var lastRecoveryTime: CFTimeInterval = -.greatestFiniteMagnitude

    public override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(
            frame: CGRect(x: -2000, y: -2000, width: Self.initialCanvasSize.width, height: Self.initialCanvasSize.height),
            configuration: config
        )
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        // Keep alpha = 1.0 so WKWebView.takeSnapshot rasterizes crisp full-opacity glyphs.
        view.alpha = 1.0
        self.webView = view
        super.init()

        cache.countLimit = 300
        webView.navigationDelegate = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleMemoryWarning(_:)),
            name: UIApplication.didReceiveMemoryWarningNotification, object: nil
        )
    }

    @objc nonisolated private func handleMemoryWarning(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.clearCache() }
    }

    public func invalidate() {
        NotificationCenter.default.removeObserver(self)
        clearCache()
        isUnavailable = true
        isReady = false
        failAllPending()
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    /// Attaches the offscreen WebView inside an active view hierarchy so WebKit runs fonts/rAF/snapshot.
    public func attach(to hostView: UIView) {
        guard !isUnavailable else { return }
        if webView.superview !== hostView {
            webView.frame = CGRect(
                x: -2000,
                y: -2000,
                width: max(Self.initialCanvasSize.width, webView.bounds.width),
                height: max(Self.initialCanvasSize.height, webView.bounds.height)
            )
            hostView.insertSubview(webView, at: 0)
        }
        guard !didStartLoading else { return }
        didStartLoading = true
        loadKaTeXDocument()
    }

    public func cachedImage(for key: SFFormulaRenderKey) -> UIImage? {
        cache.object(forKey: key.cacheKeyString)
    }

    public func clearCache() {
        cache.removeAllObjects()
    }

    public func storeCachedImageForTesting(_ image: UIImage, for key: SFFormulaRenderKey) {
        cache.setObject(image, forKey: key.cacheKeyString)
    }

    /// Renders `key` asynchronously, calling `completion` synchronously on cache hit.
    /// Identical keys coalesce callbacks and newly requested keys are prioritized for fast scrolling.
    public func render(key: SFFormulaRenderKey, completion: @escaping (UIImage?) -> Void) {
        if isUnavailable {
            completion(nil)
            return
        }
        if let cached = cachedImage(for: key) {
            completion(cached)
            return
        }
        callbacks[key, default: []].append(completion)
        if inFlightKey != key {
            if let existingIdx = queue.firstIndex(of: key) {
                queue.remove(at: existingIdx)
            }
            // Prioritize newly requested visible items near the front of the serial queue.
            queue.insert(key, at: 0)
        }
        drainQueue()
    }

    // MARK: - Loading & Queue

    private func loadKaTeXDocument() {
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") else {
            isUnavailable = true
            failAllPending()
            return
        }
        isUnavailable = false
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    private func failAllPending() {
        let pending = callbacks
        callbacks.removeAll()
        queue.removeAll()
        inFlightKey = nil
        isRendering = false
        renderTicket = UUID()
        for (_, list) in pending {
            for cb in list { cb(nil) }
        }
    }

    private func finishKey(_ key: SFFormulaRenderKey, image: UIImage?) {
        if let image {
            cache.setObject(image, forKey: key.cacheKeyString)
        }
        let waiters = callbacks.removeValue(forKey: key) ?? []
        for cb in waiters {
            cb(image)
        }
    }

    private func drainQueue() {
        guard isReady, !isRendering, !queue.isEmpty else { return }
        let key = queue.removeFirst()
        if let cached = cachedImage(for: key) {
            finishKey(key, image: cached)
            drainQueue()
            return
        }
        let sanitized = SFLatexSanitizer.sanitize(key.latex)
        guard !sanitized.isEmpty else {
            finishKey(key, image: nil)
            drainQueue()
            return
        }

        isRendering = true
        inFlightKey = key
        let ticket = UUID()
        renderTicket = ticket

        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            guard let self, self.renderTicket == ticket, self.isRendering else { return }
            self.renderTicket = UUID()
            self.inFlightKey = nil
            self.isRendering = false
            self.finishKey(key, image: nil)
            self.drainQueue()
        }

        let color = key.isDark ? "#f1f5f9" : "#0f172a"
        let script = """
        if (typeof window.__sfRenderKaTeX === 'function') {
          return await window.__sfRenderKaTeX(latex, fontSize, color, displayMode, false);
        }
        return { ok: false, width: 0, height: 0 };
        """
        let args: [String: Any] = [
            "latex": sanitized,
            "fontSize": key.fontSize,
            "color": color,
            "displayMode": key.displayMode
        ]
        webView.callAsyncJavaScript(script, arguments: args, in: nil, in: .page) { [weak self] result in
            guard let self, self.renderTicket == ticket else { return }
            guard case .success(let raw) = result,
                  let dict = raw as? [String: Any],
                  (dict["ok"] as? Bool) == true,
                  let rawW = (dict["width"] as? NSNumber)?.doubleValue,
                  let rawH = (dict["height"] as? NSNumber)?.doubleValue,
                  rawW.isFinite, rawH.isFinite,
                  rawW > 0, rawH > 0 else {
                self.inFlightKey = nil
                self.isRendering = false
                self.finishKey(key, image: nil)
                self.drainQueue()
                return
            }

            let captureW = min(Self.maxCanvasWidth, max(16, ceil(CGFloat(rawW)) + 8))
            let captureH = min(Self.maxCanvasHeight, max(16, ceil(CGFloat(rawH)) + 8))
            if self.webView.bounds.width < captureW || self.webView.bounds.height < captureH {
                self.webView.frame = CGRect(
                    x: -2000,
                    y: -2000,
                    width: max(self.webView.bounds.width, captureW),
                    height: max(self.webView.bounds.height, captureH)
                )
                self.webView.layoutIfNeeded()
            }

            let cfg = WKSnapshotConfiguration()
            cfg.rect = CGRect(x: 0, y: 0, width: captureW, height: captureH)
            cfg.afterScreenUpdates = true
            self.webView.takeSnapshot(with: cfg) { [weak self] img, _ in
                guard let self, self.renderTicket == ticket else { return }
                self.inFlightKey = nil
                self.isRendering = false
                self.finishKey(key, image: img)
                self.drainQueue()
            }
        }
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        isUnavailable = false
        isReady = true
        drainQueue()
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        isUnavailable = true
        isReady = false
        failAllPending()
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        isUnavailable = true
        isReady = false
        failAllPending()
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        isReady = false
        renderTicket = UUID()
        isRendering = false
        if let key = inFlightKey {
            if !queue.contains(key) {
                queue.insert(key, at: 0)
            }
            inFlightKey = nil
        }
        let now = CACurrentMediaTime()
        guard now - lastRecoveryTime > 10.0 else {
            isUnavailable = true
            failAllPending()
            return
        }
        lastRecoveryTime = now
        loadKaTeXDocument()
    }
}
