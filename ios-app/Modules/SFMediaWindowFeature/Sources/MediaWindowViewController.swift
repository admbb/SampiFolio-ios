import UIKit
import WebKit

/// Pure UIKit floating web window shell for offline GeoGebra / Slidev courseware / Reference.
public final class MediaWindowViewController: UIViewController {
    private let webView = WKWebView(frame: .zero)
    private let initialURL: URL?

    public init(initialURL: URL? = nil) {
        self.initialURL = initialURL
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "GeoGebra / 课件窗口"
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        if let url = initialURL {
            webView.load(URLRequest(url: url))
        } else {
            webView.loadHTMLString(
                "<html><body style='font-family:-apple-system;padding:24px;'><h3>SampiFolio 离线媒体窗</h3><p>同步 GeoGebra 与 Slidev 离线资源后可在此交互演示。</p></body></html>",
                baseURL: nil
            )
        }
    }
}
