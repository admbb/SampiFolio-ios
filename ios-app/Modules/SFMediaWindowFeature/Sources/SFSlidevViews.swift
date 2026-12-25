import UIKit
import WebKit
import PencilKit
import SFUIKitDesign

// MARK: - PencilKit Temporary Annotation Layer

/// Transparent `PKCanvasView` rendering layer kept non-interactive (`isUserInteractionEnabled = false`)
/// so finger/pointer `hitTest` passes 100% natively to the underlying `WKWebView`.
/// Apple Pencil strokes are captured by `SFSlidevPencilCaptureGestureRecognizer` on the shared stage
/// view and appended as native `PKStroke` objects so `PKDrawing` persistence and high-DPI export stay native.
@MainActor
public final class SFSlidevInkOverlayView: UIView {
    public let canvasView = PKCanvasView()
    private let previewLayer = CAShapeLayer()
    private var previewPath = UIBezierPath()
    private var activeStrokeColor: UIColor = UIColor(red: 0.86, green: 0.15, blue: 0.15, alpha: 1.0)
    private var activeStrokeWidth: CGFloat = 3.5
    private var activePoints: [PKStrokePoint] = []
    private var strokeStartDate: Date = Date()

    public var strokeColor: UIColor {
        get { activeStrokeColor }
        set {
            activeStrokeColor = newValue
            previewLayer.strokeColor = newValue.cgColor
        }
    }

    public var strokeWidth: CGFloat {
        get { activeStrokeWidth }
        set {
            activeStrokeWidth = max(1.0, newValue)
            previewLayer.lineWidth = activeStrokeWidth
        }
    }

    public var drawing: PKDrawing {
        get { canvasView.drawing }
        set { canvasView.drawing = newValue }
    }

    public var onDrawingChanged: ((PKDrawing) -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false

        canvasView.translatesAutoresizingMaskIntoConstraints = false
        canvasView.backgroundColor = .clear
        canvasView.isOpaque = false
        canvasView.drawingPolicy = .pencilOnly
        canvasView.isScrollEnabled = false
        canvasView.isUserInteractionEnabled = false
        addSubview(canvasView)
        NSLayoutConstraint.activate([
            canvasView.topAnchor.constraint(equalTo: topAnchor),
            canvasView.bottomAnchor.constraint(equalTo: bottomAnchor),
            canvasView.leadingAnchor.constraint(equalTo: leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        previewLayer.fillColor = UIColor.clear.cgColor
        previewLayer.strokeColor = activeStrokeColor.cgColor
        previewLayer.lineWidth = activeStrokeWidth
        previewLayer.lineCap = .round
        previewLayer.lineJoin = .round
        layer.addSublayer(previewLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer.frame = bounds
    }

    fileprivate func beginPencilStroke(from touch: UITouch, in container: UIView) {
        activePoints.removeAll(keepingCapacity: true)
        previewPath = UIBezierPath()
        strokeStartDate = Date()
        appendPencilPoint(from: touch, in: container, isFirst: true)
    }

    fileprivate func appendPencilPoint(from touch: UITouch, in container: UIView, isFirst: Bool = false) {
        let loc = touch.location(in: self)
        let force = touch.maximumPossibleForce > 0 ? max(0.05, touch.force / touch.maximumPossibleForce) : 0.5
        let sizeVal = max(1.5, activeStrokeWidth * (0.6 + force * 0.9))
        let offset = max(0, Date().timeIntervalSince(strokeStartDate))
        let pt = PKStrokePoint(
            location: loc,
            timeOffset: offset,
            size: CGSize(width: sizeVal, height: sizeVal),
            opacity: 1.0,
            force: force,
            azimuth: touch.azimuthAngle(in: container),
            altitude: touch.altitudeAngle
        )
        activePoints.append(pt)
        if isFirst || activePoints.count == 1 {
            previewPath.move(to: loc)
        } else {
            previewPath.addLine(to: loc)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.path = previewPath.cgPath
        CATransaction.commit()
    }

    fileprivate func endPencilStroke() {
        if activePoints.count == 1, let only = activePoints.first {
            activePoints.append(only)
        }
        if activePoints.count >= 2 {
            let ink = PKInk(.pen, color: activeStrokeColor)
            let path = PKStrokePath(controlPoints: activePoints, creationDate: strokeStartDate)
            let stroke = PKStroke(ink: ink, path: path)
            var updated = canvasView.drawing
            updated.strokes.append(stroke)
            canvasView.drawing = updated
            onDrawingChanged?(updated)
        }
        cancelPencilStroke()
    }

    fileprivate func cancelPencilStroke() {
        activePoints.removeAll(keepingCapacity: true)
        previewPath = UIBezierPath()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.path = nil
        CATransaction.commit()
    }
}

/// Captures ONLY `.pencil` touches on `SFSlidevStageView` so fingers & trackpad pointers always
/// route straight through to the underlying `WKWebView` with zero hitTest occlusion.
@MainActor
private final class SFSlidevPencilCaptureGestureRecognizer: UIGestureRecognizer {
    private weak var inkOverlay: SFSlidevInkOverlayView?
    private weak var hostView: UIView?
    private weak var activeTouch: UITouch?
    var shouldIgnoreTouch: ((UITouch) -> Bool)?

    init(inkOverlay: SFSlidevInkOverlayView, hostView: UIView) {
        self.inkOverlay = inkOverlay
        self.hostView = hostView
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard activeTouch == nil,
              let touch = touches.first(where: { $0.type == .pencil }),
              let inkOverlay,
              let hostView else {
            state = .failed
            return
        }
        if shouldIgnoreTouch?(touch) == true {
            state = .failed
            return
        }
        activeTouch = touch
        let samples = event.coalescedTouches(for: touch) ?? [touch]
        if let first = samples.first {
            inkOverlay.beginPencilStroke(from: first, in: hostView)
            for s in samples.dropFirst() {
                inkOverlay.appendPencilPoint(from: s, in: hostView)
            }
        }
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let activeTouch, touches.contains(activeTouch), let inkOverlay, let hostView else { return }
        let samples = event.coalescedTouches(for: activeTouch) ?? [activeTouch]
        for s in samples {
            inkOverlay.appendPencilPoint(from: s, in: hostView)
        }
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let activeTouch, touches.contains(activeTouch), let inkOverlay, let hostView else { return }
        let samples = event.coalescedTouches(for: activeTouch) ?? [activeTouch]
        for s in samples {
            inkOverlay.appendPencilPoint(from: s, in: hostView)
        }
        inkOverlay.endPencilStroke()
        self.activeTouch = nil
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let activeTouch, touches.contains(activeTouch) {
            inkOverlay?.cancelPencilStroke()
            self.activeTouch = nil
            state = .cancelled
        }
    }

    override func reset() {
        super.reset()
        activeTouch = nil
    }
}

// MARK: - Crop Overlay (Normalized [0, 1] × [0, 1])

@MainActor
public final class SFSlidevCropOverlayView: UIView {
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

    public var onCancel: (() -> Void)?
    public var onConfirmNormalizedRect: ((CGRect) -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true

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

        hintLabel.text = "拖动框选要抓取的区域"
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
        configureBarBtn(fullBtn, title: "全页", primary: false) { [weak self] in
            guard let self else { return }
            self.selectionRect = self.bounds.insetBy(dx: 4, dy: 4)
        }
        configureBarBtn(insertBtn, title: "插入画布", primary: true) { [weak self] in
            guard let self, self.bounds.width > 1, self.bounds.height > 1 else { return }
            let target = self.hasValidSelection ? self.selectionRect : self.bounds
            let normalized = CGRect(
                x: max(0, min(1, target.minX / self.bounds.width)),
                y: max(0, min(1, target.minY / self.bounds.height)),
                width: max(0.01, min(1, target.width / self.bounds.width)),
                height: max(0.01, min(1, target.height / self.bounds.height))
            )
            self.onConfirmNormalizedRect?(normalized)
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

    public var hasValidSelection: Bool {
        selectionRect.width >= 16 && selectionRect.height >= 16
    }

    public func resetSelection() {
        selectionRect = .zero
    }

    private func configureBarBtn(_ btn: UIButton, title: String, primary: Bool, action: @escaping () -> Void) {
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = primary ? SFDesignTokens.brandAccent : SFDesignTokens.surfaceSecondary
        cfg.baseForegroundColor = primary ? .white : .label
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 11, bottom: 5, trailing: 11)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        btn.configuration = cfg
        btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let hintW = min(max(160, bounds.width - 24), 210)
        hintLabel.frame = CGRect(x: bounds.midX - hintW * 0.5, y: 12, width: hintW, height: 28)

        let barSize = actionBar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let bw = min(max(120, bounds.width - 16), max(200, barSize.width))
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

// MARK: - Slidev Stage View (Kept-Alive WebView + Ink + URL Entry + Crop)

@MainActor
public final class SFSlidevStageView: UIView, UITextFieldDelegate {
    private let webContainer = UIView()
    public let inkOverlay = SFSlidevInkOverlayView()
    public let cropOverlay = SFSlidevCropOverlayView()
    private let progressBar = UIProgressView(progressViewStyle: .bar)
    private let addressOverlay = UIView()
    private let urlField = UITextField()
    private let hintLabel = UILabel()
    private let historyStack = UIStackView()
    private weak var mountedWebView: WKWebView?
    private var pencilGR: SFSlidevPencilCaptureGestureRecognizer?
    private weak var historyStore: SFSlidevURLHistoryStore?

    public var isAnnotationEnabled: Bool = false {
        didSet {
            pencilGR?.isEnabled = isAnnotationEnabled && cropOverlay.isHidden
        }
    }

    public var onSubmitURL: ((URL) -> Void)?
    public var onCropConfirmed: ((CGRect) -> Void)?
    public var onCropCancelled: (() -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = SFDesignTokens.surfaceElevated
        clipsToBounds = true

        webContainer.translatesAutoresizingMaskIntoConstraints = false
        webContainer.backgroundColor = .black
        addSubview(webContainer)

        inkOverlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(inkOverlay)

        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.trackTintColor = .clear
        progressBar.progressTintColor = SFDesignTokens.brandAccent
        progressBar.isHidden = true
        addSubview(progressBar)

        buildAddressOverlay()
        addSubview(addressOverlay)

        cropOverlay.translatesAutoresizingMaskIntoConstraints = false
        cropOverlay.isHidden = true
        cropOverlay.onCancel = { [weak self] in
            self?.setCropMode(false)
            self?.onCropCancelled?()
        }
        cropOverlay.onConfirmNormalizedRect = { [weak self] rect in
            self?.setCropMode(false)
            self?.onCropConfirmed?(rect)
        }
        addSubview(cropOverlay)

        NSLayoutConstraint.activate([
            webContainer.topAnchor.constraint(equalTo: topAnchor),
            webContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            webContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            webContainer.trailingAnchor.constraint(equalTo: trailingAnchor),

            inkOverlay.topAnchor.constraint(equalTo: topAnchor),
            inkOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
            inkOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            inkOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),

            progressBar.topAnchor.constraint(equalTo: topAnchor),
            progressBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2),

            addressOverlay.topAnchor.constraint(equalTo: topAnchor),
            addressOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
            addressOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            addressOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),

            cropOverlay.topAnchor.constraint(equalTo: topAnchor),
            cropOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
            cropOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            cropOverlay.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        let pgr = SFSlidevPencilCaptureGestureRecognizer(inkOverlay: inkOverlay, hostView: self)
        pgr.isEnabled = false
        pgr.shouldIgnoreTouch = { [weak self] touch in
            guard let self else { return true }
            if !self.addressOverlay.isHidden || !self.cropOverlay.isHidden { return true }
            _ = touch
            return false
        }
        addGestureRecognizer(pgr)
        pencilGR = pgr
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public func reparentWebView(_ webView: WKWebView?) {
        guard webView !== mountedWebView else { return }
        mountedWebView = webView
        guard let webView else { return }
        if webView.superview !== webContainer {
            webView.removeFromSuperview()
            webView.translatesAutoresizingMaskIntoConstraints = false
            webContainer.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.topAnchor.constraint(equalTo: webContainer.topAnchor),
                webView.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor),
                webView.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor)
            ])
        }
    }

    public func updateProgress(_ progress: Double, isLoading: Bool) {
        progressBar.isHidden = !isLoading || progress >= 1.0
        progressBar.setProgress(Float(max(0, min(1, progress))), animated: true)
    }

    public func setCropMode(_ enabled: Bool) {
        if enabled {
            cropOverlay.resetSelection()
            addressOverlay.isHidden = true
            urlField.resignFirstResponder()
        }
        cropOverlay.isHidden = !enabled
        pencilGR?.isEnabled = isAnnotationEnabled && !enabled
    }

    public var isAddressPickerVisible: Bool { !addressOverlay.isHidden }

    public func showAddressPicker(historyStore: SFSlidevURLHistoryStore, currentURL: URL?, focusInput: Bool) {
        self.historyStore = historyStore
        if let currentURL {
            urlField.text = currentURL.absoluteString
        }
        hintLabel.text = "支持 HTTPS 公网链接或局域网 HTTP 地址（如 192.168.1.10:3030）"
        hintLabel.textColor = .secondaryLabel
        reloadHistory(from: historyStore)
        addressOverlay.isHidden = false
        bringSubviewToFront(addressOverlay)
        if focusInput {
            urlField.becomeFirstResponder()
        }
    }

    public func hideAddressPicker() {
        urlField.resignFirstResponder()
        addressOverlay.isHidden = true
    }

    public func resignAnyInput() {
        urlField.resignFirstResponder()
        endEditing(true)
    }

    private func buildAddressOverlay() {
        addressOverlay.translatesAutoresizingMaskIntoConstraints = false
        addressOverlay.backgroundColor = SFDesignTokens.formBackground

        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        SFDesignTokens.styleContentSurface(card)

        let titleRow = UIStackView()
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        let icon = UIImageView(image: UIImage(
            systemName: "rectangle.on.rectangle.angled",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        ))
        icon.tintColor = SFDesignTokens.brandAccent
        let titleLbl = UILabel()
        titleLbl.text = "打开 Slidev 课件"
        titleLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLbl.textColor = .label
        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeBtn.tintColor = .secondaryLabel
        closeBtn.accessibilityLabel = "收起地址输入"
        closeBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        closeBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        closeBtn.addAction(UIAction { [weak self] _ in
            self?.hideAddressPicker()
        }, for: .touchUpInside)
        titleRow.spacing = 8
        titleRow.addArrangedSubview(icon)
        titleRow.addArrangedSubview(titleLbl)
        titleRow.addArrangedSubview(UIView())
        titleRow.addArrangedSubview(closeBtn)

        SFDesignTokens.styleInput(urlField)
        urlField.placeholder = "http://192.168.x.x:3030 或 https://..."
        urlField.keyboardType = .URL
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.returnKeyType = .go
        urlField.clearButtonMode = .whileEditing
        urlField.delegate = self

        let pasteBtn = UIButton(type: .system)
        pasteBtn.setTitle("粘贴", for: .normal)
        pasteBtn.setImage(UIImage(systemName: "doc.on.clipboard"), for: .normal)
        pasteBtn.tintColor = .label
        pasteBtn.backgroundColor = SFDesignTokens.surfaceSecondary
        pasteBtn.layer.cornerRadius = 11
        pasteBtn.layer.cornerCurve = .continuous
        pasteBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        pasteBtn.addAction(UIAction { [weak self] _ in
            if let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                self?.urlField.text = text
                self?.submitCurrentField()
            }
        }, for: .touchUpInside)

        let openBtn = UIButton(type: .system)
        var openCfg = UIButton.Configuration.filled()
        openCfg.title = "打开"
        openCfg.baseBackgroundColor = SFDesignTokens.primaryFill
        openCfg.baseForegroundColor = .white
        openCfg.background.cornerRadius = 11
        openBtn.configuration = openCfg
        openBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        openBtn.addAction(UIAction { [weak self] _ in
            self?.submitCurrentField()
        }, for: .touchUpInside)

        let btnRow = UIStackView(arrangedSubviews: [pasteBtn, openBtn])
        btnRow.axis = .horizontal
        btnRow.spacing = 8
        btnRow.distribution = .fillEqually

        hintLabel.text = "支持 HTTPS 公网链接或局域网 HTTP 地址（如 192.168.1.10:3030）"
        hintLabel.font = .systemFont(ofSize: 12, weight: .regular)
        hintLabel.textColor = .secondaryLabel
        hintLabel.numberOfLines = 0

        historyStack.axis = .vertical
        historyStack.spacing = 6

        let stack = UIStackView(arrangedSubviews: [titleRow, urlField, btnRow, hintLabel, historyStack])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        scroll.addSubview(card)
        addressOverlay.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: addressOverlay.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: addressOverlay.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: addressOverlay.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: addressOverlay.trailingAnchor),

            card.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            card.bottomAnchor.constraint(lessThanOrEqualTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            card.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            card.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),

            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14)
        ])
    }

    private func reloadHistory(from store: SFSlidevURLHistoryStore) {
        historyStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let urls = store.loadURLs()
        guard !urls.isEmpty else { return }

        let hdr = UILabel()
        hdr.text = "最近打开（最多 5 条）"
        hdr.font = .systemFont(ofSize: 12, weight: .semibold)
        hdr.textColor = .secondaryLabel
        historyStack.addArrangedSubview(hdr)

        for url in urls.prefix(SFSlidevURLHistoryStore.maxItems) {
            let row = UIButton(type: .system)
            var cfg = UIButton.Configuration.plain()
            cfg.title = url.absoluteString
            cfg.image = UIImage(systemName: "clock", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
            cfg.imagePadding = 6
            cfg.baseForegroundColor = .label
            cfg.background.backgroundColor = SFDesignTokens.surfaceSecondary
            cfg.background.cornerRadius = 10
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
            cfg.titleLineBreakMode = .byTruncatingMiddle
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 12.5, weight: .medium)
                return out
            }
            row.configuration = cfg
            row.contentHorizontalAlignment = .leading
            row.addAction(UIAction { [weak self] _ in
                self?.hideAddressPicker()
                self?.onSubmitURL?(url)
            }, for: .touchUpInside)
            historyStack.addArrangedSubview(row)
        }
    }

    private func submitCurrentField() {
        let raw = urlField.text ?? ""
        guard let url = SFSlidevURLResolver.resolve(raw) else {
            hintLabel.text = "地址无效：请输入 HTTPS 链接，或局域网 HTTP 地址（localhost / *.local / 10.* / 172.16-31.* / 192.168.*）。"
            hintLabel.textColor = .systemRed
            return
        }
        hideAddressPicker()
        onSubmitURL?(url)
    }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submitCurrentField()
        return true
    }
}

// MARK: - Slidev Top Bar (Pure UIKit, adaptive compact width)

@MainActor
public final class SFSlidevHeaderBar: UIView {
    private let urlPillBtn = UIButton(type: .system)
    private let toolsScroll = UIScrollView()
    private let toolsStack = UIStackView()
    private let modeSwitchBtn = UIButton(type: .system)
    private let aspectLockBtn = UIButton(type: .system)
    private let minimizeBtn = UIButton(type: .system)
    private let captureFullBtn = UIButton(type: .system)
    private let cropBtn = UIButton(type: .system)
    private let annotateBtn = UIButton(type: .system)
    private let inkColorBtn = UIButton(type: .system)
    private let bakeInkBtn = UIButton(type: .system)
    private let clearInkBtn = UIButton(type: .system)
    private let closeBtn = UIButton(type: .system)
    private let hairline = UIView()

    public var onTapURLPill: (() -> Void)?
    public var onToggleDisplayMode: (() -> Void)?
    public var onToggleAspectLock: (() -> Void)?
    public var onMinimizeToTab: (() -> Void)?
    public var onCaptureFull: (() -> Void)?
    public var onStartCrop: (() -> Void)?
    public var onToggleAnnotation: (() -> Void)?
    public var onSelectInkColor: ((UIColor) -> Void)?
    public var onBakeWithInk: (() -> Void)?
    public var onClearInk: (() -> Void)?
    public var onClose: (() -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        // 1. URL Pill
        var pillCfg = UIButton.Configuration.filled()
        pillCfg.title = "输入 Slidev 课件…"
        pillCfg.image = UIImage(systemName: "globe", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        pillCfg.imagePadding = 5
        pillCfg.baseBackgroundColor = SFDesignTokens.surfaceSecondary
        pillCfg.baseForegroundColor = .label
        pillCfg.cornerStyle = .capsule
        pillCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        pillCfg.titleLineBreakMode = .byTruncatingMiddle
        pillCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            return out
        }
        urlPillBtn.configuration = pillCfg
        urlPillBtn.accessibilityLabel = "Slidev 课件地址"
        urlPillBtn.translatesAutoresizingMaskIntoConstraints = false
        urlPillBtn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        urlPillBtn.setContentHuggingPriority(.defaultLow, for: .horizontal)
        urlPillBtn.addAction(UIAction { [weak self] _ in self?.onTapURLPill?() }, for: .touchUpInside)

        // 2. Scrollable middle control strip (prevents clipping at 0.25 split width)
        toolsScroll.translatesAutoresizingMaskIntoConstraints = false
        toolsScroll.showsHorizontalScrollIndicator = false
        toolsScroll.alwaysBounceHorizontal = false

        toolsStack.axis = .horizontal
        toolsStack.alignment = .center
        toolsStack.spacing = 2
        toolsStack.translatesAutoresizingMaskIntoConstraints = false
        toolsScroll.addSubview(toolsStack)

        configureBtn(modeSwitchBtn, symbol: "rectangle.on.rectangle.angled", label: "切换浮窗") { [weak self] in
            self?.onToggleDisplayMode?()
        }
        configureBtn(aspectLockBtn, symbol: "aspectratio", label: "锁定 16:9 比例") { [weak self] in
            self?.onToggleAspectLock?()
        }
        configureBtn(minimizeBtn, symbol: "minus", label: "收纳至侧边") { [weak self] in
            self?.onMinimizeToTab?()
        }
        configureBtn(captureFullBtn, symbol: "camera", label: "全页抓图") { [weak self] in
            self?.onCaptureFull?()
        }
        configureBtn(cropBtn, symbol: "crop", label: "框选裁剪") { [weak self] in
            self?.onStartCrop?()
        }
        configureBtn(annotateBtn, symbol: "pencil.tip.crop.circle", label: "Pencil 批注开关") { [weak self] in
            self?.onToggleAnnotation?()
        }
        configureInkColorButton()
        configureBtn(bakeInkBtn, symbol: "plus.square.on.square", label: "含批注入画布", tint: SFDesignTokens.brandAccent) { [weak self] in
            self?.onBakeWithInk?()
        }
        configureBtn(clearInkBtn, symbol: "trash", label: "清空本页批注", tint: .systemRed) { [weak self] in
            self?.onClearInk?()
        }
        inkColorBtn.isHidden = true
        bakeInkBtn.isHidden = true
        clearInkBtn.isHidden = true

        [modeSwitchBtn, aspectLockBtn, minimizeBtn, makeSep(), captureFullBtn, cropBtn, annotateBtn, inkColorBtn, bakeInkBtn, clearInkBtn].forEach {
            toolsStack.addArrangedSubview($0)
        }

        // 3. Close button pinned on right
        configureBtn(closeBtn, symbol: "xmark", label: "关闭 Slidev", width: 38) { [weak self] in
            self?.onClose?()
        }
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        hairline.backgroundColor = SFDesignTokens.hairlineBorder
        hairline.isUserInteractionEnabled = false
        hairline.translatesAutoresizingMaskIntoConstraints = false

        addSubview(urlPillBtn)
        addSubview(toolsScroll)
        addSubview(closeBtn)
        addSubview(hairline)

        let pillMax = urlPillBtn.widthAnchor.constraint(lessThanOrEqualToConstant: 210)
        pillMax.priority = .defaultHigh
        let pillMin = urlPillBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 78)
        pillMin.priority = .defaultHigh

        let headerH = heightAnchor.constraint(equalToConstant: 52)
        headerH.priority = .defaultHigh
        NSLayoutConstraint.activate([
            headerH,

            urlPillBtn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            urlPillBtn.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2),
            urlPillBtn.heightAnchor.constraint(equalToConstant: 32),
            pillMax,
            pillMin,

            toolsScroll.leadingAnchor.constraint(equalTo: urlPillBtn.trailingAnchor, constant: 6),
            toolsScroll.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -2),
            toolsScroll.topAnchor.constraint(equalTo: topAnchor),
            toolsScroll.bottomAnchor.constraint(equalTo: bottomAnchor),

            toolsStack.topAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.topAnchor),
            toolsStack.bottomAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.bottomAnchor),
            toolsStack.leadingAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.leadingAnchor),
            toolsStack.trailingAnchor.constraint(equalTo: toolsScroll.contentLayoutGuide.trailingAnchor),
            toolsStack.heightAnchor.constraint(equalTo: toolsScroll.frameLayoutGuide.heightAnchor),

            closeBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            closeBtn.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 2),
            closeBtn.widthAnchor.constraint(equalToConstant: 38),
            closeBtn.heightAnchor.constraint(equalToConstant: 44),

            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public func update(state: SFSlidevSessionState) {
        var cfg = urlPillBtn.configuration ?? .filled()
        if let url = state.currentURL {
            let host = url.host ?? url.absoluteString
            let portText = url.port.map { ":\($0)" } ?? ""
            let badge = state.badgeText ?? "P\(state.currentSlideIndex)"
            cfg.title = "\(host)\(portText) · \(badge)"
        } else {
            cfg.title = "输入 Slidev 课件…"
        }
        urlPillBtn.configuration = cfg

        let isFloat = (state.displayMode == .float)
        let modeSym = isFloat ? "rectangle.split.2x1" : "rectangle.on.rectangle.angled"
        let modeLabel = isFloat ? "切换为分屏" : "切换为浮窗"
        modeSwitchBtn.setImage(
            UIImage(systemName: modeSym, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)),
            for: .normal
        )
        SFDesignTokens.applyIconInteraction(to: modeSwitchBtn, tooltip: modeLabel)

        aspectLockBtn.isHidden = !isFloat
        aspectLockBtn.tintColor = state.aspectRatioLocked ? SFDesignTokens.brandAccent : .secondaryLabel
        aspectLockBtn.accessibilityValue = state.aspectRatioLocked ? "已锁定" : "自由比例"

        annotateBtn.tintColor = state.isAnnotationEnabled ? SFDesignTokens.brandAccent : .label
        annotateBtn.backgroundColor = state.isAnnotationEnabled ? SFDesignTokens.brandAccent.withAlphaComponent(0.14) : .clear
        annotateBtn.layer.cornerRadius = 10
        annotateBtn.accessibilityValue = state.isAnnotationEnabled ? "已开启" : "已关闭"

        let showInkTools = state.isAnnotationEnabled
        inkColorBtn.isHidden = !showInkTools
        bakeInkBtn.isHidden = !showInkTools
        clearInkBtn.isHidden = !showInkTools
    }

    private func configureBtn(
        _ b: UIButton,
        symbol: String,
        label: String,
        tint: UIColor = .label,
        width: CGFloat = 34,
        action: @escaping () -> Void
    ) {
        b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)), for: .normal)
        b.tintColor = tint
        b.widthAnchor.constraint(equalToConstant: width).isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        SFDesignTokens.applyIconInteraction(to: b, tooltip: label)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private func configureInkColorButton() {
        let colors: [(String, UIColor)] = [
            ("批注红", UIColor(red: 0.86, green: 0.15, blue: 0.15, alpha: 1.0)),
            ("教学蓝", UIColor(red: 0.15, green: 0.39, blue: 0.92, alpha: 1.0)),
            ("琥珀橙", UIColor(red: 0.85, green: 0.47, blue: 0.02, alpha: 1.0)),
            ("曜石黑", UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1.0))
        ]
        inkColorBtn.setImage(UIImage(systemName: "circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)), for: .normal)
        inkColorBtn.tintColor = colors[0].1
        inkColorBtn.widthAnchor.constraint(equalToConstant: 34).isActive = true
        inkColorBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        inkColorBtn.showsMenuAsPrimaryAction = true
        SFDesignTokens.applyIconInteraction(to: inkColorBtn, tooltip: "批注笔色")
        inkColorBtn.menu = UIMenu(children: colors.map { name, color in
            UIAction(title: name) { [weak self] _ in
                self?.inkColorBtn.tintColor = color
                self?.onSelectInkColor?(color)
            }
        })
    }

    private func makeSep() -> UIView {
        let v = UIView()
        v.backgroundColor = SFDesignTokens.hairlineBorder
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return v
    }
}

// MARK: - Split-Dock Container & Divider

@MainActor
public final class SFSlidevSplitDockContainerView: UIView {
    public let headerHost = UIView()
    public let contentHost = UIView()
    public let dividerView = UIView()

    private let panelGlass = SFGlassMaterialView(shape: .rounded(0), fallbackColor: SFDesignTokens.surfaceElevated, showsFallbackBorder: false)
    private let dividerHairline = UIView()
    private let dividerGrip = UIView()
    private var dockPosition: SFSlidevDockPosition = .left
    private var gripWidthConstraint: NSLayoutConstraint!
    private var gripHeightConstraint: NSLayoutConstraint!
    private var dragStartPoint: CGPoint = .zero
    private var dragStartRatio: CGFloat = 0.35

    public var onResizeRatioDelta: ((_ deltaRatio: CGFloat, _ ended: Bool) -> Void)?
    public var onHeaderDetachToFloat: (() -> Void)?
    public var onHeaderHideToTab: ((_ side: SFDockSide) -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        panelGlass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panelGlass)

        headerHost.translatesAutoresizingMaskIntoConstraints = false
        headerHost.backgroundColor = .clear
        panelGlass.contentView.addSubview(headerHost)

        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentHost.backgroundColor = .clear
        contentHost.clipsToBounds = true
        panelGlass.contentView.addSubview(contentHost)

        dividerView.backgroundColor = .clear
        dividerView.isUserInteractionEnabled = true
        addSubview(dividerView)

        dividerHairline.backgroundColor = SFDesignTokens.hairlineBorder
        dividerHairline.isUserInteractionEnabled = false
        dividerView.addSubview(dividerHairline)

        dividerGrip.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.38)
        dividerGrip.layer.cornerRadius = 3
        dividerGrip.layer.cornerCurve = .continuous
        dividerGrip.isUserInteractionEnabled = false
        dividerGrip.translatesAutoresizingMaskIntoConstraints = false
        dividerView.addSubview(dividerGrip)

        gripWidthConstraint = dividerGrip.widthAnchor.constraint(equalToConstant: 6)
        gripHeightConstraint = dividerGrip.heightAnchor.constraint(equalToConstant: 40)

        NSLayoutConstraint.activate([
            panelGlass.topAnchor.constraint(equalTo: topAnchor),
            panelGlass.bottomAnchor.constraint(equalTo: bottomAnchor),
            panelGlass.leadingAnchor.constraint(equalTo: leadingAnchor),
            panelGlass.trailingAnchor.constraint(equalTo: trailingAnchor),

            headerHost.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            headerHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerHost.heightAnchor.constraint(equalToConstant: 52),

            contentHost.topAnchor.constraint(equalTo: headerHost.bottomAnchor),
            contentHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentHost.bottomAnchor.constraint(equalTo: bottomAnchor),

            dividerGrip.centerXAnchor.constraint(equalTo: dividerView.centerXAnchor),
            dividerGrip.centerYAnchor.constraint(equalTo: dividerView.centerYAnchor),
            gripWidthConstraint,
            gripHeightConstraint
        ])

        let resizePan = UIPanGestureRecognizer(target: self, action: #selector(handleDividerPan(_:)))
        dividerView.addGestureRecognizer(resizePan)

        let headerPan = UIPanGestureRecognizer(target: self, action: #selector(handleHeaderDrag(_:)))
        headerPan.delegate = self
        headerHost.addGestureRecognizer(headerPan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public func configure(position: SFSlidevDockPosition, hostBounds: CGRect, ratio: CGFloat) {
        dockPosition = position
        let clamped = max(SFSlidevSession.minDockRatio, min(SFSlidevSession.maxDockRatio, ratio))
        if position == .left {
            let w = (hostBounds.width * clamped).rounded()
            frame = CGRect(x: 0, y: 0, width: w, height: hostBounds.height)
            dividerView.frame = CGRect(x: w - 12, y: 0, width: 24, height: hostBounds.height)
            dividerHairline.frame = CGRect(x: 11.5, y: 0, width: 1, height: hostBounds.height)
            gripWidthConstraint.constant = 6
            gripHeightConstraint.constant = 40
        } else {
            let h = (hostBounds.height * clamped).rounded()
            frame = CGRect(x: 0, y: 0, width: hostBounds.width, height: h)
            dividerView.frame = CGRect(x: 0, y: h - 12, width: hostBounds.width, height: 24)
            dividerHairline.frame = CGRect(x: 0, y: 11.5, width: hostBounds.width, height: 1)
            gripWidthConstraint.constant = 40
            gripHeightConstraint.constant = 6
        }
    }

    public func mount(headerBar: SFSlidevHeaderBar, stageView: SFSlidevStageView) {
        if headerBar.superview !== headerHost {
            headerBar.removeFromSuperview()
            headerBar.translatesAutoresizingMaskIntoConstraints = false
            headerHost.addSubview(headerBar)
            NSLayoutConstraint.activate([
                headerBar.topAnchor.constraint(equalTo: headerHost.topAnchor),
                headerBar.bottomAnchor.constraint(equalTo: headerHost.bottomAnchor),
                headerBar.leadingAnchor.constraint(equalTo: headerHost.leadingAnchor),
                headerBar.trailingAnchor.constraint(equalTo: headerHost.trailingAnchor)
            ])
        }
        if stageView.superview !== contentHost {
            stageView.removeFromSuperview()
            stageView.translatesAutoresizingMaskIntoConstraints = false
            contentHost.addSubview(stageView)
            NSLayoutConstraint.activate([
                stageView.topAnchor.constraint(equalTo: contentHost.topAnchor),
                stageView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),
                stageView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
                stageView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor)
            ])
        }
    }

    private func setDividerActive(_ active: Bool) {
        if dockPosition == .left {
            gripWidthConstraint.constant = active ? 8 : 6
        } else {
            gripHeightConstraint.constant = active ? 8 : 6
        }
        dividerGrip.backgroundColor = active
            ? SFDesignTokens.brandAccent
            : UIColor.secondaryLabel.withAlphaComponent(0.38)
    }

    @objc private func handleDividerPan(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        switch gr.state {
        case .began:
            setDividerActive(true)
            dragStartPoint = gr.location(in: host)
            dragStartRatio = dockPosition == .left
                ? (bounds.width / max(1, host.bounds.width))
                : (bounds.height / max(1, host.bounds.height))
        case .changed:
            let cur = gr.location(in: host)
            let rawRatio: CGFloat = dockPosition == .left
                ? (cur.x / max(1, host.bounds.width))
                : (cur.y / max(1, host.bounds.height))
            onResizeRatioDelta?(rawRatio - dragStartRatio, false)
            dragStartRatio = max(SFSlidevSession.minDockRatio, min(SFSlidevSession.maxDockRatio, rawRatio))
        case .ended, .cancelled, .failed:
            setDividerActive(false)
            onResizeRatioDelta?(0, true)
        default:
            break
        }
    }

    @objc private func handleHeaderDrag(_ gr: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        let t = gr.translation(in: host)
        switch gr.state {
        case .changed:
            let pullingOut = (dockPosition == .left && t.x > 48) || (dockPosition == .top && t.y > 48)
            let hidingLeft = (dockPosition == .left && t.x < -SFFloatingThresholds.expandedHideOverhangDistance - 8)
            alpha = (pullingOut || hidingLeft) ? 0.85 : 1.0
        case .ended:
            alpha = 1.0
            if (dockPosition == .left && t.x < -SFFloatingThresholds.expandedHideOverhangDistance) {
                onHeaderHideToTab?(.left)
            } else if (dockPosition == .left && t.x > 36) || (dockPosition == .top && t.y > 36) {
                onHeaderDetachToFloat?()
            }
        default:
            alpha = 1.0
        }
    }
}

extension SFSlidevSplitDockContainerView: UIGestureRecognizerDelegate {
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var current: UIView? = touch.view
        while let v = current, v !== headerHost && v !== self {
            if v is UIControl { return false }
            current = v.superview
        }
        return true
    }
}

// MARK: - Magnetic Snap Preview

@MainActor
public final class SFSlidevSnapPreviewView: UIView {
    private let borderLayer = CAShapeLayer()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        backgroundColor = SFDesignTokens.brandAccent.withAlphaComponent(0.12)
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous

        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.strokeColor = SFDesignTokens.brandAccent.cgColor
        borderLayer.lineWidth = 2.0
        borderLayer.lineDashPattern = [6, 5]
        layer.addSublayer(borderLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        borderLayer.frame = bounds
        borderLayer.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: 18).cgPath
    }

    public func show(position: SFSlidevDockPosition, in hostBounds: CGRect, ratio: CGFloat) {
        let clamped = max(SFSlidevSession.minDockRatio, min(SFSlidevSession.maxDockRatio, ratio))
        if position == .left {
            frame = CGRect(x: 8, y: 8, width: max(120, hostBounds.width * clamped - 12), height: max(120, hostBounds.height - 16))
        } else {
            frame = CGRect(x: 8, y: 8, width: max(120, hostBounds.width - 16), height: max(120, hostBounds.height * clamped - 12))
        }
        isHidden = false
    }

    public func hide() {
        isHidden = true
    }
}
