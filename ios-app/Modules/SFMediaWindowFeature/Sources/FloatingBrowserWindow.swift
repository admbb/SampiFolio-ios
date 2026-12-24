import UIKit
import WebKit
import SafariServices
import SFUIKitDesign

/// Persistent bookmark record for the built-in browser floating window.
public struct SFBrowserBookmark: Codable, Equatable, Identifiable {
    public let id: String
    public var title: String
    public var urlString: String

    public init(id: String = UUID().uuidString, title: String, urlString: String) {
        self.id = id
        self.title = title
        self.urlString = urlString
    }

    public static let defaultsKey = "sf.browser.bookmarks"
    public static let lastURLKey = "sf.browser.lastURL"

    public static let defaultBookmarks: [SFBrowserBookmark] = [
        SFBrowserBookmark(id: "chatgpt", title: "ChatGPT", urlString: "https://chatgpt.com"),
        SFBrowserBookmark(id: "desmos", title: "Desmos", urlString: "https://www.desmos.com/calculator"),
        SFBrowserBookmark(id: "wolfram", title: "WolframAlpha", urlString: "https://www.wolframalpha.com"),
        SFBrowserBookmark(id: "smartedu", title: "国家中小学智慧教育平台", urlString: "https://basic.smartedu.cn"),
        SFBrowserBookmark(id: "geogebra", title: "GeoGebra 官网", urlString: "https://www.geogebra.org")
    ]

    public static func loadAll(from defaults: UserDefaults = .standard) -> [SFBrowserBookmark] {
        guard let data = defaults.data(forKey: defaultsKey),
              let list = try? JSONDecoder().decode([SFBrowserBookmark].self, from: data),
              !list.isEmpty else {
            return defaultBookmarks
        }
        return list
    }

    public static func saveAll(_ list: [SFBrowserBookmark], to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}

private final class BrowserHeaderLayoutView: UIView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// Interactive region-selection overlay for cropping browser screenshots directly onto the canvas.
/// Supports Apple Pencil, finger, and pointer drag-to-select, move, and corner resize.
final class BrowserCropOverlayView: UIView {
    private enum DragMode {
        case none
        case create(origin: CGPoint)
        case move(startRect: CGRect, startPoint: CGPoint)
        case resizeCorner(corner: Int, startRect: CGRect)
    }

    private let dimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let cornerLayer = CAShapeLayer()
    private let hintLabel = UILabel()
    private let actionBar = UIView()
    private let cancelBtn = UIButton(type: .system)
    private let fullBtn = UIButton(type: .system)
    private let insertBtn = UIButton(type: .system)

    private var dragMode: DragMode = .none
    private(set) var selectionRect: CGRect = .zero {
        didSet { updateOverlayUI() }
    }

    var onCancel: (() -> Void)?
    var onInsert: ((CGRect) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous

        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = UIColor.black.withAlphaComponent(0.38).cgColor
        layer.addSublayer(dimLayer)

        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 1.8
        layer.addSublayer(borderLayer)

        cornerLayer.fillColor = UIColor.clear.cgColor
        cornerLayer.lineWidth = 3.0
        cornerLayer.lineCap = .round
        cornerLayer.lineJoin = .round
        layer.addSublayer(cornerLayer)

        hintLabel.text = "拖动框选要插入画布的区域"
        hintLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        hintLabel.textColor = .white
        hintLabel.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        hintLabel.textAlignment = .center
        hintLabel.layer.cornerRadius = 14
        hintLabel.layer.cornerCurve = .continuous
        hintLabel.clipsToBounds = true
        hintLabel.isUserInteractionEnabled = false
        addSubview(hintLabel)

        actionBar.backgroundColor = SFDesignTokens.surfaceElevated.withAlphaComponent(0.95)
        actionBar.layer.cornerRadius = 18
        actionBar.layer.cornerCurve = .continuous
        actionBar.layer.borderWidth = 1
        actionBar.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        addSubview(actionBar)

        configureBarBtn(cancelBtn, title: "取消", primary: false) { [weak self] in
            self?.onCancel?()
        }
        configureBarBtn(fullBtn, title: "全可视区", primary: false) { [weak self] in
            guard let self else { return }
            self.selectionRect = self.bounds.insetBy(dx: 4, dy: 4)
        }
        configureBarBtn(insertBtn, title: "插入画布", primary: true) { [weak self] in
            guard let self else { return }
            let target = self.hasValidSelection ? self.selectionRect : self.bounds
            self.onInsert?(target)
        }

        let stack = UIStackView(arrangedSubviews: [cancelBtn, fullBtn, insertBtn])
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        actionBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: actionBar.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: actionBar.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: actionBar.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: actionBar.bottomAnchor, constant: -4)
        ])

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    var hasValidSelection: Bool {
        selectionRect.width >= 16 && selectionRect.height >= 16
    }

    func resetSelection() {
        selectionRect = .zero
    }

    private func configureBarBtn(_ btn: UIButton, title: String, primary: Bool, action: @escaping () -> Void) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = primary ? SFDesignTokens.brandAccent : SFDesignTokens.surfaceSecondary
        cfg.baseForegroundColor = primary ? .white : .label
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 11, bottom: 5, trailing: 11)
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        btn.configuration = cfg
        btn.titleLabel?.numberOfLines = 1
        btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let hintW = min(max(180, bounds.width - 32), 230)
        hintLabel.frame = CGRect(x: bounds.midX - hintW * 0.5, y: 12, width: hintW, height: 28)

        let barSize = actionBar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let bw = min(bounds.width - 16, max(210, barSize.width))
        let bh: CGFloat = 36
        actionBar.frame = CGRect(x: bounds.midX - bw * 0.5, y: max(48, bounds.height - bh - 12), width: bw, height: bh)
        actionBar.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        updateOverlayUI()
    }

    private func updateOverlayUI() {
        let accent = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)
        borderLayer.strokeColor = accent.cgColor
        cornerLayer.strokeColor = accent.cgColor

        let dimPath = UIBezierPath(rect: bounds)
        if hasValidSelection {
            dimPath.append(UIBezierPath(roundedRect: selectionRect, cornerRadius: 4))
            borderLayer.path = UIBezierPath(roundedRect: selectionRect, cornerRadius: 4).cgPath
            cornerLayer.path = makeCornerPath(for: selectionRect).cgPath
            hintLabel.isHidden = true
        } else {
            borderLayer.path = nil
            cornerLayer.path = nil
            hintLabel.isHidden = false
        }
        dimLayer.frame = bounds
        dimLayer.path = dimPath.cgPath
        borderLayer.frame = bounds
        cornerLayer.frame = bounds
    }

    private func makeCornerPath(for r: CGRect) -> UIBezierPath {
        let arm = min(16, min(r.width, r.height) * 0.25)
        let p = UIBezierPath()
        // TL
        p.move(to: CGPoint(x: r.minX, y: r.minY + arm))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + arm, y: r.minY))
        // TR
        p.move(to: CGPoint(x: r.maxX - arm, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + arm))
        // BR
        p.move(to: CGPoint(x: r.maxX, y: r.maxY - arm))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - arm, y: r.maxY))
        // BL
        p.move(to: CGPoint(x: r.minX + arm, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - arm))
        return p
    }

    private func hitCorner(at pt: CGPoint) -> Int? {
        guard hasValidSelection else { return nil }
        let radius: CGFloat = 24
        let corners = [
            CGPoint(x: selectionRect.minX, y: selectionRect.minY),
            CGPoint(x: selectionRect.maxX, y: selectionRect.minY),
            CGPoint(x: selectionRect.maxX, y: selectionRect.maxY),
            CGPoint(x: selectionRect.minX, y: selectionRect.maxY)
        ]
        for (i, c) in corners.enumerated() where hypot(pt.x - c.x, pt.y - c.y) <= radius {
            return i
        }
        return nil
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        let pt = gr.location(in: self)
        let clamped = CGPoint(x: max(0, min(bounds.width, pt.x)), y: max(0, min(bounds.height, pt.y)))
        switch gr.state {
        case .began:
            if let corner = hitCorner(at: clamped) {
                dragMode = .resizeCorner(corner: corner, startRect: selectionRect)
            } else if hasValidSelection && selectionRect.contains(clamped) {
                dragMode = .move(startRect: selectionRect, startPoint: clamped)
            } else {
                dragMode = .create(origin: clamped)
                selectionRect = CGRect(origin: clamped, size: .zero)
            }
        case .changed:
            switch dragMode {
            case .none:
                break
            case .create(let origin):
                selectionRect = CGRect(
                    x: min(origin.x, clamped.x),
                    y: min(origin.y, clamped.y),
                    width: abs(clamped.x - origin.x),
                    height: abs(clamped.y - origin.y)
                ).intersection(bounds)
            case .move(let startRect, let startPoint):
                let dx = clamped.x - startPoint.x
                let dy = clamped.y - startPoint.y
                let x = max(0, min(bounds.width - startRect.width, startRect.origin.x + dx))
                let y = max(0, min(bounds.height - startRect.height, startRect.origin.y + dy))
                selectionRect = CGRect(origin: CGPoint(x: x, y: y), size: startRect.size)
            case .resizeCorner(let corner, let startRect):
                var minX = startRect.minX
                var minY = startRect.minY
                var maxX = startRect.maxX
                var maxY = startRect.maxY
                switch corner {
                case 0: minX = min(clamped.x, maxX - 24); minY = min(clamped.y, maxY - 24)
                case 1: maxX = max(clamped.x, minX + 24); minY = min(clamped.y, maxY - 24)
                case 2: maxX = max(clamped.x, minX + 24); maxY = max(clamped.y, minY + 24)
                case 3: minX = min(clamped.x, maxX - 24); maxY = max(clamped.y, minY + 24)
                default: break
                }
                selectionRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).intersection(bounds)
            }
        default:
            dragMode = .none
        }
    }
}

/// Persistent-login floating browser window (`WKWebsiteDataStore.default()` + desktop Safari UA),
/// supporting OAuth popups, `SFSafariViewController` fallback, bookmarks, and interactive crop-to-canvas screenshots.
public final class FloatingBrowserWindowView: UIView, WKNavigationDelegate, WKUIDelegate, UITextFieldDelegate {
    private static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private let webView: WKWebView
    public var webViewForTesting: WKWebView { webView }

    private let customHeaderView = BrowserHeaderLayoutView()
    public var headerView: UIView { customHeaderView }
    private let backBtn = UIButton(type: .system)
    private let forwardBtn = UIButton(type: .system)
    private let reloadBtn = UIButton(type: .system)
    private let urlField = UITextField()
    private let cropBtn = UIButton(type: .system)
    private let safariBtn = UIButton(type: .system)
    private let bookmarkBtn = UIButton(type: .system)

    private let progressBar = UIProgressView(progressViewStyle: .bar)
    private let cropOverlay = BrowserCropOverlayView()
    private let toastBanner = UILabel()
    private var toastHideWork: DispatchWorkItem?

    // OAuth popup overlay container (shares the parent WKWebView's cookie/session store via provided configuration).
    private let popupContainer = UIView()
    private let popupHeader = UIView()
    private let popupTitleLabel = UILabel()
    private let popupCloseBtn = UIButton(type: .system)
    private var popupWebView: WKWebView?

    private var progressObservation: NSKeyValueObservation?
    private var canGoBackObservation: NSKeyValueObservation?
    private var canGoForwardObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private var loadingObservation: NSKeyValueObservation?

    private weak var hostShell: SFFloatingToolWindow?
    private var isCropping = false
    private var bookmarks: [SFBrowserBookmark] = SFBrowserBookmark.loadAll()

    public var onRequestPresenter: (() -> UIViewController?)?
    public var onCaptureToCanvas: ((_ image: UIImage, _ pngData: Data, _ title: String) -> Void)?

    public init(initialURL: URL? = nil, frame: CGRect = .zero) {
        let config = WKWebViewConfiguration()
        // STRICTLY persistent default store so login cookies, localStorage, and IndexedDB survive close/restart.
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: frame)

        webView.customUserAgent = Self.desktopUserAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.layer.cornerCurve = .continuous
        webView.layer.cornerRadius = 16
        webView.clipsToBounds = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        addSubview(webView)

        progressBar.trackTintColor = .clear
        progressBar.progressTintColor = SFDesignTokens.brandAccent
        progressBar.isHidden = true
        addSubview(progressBar)

        cropOverlay.isHidden = true
        cropOverlay.onCancel = { [weak self] in self?.setCropMode(false) }
        cropOverlay.onInsert = { [weak self] rect in self?.captureSelection(rect) }
        addSubview(cropOverlay)

        toastBanner.font = .systemFont(ofSize: 12, weight: .semibold)
        toastBanner.textColor = .white
        toastBanner.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        toastBanner.textAlignment = .center
        toastBanner.layer.cornerRadius = 14
        toastBanner.layer.cornerCurve = .continuous
        toastBanner.clipsToBounds = true
        toastBanner.isHidden = true
        toastBanner.isUserInteractionEnabled = false
        addSubview(toastBanner)

        buildPopupOverlay()
        buildHeader()
        installObservers()
        refreshBookmarkMenu()

        let startURL = initialURL
            ?? UserDefaults.standard.string(forKey: SFBrowserBookmark.lastURLKey).flatMap(URL.init(string:))
            ?? URL(string: "https://chatgpt.com")!
        loadURL(startURL)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        toastHideWork?.cancel()
        progressObservation?.invalidate()
        canGoBackObservation?.invalidate()
        canGoForwardObservation?.invalidate()
        urlObservation?.invalidate()
        titleObservation?.invalidate()
        loadingObservation?.invalidate()
    }

    public func attachHeader(to shell: SFFloatingToolWindow) {
        hostShell = shell
        customHeaderView.onLayout = { [weak self] in
            self?.layoutHeader()
        }
        shell.installCustomHeader(
            headerView,
            showsMaximizeButton: true,
            allowsDoubleTapMaximize: true,
            cornerMaskDisabled: true
        )
        shell.layoutIfNeeded()
        layoutHeader()
    }

    public func loadURL(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        urlField.text = url.absoluteString
        UserDefaults.standard.set(url.absoluteString, forKey: SFBrowserBookmark.lastURLKey)
        webView.load(URLRequest(url: url))
    }

    private func buildHeader() {
        headerView.backgroundColor = .clear

        styleCircleButton(backBtn, symbol: "chevron.left", label: "后退")
        backBtn.isEnabled = false
        backBtn.addAction(UIAction { [weak self] _ in self?.webView.goBack() }, for: .touchUpInside)

        styleCircleButton(forwardBtn, symbol: "chevron.right", label: "前进")
        forwardBtn.isEnabled = false
        forwardBtn.addAction(UIAction { [weak self] _ in self?.webView.goForward() }, for: .touchUpInside)

        styleCircleButton(reloadBtn, symbol: "arrow.clockwise", label: "刷新")
        reloadBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.webView.isLoading {
                self.webView.stopLoading()
            } else {
                self.webView.reload()
            }
        }, for: .touchUpInside)

        urlField.delegate = self
        urlField.placeholder = "输入网址或搜索…"
        urlField.accessibilityLabel = "网址或搜索"
        urlField.font = .systemFont(ofSize: 13, weight: .regular)
        urlField.textColor = .label
        urlField.keyboardType = .URL
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.returnKeyType = .go
        urlField.clearButtonMode = .whileEditing
        urlField.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.tertiarySystemFill
                : UIColor(red: 0xEF / 255.0, green: 0xF1 / 255.0, blue: 0xF3 / 255.0, alpha: 1.0)
        }
        urlField.layer.cornerRadius = 10
        urlField.layer.cornerCurve = .continuous
        urlField.layer.borderWidth = 0.5
        urlField.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        let padLeft = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 36))
        urlField.leftView = padLeft
        urlField.leftViewMode = .always

        styleCircleButton(cropBtn, symbol: "crop", label: "框选截图插入画布")
        cropBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setCropMode(!self.isCropping)
        }, for: .touchUpInside)

        styleCircleButton(safariBtn, symbol: "safari", label: "用 Safari 打开")
        safariBtn.addAction(UIAction { [weak self] _ in
            self?.openInSafariFallback()
        }, for: .touchUpInside)

        styleCircleButton(bookmarkBtn, symbol: "bookmark", label: "书签与常用站点")
        bookmarkBtn.showsMenuAsPrimaryAction = true

        [backBtn, forwardBtn, reloadBtn, urlField, cropBtn, safariBtn, bookmarkBtn].forEach {
            headerView.addSubview($0)
        }
    }

    private func buildPopupOverlay() {
        popupContainer.backgroundColor = SFDesignTokens.surfaceElevated
        popupContainer.layer.cornerRadius = 16
        popupContainer.layer.cornerCurve = .continuous
        popupContainer.clipsToBounds = true
        popupContainer.layer.borderWidth = 1
        popupContainer.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        popupContainer.isHidden = true
        addSubview(popupContainer)

        popupHeader.backgroundColor = SFDesignTokens.surfaceSecondary
        popupContainer.addSubview(popupHeader)

        popupTitleLabel.text = "安全登录"
        popupTitleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        popupTitleLabel.textColor = .label
        popupTitleLabel.lineBreakMode = .byTruncatingMiddle
        popupHeader.addSubview(popupTitleLabel)

        popupCloseBtn.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)), for: .normal)
        popupCloseBtn.tintColor = .secondaryLabel
        popupCloseBtn.accessibilityLabel = "关闭登录弹窗"
        popupCloseBtn.addAction(UIAction { [weak self] _ in self?.closePopupWebView() }, for: .touchUpInside)
        popupHeader.addSubview(popupCloseBtn)
    }

    private func styleCircleButton(_ b: UIButton, symbol: String, label: String) {
        b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)), for: .normal)
        b.tintColor = .label
        b.backgroundColor = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        b.layer.cornerRadius = 16
        b.layer.cornerCurve = .continuous
        b.accessibilityLabel = label
    }

    private func installObservers() {
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let p = Float(wv.estimatedProgress)
                self.progressBar.isHidden = p >= 1.0 || !wv.isLoading
                self.progressBar.setProgress(p, animated: true)
            }
        }
        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let sym = wv.isLoading ? "xmark" : "arrow.clockwise"
                self.reloadBtn.setImage(UIImage(systemName: sym, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)), for: .normal)
                self.reloadBtn.accessibilityLabel = wv.isLoading ? "停止加载" : "刷新"
                if !wv.isLoading { self.progressBar.isHidden = true }
            }
        }
        canGoBackObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async { self?.backBtn.isEnabled = wv.canGoBack }
        }
        canGoForwardObservation = webView.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async { self?.forwardBtn.isEnabled = wv.canGoForward }
        }
        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                guard let self, let url = wv.url else { return }
                if !self.urlField.isFirstResponder {
                    self.urlField.text = url.absoluteString
                }
                if url.scheme == "https" || url.scheme == "http" {
                    UserDefaults.standard.set(url.absoluteString, forKey: SFBrowserBookmark.lastURLKey)
                }
            }
        }
        titleObservation = webView.observe(\.title, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                guard let self, let title = wv.title, !title.isEmpty else { return }
                self.hostShell?.titleText = title
            }
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        let fill = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        [backBtn, forwardBtn, reloadBtn, safariBtn, bookmarkBtn].forEach { $0.backgroundColor = fill }
        cropBtn.backgroundColor = isCropping ? SFDesignTokens.brandAccent.withAlphaComponent(0.18) : fill
        cropBtn.tintColor = isCropping ? SFDesignTokens.brandAccent : .label
        urlField.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        popupContainer.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 8
        let webFrame = CGRect(
            x: inset,
            y: inset,
            width: max(0, bounds.width - inset * 2),
            height: max(0, bounds.height - inset * 2)
        )
        webView.frame = webFrame
        progressBar.frame = CGRect(x: webFrame.minX + 12, y: webFrame.minY, width: max(0, webFrame.width - 24), height: 2)
        cropOverlay.frame = webFrame

        popupContainer.frame = webFrame.insetBy(dx: min(16, webFrame.width * 0.04), dy: min(16, webFrame.height * 0.04))
        popupHeader.frame = CGRect(x: 0, y: 0, width: popupContainer.bounds.width, height: 38)
        popupCloseBtn.frame = CGRect(x: max(0, popupHeader.bounds.width - 40), y: 1, width: 36, height: 36)
        popupTitleLabel.frame = CGRect(x: 12, y: 0, width: max(40, popupHeader.bounds.width - 56), height: 38)
        popupWebView?.frame = CGRect(
            x: 0,
            y: 38,
            width: popupContainer.bounds.width,
            height: max(0, popupContainer.bounds.height - 38)
        )

        if !toastBanner.isHidden {
            let tw = min(max(160, webFrame.width - 32), 260)
            toastBanner.frame = CGRect(x: webFrame.midX - tw * 0.5, y: webFrame.minY + 12, width: tw, height: 28)
        }
        layoutHeader()
    }

    private func layoutHeader() {
        let hw = headerView.bounds.width
        guard hw > 10 else { return }
        let rowY: CGFloat = 30
        let compact = hw < 340
        let btnSize: CGFloat = 32
        let gap: CGFloat = compact ? 4 : 6

        var lx: CGFloat = compact ? 8 : 10
        backBtn.frame = CGRect(x: lx, y: rowY - btnSize * 0.5, width: btnSize, height: btnSize)
        lx += btnSize + gap

        forwardBtn.isHidden = compact
        if !compact {
            forwardBtn.frame = CGRect(x: lx, y: rowY - btnSize * 0.5, width: btnSize, height: btnSize)
            lx += btnSize + gap
        }

        reloadBtn.frame = CGRect(x: lx, y: rowY - btnSize * 0.5, width: btnSize, height: btnSize)
        lx += btnSize + gap

        var rx = hw - 6
        for b in [bookmarkBtn, safariBtn, cropBtn] {
            rx -= btnSize
            b.frame = CGRect(x: rx, y: rowY - btnSize * 0.5, width: btnSize, height: btnSize)
            rx -= gap
        }

        let urlW = max(64, rx - lx)
        urlField.frame = CGRect(x: lx, y: rowY - 18, width: urlW, height: 36)
    }

    // MARK: - Actions

    private func setCropMode(_ enabled: Bool) {
        isCropping = enabled
        cropOverlay.isHidden = !enabled
        if enabled {
            urlField.resignFirstResponder()
            cropOverlay.resetSelection()
            bringSubviewToFront(cropOverlay)
        }
        let fill = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        cropBtn.backgroundColor = enabled ? SFDesignTokens.brandAccent.withAlphaComponent(0.18) : fill
        cropBtn.tintColor = enabled ? SFDesignTokens.brandAccent : .label
    }

    private func captureSelection(_ rect: CGRect) {
        let clamped = rect.intersection(webView.bounds)
        guard clamped.width >= 12, clamped.height >= 12 else {
            showToast("请先拖出有效的截图区域")
            return
        }
        let cfg = WKSnapshotConfiguration()
        cfg.rect = clamped
        cfg.afterScreenUpdates = true
        webView.takeSnapshot(with: cfg) { [weak self] image, error in
            guard let self else { return }
            self.setCropMode(false)
            guard let image, let pngData = image.pngData(), error == nil else {
                self.showToast("截图失败，请稍后重试")
                return
            }
            let title = self.webView.title ?? self.webView.url?.host ?? "网页截图"
            self.onCaptureToCanvas?(image, pngData, title)
            self.showToast("已插入画布")
        }
    }

    public func openInSafariFallback() {
        guard let url = webView.url ?? UserDefaults.standard.string(forKey: SFBrowserBookmark.lastURLKey).flatMap(URL.init(string:)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            showToast("当前没有可用网页链接")
            return
        }
        guard let presenter = onRequestPresenter?() ?? findViewController() else {
            showToast("无法打开 Safari 视图")
            return
        }
        let safari = SFSafariViewController(url: url)
        safari.modalPresentationStyle = .pageSheet
        presenter.present(safari, animated: true)
    }

    private func refreshBookmarkMenu() {
        let openActions = bookmarks.map { bm in
            UIAction(title: bm.title, image: UIImage(systemName: "globe")) { [weak self] _ in
                if let url = URL(string: bm.urlString) {
                    self?.loadURL(url)
                }
            }
        }
        let manageActions: [UIMenuElement] = [
            UIAction(title: "收藏当前页", image: UIImage(systemName: "plus")) { [weak self] _ in
                self?.addCurrentPageBookmark()
            },
            UIMenu(title: "删除书签", children: bookmarks.map { bm in
                UIAction(title: "删除「\(bm.title)」", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    guard let self else { return }
                    self.bookmarks.removeAll { $0.id == bm.id }
                    SFBrowserBookmark.saveAll(self.bookmarks)
                    self.refreshBookmarkMenu()
                    self.showToast("已删除书签")
                }
            })
        ]
        bookmarkBtn.menu = UIMenu(title: "常用站点与书签", children: [
            UIMenu(options: .displayInline, children: openActions),
            UIMenu(options: .displayInline, children: manageActions)
        ])
    }

    private func addCurrentPageBookmark() {
        guard let url = webView.url else { return }
        let defaultTitle = (webView.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? url.host ?? "书签"
        let presenter = onRequestPresenter?() ?? findViewController()
        guard let presenter else { return }
        let dialog = SFGlassDialog(title: "添加书签", message: url.absoluteString, preferredStyle: .alert)
        dialog.addTextField {
            $0.text = defaultTitle
            $0.placeholder = "书签名称"
        }
        dialog.addAction(SFDialogAction(title: "取消", style: .cancel))
        dialog.addAction(SFDialogAction(title: "保存", style: .default) { [weak self, weak dialog] _ in
            guard let self else { return }
            let name = dialog?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let finalName = name.isEmpty ? defaultTitle : name
            self.bookmarks.append(SFBrowserBookmark(title: finalName, urlString: url.absoluteString))
            SFBrowserBookmark.saveAll(self.bookmarks)
            self.refreshBookmarkMenu()
            self.showToast("已收藏：\(finalName)")
        })
        presenter.present(dialog, animated: true)
    }

    private func showToast(_ message: String) {
        toastHideWork?.cancel()
        toastBanner.text = "  \(message)  "
        toastBanner.isHidden = false
        bringSubviewToFront(toastBanner)
        setNeedsLayout()
        let work = DispatchWorkItem { [weak self] in
            self?.toastBanner.isHidden = true
        }
        toastHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    private func closePopupWebView() {
        popupWebView?.stopLoading()
        popupWebView?.removeFromSuperview()
        popupWebView = nil
        popupContainer.isHidden = true
    }

    private func findViewController() -> UIViewController? {
        var r: UIResponder? = self
        while let next = r?.next {
            if let vc = next as? UIViewController { return vc }
            r = next
        }
        return nil
    }

    // MARK: - UITextFieldDelegate

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        let raw = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return false }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://"), let url = URL(string: raw) {
            loadURL(url)
        } else if raw.contains(".") && !raw.contains(" "), let url = URL(string: "https://\(raw)") {
            loadURL(url)
        } else if let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let searchURL = URL(string: "https://www.bing.com/search?q=\(encoded)") {
            loadURL(searchURL)
        }
        return true
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if webView === popupWebView {
            popupTitleLabel.text = webView.url?.host ?? "安全登录"
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === popupWebView {
            popupTitleLabel.text = webView.title?.isEmpty == false ? webView.title : (webView.url?.host ?? "安全登录")
        }
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        if webView === self.webView {
            showToast("网页加载失败，可点右上角 Safari 重试")
        }
    }

    // MARK: - WKUIDelegate (OAuth Popups + JS Dialogs)

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame?.isMainFrame == true {
            webView.load(navigationAction.request)
            return nil
        }
        closePopupWebView()
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.customUserAgent = Self.desktopUserAgent
        child.navigationDelegate = self
        child.uiDelegate = self
        child.frame = CGRect(
            x: 0,
            y: 38,
            width: popupContainer.bounds.width,
            height: max(0, popupContainer.bounds.height - 38)
        )
        popupContainer.addSubview(child)
        popupWebView = child
        popupTitleLabel.text = navigationAction.request.url?.host ?? "安全登录"
        popupContainer.isHidden = false
        bringSubviewToFront(popupContainer)
        setNeedsLayout()
        return child
    }

    public func webViewDidClose(_ webView: WKWebView) {
        if webView === popupWebView {
            closePopupWebView()
        }
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        guard let presenter = onRequestPresenter?() ?? findViewController() else {
            completionHandler()
            return
        }
        let alert = SFGlassDialog(title: frame.request.url?.host ?? "网页提示", message: message, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "好", style: .default) { _ in completionHandler() })
        presenter.present(alert, animated: true)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let presenter = onRequestPresenter?() ?? findViewController() else {
            completionHandler(false)
            return
        }
        let alert = SFGlassDialog(title: frame.request.url?.host ?? "确认", message: message, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(SFDialogAction(title: "确定", style: .default) { _ in completionHandler(true) })
        presenter.present(alert, animated: true)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        guard let presenter = onRequestPresenter?() ?? findViewController() else {
            completionHandler(nil)
            return
        }
        let alert = SFGlassDialog(title: frame.request.url?.host ?? "输入", message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(SFDialogAction(title: "确定", style: .default) { [weak alert] _ in
            completionHandler(alert?.textFields?.first?.text)
        })
        presenter.present(alert, animated: true)
    }
}
