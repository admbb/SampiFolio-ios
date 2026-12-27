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
        let pageZoom: CGFloat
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
        guard !finished, webView == nil else { return }
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") else {
            finish(nil)
            return
        }
        // Start generously sized so KaTeX can lay out wide/tall expressions without initial clipping.
        let initialSize = CGSize(
            width: min(4096, max(320, item.worldRect.width * 2)),
            height: min(4096, max(180, item.worldRect.height * 2))
        )
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(origin: .zero, size: initialSize), configuration: config)
        view.pageZoom = 1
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
        let screen = max(1, webView.window?.screen.scale ?? UIScreen.main.scale)
        let base = max(12, item.fontSize)
        let script = """
        return await window.__sfRenderKaTeX(latex, size, color, true, false, atlas);
        """
        func measure(_ zoom: CGFloat, completion: @escaping (CGSize, String?) -> Void) {
            let args: [String: Any] = [
                "latex": sanitized, "size": Double(base * zoom), "color": color,
                "atlas": ["scale": Double(zoom), "hasBg": hasBg, "bgColor": bgColor] as [String: Any]
            ]
            webView.callAsyncJavaScript(script, arguments: args, in: nil, in: .page) { [weak self] result in
                guard let self, !self.finished else { return }
                guard case .success(let value) = result, let info = value as? [String: Any],
                      let w = info["width"] as? NSNumber, let h = info["height"] as? NSNumber,
                      w.doubleValue.isFinite, h.doubleValue.isFinite,
                      w.doubleValue > 0, h.doubleValue > 0 else { self.finish(nil); return }
                let error = (info["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                completion(CGSize(width: CGFloat(w.doubleValue), height: CGFloat(h.doubleValue)), error)
            }
        }

        measure(1) { [weak self] natural, error in
            guard let self, !self.finished else { return }
            let scale = min(max(CGFloat(self.bucket), screen), Self.pixelScaleLimit(natural))
            let zoom = max(1, scale / screen)
            guard zoom > 1.01 else {
                self.capture(webView, natural: natural, measured: natural, screen: screen, error: error)
                return
            }
            webView.frame = CGRect(x: 0, y: 0, width: max(320, natural.width * zoom + 64),
                                   height: max(180, natural.height * zoom + 64))
            webView.layoutIfNeeded()
            measure(zoom) { [weak self] measured, scaledError in
                self?.capture(webView, natural: natural, measured: measured, screen: screen, error: scaledError ?? error)
            }
        }
    }

    private static func pixelScaleLimit(_ size: CGSize) -> CGFloat {
        min(4096 / max(size.width, size.height), sqrt(4_194_304 / (size.width * size.height)))
    }

    private func capture(_ view: WKWebView, natural: CGSize, measured: CGSize, screen: CGFloat, error: String?) {
        guard !finished else { return }
        // Round out to physical pixels only. The compositor always uses the unchanged base bounds.
        let size = CGSize(width: ceil(measured.width * screen) / screen,
                          height: ceil(measured.height * screen) / screen)
        let rect = CGRect(origin: .zero, size: size)
        view.frame = rect
        view.layoutIfNeeded()
        let sync = "await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))); return true;"
        view.callAsyncJavaScript(sync, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self, !self.finished else { return }
            guard case .success = result else { self.finish(nil); return }
            let config = WKSnapshotConfiguration()
            config.rect = rect
            config.afterScreenUpdates = true
            var pixels = floor(size.width * min(screen, Self.pixelScaleLimit(size)))
            while pixels > 0 && pixels * ceil(pixels * size.height / size.width) > 4_194_304 { pixels -= 1 }
            guard pixels >= 1 else { self.finish(nil); return }
            config.snapshotWidth = NSNumber(value: Double(pixels / screen))
            view.takeSnapshot(with: config) { [weak self] image, _ in
                guard let self, !self.finished else { return }
                guard let cg = image?.cgImage, cg.width > 0, cg.height > 0,
                      max(cg.width, cg.height) <= 4096, cg.width * cg.height <= 4_194_304 else {
                    self.finish(nil)
                    return
                }
                self.finish(Output(image: cg, naturalSize: natural, parseError: error, pageZoom: view.pageZoom))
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
