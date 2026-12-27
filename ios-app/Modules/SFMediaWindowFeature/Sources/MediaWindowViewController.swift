import UIKit
import WebKit
import SFUIKitDesign

/// Full-screen or sheet host for Offline GeoGebra / Slidev courseware / Reference URLs.
public final class MediaWindowViewController: UIViewController, WKNavigationDelegate {
    private let initialURL: URL?
    private let initialCommands: String?
    public var onSnapshotExported: ((UIImage) -> Void)?
    private var geoView: GeoGebraWindowView?
    private var webView: WKWebView?
    private let errorBanner = UIView()
    private let errorLabel = UILabel()
    private let backBtn = SFDesignTokens.button()
    private let forwardBtn = SFDesignTokens.button()

    public init(initialURL: URL? = nil, initialCommands: String? = nil) {
        self.initialURL = initialURL
        self.initialCommands = initialCommands
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        SFDesignTokens.styleForm(view)
        if let url = initialURL {
            title = "课件 / 网页窗口"
            let navBar = makeNavBar()
            setupErrorBanner()

            let cfg = WKWebViewConfiguration()
            SFWebBadgeBlocker.install(on: cfg.userContentController)
            let wv = WKWebView(frame: .zero, configuration: cfg)
            wv.navigationDelegate = self
            wv.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(navBar)
            view.addSubview(errorBanner)
            view.addSubview(wv)
            NSLayoutConstraint.activate([
                navBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                navBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                navBar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
                errorBanner.topAnchor.constraint(equalTo: navBar.bottomAnchor),
                errorBanner.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
                errorBanner.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
                wv.topAnchor.constraint(equalTo: errorBanner.bottomAnchor),
                wv.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
                wv.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                wv.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
            ])
            self.webView = wv
            if Self.isAllowedWebURL(url) {
                wv.load(URLRequest(url: url))
            } else {
                showError("仅支持打开 http:// 或 https:// 网页地址。")
            }
            updateNavButtons()
        } else {
            title = "GeoGebra"
            let gv = GeoGebraWindowView(frame: .zero)
            gv.translatesAutoresizingMaskIntoConstraints = false
            gv.onSnapshotExported = { [weak self] img, _ in
                self?.onSnapshotExported?(img)
            }
            view.addSubview(gv)
            NSLayoutConstraint.activate([
                gv.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                gv.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
                gv.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                gv.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
            ])
            if let cmds = initialCommands, !cmds.isEmpty {
                gv.evalCommands(cmds)
            }
            self.geoView = gv
        }
    }

    private func makeNavBar() -> UIView {
        backBtn.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        backBtn.accessibilityLabel = "后退"
        backBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        backBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        backBtn.addAction(UIAction { [weak self] _ in self?.webView?.goBack() }, for: .touchUpInside)

        forwardBtn.setImage(UIImage(systemName: "chevron.right"), for: .normal)
        forwardBtn.accessibilityLabel = "前进"
        forwardBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        forwardBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        forwardBtn.addAction(UIAction { [weak self] _ in self?.webView?.goForward() }, for: .touchUpInside)

        let reloadBtn = SFDesignTokens.button()
        reloadBtn.setImage(UIImage(systemName: "arrow.counterclockwise"), for: .normal)
        reloadBtn.accessibilityLabel = "重新加载"
        reloadBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        reloadBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        reloadBtn.addAction(UIAction { [weak self] _ in
            self?.hideError()
            if self?.webView?.url != nil {
                self?.webView?.reload()
            } else if let url = self?.initialURL, Self.isAllowedWebURL(url) {
                self?.webView?.load(URLRequest(url: url))
            }
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [backBtn, forwardBtn, UIView(), reloadBtn])
        stack.alignment = .center
        stack.spacing = 4
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func setupErrorBanner() {
        errorBanner.backgroundColor = SFDesignTokens.accentRose.withAlphaComponent(0.14)
        errorBanner.layer.cornerRadius = SFDesignTokens.cornerControl
        errorBanner.layer.cornerCurve = .continuous
        errorBanner.isHidden = true
        errorBanner.translatesAutoresizingMaskIntoConstraints = false

        errorLabel.font = .preferredFont(forTextStyle: .footnote)
        errorLabel.adjustsFontForContentSizeCategory = true
        errorLabel.textColor = .label
        errorLabel.numberOfLines = 0
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        errorBanner.addSubview(errorLabel)
        NSLayoutConstraint.activate([
            errorLabel.topAnchor.constraint(equalTo: errorBanner.topAnchor, constant: 8),
            errorLabel.bottomAnchor.constraint(equalTo: errorBanner.bottomAnchor, constant: -8),
            errorLabel.leadingAnchor.constraint(equalTo: errorBanner.leadingAnchor, constant: 12),
            errorLabel.trailingAnchor.constraint(equalTo: errorBanner.trailingAnchor, constant: -12)
        ])
    }

    private func showError(_ message: String) {
        errorLabel.text = message
        errorBanner.isHidden = false
    }

    private func hideError() {
        errorBanner.isHidden = true
    }

    private func updateNavButtons() {
        backBtn.isEnabled = webView?.canGoBack ?? false
        forwardBtn.isEnabled = webView?.canGoForward ?? false
    }

    private static func isAllowedWebURL(_ url: URL) -> Bool {
        SFBrowserURLPolicy.isSafeHTTPURL(url)
    }

    private var lastRecovery = -Double.infinity
    private var recoverableURL: URL?

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = CACurrentMediaTime()
        guard now - lastRecovery > 15, let url = recoverableURL, Self.isAllowedWebURL(url) else {
            showError("网页已停止，请手动重新打开")
            return
        }
        lastRecovery = now
        webView.load(URLRequest(url: url))
    }
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, Self.isAllowedWebURL(url) else {
            showError("已拦截不安全的非 HTTP/HTTPS 链接跳转。")
            decisionHandler(.cancel)
            return
        }
        if navigationAction.targetFrame?.isMainFrame == true {
            recoverableURL = navigationAction.request.httpMethod == "GET" ? url : nil
        }
        decisionHandler(.allow)
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        hideError()
        updateNavButtons()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if recoverableURL != nil { recoverableURL = webView.url }
        updateNavButtons()
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        showError("页面加载失败：\(error.localizedDescription)")
        updateNavButtons()
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        showError("无法打开页面：\(error.localizedDescription)")
        updateNavButtons()
    }
}
