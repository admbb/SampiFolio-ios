import UIKit

public extension Notification.Name {
    static let sfResizeHUDPreferenceDidChange = Notification.Name("sf.floatingWindow.resizeHUDPreferenceDidChange")
}

public extension SFDesignTokens {
    static let showResizeHUDKey = "sf.floatingWindow.showResizeHUD"

    static var isResizeHUDEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: showResizeHUDKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: showResizeHUDKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: showResizeHUDKey)
            if Thread.isMainThread {
                NotificationCenter.default.post(name: .sfResizeHUDPreferenceDidChange, object: nil)
            } else {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .sfResizeHUDPreferenceDidChange, object: nil)
                }
            }
        }
    }
}

/// Single ultra-thin bottom corner arc resize indicator (V9 §9 / enhanced).
/// Pure visual hint (`isUserInteractionEnabled = false`) using one `CAShapeLayer` without recreation.
@MainActor
public final class SFResizeArcBadgeView: UIView {
    public enum Corner {
        case bottomRight
        case bottomLeft
    }

    private let arcLayer = CAShapeLayer()
    public let corner: Corner

    public var cornerRadiusValue: CGFloat {
        didSet { if oldValue != cornerRadiusValue { updatePath() } }
    }
    public var bandInset: CGFloat {
        didSet { if oldValue != bandInset { updatePath() } }
    }
    public var isHighlighted: Bool = false {
        didSet { if oldValue != isHighlighted { updateStroke() } }
    }

    public init(cornerRadius: CGFloat = SFDesignTokens.cornerPanel, bandInset: CGFloat = 8, corner: Corner = .bottomRight) {
        self.cornerRadiusValue = cornerRadius
        self.bandInset = bandInset
        self.corner = corner
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        arcLayer.fillColor = UIColor.clear.cgColor
        arcLayer.lineCap = .round
        layer.addSublayer(arcLayer)
        updateStroke()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        arcLayer.frame = bounds
        updatePath()
        updateStroke()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle
            || previousTraitCollection?.accessibilityContrast != traitCollection.accessibilityContrast
            || previousTraitCollection?.displayScale != traitCollection.displayScale {
            updateStroke()
        }
    }

    private func updatePath() {
        guard bounds.width > 0, bounds.height > 0 else {
            arcLayer.path = nil
            return
        }
        let r = max(8, cornerRadiusValue)
        let arcRadius = max(4, r - bandInset * 0.5)
        let center: CGPoint
        let start: CGFloat
        let end: CGFloat
        switch corner {
        case .bottomRight:
            center = CGPoint(x: bounds.width - r, y: bounds.height - r)
            start = CGFloat(12.0 * .pi / 180.0)
            end = CGFloat(78.0 * .pi / 180.0)
        case .bottomLeft:
            center = CGPoint(x: r, y: bounds.height - r)
            start = CGFloat(102.0 * .pi / 180.0)
            end = CGFloat(168.0 * .pi / 180.0)
        }
        let path = UIBezierPath(arcCenter: center, radius: arcRadius, startAngle: start, endAngle: end, clockwise: true)
        arcLayer.path = path.cgPath
    }

    private func updateStroke() {
        let highContrast = traitCollection.accessibilityContrast == .high
        arcLayer.contentsScale = max(1, traitCollection.displayScale)
        if isHighlighted {
            arcLayer.lineWidth = 2.6
            let color = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)
            arcLayer.strokeColor = color.withAlphaComponent(1.0).cgColor
        } else {
            arcLayer.lineWidth = highContrast ? 2.5 : 2.0
            let base = UIColor.secondaryLabel.resolvedColor(with: traitCollection)
            arcLayer.strokeColor = base.withAlphaComponent(highContrast ? 0.90 : 0.72).cgColor
        }
    }
}

/// Reusable pure-UIKit L2 three-state floating tool window shell.
/// Hosts any `UIView` or child `UIViewController.view` without depending on App/AI/OCR modules.
@MainActor
public final class SFFloatingToolWindow: UIView {
    public let windowID: SFFloatingWindowID
    public let contentContainer = UIView()
    private let glass = SFGlassMaterialView(shape: .rounded(SFDesignTokens.cornerPanel), fallbackColor: .systemGroupedBackground)
    public var windowControlsAnchor: UIView { controls.isHidden ? titleBar : controls }
    public var windowResizeAnchor: UIView { resizeHandle }
    public var windowHeaderAnchor: UIView { titleBar }
    private let titleBar = UIView()
    private let grabber = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let sep: UIView
    private let controls = UIStackView()
    private let minBtn = SFDesignTokens.button()
    private let maxBtn = SFDesignTokens.button()
    private let closeBtn = SFDesignTokens.button()
    private let customHeaderHost = UIView()
    private var contentTopToSepConstraint: NSLayoutConstraint!
    private var contentTopToTitleBarConstraint: NSLayoutConstraint!
    private var customHeaderTrailingToControlsConstraint: NSLayoutConstraint!
    private var customHeaderTrailingToTitleBarConstraint: NSLayoutConstraint!
    private var grabberTopConstraint: NSLayoutConstraint!
    private var grabberWidthConstraint: NSLayoutConstraint!
    private var grabberHeightConstraint: NSLayoutConstraint!
    private var controlsTrailingConstraint: NSLayoutConstraint!
    private var controlsCenterYConstraint: NSLayoutConstraint!
    private var customHeaderInstalled = false
    private var allowsDoubleTapMaximize = false
    private var doubleTapMaximizeRecognizer: UITapGestureRecognizer?
    private enum ResizeRegion {
        case bottomRight
        case bottomLeft
        case leftEdge
        case rightEdge
        case bottomEdge
    }

    private let resizeHandle = UIView()
    private let resizeBadge = SFResizeArcBadgeView(cornerRadius: SFDesignTokens.cornerPanel, bandInset: 8, corner: .bottomRight)
    private let leftResizeHandle = UIView()
    private let leftResizeBadge = SFResizeArcBadgeView(cornerRadius: SFDesignTokens.cornerPanel, bandInset: 8, corner: .bottomLeft)
    private let leftEdgeHandle = UIView()
    private let rightEdgeHandle = UIView()
    private let bottomEdgeHandle = UIView()
    private let resizeSizePill = UILabel()
    private var resizePanMap: [ObjectIdentifier: ResizeRegion] = [:]
    private var hoverMap: [ObjectIdentifier: ResizeRegion] = [:]
    private var activeResizeRegion: ResizeRegion?
    private var hoveredResizeRegions = Set<ObjectIdentifier>()
    private var isResizing = false
    nonisolated(unsafe) private var resizeHUDObserver: NSObjectProtocol?

    public private(set) var record: SFFloatingWindowRecord
    public var minSize = CGSize(width: SFFloatingThresholds.minWindowWidth, height: SFFloatingThresholds.minWindowHeight)
    public static let titleBarHeight: CGFloat = 52
    public var lockedContentInsets: UIEdgeInsets = .zero
    /// Optional locked content aspect ratio (width / height, excluding the 52pt title bar).
    public var lockedContentAspectRatio: CGFloat? = nil
    public var usableBoundsProvider: (() -> CGRect)?
    public var tabBandProvider: (() -> CGRect)?

    public var onActivate: ((SFFloatingWindowID) -> Void)?
    public var onRecordChanged: ((SFFloatingWindowID, SFFloatingWindowRecord, Bool) -> Void)?
    public var onRequestClose: ((SFFloatingWindowID) -> Void)?
    public var onTransition: ((SFFloatingWindowID, SFFloatingStateMachine.Outcome) -> Void)?
    public var onMaximizeStateChanged: ((Bool) -> Void)?
    public var onResizeEnded: (() -> Void)?
    public var onDragMoved: ((_ windowFrame: CGRect, _ touchInHost: CGPoint) -> Void)?
    public var onDragEndedOverride: ((_ windowFrame: CGRect, _ touchInHost: CGPoint) -> Bool)?

    private var dragStartFrame = CGRect.zero
    private var resizeStartFrame = CGRect.zero
    private var resizeStartRecord: SFFloatingWindowRecord?
    private var isInteracting = false
    private var isCrossingHideThreshold = false

    public var isWindowMaximized: Bool { record.isMaximized }

    public var titleText: String {
        get { titleLabel.text ?? "" }
        set {
            titleLabel.text = newValue
            accessibilityLabel = newValue
        }
    }

    public init(id: SFFloatingWindowID, title: String, symbol: String? = nil, record: SFFloatingWindowRecord) {
        self.windowID = id
        self.record = record
        self.sep = SFGlassComponents.separator(leading: 0, trailing: 0, displayScale: 2)
        super.init(frame: record.lastExpandedFrame)
        backgroundColor = .clear
        layer.cornerRadius = SFDesignTokens.cornerPanel
        layer.cornerCurve = .continuous
        if !SFDesignTokens.usesNativeGlass {
            SFDesignTokens.applyFloatingShadow(to: self, opacity: 0.14, radius: 22, offsetY: 8)
        }
        accessibilityLabel = title

        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        grabber.backgroundColor = UIColor.tertiaryLabel.withAlphaComponent(0.65)
        grabber.layer.cornerRadius = 2.0
        grabber.translatesAutoresizingMaskIntoConstraints = false
        grabber.isUserInteractionEnabled = false

        iconView.image = UIImage(
            systemName: symbol ?? id.kind.defaultSymbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        iconView.tintColor = SFDesignTokens.brandAccent
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.isUserInteractionEnabled = false
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        titleLabel.text = title
        SFDesignTokens.styleToolTitle(titleLabel)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.accessibilityTraits = .header
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.isUserInteractionEnabled = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        configureHeaderBtn(minBtn, symbol: "minus", label: "最小化") { [weak self] in
            guard let self else { return }
            self.applyEvent(.minimize(available: self.usableBounds()))
        }
        configureHeaderBtn(maxBtn, symbol: "arrow.up.left.and.arrow.down.right", label: "最大化") { [weak self] in
            guard let self else { return }
            self.applyEvent(.toggleMaximize(available: self.usableBounds()))
        }
        configureHeaderBtn(closeBtn, symbol: "xmark", label: "关闭窗口") { [weak self] in
            guard let self else { return }
            self.onRequestClose?(self.windowID)
        }

        controls.addArrangedSubview(minBtn)
        controls.addArrangedSubview(maxBtn)
        controls.addArrangedSubview(closeBtn)
        controls.alignment = .center
        controls.spacing = 0
        controls.translatesAutoresizingMaskIntoConstraints = false
        controls.setContentCompressionResistancePriority(.required, for: .horizontal)
        controls.setContentHuggingPriority(.required, for: .horizontal)

        customHeaderHost.translatesAutoresizingMaskIntoConstraints = false
        customHeaderHost.backgroundColor = .clear
        customHeaderHost.isHidden = true

        titleBar.backgroundColor = .clear
        titleBar.translatesAutoresizingMaskIntoConstraints = false
        titleBar.addSubview(grabber)
        titleBar.addSubview(iconView)
        titleBar.addSubview(titleLabel)
        titleBar.addSubview(customHeaderHost)
        titleBar.addSubview(controls)

        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        drag.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        drag.delegate = self
        titleBar.addGestureRecognizer(drag)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleTitleBarDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
            NSNumber(value: UITouch.TouchType.pencil.rawValue)
        ]
        doubleTap.delegate = self
        doubleTap.isEnabled = false
        titleBar.addGestureRecognizer(doubleTap)
        doubleTapMaximizeRecognizer = doubleTap

        sep.translatesAutoresizingMaskIntoConstraints = false

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.backgroundColor = .clear
        contentContainer.clipsToBounds = true
        contentContainer.layer.cornerRadius = SFDesignTokens.cornerPanel
        contentContainer.layer.cornerCurve = .continuous
        contentContainer.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]

        glass.contentView.addSubview(titleBar)
        glass.contentView.addSubview(sep)
        glass.contentView.addSubview(contentContainer)

        // Dual 44x44pt bottom corner resize hit areas + three 12pt edge hit areas + visible arc indicators.
        let resizeActions = [
            UIAccessibilityCustomAction(name: "增大窗口") { [weak self] _ in
                self?.accessibilityResize(delta: CGSize(width: 48, height: 48)) ?? false
            },
            UIAccessibilityCustomAction(name: "减小窗口") { [weak self] _ in
                self?.accessibilityResize(delta: CGSize(width: -48, height: -48)) ?? false
            }
        ]
        resizeHandle.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.backgroundColor = .clear
        resizeHandle.accessibilityLabel = "拖动右下角调整窗口大小"
        resizeHandle.isAccessibilityElement = true
        resizeHandle.accessibilityCustomActions = resizeActions

        leftResizeHandle.translatesAutoresizingMaskIntoConstraints = false
        leftResizeHandle.backgroundColor = .clear
        leftResizeHandle.accessibilityLabel = "拖动左下角调整窗口大小"
        leftResizeHandle.isAccessibilityElement = true
        leftResizeHandle.accessibilityCustomActions = resizeActions

        leftEdgeHandle.translatesAutoresizingMaskIntoConstraints = false
        leftEdgeHandle.backgroundColor = .clear
        rightEdgeHandle.translatesAutoresizingMaskIntoConstraints = false
        rightEdgeHandle.backgroundColor = .clear
        bottomEdgeHandle.translatesAutoresizingMaskIntoConstraints = false
        bottomEdgeHandle.backgroundColor = .clear

        let handleSpecs: [(UIView, ResizeRegion)] = [
            (resizeHandle, .bottomRight),
            (leftResizeHandle, .bottomLeft),
            (leftEdgeHandle, .leftEdge),
            (rightEdgeHandle, .rightEdge),
            (bottomEdgeHandle, .bottomEdge)
        ]
        for (handle, region) in handleSpecs {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:)))
            pan.allowedTouchTypes = [
                NSNumber(value: UITouch.TouchType.direct.rawValue),
                NSNumber(value: UITouch.TouchType.indirectPointer.rawValue),
                NSNumber(value: UITouch.TouchType.pencil.rawValue)
            ]
            pan.delegate = self
            handle.addGestureRecognizer(pan)
            resizePanMap[ObjectIdentifier(pan)] = region
            if #available(iOS 13.4, *) {
                let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleResizeHover(_:)))
                handle.addGestureRecognizer(hover)
                hoverMap[ObjectIdentifier(hover)] = region
                handle.addInteraction(UIPointerInteraction(delegate: self))
            }
        }

        resizeBadge.translatesAutoresizingMaskIntoConstraints = false
        leftResizeBadge.translatesAutoresizingMaskIntoConstraints = false

        resizeSizePill.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        resizeSizePill.textColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(white: 0.96, alpha: 1.0) : .white
        }
        resizeSizePill.textAlignment = .center
        resizeSizePill.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.18, alpha: 0.92)
                : UIColor(red: 0.114, green: 0.153, blue: 0.231, alpha: 0.88)
        }
        resizeSizePill.layer.cornerRadius = 12
        resizeSizePill.layer.cornerCurve = .continuous
        resizeSizePill.layer.borderWidth = 0.5
        resizeSizePill.layer.borderColor = UIColor.clear.cgColor
        resizeSizePill.clipsToBounds = true
        resizeSizePill.isUserInteractionEnabled = false
        resizeSizePill.alpha = 0
        resizeSizePill.isHidden = true
        resizeSizePill.translatesAutoresizingMaskIntoConstraints = false
        updateResizeSizePillAppearance()
        resizeHUDObserver = NotificationCenter.default.addObserver(
            forName: .sfResizeHUDPreferenceDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                if !SFDesignTokens.isResizeHUDEnabled {
                    self?.hideResizeSizePill(immediate: true)
                }
            }
        }

        glass.contentView.addSubview(leftEdgeHandle)
        glass.contentView.addSubview(rightEdgeHandle)
        glass.contentView.addSubview(bottomEdgeHandle)
        glass.contentView.addSubview(leftResizeHandle)
        glass.contentView.addSubview(resizeHandle)
        glass.contentView.addSubview(leftResizeBadge)
        glass.contentView.addSubview(resizeBadge)
        glass.contentView.addSubview(resizeSizePill)

        let topToSep = contentContainer.topAnchor.constraint(equalTo: sep.bottomAnchor)
        let topToTitleBar = contentContainer.topAnchor.constraint(equalTo: titleBar.bottomAnchor)
        topToTitleBar.isActive = false
        contentTopToSepConstraint = topToSep
        contentTopToTitleBarConstraint = topToTitleBar

        let customTrailingControls = customHeaderHost.trailingAnchor.constraint(equalTo: controls.leadingAnchor)
        let customTrailingTitleBar = customHeaderHost.trailingAnchor.constraint(equalTo: titleBar.trailingAnchor)
        customTrailingTitleBar.isActive = false
        customHeaderTrailingToControlsConstraint = customTrailingControls
        customHeaderTrailingToTitleBarConstraint = customTrailingTitleBar

        grabberTopConstraint = grabber.topAnchor.constraint(equalTo: titleBar.topAnchor, constant: 6)
        grabberWidthConstraint = grabber.widthAnchor.constraint(equalToConstant: 36)
        grabberHeightConstraint = grabber.heightAnchor.constraint(equalToConstant: 4)
        controlsTrailingConstraint = controls.trailingAnchor.constraint(equalTo: titleBar.trailingAnchor, constant: -4)
        controlsCenterYConstraint = controls.centerYAnchor.constraint(equalTo: titleBar.centerYAnchor, constant: 5)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),

            titleBar.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            titleBar.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            titleBar.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            titleBar.heightAnchor.constraint(equalToConstant: Self.titleBarHeight),

            grabberTopConstraint,
            grabber.centerXAnchor.constraint(equalTo: titleBar.centerXAnchor),
            grabberWidthConstraint,
            grabberHeightConstraint,

            iconView.leadingAnchor.constraint(equalTo: titleBar.leadingAnchor, constant: 14),
            iconView.centerYAnchor.constraint(equalTo: titleBar.centerYAnchor, constant: 5),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: titleBar.centerYAnchor, constant: 5),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: controls.leadingAnchor, constant: -6),

            customHeaderHost.topAnchor.constraint(equalTo: titleBar.topAnchor),
            customHeaderHost.bottomAnchor.constraint(equalTo: titleBar.bottomAnchor),
            customHeaderHost.leadingAnchor.constraint(equalTo: titleBar.leadingAnchor),
            customTrailingControls,

            controlsTrailingConstraint,
            controlsCenterYConstraint,

            sep.topAnchor.constraint(equalTo: titleBar.bottomAnchor),
            sep.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),

            topToSep,
            contentContainer.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),

            resizeHandle.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            resizeHandle.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            resizeHandle.widthAnchor.constraint(equalToConstant: 44),
            resizeHandle.heightAnchor.constraint(equalToConstant: 44),

            leftResizeHandle.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            leftResizeHandle.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            leftResizeHandle.widthAnchor.constraint(equalToConstant: 44),
            leftResizeHandle.heightAnchor.constraint(equalToConstant: 44),

            leftEdgeHandle.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            leftEdgeHandle.topAnchor.constraint(equalTo: titleBar.bottomAnchor),
            leftEdgeHandle.bottomAnchor.constraint(equalTo: leftResizeHandle.topAnchor),
            leftEdgeHandle.widthAnchor.constraint(equalToConstant: 12),

            rightEdgeHandle.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            rightEdgeHandle.topAnchor.constraint(equalTo: titleBar.bottomAnchor),
            rightEdgeHandle.bottomAnchor.constraint(equalTo: resizeHandle.topAnchor),
            rightEdgeHandle.widthAnchor.constraint(equalToConstant: 12),

            bottomEdgeHandle.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            bottomEdgeHandle.leadingAnchor.constraint(equalTo: leftResizeHandle.trailingAnchor),
            bottomEdgeHandle.trailingAnchor.constraint(equalTo: resizeHandle.leadingAnchor),
            bottomEdgeHandle.heightAnchor.constraint(equalToConstant: 12),

            resizeBadge.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            resizeBadge.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            resizeBadge.widthAnchor.constraint(equalToConstant: 44),
            resizeBadge.heightAnchor.constraint(equalToConstant: 44),

            leftResizeBadge.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            leftResizeBadge.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            leftResizeBadge.widthAnchor.constraint(equalToConstant: 44),
            leftResizeBadge.heightAnchor.constraint(equalToConstant: 44),

            resizeSizePill.centerXAnchor.constraint(equalTo: glass.contentView.centerXAnchor),
            resizeSizePill.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -14),
            resizeSizePill.widthAnchor.constraint(greaterThanOrEqualToConstant: 92),
            resizeSizePill.heightAnchor.constraint(equalToConstant: 24)
        ])

        syncChromeForState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        if let obs = resizeHUDObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            updateResizeSizePillAppearance()
        }
    }

    /// Installs a single-row custom header inside the 52pt shell titleBar (V9 §8.1, §14.2).
    /// Replaces the stock title and separator. Set cornerMaskDisabled to false to clip the bottom corners.
    public func installCustomHeader(
        _ customView: UIView,
        showsMaximizeButton: Bool = true,
        allowsDoubleTapMaximize: Bool = false,
        cornerMaskDisabled: Bool = true,
        hidesBuiltInWindowControls: Bool = false
    ) {
        customHeaderHost.subviews.forEach { $0.removeFromSuperview() }
        customView.translatesAutoresizingMaskIntoConstraints = false
        customHeaderHost.addSubview(customView)
        NSLayoutConstraint.activate([
            customView.topAnchor.constraint(equalTo: customHeaderHost.topAnchor),
            customView.bottomAnchor.constraint(equalTo: customHeaderHost.bottomAnchor),
            customView.leadingAnchor.constraint(equalTo: customHeaderHost.leadingAnchor),
            customView.trailingAnchor.constraint(equalTo: customHeaderHost.trailingAnchor)
        ])

        customHeaderInstalled = true
        self.allowsDoubleTapMaximize = allowsDoubleTapMaximize
        doubleTapMaximizeRecognizer?.isEnabled = allowsDoubleTapMaximize
        iconView.isHidden = true
        titleLabel.isHidden = true
        sep.isHidden = true
        customHeaderHost.isHidden = false
        controls.isHidden = hidesBuiltInWindowControls
        customHeaderTrailingToControlsConstraint.isActive = !hidesBuiltInWindowControls
        customHeaderTrailingToTitleBarConstraint.isActive = hidesBuiltInWindowControls
        maxBtn.isHidden = !showsMaximizeButton

        grabberTopConstraint.constant = 5
        grabberWidthConstraint.constant = 32
        grabberHeightConstraint.constant = 3
        grabber.layer.cornerRadius = 1.5
        controlsTrailingConstraint.constant = -2
        controlsCenterYConstraint.constant = 4

        contentTopToSepConstraint.isActive = false
        contentTopToTitleBarConstraint.isActive = true

        contentContainer.clipsToBounds = !cornerMaskDisabled
        contentContainer.layer.cornerRadius = cornerMaskDisabled ? 0 : SFDesignTokens.cornerPanel

        if allowsDoubleTapMaximize {
            titleBar.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "最大化或还原窗口") { [weak self] _ in
                    self?.triggerMaximizeToggle()
                    return true
                }
            ]
        }
        syncChromeForState()
    }

    public func setShowsMaximizeButton(_ shows: Bool) {
        maxBtn.isHidden = !shows
    }

    public func triggerMinimize() {
        applyEvent(.minimize(available: usableBounds()))
    }

    public func triggerMaximizeToggle() {
        applyEvent(.toggleMaximize(available: usableBounds()))
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
        // Outermost 18×18pt physical corner always wins for resizing; inner area passes through to underlying UIControl.
        if !resizeHandle.isHidden {
            let handlePt = convert(point, to: resizeHandle)
            if resizeHandle.bounds.contains(handlePt) {
                let inCorner = handlePt.x >= resizeHandle.bounds.width - 18 && handlePt.y >= resizeHandle.bounds.height - 18
                if inCorner {
                    onActivate?(windowID)
                    return resizeHandle
                }
                let contentPt = convert(point, to: contentContainer)
                if let candidate = contentContainer.hitTest(contentPt, with: event), candidate is UIControl {
                    onActivate?(windowID)
                    return candidate
                }
            }
        }
        if !leftResizeHandle.isHidden {
            let handlePt = convert(point, to: leftResizeHandle)
            if leftResizeHandle.bounds.contains(handlePt) {
                let inCorner = handlePt.x <= 18 && handlePt.y >= leftResizeHandle.bounds.height - 18
                if inCorner {
                    onActivate?(windowID)
                    return leftResizeHandle
                }
                let contentPt = convert(point, to: contentContainer)
                if let candidate = contentContainer.hitTest(contentPt, with: event), candidate is UIControl {
                    onActivate?(windowID)
                    return candidate
                }
            }
        }
        // Outside the physical corner, keep Pencil strokes on the embedded content.
        if event?.allTouches?.contains(where: { $0.type == .pencil }) == true,
           let target = contentContainer.hitTest(convert(point, to: contentContainer), with: event) {
            onActivate?(windowID)
            return target
        }
        let hit = super.hitTest(point, with: event)
        if hit != nil {
            onActivate?(windowID)
        }
        return hit
    }

    public func updateRecord(_ updated: SFFloatingWindowRecord, animated: Bool = false) {
        record = updated
        let targetFrame = updated.lastExpandedFrame
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.frame = targetFrame
            }
        } else {
            frame = targetFrame
        }
        syncChromeForState()
    }

    public func fitInside(_ safe: CGRect) {
        guard !isInteracting else { return }
        if record.isMaximized {
            frame = SFFloatingStateMachine.clampExpanded(safe.insetBy(dx: 8, dy: 8), within: safe, minSize: minSize)
        } else {
            let fitted = SFFloatingStateMachine.clampExpanded(frame, within: safe, minSize: minSize)
            frame = applyAspectRatioLock(to: fitted, region: .bottomRight, safe: safe)
        }
        record.lastExpandedFrame = frame
    }

    private func usableBounds() -> CGRect {
        usableBoundsProvider?() ?? superview?.safeAreaLayoutGuide.layoutFrame ?? superview?.bounds ?? frame
    }

    private func syncChromeForState() {
        let maxed = record.isMaximized
        let sym = maxed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        maxBtn.setImage(
            UIImage(systemName: sym, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)),
            for: .normal
        )
        maxBtn.accessibilityLabel = maxed ? "还原窗口" : "最大化"
        resizeHandle.isHidden = false
        resizeBadge.isHidden = false
        leftResizeHandle.isHidden = false
        leftResizeBadge.isHidden = false
        leftEdgeHandle.isHidden = false
        rightEdgeHandle.isHidden = false
        bottomEdgeHandle.isHidden = false
        grabber.alpha = maxed ? 0.25 : 0.65
        onMaximizeStateChanged?(maxed)
    }

    private func updateResizeBadgeHighlights() {
        let hovering = !hoveredResizeRegions.isEmpty
        resizeBadge.isHighlighted = isResizing && (activeResizeRegion == .bottomRight || activeResizeRegion == .rightEdge || activeResizeRegion == .bottomEdge)
            || hovering
        leftResizeBadge.isHighlighted = isResizing && (activeResizeRegion == .bottomLeft || activeResizeRegion == .leftEdge || activeResizeRegion == .bottomEdge)
            || hovering
    }

    private func updateResizeSizePillAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        resizeSizePill.layer.borderColor = isDark
            ? UIColor.white.withAlphaComponent(0.18).cgColor
            : UIColor.clear.cgColor
    }

    private func showResizeSizePill(_ size: CGSize) {
        guard SFDesignTokens.isResizeHUDEnabled else {
            hideResizeSizePill(immediate: true)
            return
        }
        resizeSizePill.text = "  \(Int(size.width.rounded())) × \(Int(size.height.rounded()))  "
        updateResizeSizePillAppearance()
        resizeSizePill.isHidden = false
        resizeSizePill.alpha = 1
        glass.contentView.bringSubviewToFront(resizeSizePill)
    }

    private func hideResizeSizePill(immediate: Bool = false) {
        if immediate || UIAccessibility.isReduceMotionEnabled {
            resizeSizePill.alpha = 0
            resizeSizePill.isHidden = true
            return
        }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.resizeSizePill.alpha = 0
        } completion: { finished in
            if finished && !self.isResizing {
                self.resizeSizePill.isHidden = true
            }
        }
    }

    private func applyEvent(_ event: SFFloatingStateMachine.Event) {
        let outcome = SFFloatingStateMachine.apply(event, to: record, minSize: minSize)
        record = outcome.record
        if outcome.snappedToEdge {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        if outcome.changedMode {
            onTransition?(windowID, outcome)
        } else {
            updateRecord(outcome.record, animated: true)
            onRecordChanged?(windowID, outcome.record, true)
        }
    }

    private func applyAspectRatioLock(to rect: CGRect, region: ResizeRegion, safe: CGRect) -> CGRect {
        guard let ratio = lockedContentAspectRatio, ratio.isFinite, ratio > 0.1 else {
            return rect
        }
        let dx = lockedContentInsets.left + lockedContentInsets.right
        let dy = Self.titleBarHeight + lockedContentInsets.top + lockedContentInsets.bottom
        // Use the padded bounds so the final clamp cannot trim just one axis.
        let available = SFFloatingStateMachine.clampExpanded(safe, within: safe, minSize: minSize)
        let fromLeft = region == .bottomLeft || region == .leftEdge
        let roomX = fromLeft ? rect.maxX - available.minX : available.maxX - rect.minX
        let roomY = available.maxY - rect.minY
        let minWidth = max(min(minSize.width, available.width), dx + (min(minSize.height, available.height) - dy) * ratio)
        let maxWidth = min(available.width, dx + (available.height - dy) * ratio)
        guard maxWidth >= minWidth else {
            // Split View can be too small for both minima. Keep controls accessible.
            return SFFloatingStateMachine.clampExpanded(rect, within: safe, minSize: minSize)
        }
        let requested = region == .bottomEdge ? dx + (rect.height - dy) * ratio : rect.width
        let width = max(minWidth, min(requested, maxWidth, roomX, dx + (roomY - dy) * ratio))
        let height = dy + (width - dx) / ratio
        let x = fromLeft ? rect.maxX - width : rect.minX
        let result = CGRect(x: x, y: rect.minY, width: width, height: height)
        return SFFloatingStateMachine.clampExpanded(result, within: safe, minSize: minSize)
    }

    public func applyAspectRatioLockIfNeeded(within safe: CGRect) {
        guard !record.isMaximized, lockedContentAspectRatio != nil else { return }
        let locked = applyAspectRatioLock(to: frame, region: .bottomRight, safe: safe)
        let clamped = SFFloatingStateMachine.clampExpanded(locked, within: safe, minSize: minSize)
        var next = record
        next.lastExpandedFrame = clamped
        record = next
        frame = clamped
        onRecordChanged?(windowID, next, true)
    }

    private func accessibilityResize(delta: CGSize) -> Bool {
        guard !record.isMaximized else { return false }
        let safe = usableBounds()
        var next = record
        let proposed = CGRect(
            origin: frame.origin,
            size: CGSize(width: frame.width + delta.width, height: frame.height + delta.height)
        )
        let constrained = applyAspectRatioLock(to: proposed, region: .bottomRight, safe: safe)
        next.lastExpandedFrame = SFFloatingStateMachine.clampExpanded(constrained, within: safe, minSize: minSize)
        record = next
        frame = next.lastExpandedFrame
        onRecordChanged?(windowID, next, true)
        return true
    }

    @objc private func handleTitleBarDoubleTap(_ gr: UITapGestureRecognizer) {
        guard allowsDoubleTapMaximize, gr.state == .ended else { return }
        applyEvent(.toggleMaximize(available: usableBounds()))
    }

    @objc private func handleResizeHover(_ gr: UIHoverGestureRecognizer) {
        let key = ObjectIdentifier(gr)
        switch gr.state {
        case .began, .changed:
            hoveredResizeRegions.insert(key)
        default:
            hoveredResizeRegions.remove(key)
        }
        updateResizeBadgeHighlights()
    }

    @objc private func handleDrag(_ gr: UIPanGestureRecognizer) {
        guard !record.isMaximized, let host = superview else { return }
        let safe = usableBounds()
        let band = tabBandProvider?() ?? safe
        switch gr.state {
        case .began:
            isInteracting = true
            isCrossingHideThreshold = false
            dragStartFrame = frame
            onActivate?(windowID)
        case .changed:
            let t = gr.translation(in: host)
            let raw = dragStartFrame.offsetBy(dx: t.x, dy: t.y)
            // Allow generous overhang so users can smoothly cross the 24pt hide threshold.
            let maxOverhang = SFFloatingThresholds.expandedDragMaxOverhang
            frame = CGRect(
                x: max(safe.minX - maxOverhang, min(safe.maxX - raw.width + maxOverhang, raw.origin.x)),
                y: max(safe.minY, min(safe.maxY - 52, raw.origin.y)),
                width: raw.width,
                height: raw.height
            )
            onDragMoved?(frame, gr.location(in: host))
            let willHide = SFFloatingStateMachine.hideOverhangSideIfExceeded(frame: frame, within: safe) != nil
            if willHide != isCrossingHideThreshold {
                isCrossingHideThreshold = willHide
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let targetAlpha: CGFloat = willHide ? 0.78 : 1.0
                if UIAccessibility.isReduceMotionEnabled {
                    alpha = targetAlpha
                } else {
                    UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                        self.alpha = targetAlpha
                    }
                }
            }
        case .ended:
            isInteracting = false
            isCrossingHideThreshold = false
            alpha = 1.0
            let touchInHost = gr.location(in: host)
            if onDragEndedOverride?(frame, touchInHost) == true {
                return
            }
            let outcome = SFFloatingStateMachine.apply(.commitExpandedFrame(frame, within: safe, tabBand: band), to: record, minSize: minSize)
            record = outcome.record
            if outcome.snappedToEdge {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            if outcome.changedMode {
                onTransition?(windowID, outcome)
            } else {
                updateRecord(outcome.record, animated: true)
                onRecordChanged?(windowID, outcome.record, true)
            }
        default:
            isInteracting = false
            isCrossingHideThreshold = false
            alpha = 1.0
            onDragMoved?(.null, .zero)
            updateRecord(record, animated: true)
        }
    }

    @objc private func handleResize(_ gr: UIPanGestureRecognizer) {
        guard let host = superview, let region = resizePanMap[ObjectIdentifier(gr)] else { return }
        let safe = usableBounds()
        switch gr.state {
        case .began:
            isInteracting = true
            isResizing = true
            activeResizeRegion = region
            resizeStartRecord = record
            if record.isMaximized {
                record.isMaximized = false
                record.preMaximizeFrame = nil
                syncChromeForState()
            }
            resizeStartFrame = frame
            updateResizeBadgeHighlights()
            showResizeSizePill(frame.size)
            onActivate?(windowID)
        case .changed:
            let t = gr.translation(in: host)
            var nextFrame = resizeStartFrame
            switch region {
            case .bottomRight:
                let w = min(safe.maxX - resizeStartFrame.minX, max(minSize.width, resizeStartFrame.width + t.x))
                let h = min(safe.maxY - resizeStartFrame.minY, max(minSize.height, resizeStartFrame.height + t.y))
                nextFrame = CGRect(origin: resizeStartFrame.origin, size: CGSize(width: w, height: h))
            case .bottomLeft:
                let maxW = max(minSize.width, resizeStartFrame.maxX - safe.minX)
                let w = min(maxW, max(minSize.width, resizeStartFrame.width - t.x))
                let h = min(safe.maxY - resizeStartFrame.minY, max(minSize.height, resizeStartFrame.height + t.y))
                nextFrame = CGRect(x: resizeStartFrame.maxX - w, y: resizeStartFrame.minY, width: w, height: h)
            case .leftEdge:
                let maxW = max(minSize.width, resizeStartFrame.maxX - safe.minX)
                let w = min(maxW, max(minSize.width, resizeStartFrame.width - t.x))
                nextFrame = CGRect(x: resizeStartFrame.maxX - w, y: resizeStartFrame.minY, width: w, height: resizeStartFrame.height)
            case .rightEdge:
                let w = min(safe.maxX - resizeStartFrame.minX, max(minSize.width, resizeStartFrame.width + t.x))
                nextFrame = CGRect(origin: resizeStartFrame.origin, size: CGSize(width: w, height: resizeStartFrame.height))
            case .bottomEdge:
                let h = min(safe.maxY - resizeStartFrame.minY, max(minSize.height, resizeStartFrame.height + t.y))
                nextFrame = CGRect(origin: resizeStartFrame.origin, size: CGSize(width: resizeStartFrame.width, height: h))
            }
            nextFrame = applyAspectRatioLock(to: nextFrame, region: region, safe: safe)
            frame = nextFrame
            showResizeSizePill(nextFrame.size)
        case .ended:
            isInteracting = false
            resizeStartRecord = nil
            isResizing = false
            activeResizeRegion = nil
            updateResizeBadgeHighlights()
            hideResizeSizePill()
            var next = record
            next.isMaximized = false
            next.preMaximizeFrame = nil
            next.lastExpandedFrame = SFFloatingStateMachine.clampExpanded(frame, within: safe, minSize: minSize)
            record = next
            frame = next.lastExpandedFrame
            syncChromeForState()
            onRecordChanged?(windowID, next, true)
            onResizeEnded?()
        default:
            isInteracting = false
            isResizing = false
            activeResizeRegion = nil
            updateResizeBadgeHighlights()
            hideResizeSizePill(immediate: true)
            let original = resizeStartRecord ?? record
            resizeStartRecord = nil
            updateRecord(original, animated: true)
        }
    }

    private func configureHeaderBtn(_ b: UIButton, symbol: String, label: String, action: @escaping () -> Void) {
        b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        b.tintColor = .secondaryLabel
        SFDesignTokens.applyIconInteraction(to: b, tooltip: label)
        let width = b.widthAnchor.constraint(equalToConstant: 44)
        width.priority = UILayoutPriority(999) // Hidden arranged controls must be able to collapse.
        width.isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
}

extension SFFloatingToolWindow: UIGestureRecognizerDelegate {
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if resizePanMap[ObjectIdentifier(gestureRecognizer)] != nil {
            return true
        }
        var current: UIView? = touch.view
        while let v = current, v !== titleBar && v !== self {
            if v is UIControl || v is UISegmentedControl { return false }
            current = v.superview
        }
        return true
    }
}

@available(iOS 13.4, *)
extension SFFloatingToolWindow: UIPointerInteractionDelegate {
    public func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        guard let handle = interaction.view else { return nil }
        if handle === leftEdgeHandle || handle === rightEdgeHandle {
            return UIPointerStyle(shape: .verticalBeam(length: 20), constrainedAxes: [])
        }
        if handle === bottomEdgeHandle {
            return UIPointerStyle(shape: .horizontalBeam(length: 20), constrainedAxes: [])
        }
        let x = handle === leftResizeHandle ? handle.bounds.minX : handle.bounds.maxX - 18
        let target = CGRect(x: x, y: handle.bounds.maxY - 18, width: 18, height: 18)
        return UIPointerStyle(shape: .roundedRect(target, radius: 5), constrainedAxes: [])
    }
}

/// 44×44pt L3 free floating bubble with single monochrome SF Symbol, zero text,
/// 3-second idle icon soften (glass shell stays alpha = 1.0), and minimal context menu.
@MainActor
public final class SFFloatingBubbleView: UIView, UIContextMenuInteractionDelegate {
    public let windowID: SFFloatingWindowID
    private let glass = SFGlassMaterialView(interactive: false, shape: .capsule)
    private let iconView = UIImageView()
    private var idleTimer: Timer?
    private var dragging = false
    private var startCenter = CGPoint.zero

    public var usableBoundsProvider: (() -> CGRect)?
    public var onTapExpand: ((SFFloatingWindowID) -> Void)?
    public var onRelease: ((SFFloatingWindowID, CGPoint) -> Void)?
    public var onMenuAction: ((SFFloatingWindowID, SFFloatingMenuAction) -> Void)?

    public init(id: SFFloatingWindowID, title: String, symbol: String) {
        self.windowID = id
        super.init(frame: CGRect(x: 0, y: 0, width: SFFloatingThresholds.bubbleSize, height: SFFloatingThresholds.bubbleSize))
        backgroundColor = .clear
        accessibilityLabel = "\(title)，已收为悬浮球"
        accessibilityHint = "轻点展开，拖动靠边贴成 PiP 收纳标签"
        accessibilityTraits = .button

        glass.frame = bounds
        glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        glass.isUserInteractionEnabled = false
        addSubview(glass)

        iconView.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
        iconView.tintColor = SFDesignTokens.brandAccent
        iconView.contentMode = .scaleAspectFit
        iconView.frame = bounds.insetBy(dx: 10, dy: 10)
        iconView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        iconView.isUserInteractionEnabled = false
        addSubview(iconView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        addGestureRecognizer(pan)
        tap.require(toFail: pan)
        addInteraction(UIContextMenuInteraction(delegate: self))
        if #available(iOS 13.4, *) {
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))
        }
        scheduleIdleFade()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit { idleTimer?.invalidate() }

    public func wakeIcon() {
        idleTimer?.invalidate()
        let anim = !UIAccessibility.isReduceMotionEnabled
        if anim {
            UIView.animate(withDuration: 0.16) { self.iconView.alpha = 1.0 }
        } else {
            iconView.alpha = 1.0
        }
        scheduleIdleFade()
    }

    private func scheduleIdleFade() {
        idleTimer?.invalidate()
        guard !dragging,
              !UIAccessibility.isVoiceOverRunning,
              !UIAccessibility.isReduceTransparencyEnabled,
              traitCollection.accessibilityContrast != .high else {
            iconView.alpha = 1.0
            return
        }
        idleTimer = Timer.scheduledTimer(withTimeInterval: SFFloatingThresholds.idleFadeDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.dragging, !UIAccessibility.isVoiceOverRunning, self.traitCollection.accessibilityContrast != .high else { return }
                let dur: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0 : 0.25
                UIView.animate(withDuration: dur) { self.iconView.alpha = SFFloatingThresholds.idleIconAlpha }
            }
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.accessibilityContrast == .high {
            iconView.alpha = 1.0
        }
    }

    @objc private func handleHover(_ gr: UIHoverGestureRecognizer) {
        if gr.state == .began || gr.state == .changed { wakeIcon() }
    }

    @objc private func handleTap() {
        wakeIcon()
        onTapExpand?(windowID)
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let safe = usableBoundsProvider?() ?? host.safeAreaLayoutGuide.layoutFrame
        switch gr.state {
        case .began:
            dragging = true
            startCenter = center
            wakeIcon()
            idleTimer?.invalidate()
        case .changed:
            let t = gr.translation(in: host)
            let half = SFFloatingThresholds.bubbleSize * 0.5
            center = CGPoint(
                x: max(safe.minX, min(safe.maxX, startCenter.x + t.x)),
                y: max(safe.minY + half, min(safe.maxY - half, startCenter.y + t.y))
            )
        case .ended:
            dragging = false
            onRelease?(windowID, center)
            scheduleIdleFade()
        default:
            dragging = false
            center = startCenter
            scheduleIdleFade()
        }
    }

    public func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        wakeIcon()
        idleTimer?.invalidate()
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            return SFFloatingMenuAction.makeMenu { [weak self] action in
                guard let self else { return }
                self.onMenuAction?(self.windowID, action)
            }
        }
    }

    public func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionAnimating?) {
        scheduleIdleFade()
    }
}

/// 36×56pt visible PiP 收纳标签 (44×56pt touch area), flat on screen edge and mirrored rounded on canvas side.
@MainActor
public final class SFFloatingEdgeTabView: UIView, UIContextMenuInteractionDelegate {
    public let windowID: SFFloatingWindowID
    public let side: SFDockSide
    private let glass: SFGlassMaterialView
    private let iconView = UIImageView()
    private let badgeLabel = UILabel()
    private var lockedAxis: SFTabPanAxis = .undecided
    private var startCenter = CGPoint.zero
    private var grabOffsetY: CGFloat = 0
    private var pullProgress: CGFloat = 0
    private var didTriggerPop = false
    private let popHaptic = UIImpactFeedbackGenerator(style: .light)
    private var idleTimer: Timer?
    public private(set) var isInteracting = false

    public var badgeText: String? {
        didSet {
            if oldValue != badgeText {
                updateBadgeLayout()
            }
        }
    }

    public var usableBoundsProvider: (() -> CGRect)?
    public var tabBandProvider: (() -> CGRect)?
    public var onTapExpand: ((SFFloatingWindowID) -> Void)?
    public var onVerticalDragChanged: ((SFFloatingWindowID, CGFloat) -> Void)?
    public var onVerticalDragCancelled: ((SFFloatingWindowID) -> Void)?
    public var onPanEnded: ((SFFloatingWindowID, SFTabPanAxis, CGFloat, CGFloat, CGFloat, CGFloat) -> Void)?
    public var onAccessibilityNudge: ((SFFloatingWindowID, CGFloat) -> Void)?
    public var onMenuAction: ((SFFloatingWindowID, SFFloatingMenuAction) -> Void)?

    public init(id: SFFloatingWindowID, title: String, symbol: String, side: SFDockSide) {
        self.windowID = id
        self.side = side
        let visualRadius = SFFloatingThresholds.tabProtrusion * 0.5
        self.glass = SFGlassMaterialView(
            interactive: false,
            shape: side == .left ? .rightCorners(visualRadius) : .leftCorners(visualRadius)
        )
        super.init(frame: CGRect(x: 0, y: 0, width: SFFloatingThresholds.minTouchTarget, height: SFFloatingThresholds.tabHeight))
        backgroundColor = .clear
        accessibilityLabel = "\(title)，PiP 收纳标签"
        accessibilityHint = "轻点或向内轻扫展开，上下拖动调整高度，向内拖出成为悬浮球"
        accessibilityTraits = .button

        let visualW = SFFloatingThresholds.tabProtrusion
        glass.frame = CGRect(
            x: side == .left ? 0 : bounds.width - visualW,
            y: 0,
            width: visualW,
            height: bounds.height
        )
        glass.autoresizingMask = [side == .left ? .flexibleRightMargin : .flexibleLeftMargin, .flexibleHeight]
        glass.isUserInteractionEnabled = false
        addSubview(glass)

        iconView.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: SFFloatingThresholds.tabIconSize, weight: .semibold)
        )
        iconView.tintColor = SFDesignTokens.brandAccent
        iconView.contentMode = .scaleAspectFit
        iconView.frame = CGRect(
            x: (visualW - 22) * 0.5,
            y: (bounds.height - 22) * 0.5,
            width: 22,
            height: 22
        )
        iconView.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
        iconView.isUserInteractionEnabled = false
        glass.contentView.addSubview(iconView)

        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        badgeLabel.textColor = SFDesignTokens.brandText
        badgeLabel.textAlignment = .center
        badgeLabel.adjustsFontSizeToFitWidth = true
        badgeLabel.minimumScaleFactor = 0.68
        badgeLabel.backgroundColor = SFDesignTokens.brandAccent.withAlphaComponent(0.14)
        badgeLabel.layer.cornerRadius = 5
        badgeLabel.layer.cornerCurve = .continuous
        badgeLabel.clipsToBounds = true
        badgeLabel.isUserInteractionEnabled = false
        badgeLabel.isHidden = true
        badgeLabel.frame = CGRect(x: 2, y: 35, width: max(16, visualW - 4), height: 15)
        glass.contentView.addSubview(badgeLabel)

        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "展开") { [weak self] _ in
                guard let self else { return false }
                self.onTapExpand?(self.windowID)
                return true
            },
            UIAccessibilityCustomAction(name: "上移") { [weak self] _ in
                guard let self else { return false }
                self.onAccessibilityNudge?(self.windowID, -48)
                return true
            },
            UIAccessibilityCustomAction(name: "下移") { [weak self] _ in
                guard let self else { return false }
                self.onAccessibilityNudge?(self.windowID, 48)
                return true
            }
        ]

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        addGestureRecognizer(pan)
        tap.require(toFail: pan)
        addInteraction(UIContextMenuInteraction(delegate: self))
        if #available(iOS 13.4, *) {
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))
        }
        scheduleIdleFade()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit { idleTimer?.invalidate() }

    public func wakeIcon() {
        idleTimer?.invalidate()
        let anim = !UIAccessibility.isReduceMotionEnabled
        if anim {
            UIView.animate(withDuration: 0.16) {
                self.iconView.alpha = 1.0
                self.badgeLabel.alpha = 1.0
            }
        } else {
            iconView.alpha = 1.0
            badgeLabel.alpha = 1.0
        }
        scheduleIdleFade()
    }

    private func updateBadgeLayout() {
        let visualW = SFFloatingThresholds.tabProtrusion
        let text = badgeText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.isEmpty {
            badgeLabel.text = nil
            badgeLabel.isHidden = true
            accessibilityValue = nil
            iconView.center = CGPoint(x: visualW * 0.5, y: bounds.height * 0.5)
        } else {
            badgeLabel.text = text
            badgeLabel.isHidden = false
            badgeLabel.frame = CGRect(x: 2, y: 35, width: max(16, visualW - 4), height: 15)
            accessibilityValue = text
            iconView.center = CGPoint(x: visualW * 0.5, y: 19)
        }
    }

    private func scheduleIdleFade() {
        idleTimer?.invalidate()
        guard !isInteracting,
              !UIAccessibility.isVoiceOverRunning,
              !UIAccessibility.isReduceTransparencyEnabled,
              traitCollection.accessibilityContrast != .high else {
            iconView.alpha = 1.0
            return
        }
        idleTimer = Timer.scheduledTimer(withTimeInterval: SFFloatingThresholds.idleFadeDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isInteracting, !UIAccessibility.isVoiceOverRunning, self.traitCollection.accessibilityContrast != .high else { return }
                let dur: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0 : 0.25
                UIView.animate(withDuration: dur) { self.iconView.alpha = SFFloatingThresholds.idleIconAlpha }
            }
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.accessibilityContrast == .high {
            iconView.alpha = 1.0
        }
    }

    @objc private func handleHover(_ gr: UIHoverGestureRecognizer) {
        if gr.state == .began || gr.state == .changed { wakeIcon() }
    }

    @objc private func handleTap() {
        wakeIcon()
        onTapExpand?(windowID)
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let safe = usableBoundsProvider?() ?? host.safeAreaLayoutGuide.layoutFrame
        let band = tabBandProvider?() ?? safe
        let range = SFFloatingStateMachine.tabCenterYRange(within: band, itemHeight: bounds.height)
        let t = gr.translation(in: host)
        let v = gr.velocity(in: host)
        let inwardDelta = side == .left ? t.x : -t.x
        let inwardVelocity = side == .left ? v.x : -v.x

        switch gr.state {
        case .began:
            isInteracting = true
            lockedAxis = .undecided
            startCenter = center
            pullProgress = 0
            didTriggerPop = false
            popHaptic.prepare()
            grabOffsetY = gr.location(in: host).y - center.y
            wakeIcon()
            idleTimer?.invalidate()
        case .changed:
            lockedAxis = SFFloatingStateMachine.resolveTabPanAxis(
                current: lockedAxis,
                inwardDelta: inwardDelta,
                verticalDelta: t.y
            )
            if lockedAxis == .verticalReorder {
                let targetY = gr.location(in: host).y - grabOffsetY
                let clampedY = max(range.minY, min(range.maxY, targetY))
                center = CGPoint(x: startCenter.x, y: clampedY)
                onVerticalDragChanged?(windowID, clampedY)
            } else if lockedAxis == .horizontalPullOut {
                let threshold = SFFloatingThresholds.tabPullOutDistance
                let p = min(1, max(0, inwardDelta / threshold))
                pullProgress = p
                applyPullOutMorph(progress: p, inwardDelta: inwardDelta, verticalDelta: t.y, safe: safe)
            }
        case .ended:
            isInteracting = false
            let axis = lockedAxis
            let releasedProgress = pullProgress
            let finalY: CGFloat
            if axis == .verticalReorder {
                finalY = max(range.minY, min(range.maxY, gr.location(in: host).y - grabOffsetY))
            } else if axis == .horizontalPullOut && releasedProgress >= 0.45 {
                finalY = center.y
            } else {
                finalY = startCenter.y
            }
            lockedAxis = .undecided
            let willPullOut = axis == .horizontalPullOut
                && (SFFloatingStateMachine.shouldPullTabToBubble(inwardDelta: inwardDelta)
                    || SFFloatingStateMachine.shouldFlickExpandTab(inwardVelocity: inwardVelocity, verticalVelocity: v.y))
            if axis == .horizontalPullOut && !willPullOut {
                springResetToRest()
            } else {
                pullProgress = 0
                didTriggerPop = false
            }
            onPanEnded?(windowID, axis, inwardDelta, inwardVelocity, v.y, finalY)
            scheduleIdleFade()
        default:
            isInteracting = false
            lockedAxis = .undecided
            springResetToRest()
            onVerticalDragCancelled?(windowID)
            scheduleIdleFade()
        }
    }

    /// Smoothly morphs the `36×56` D-shaped edge tab into a `44×44` circular floating bubble
    /// as `progress` interpolates from `0` to `1`.
    private func applyPullOutMorph(progress p: CGFloat, inwardDelta: CGFloat, verticalDelta: CGFloat, safe: CGRect) {
        let baseW = SFFloatingThresholds.tabProtrusion
        let baseH = SFFloatingThresholds.tabHeight
        let bubble = SFFloatingThresholds.bubbleSize
        let w = baseW + (bubble - baseW) * p
        let h = baseH + (bubble - baseH) * p
        let canvasR = baseW * 0.5 + (bubble * 0.5 - baseW * 0.5) * p
        let edgeR = bubble * 0.5 * p
        let shape: SFDesignTokens.GlassShape = side == .left
            ? .corners(topLeft: edgeR, topRight: canvasR, bottomLeft: edgeR, bottomRight: canvasR)
            : .corners(topLeft: canvasR, topRight: edgeR, bottomLeft: canvasR, bottomRight: edgeR)

        let shiftX = side == .left ? max(0, inwardDelta) : -max(0, inwardDelta)
        let followY: CGFloat
        if p >= 0.45 {
            // Smoothly ramp vertical tracking from 0 at p=0.45 to 1.0 at p=0.70 so release feels continuous.
            let yWeight = min(1, (p - 0.45) / 0.25)
            followY = verticalDelta * yWeight
        } else {
            followY = 0
        }
        let minY = safe.minY + bubble * 0.5
        let maxY = max(minY, safe.maxY - bubble * 0.5)
        let targetY = max(minY, min(maxY, startCenter.y + followY))
        center = CGPoint(x: startCenter.x + shiftX, y: targetY)

        let restCX = side == .left ? baseW * 0.5 : bounds.width - baseW * 0.5
        let glassCX = restCX + (bounds.midX - restCX) * p
        glass.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        glass.center = CGPoint(x: glassCX, y: bounds.midY)
        glass.updateShape(shape)
        let hasBadge = !(badgeLabel.isHidden)
        iconView.center = CGPoint(x: w * 0.5, y: hasBadge ? (19 + (h * 0.5 - 19) * p) : h * 0.5)
        badgeLabel.alpha = max(0, 1.0 - p * 1.6)

        if SFFloatingStateMachine.shouldPullTabToBubble(inwardDelta: inwardDelta) && !didTriggerPop {
            didTriggerPop = true
            popHaptic.impactOccurred()
            if !UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.10, delay: 0, options: [.beginFromCurrentState, .curveEaseOut], animations: {
                    self.glass.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
                }, completion: { _ in
                    UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.62, initialSpringVelocity: 0.6, options: [.beginFromCurrentState]) {
                        self.glass.transform = .identity
                    }
                })
            }
        } else if p < 0.85 {
            didTriggerPop = false
        }
    }

    private func springResetToRest() {
        pullProgress = 0
        didTriggerPop = false
        let baseW = SFFloatingThresholds.tabProtrusion
        let baseH = SFFloatingThresholds.tabHeight
        let restShape: SFDesignTokens.GlassShape = side == .left
            ? .rightCorners(baseW * 0.5)
            : .leftCorners(baseW * 0.5)
        let restCX = side == .left ? baseW * 0.5 : bounds.width - baseW * 0.5
        let apply = {
            self.center = self.startCenter
            self.glass.transform = .identity
            self.glass.bounds = CGRect(x: 0, y: 0, width: baseW, height: baseH)
            self.glass.center = CGPoint(x: restCX, y: self.bounds.midY)
            self.glass.updateShape(restShape)
            let hasBadge = !(self.badgeLabel.isHidden)
            self.iconView.center = CGPoint(x: baseW * 0.5, y: hasBadge ? 19 : baseH * 0.5)
            self.badgeLabel.alpha = hasBadge ? 1.0 : 0.0
        }
        if UIAccessibility.isReduceMotionEnabled {
            apply()
        } else {
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0, options: [.beginFromCurrentState], animations: apply)
        }
    }

    public func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        isInteracting = true
        idleTimer?.invalidate()
        iconView.alpha = 1.0
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            return SFFloatingMenuAction.makeMenu { [weak self] action in
                guard let self else { return }
                self.onMenuAction?(self.windowID, action)
            }
        }
    }

    public func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionAnimating?) {
        isInteracting = false
        scheduleIdleFade()
    }
}

public enum SFFloatingMenuAction {
    case expand
    case close

    static func makeMenu(handler: @escaping (SFFloatingMenuAction) -> Void) -> UIMenu {
        UIMenu(children: [
            UIAction(title: "展开窗口", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { _ in handler(.expand) },
            UIAction(title: "关闭窗口", image: UIImage(systemName: "xmark"), attributes: .destructive) { _ in handler(.close) }
        ])
    }
}

/// Overflow pill shown when a side edge runs out of vertical room for all PiP 收纳标签.
@MainActor
public final class SFFloatingTabGroupView: UIButton {
    public init(count: Int, menu: UIMenu) {
        super.init(frame: CGRect(x: 0, y: 0, width: SFFloatingThresholds.minTouchTarget, height: SFFloatingThresholds.tabHeight))
        SFDesignTokens.applyNoPlatterHover(to: self)
        let glass = SFGlassMaterialView(interactive: false, shape: .capsule)
        glass.frame = bounds.insetBy(dx: 4, dy: 6)
        glass.isUserInteractionEnabled = false
        addSubview(glass)
        setTitle("+\(count)", for: .normal)
        setTitleColor(SFDesignTokens.brandAccent, for: .normal)
        titleLabel?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        accessibilityLabel = "还有 \(count) 个折叠的 PiP 收纳标签"
        showsMenuAsPrimaryAction = true
        self.menu = menu
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}
