import UIKit
import WebKit
import SFModel

/// One isolated, local-only KaTeX render that measures the formula's natural size,
/// avoids clipping, waits for font painting, and captures a crisp Retina snapshot.
final class KaTeXRenderTask: NSObject, WKNavigationDelegate {
    struct Output {
        let image: CGImage
        let naturalSize: CGSize
        let parseError: String?
    }

    private let item: SFFormulaItem
    private let bucket: Int
    private let completion: (Output?) -> Void
    private var webView: WKWebView?
    private var timeoutWork: DispatchWorkItem?
    private var finished = false

    init(item: SFFormulaItem, bucket: Int, completion: @escaping (Output?) -> Void) {
        self.item = item
        self.bucket = bucket
        self.completion = completion
    }

    func start() {
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") else {
            finish(nil)
            return
        }
        // Start generously sized so KaTeX can lay out wide/tall expressions without initial clipping.
        let initialSize = CGSize(
            width: max(320, item.worldRect.width * 2),
            height: max(180, item.worldRect.height * 2)
        )
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(origin: .zero, size: initialSize), configuration: config)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        // Keep alpha = 1.0 so WKWebView.takeSnapshot produces full-opacity glyphs;
        // inserting at index 0 hides it behind the opaque root view controller.
        view.alpha = 1.0
        view.navigationDelegate = self
        // Attach behind the root view inside the active UIWindow so WebKit does NOT
        // suspend requestAnimationFrame, font loading, or takeSnapshot compositing.
        if let window = Self.activeWindow() {
            window.insertSubview(view, at: 0)
        }
        webView = view

        let timeout = DispatchWorkItem { [weak self] in
            self?.finish(nil)
        }
        timeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: timeout)

        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    private static func activeWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes where scene.activationState == .foregroundActive {
            if let key = scene.windows.first(where: { $0.isKeyWindow }) {
                return key
            }
            if let first = scene.windows.first {
                return first
            }
        }
        return scenes.flatMap(\.windows).first
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !finished else { return }
        let argb = item.tintARGB
        let color = String(
            format: "rgba(%u,%u,%u,%.4f)",
            (argb >> 16) & 255,
            (argb >> 8) & 255,
            argb & 255,
            Double((argb >> 24) & 255) / 255.0
        )
        let bgARGB = item.bgColorARGB
        let hasBg = ((bgARGB >> 24) & 255) > 0
        let bgColor = hasBg
            ? String(
                format: "rgba(%u,%u,%u,%.4f)",
                (bgARGB >> 16) & 255,
                (bgARGB >> 8) & 255,
                bgARGB & 255,
                Double((bgARGB >> 24) & 255) / 255.0
            )
            : "transparent"
        let sanitized = SFLatexSanitizer.sanitize(item.latex)
        let script = """
        const el = document.getElementById('formula');
        if (hasBg) {
          el.style.backgroundColor = bgColor;
          el.style.borderRadius = '10px';
          el.style.padding = '8px 10px';
          el.style.border = '0.5px solid rgba(15,23,42,0.08)';
        } else {
          el.style.backgroundColor = 'transparent';
          el.style.borderRadius = '0px';
          el.style.border = 'none';
        }
        if (typeof window.__sfRenderKaTeX === 'function') {
          return await window.__sfRenderKaTeX(latex, size, color, displayMode, false);
        }
        el.style.fontSize = size + 'px';
        el.style.color = color;
        katex.render(latex, el, {displayMode: displayMode, throwOnError: false, strict: 'ignore', trust: false});
        if (document.fonts && document.fonts.ready) { await document.fonts.ready; }
        const r = el.getBoundingClientRect();
        return { ok: true, width: Math.ceil(Math.max(el.scrollWidth, r.width)), height: Math.ceil(Math.max(el.scrollHeight, r.height)), error: '' };
        """
        let args: [String: Any] = [
            "latex": sanitized,
            "size": Double(max(12, item.fontSize)),
            "color": color,
            "displayMode": true,
            "hasBg": hasBg,
            "bgColor": bgColor
        ]
        webView.callAsyncJavaScript(script, arguments: args, in: nil, in: .page) { [weak self] result in
            guard let self = self, !self.finished else { return }
            guard case .success(let raw) = result,
                  let dict = raw as? [String: Any] else {
                self.finish(nil)
                return
            }

            let rawW = (dict["width"] as? NSNumber)?.doubleValue ?? Double(self.item.worldRect.width)
            let rawH = (dict["height"] as? NSNumber)?.doubleValue ?? Double(self.item.worldRect.height)
            let errorStr = (dict["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }

            let measuredW = max(32.0, min(2048.0, rawW))
            let measuredH = max(24.0, min(1024.0, rawH))
            let naturalSize = CGSize(width: measuredW, height: measuredH)

            let screenScale = max(1.0, webView.window?.screen.scale ?? UIScreen.main.scale)
            let desiredScale = max(CGFloat(self.bucket), screenScale)
            let maxByEdge = 4096.0 / max(naturalSize.width, naturalSize.height)
            let maxByArea = sqrt(4_194_304.0 / max(1.0, naturalSize.width * naturalSize.height))
            let effectiveScale = max(0.5, min(desiredScale, maxByEdge, maxByArea))
            let renderZoom = max(1.0, effectiveScale / screenScale)
            let zoomedSize = CGSize(
                width: ceil(naturalSize.width * renderZoom),
                height: ceil(naturalSize.height * renderZoom)
            )

            // Vector-zoom WebKit via `pageZoom` so glyphs/radicals rasterize at full target DPI,
            // while still clamping `snapshotWidth` for huge formulas to honor the 4M-pixel budget.
            webView.pageZoom = renderZoom
            webView.frame = CGRect(origin: .zero, size: zoomedSize)
            webView.setNeedsLayout()
            webView.layoutIfNeeded()

            let snapshotWidthPt = (effectiveScale < screenScale)
                ? (naturalSize.width * effectiveScale / screenScale)
                : zoomedSize.width

            let takeShot: () -> Void = { [weak self, weak webView] in
                guard let self = self, !self.finished, let webView = webView else { return }
                let config = WKSnapshotConfiguration()
                config.rect = CGRect(origin: .zero, size: zoomedSize)
                config.afterScreenUpdates = true
                // `snapshotWidth` is in points and WKWebView multiplies by `screenScale` for pixel output.
                config.snapshotWidth = NSNumber(value: Double(snapshotWidthPt))

                webView.takeSnapshot(with: config) { [weak self] image, _ in
                    guard let self = self, !self.finished else { return }
                    guard let cg = image?.cgImage, cg.width > 0, cg.height > 0 else {
                        self.finish(nil)
                        return
                    }
                    self.finish(Output(image: cg, naturalSize: naturalSize, parseError: errorStr))
                }
            }

            if renderZoom > 1.01 {
                // Wait one WebContent rAF round-trip so zoomed vector tiles commit before snapshotting.
                let syncScript = "await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))); return true;"
                webView.callAsyncJavaScript(syncScript, arguments: [:], in: nil, in: .page) { [weak self] _ in
                    guard let self = self, !self.finished else { return }
                    takeShot()
                }
            } else {
                DispatchQueue.main.async(execute: takeShot)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(nil)
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        timeoutWork?.cancel()
        timeoutWork = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
    }

    private func finish(_ output: Output?) {
        guard !finished else { return }
        finished = true
        timeoutWork?.cancel()
        timeoutWork = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        completion(output)
    }
}
