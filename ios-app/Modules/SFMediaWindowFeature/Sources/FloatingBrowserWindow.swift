import UIKit
import WebKit
import SafariServices
import SFUIKitDesign

/// Single source of truth for the built-in browser display mode (V21 §40.2).
public enum BrowserDisplayMode: Equatable {
    case home
    case browsing
    case editingAddress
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
    private let cancelBtn = SFDesignTokens.button()
    private let fullBtn = SFDesignTokens.button()
    private let insertBtn = SFDesignTokens.button()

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
        borderLayer.lineDashPattern = [6, 4]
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
        SFDesignTokens.setBorder(actionBar, color: SFDesignTokens.hairlineBorder, width: actionBar.layer.borderWidth)
        addSubview(actionBar)

        configureBarBtn(cancelBtn, title: "取消", primary: false) { [weak self] in
            self?.onCancel?()
        }
        configureBarBtn(fullBtn, title: "全选当前屏", primary: false) { [weak self] in
            guard let self else { return }
            self.selectionRect = self.bounds
        }
        configureBarBtn(insertBtn, title: "插入画布", primary: true) { [weak self] in
            guard let self else { return }
            guard self.hasValidSelection else { return }
            self.onInsert?(self.selectionRect)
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
        selectionRect.width >= 12 && selectionRect.height >= 12
    }

    func resetSelection() {
        selectionRect = .zero
    }

    private func configureBarBtn(_ btn: UIButton, title: String, primary: Bool, action: @escaping () -> Void) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = primary ? SFDesignTokens.actionFill : SFDesignTokens.surfaceSecondary
        cfg.baseForegroundColor = primary ? SFDesignTokens.onActionFill : .label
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
        if !selectionRect.isEmpty, !bounds.contains(selectionRect) { resetSelection() }
        let hintW = min(max(180, bounds.width - 32), 230)
        hintLabel.frame = CGRect(x: bounds.midX - hintW * 0.5, y: 12, width: hintW, height: 28)

        let barSize = actionBar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let bw = min(bounds.width - 16, max(210, barSize.width))
        let bh: CGFloat = 36
        actionBar.frame = CGRect(x: bounds.midX - bw * 0.5, y: max(48, bounds.height - bh - 12), width: bw, height: bh)
        updateOverlayUI()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) != false {
            updateOverlayUI()
        }
    }

    private func updateOverlayUI() {
        let accent = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)
        borderLayer.strokeColor = UIColor.white.cgColor
        insertBtn.isEnabled = hasValidSelection
        cornerLayer.strokeColor = accent.cgColor

        let dimPath = UIBezierPath(rect: bounds)
        if hasValidSelection {
            dimPath.append(UIBezierPath(roundedRect: selectionRect, cornerRadius: 4))
            borderLayer.path = UIBezierPath(roundedRect: selectionRect, cornerRadius: 4).cgPath
            cornerLayer.path = makeCornerPath(for: selectionRect).cgPath
            hintLabel.text = "\(Int(selectionRect.width.rounded())) × \(Int(selectionRect.height.rounded())) pt"
        } else {
            borderLayer.path = nil
            cornerLayer.path = nil
            hintLabel.text = "拖动框选要插入画布的区域"
        }
        dimLayer.frame = bounds
        dimLayer.path = dimPath.cgPath
        borderLayer.frame = bounds
        cornerLayer.frame = bounds
    }

    private func makeCornerPath(for r: CGRect) -> UIBezierPath {
        let arm = min(16, min(r.width, r.height) * 0.25)
        let p = UIBezierPath()
        p.move(to: CGPoint(x: r.minX, y: r.minY + arm))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + arm, y: r.minY))
        p.move(to: CGPoint(x: r.maxX - arm, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + arm))
        p.move(to: CGPoint(x: r.maxX, y: r.maxY - arm))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - arm, y: r.maxY))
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
/// native `BrowserHomeView` start page, `BrowserAddressDropdownView` suggestions, OAuth popups,
/// `SFSafariViewController` fallback, favorites/history store, and crop-to-canvas screenshots (V21 §40–§43).
public final class FloatingBrowserWindowView: UIView, WKNavigationDelegate, WKUIDelegate, UITextFieldDelegate {
    private static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private let webView: WKWebView
    public var webViewForTesting: WKWebView { webView }
    public private(set) var displayMode: BrowserDisplayMode = .home {
        didSet {
            if displayMode != oldValue {
                applyDisplayMode()
                bumpContentRevision()
            }
        }
    }
    public var isShowingHome: Bool { displayMode == .home }

    public private(set) var contentRevision: UInt64 = 0
    public var onProjectionContentChanged: (() -> Void)?
    private enum ProjectionPage {
        case unavailable, initialPopup, ready
        // Only this case accepts navigation callbacks. Leaving it releases the active navigation.
        case loading(WKNavigation?, hasCommittedPage: Bool)

        var hasCommittedPage: Bool {
            switch self {
            case .ready: return true
            case .loading(_, let committed): return committed
            case .unavailable, .initialPopup: return false
            }
        }
    }

    private var mainPage: ProjectionPage = .unavailable
    private var popupPage: ProjectionPage = .unavailable
    private var popupURLObservation: NSKeyValueObservation?

    public var projectionWebView: WKWebView? {
        guard displayMode != .home, !(displayMode == .editingAddress && editingOrigin == .home) else { return nil }
        // Never fall through to the underlying page while a popup is opening or failed.
        let target = popupWebView ?? webView
        let page = target === webView ? mainPage : popupPage
        guard !target.isHidden, !target.isLoading, let url = target.url else { return nil }
        switch page {
        case .ready: return target
        case .initialPopup: return url.absoluteString == "about:blank" ? target : nil
        case .unavailable, .loading: return nil
        }
    }

    private func bumpContentRevision() {
        contentRevision &+= 1
        onProjectionContentChanged?()
    }

    private func isCurrentNavigation(_ navigation: WKNavigation?, in target: WKWebView, committing: Bool = false) -> Bool {
        guard target === webView || target === popupWebView else { return false }
        let page = target === webView ? mainPage : popupPage
        guard case .loading(let active, _) = page else { return false }
        if let navigation {
            // A start without an identity can acquire one at commit.
            guard let active else { return committing }
            return navigation === active
        }
        return active == nil || !target.isLoading
    }

    private func updateProjectionState(for target: WKWebView, _ page: ProjectionPage) {
        if target === webView {
            mainPage = page
        } else if target === popupWebView {
            popupPage = page
        } else {
            return
        }
        bumpContentRevision()
    }

    private let homeView = BrowserHomeView()
    private let dropdownScrim = UIControl()
    private let dropdownView = BrowserAddressDropdownView()
    private let store: SFBrowserBookmarkStore

    private let customHeaderView = BrowserHeaderLayoutView()
    public var headerView: UIView { customHeaderView }
    private let headerHairline = UIView()
    private let controlsDivider = UIView()
    private let backBtn = SFDesignTokens.compactButton()
    private let forwardBtn = SFDesignTokens.compactButton()
    private let homeBtn = SFDesignTokens.compactButton()
    public var guideTargets: [UIView] { [addressPill, customHeaderView] }
    private let addressPill = UIView()
    private let urlField = UITextField()
    private let starBtn = SFDesignTokens.compactButton()
    private let reloadBtn = SFDesignTokens.compactButton()
    private let globeBtn = SFDesignTokens.compactButton()
    private let aaBtn = SFDesignTokens.compactButton()
    private let cropBtn = SFDesignTokens.compactButton()
    private let settings: SFBrowserSettingsStore
    private weak var settingsPanel: SFBrowserSettingsPopoverController?
    private var pageHost: String? { displayMode == .home ? nil : webView.url?.host?.lowercased() }
    private let bookmarkBtn = SFDesignTokens.compactButton()

    private let progressBar = UIProgressView(progressViewStyle: .bar)
    private let cropOverlay = BrowserCropOverlayView()
    private let toastBanner = UILabel()
    private var toastHideWork: DispatchWorkItem?

    // OAuth popup overlay container
    private let popupContainer = UIView()
    private let popupHeader = UIView()
    private let popupTitleLabel = UILabel()
    private let popupCloseBtn = SFDesignTokens.compactButton()
    private var popupWebView: WKWebView?

    private var progressObservation: NSKeyValueObservation?
    private var canGoBackObservation: NSKeyValueObservation?
    private var canGoForwardObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private var loadingObservation: NSKeyValueObservation?
    private var storeObserver: NSObjectProtocol?

    private weak var hostShell: SFFloatingToolWindow?
    private var isCropping = false
    private var captureRevision: UInt64 = 0
    private var editingOrigin: BrowserDisplayMode = .home
    private var hasLoadedAnyPage = false
    private var committedURLString: String?
    private var editingDraft: String = ""

    public var onRequestPresenter: (() -> UIViewController?)?
    public var onCaptureToCanvas: ((_ image: UIImage, _ pngData: Data, _ title: String) -> Void)?

    public init(initialURL: URL? = nil, frame: CGRect = .zero, store: SFBrowserBookmarkStore = .shared,
                settings: SFBrowserSettingsStore? = nil) {
        self.settings = settings ?? .shared
        self.store = store
        let config = WKWebViewConfiguration()
        // STRICTLY persistent default store so login cookies, localStorage, and IndexedDB survive close/restart.
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        SFWebBadgeBlocker.install(on: config.userContentController)
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: frame)

        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged(_:)),
                                               name: SFBrowserSettingsStore.changed, object: nil)
        webView.customUserAgent = Self.desktopUserAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.layer.cornerCurve = .continuous
        webView.layer.cornerRadius = 16
        webView.clipsToBounds = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        addSubview(webView)

        homeView.onSubmitQuery = { [weak self] q in self?.submitInput(q) }
        homeView.onQueryChanged = { [weak self] q in
            guard let self else { return }
            self.editingDraft = q
            if !self.urlField.isFirstResponder {
                self.urlField.text = q
            }
        }
        homeView.onSelectURL = { [weak self] url in self?.loadURL(url) }
        homeView.onRenameBookmark = { [weak self] bm in self?.promptRenameBookmark(bm) }
        homeView.onCopyBookmark = { [weak self] bm in
            UIPasteboard.general.string = bm.urlString
            self?.showToast("已复制链接")
        }
        homeView.onRemoveBookmark = { [weak self] bm in
            guard let self else { return }
            _ = self.store.removeBookmark(id: bm.id)
            self.showToast("已移除收藏")
        }
        homeView.onClearHistory = { [weak self] in self?.confirmClearHistory() }
        addSubview(homeView)

        dropdownScrim.backgroundColor = .clear
        dropdownScrim.isHidden = true
        dropdownScrim.addAction(UIAction { [weak self] _ in self?.endAddressEditing(restore: true) }, for: .touchUpInside)
        addSubview(dropdownScrim)

        dropdownView.isHidden = true
        dropdownView.onSelectURL = { [weak self] url in self?.loadURL(url) }
        dropdownView.onSubmitQuery = { [weak self] q in self?.submitInput(q) }
        addSubview(dropdownView)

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
        toastBanner.backgroundColor = UIColor.black.withAlphaComponent(0.78)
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

        NotificationCenter.default.addObserver(self, selector: #selector(trimHiddenPage),
            name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        storeObserver = NotificationCenter.default.addObserver(
            forName: .sfBrowserStoreDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshFromStore()
        }

        refreshFromStore()
        if let initialURL, SFBrowserURLPolicy.isSafeHTTPURL(initialURL) {
            loadURL(initialURL)
        } else {
            // New window without explicit initialURL ALWAYS starts on the native home page (no lastURL/ChatGPT auto-load).
            displayMode = .home
            applyDisplayMode()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        toastHideWork?.cancel()
        if let storeObserver { NotificationCenter.default.removeObserver(storeObserver) }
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
        guard SFBrowserURLPolicy.isSafeHTTPURL(url) else { return }
        let hasCommittedPage = mainPage.hasCommittedPage
        updateProjectionState(for: webView, .unavailable)
        closePopupWebView()
        setCropMode(false)
        hasLoadedAnyPage = true
        editingDraft = ""
        urlField.resignFirstResponder()
        homeView.searchField.resignFirstResponder()
        displayMode = .browsing
        urlField.text = SFBrowserBookmark.shortHost(for: url.absoluteString)
        applyAgent(to: webView, host: url.host)
        if let navigation = webView.load(URLRequest(url: url)) {
            // A stop can arrive before didStartProvisionalNavigation.
            mainPage = .loading(navigation, hasCommittedPage: hasCommittedPage)
        }
    }

    private func navigateForward() {
        webView.goForward()
        bumpContentRevision()
    }

    public func submitInput(_ raw: String) {
        guard urlField.markedTextRange == nil && homeView.searchField.markedTextRange == nil else { return }
        switch SFBrowserInputParser.resolve(raw) {
        case .empty:
            return
        case .url(let url):
            loadURL(url)
        case .unsupportedScheme(let msg):
            showToast(msg)
        }
    }

    public func showHomePage() {
        if displayMode == .home { bumpContentRevision() }
        displayMode = .home
        closePopupWebView()
        webView.pauseAllMediaPlayback(completionHandler: nil)
        urlField.resignFirstResponder()
        homeView.searchField.resignFirstResponder()
        setCropMode(false)
        homeView.reload(bookmarks: store.bookmarks, history: store.history)
        hostShell?.titleText = "浏览器"
        refreshNavEnabledState()
    }

    private func applyDisplayMode() {
        let onHome = (displayMode == .home)
        let editing = (displayMode == .editingAddress)
        homeView.isHidden = !onHome
        webView.isHidden = onHome
        webView.accessibilityElementsHidden = onHome
        globeBtn.isHidden = editing
        urlField.isHidden = !editing
        dropdownScrim.isHidden = !editing
        dropdownView.isHidden = !editing

        if onHome {
            progressBar.isHidden = true
            homeBtn.backgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? SFDesignTokens.brandAccent.withAlphaComponent(0.24)
                    : UIColor(red: 0xE8 / 255.0, green: 0xEF / 255.0, blue: 0xFA / 255.0, alpha: 1.0)
            }
            homeBtn.tintColor = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? SFDesignTokens.brandAccent
                    : UIColor(red: 0x25 / 255.0, green: 0x63 / 255.0, blue: 0xEB / 255.0, alpha: 1.0)
            }
            addressPill.backgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor.tertiarySystemFill
                    : UIColor(red: 0xEF / 255.0, green: 0xF1 / 255.0, blue: 0xF3 / 255.0, alpha: 1.0)
            }
            addressPill.layer.borderWidth = 0
            urlField.text = ""
        } else if editing {
            homeBtn.backgroundColor = .clear
            homeBtn.tintColor = .label
            addressPill.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .secondarySystemGroupedBackground : .white }
            addressPill.layer.borderWidth = 1.5
            addressPill.layer.borderColor = UIColor(red: 0x25 / 255.0, green: 0x63 / 255.0, blue: 0xEB / 255.0, alpha: 1.0).cgColor
            bringSubviewToFront(dropdownScrim)
            bringSubviewToFront(dropdownView)
            refreshDropdown(query: editingDraft)
        } else {
            homeBtn.backgroundColor = .clear
            homeBtn.tintColor = .label
            addressPill.backgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor.tertiarySystemFill
                    : UIColor(red: 0xEF / 255.0, green: 0xF1 / 255.0, blue: 0xF3 / 255.0, alpha: 1.0)
            }
            addressPill.layer.borderWidth = 0
            if let cur = committedURLString ?? webView.url?.absoluteString {
                urlField.text = SFBrowserBookmark.shortHost(for: cur)
            }
        }
        refreshNavEnabledState()
        refreshStarButton()
        refreshBookmarkMenu()
        if UIAccessibility.isReduceMotionEnabled || headerView.window == nil {
            layoutHeader()
        } else {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.layoutHeader()
            }
        }
        setNeedsLayout()
    }

    private func endAddressEditing(restore: Bool) {
        guard displayMode == .editingAddress else { return }
        urlField.resignFirstResponder()
        if restore {
            editingDraft = ""
            displayMode = editingOrigin
        }
    }

    private func refreshNavEnabledState() {
        if displayMode == .home {
            backBtn.isEnabled = hasLoadedAnyPage && webView.url != nil
            forwardBtn.isEnabled = hasLoadedAnyPage && webView.canGoForward
        } else {
            backBtn.isEnabled = webView.canGoBack
            forwardBtn.isEnabled = webView.canGoForward
        }
    }

    private func refreshStarButton() {
        guard let urlStr = committedURLString ?? webView.url?.absoluteString,
              SFBrowserURLPolicy.canonicalKey(for: urlStr) != nil,
              !SFBrowserURLPolicy.isSensitiveURL(urlStr) else {
            starBtn.setImage(UIImage(systemName: "star", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
            starBtn.tintColor = .tertiaryLabel
            starBtn.isEnabled = false
            return
        }
        starBtn.isEnabled = true
        let active = store.isBookmarked(url: urlStr)
        starBtn.setImage(UIImage(systemName: active ? "star.fill" : "star", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        starBtn.tintColor = active ? UIColor(red: 0xF5 / 255.0, green: 0x9E / 255.0, blue: 0x0B / 255.0, alpha: 1.0) : .secondaryLabel
        starBtn.accessibilityLabel = active ? "取消收藏" : "收藏到首页"
    }

    private func refreshFromStore() {
        homeView.reload(bookmarks: store.bookmarks, history: store.history)
        refreshStarButton()
        refreshBookmarkMenu()
        if displayMode == .editingAddress {
            refreshDropdown(query: urlField.text ?? "")
        }
    }

    private func refreshDropdown(query: String) {
        dropdownView.update(
            query: query,
            currentURL: committedURLString ?? webView.url?.absoluteString,
            bookmarks: store.bookmarks,
            history: store.history
        )
        setNeedsLayout()
    }

    // MARK: - Header & Popup UI

    private func buildHeader() {
        headerView.backgroundColor = .clear

        headerHairline.backgroundColor = SFDesignTokens.hairlineBorder
        headerHairline.isUserInteractionEnabled = false
        headerView.addSubview(headerHairline)
        controlsDivider.backgroundColor = .separator
        controlsDivider.isUserInteractionEnabled = false
        headerView.addSubview(controlsDivider)

        configureNavBtn(backBtn, symbol: "chevron.left", label: "后退")
        backBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.displayMode == .home && self.hasLoadedAnyPage && self.webView.url != nil {
                self.displayMode = .browsing
            } else {
                self.webView.goBack()
                self.bumpContentRevision()
            }
        }, for: .touchUpInside)

        configureNavBtn(forwardBtn, symbol: "chevron.right", label: "前进")
        forwardBtn.addAction(UIAction { [weak self] _ in self?.navigateForward() }, for: .touchUpInside)

        configureNavBtn(homeBtn, symbol: "house", label: "返回首页", activeColorProvider: { [weak self] in
            guard let self else { return .label }
            if self.displayMode == .home {
                return SFDesignTokens.iconHoverTint
            }
            return .label
        })
        homeBtn.layer.cornerRadius = 16
        homeBtn.layer.cornerCurve = .continuous
        homeBtn.addAction(UIAction { [weak self] _ in self?.showHomePage() }, for: .touchUpInside)

        addressPill.accessibilityIdentifier = "browser.addressPill"
        addressPill.layer.cornerRadius = 17
        addressPill.layer.cornerCurve = .continuous
        addressPill.clipsToBounds = true
        headerView.addSubview(addressPill)

        urlField.delegate = self
        urlField.placeholder = "搜索或输入网址"
        urlField.accessibilityLabel = "网址或搜索"
        urlField.font = .systemFont(ofSize: 13.5, weight: .regular)
        urlField.textColor = .label
        urlField.keyboardType = .URL
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.returnKeyType = .go
        urlField.clearButtonMode = .whileEditing
        urlField.addAction(UIAction { [weak self] _ in
            guard let self, self.displayMode == .editingAddress else { return }
            self.editingDraft = self.urlField.text ?? ""
            self.refreshDropdown(query: self.editingDraft)
        }, for: .editingChanged)
        addressPill.addSubview(urlField)
        configureNavBtn(globeBtn, symbol: "globe", label: "编辑网址")
        globeBtn.accessibilityIdentifier = "browser.globe"
        globeBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setCropMode(false)
            self.urlField.isHidden = false
            if !self.urlField.becomeFirstResponder() { self.urlField.isHidden = true }
        }, for: .touchUpInside)
        addressPill.addSubview(globeBtn)
        aaBtn.accessibilityIdentifier = "browser.aa"
        aaBtn.titleLabel?.adjustsFontSizeToFitWidth = true
        aaBtn.titleLabel?.minimumScaleFactor = 0.7
        aaBtn.addAction(UIAction { [weak self] _ in self?.showSettings() }, for: .touchUpInside)
        configureNavBtn(cropBtn, symbol: "crop", label: "框选截图")
        cropBtn.accessibilityIdentifier = "browser.crop"
        cropBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setCropMode(!self.isCropping)
        }, for: .touchUpInside)
        cropBtn.menu = UIMenu(children: [fullCaptureAction()])
        cropBtn.showsMenuAsPrimaryAction = false

        starBtn.accessibilityLabel = "收藏到首页"
        starBtn.addAction(UIAction { [weak self] _ in
            guard let self, let urlStr = self.committedURLString ?? self.webView.url?.absoluteString else { return }
            let title = self.webView.title ?? SFBrowserBookmark.shortHost(for: urlStr)
            let added = self.store.toggleBookmark(title: title, url: urlStr)
            self.refreshStarButton()
            self.showToast(added ? "已收藏到首页" : "已取消收藏", duration: 1.2)
        }, for: .touchUpInside)
        SFDesignTokens.applyPureIconHoverInteraction(to: starBtn, tooltip: "收藏到首页", activeColorProvider: { [weak self] in
            guard let self, let u = self.committedURLString ?? self.webView.url?.absoluteString, self.store.isBookmarked(url: u) else {
                return .secondaryLabel
            }
            return UIColor(red: 0xF5 / 255.0, green: 0x9E / 255.0, blue: 0x0B / 255.0, alpha: 1.0)
        })
        addressPill.addSubview(starBtn)

        reloadBtn.setImage(UIImage(systemName: "arrow.clockwise", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        reloadBtn.tintColor = .secondaryLabel
        reloadBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.webView.isLoading {
                self.webView.stopLoading()
            } else {
                self.webView.reload()
            }
        }, for: .touchUpInside)
        SFDesignTokens.applyPureIconHoverInteraction(to: reloadBtn, tooltip: "刷新")
        addressPill.addSubview(reloadBtn)

        configureNavBtn(bookmarkBtn, symbol: "bookmark", label: "收藏夹与更多")
        bookmarkBtn.showsMenuAsPrimaryAction = true

        [backBtn, forwardBtn, homeBtn, aaBtn, cropBtn, bookmarkBtn].forEach { headerView.addSubview($0) }
    }

    private func configureNavBtn(_ b: UIButton, symbol: String, label: String, activeColorProvider: (() -> UIColor)? = nil) {
        b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)), for: .normal)
        b.tintColor = activeColorProvider?() ?? .label
        SFDesignTokens.applyPureIconHoverInteraction(to: b, tooltip: label, activeColorProvider: activeColorProvider)
    }

    private func buildPopupOverlay() {
        popupContainer.backgroundColor = SFDesignTokens.surfaceElevated
        popupContainer.layer.cornerRadius = SFDesignTokens.cornerCard
        popupContainer.layer.cornerCurve = .continuous
        popupContainer.clipsToBounds = true
        popupContainer.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(popupContainer, color: SFDesignTokens.hairlineBorder, width: popupContainer.layer.borderWidth)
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

    private func installObservers() {
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                guard let self, self.displayMode != .home else { return }
                let p = Float(wv.estimatedProgress)
                self.progressBar.isHidden = p >= 1.0 || !wv.isLoading
                self.progressBar.setProgress(p, animated: true)
            }
        }
        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                let sym = wv.isLoading ? "xmark" : "arrow.clockwise"
                self.reloadBtn.setImage(UIImage(systemName: sym, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
                self.reloadBtn.accessibilityLabel = wv.isLoading ? "停止加载" : "刷新"
                if !wv.isLoading { self.progressBar.isHidden = true }
            }
        }
        canGoBackObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshNavEnabledState() }
        }
        canGoForwardObservation = webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshNavEnabledState() }
        }
        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
            MainActor.assumeIsolated { self?.bumpContentRevision() }
            DispatchQueue.main.async {
                guard let self, let url = wv.url, SFBrowserURLPolicy.isSafeHTTPURL(url) else { return }
                self.committedURLString = url.absoluteString
                if self.displayMode == .browsing {
                    self.urlField.text = SFBrowserBookmark.shortHost(for: url.absoluteString)
                }
                self.refreshStarButton()
            }
        }
        titleObservation = webView.observe(\.title, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                guard let self, self.displayMode != .home, let title = wv.title, !title.isEmpty else { return }
                self.hostShell?.titleText = title
            }
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 8
        let contentFrame = CGRect(
            x: inset,
            y: inset,
            width: max(0, bounds.width - inset * 2),
            height: max(0, bounds.height - inset * 2)
        )
        webView.frame = contentFrame
        homeView.frame = contentFrame
        progressBar.frame = CGRect(x: contentFrame.minX + 12, y: contentFrame.minY, width: max(0, contentFrame.width - 24), height: 2)
        cropOverlay.frame = contentFrame
        dropdownScrim.frame = bounds

        if !dropdownView.isHidden {
            let pillInSelf = addressPill.convert(addressPill.bounds, to: self)
            let dropW = min(bounds.width - 16, max(pillInSelf.width, 260))
            let dropX = max(8, min(bounds.width - 8 - dropW, pillInSelf.minX))
            let dropY = max(8, pillInSelf.maxY + 6)
            let availH = max(80, bounds.height - dropY - 10)
            let dropH = dropdownView.preferredHeight(maxAllowed: availH)
            dropdownView.frame = CGRect(x: dropX, y: dropY, width: dropW, height: dropH)
        }

        popupContainer.frame = contentFrame.insetBy(dx: min(16, contentFrame.width * 0.04), dy: min(16, contentFrame.height * 0.04))
        popupHeader.frame = CGRect(x: 0, y: 0, width: popupContainer.bounds.width, height: 38)
        popupCloseBtn.frame = CGRect(x: max(0, popupHeader.bounds.width - 40), y: 1, width: 36, height: 36)
        popupTitleLabel.frame = CGRect(x: 12, y: 0, width: max(40, popupHeader.bounds.width - 56), height: 38)
        popupWebView?.frame = CGRect(
            x: 0, y: 38, width: popupContainer.bounds.width, height: max(0, popupContainer.bounds.height - 38)
        )

        if !toastBanner.isHidden {
            let tw = min(max(140, contentFrame.width - 32), 240)
            toastBanner.frame = CGRect(x: contentFrame.midX - tw * 0.5, y: contentFrame.minY + 12, width: tw, height: 28)
        }
        layoutHeader()
    }

    private func layoutHeader() {
        let hw = headerView.bounds.width
        let hh = headerView.bounds.height > 0 ? headerView.bounds.height : 52
        guard hw > 10 else { return }
        headerHairline.frame = CGRect(x: 0, y: hh - 0.5, width: hw, height: 0.5)

        let editing = displayMode == .editingAddress
        let compact = hw < 380
        let previouslyHidden = (forwardBtn.isHidden, reloadBtn.isHidden)
        let gap: CGFloat = compact ? 3 : 5
        let size: CGFloat = hw < 190 ? 28 : 32
        let y: CGFloat = 30
        let zoom = Int((settings.effectiveZoom(for: pageHost) * 100).rounded())
        let showZoom = zoom != 100 && hw >= (editing ? 320 : 200)
        let aaWidth: CGFloat = showZoom ? 68 : size
        aaBtn.setTitle(showZoom ? "AA \(zoom)%" : "AA", for: .normal)
        aaBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        aaBtn.accessibilityLabel = "网页设置，\(zoom)%"
        controlsDivider.isHidden = hw < 230
        controlsDivider.frame = CGRect(x: hw - 5, y: y - 8, width: 1, height: 16)
        var right = hw - (controlsDivider.isHidden ? 2 : 10)
        func trailing(_ button: UIButton, width: CGFloat) {
            right -= width
            button.frame = CGRect(x: right, y: y - 16, width: width, height: 32)
            right -= gap
        }
        bookmarkBtn.isHidden = editing && hw < 210
        if !bookmarkBtn.isHidden { trailing(bookmarkBtn, width: size) }
        cropBtn.isHidden = compact
        cropBtn.isEnabled = displayMode != .home && popupWebView == nil
        if !compact { trailing(cropBtn, width: size) }
        trailing(aaBtn, width: aaWidth)
        var left: CGFloat = compact ? 3 : 8
        func leading(_ button: UIButton, visible: Bool) {
            button.isHidden = !visible
            if visible {
                button.frame = CGRect(x: left, y: y - 16, width: size, height: 32)
                left += size + gap
            }
        }
        leading(backBtn, visible: !editing || hw >= 260)
        leading(forwardBtn, visible: !compact && (!editing || hw >= 425))
        leading(homeBtn, visible: !compact && (!editing || hw >= 460))
        let width: CGFloat = editing ? max(0, right - left) : 34
        addressPill.frame = CGRect(x: left, y: y - 17, width: width, height: 34)
        globeBtn.frame = addressPill.bounds
        starBtn.isHidden = !editing || width < 140
        reloadBtn.isHidden = !editing || width < 175
        var end = width - 4
        for button in [reloadBtn, starBtn] where !button.isHidden {
            end -= 28
            button.frame = CGRect(x: end, y: 2, width: 28, height: 30)
        }
        urlField.frame = CGRect(x: 10, y: 0, width: max(0, end - 10), height: 34)
        if previouslyHidden != (forwardBtn.isHidden, reloadBtn.isHidden) { refreshBookmarkMenu() }
    }

    private func showSettings() {
        endAddressEditing(restore: true)
        setCropMode(false)
        homeView.searchField.resignFirstResponder()
        guard popupWebView == nil, let presenter = onRequestPresenter?() ?? findViewController(),
              presenter.presentedViewController == nil else { return }
        let panel = SFBrowserSettingsPopoverController(host: pageHost, settings: settings, anchor: aaBtn)
        panel.clearHistory = { [weak self] in self?.confirmClearHistory() }
        settingsPanel = panel
        presenter.present(panel, animated: true)
    }

    private func applyAgent(to target: WKWebView, host: String?) {
        let agent = settings.effectiveContentMode(for: host) == .desktop ? Self.desktopUserAgent : nil
        if (target.customUserAgent ?? "") != (agent ?? "") { target.customUserAgent = agent }
    }

    private func applyZoom() {
        let zoom = CGFloat(settings.effectiveZoom(for: webView.url?.host))
        if webView.pageZoom != zoom {
            setCropMode(false)
            webView.pageZoom = zoom
        }
        layoutHeader()
    }

    @objc private func settingsChanged(_ note: Notification) {
        guard (note.object as? SFBrowserSettingsStore) === settings else { return }
        applyZoom()
        guard let host = webView.url?.host else { return }
        let old = webView.customUserAgent
        applyAgent(to: webView, host: host)
        if old != webView.customUserAgent {
            if recoverableURL != nil { webView.reload() }
            else { showToast("版式将在下次打开本站时生效") }
        }
    }

    // MARK: - Menus & Actions

    private func fullCaptureAction() -> UIAction {
        UIAction(title: "截取当前整屏", image: UIImage(systemName: "camera")) { [weak self] _ in
            guard let self else { return }
            self.setCropMode(true)
            if self.isCropping { self.captureSelection(self.webView.bounds) }
        }
    }

    public var copiesSnapshots: Bool { settings.copySnapshotToClipboard }

    private func setCropMode(_ enabled: Bool) {
        if enabled {
            endAddressEditing(restore: true)
            guard displayMode == .browsing, popupWebView == nil, webView.url != nil, !webView.isLoading else {
                showToast("请在网页加载完成后截图")
                return
            }
        }
        captureRevision &+= 1
        isCropping = enabled
        cropOverlay.isHidden = !enabled
        if enabled {
            urlField.resignFirstResponder()
            cropOverlay.resetSelection()
            bringSubviewToFront(cropOverlay)
        }
    }

    private func captureSelection(_ rect: CGRect) {
        let clamped = rect.intersection(webView.bounds)
        guard clamped.width >= 12, clamped.height >= 12 else {
            showToast("请先拖出有效的截图区域")
            return
        }
        let bounds = webView.bounds
        let cfg = SFWebSnapshotCropper.makeSnapshotConfiguration(for: bounds)
        let region = CGRect(x: (clamped.minX - bounds.minX) / bounds.width,
                            y: (clamped.minY - bounds.minY) / bounds.height,
                            width: clamped.width / bounds.width, height: clamped.height / bounds.height)
        captureRevision &+= 1
        let revision = captureRevision
        let url = webView.url
        let offset = webView.scrollView.contentOffset
        let zoom = webView.pageZoom
        let pinch = webView.scrollView.zoomScale
        webView.takeSnapshot(with: cfg) { [weak self] snapshot, error in
            guard let self, self.isCropping, self.captureRevision == revision else { return }
            guard self.webView.url == url, self.webView.bounds == bounds, self.webView.pageZoom == zoom,
                  self.webView.scrollView.contentOffset == offset, self.webView.scrollView.zoomScale == pinch else {
                self.setCropMode(false)
                self.showToast("网页已变化，请重新截图")
                return
            }
            guard error == nil, let snapshot,
                  let image = SFWebSnapshotCropper.cropNormalizedRegion(region, from: snapshot) else {
                self.setCropMode(false)
                self.showToast("截图失败，请稍后重试")
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let data = image.pngData()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isCropping, self.captureRevision == revision else { return }
                    self.setCropMode(false)
                    guard let data, let insert = self.onCaptureToCanvas else {
                        self.showToast("截图失败，请稍后重试")
                        return
                    }
                    insert(image, data, "网页截图")
                }
            }
        }
    }

    public func openInSafariFallback() {
        guard let urlStr = committedURLString ?? webView.url?.absoluteString,
              let url = URL(string: urlStr),
              SFBrowserURLPolicy.isSafeHTTPURL(url) else {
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
        let bookmarks = store.bookmarks
        let openActions: [UIMenuElement] = bookmarks.map { bm in
            UIAction(title: bm.title, image: UIImage(systemName: "star.fill")) { [weak self] _ in
                if let url = URL(string: bm.urlString) {
                    self?.loadURL(url)
                }
            }
        }
        let hasPage = (displayMode != .home) && (committedURLString ?? webView.url?.absoluteString) != nil
        var navGroup: [UIMenuElement] = [
            UIAction(title: "返回首页", image: UIImage(systemName: "house")) { [weak self] _ in
                self?.showHomePage()
            }
        ]
        if forwardBtn.isHidden {
            navGroup.append(UIAction(title: "前进", image: UIImage(systemName: "chevron.right"), attributes: webView.canGoForward ? [] : [.disabled]) { [weak self] _ in
                self?.navigateForward()
            })
        }
        if reloadBtn.isHidden && hasPage {
            navGroup.append(UIAction(title: "刷新网页", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
                self?.webView.reload()
            })
        }

        let full = fullCaptureAction()
        if !hasPage { full.attributes = .disabled }
        let toolGroup: [UIMenuElement] = [
            full,
            UIAction(title: "框选截图", image: UIImage(systemName: "crop"), attributes: hasPage ? [] : [.disabled]) { [weak self] _ in
                self?.setCropMode(true)
            },
            UIAction(title: "用 Safari 打开", image: UIImage(systemName: "safari"), attributes: hasPage ? [] : [.disabled]) { [weak self] _ in
                self?.openInSafariFallback()
            }
        ]

        var sections: [UIMenuElement] = [
            UIMenu(options: .displayInline, children: navGroup)
        ]
        if !openActions.isEmpty {
            sections.append(UIMenu(title: "已收藏", options: .displayInline, children: openActions))
        }
        sections.append(UIMenu(options: .displayInline, children: toolGroup))
        bookmarkBtn.menu = UIMenu(title: "收藏夹与更多", children: sections)
    }

    private func promptRenameBookmark(_ bm: SFBrowserBookmark) {
        guard let presenter = onRequestPresenter?() ?? findViewController() else { return }
        let dialog = SFGlassDialog(title: "重命名收藏", message: nil, preferredStyle: .alert)
        dialog.addTextField {
            $0.text = bm.title
            $0.placeholder = "站点名称"
        }
        dialog.addAction(SFDialogAction(title: "取消", style: .cancel))
        dialog.addAction(SFDialogAction(title: "保存", style: .default, allowsCommandReturn: true) { [weak self, weak dialog] _ in
            let next = dialog?.textFields?.first?.text ?? ""
            if self?.store.renameBookmark(id: bm.id, newTitle: next) == true {
                self?.showToast("已更新名称")
            }
        })
        presenter.present(dialog, animated: true)
    }

    private func confirmClearHistory() {
        guard let presenter = onRequestPresenter?() ?? findViewController() else {
            return
        }
        let dialog = SFGlassDialog(title: "清空最近访问？", message: "仅清空最近访问记录，不影响收藏和网站登录状态。", preferredStyle: .alert)
        dialog.addAction(SFDialogAction(title: "取消", style: .cancel))
        dialog.addAction(SFDialogAction(title: "清空", style: .destructive) { [weak self] _ in
            self?.store.clearHistory()
            self?.showToast("已清空最近访问")
        })
        presenter.present(dialog, animated: true)
    }

    private func showToast(_ message: String, duration: TimeInterval = 2.0) {
        toastHideWork?.cancel()
        toastBanner.text = "  \(message)  "
        toastBanner.isHidden = false
        bringSubviewToFront(toastBanner)
        setNeedsLayout()
        let work = DispatchWorkItem { [weak self] in
            self?.toastBanner.isHidden = true
        }
        toastHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func closePopupWebView() {
        guard popupWebView != nil else { return }
        popupURLObservation = nil
        popupPage = .unavailable
        popupWebView?.navigationDelegate = nil
        popupWebView?.uiDelegate = nil
        popupWebView?.pauseAllMediaPlayback(completionHandler: nil)
        popupWebView?.stopLoading()
        popupWebView?.removeFromSuperview()
        popupWebView = nil
        popupContainer.isHidden = true
        bumpContentRevision()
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

    public func textFieldDidBeginEditing(_ textField: UITextField) {
        guard textField === urlField, displayMode != .editingAddress else { return }
        editingOrigin = displayMode == .home ? .home : .browsing
        if displayMode == .home {
            displayMode = .editingAddress
            editingDraft = urlField.text ?? ""
            refreshDropdown(query: editingDraft)
        } else {
            displayMode = .editingAddress
            let full = committedURLString ?? webView.url?.absoluteString ?? ""
            urlField.text = full
            editingDraft = full
            DispatchQueue.main.async {
                textField.selectAll(nil)
            }
            refreshDropdown(query: "")
        }
    }

    public func textFieldDidEndEditing(_ textField: UITextField) {
        guard textField === urlField else { return }
        // Delay slightly so dropdown button taps fire before hiding the dropdown overlay.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, !self.urlField.isFirstResponder, self.displayMode == .editingAddress else { return }
            self.displayMode = self.editingOrigin
        }
    }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        guard textField.markedTextRange == nil else { return false }
        submitInput(textField.text ?? "")
        return true
    }

    // MARK: - WKNavigationDelegate

    private var lastRecovery = -Double.infinity
    private var recoverableURL: URL?

    @objc private func trimHiddenPage() {
        guard displayMode == .home, hasLoadedAnyPage, popupWebView == nil else { return }
        mainPage = .unavailable
        hasLoadedAnyPage = false
        committedURLString = nil
        recoverableURL = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        refreshNavEnabledState()
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                        preferences: WKWebpagePreferences,
                        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        if action.targetFrame?.isMainFrame != false {
            guard let url = action.request.url,
                  SFBrowserURLPolicy.isSafeHTTPURL(url) || url.absoluteString == "about:blank" else {
                decisionHandler(.cancel, preferences)
                return
            }
        }
        if webView === self.webView, action.targetFrame?.isMainFrame == true {
            recoverableURL = action.request.httpMethod == "GET" ? action.request.url : nil
        }
        if action.targetFrame?.isMainFrame == true {
            let host = action.request.url?.host
            preferences.preferredContentMode = settings.effectiveContentMode(for: host) == .desktop ? .desktop : .mobile
            applyAgent(to: webView, host: host)
        }
        decisionHandler(.allow, preferences)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        updateProjectionState(for: webView, .unavailable)
        if webView === popupWebView {
            closePopupWebView()
            showToast("登录页面已关闭，请重新打开")
            return
        }
        guard webView === self.webView else { return }
        let now = CACurrentMediaTime()
        guard displayMode != .home, now - lastRecovery > 15,
              let url = recoverableURL, SFBrowserURLPolicy.isSafeHTTPURL(url) else {
            hasLoadedAnyPage = false
            let wasVisible = displayMode != .home
            showHomePage()
            if wasVisible { showToast("网页已停止，请从历史记录重新打开") }
            return
        }
        lastRecovery = now
        loadURL(url)
    }
    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        let page = webView === self.webView ? mainPage : popupPage
        var canRestorePage = page.hasCommittedPage
        if case .initialPopup = page {
            // The initial document can be visible without WebKit ever sending didCommit.
            canRestorePage = !webView.isHidden && webView.url?.absoluteString == "about:blank"
        }
        updateProjectionState(for: webView, .loading(navigation, hasCommittedPage: canRestorePage))
        if webView === self.webView {
            setCropMode(false)
            settingsPanel?.dismiss(animated: false)
        }
        if webView === popupWebView {
            popupTitleLabel.text = webView.url?.host ?? "安全登录"
        }
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard isCurrentNavigation(navigation, in: webView, committing: true) else { return }
        let page = webView === self.webView ? mainPage : popupPage
        guard case .loading(let active, _) = page else { return }
        updateProjectionState(for: webView, .loading(active ?? navigation, hasCommittedPage: webView.url != nil))
        guard webView === self.webView else { return }
        applyZoom()
        settings.visit(webView.url?.host)
        refreshBookmarkMenu()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isCurrentNavigation(navigation, in: webView) else { return }
        updateProjectionState(for: webView, .ready)
        if webView === popupWebView {
            popupTitleLabel.text = webView.title?.isEmpty == false ? webView.title : (webView.url?.host ?? "安全登录")
            return
        }
        if webView === self.webView, let finalURL = webView.url?.absoluteString, SFBrowserURLPolicy.canonicalKey(for: finalURL) != nil {
            if recoverableURL != nil { recoverableURL = webView.url }
            committedURLString = finalURL
            applyZoom()
            refreshBookmarkMenu()
            if displayMode != .home {
                let title = webView.title ?? SFBrowserBookmark.shortHost(for: finalURL)
                store.recordVisit(title: title, url: finalURL)
            }
            refreshStarButton()
        }
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard isCurrentNavigation(navigation, in: webView) else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            let page = webView === self.webView ? mainPage : popupPage
            let canResume = page.hasCommittedPage && !webView.isHidden && !webView.isLoading && webView.url != nil
            updateProjectionState(for: webView, canResume ? .ready : .unavailable)
            return
        }
        updateProjectionState(for: webView, .unavailable)
        if webView === self.webView && displayMode != .home {
            showToast("网页加载失败，可点右上角 Safari 重试")
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    // MARK: - WKUIDelegate (OAuth Popups + JS Dialogs)

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard displayMode != .home, webView === self.webView || webView === popupWebView else { return nil }
        if navigationAction.targetFrame?.isMainFrame == true {
            webView.load(navigationAction.request)
            return nil
        }
        closePopupWebView()
        SFWebBadgeBlocker.install(on: configuration.userContentController)
        let child = WKWebView(frame: .zero, configuration: configuration)
        applyAgent(to: child, host: navigationAction.request.url?.host)
        setCropMode(false)
        child.navigationDelegate = self
        child.uiDelegate = self
        child.frame = CGRect(
            x: 0, y: 38, width: popupContainer.bounds.width, height: max(0, popupContainer.bounds.height - 38)
        )
        popupContainer.addSubview(child)
        popupWebView = child
        // WebKit can expose an initial about:blank document without a navigation callback.
        popupPage = .initialPopup
        popupURLObservation = child.observe(\.url, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.bumpContentRevision() }
        }
        popupTitleLabel.text = navigationAction.request.url?.host ?? "安全登录"
        popupContainer.isHidden = false
        bringSubviewToFront(popupContainer)
        setNeedsLayout()
        bumpContentRevision()
        return child
    }

    public func webViewDidClose(_ webView: WKWebView) {
        if webView === popupWebView {
            closePopupWebView()
        }
    }

    private func dialogPresenter(for source: WKWebView) -> UIViewController? {
        guard displayMode != .home, window != nil, source === (popupWebView ?? webView),
              let presenter = onRequestPresenter?() ?? findViewController(),
              presenter.presentedViewController == nil, !presenter.isBeingDismissed,
              presenter.viewIfLoaded?.window != nil else { return nil }
        return presenter
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        guard let presenter = dialogPresenter(for: webView) else {
            completionHandler()
            return
        }
        let alert = SFGlassDialog(title: frame.request.url?.host ?? "网页提示", message: message, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "好", style: .default, allowsCommandReturn: true) { _ in completionHandler() })
        presenter.present(alert, animated: true)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let presenter = dialogPresenter(for: webView) else {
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
        guard let presenter = dialogPresenter(for: webView) else {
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
