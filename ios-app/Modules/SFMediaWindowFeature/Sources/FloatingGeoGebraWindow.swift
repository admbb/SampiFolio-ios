import UIKit
import WebKit
import AVFoundation
import PDFKit
import SFUIKitDesign

private final class WeakGeoScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// Draggable, resizable pure UIKit floating window container used on the main canvas
/// for Offline GeoGebra, Reference PDF/Images, Slidev Courseware, and AVPlayer video.
public final class FloatingWindowContainerView: UIView {
    public let titleLabel = UILabel()
    public let contentContainer = UIView()
    public let headerBar = UIView()
    public var onClose: (() -> Void)?
    public var onFrameCommitted: ((CGRect) -> Void)?

    private var dragStartCenter: CGPoint = .zero
    private var resizeStartSize: CGSize = .zero
    private var restoredFrame: CGRect?
    private let expandBtn = UIButton(type: .system)
    private let resizeHandle = UIView()
    private let resizeBadge = SFResizeArcBadgeView(cornerRadius: SFDesignTokens.cornerPanel, bandInset: 6)
    private var isResizingWindow = false
    private var isHoveringResize = false

    public init(title: String, frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentContainer.backgroundColor = SFDesignTokens.surfaceElevated
        let glass = SFGlassPanelView()
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.textColor = .label
        titleLabel.setContentHuggingPriority(.defaultLow, for: .vertical)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        expandBtn.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
        expandBtn.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        expandBtn.tintColor = .secondaryLabel
        expandBtn.accessibilityLabel = "最大化窗口"
        expandBtn.translatesAutoresizingMaskIntoConstraints = false
        expandBtn.addAction(UIAction { [weak self] _ in self?.toggleMaximize() }, for: .touchUpInside)

        let closeBtn = UIButton(type: .close)
        closeBtn.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        closeBtn.accessibilityLabel = "关闭窗口"
        closeBtn.tintColor = .secondaryLabel
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.addAction(UIAction { [weak self] _ in
            self?.onClose?()
            self?.removeFromSuperview()
        }, for: .touchUpInside)

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.layer.cornerRadius = SFDesignTokens.cornerPanel
        contentContainer.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        contentContainer.clipsToBounds = true

        resizeHandle.isUserInteractionEnabled = true
        resizeHandle.isAccessibilityElement = true
        resizeHandle.accessibilityLabel = "调整窗口大小"
        resizeHandle.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "增大窗口") { [weak self] _ in
                self?.accessibilityResize(delta: CGSize(width: 48, height: 48)) ?? false
            },
            UIAccessibilityCustomAction(name: "减小窗口") { [weak self] _ in
                self?.accessibilityResize(delta: CGSize(width: -48, height: -48)) ?? false
            }
        ]
        resizeHandle.translatesAutoresizingMaskIntoConstraints = false

        resizeBadge.translatesAutoresizingMaskIntoConstraints = false

        headerBar.addSubview(titleLabel)
        headerBar.addSubview(expandBtn)
        headerBar.addSubview(closeBtn)
        glass.contentView.addSubview(headerBar)
        glass.contentView.addSubview(contentContainer)
        addSubview(resizeHandle)
        addSubview(resizeBadge)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
            headerBar.heightAnchor.constraint(equalTo: titleLabel.heightAnchor, constant: 14),
            titleLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: expandBtn.leadingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            expandBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -4),
            expandBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            expandBtn.widthAnchor.constraint(equalToConstant: 44),
            expandBtn.heightAnchor.constraint(equalToConstant: 44),
            closeBtn.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -8),
            closeBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 44),
            closeBtn.heightAnchor.constraint(equalToConstant: 44),
            contentContainer.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            resizeHandle.widthAnchor.constraint(equalToConstant: 44),
            resizeHandle.heightAnchor.constraint(equalToConstant: 44),
            resizeHandle.trailingAnchor.constraint(equalTo: trailingAnchor),
            resizeHandle.bottomAnchor.constraint(equalTo: bottomAnchor),
            resizeBadge.widthAnchor.constraint(equalToConstant: 44),
            resizeBadge.heightAnchor.constraint(equalToConstant: 44),
            resizeBadge.trailingAnchor.constraint(equalTo: trailingAnchor),
            resizeBadge.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        let dragPan = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        dragPan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        headerBar.addGestureRecognizer(dragPan)
        let resizePan = UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:)))
        resizePan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        resizeHandle.addGestureRecognizer(resizePan)
        if #available(iOS 13.4, *) {
            resizeHandle.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleResizeHover(_:))))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public func fitInsideParent() {
        guard let area = superview?.safeAreaLayoutGuide.layoutFrame, area.width > 0, area.height > 0 else { return }
        if restoredFrame != nil {
            frame = area.insetBy(dx: 8, dy: 8)
            return
        }
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        frame = CGRect(x: min(max(frame.minX, area.minX), area.maxX - width),
                       y: min(max(frame.minY, area.minY), area.maxY - height),
                       width: width, height: height)
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
    }

    private func accessibilityResize(delta: CGSize) -> Bool {
        guard restoredFrame == nil, let area = superview?.safeAreaLayoutGuide.layoutFrame else { return false }
        let w = max(280, min(1100, frame.width + delta.width))
        let h = max(220, min(860, frame.height + delta.height))
        frame = CGRect(origin: frame.origin, size: CGSize(width: min(w, max(1, area.maxX - frame.minX)),
                                                         height: min(h, max(1, area.maxY - frame.minY))))
        onFrameCommitted?(frame)
        return true
    }

    @objc private func handleResizeHover(_ gr: UIHoverGestureRecognizer) {
        switch gr.state {
        case .began, .changed: isHoveringResize = true
        default: isHoveringResize = false
        }
        resizeBadge.isHighlighted = isResizingWindow || isHoveringResize
    }

    private func toggleMaximize() {
        guard let area = superview?.safeAreaLayoutGuide.layoutFrame, area.width > 0, area.height > 0 else { return }
        superview?.bringSubviewToFront(self)
        if let saved = restoredFrame {
            restoredFrame = nil
            resizeHandle.isHidden = false
            resizeBadge.isHidden = false
            expandBtn.accessibilityLabel = "最大化窗口"
            expandBtn.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22, animations: {
                self.frame = saved
                self.fitInsideParent()
            }, completion: { [weak self] _ in
                guard let self = self else { return }
                self.onFrameCommitted?(self.frame)
            })
        } else {
            restoredFrame = frame
            resizeHandle.isHidden = true
            resizeBadge.isHidden = true
            expandBtn.accessibilityLabel = "还原窗口"
            expandBtn.setImage(UIImage(systemName: "arrow.down.right.and.arrow.up.left"), for: .normal)
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22, animations: {
                self.frame = area.insetBy(dx: 8, dy: 8)
            }, completion: { [weak self] _ in
                guard let self = self else { return }
                self.onFrameCommitted?(self.frame)
            })
        }
    }

    @objc private func handleDrag(_ gr: UIPanGestureRecognizer) {
        guard restoredFrame == nil, let parent = superview else { return }
        if gr.state == .began {
            dragStartCenter = center
            parent.bringSubviewToFront(self)
        } else if gr.state == .changed {
            let t = gr.translation(in: parent)
            center = CGPoint(x: dragStartCenter.x + t.x, y: dragStartCenter.y + t.y)
            fitInsideParent()
        } else if gr.state == .ended || gr.state == .cancelled {
            onFrameCommitted?(frame)
        }
    }

    @objc private func handleResize(_ gr: UIPanGestureRecognizer) {
        guard restoredFrame == nil else { return }
        if gr.state == .began {
            isResizingWindow = true
            resizeBadge.isHighlighted = true
            resizeStartSize = bounds.size
        } else if gr.state == .changed {
            let t = gr.translation(in: superview)
            let w = max(280, min(1100, resizeStartSize.width + t.x))
            let h = max(220, min(860, resizeStartSize.height + t.y))
            guard let area = superview?.safeAreaLayoutGuide.layoutFrame else { return }
            frame = CGRect(origin: frame.origin, size: CGSize(width: min(w, max(1, area.maxX - frame.minX)),
                                                             height: min(h, max(1, area.maxY - frame.minY))))
        } else if gr.state == .ended || gr.state == .cancelled {
            isResizingWindow = false
            resizeBadge.isHighlighted = isHoveringResize
            onFrameCommitted?(frame)
        }
    }
}

private final class HeaderLayoutView: UIView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// Insert aspect presets for GeoGebra PNG card exports (persisted under `sf.geogebra.insertAspectPreset`).
public enum GeoGebraAspectPreset: String, Codable, CaseIterable {
    case window
    case ratio16x9
    case ratio4x3
    case ratio1x1
    case ratio3x4
    case ratio9x16

    public static let defaultsKey = "sf.geogebra.insertAspectPreset"

    public var displayName: String {
        switch self {
        case .window: return "当前窗口"
        case .ratio16x9: return "16:9 横屏"
        case .ratio4x3: return "4:3 标准"
        case .ratio1x1: return "1:1 正方"
        case .ratio3x4: return "3:4 竖版"
        case .ratio9x16: return "9:16 长竖"
        }
    }

    public var shortTitle: String {
        switch self {
        case .window: return "当前"
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        case .ratio1x1: return "1:1"
        case .ratio3x4: return "3:4"
        case .ratio9x16: return "9:16"
        }
    }

    /// Width / height ratio, or `nil` when using the full current window bounds.
    public var aspectRatio: CGFloat? {
        switch self {
        case .window: return nil
        case .ratio16x9: return 16.0 / 9.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio1x1: return 1.0
        case .ratio3x4: return 3.0 / 4.0
        case .ratio9x16: return 9.0 / 16.0
        }
    }

    public static func loadPreferred(from defaults: UserDefaults = .standard) -> GeoGebraAspectPreset {
        guard let raw = defaults.string(forKey: defaultsKey),
              let preset = GeoGebraAspectPreset(rawValue: raw) else {
            return .window
        }
        return preset
    }

    public func savePreferred(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    public static func fittedCropRect(in bounds: CGRect, ratio: CGFloat, inset: CGFloat = 12) -> CGRect {
        let safe = bounds.insetBy(dx: inset, dy: inset)
        guard safe.width > 4, safe.height > 4, ratio > 0 else { return bounds }
        let safeRatio = safe.width / safe.height
        let w: CGFloat
        let h: CGFloat
        if safeRatio > ratio {
            h = safe.height
            w = h * ratio
        } else {
            w = safe.width
            h = w / ratio
        }
        return CGRect(
            x: safe.midX - w * 0.5,
            y: safe.midY - h * 0.5,
            width: w,
            height: h
        )
    }
}

/// Non-interactive translucent viewfinder overlay matching the selected GeoGebra insert aspect preset.
public final class GeoGebraCropGuideView: UIView {
    private let dimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let cornerLayer = CAShapeLayer()
    private let badgeLabel = UILabel()

    public var preset: GeoGebraAspectPreset = .window {
        didSet {
            isHidden = (preset == .window)
            badgeLabel.text = "  \(preset.shortTitle)  "
            setNeedsLayout()
        }
    }

    public private(set) var currentCropRect: CGRect = .zero

    public var normalizedCropRect: CGRect? {
        guard let _ = preset.aspectRatio, bounds.width > 1, bounds.height > 1 else { return nil }
        let rect = currentCropRect.width > 1 && currentCropRect.height > 1
            ? currentCropRect
            : GeoGebraAspectPreset.fittedCropRect(in: bounds, ratio: preset.aspectRatio ?? 1)
        let clamped = rect.intersection(bounds)
        guard clamped.width > 1, clamped.height > 1 else { return nil }
        return CGRect(
            x: clamped.minX / bounds.width,
            y: clamped.minY / bounds.height,
            width: clamped.width / bounds.width,
            height: clamped.height / bounds.height
        )
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        clipsToBounds = true
        isHidden = true

        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = UIColor.black.withAlphaComponent(0.28).cgColor
        layer.addSublayer(dimLayer)

        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 1.5
        layer.addSublayer(borderLayer)

        cornerLayer.fillColor = UIColor.clear.cgColor
        cornerLayer.lineWidth = 2.5
        cornerLayer.lineCap = .round
        cornerLayer.lineJoin = .round
        layer.addSublayer(cornerLayer)

        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        badgeLabel.textColor = .white
        badgeLabel.backgroundColor = SFDesignTokens.brandAccent.withAlphaComponent(0.92)
        badgeLabel.layer.cornerRadius = 9
        badgeLabel.layer.cornerCurve = .continuous
        badgeLabel.clipsToBounds = true
        badgeLabel.textAlignment = .center
        addSubview(badgeLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    private func updateColors() {
        let accent = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)
        borderLayer.strokeColor = accent.withAlphaComponent(0.9).cgColor
        cornerLayer.strokeColor = accent.cgColor
        badgeLabel.backgroundColor = accent.withAlphaComponent(0.92)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        updateColors()
        guard let ratio = preset.aspectRatio, bounds.width > 8, bounds.height > 8 else {
            currentCropRect = bounds
            dimLayer.path = nil
            borderLayer.path = nil
            cornerLayer.path = nil
            badgeLabel.isHidden = true
            return
        }
        let crop = GeoGebraAspectPreset.fittedCropRect(in: bounds, ratio: ratio, inset: 12)
        currentCropRect = crop
        badgeLabel.isHidden = false

        let dimPath = UIBezierPath(rect: bounds)
        dimPath.append(UIBezierPath(roundedRect: crop, cornerRadius: 4))
        dimLayer.frame = bounds
        dimLayer.path = dimPath.cgPath

        borderLayer.frame = bounds
        borderLayer.path = UIBezierPath(roundedRect: crop, cornerRadius: 4).cgPath

        let arm = min(14, min(crop.width, crop.height) * 0.25)
        let corners = UIBezierPath()
        // Top-left
        corners.move(to: CGPoint(x: crop.minX, y: crop.minY + arm))
        corners.addLine(to: CGPoint(x: crop.minX, y: crop.minY))
        corners.addLine(to: CGPoint(x: crop.minX + arm, y: crop.minY))
        // Top-right
        corners.move(to: CGPoint(x: crop.maxX - arm, y: crop.minY))
        corners.addLine(to: CGPoint(x: crop.maxX, y: crop.minY))
        corners.addLine(to: CGPoint(x: crop.maxX, y: crop.minY + arm))
        // Bottom-right
        corners.move(to: CGPoint(x: crop.maxX, y: crop.maxY - arm))
        corners.addLine(to: CGPoint(x: crop.maxX, y: crop.maxY))
        corners.addLine(to: CGPoint(x: crop.maxX - arm, y: crop.maxY))
        // Bottom-left
        corners.move(to: CGPoint(x: crop.minX + arm, y: crop.maxY))
        corners.addLine(to: CGPoint(x: crop.minX, y: crop.maxY))
        corners.addLine(to: CGPoint(x: crop.minX, y: crop.maxY - arm))
        cornerLayer.frame = bounds
        cornerLayer.path = corners.cgPath

        let measured = badgeLabel.sizeThatFits(CGSize(width: 90, height: 18))
        let bw = max(40, measured.width + 6)
        let bh: CGFloat = 18
        badgeLabel.frame = CGRect(
            x: max(crop.minX + 6, crop.maxX - bw - 6),
            y: crop.minY + 6,
            width: bw,
            height: bh
        )
    }
}

/// Offline GeoGebra host view supporting Graphing / Geometry / 3D / Classic, built-in templates,
/// LaTeX command injection, .ggb import/export, and PNG snapshot insertion back onto the SampiFolio canvas.
/// Designed to mount a single 52pt glass header into `SFFloatingToolWindow.installCustomHeader(...)` (V9 §8).
public final class GeoGebraWindowView: UIView, WKScriptMessageHandler, WKNavigationDelegate, UIDocumentPickerDelegate {
    private let webView: WKWebView

    // Single-row custom header view mounted into SFFloatingToolWindow.titleBar
    private let customHeaderView = HeaderLayoutView()
    public var headerView: UIView { customHeaderView }
    private let headerTitle = UILabel()
    private let modeBar = UISegmentedControl(items: ["函数", "几何", "3D", "经典"])
    private let modeMenuBtn = UIButton(type: .system)
    private let tplBtn = UIButton(type: .system)
    private let saveTplBtn = UIButton(type: .system)
    private let ggbBtn = UIButton(type: .system)
    private let resetBtn = UIButton(type: .system)
    private let overflowBtn = UIButton(type: .system)
    private let actionDivider = UIView()
    private let aspectBtn = UIButton(type: .system)
    private let insertBtn = UIButton(type: .system)
    private let cropGuideView = GeoGebraCropGuideView()

    // Transient non-blocking banner (only visible while loading slowly or on error — zero footer height!)
    private let bannerView = UIView()
    private let bannerLabel = UILabel()
    private let retryBtn = UIButton(type: .system)

    public var onSnapshotExported: ((UIImage, Data) -> Void)?
    public var onCardExported: ((_ editingCardID: String?, _ image: UIImage, _ pngData: Data, _ ggbBase64: String, _ mode: String, _ aspectPreset: String) -> Void)?
    public var onRequestPresenter: (() -> UIViewController?)?
    public var onRequestImportGgb: (() -> Void)?
    public var shellWidthProvider: (() -> CGFloat)?

    private weak var hostShell: SFFloatingToolWindow?
    private struct PendingCardExport {
        let tag: String
        let editingCardID: String?
        let mode: String
        let aspectPreset: GeoGebraAspectPreset
        var image: UIImage?
        var pngData: Data?
        var ggbBase64: String?
        var timeoutWork: DispatchWorkItem?
    }

    private let modes = ["graphing", "geometry", "3d", "classic"]
    private let names = ["函数", "几何", "3D", "经典"]
    private var currentMode = "graphing"
    private var currentAspectPreset: GeoGebraAspectPreset = GeoGebraAspectPreset.loadPreferred()
    private var editingCardID: String?
    private var pendingMode: String?
    private var pendingCardExport: PendingCardExport?
    private var lastIconOnlyInsert = false
    private var lastCompactAspect = false
    private var pendingTemplateNames: [String: String] = [:]
    private var pendingExportRequests: Set<String> = []
    private var pendingExportTempURL: URL?
    private var pendingFile: String?
    private var pendingCommands: [String] = []
    private var lastAppliedBreakpoint: Int?
    private var lastWebSize: CGSize = .zero
    private var resizeDebounceWorkItem: DispatchWorkItem?
    private var slowLoadWorkItem: DispatchWorkItem?
    private var transientHideWorkItem: DispatchWorkItem?

    private var isGeoReady = false {
        didSet {
            [modeBar, modeMenuBtn, tplBtn, saveTplBtn, ggbBtn, resetBtn, overflowBtn, insertBtn].forEach {
                $0.isEnabled = isGeoReady
            }
            refreshOverflowMenu()
        }
    }

    public override init(frame: CGRect) {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(OfflineGeoGebraSchemeHandler(), forURLScheme: OfflineGeoGebraSchemeHandler.scheme)
        let bridgeJS = """
        window.SampiFolioGeoBridge = {
          onEvent: function(type, payload) {
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.sfGeoBridge) {
              window.webkit.messageHandlers.sfGeoBridge.postMessage({ type: String(type || ""), payload: String(payload || "") });
            }
          }
        };
        """
        let script = WKUserScript(source: bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        config.userContentController.addUserScript(script)
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: frame)
        config.userContentController.add(WeakGeoScriptHandler(target: self), name: "sfGeoBridge")
        webView.navigationDelegate = self
        backgroundColor = .clear
        tintColor = SFDesignTokens.brandAccent

        buildHeader()
        buildContentAndBanner()
        selectMode("graphing")
        cropGuideView.preset = currentAspectPreset
        refreshAspectMenu()
        configureAspectButton(compact: false)
        refreshTemplateMenu()
        refreshGgbMenu()
        refreshOverflowMenu()

        isGeoReady = false
        scheduleSlowLoadNotice()
        webView.load(URLRequest(url: OfflineGeoGebraSchemeHandler.hostURL()))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        slowLoadWorkItem?.cancel()
        transientHideWorkItem?.cancel()
        resizeDebounceWorkItem?.cancel()
        pendingCardExport?.timeoutWork?.cancel()
        cleanupPendingExportFile()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "sfGeoBridge")
    }

    /// Attaches this GeoGebra view's single-row header into the shared B1 floating shell (V9 §8.1).
    public func attachHeader(to shell: SFFloatingToolWindow) {
        hostShell = shell
        shellWidthProvider = { [weak shell] in shell?.bounds.width ?? 0 }
        customHeaderView.onLayout = { [weak self, weak shell] in
            guard let self, let shell else { return }
            self.layoutHeader(shellWidth: shell.bounds.width)
        }
        let showMax = shell.isWindowMaximized || shell.bounds.width >= 520
        shell.installCustomHeader(
            headerView,
            showsMaximizeButton: showMax,
            allowsDoubleTapMaximize: true,
            cornerMaskDisabled: true
        )
        shell.onMaximizeStateChanged = { [weak self, weak shell] maxed in
            guard let self, let shell else { return }
            shell.setShowsMaximizeButton(maxed || shell.bounds.width >= 520)
            self.layoutHeader(shellWidth: shell.bounds.width)
        }
        shell.onResizeEnded = { [weak self] in
            self?.flushResizeStageNow()
        }
        shell.layoutIfNeeded()
        layoutHeader(shellWidth: shell.bounds.width)
    }

    private func buildHeader() {
        headerView.backgroundColor = .clear

        headerTitle.text = "GeoGebra"
        headerTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        headerTitle.textColor = .label
        headerTitle.lineBreakMode = .byTruncatingTail
        headerTitle.isUserInteractionEnabled = false
        headerTitle.accessibilityTraits = .header

        // Native segmented control: subtle white selected chip in light mode, dynamic in dark mode (NO solid blue!).
        modeBar.selectedSegmentIndex = 0
        modeBar.setTitleTextAttributes([
            .font: UIFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: UIColor.secondaryLabel
        ], for: .normal)
        modeBar.setTitleTextAttributes([
            .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: UIColor.label
        ], for: .selected)
        modeBar.addAction(UIAction { [weak self] _ in
            guard let self, self.modes.indices.contains(self.modeBar.selectedSegmentIndex) else { return }
            self.setMode(self.modes[self.modeBar.selectedSegmentIndex])
        }, for: .valueChanged)

        styleCircleButton(modeMenuBtn, symbol: "chart.xyaxis.line", label: "切换模式")
        modeMenuBtn.showsMenuAsPrimaryAction = true

        styleCircleButton(tplBtn, symbol: "square.grid.2x2", label: "模板库")
        tplBtn.showsMenuAsPrimaryAction = true

        styleCircleButton(saveTplBtn, symbol: "bookmark", label: "存为模板")
        saveTplBtn.addAction(UIAction { [weak self] _ in self?.promptSaveCustomTemplate() }, for: .touchUpInside)

        styleCircleButton(ggbBtn, symbol: "arrow.up.arrow.down", label: "导入或导出 .ggb")
        ggbBtn.showsMenuAsPrimaryAction = true

        styleCircleButton(resetBtn, symbol: "arrow.counterclockwise", label: "重置画布")
        resetBtn.addAction(UIAction { [weak self] _ in self?.confirmResetBoard() }, for: .touchUpInside)

        styleCircleButton(overflowBtn, symbol: "ellipsis", label: "更多画布操作")
        overflowBtn.showsMenuAsPrimaryAction = true

        actionDivider.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.55)
        actionDivider.isUserInteractionEnabled = false

        aspectBtn.showsMenuAsPrimaryAction = true
        aspectBtn.accessibilityIdentifier = "geo.aspect"
        configureAspectButton(compact: false)

        configureInsertButton(iconOnly: false)
        insertBtn.accessibilityIdentifier = "geo.insert"
        insertBtn.addAction(UIAction { [weak self] _ in self?.requestCardExport(saveAsNew: false) }, for: .touchUpInside)

        [headerTitle, modeBar, modeMenuBtn, tplBtn, saveTplBtn, ggbBtn, resetBtn, overflowBtn, actionDivider, aspectBtn, insertBtn].forEach {
            headerView.addSubview($0)
        }
    }

    private func buildContentAndBanner() {
        webView.layer.cornerCurve = .continuous
        webView.layer.cornerRadius = 16
        webView.clipsToBounds = true
        webView.layer.borderWidth = 0
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.isScrollEnabled = false
        addSubview(webView)
        addSubview(cropGuideView)

        bannerView.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.92)
        bannerView.layer.cornerRadius = 12
        bannerView.layer.cornerCurve = .continuous
        bannerView.isHidden = true
        addSubview(bannerView)

        bannerLabel.font = .preferredFont(forTextStyle: .caption1)
        bannerLabel.adjustsFontForContentSizeCategory = true
        bannerLabel.textColor = .label
        bannerLabel.numberOfLines = 2
        bannerView.addSubview(bannerLabel)

        retryBtn.setTitle("重试", for: .normal)
        retryBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        retryBtn.setTitleColor(SFDesignTokens.brandAccent, for: .normal)
        retryBtn.isHidden = true
        retryBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.hideBanner()
            self.scheduleSlowLoadNotice()
            self.webView.load(URLRequest(url: OfflineGeoGebraSchemeHandler.hostURL()))
        }, for: .touchUpInside)
        bannerView.addSubview(retryBtn)
    }

    private func styleCircleButton(_ b: UIButton, symbol: String, label: String) {
        b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        b.tintColor = .label
        b.backgroundColor = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        b.layer.cornerRadius = 16
        b.layer.cornerCurve = .continuous
        b.accessibilityLabel = label
    }

    private func configureInsertButton(iconOnly: Bool) {
        lastIconOnlyInsert = iconOnly
        let actionTitle = editingCardID != nil ? "更新卡片" : "插入画布"
        var cfg = UIButton.Configuration.filled()
        cfg.baseBackgroundColor = SFDesignTokens.brandAccent
        cfg.baseForegroundColor = .white
        cfg.cornerStyle = .capsule
        if iconOnly {
            cfg.image = UIImage(systemName: "photo.on.rectangle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
            cfg.title = nil
            cfg.contentInsets = .init(top: 6, leading: 6, bottom: 6, trailing: 6)
        } else {
            cfg.image = nil
            cfg.title = actionTitle
            cfg.contentInsets = .init(top: 6, leading: 12, bottom: 6, trailing: 12)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 13, weight: .semibold)
                return out
            }
        }
        insertBtn.configuration = cfg
        insertBtn.accessibilityLabel = actionTitle
    }

    private func configureAspectButton(compact: Bool) {
        lastCompactAspect = compact
        let fill = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        let activeFill = SFDesignTokens.brandAccent.withAlphaComponent(0.14)
        let isCustom = currentAspectPreset != .window
        var cfg = UIButton.Configuration.filled()
        cfg.baseBackgroundColor = isCustom ? activeFill : fill
        cfg.baseForegroundColor = isCustom ? SFDesignTokens.brandAccent : .label
        cfg.cornerStyle = .capsule
        cfg.image = UIImage(systemName: "aspectratio", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        if compact {
            cfg.title = nil
            cfg.contentInsets = .init(top: 6, leading: 6, bottom: 6, trailing: 6)
        } else {
            cfg.title = currentAspectPreset.shortTitle
            cfg.imagePadding = 4
            cfg.contentInsets = .init(top: 5, leading: 8, bottom: 5, trailing: 8)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 12, weight: .semibold)
                return out
            }
            cfg.titleLineBreakMode = .byTruncatingTail
        }
        aspectBtn.configuration = cfg
        aspectBtn.accessibilityLabel = "插入画幅：\(currentAspectPreset.displayName)"
    }

    private func refreshAspectMenu() {
        let actions = GeoGebraAspectPreset.allCases.map { preset in
            UIAction(
                title: preset.displayName,
                state: preset == currentAspectPreset ? .on : .off
            ) { [weak self] _ in
                guard let self else { return }
                self.setAspectPreset(preset, persist: true)
            }
        }
        aspectBtn.menu = UIMenu(title: "插入画幅比例", children: actions)
    }

    public func setAspectPreset(_ preset: GeoGebraAspectPreset, persist: Bool = false) {
        currentAspectPreset = preset
        if persist {
            preset.savePreferred()
        }
        cropGuideView.preset = preset
        configureAspectButton(compact: lastCompactAspect)
        refreshAspectMenu()
        refreshOverflowMenu()
    }

    private func updateEditingUI() {
        configureInsertButton(iconOnly: lastIconOnlyInsert)
        configureAspectButton(compact: lastCompactAspect)
        refreshGgbMenu()
        refreshOverflowMenu()
        setNeedsLayout()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        let fill = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        [modeMenuBtn, tplBtn, saveTplBtn, ggbBtn, resetBtn, overflowBtn].forEach { $0.backgroundColor = fill }
        actionDivider.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.55)
        configureAspectButton(compact: lastCompactAspect)
    }

    private func flushResizeStageNow() {
        resizeDebounceWorkItem?.cancel()
        resizeDebounceWorkItem = nil
        let size = webView.bounds.size
        guard isGeoReady, size.width > 10, size.height > 10 else { return }
        lastWebSize = size
        webView.evaluateJavaScript("if (typeof resizeStage === 'function') resizeStage();", completionHandler: nil)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // Concentric geometry (V9 §8.4): shell R=24, titleBar=52, webView inset 8pt left/right/bottom & 8pt below titleBar -> R=16.
        let inset: CGFloat = 8
        let webFrame = CGRect(
            x: inset,
            y: inset,
            width: max(0, bounds.width - inset * 2),
            height: max(0, bounds.height - inset * 2)
        )
        webView.frame = webFrame
        cropGuideView.frame = webFrame
        if isGeoReady && webFrame.size != lastWebSize && webFrame.width > 10 && webFrame.height > 10 {
            lastWebSize = webFrame.size
            resizeDebounceWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.webView.evaluateJavaScript("if (typeof resizeStage === 'function') resizeStage();", completionHandler: nil)
            }
            resizeDebounceWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
        }

        if !bannerView.isHidden {
            let maxW = max(120, webFrame.width - 24)
            let retryW: CGFloat = retryBtn.isHidden ? 0 : 48
            let textSize = bannerLabel.sizeThatFits(CGSize(width: maxW - 24 - retryW, height: 60))
            let bh = max(32, textSize.height + 12)
            let bw = min(maxW, textSize.width + 24 + retryW + (retryW > 0 ? 8 : 0))
            bannerView.frame = CGRect(x: webFrame.midX - bw * 0.5, y: webFrame.minY + 10, width: bw, height: bh)
            bannerLabel.frame = CGRect(x: 12, y: 0, width: bw - 24 - retryW - (retryW > 0 ? 8 : 0), height: bh)
            retryBtn.frame = CGRect(x: bw - retryW - 8, y: 0, width: retryW, height: bh)
        }

        // Actual shell width drives the 4 breakpoints (V9 §8.2).
        let shellW = shellWidthProvider?() ?? (bounds.width > 0 ? bounds.width : 500)
        layoutHeader(shellWidth: shellW > 0 ? shellW : bounds.width)
    }

    /// Lays out the single 52pt header row across all 4 V9 §8.2 breakpoints based on actual window shell width W.
    private func layoutHeader(shellWidth w: CGFloat) {
        let hw = headerView.bounds.width
        guard hw > 10 else { return }
        let rowY: CGFloat = 30 // aligned with shell control buttons (centerY = 30pt)
        let bp: Int
        if w >= 720 { bp = 3 }
        else if w >= 520 { bp = 2 }
        else if w >= 400 { bp = 1 }
        else { bp = 0 }

        if let shell = hostShell {
            shell.setShowsMaximizeButton(shell.isWindowMaximized || w >= 520)
        }

        let iconOnlyInsert = (bp == 0 && hw < 290)
        let compactAspect = (bp == 0)
        if lastAppliedBreakpoint != (bp * 100 + (iconOnlyInsert ? 1 : 0) + (compactAspect ? 2 : 0)) {
            lastAppliedBreakpoint = bp * 100 + (iconOnlyInsert ? 1 : 0) + (compactAspect ? 2 : 0)
            configureInsertButton(iconOnly: iconOnlyInsert)
            configureAspectButton(compact: compactAspect)
        }

        let leadingPad: CGFloat = bp == 0 ? 8 : 12
        var rx = hw - 6
        let insertW: CGFloat = iconOnlyInsert ? 36 : 82
        rx -= insertW
        insertBtn.frame = CGRect(x: rx, y: rowY - 16, width: insertW, height: 32)
        rx -= 6

        let aspectW: CGFloat = compactAspect ? 32 : 68
        rx -= aspectW
        aspectBtn.frame = CGRect(x: rx, y: rowY - 16, width: aspectW, height: 32)
        rx -= 6

        let showDivider = bp >= 1
        actionDivider.isHidden = !showDivider
        if showDivider {
            rx -= 1
            actionDivider.frame = CGRect(x: rx, y: rowY - 8, width: 0.5, height: 16)
            rx -= 6
        }

        let showAllFour = bp >= 2
        saveTplBtn.isHidden = !showAllFour
        ggbBtn.isHidden = !showAllFour
        resetBtn.isHidden = !showAllFour
        overflowBtn.isHidden = showAllFour

        if showAllFour {
            for b in [resetBtn, ggbBtn, saveTplBtn, tplBtn] {
                rx -= 32
                b.frame = CGRect(x: rx, y: rowY - 16, width: 32, height: 32)
                rx -= 6
            }
        } else {
            for b in [overflowBtn, tplBtn] {
                rx -= 32
                b.frame = CGRect(x: rx, y: rowY - 16, width: 32, height: 32)
                rx -= 6
            }
        }

        let titleMaxW: CGFloat = bp == 0 ? 74 : 84
        let titleMeasured = min(titleMaxW, ceil(headerTitle.sizeThatFits(CGSize(width: titleMaxW, height: 24)).width))
        var lx = leadingPad
        let showSeg = bp >= 3
        modeBar.isHidden = !showSeg
        modeMenuBtn.isHidden = showSeg

        let rightLimit = rx - 2
        let modeNeededW: CGFloat = showSeg ? 204 : 32
        let availForTitle = max(44, min(titleMeasured, rightLimit - lx - modeNeededW - 8))
        headerTitle.frame = CGRect(x: lx, y: rowY - 12, width: availForTitle, height: 24)
        lx += availForTitle + 8

        if showSeg {
            let segW = min(204, max(120, rightLimit - lx))
            modeBar.frame = CGRect(x: lx, y: rowY - 16, width: segW, height: 32)
        } else {
            modeMenuBtn.frame = CGRect(x: lx, y: rowY - 16, width: 32, height: 32)
        }
    }

    private func symbolForMode(_ mode: String) -> String {
        switch mode {
        case "geometry": return "triangle"
        case "3d": return "cube"
        case "classic": return "square.grid.2x2"
        default: return "chart.xyaxis.line"
        }
    }

    private func selectMode(_ mode: String) {
        guard let index = modes.firstIndex(of: mode) else { return }
        currentMode = mode
        modeBar.selectedSegmentIndex = index
        modeMenuBtn.setImage(UIImage(systemName: symbolForMode(mode), withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        modeMenuBtn.accessibilityValue = names[index]
        modeMenuBtn.menu = UIMenu(title: "GeoGebra 模式", children: modes.enumerated().map { i, key in
            UIAction(title: names[i], image: UIImage(systemName: symbolForMode(key)), state: i == index ? .on : .off) { [weak self] _ in
                self?.setMode(key)
            }
        })
    }

    // MARK: - Transient Banner (no permanent footer!)

    private func scheduleSlowLoadNotice() {
        slowLoadWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isGeoReady else { return }
            self.showBanner("正在准备离线绘图引擎…", isError: false, autoHide: false)
        }
        slowLoadWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func showBanner(_ message: String, isError: Bool, autoHide: Bool = true) {
        transientHideWorkItem?.cancel()
        bannerLabel.text = message
        bannerLabel.textColor = isError ? .systemRed : .label
        retryBtn.isHidden = !isError
        bannerView.isHidden = false
        setNeedsLayout()
        if isError {
            UIAccessibility.post(notification: .announcement, argument: message)
        }
        if autoHide {
            let hide = DispatchWorkItem { [weak self] in self?.hideBanner() }
            transientHideWorkItem = hide
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: hide)
        }
    }

    private func hideBanner() {
        slowLoadWorkItem?.cancel()
        transientHideWorkItem?.cancel()
        bannerView.isHidden = true
    }

    // MARK: - Navigation & Bridge

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showBanner("离线引擎加载失败", isError: true, autoHide: false)
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              url.scheme == OfflineGeoGebraSchemeHandler.scheme, url.host == "local" else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    public func setMode(_ mode: String) {
        guard modes.contains(mode) else { return }
        selectMode(mode)
        isGeoReady = false
        scheduleSlowLoadNotice()
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.setMode('\(mode)');", completionHandler: nil)
    }

    public func evalCommands(_ commands: String) {
        guard isGeoReady else {
            pendingCommands.append(commands)
            return
        }
        runCommands(commands)
    }

    private func runCommands(_ commands: String) {
        let escaped = commands
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.evalCommands(`\(escaped)`);", completionHandler: nil)
    }

    public func loadTemplate(_ key: String, mode: String) {
        clearEditingCard()
        selectMode(mode)
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.loadBuiltinTemplate('\(key)', '\(mode)');", completionHandler: nil)
    }

    public func loadCardForEditing(cardID: String, ggbBase64: String, mode: String, aspectPreset: String? = nil) {
        editingCardID = cardID
        if let rawPreset = aspectPreset, let preset = GeoGebraAspectPreset(rawValue: rawPreset) {
            setAspectPreset(preset, persist: false)
        }
        updateEditingUI()
        let targetMode = modes.contains(mode) ? mode : "graphing"
        if isGeoReady {
            if targetMode != currentMode {
                pendingFile = ggbBase64
                setMode(targetMode)
            } else {
                pendingFile = nil
                loadGgbBase64(ggbBase64)
            }
        } else {
            pendingMode = (targetMode != currentMode) ? targetMode : nil
            pendingFile = ggbBase64
            selectMode(targetMode)
        }
    }

    public func clearEditingCard() {
        guard editingCardID != nil else { return }
        editingCardID = nil
        updateEditingUI()
    }

    private func cropExportedImageIfNeeded(_ img: UIImage, rawData: Data, preset: GeoGebraAspectPreset) -> (UIImage, Data) {
        guard let ratio = preset.aspectRatio, let cg = img.cgImage else {
            return (img, rawData)
        }
        let normalized = cropGuideView.normalizedCropRect ?? {
            let fallbackBounds = webView.bounds.width > 10 && webView.bounds.height > 10
                ? webView.bounds
                : CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
            let fitted = GeoGebraAspectPreset.fittedCropRect(in: fallbackBounds, ratio: ratio, inset: fallbackBounds.width > 40 ? 12 : 0)
            return CGRect(
                x: fitted.minX / fallbackBounds.width,
                y: fitted.minY / fallbackBounds.height,
                width: fitted.width / fallbackBounds.width,
                height: fitted.height / fallbackBounds.height
            )
        }()
        let imgW = CGFloat(cg.width)
        let imgH = CGFloat(cg.height)
        let pxRect = CGRect(
            x: normalized.minX * imgW,
            y: normalized.minY * imgH,
            width: normalized.width * imgW,
            height: normalized.height * imgH
        ).integral.intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        guard pxRect.width >= 4, pxRect.height >= 4, let cropped = cg.cropping(to: pxRect) else {
            return (img, rawData)
        }
        let outImg = UIImage(cgImage: cropped, scale: img.scale, orientation: .up)
        let outData = outImg.pngData() ?? rawData
        return (outImg, outData)
    }

    public func requestCardExport(saveAsNew: Bool = false) {
        guard isGeoReady else {
            showBanner("引擎尚未就绪，请稍候", isError: true)
            return
        }
        pendingCardExport?.timeoutWork?.cancel()
        let tag = "card_insert_\(UUID().uuidString)"
        let targetID = saveAsNew ? nil : editingCardID
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.pendingCardExport?.tag == tag else { return }
            self.pendingCardExport = nil
            self.showBanner("导出超时，请重试", isError: true)
        }
        pendingCardExport = PendingCardExport(
            tag: tag,
            editingCardID: targetID,
            mode: currentMode,
            aspectPreset: currentAspectPreset,
            image: nil,
            pngData: nil,
            ggbBase64: nil,
            timeoutWork: timeout
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: timeout)
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.exportPngToCanvas();", completionHandler: nil)
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.exportGgbBase64('\(tag)');", completionHandler: nil)
    }

    private func tryFinishCardExport() {
        guard let req = pendingCardExport,
              let rawImg = req.image,
              let rawPngData = req.pngData,
              let ggb = req.ggbBase64 else { return }
        req.timeoutWork?.cancel()
        pendingCardExport = nil
        let (img, pngData) = cropExportedImageIfNeeded(rawImg, rawData: rawPngData, preset: req.aspectPreset)
        if let onCardExported {
            onCardExported(req.editingCardID, img, pngData, ggb, req.mode, req.aspectPreset.rawValue)
        } else {
            onSnapshotExported?(img, pngData)
        }
        showBanner(req.editingCardID != nil ? "已更新 GeoGebra 卡片" : "已插入 GeoGebra 卡片", isError: false)
    }

    public func loadGgbBase64(_ base64: String) {
        guard isGeoReady else {
            pendingFile = base64
            return
        }
        let escaped = base64
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.loadGgbBase64('\(escaped)');", completionHandler: nil)
    }

    public func exportSnapshotToCanvas() {
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.exportPngToCanvas();", completionHandler: nil)
    }

    public func requestExportGgbFile() {
        guard isGeoReady else {
            showBanner("引擎尚未就绪，请稍候", isError: true)
            return
        }
        let tag = "export_ggb_\(UUID().uuidString)"
        pendingExportRequests.insert(tag)
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.exportGgbBase64('\(tag)');", completionHandler: nil)
    }

    private func confirmResetBoard() {
        guard let presenter = onRequestPresenter?() ?? findViewController() else {
            clearEditingCard()
            webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.resetBoard();", completionHandler: nil)
            return
        }
        let alert = SFGlassDialog(
            title: "重置画布？",
            message: "将清除当前 GeoGebra 构造，取消可保留原图。",
            preferredStyle: .alert
        )
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "确认重置", style: .destructive) { [weak self] _ in
            self?.clearEditingCard()
            self?.webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.resetBoard();", completionHandler: nil)
        })
        presenter.present(alert, animated: true)
    }

    private func refreshGgbMenu() {
        var actions: [UIAction] = []
        if editingCardID != nil {
            actions.append(UIAction(title: "另存为新卡片", image: UIImage(systemName: "plus")) { [weak self] _ in
                self?.requestCardExport(saveAsNew: true)
            })
        }
        actions.append(UIAction(title: "导入 .ggb", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
            self?.onRequestImportGgb?()
        })
        actions.append(UIAction(title: "导出 .ggb", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            self?.requestExportGgbFile()
        })
        ggbBtn.menu = UIMenu(title: ".ggb 文件", children: actions)
    }

    private func refreshOverflowMenu() {
        var items: [UIMenuElement] = []
        if editingCardID != nil {
            items.append(UIAction(title: "另存为新卡片", image: UIImage(systemName: "plus")) { [weak self] _ in
                self?.requestCardExport(saveAsNew: true)
            })
        }
        let aspectActions = GeoGebraAspectPreset.allCases.map { preset in
            UIAction(title: preset.displayName, state: preset == currentAspectPreset ? .on : .off) { [weak self] _ in
                self?.setAspectPreset(preset, persist: true)
            }
        }
        items.append(UIMenu(title: "插入画幅", image: UIImage(systemName: "aspectratio"), children: aspectActions))
        items.append(UIAction(title: "存为模板", image: UIImage(systemName: "bookmark")) { [weak self] _ in
            self?.promptSaveCustomTemplate()
        })
        items.append(UIAction(title: "导入 .ggb", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
            self?.onRequestImportGgb?()
        })
        items.append(UIAction(title: "导出 .ggb", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            self?.requestExportGgbFile()
        })
        items.append(UIAction(title: "重置画布", image: UIImage(systemName: "arrow.counterclockwise"), attributes: .destructive) { [weak self] _ in
            self?.confirmResetBoard()
        })
        overflowBtn.menu = UIMenu(title: "画布操作", children: items)
    }

    // MARK: - Custom Template Persistence (Application Support)

    private struct CustomTemplate: Codable {
        let id: String
        var name: String
        let createdAt: Date
        let fileName: String
    }

    private static var templatesDirURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = base.appendingPathComponent("SampiFolioGeoTemplates", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var templatesIndexURL: URL {
        templatesDirURL.appendingPathComponent("index.json")
    }

    private func loadCustomTemplates() -> [CustomTemplate] {
        guard let data = try? Data(contentsOf: Self.templatesIndexURL),
              let list = try? JSONDecoder().decode([CustomTemplate].self, from: data) else {
            return []
        }
        return list
    }

    private func saveCustomTemplates(_ list: [CustomTemplate]) {
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: Self.templatesIndexURL, options: .atomic)
        }
    }

    private func refreshTemplateMenu() {
        let builtins: [UIMenuElement] = [
            UIAction(title: "抛物线参数") { [weak self] _ in self?.loadTemplate("parabola", mode: "graphing") },
            UIAction(title: "三角函数振幅/频率") { [weak self] _ in self?.loadTemplate("trig", mode: "graphing") },
            UIAction(title: "动态切线") { [weak self] _ in self?.loadTemplate("tangent", mode: "graphing") },
            UIAction(title: "定积分面积") { [weak self] _ in self?.loadTemplate("area", mode: "graphing") },
            UIAction(title: "三角形", image: UIImage(systemName: "triangle")) { [weak self] _ in
                self?.loadTemplate("triangle", mode: "geometry")
            },
            UIAction(title: "单位圆与动点") { [weak self] _ in self?.loadTemplate("circle", mode: "geometry") },
            UIAction(title: "椭圆定义") { [weak self] _ in self?.loadTemplate("ellipse", mode: "geometry") },
            UIAction(title: "3D 正方体") { [weak self] _ in self?.loadTemplate("solid", mode: "3d") },
            UIAction(title: "3D 圆锥") { [weak self] _ in self?.loadTemplate("cone", mode: "3d") }
        ]
        var children: [UIMenuElement] = [
            UIMenu(title: "内置数学模板", children: builtins)
        ]
        let customs = loadCustomTemplates()
        if !customs.isEmpty {
            let loadActions = customs.map { tpl in
                UIAction(title: tpl.name) { [weak self] _ in
                    let url = Self.templatesDirURL.appendingPathComponent(tpl.fileName)
                    if let b64 = try? String(contentsOf: url, encoding: .utf8), !b64.isEmpty {
                        self?.clearEditingCard()
                        self?.loadGgbBase64(b64)
                        self?.showBanner("已加载模板：\(tpl.name)", isError: false)
                    } else {
                        self?.showBanner("模板文件丢失：\(tpl.name)", isError: true)
                    }
                }
            }
            let deleteActions = customs.map { tpl in
                UIAction(title: "删除「\(tpl.name)」", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    guard let self else { return }
                    let url = Self.templatesDirURL.appendingPathComponent(tpl.fileName)
                    try? FileManager.default.removeItem(at: url)
                    self.saveCustomTemplates(self.loadCustomTemplates().filter { $0.id != tpl.id })
                    self.refreshTemplateMenu()
                    self.showBanner("已删除模板：\(tpl.name)", isError: false)
                }
            }
            children.append(UIMenu(title: "我的模板（\(customs.count)）", children: loadActions))
            children.append(UIMenu(title: "管理 / 删除模板", children: deleteActions))
        }
        tplBtn.menu = UIMenu(title: "GeoGebra 模板", children: children)
    }

    private func promptSaveCustomTemplate() {
        guard let presenter = onRequestPresenter?() ?? findViewController() else {
            showBanner("无法弹出命名对话框", isError: true)
            return
        }
        let alert = SFGlassDialog(title: "保存为自定义模板", message: "将当前 GeoGebra 构造保存在本机离线模板库", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "模板名称（如：极值与切线）" }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let rawName = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = rawName.isEmpty ? "未命名构造" : rawName
            let tag = "save_template_\(UUID().uuidString)"
            self.pendingTemplateNames[tag] = name
            self.webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.exportGgbBase64('\(tag)');", completionHandler: nil)
        })
        presenter.present(alert, animated: true)
    }

    private func findViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let vc = next as? UIViewController { return vc }
            responder = next
        }
        return nil
    }

    private func cleanupPendingExportFile() {
        if let url = pendingExportTempURL {
            try? FileManager.default.removeItem(at: url)
            pendingExportTempURL = nil
        }
    }

    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        cleanupPendingExportFile()
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        cleanupPendingExportFile()
        showBanner("已导出 .ggb 构造文件", isError: false)
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any],
              let type = dict["type"] as? String else { return }
        let payload = dict["payload"] as? String ?? ""
        if type == "ready" {
            isGeoReady = true
            selectMode(payload)
            hideBanner()
            if let targetMode = pendingMode {
                pendingMode = nil
                if targetMode != currentMode {
                    setMode(targetMode)
                    return
                }
            }
            if let file = pendingFile {
                pendingFile = nil
                loadGgbBase64(file)
            }
            if !pendingCommands.isEmpty {
                let queued = pendingCommands
                pendingCommands.removeAll()
                for cmds in queued {
                    runCommands(cmds)
                }
            }
            return
        }
        if type == "toast" {
            showBanner(payload, isError: false)
            return
        }
        if type == "error" {
            showBanner(payload, isError: true, autoHide: false)
            return
        }
        if type.hasPrefix("save_template_") || type == "save_template" {
            let name = pendingTemplateNames.removeValue(forKey: type) ?? "未命名构造"
            guard !payload.isEmpty else {
                showBanner("未获取到构造数据，请先创建图形", isError: true)
                return
            }
            let id = UUID().uuidString
            let fileName = "\(id).ggb.b64"
            let url = Self.templatesDirURL.appendingPathComponent(fileName)
            do {
                try payload.write(to: url, atomically: true, encoding: .utf8)
                var list = loadCustomTemplates()
                list.insert(CustomTemplate(id: id, name: name, createdAt: Date(), fileName: fileName), at: 0)
                saveCustomTemplates(list)
                refreshTemplateMenu()
                showBanner("已保存模板：\(name)", isError: false)
            } catch {
                showBanner("保存模板失败：\(error.localizedDescription)", isError: true)
            }
            return
        }
        if type.hasPrefix("export_ggb_") {
            guard pendingExportRequests.remove(type) != nil else { return }
            guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters), !data.isEmpty else {
                showBanner("未获取到可导出的 .ggb 数据", isError: true)
                return
            }
            cleanupPendingExportFile()
            let stamp = Int(Date().timeIntervalSince1970)
            let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("GeoGebra-\(stamp).ggb")
            do {
                try data.write(to: tempURL, options: .atomic)
                pendingExportTempURL = tempURL
                guard let presenter = onRequestPresenter?() ?? findViewController() else {
                    cleanupPendingExportFile()
                    showBanner("无法打开导出界面", isError: true)
                    return
                }
                let picker = UIDocumentPickerViewController(forExporting: [tempURL], asCopy: true)
                picker.delegate = self
                if let pop = picker.popoverPresentationController {
                    pop.sourceView = ggbBtn.isHidden ? overflowBtn : ggbBtn
                    pop.sourceRect = (ggbBtn.isHidden ? overflowBtn : ggbBtn).bounds
                }
                presenter.present(picker, animated: true)
            } catch {
                cleanupPendingExportFile()
                showBanner("写入临时文件失败：\(error.localizedDescription)", isError: true)
            }
            return
        }
        if type.hasPrefix("card_insert_") {
            guard pendingCardExport?.tag == type else { return }
            guard !payload.isEmpty else {
                pendingCardExport?.timeoutWork?.cancel()
                pendingCardExport = nil
                showBanner("未获取到 GeoGebra 构造数据", isError: true)
                return
            }
            pendingCardExport?.ggbBase64 = payload
            tryFinishCardExport()
            return
        }
        if type == "png" {
            guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
                  let img = UIImage(data: data) else {
                if pendingCardExport != nil {
                    pendingCardExport?.timeoutWork?.cancel()
                    pendingCardExport = nil
                }
                showBanner("未获取到有效图像", isError: true)
                return
            }
            if pendingCardExport != nil {
                pendingCardExport?.image = img
                pendingCardExport?.pngData = data
                tryFinishCardExport()
            } else {
                onSnapshotExported?(img, data)
                showBanner("已插入图像到画布", isError: false)
            }
        }
    }
}

/// Reference PDF viewer view for side-by-side floating windows.
public final class ReferencePDFWindowView: UIView {
    private let pdfView = PDFView()

    public init(url: URL, frame: CGRect) {
        super.init(frame: frame)
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        if let doc = PDFDocument(url: url) {
            pdfView.document = doc
            pdfView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(pdfView)
            NSLayoutConstraint.activate([
                pdfView.topAnchor.constraint(equalTo: topAnchor),
                pdfView.bottomAnchor.constraint(equalTo: bottomAnchor),
                pdfView.leadingAnchor.constraint(equalTo: leadingAnchor),
                pdfView.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
        } else {
            let emptyLabel = UILabel()
            emptyLabel.text = "无法打开 PDF 文件：\(url.lastPathComponent)\n请确认文件未损坏且具有读取权限。"
            emptyLabel.font = .preferredFont(forTextStyle: .callout)
            emptyLabel.adjustsFontForContentSizeCategory = true
            emptyLabel.textColor = .secondaryLabel
            emptyLabel.textAlignment = .center
            emptyLabel.numberOfLines = 0
            emptyLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(emptyLabel)
            NSLayoutConstraint.activate([
                emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
                emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20)
            ])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}

/// Hardware-decoded video playback floating window using AVPlayerLayer.
public final class VideoPlayerWindowView: UIView {
    private let player: AVPlayer
    private let playerLayer: AVPlayerLayer
    private let playButton = UIButton(type: .system)
    private let muteButton = UIButton(type: .system)
    private let seekSlider = UISlider()
    private let statusLabel = UILabel()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var itemStatusObservation: NSKeyValueObservation?

    public init(url: URL, frame: CGRect) {
        let item = AVPlayerItem(url: url)
        self.player = AVPlayer(playerItem: item)
        self.playerLayer = AVPlayerLayer(player: player)
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        layer.addSublayer(playerLayer)

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .white
        statusLabel.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.layer.cornerRadius = 10
        statusLabel.clipsToBounds = true
        statusLabel.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(statusLabel)

        playButton.setTitle("暂停", for: .normal)
        playButton.accessibilityLabel = "播放或暂停"
        SFDesignTokens.styleActionButton(playButton)
        playButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        playButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        playButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            if self.player.rate == 0 {
                if let item = self.player.currentItem,
                   item.currentTime() >= item.duration,
                   item.duration.isNumeric {
                    self.player.seek(to: .zero)
                }
                self.player.play()
                self.playButton.setTitle("暂停", for: .normal)
            } else {
                self.player.pause()
                self.playButton.setTitle("播放", for: .normal)
            }
        }, for: .touchUpInside)

        muteButton.setTitle("静音", for: .normal)
        muteButton.accessibilityLabel = "切换静音"
        SFDesignTokens.styleActionButton(muteButton)
        muteButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        muteButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.player.isMuted.toggle()
            self.muteButton.setTitle(self.player.isMuted ? "取消静音" : "静音", for: .normal)
        }, for: .touchUpInside)

        seekSlider.minimumValue = 0
        seekSlider.maximumValue = 1
        seekSlider.accessibilityLabel = "播放进度"
        seekSlider.addAction(UIAction { [weak self] _ in
            guard let self = self, let duration = self.player.currentItem?.duration.seconds, duration.isFinite, duration > 0 else { return }
            self.player.seek(to: CMTime(seconds: duration * Double(self.seekSlider.value), preferredTimescale: 600))
        }, for: .valueChanged)

        let glassControls = SFGlassPanelView()
        let controls = UIStackView(arrangedSubviews: [playButton, seekSlider, muteButton])
        controls.spacing = 8
        controls.alignment = .center
        controls.translatesAutoresizingMaskIntoConstraints = false
        glassControls.contentView.addSubview(controls)
        addSubview(glassControls)

        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),

            glassControls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            glassControls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            glassControls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            glassControls.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            controls.topAnchor.constraint(equalTo: glassControls.contentView.topAnchor, constant: 2),
            controls.bottomAnchor.constraint(equalTo: glassControls.contentView.bottomAnchor, constant: -2),
            controls.leadingAnchor.constraint(equalTo: glassControls.contentView.leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: glassControls.contentView.trailingAnchor, constant: -12)
        ])

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            guard let self = self, !self.seekSlider.isTracking, let duration = self.player.currentItem?.duration.seconds, duration.isFinite, duration > 0 else { return }
            self.seekSlider.value = Float(max(0, min(1, time.seconds / duration)))
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.playButton.setTitle("播放", for: .normal)
            self?.seekSlider.value = 1
        }

        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if observed.status == .failed {
                    self.playButton.setTitle("播放", for: .normal)
                    let desc = observed.error?.localizedDescription ?? "未知错误"
                    self.statusLabel.text = "视频加载失败：\(desc)"
                    self.statusLabel.isHidden = false
                }
            }
        }

        player.play()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }

    deinit {
        if let observer = timeObserver { player.removeTimeObserver(observer) }
        if let endObserver = endObserver { NotificationCenter.default.removeObserver(endObserver) }
        itemStatusObservation?.invalidate()
        player.pause()
    }
}
