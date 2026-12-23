import UIKit
import WebKit
import SFModel

/// One isolated, local-only KaTeX render. Kept alive by FormulaAtlasBridge until completion.
final class KaTeXRenderTask: NSObject, WKNavigationDelegate {
    private let item: SFFormulaItem
    private let bucket: Int
    private let completion: (CGImage?) -> Void
    private var webView: WKWebView?
    private var finished = false

    init(item: SFFormulaItem, bucket: Int, completion: @escaping (CGImage?) -> Void) {
        self.item = item
        self.bucket = bucket
        self.completion = completion
    }

    func start() {
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") else {
            finish(nil); return
        }
        let size = CGSize(width: max(64, item.worldRect.width), height: max(32, item.worldRect.height))
        let view = WKWebView(frame: CGRect(origin: .zero, size: size))
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.navigationDelegate = self
        webView = view
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let argb = item.tintARGB
        let color = String(format: "rgba(%u,%u,%u,%.4f)", (argb >> 16) & 255, (argb >> 8) & 255, argb & 255, Double((argb >> 24) & 255) / 255.0)
        let script = """
        const el = document.getElementById('formula');
        el.style.fontSize = size + 'px'; el.style.color = color;
        katex.render(latex, el, {displayMode:false, throwOnError:false, trust:false});
        await document.fonts.ready;
        return true;
        """
        webView.callAsyncJavaScript(script, arguments: ["latex": item.latex, "size": Double(item.fontSize), "color": color], in: nil, in: .page) { [weak self] result in
            guard let self = self else { return }
            guard case .success = result else { self.finish(nil); return }
            let config = WKSnapshotConfiguration()
            config.rect = webView.bounds
            let bounds = webView.bounds
            let factor = min(CGFloat(self.bucket), 4096 / max(bounds.width, bounds.height),
                             sqrt(4_194_304 / (bounds.width * bounds.height)))
            config.snapshotWidth = NSNumber(value: Double(bounds.width * factor / webView.contentScaleFactor))
            webView.takeSnapshot(with: config) { [weak self] image, _ in self?.finish(image?.cgImage) }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(nil) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(nil) }

    private func finish(_ image: CGImage?) {
        guard !finished else { return }
        finished = true
        webView?.navigationDelegate = nil
        webView = nil
        completion(image)
    }
}
