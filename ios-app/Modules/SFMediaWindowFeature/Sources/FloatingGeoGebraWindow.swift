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
    private let expandBtn = SFDesignTokens.button()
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

        let closeBtn = SFDesignTokens.button(type: .close)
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

/// Reported plot-area rectangle from `geogebra_host.html` in CSS pixels relative to the WebView viewport.
public struct GeoGebraPlotRectReport: Equatable {
    public let valid: Bool
    public let viewportWidth: CGFloat
    public let viewportHeight: CGFloat
    public let x: CGFloat
    public let y: CGFloat
    public let width: CGFloat
    public let height: CGFloat
    public let mode: String
    public let generation: Int

    public init(
        valid: Bool,
        viewportWidth: CGFloat,
        viewportHeight: CGFloat,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        mode: String,
        generation: Int
    ) {
        self.valid = valid
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.mode = mode
        self.generation = generation
    }

    public static func decode(from jsonString: String) -> GeoGebraPlotRectReport? {
        guard let data = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let valid = obj["valid"] as? Bool,
              let vw = (obj["viewportWidth"] as? NSNumber)?.doubleValue,
              let vh = (obj["viewportHeight"] as? NSNumber)?.doubleValue,
              let x = (obj["x"] as? NSNumber)?.doubleValue,
              let y = (obj["y"] as? NSNumber)?.doubleValue,
              let w = (obj["width"] as? NSNumber)?.doubleValue,
              let h = (obj["height"] as? NSNumber)?.doubleValue,
              let mode = obj["mode"] as? String,
              let genNum = obj["generation"] as? NSNumber else {
            return nil
        }
        let genDouble = genNum.doubleValue
        guard vw.isFinite, vh.isFinite, x.isFinite, y.isFinite, w.isFinite, h.isFinite, genDouble.isFinite,
              genDouble >= 0, let generation = Int(exactly: genDouble) else {
            return nil
        }
        if valid {
            guard vw > 0, vh > 0, w >= 24, h >= 24 else { return nil }
        }
        return GeoGebraPlotRectReport(
            valid: valid,
            viewportWidth: CGFloat(vw),
            viewportHeight: CGFloat(vh),
            x: CGFloat(x),
            y: CGFloat(y),
            width: CGFloat(w),
            height: CGFloat(h),
            mode: mode,
            generation: generation
        )
    }
}

public enum GeoGebraCropResult {
    case success(image: UIImage, pngData: Data)
    case mappingMismatch
    case cropFailed
    case encodeFailed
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
    public static let showGuideDefaultsKey = "sf.geogebra.showAspectGuide"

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

    /// Defaults to `true` when unset; preserves an explicit `false` preference.
    public static func loadShowAspectGuide(from defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: showGuideDefaultsKey) == nil {
            return true
        }
        return defaults.bool(forKey: showGuideDefaultsKey)
    }

    public static func saveShowAspectGuide(_ show: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(show, forKey: showGuideDefaultsKey)
    }

    public static func fittedCropRect(in bounds: CGRect, ratio: CGFloat, inset: CGFloat = 12) -> CGRect {
        guard bounds.width > 1, bounds.height > 1, ratio > 0, ratio.isFinite else { return bounds }
        let effectiveInset = max(0, min(inset, floor((min(bounds.width, bounds.height) - 8) * 0.5)))
        let availW = max(0, bounds.width - effectiveInset * 2)
        let availH = max(0, bounds.height - effectiveInset * 2)
        guard availW > 1, availH > 1 else { return bounds }
        let w = min(availW, availH * ratio)
        let h = w / ratio
        return CGRect(
            x: bounds.midX - w * 0.5,
            y: bounds.midY - h * 0.5,
            width: w,
            height: h
        )
    }

    /// Pure visibility-independent normalized crop rect within a plot-area size.
    public static func normalizedCropRect(in size: CGSize, preset: GeoGebraAspectPreset, inset: CGFloat = 12) -> CGRect? {
        guard let ratio = preset.aspectRatio, size.width > 1, size.height > 1 else { return nil }
        let localBounds = CGRect(origin: .zero, size: size)
        let fitted = fittedCropRect(in: localBounds, ratio: ratio, inset: inset).intersection(localBounds)
        guard fitted.width > 1, fitted.height > 1 else { return nil }
        return CGRect(
            x: fitted.minX / size.width,
            y: fitted.minY / size.height,
            width: fitted.width / size.width,
            height: fitted.height / size.height
        )
    }

    /// Maps CSS plot-area coordinates (same viewport origin as `webView.bounds`) into `webViewFrame` host coordinates.
    public static func convertPlotRectToOverlay(_ report: GeoGebraPlotRectReport, webViewFrame: CGRect) -> CGRect? {
        guard report.valid,
              report.viewportWidth > 0,
              report.viewportHeight > 0,
              report.width >= 24,
              report.height >= 24,
              webViewFrame.width > 0,
              webViewFrame.height > 0 else {
            return nil
        }
        let sx = webViewFrame.width / report.viewportWidth
        let sy = webViewFrame.height / report.viewportHeight
        guard sx.isFinite, sy.isFinite, sx > 0, sy > 0 else { return nil }
        let raw = CGRect(
            x: webViewFrame.minX + report.x * sx,
            y: webViewFrame.minY + report.y * sy,
            width: report.width * sx,
            height: report.height * sy
        )
        let clamped = raw.intersection(webViewFrame)
        guard clamped.width >= 16, clamped.height >= 16 else { return nil }
        return clamped
    }

    /// Computes the largest centered integer-pixel rectangle inside `normalizedRect` matching `targetRatio` within <= 1px.
    public static func exactAspectPixelRect(
        imageWidth: Int,
        imageHeight: Int,
        normalizedRect: CGRect,
        targetRatio: CGFloat
    ) -> CGRect? {
        guard imageWidth >= 4, imageHeight >= 4, targetRatio > 0, targetRatio.isFinite else { return nil }
        let imgBounds = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
        let raw = CGRect(
            x: normalizedRect.minX * CGFloat(imageWidth),
            y: normalizedRect.minY * CGFloat(imageHeight),
            width: normalizedRect.width * CGFloat(imageWidth),
            height: normalizedRect.height * CGFloat(imageHeight)
        ).intersection(imgBounds)
        guard raw.width >= 4, raw.height >= 4 else { return nil }

        let maxW = floor(raw.width)
        let maxH = floor(raw.height)
        guard maxW >= 4, maxH >= 4 else { return nil }

        var outW = floor(min(maxW, maxH * targetRatio))
        var outH = floor(outW / targetRatio)
        if outH < 4 || outW < 4 {
            outH = floor(min(maxH, maxW / targetRatio))
            outW = floor(outH * targetRatio)
        }
        // Try rounding up height/width by 1 px if it still fits and improves ratio accuracy.
        let baseErr = abs(outW - outH * targetRatio)
        for (cw, ch) in [(outW, min(maxH, outH + 1)), (min(maxW, outW + 1), outH)] {
            if cw >= 4, ch >= 4, abs(cw - ch * targetRatio) < baseErr {
                outW = cw
                outH = ch
            }
        }
        guard outW >= 4, outH >= 4 else { return nil }
        let x = max(0, min(CGFloat(imageWidth) - outW, (raw.midX - outW * 0.5).rounded()))
        let y = max(0, min(CGFloat(imageHeight) - outH, (raw.midY - outH * 0.5).rounded()))
        return CGRect(x: x, y: y, width: outW, height: outH)
    }

    /// Crops an exported PNG strictly using frozen request snapshot geometry (never reading live view state).
    public static func cropExportedImage(
        _ img: UIImage,
        rawData: Data,
        preset: GeoGebraAspectPreset,
        plotSize: CGSize?,
        viewportSize: CGSize?,
        plotOriginInViewport: CGPoint?,
        frozenNormalizedRect: CGRect?
    ) -> GeoGebraCropResult {
        guard let ratio = preset.aspectRatio else {
            return .success(image: img, pngData: rawData)
        }
        guard let cg = img.cgImage,
              let plotSize,
              plotSize.width > 1,
              plotSize.height > 1 else {
            return .mappingMismatch
        }
        let localNorm = frozenNormalizedRect ?? normalizedCropRect(in: plotSize, preset: preset, inset: 12)
        guard let norm = localNorm else {
            return .cropFailed
        }

        let imgAspect = CGFloat(cg.width) / CGFloat(cg.height)
        let plotAspect = plotSize.width / plotSize.height
        let effectiveNorm: CGRect
        if abs(imgAspect - plotAspect) / max(imgAspect, plotAspect) <= 0.08 {
            // Export matches the plot area directly — do NOT subtract algebra bar again.
            effectiveNorm = norm
        } else if let viewportSize,
                  let origin = plotOriginInViewport,
                  viewportSize.width > 1,
                  viewportSize.height > 1 {
            let vpAspect = viewportSize.width / viewportSize.height
            if abs(imgAspect - vpAspect) / max(imgAspect, vpAspect) <= 0.08 {
                // Export covers the full viewport — remap plot-local normalized rect into viewport normalized coords.
                effectiveNorm = CGRect(
                    x: (origin.x + norm.minX * plotSize.width) / viewportSize.width,
                    y: (origin.y + norm.minY * plotSize.height) / viewportSize.height,
                    width: (norm.width * plotSize.width) / viewportSize.width,
                    height: (norm.height * plotSize.height) / viewportSize.height
                )
            } else {
                return .mappingMismatch
            }
        } else {
            return .mappingMismatch
        }

        guard let pxRect = exactAspectPixelRect(
            imageWidth: cg.width,
            imageHeight: cg.height,
            normalizedRect: effectiveNorm,
            targetRatio: ratio
        ), let cropped = cg.cropping(to: pxRect) else {
            return .cropFailed
        }
        let outImg = UIImage(cgImage: cropped, scale: img.scale, orientation: .up)
        guard let outData = outImg.pngData() else {
            return .encodeFailed
        }
        return .success(image: outImg, pngData: outData)
    }
}

/// Pure-line, zero-scrim, event-passthrough viewfinder overlay matching the GeoGebra plot area (V18 §30.2).
public final class GeoGebraCropGuideView: UIView {
    private let dashedLayer = CAShapeLayer()
    private let cornerLayer = CAShapeLayer()

    public var preset: GeoGebraAspectPreset = .window {
        didSet {
            syncVisibility()
            setNeedsLayout()
        }
    }

    public var showsGuide: Bool = true {
        didSet {
            syncVisibility()
            setNeedsLayout()
        }
    }

    public var hasValidPlotRect: Bool = false {
        didSet {
            syncVisibility()
            setNeedsLayout()
        }
    }

    public private(set) var currentCropRect: CGRect = .zero

    public var normalizedCropRect: CGRect? {
        GeoGebraAspectPreset.normalizedCropRect(in: bounds.size, preset: preset, inset: 12)
    }

    public var layerCountForTesting: Int { layer.sublayers?.count ?? 0 }
    public var dashedLayerForTesting: CAShapeLayer { dashedLayer }
    public var cornerLayerForTesting: CAShapeLayer { cornerLayer }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        isHidden = true

        dashedLayer.fillColor = UIColor.clear.cgColor
        dashedLayer.lineWidth = 0.75
        dashedLayer.lineDashPattern = [4, 4]
        layer.addSublayer(dashedLayer)

        cornerLayer.fillColor = UIColor.clear.cgColor
        cornerLayer.lineWidth = 1.4
        cornerLayer.lineCap = .round
        cornerLayer.lineJoin = .round
        layer.addSublayer(cornerLayer)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        nil
    }

    public func syncVisibility() {
        isHidden = !(preset != .window && showsGuide && hasValidPlotRect)
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    private func updateColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let base = isDark
            ? UIColor.white
            : UIColor(red: 0x1D / 255.0, green: 0x27 / 255.0, blue: 0x3B / 255.0, alpha: 1.0)
        dashedLayer.strokeColor = base.withAlphaComponent(isDark ? 0.24 : 0.22).cgColor
        cornerLayer.strokeColor = base.withAlphaComponent(isDark ? 0.50 : 0.45).cgColor
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        updateColors()
        guard let ratio = preset.aspectRatio, bounds.width > 8, bounds.height > 8 else {
            currentCropRect = bounds
            dashedLayer.path = nil
            cornerLayer.path = nil
            return
        }
        let crop = GeoGebraAspectPreset.fittedCropRect(in: bounds, ratio: ratio, inset: 12)
        currentCropRect = crop

        dashedLayer.frame = bounds
        dashedLayer.path = UIBezierPath(rect: crop).cgPath

        let arm = min(10, min(crop.width, crop.height) * 0.35)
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
    }
}

/// Offline GeoGebra host view supporting Graphing / Geometry / 3D / Classic, built-in templates,
/// LaTeX command injection, .ggb import/export, and PNG snapshot insertion back onto the SampiFolio canvas.
/// Designed to mount a single 52pt glass header into `SFFloatingToolWindow.installCustomHeader(...)` (V9 §8).
public final class GeoGebraWindowView: UIView, WKScriptMessageHandler, WKNavigationDelegate, UIDocumentPickerDelegate {
    private let webView: WKWebView
    public var projectionWebView: WKWebView? { isGeoReady ? webView : nil }

    // Single-row custom header view mounted into SFFloatingToolWindow.titleBar
    private let customHeaderView = HeaderLayoutView()
    public var headerView: UIView { customHeaderView }
    private let headerTitle = UILabel()
    public var guideTargets: [UIView] { [modeMenuBtn, insertBtn] }
    private let modeMenuBtn = SFDesignTokens.compactButton()
    private let tplBtn = SFDesignTokens.compactButton()
    private let saveTplBtn = SFDesignTokens.compactButton()
    private let ggbBtn = SFDesignTokens.compactButton()
    private let resetBtn = SFDesignTokens.compactButton()
    private let overflowBtn = SFDesignTokens.compactButton()
    private let actionDivider = UIView()
    private let aspectBtn = SFDesignTokens.button()
    private let insertBtn = SFDesignTokens.floatingButton()
    private let insertNewBtn = SFDesignTokens.floatingButton()
    private let cropGuideView = GeoGebraCropGuideView()

    // Transient non-blocking banner (only visible while loading slowly or on error — zero footer height!)
    private let bannerView = UIView()
    private let bannerLabel = UILabel()
    private let retryBtn = SFDesignTokens.compactButton()

    public var onSnapshotExported: ((UIImage, Data) -> Void)?
    public var onCardExported: ((_ editingCardID: String?, _ image: UIImage, _ pngData: Data, _ ggbBase64: String, _ mode: String, _ aspectPreset: String) -> Void)?
    public var onCommitCardExport: ((_ editingCardID: String?, _ image: UIImage, _ pngData: Data, _ ggbBase64: String, _ mode: String, _ aspectPreset: String, _ completion: @escaping (Bool, String) -> Void) -> Void)?
    public private(set) var contentRevision: UInt64 = 0
    public var onRequestPresenter: (() -> UIViewController?)?
    public var onRequestImportGgb: (() -> Void)?
    public var shellWidthProvider: (() -> CGFloat)?

    private weak var hostShell: SFFloatingToolWindow?
    private struct PendingCardExport {
        let requestID: String
        let ggbTag: String
        let pngTag: String
        let editingCardID: String?
        let mode: String
        let aspectPreset: GeoGebraAspectPreset
        let plotReport: GeoGebraPlotRectReport?
        let frozenNormalizedCropRect: CGRect?
        var image: UIImage?
        var pngData: Data?
        var ggbBase64: String?
        var timeoutWork: DispatchWorkItem?
    }

    private let modes = ["graphing", "geometry", "3d", "classic", "cas", "scientific", "suite"]
    private let names = ["函数", "几何", "3D", "经典", "CAS", "科学计算", "套件"]
    private static let compactModeWidth: CGFloat = 32
    private var currentMode = "graphing"
    private var currentAspectPreset: GeoGebraAspectPreset = GeoGebraAspectPreset.loadPreferred()
    private var showAspectGuide: Bool = GeoGebraAspectPreset.loadShowAspectGuide()
    private var activePlotReport: GeoGebraPlotRectReport?
    private var latestPlotGeneration: Int = -1
    private var editingCardID: String?
    private var pendingMode: String?
    private var pendingCardExport: PendingCardExport?
    private var lastIconOnlyInsert = false
    private var lastShowsAspectLeadingIcon = true
    private var pendingTemplateNames: [String: String] = [:]
    private var pendingExportRequests: Set<String> = []
    private var pendingExportTempURL: URL?
    private var writingExport = false
    private struct PendingCardLoad {
        let cardID: String
        let mode: String
        let file: String
    }
    private var pendingCardLoad: PendingCardLoad?
    private var pendingFile: String?
    private static let maxPayload = 16 * 1024 * 1024
    private var recoveryFile: String?
    private var snapshotTag: String?
    private var lastRecovery = -Double.infinity
    private var templateRequest = UUID()
    private var pendingCommands: [String] = []
    private var lastHeaderConfigKey: String?
    private var lastWebSize: CGSize = .zero
    private var resizeDebounceWorkItem: DispatchWorkItem?
    private var slowLoadWorkItem: DispatchWorkItem?
    private var transientHideWorkItem: DispatchWorkItem?

    public var aspectButtonForTesting: UIButton { aspectBtn }
    public var insertButtonForTesting: UIButton { insertBtn }
    public var pendingExportTargetForTesting: String? { pendingCardExport?.editingCardID }
    public var hasPendingCardExportForTesting: Bool { pendingCardExport != nil }
    public var cropGuideViewForTesting: GeoGebraCropGuideView { cropGuideView }
    public var headerViewForTesting: UIView { customHeaderView }
    public var showAspectGuideForTesting: Bool { showAspectGuide }
    public var currentAspectPresetForTesting: GeoGebraAspectPreset { currentAspectPreset }
    public func layoutHeaderForTesting(shellWidth: CGFloat) { layoutHeader(shellWidth: shellWidth) }
    public var pendingCardForTesting: (id: String, mode: String, model: String)? {
        pendingCardLoad.map { ($0.cardID, $0.mode, $0.file) }
    }
    public func setGeoReadyForTesting(_ ready: Bool) { isGeoReady = ready }

    private var isGeoReady = false {
        didSet {
            [modeMenuBtn, tplBtn, saveTplBtn, ggbBtn, resetBtn, overflowBtn, insertBtn, insertNewBtn].forEach {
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
              const value = String(payload || "");
              if (value.length > 16777216) {
                  window.webkit.messageHandlers.sfGeoBridge.postMessage({ type: "oversized", payload: String(type || "") });
                  return;
              }
              window.webkit.messageHandlers.sfGeoBridge.postMessage({ type: String(type || ""), payload: value });
            }
          }
        };
        let sfCheckpointTimer;
        window.addEventListener("pointerup", function() {
            clearTimeout(sfCheckpointTimer);
            sfCheckpointTimer = setTimeout(function() { window.SampiFolioGeoBridge.onEvent("checkpoint", ""); }, 2500);
        }, true);
        """
        let script = WKUserScript(source: bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        config.userContentController.addUserScript(script)
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: frame)
        config.userContentController.add(WeakGeoScriptHandler(target: self), name: "sfGeoBridge")
        webView.navigationDelegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(checkpoint),
            name: UIApplication.willResignActiveNotification, object: nil)
        backgroundColor = .clear
        tintColor = SFDesignTokens.brandAccent

        buildHeader()
        buildContentAndBanner()
        selectMode("graphing")
        cropGuideView.preset = currentAspectPreset
        cropGuideView.showsGuide = showAspectGuide
        updateCropGuideFrameAndVisibility()
        refreshAspectMenu()
        configureAspectButton(showsLeadingIcon: true)
        refreshTemplateMenu()
        refreshGgbMenu()
        refreshOverflowMenu()

        isGeoReady = false
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: GeoGebraWindowView, _) in
                view.refreshThemeColors()
            }
        }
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
        if let url = pendingExportTempURL { try? FileManager.default.removeItem(at: url) }
        // The content controller is private to this web view and owns only a weak proxy.
        NotificationCenter.default.removeObserver(self)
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
        SFDesignTokens.styleToolTitle(headerTitle)
        headerTitle.textColor = .label
        headerTitle.lineBreakMode = .byTruncatingTail
        headerTitle.isUserInteractionEnabled = false
        headerTitle.accessibilityTraits = .header

        // Keep the image exclusively in UIButton.Configuration so the mode icon
        // cannot override the disclosure chevron when the window grows.
        SFDesignTokens.applyIconInteraction(to: modeMenuBtn, tooltip: "切换模式")
        modeMenuBtn.backgroundColor = SFDesignTokens.headerButtonFill
        modeMenuBtn.layer.cornerRadius = 16
        modeMenuBtn.layer.cornerCurve = .continuous
        modeMenuBtn.accessibilityIdentifier = "geo.mode"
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
        aspectBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        aspectBtn.setContentHuggingPriority(.required, for: .horizontal)
        aspectBtn.titleLabel?.numberOfLines = 1
        aspectBtn.titleLabel?.lineBreakMode = .byClipping
        configureAspectButton(showsLeadingIcon: true)

        configureInsertButton(iconOnly: false)
        insertNewBtn.accessibilityIdentifier = "geo.insertNew"
        SFDesignTokens.applyIconInteraction(to: insertNewBtn, tooltip: "重新插入为新卡片")
        insertNewBtn.addAction(UIAction { [weak self] _ in self?.requestCardExport(saveAsNew: true) }, for: .touchUpInside)
        insertBtn.accessibilityIdentifier = "geo.insert"
        insertBtn.addAction(UIAction { [weak self] _ in self?.requestCardExport(saveAsNew: false) }, for: .touchUpInside)

        [headerTitle, modeMenuBtn, tplBtn, saveTplBtn, ggbBtn, resetBtn, overflowBtn, actionDivider, aspectBtn, insertNewBtn, insertBtn].forEach {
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

        bannerView.backgroundColor = SFDesignTokens.surfaceElevated
        bannerView.layer.cornerRadius = 12
        bannerView.layer.cornerCurve = .continuous
        bannerView.isHidden = true
        addSubview(bannerView)

        bannerLabel.font = .preferredFont(forTextStyle: .caption1)
        bannerLabel.adjustsFontForContentSizeCategory = true
        bannerLabel.textColor = .label
        bannerLabel.numberOfLines = 2
        bannerView.addSubview(bannerLabel)

        var retry = SFDesignTokens.actionConfiguration("重试", role: .secondary)
        retry.contentInsets = .zero
        retry.buttonSize = .small
        retryBtn.configuration = retry
        retryBtn.isHidden = true
        retryBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.recoverHost()
        }, for: .touchUpInside)
        bannerView.addSubview(retryBtn)
    }

    private func styleCircleButton(_ b: UIButton, symbol: String, label: String) {
        SFDesignTokens.styleHeaderAction(b, symbol: symbol, label: label)
    }

    private func configureInsertButton(iconOnly: Bool) {
        lastIconOnlyInsert = iconOnly
        let actionTitle = editingCardID != nil ? "更新卡片" : "插入画布"
        var cfg = UIButton.Configuration.filled()
        cfg.baseBackgroundColor = SFDesignTokens.actionFill
        cfg.baseForegroundColor = SFDesignTokens.onActionFill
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
            cfg.titleLineBreakMode = .byClipping
        }
        insertBtn.configuration = cfg
        insertBtn.titleLabel?.numberOfLines = 1
        insertBtn.accessibilityLabel = actionTitle
        insertNewBtn.isHidden = editingCardID == nil
        var secondary = cfg
        secondary.baseBackgroundColor = SFDesignTokens.surfaceSecondary
        secondary.baseForegroundColor = SFDesignTokens.brandText
        if iconOnly {
            secondary.image = UIImage(systemName: "plus.rectangle.on.rectangle",
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        } else {
            secondary.title = "另插新卡"
        }
        insertNewBtn.configuration = secondary
        insertNewBtn.titleLabel?.numberOfLines = 1
    }

    private func configureAspectButton(showsLeadingIcon: Bool) {
        lastShowsAspectLeadingIcon = showsLeadingIcon
        let isDark = traitCollection.userInterfaceStyle == .dark
        let fill = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        let activeFill = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).withAlphaComponent(isDark ? 0.22 : 0.14)
        let isCustom = currentAspectPreset != .window
        let fg = (isCustom ? SFDesignTokens.brandAccent : UIColor.label).resolvedColor(with: traitCollection)
        let font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        var cfg = UIButton.Configuration.filled()
        cfg.baseBackgroundColor = isCustom ? activeFill : fill
        cfg.baseForegroundColor = fg
        cfg.cornerStyle = .capsule
        cfg.titleLineBreakMode = .byClipping

        if showsLeadingIcon {
            cfg.image = UIImage(systemName: "aspectratio", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium))
            cfg.imagePlacement = .leading
            cfg.imagePadding = 4
            cfg.title = nil
            let attr = NSMutableAttributedString(
                string: currentAspectPreset.shortTitle + " ",
                attributes: [.font: font, .foregroundColor: fg]
            )
            if let chev = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold))?
                .withRenderingMode(.alwaysTemplate) {
                let att = NSTextAttachment()
                att.image = chev
                let size = chev.size
                att.bounds = CGRect(x: 0, y: (font.capHeight - size.height) * 0.5, width: size.width, height: size.height)
                attr.append(NSAttributedString(attachment: att))
            }
            cfg.attributedTitle = AttributedString(attr)
            cfg.contentInsets = .init(top: 5, leading: 8, bottom: 5, trailing: 7)
        } else {
            cfg.attributedTitle = nil
            cfg.title = currentAspectPreset.shortTitle
            cfg.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold))
            cfg.imagePlacement = .trailing
            cfg.imagePadding = 3
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = font
                return out
            }
            cfg.contentInsets = .init(top: 5, leading: 8, bottom: 5, trailing: 7)
        }
        aspectBtn.configuration = cfg
        aspectBtn.titleLabel?.numberOfLines = 1
        aspectBtn.titleLabel?.lineBreakMode = .byClipping
        aspectBtn.accessibilityLabel = "插入画幅：\(currentAspectPreset.displayName)"
    }

    private func makeAspectMenu() -> UIMenu {
        let presetActions = GeoGebraAspectPreset.allCases.map { preset in
            UIAction(
                title: preset.displayName,
                state: preset == currentAspectPreset ? .on : .off
            ) { [weak self] _ in
                self?.setAspectPreset(preset, persist: true)
            }
        }
        let presetGroup = UIMenu(title: "", options: [.displayInline, .singleSelection], children: presetActions)
        let guideAction = UIAction(
            title: "显示画框",
            image: UIImage(systemName: "rectangle.dashed"),
            state: showAspectGuide ? .on : .off
        ) { [weak self] _ in
            guard let self else { return }
            self.setShowAspectGuide(!self.showAspectGuide, persist: true)
        }
        let guideGroup = UIMenu(title: "", options: .displayInline, children: [guideAction])
        return UIMenu(title: "插入画幅比例", children: [presetGroup, guideGroup])
    }

    private func refreshAspectMenu() {
        aspectBtn.menu = makeAspectMenu()
    }

    public func setAspectPreset(_ preset: GeoGebraAspectPreset, persist: Bool = false) {
        currentAspectPreset = preset
        if persist {
            preset.savePreferred()
        }
        updateCropGuideFrameAndVisibility()
        configureAspectButton(showsLeadingIcon: lastShowsAspectLeadingIcon)
        refreshAspectMenu()
        refreshOverflowMenu()
        lastHeaderConfigKey = nil
        setNeedsLayout()
    }

    public func setShowAspectGuide(_ show: Bool, persist: Bool = false) {
        showAspectGuide = show
        if persist {
            GeoGebraAspectPreset.saveShowAspectGuide(show)
        }
        updateCropGuideFrameAndVisibility()
        refreshAspectMenu()
        refreshOverflowMenu()
    }

    private func updateCropGuideFrameAndVisibility() {
        cropGuideView.preset = currentAspectPreset
        cropGuideView.showsGuide = showAspectGuide
        if let report = activePlotReport,
           report.valid,
           report.mode == currentMode,
           let overlayRect = GeoGebraAspectPreset.convertPlotRectToOverlay(report, webViewFrame: webView.frame) {
            cropGuideView.frame = overlayRect
            cropGuideView.hasValidPlotRect = true
        } else {
            cropGuideView.hasValidPlotRect = false
        }
        cropGuideView.syncVisibility()
        cropGuideView.setNeedsLayout()
    }

    private func updateEditingUI() {
        invalidateCardExport()
        insertBtn.showsMenuAsPrimaryAction = false
        insertBtn.menu = editingCardID == nil ? nil : UIMenu(children: [
            UIAction(title: "更新原卡片") { [weak self] _ in self?.requestCardExport(saveAsNew: false) },
            UIAction(title: "重新插入为新卡片") { [weak self] _ in self?.requestCardExport(saveAsNew: true) }
        ])
        lastHeaderConfigKey = nil
        configureInsertButton(iconOnly: lastIconOnlyInsert)
        configureAspectButton(showsLeadingIcon: lastShowsAspectLeadingIcon)
        refreshGgbMenu()
        refreshOverflowMenu()
        setNeedsLayout()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        refreshThemeColors()
    }

    private func refreshThemeColors() {
        let fill = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        [modeMenuBtn, tplBtn, saveTplBtn, ggbBtn, resetBtn, overflowBtn].forEach { $0.backgroundColor = fill }
        actionDivider.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.55)
        lastHeaderConfigKey = nil
        configureInsertButton(iconOnly: lastIconOnlyInsert)
        configureAspectButton(showsLeadingIcon: lastShowsAspectLeadingIcon)
    }

    private func flushResizeStageNow() {
        resizeDebounceWorkItem?.cancel()
        resizeDebounceWorkItem = nil
        let size = webView.bounds.size
        guard isGeoReady, size.width > 10, size.height > 10 else { return }
        lastWebSize = size
        webView.evaluateJavaScript("if (typeof resizeStage === 'function') resizeStage(); if (window.SampiFolioGeo && window.SampiFolioGeo.reportPlotRect) window.SampiFolioGeo.reportPlotRect();", completionHandler: nil)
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
        updateCropGuideFrameAndVisibility()
        if isGeoReady && webFrame.size != lastWebSize && webFrame.width > 10 && webFrame.height > 10 {
            lastWebSize = webFrame.size
            resizeDebounceWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.webView.evaluateJavaScript("if (typeof resizeStage === 'function') resizeStage(); if (window.SampiFolioGeo && window.SampiFolioGeo.reportPlotRect) window.SampiFolioGeo.reportPlotRect();", completionHandler: nil)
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

    private func measuredButtonWidth(_ button: UIButton, minWidth: CGFloat) -> CGFloat {
        let size = button.sizeThatFits(CGSize(width: 240, height: 32))
        return max(minWidth, ceil(size.width) + 2)
    }

    /// Lays out the single 52pt header row across all breakpoints while keeping full aspect text & single chevron visible (V18 §30.4).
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

        let leadingPad: CGFloat = bp == 0 ? 8 : 12
        let trailingPad: CGFloat = 6
        let gap: CGFloat = 6
        let styleKey = traitCollection.userInterfaceStyle.rawValue
        let editingKey = editingCardID != nil ? 1 : 0

        // Start from ideal configuration for the breakpoint, then progressively shed decoration/secondary actions if tight.
        var showsLeadingIcon = (bp >= 1)
        var showAllFour = (bp >= 2)
        let pillWidth: CGFloat = 94
        var showDivider = (bp >= 1)
        var iconOnlyInsert = (bp == 0 && hw < 290)

        configureInsertButton(iconOnly: iconOnlyInsert)
        configureAspectButton(showsLeadingIcon: showsLeadingIcon)

        var showNew = editingCardID != nil
        func newWidth() -> CGFloat {
            iconOnlyInsert ? 36 : measuredButtonWidth(insertNewBtn, minWidth: 74)
        }
        func computeNeededWidth(titleMin: CGFloat) -> CGFloat {
            let insW = iconOnlyInsert ? 36 : measuredButtonWidth(insertBtn, minWidth: 74)
            let aspW = measuredButtonWidth(aspectBtn, minWidth: 50)
            let divW: CGFloat = showDivider ? (gap + 1) : 0
            let toolsW: CGFloat = showAllFour ? (4 * 32 + 3 * gap) : (2 * 32 + gap)
            let modeW = Self.compactModeWidth
            let actions = insW + (showNew ? gap + newWidth() : 0)
            return leadingPad + titleMin + 8 + modeW + gap + toolsW + divW + gap + aspW + gap + actions + trailingPad
        }

        let titleMinFull: CGFloat = bp == 0 ? 52 : 64
        if computeNeededWidth(titleMin: titleMinFull) > hw && showsLeadingIcon {
            showsLeadingIcon = false
            configureAspectButton(showsLeadingIcon: false)
        }
        if computeNeededWidth(titleMin: titleMinFull) > hw && showAllFour {
            showAllFour = false
        }
        if computeNeededWidth(titleMin: titleMinFull) > hw && showDivider {
            showDivider = false
        }
        if computeNeededWidth(titleMin: 36) > hw && !iconOnlyInsert {
            iconOnlyInsert = true
            configureInsertButton(iconOnly: true)
        }

        lastHeaderConfigKey = "\(bp)|\(showsLeadingIcon)|\(showAllFour)|\(showDivider)|\(iconOnlyInsert)|\(currentAspectPreset.rawValue)|\(editingKey)|\(styleKey)"

        // At the smallest widths both export actions remain in the primary button menu.
        if computeNeededWidth(titleMin: 0) > hw { showNew = false }
        insertNewBtn.isHidden = !showNew
        var rx = hw - trailingPad
        let insertW = iconOnlyInsert ? 36 : measuredButtonWidth(insertBtn, minWidth: 74)
        rx -= insertW
        insertBtn.frame = CGRect(x: rx, y: rowY - 16, width: insertW, height: 32)
        rx -= gap

        if showNew {
            let width = newWidth()
            rx -= width
            insertNewBtn.frame = CGRect(x: rx, y: rowY - 16, width: width, height: 32)
            rx -= gap
        }
        let aspectW = measuredButtonWidth(aspectBtn, minWidth: 50)
        rx -= aspectW
        aspectBtn.frame = CGRect(x: rx, y: rowY - 16, width: aspectW, height: 32)
        rx -= gap

        actionDivider.isHidden = !showDivider
        if showDivider {
            rx -= 1
            actionDivider.frame = CGRect(x: rx, y: rowY - 8, width: 1, height: 16)
            rx -= gap
        }

        saveTplBtn.isHidden = !showAllFour
        ggbBtn.isHidden = !showAllFour
        resetBtn.isHidden = !showAllFour
        overflowBtn.isHidden = showAllFour

        if showAllFour {
            for b in [resetBtn, ggbBtn, saveTplBtn, tplBtn] {
                rx -= 32
                b.frame = CGRect(x: rx, y: rowY - 16, width: 32, height: 32)
                rx -= gap
            }
        } else {
            for b in [overflowBtn, tplBtn] {
                rx -= 32
                b.frame = CGRect(x: rx, y: rowY - 16, width: 32, height: 32)
                rx -= gap
            }
        }

        let titleMaxW: CGFloat = bp == 0 ? 74 : 84
        let titleMeasured = min(titleMaxW, ceil(headerTitle.sizeThatFits(CGSize(width: titleMaxW, height: 24)).width))
        var lx = leadingPad
        let rightLimit = rx - 2
        let modeNeededW: CGFloat = rightLimit - lx >= pillWidth ? pillWidth : Self.compactModeWidth
        let availForTitle = max(0, min(titleMeasured, rightLimit - lx - modeNeededW - 6))
        headerTitle.isHidden = availForTitle < titleMeasured
        headerTitle.frame = CGRect(x: lx, y: rowY - 12, width: availForTitle, height: 24)
        if !headerTitle.isHidden {
            lx += availForTitle + 6
        }

        let previousWidth = modeMenuBtn.bounds.width
        modeMenuBtn.frame = CGRect(x: lx, y: rowY - 16, width: modeNeededW, height: 32)
        if previousWidth != modeNeededW { updateModeButton() }
    }

    private func updateModeButton() {
        guard let index = modes.firstIndex(of: currentMode) else { return }
        let compact = modeMenuBtn.bounds.width <= Self.compactModeWidth
        let title = compact ? nil : names[index]
        let symbol = compact ? symbolForMode(currentMode) : "chevron.down"
        var cfg = UIButton.Configuration.plain()
        cfg.contentInsets = .zero
        cfg.baseForegroundColor = .label
        cfg.imagePlacement = .trailing
        cfg.imagePadding = compact ? 0 : 5
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(
            pointSize: compact ? 15 : 11, weight: .medium))
        cfg.title = title
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var result = incoming
            result.font = .systemFont(ofSize: 13, weight: .semibold)
            return result
        }
        modeMenuBtn.configuration = cfg
    }

    private func symbolForMode(_ mode: String) -> String {
        switch mode {
        case "geometry": return "triangle"
        case "3d": return "cube"
        case "classic": return "square.grid.2x2"
        case "cas": return "function"
        case "scientific": return "plus.forwardslash.minus"
        case "suite": return "square.stack.3d.up"
        default: return "chart.xyaxis.line"
        }
    }

    private func selectMode(_ mode: String) {
        guard let index = modes.firstIndex(of: mode) else { return }
        currentMode = mode
        updateModeButton()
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

    @objc private func checkpoint() {
        guard isGeoReady, window != nil, snapshotTag == nil, pendingCardExport == nil else { return }
        let tag = "checkpoint_\(UUID().uuidString)"
        snapshotTag = tag
        requestConstruction(tag)
    }

    private func requestConstruction(_ tag: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            self?.failConstruction(tag)
        }
        webView.callAsyncJavaScript("if (!window.SampiFolioGeo) throw Error(); window.SampiFolioGeo.exportGgbBase64(tag);",
            arguments: ["tag": tag], in: nil, in: .page) { [weak self] result in
            if case .failure = result { self?.failConstruction(tag) }
        }
    }

    private func failConstruction(_ tag: String) {
        if snapshotTag == tag {
            snapshotTag = nil
        } else if pendingExportRequests.remove(tag) != nil || pendingTemplateNames.removeValue(forKey: tag) != nil {
            showBanner("构造导出失败或超时，请重试", isError: true)
        }
    }

    private func invalidateCardExport() {
        pendingCardExport?.timeoutWork?.cancel()
        pendingCardExport = nil
    }

    private func recoverHost() {
        templateRequest = UUID()
        if pendingCardLoad == nil, let editingCardID, let recoveryFile {
            pendingCardLoad = PendingCardLoad(cardID: editingCardID, mode: currentMode, file: recoveryFile)
        }
        pendingMode = pendingMode ?? currentMode
        pendingFile = pendingFile ?? recoveryFile
        isGeoReady = false
        snapshotTag = nil
        invalidateCardExport()
        pendingTemplateNames.removeAll()
        pendingExportRequests.removeAll()
        activePlotReport = nil
        latestPlotGeneration = -1
        lastWebSize = .zero
        updateCropGuideFrameAndVisibility()
        hideBanner()
        scheduleSlowLoadNotice()
        webView.load(URLRequest(url: OfflineGeoGebraSchemeHandler.hostURL()))
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        invalidateCardExport()
        snapshotTag = nil
        isGeoReady = false
        let now = CACurrentMediaTime()
        guard now - lastRecovery > 15 else {
            slowLoadWorkItem?.cancel()
            showBanner("绘图引擎重复停止，请重试", isError: true, autoHide: false)
            return
        }
        lastRecovery = now
        recoverHost()
    }
    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        activePlotReport = nil
        latestPlotGeneration = -1
        updateCropGuideFrameAndVisibility()
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        slowLoadWorkItem?.cancel()
        isGeoReady = false
        activePlotReport = nil
        updateCropGuideFrameAndVisibility()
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
        guard isGeoReady else {
            pendingMode = mode
            return
        }
        invalidateCardExport()
        contentRevision &+= 1
        snapshotTag = nil
        activePlotReport = nil
        updateCropGuideFrameAndVisibility()
        selectMode(mode)
        isGeoReady = false
        scheduleSlowLoadNotice()
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.setMode('\(mode)');", completionHandler: nil)
    }

    public func applyPlotRectReport(_ report: GeoGebraPlotRectReport) {
        guard report.generation >= latestPlotGeneration else { return }
        guard report.mode == currentMode else { return }
        latestPlotGeneration = report.generation
        activePlotReport = report.valid ? report : nil
        contentRevision &+= 1
        updateCropGuideFrameAndVisibility()
    }

    public func evalCommands(_ commands: String) {
        guard isGeoReady else {
            pendingCommands.append(commands)
            return
        }
        runCommands(commands)
    }

    private func runCommands(_ commands: String) {
        // 参数化传递（callAsyncJavaScript）：命令作为参数传入，禁止拼入 JS 代码模板。
        let script = "return window.SampiFolioGeo && window.SampiFolioGeo.evalCommands(cmdText);"
        webView.callAsyncJavaScript(script, arguments: ["cmdText": commands], in: nil, in: .page) { _ in }
    }

    public func loadTemplate(_ key: String, mode: String) {
        guard isGeoReady, modes.contains(mode),
              ["parabola", "trig", "tangent", "area", "triangle", "circle", "ellipse", "solid", "cone"].contains(key) else { return }
        clearEditingCard()
        contentRevision &+= 1
        if mode != currentMode {
            isGeoReady = false
            activePlotReport = nil
            updateCropGuideFrameAndVisibility()
            scheduleSlowLoadNotice()
        }
        selectMode(mode)
        let requestID = templateRequest
        webView.callAsyncJavaScript("window.SampiFolioGeo.loadBuiltinTemplate(key, mode);",
            arguments: ["key": key, "mode": mode], in: nil, in: .page) { [weak self] result in
            if case .failure = result, self?.templateRequest == requestID {
                self?.slowLoadWorkItem?.cancel()
                self?.showBanner("模板加载失败，请重试", isError: true, autoHide: false)
            }
        }
    }

    public func loadCardForEditing(cardID: String, ggbBase64: String, mode: String, aspectPreset: String? = nil) {
        guard !ggbBase64.isEmpty else {
            showBanner("该卡片缺少模型数据，无法加载", isError: true)
            return
        }
        guard ggbBase64.utf8.count <= Self.maxPayload else {
            showBanner("构造文件过大", isError: true)
            return
        }
        templateRequest = UUID()
        snapshotTag = nil
        recoveryFile = nil
        editingCardID = cardID
        if let rawPreset = aspectPreset, let preset = GeoGebraAspectPreset(rawValue: rawPreset) {
            setAspectPreset(preset, persist: false)
        }
        updateEditingUI()
        let targetMode = modes.contains(mode) ? mode : "graphing"
        pendingMode = nil
        pendingFile = nil
        pendingCommands.removeAll()
        let request = PendingCardLoad(cardID: cardID, mode: targetMode, file: ggbBase64)
        pendingCardLoad = request
        if isGeoReady { startCardLoad(request) }
    }

    private func startCardLoad(_ request: PendingCardLoad) {
        pendingCardLoad = nil
        pendingMode = nil
        pendingFile = nil
        recoveryFile = request.file
        editingCardID = request.cardID
        activePlotReport = nil
        contentRevision &+= 1
        isGeoReady = false
        selectMode(request.mode)
        scheduleSlowLoadNotice()
        let requestID = templateRequest
        webView.callAsyncJavaScript("return window.SampiFolioGeo.loadGgbWithMode(mode, file, null);",
            arguments: ["mode": request.mode, "file": request.file], in: nil, in: .page) { [weak self] result in
            if case .failure = result, let self, self.templateRequest == requestID {
                let now = CACurrentMediaTime()
                if now - self.lastRecovery > 15 {
                    self.lastRecovery = now
                    self.recoverHost()
                } else {
                    self.slowLoadWorkItem?.cancel()
                    self.showBanner("构造加载失败，请重试", isError: true, autoHide: false)
                }
            }
        }
    }

    public func clearEditingCard() {
        invalidateCardExport()
        pendingMode = nil
        pendingCardLoad = nil
        snapshotTag = nil
        recoveryFile = nil
        pendingFile = nil
        templateRequest = UUID()
        guard editingCardID != nil else { return }
        editingCardID = nil
        updateEditingUI()
    }

    public func requestCardExport(saveAsNew: Bool = false) {
        guard isGeoReady else {
            showBanner("引擎尚未就绪，请稍候", isError: true)
            return
        }
        let frozenPreset = currentAspectPreset
        let frozenPlotReport = activePlotReport
        let frozenNormalizedRect: CGRect?
        if frozenPreset != .window {
            guard let report = frozenPlotReport, report.valid, report.mode == currentMode else {
                webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.reportPlotRect && window.SampiFolioGeo.reportPlotRect();", completionHandler: nil)
                showBanner("正在校准绘图区，请稍后重试", isError: true)
                return
            }
            frozenNormalizedRect = GeoGebraAspectPreset.normalizedCropRect(
                in: CGSize(width: report.width, height: report.height),
                preset: frozenPreset,
                inset: 12
            )
            guard frozenNormalizedRect != nil else {
                showBanner("当前绘图区过小，请调整窗口后重试", isError: true)
                return
            }
        } else {
            frozenNormalizedRect = nil
        }

        pendingCardExport?.timeoutWork?.cancel()
        let requestID = UUID().uuidString
        let ggbTag = "card_insert_\(requestID)"
        let pngTag = "card_png_\(requestID)"
        let targetID = saveAsNew ? nil : editingCardID
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.pendingCardExport?.requestID == requestID else { return }
            self.pendingCardExport = nil
            self.showBanner("导出超时，请重试", isError: true)
        }
        pendingCardExport = PendingCardExport(
            requestID: requestID,
            ggbTag: ggbTag,
            pngTag: pngTag,
            editingCardID: targetID,
            mode: currentMode,
            aspectPreset: frozenPreset,
            plotReport: frozenPlotReport,
            frozenNormalizedCropRect: frozenNormalizedRect,
            image: nil,
            pngData: nil,
            ggbBase64: nil,
            timeoutWork: timeout
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: timeout)
        let drawWidth = webView.bounds.width > 0 ? webView.bounds.width : (shellWidthProvider?() ?? 500)
        let exportScale = SFGeoGebraExportQuality.loadPreferred().exportScale(forDrawWidth: drawWidth)
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.exportPngToCanvas('\(pngTag)', \(exportScale));", completionHandler: nil)
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.exportGgbBase64('\(ggbTag)');", completionHandler: nil)
    }

    private func tryFinishCardExport() {
        guard let req = pendingCardExport,
              let rawImg = req.image,
              let rawPngData = req.pngData,
              let ggb = req.ggbBase64 else { return }
        req.timeoutWork?.cancel()
        pendingCardExport = nil

        if req.aspectPreset != .window {
            guard currentMode == req.mode,
                  activePlotReport?.generation == req.plotReport?.generation else {
                webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.reportPlotRect && window.SampiFolioGeo.reportPlotRect();", completionHandler: nil)
                showBanner("绘图区已变化，请重试插入", isError: true)
                return
            }
        }

        let plotSize = req.plotReport.map { CGSize(width: $0.width, height: $0.height) }
        let vpSize = req.plotReport.map { CGSize(width: $0.viewportWidth, height: $0.viewportHeight) }
        let plotOrigin = req.plotReport.map { CGPoint(x: $0.x, y: $0.y) }
        let cropResult = GeoGebraAspectPreset.cropExportedImage(
            rawImg,
            rawData: rawPngData,
            preset: req.aspectPreset,
            plotSize: plotSize,
            viewportSize: vpSize,
            plotOriginInViewport: plotOrigin,
            frozenNormalizedRect: req.frozenNormalizedCropRect
        )
        switch cropResult {
        case .success(let img, let pngData):
            // Reject oversized constructions before reporting success or writing orphaned blobs.
            if ggb.utf8.count > 960_000 {
                showBanner("构造数据过大（超过单页 1 MiB 上限），请精简对象或插入静态快照", isError: true)
                return
            }
            if let onCommitCardExport {
                onCommitCardExport(req.editingCardID, img, pngData, ggb, req.mode, req.aspectPreset.rawValue) { [weak self] ok, message in
                    DispatchQueue.main.async {
                        self?.showBanner(message, isError: !ok)
                    }
                }
            } else if let onCardExported {
                onCardExported(req.editingCardID, img, pngData, ggb, req.mode, req.aspectPreset.rawValue)
                showBanner(req.editingCardID != nil ? "已更新 GeoGebra 卡片" : "已插入 GeoGebra 卡片", isError: false)
            } else {
                onSnapshotExported?(img, pngData)
                showBanner(req.editingCardID != nil ? "已更新 GeoGebra 卡片" : "已插入 GeoGebra 卡片", isError: false)
            }
        case .mappingMismatch:
            webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.reportPlotRect && window.SampiFolioGeo.reportPlotRect();", completionHandler: nil)
            showBanner("绘图区映射不一致，请重试插入", isError: true)
        case .cropFailed, .encodeFailed:
            showBanner("画幅裁切失败，请重试插入", isError: true)
        }
    }

    public func loadGgbBase64(_ base64: String) {
        guard base64.utf8.count <= Self.maxPayload else {
            showBanner("构造文件过大", isError: true)
            return
        }
        guard !base64.isEmpty else { return }
        let requestedMode = pendingMode
        clearEditingCard()
        pendingMode = requestedMode
        recoveryFile = base64
        contentRevision &+= 1
        guard isGeoReady else {
            pendingFile = base64
            return
        }
        webView.callAsyncJavaScript("return window.SampiFolioGeo.loadGgbBase64(file);",
            arguments: ["file": base64], in: nil, in: .page) { [weak self] result in
            if case .failure = result { self?.showBanner("构造加载失败", isError: true) }
        }
    }

    public func exportSnapshotToCanvas() {
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.exportPngToCanvas();", completionHandler: nil)
    }

    public func requestExportGgbFile() {
        guard isGeoReady else {
            showBanner("引擎尚未就绪，请稍候", isError: true)
            return
        }
        guard pendingExportRequests.isEmpty, !writingExport, pendingExportTempURL == nil else {
            showBanner("请先完成当前导出", isError: false)
            return
        }
        let tag = "export_ggb_\(UUID().uuidString)"
        pendingExportRequests.insert(tag)
        requestConstruction(tag)
    }

    private func confirmResetBoard() {
        guard let presenter = onRequestPresenter?() ?? findViewController() else { return }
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
        items.append(UIMenu(title: "插入画幅", image: UIImage(systemName: "aspectratio"), children: makeAspectMenu().children))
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
        return list.filter { UUID(uuidString: $0.id) != nil && $0.fileName == "\($0.id).ggb.b64" }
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
                    let request = UUID()
                    self?.templateRequest = request
                    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
                        let b64 = size <= 16 * 1024 * 1024 ? try? String(contentsOf: url, encoding: .utf8) : nil
                        DispatchQueue.main.async {
                            guard let self, self.templateRequest == request else { return }
                            guard let b64, !b64.isEmpty else {
                                self.showBanner("模板过大或无法读取", isError: true)
                                return
                            }
                            self.clearEditingCard()
                            self.loadGgbBase64(b64)
                        }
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
        alert.addAction(SFDialogAction(title: "保存", style: .default, allowsCommandReturn: true) { [weak self, weak alert] _ in
            guard let self else { return }
            let rawName = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = rawName.isEmpty ? "未命名构造" : rawName
            let tag = "save_template_\(UUID().uuidString)"
            self.pendingTemplateNames[tag] = name
            self.requestConstruction(tag)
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
        guard message.webView === self.webView,
              message.frameInfo.isMainFrame,
              let dict = message.body as? [String: Any],
              let type = dict["type"] as? String else { return }
        let payload = dict["payload"] as? String ?? ""
        if type == "checkpoint" { checkpoint(); return }
        if type == "oversized" || payload.utf8.count > Self.maxPayload {
            let tag = type == "oversized" ? payload : type
            if tag == snapshotTag { snapshotTag = nil; return }
            failConstruction(tag)
            if tag == pendingCardExport?.ggbTag || tag == pendingCardExport?.pngTag {
                pendingCardExport?.timeoutWork?.cancel()
                pendingCardExport = nil
            }
            showBanner("构造或图片过大，请降低导出质量", isError: true)
            return
        }
        if type.hasPrefix("checkpoint_") {
            guard type == snapshotTag else { return }
            snapshotTag = nil
            if !payload.isEmpty { recoveryFile = payload }
            return
        }
        if type == "plotRect" {
            if let report = GeoGebraPlotRectReport.decode(from: payload) {
                applyPlotRectReport(report)
            }
            return
        }
        if type == "ready" {
            slowLoadWorkItem?.cancel()
            if let request = pendingCardLoad {
                startCardLoad(request)
                return
            }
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
            guard let name = pendingTemplateNames.removeValue(forKey: type) else { return }
            guard !payload.isEmpty else {
                showBanner("未获取到构造数据，请先创建图形", isError: true)
                return
            }
            let id = UUID().uuidString
            let fileName = "\(id).ggb.b64"
            let url = Self.templatesDirURL.appendingPathComponent(fileName)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                do {
                    try payload.write(to: url, atomically: true, encoding: .utf8)
                    DispatchQueue.main.async {
                        guard let self else {
                            try? FileManager.default.removeItem(at: url)
                            return
                        }
                        var list = self.loadCustomTemplates()
                        list.insert(CustomTemplate(id: id, name: name, createdAt: Date(), fileName: fileName), at: 0)
                        self.saveCustomTemplates(list)
                        self.refreshTemplateMenu()
                        self.showBanner("已保存模板：\(name)", isError: false)
                    }
                } catch {
                    DispatchQueue.main.async { self?.showBanner("保存模板失败：\(error.localizedDescription)", isError: true) }
                }
            }
            return
        }
        if type.hasPrefix("export_ggb_") {
            guard pendingExportRequests.remove(type) != nil else { return }
            writingExport = true
            let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("GeoGebra-\(UUID().uuidString).ggb")
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                do {
                    guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters), !data.isEmpty else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    try data.write(to: tempURL, options: .atomic)
                    DispatchQueue.main.async {
                        self?.writingExport = false
                        guard let self, self.window != nil,
                              let presenter = self.onRequestPresenter?() ?? self.findViewController(),
                              presenter.presentedViewController == nil else {
                            try? FileManager.default.removeItem(at: tempURL)
                            self?.showBanner("无法打开导出界面，请重试", isError: true)
                            return
                        }
                        self.pendingExportTempURL = tempURL
                        let picker = UIDocumentPickerViewController(forExporting: [tempURL], asCopy: true)
                        picker.delegate = self
                        let anchor = self.ggbBtn.isHidden ? self.overflowBtn : self.ggbBtn
                        picker.popoverPresentationController?.sourceView = anchor
                        picker.popoverPresentationController?.sourceRect = anchor.bounds
                        presenter.present(picker, animated: true)
                    }
                } catch {
                    DispatchQueue.main.async {
                        self?.writingExport = false
                        self?.showBanner("导出失败：\(error.localizedDescription)", isError: true)
                    }
                }
            }
            return
        }
        if type.hasPrefix("card_insert_") {
            guard pendingCardExport?.ggbTag == type else { return }
            guard !payload.isEmpty else {
                pendingCardExport?.timeoutWork?.cancel()
                pendingCardExport = nil
                showBanner("未获取到 GeoGebra 构造数据", isError: true)
                return
            }
            recoveryFile = payload
            pendingCardExport?.ggbBase64 = payload
            tryFinishCardExport()
            return
        }
        if type.hasPrefix("card_png_") {
            guard pendingCardExport?.pngTag == type else { return }
            guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
                  let img = UIImage(data: data) else {
                pendingCardExport?.timeoutWork?.cancel()
                pendingCardExport = nil
                showBanner("未获取到有效图像", isError: true)
                return
            }
            pendingCardExport?.image = img
            pendingCardExport?.pngData = data
            tryFinishCardExport()
            return
        }
        if type == "png" {
            guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
                  let img = UIImage(data: data) else {
                showBanner("未获取到有效图像", isError: true)
                return
            }
            onSnapshotExported?(img, data)
            showBanner("已插入图像到画布", isError: false)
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
            SFDesignTokens.styleEmptyState(emptyLabel, text: "无法打开 PDF 文件：\(url.lastPathComponent)\n请确认文件未损坏且具有读取权限。")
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
    public var guideTargets: [UIView] { [playButton, muteButton] }
    private let playButton = SFDesignTokens.button()
    private let muteButton = SFDesignTokens.button()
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

        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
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
    }

    private var resumeOnAttach = true

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            resumeOnAttach = player.rate != 0
            player.pause()
        } else if resumeOnAttach {
            player.play()
        }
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
