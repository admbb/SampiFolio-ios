import UIKit

/// Reusable pure-UIKit L2 three-state floating tool window shell.
/// Hosts any `UIView` or child `UIViewController.view` without depending on App/AI/OCR modules.
@MainActor
public final class SFFloatingToolWindow: UIView {
    public let windowID: SFFloatingWindowID
    public let contentContainer = UIView()
    private let glass = SFGlassMaterialView(shape: .rounded(24), fallbackColor: .systemGroupedBackground)
    private let titleBar = UIView()
    private let grabber = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let minBtn = UIButton(type: .system)
    private let maxBtn = UIButton(type: .system)
    private let closeBtn = UIButton(type: .system)
    private let resizeHandle = UIView()
    private let resizeBadge = UIView()

    public private(set) var record: SFFloatingWindowRecord
    public var minSize = CGSize(width: SFFloatingThresholds.minWindowWidth, height: SFFloatingThresholds.minWindowHeight)
    public var usableBoundsProvider: (() -> CGRect)?
    public var tabBandProvider: (() -> CGRect)?

    public var onActivate: ((SFFloatingWindowID) -> Void)?
    public var onRecordChanged: ((SFFloatingWindowID, SFFloatingWindowRecord, Bool) -> Void)?
    public var onRequestClose: ((SFFloatingWindowID) -> Void)?
    public var onTransition: ((SFFloatingWindowID, SFFloatingStateMachine.Outcome) -> Void)?

    private var dragStartFrame = CGRect.zero
    private var resizeStartFrame = CGRect.zero
    private var isInteracting = false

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
        super.init(frame: record.lastExpandedFrame)
        backgroundColor = .clear
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        if !SFDesignTokens.usesNativeGlass {
            SFDesignTokens.applyFloatingShadow(to: self, opacity: 0.14, radius: 22, offsetY: 8)
        }
        accessibilityLabel = title

        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)

        grabber.backgroundColor = UIColor.tertiaryLabel.withAlphaComponent(0.65)
        grabber.layer.cornerRadius = 2.5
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
        titleLabel.font = .preferredFont(forTextStyle: .subheadline)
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

        let controls = UIStackView(arrangedSubviews: [minBtn, maxBtn, closeBtn])
        controls.alignment = .center
        controls.spacing = 0
        controls.translatesAutoresizingMaskIntoConstraints = false
        controls.setContentCompressionResistancePriority(.required, for: .horizontal)
        controls.setContentHuggingPriority(.required, for: .horizontal)

        titleBar.backgroundColor = .clear
        titleBar.translatesAutoresizingMaskIntoConstraints = false
        titleBar.addSubview(grabber)
        titleBar.addSubview(iconView)
        titleBar.addSubview(titleLabel)
        titleBar.addSubview(controls)

        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        // Finger/pointer only so Apple Pencil interacts cleanly with content.
        drag.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        drag.delegate = self
        titleBar.addGestureRecognizer(drag)

        let sep = SFGlassComponents.separator(leading: 0, trailing: 0, displayScale: traitCollection.displayScale)
        sep.translatesAutoresizingMaskIntoConstraints = false

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.backgroundColor = .clear
        contentContainer.clipsToBounds = true
        contentContainer.layer.cornerRadius = 22
        contentContainer.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]

        glass.contentView.addSubview(titleBar)
        glass.contentView.addSubview(sep)
        glass.contentView.addSubview(contentContainer)

        // 44x44pt bottom-right resize hit area with subtle diagonal corner badge.
        resizeHandle.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.backgroundColor = .clear
        resizeHandle.accessibilityLabel = "拖动调整窗口大小"
        resizeHandle.isAccessibilityElement = true
        let resizePan = UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:)))
        resizePan.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        resizeHandle.addGestureRecognizer(resizePan)

        resizeBadge.isUserInteractionEnabled = false
        resizeBadge.translatesAutoresizingMaskIntoConstraints = false
        let maskLayer = CAShapeLayer()
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 16, y: 2))
        path.addLine(to: CGPoint(x: 16, y: 16))
        path.addLine(to: CGPoint(x: 2, y: 16))
        maskLayer.path = path.cgPath
        maskLayer.strokeColor = UIColor.black.cgColor
        maskLayer.fillColor = UIColor.clear.cgColor
        maskLayer.lineWidth = 3
        maskLayer.lineCap = .round
        resizeBadge.layer.mask = maskLayer
        resizeBadge.backgroundColor = UIColor.tertiaryLabel.withAlphaComponent(0.75)

        resizeHandle.addSubview(resizeBadge)
        glass.contentView.addSubview(resizeHandle)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),

            titleBar.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            titleBar.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            titleBar.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            titleBar.heightAnchor.constraint(equalToConstant: 52),

            grabber.topAnchor.constraint(equalTo: titleBar.topAnchor, constant: 6),
            grabber.centerXAnchor.constraint(equalTo: titleBar.centerXAnchor),
            grabber.widthAnchor.constraint(equalToConstant: 36),
            grabber.heightAnchor.constraint(equalToConstant: 5),

            iconView.leadingAnchor.constraint(equalTo: titleBar.leadingAnchor, constant: 14),
            iconView.centerYAnchor.constraint(equalTo: titleBar.centerYAnchor, constant: 5),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: titleBar.centerYAnchor, constant: 5),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: controls.leadingAnchor, constant: -6),

            controls.trailingAnchor.constraint(equalTo: titleBar.trailingAnchor, constant: -4),
            controls.centerYAnchor.constraint(equalTo: titleBar.centerYAnchor, constant: 5),

            sep.topAnchor.constraint(equalTo: titleBar.bottomAnchor),
            sep.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),

            contentContainer.topAnchor.constraint(equalTo: sep.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),

            resizeHandle.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            resizeHandle.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            resizeHandle.widthAnchor.constraint(equalToConstant: 44),
            resizeHandle.heightAnchor.constraint(equalToConstant: 44),

            resizeBadge.trailingAnchor.constraint(equalTo: resizeHandle.trailingAnchor, constant: -6),
            resizeBadge.bottomAnchor.constraint(equalTo: resizeHandle.bottomAnchor, constant: -6),
            resizeBadge.widthAnchor.constraint(equalToConstant: 18),
            resizeBadge.heightAnchor.constraint(equalToConstant: 18)
        ])

        syncChromeForState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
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
            frame = SFFloatingStateMachine.clampExpanded(frame, within: safe, minSize: minSize)
        }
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
        resizeHandle.isHidden = maxed
        grabber.alpha = maxed ? 0.25 : 0.65
    }

    private func applyEvent(_ event: SFFloatingStateMachine.Event) {
        let outcome = SFFloatingStateMachine.apply(event, to: record)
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

    @objc private func handleDrag(_ gr: UIPanGestureRecognizer) {
        guard !record.isMaximized, let host = superview else { return }
        let safe = usableBounds()
        let band = tabBandProvider?() ?? safe
        switch gr.state {
        case .began:
            isInteracting = true
            dragStartFrame = frame
            onActivate?(windowID)
        case .changed:
            let t = gr.translation(in: host)
            let raw = dragStartFrame.offsetBy(dx: t.x, dy: t.y)
            // Allow slight overhang during drag so edge snap distance (<28pt) feels natural.
            frame = CGRect(
                x: max(safe.minX - 24, min(safe.maxX - raw.width + 24, raw.origin.x)),
                y: max(safe.minY, min(safe.maxY - 52, raw.origin.y)),
                width: raw.width,
                height: raw.height
            )
        case .ended:
            isInteracting = false
            let outcome = SFFloatingStateMachine.apply(.commitExpandedFrame(frame, within: safe, tabBand: band), to: record)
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
            updateRecord(record, animated: true)
        }
    }

    @objc private func handleResize(_ gr: UIPanGestureRecognizer) {
        guard !record.isMaximized, let host = superview else { return }
        let safe = usableBounds()
        switch gr.state {
        case .began:
            isInteracting = true
            resizeStartFrame = frame
            onActivate?(windowID)
        case .changed:
            let t = gr.translation(in: host)
            let w = min(safe.maxX - resizeStartFrame.minX, max(minSize.width, resizeStartFrame.width + t.x))
            let h = min(safe.maxY - resizeStartFrame.minY, max(minSize.height, resizeStartFrame.height + t.y))
            frame = CGRect(origin: resizeStartFrame.origin, size: CGSize(width: w, height: h))
        case .ended:
            isInteracting = false
            var next = record
            next.isMaximized = false
            next.preMaximizeFrame = nil
            next.lastExpandedFrame = SFFloatingStateMachine.clampExpanded(frame, within: safe, minSize: minSize)
            record = next
            frame = next.lastExpandedFrame
            syncChromeForState()
            onRecordChanged?(windowID, next, true)
        default:
            isInteracting = false
            updateRecord(record, animated: true)
        }
    }

    private func configureHeaderBtn(_ b: UIButton, symbol: String, label: String, action: @escaping () -> Void) {
        b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        b.tintColor = .secondaryLabel
        b.accessibilityLabel = label
        b.widthAnchor.constraint(equalToConstant: 44).isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
}

extension SFFloatingToolWindow: UIGestureRecognizerDelegate {
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let hit = touch.view, hit is UIControl { return false }
        return true
    }
}

/// 44×44pt L3 free floating bubble with single monochrome SF Symbol, zero text,
/// 3-second idle icon soften (glass shell stays alpha = 1.0), and minimal context menu.
@MainActor
public final class SFFloatingBubbleView: UIView, UIContextMenuInteractionDelegate {
    public let windowID: SFFloatingWindowID
    private let glass = SFGlassMaterialView(interactive: true, shape: .capsule)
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
    private var lockedAxis: SFTabPanAxis = .undecided
    private var startCenter = CGPoint.zero
    private var grabOffsetY: CGFloat = 0
    private var idleTimer: Timer?
    public private(set) var isInteracting = false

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
            interactive: true,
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
            UIView.animate(withDuration: 0.16) { self.iconView.alpha = 1.0 }
        } else {
            iconView.alpha = 1.0
        }
        scheduleIdleFade()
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
                let shift = side == .left ? max(0, inwardDelta) : -max(0, inwardDelta)
                center = CGPoint(x: startCenter.x + shift, y: startCenter.y)
            }
        case .ended:
            isInteracting = false
            let axis = lockedAxis
            let finalY = axis == .verticalReorder
                ? max(range.minY, min(range.maxY, gr.location(in: host).y - grabOffsetY))
                : startCenter.y
            lockedAxis = .undecided
            onPanEnded?(windowID, axis, inwardDelta, inwardVelocity, v.y, finalY)
            scheduleIdleFade()
        default:
            isInteracting = false
            lockedAxis = .undecided
            center = startCenter
            onVerticalDragCancelled?(windowID)
            scheduleIdleFade()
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
        let glass = SFGlassMaterialView(interactive: true, shape: .capsule)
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
