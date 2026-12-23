import UIKit
import WebKit
import SFUIKitDesign

/// Full-screen or sheet host for Offline GeoGebra / Slidev courseware / Reference URLs.
public final class MediaWindowViewController: UIViewController {
    private let initialURL: URL?
    private let initialCommands: String?
    public var onSnapshotExported: ((UIImage) -> Void)?
    private var geoView: GeoGebraWindowView?
    private var webView: WKWebView?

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
            let wv = WKWebView(frame: .zero)
            wv.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(wv)
            NSLayoutConstraint.activate([
                wv.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                wv.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                wv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                wv.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
            wv.load(URLRequest(url: url))
            self.webView = wv
        } else {
            title = "GeoGebra"
            let gv = GeoGebraWindowView(frame: .zero)
            gv.translatesAutoresizingMaskIntoConstraints = false
            gv.onSnapshotExported = { [weak self] img in
                self?.onSnapshotExported?(img)
            }
            view.addSubview(gv)
            NSLayoutConstraint.activate([
                gv.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                gv.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
                gv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                gv.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
            if let cmds = initialCommands, !cmds.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    gv.evalCommands(cmds)
                }
            }
            self.geoView = gv
        }
    }
}
