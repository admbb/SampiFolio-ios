import UIKit
import WebKit
import SFModel
import SFMath
import SFUIKitDesign

/// Stable catalog entry for the 36-key Math Workbench symbol pad (V19 §33.1).
public struct SFMathSymbolItem: Equatable, Identifiable {
    public enum Action: Equatable {
        case insert(template: String, cursorOffset: Int)
        case wrap(prefix: String, suffix: String, emptyCursorOffset: Int)
        case runOp(Int32)
    }

    public let id: String
    public let title: String
    public let accessibilityLabel: String
    public let action: Action
    public let engineSupported: Bool
    public let unsupportedNote: String?

    public static let all36: [SFMathSymbolItem] = [
        // Row 1: 代数与幂根
        .init(id: "x", title: "x", accessibilityLabel: "变量 x", action: .insert(template: "x", cursorOffset: 1), engineSupported: true, unsupportedNote: nil),
        .init(id: "y", title: "y", accessibilityLabel: "变量 y", action: .insert(template: "y", cursorOffset: 1), engineSupported: false, unsupportedNote: "当前引擎仅支持单变量 x 求值"),
        .init(id: "pow", title: "^", accessibilityLabel: "幂运算", action: .insert(template: "^", cursorOffset: 1), engineSupported: true, unsupportedNote: nil),
        .init(id: "parens", title: "()", accessibilityLabel: "圆括号", action: .wrap(prefix: "(", suffix: ")", emptyCursorOffset: 1), engineSupported: true, unsupportedNote: nil),
        .init(id: "sqrt", title: "√", accessibilityLabel: "平方根", action: .wrap(prefix: "sqrt(", suffix: ")", emptyCursorOffset: 5), engineSupported: true, unsupportedNote: nil),
        .init(id: "sq", title: "x²", accessibilityLabel: "平方", action: .wrap(prefix: "(", suffix: ")^2", emptyCursorOffset: 1), engineSupported: true, unsupportedNote: nil),
        .init(id: "frac", title: "a/b", accessibilityLabel: "分式", action: .wrap(prefix: "(", suffix: ")/()", emptyCursorOffset: 1), engineSupported: true, unsupportedNote: nil),
        .init(id: "abs", title: "|x|", accessibilityLabel: "绝对值", action: .wrap(prefix: "abs(", suffix: ")", emptyCursorOffset: 4), engineSupported: true, unsupportedNote: nil),
        .init(id: "pi", title: "π", accessibilityLabel: "圆周率 pi", action: .insert(template: "pi", cursorOffset: 2), engineSupported: true, unsupportedNote: nil),

        // Row 2: 三角与反三角
        .init(id: "sin", title: "sin(", accessibilityLabel: "正弦 sin", action: .wrap(prefix: "sin(", suffix: ")", emptyCursorOffset: 4), engineSupported: true, unsupportedNote: nil),
        .init(id: "cos", title: "cos(", accessibilityLabel: "余弦 cos", action: .wrap(prefix: "cos(", suffix: ")", emptyCursorOffset: 4), engineSupported: true, unsupportedNote: nil),
        .init(id: "tan", title: "tan(", accessibilityLabel: "正切 tan", action: .wrap(prefix: "tan(", suffix: ")", emptyCursorOffset: 4), engineSupported: true, unsupportedNote: nil),
        .init(id: "asin", title: "asin(", accessibilityLabel: "反正弦 asin", action: .wrap(prefix: "asin(", suffix: ")", emptyCursorOffset: 5), engineSupported: true, unsupportedNote: nil),
        .init(id: "acos", title: "acos(", accessibilityLabel: "反余弦 acos", action: .wrap(prefix: "acos(", suffix: ")", emptyCursorOffset: 5), engineSupported: true, unsupportedNote: nil),
        .init(id: "atan", title: "atan(", accessibilityLabel: "反正切 atan", action: .wrap(prefix: "atan(", suffix: ")", emptyCursorOffset: 5), engineSupported: true, unsupportedNote: nil),
        .init(id: "csc", title: "csc(", accessibilityLabel: "余割 1/sin", action: .wrap(prefix: "1/sin(", suffix: ")", emptyCursorOffset: 6), engineSupported: true, unsupportedNote: nil),
        .init(id: "sec", title: "sec(", accessibilityLabel: "正割 1/cos", action: .wrap(prefix: "1/cos(", suffix: ")", emptyCursorOffset: 6), engineSupported: true, unsupportedNote: nil),
        .init(id: "cot", title: "cot(", accessibilityLabel: "余切 1/tan", action: .wrap(prefix: "1/tan(", suffix: ")", emptyCursorOffset: 6), engineSupported: true, unsupportedNote: nil),

        // Row 3: 指对与微积分
        .init(id: "ln", title: "ln(", accessibilityLabel: "自然对数 ln", action: .wrap(prefix: "ln(", suffix: ")", emptyCursorOffset: 3), engineSupported: true, unsupportedNote: nil),
        .init(id: "log", title: "log(", accessibilityLabel: "常用对数 log", action: .wrap(prefix: "log(", suffix: ")", emptyCursorOffset: 4), engineSupported: true, unsupportedNote: nil),
        .init(id: "exp", title: "e^", accessibilityLabel: "自然指数 exp", action: .wrap(prefix: "exp(", suffix: ")", emptyCursorOffset: 4), engineSupported: true, unsupportedNote: nil),
        .init(id: "dx", title: "dx", accessibilityLabel: "微分符号 dx", action: .insert(template: " dx", cursorOffset: 3), engineSupported: false, unsupportedNote: "dx 用于积分模板；请直接使用下方「定积分 / 求导」"),
        .init(id: "int", title: "∫", accessibilityLabel: "定积分", action: .runOp(6), engineSupported: true, unsupportedNote: nil),
        .init(id: "ddx", title: "d/dx", accessibilityLabel: "求导", action: .runOp(3), engineSupported: true, unsupportedNote: nil),
        .init(id: "sigma", title: "Σ", accessibilityLabel: "求和符号", action: .insert(template: "Σ", cursorOffset: 1), engineSupported: false, unsupportedNote: "当前引擎暂不支持符号求和 Σ"),
        .init(id: "lim", title: "lim", accessibilityLabel: "极限符号", action: .insert(template: "lim", cursorOffset: 3), engineSupported: false, unsupportedNote: "当前引擎暂不支持符号极限 lim"),
        .init(id: "inf", title: "∞", accessibilityLabel: "无穷大", action: .insert(template: "∞", cursorOffset: 1), engineSupported: false, unsupportedNote: "当前引擎暂不支持无穷大 ∞ 求值"),

        // Row 4: 关系与希腊字母
        .init(id: "eq", title: "=", accessibilityLabel: "等于号", action: .insert(template: "=", cursorOffset: 1), engineSupported: false, unsupportedNote: "方程求解需后续引擎扩展；当前支持 f(x) 表达式求值"),
        .init(id: "le", title: "≤", accessibilityLabel: "小于等于", action: .insert(template: "≤", cursorOffset: 1), engineSupported: false, unsupportedNote: "当前引擎暂不支持不等式 ≤ 求解"),
        .init(id: "ge", title: "≥", accessibilityLabel: "大于等于", action: .insert(template: "≥", cursorOffset: 1), engineSupported: false, unsupportedNote: "当前引擎暂不支持不等式 ≥ 求解"),
        .init(id: "ne", title: "≠", accessibilityLabel: "不等于", action: .insert(template: "≠", cursorOffset: 1), engineSupported: false, unsupportedNote: "当前引擎暂不支持关系式 ≠ 求解"),
        .init(id: "pm", title: "±", accessibilityLabel: "正负号", action: .insert(template: "±", cursorOffset: 1), engineSupported: false, unsupportedNote: "当前引擎暂不支持 ± 复号表达式"),
        .init(id: "alpha", title: "α", accessibilityLabel: "希腊字母 alpha", action: .insert(template: "α", cursorOffset: 1), engineSupported: false, unsupportedNote: "当前引擎暂不支持希腊符号参数 α"),
        .init(id: "beta", title: "β", accessibilityLabel: "希腊字母 beta", action: .insert(template: "β", cursorOffset: 1), engineSupported: false, unsupportedNote: "当前引擎暂不支持希腊符号参数 β"),
        .init(id: "theta", title: "θ", accessibilityLabel: "希腊字母 theta", action: .insert(template: "θ", cursorOffset: 1), engineSupported: false, unsupportedNote: "当前引擎暂不支持希腊符号参数 θ（请用 x）"),
        .init(id: "semi", title: ";", accessibilityLabel: "多曲线分隔分号", action: .insert(template: ";", cursorOffset: 1), engineSupported: true, unsupportedNote: nil)
    ]

    /// Compact 2-row horizontal ordering: first 6 columns hold the top-12 high-frequency keys,
    /// followed by the remaining 24 unique entries from `all36`.
    public static let compactOrdered36: [SFMathSymbolItem] = {
        let topIDs = ["x", "pow", "parens", "sqrt", "pi", "sin", "cos", "ln", "exp", "tan", "abs", "semi"]
        let byID = Dictionary(uniqueKeysWithValues: all36.map { ($0.id, $0) })
        var ordered = topIDs.compactMap { byID[$0] }
        let seen = Set(topIDs)
        ordered.append(contentsOf: all36.filter { !seen.contains($0.id) })
        return ordered
    }()

    public static func firstUnsupportedToken(in expr: String) -> SFMathSymbolItem? {
        for item in all36 where !item.engineSupported && item.id != "dx" {
            if expr.contains(item.title) {
                return item
            }
        }
        return nil
    }
}

private final class MathSymbolCell: UICollectionViewCell {
    static let reuseID = "MathSymbolCell"
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = SFDesignTokens.subtleFill
        contentView.layer.cornerRadius = 14
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        label.font = .monospacedSystemFont(ofSize: 13.5, weight: .medium)
        label.textColor = .label
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.72
        label.numberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
            label.topAnchor.constraint(equalTo: contentView.topAnchor),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(_ item: SFMathSymbolItem) {
        label.text = item.title
        accessibilityLabel = item.accessibilityLabel
        accessibilityHint = item.engineSupported ? nil : item.unsupportedNote
        label.textColor = item.engineSupported ? .label : .secondaryLabel
    }

    override var isHighlighted: Bool {
        didSet {
            contentView.alpha = isHighlighted ? 0.65 : 1.0
        }
    }
}

/// Non-interactive right-edge fade overlay hosting a `CAGradientLayer` for compact horizontal symbol scrolling.
private final class RightEdgeFadeView: UIView {
    private let grad = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        grad.startPoint = CGPoint(x: 0, y: 0.5)
        grad.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(grad)
        updateColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grad.frame = bounds
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColor()
    }

    func updateColor() {
        let bg = SFDesignTokens.formBackground.resolvedColor(with: traitCollection)
        grad.colors = [bg.withAlphaComponent(0).cgColor, bg.cgColor]
    }
}

/// High-DPI pure UIKit 2D function graph plotter rendered via Core Graphics (V19 §35.1).
/// Features:
/// - Full-bounds projection independent of dirty rect clipping
/// - Dynamic sampling bounds `160...640` + adaptive local subdivision & strict pole break detection
/// - Nice `1/2/5 × 10^k` (including `0.5`) tick steps targeting ~46 pt spacing
/// - Top-left formula legend (up to 4 curves) with solid/dashed swatch
/// - Synchronous offscreen renderer for PDF / PNG / thumbnail exports
public final class GraphViewportView: UIView, WKNavigationDelegate {
    private struct SampleCacheKey: Equatable {
        let expressions: [String]
        let xMin: Double
        let xMax: Double
        let steps: Int
        let scaleKey: Int
    }

    private struct IntegralCacheKey: Equatable {
        let expression: String
        let a: Double
        let b: Double
    }

    private struct DrawMetrics {
        let plotRect: CGRect
        let scale: CGFloat
    }

    public var expressions: [String] = ["x^3 - 3*x"] {
        didSet {
            if expressions != oldValue {
                invalidateCache()
                refreshLegendIfNeeded()
                setNeedsDisplay()
            }
        }
    }

    /// Optional display labels aligned with `expressions` (e.g. `["f(x) = ...", "f'(x) = ..."]`).
    public var curveLabels: [String]? = nil {
        didSet {
            if curveLabels != oldValue {
                refreshLegendIfNeeded()
                setNeedsDisplay()
            }
        }
    }

    /// Optional LaTeX labels aligned with `expressions` for the KaTeX legend overlay.
    public var curveLatexLabels: [String]? = nil {
        didSet {
            if curveLatexLabels != oldValue {
                refreshLegendIfNeeded()
                setNeedsDisplay()
            }
        }
    }

    /// Visual zoom factor relative to card world units (locks legend scale to the graph card).
    public var contentZoomScale: CGFloat = 1.0 {
        didSet {
            let clamped = max(0.1, contentZoomScale.isFinite ? contentZoomScale : 1.0)
            if clamped != contentZoomScale {
                contentZoomScale = clamped
                return
            }
            if contentZoomScale != oldValue {
                layoutLegendContainer()
                if !legendHasRenderedContent {
                    setNeedsDisplay()
                }
            }
        }
    }

    public var dashedCurveIndices: Set<Int> = [] {
        didSet {
            if dashedCurveIndices != oldValue {
                refreshLegendIfNeeded()
                setNeedsDisplay()
            }
        }
    }

    public var shadedIntegralRange: (expression: String, a: Double, b: Double)? = nil {
        didSet {
            integralCacheKey = nil
            cachedIntegralPts.removeAll()
            setNeedsDisplay()
        }
    }

    public var xMin: Double = -5 {
        didSet { if xMin != oldValue { invalidateCache(); setNeedsDisplay() } }
    }
    public var xMax: Double = 5 {
        didSet { if xMax != oldValue { invalidateCache(); setNeedsDisplay() } }
    }
    public var yMin: Double = -5 {
        didSet { if yMin != oldValue { invalidateCache(); setNeedsDisplay() } }
    }
    public var yMax: Double = 5 {
        didSet { if yMax != oldValue { invalidateCache(); setNeedsDisplay() } }
    }

    private static func named(_ expression: String, index: Int) -> String {
        let names = ["f", "g", "h"]
        let name = names.indices.contains(index) ? names[index] : "f_\(index + 1)"
        return "\(name)(x) = \(expression)"
    }

    static func labels(for expressions: [String], custom: [String]? = nil) -> [String] {
        expressions.enumerated().map { index, expression in
            if let custom, custom.indices.contains(index),
               !custom[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return custom[index]
            }
            return named(expression, index: index)
        }
    }

    public func makeCard(worldRect: CGRect) -> SFGraphCard {
        SFGraphCard(
            worldRect: worldRect, title: expressions.joined(separator: "; "), expressions: expressions,
            curveLabels: Self.labels(for: expressions, custom: curveLabels),
            curveLatexLabels: curveLatexLabels,
            dashedCurveIndices: dashedCurveIndices.isEmpty ? nil : dashedCurveIndices.sorted(),
            shadedIntegral: shadedIntegralRange.map { SFShadedIntegral(expression: $0.expression, a: $0.a, b: $0.b) },
            viewport: SFGraphViewport(xMin: xMin, xMax: xMax, yMin: yMin, yMax: yMax)
        )
    }

    public func apply(card: SFGraphCard) {
        // Reset absent fields as well, so a reused view cannot leak an earlier construction.
        let range = card.viewport.flatMap { $0.isValid ? $0 : nil }
            ?? SFGraphViewport(xMin: -5, xMax: 5, yMin: -5, yMax: 5)
        xMin = range.xMin
        xMax = range.xMax
        yMin = range.yMin
        yMax = range.yMax
        expressions = card.expressions
        curveLabels = Self.labels(for: expressions, custom: card.curveLabels)
        curveLatexLabels = card.curveLatexLabels
        dashedCurveIndices = Set(card.dashedCurveIndices ?? [])
        shadedIntegralRange = card.shadedIntegral.map { (expression: $0.expression, a: $0.a, b: $0.b) }
    }

    private var cacheKey: SampleCacheKey?
    private var cachedCurves: [[CGPoint?]] = []
    private var integralCacheKey: IntegralCacheKey?
    private var cachedIntegralPts: [CGPoint?] = []
    private var lastSyncedSize: CGSize = .zero
    private var lastSyncedScale: CGFloat = 0

    // Lazily created only when attached to a live window so offscreen export stays pure CoreGraphics.
    private var legendContainer: UIView?
    private var legendWebView: WKWebView?
    private var legendWebReady = false
    private var legendHasRenderedContent = false
    private var legendBaseSize: CGSize = .zero
    private var lastLegendRenderKey: String = ""

    public var lastSampleStepsForTesting: Int { cacheKey?.steps ?? 0 }
    public var cachedCurvesForTesting: [[CGPoint?]] { cachedCurves }
    public var legendContainerForTesting: UIView? { legendContainer }

    deinit {
        legendWebView?.stopLoading()
        legendWebView?.navigationDelegate = nil
    }

    private func invalidateCache() {
        integralCacheKey = nil
        cacheKey = nil
        cachedCurves.removeAll()
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        contentMode = .redraw
        clearsContextBeforeDrawing = true
        backgroundColor = SFDesignTokens.surfaceElevated
        layer.cornerRadius = SFDesignTokens.cornerCard
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        isAccessibilityElement = true
        accessibilityLabel = "函数图像预览"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        syncScaleIfNeeded()
        if window != nil {
            installLegendOverlayIfNeeded()
            refreshLegendIfNeeded()
        } else {
            legendWebView?.navigationDelegate = nil
            legendWebView?.stopLoading()
            legendContainer?.removeFromSuperview()
            legendWebView = nil
            legendContainer = nil
            legendWebReady = false
            legendHasRenderedContent = false
            lastLegendRenderKey = ""
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        syncScaleIfNeeded()
        layoutLegendContainer()
        refreshLegendIfNeeded()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        syncScaleIfNeeded()
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            updateLegendChromeColors()
            refreshLegendIfNeeded()
            setNeedsDisplay()
        }
    }

    private func installLegendOverlayIfNeeded() {
        guard legendContainer == nil else { return }
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") else { return }
        let container = UIView()
        container.isUserInteractionEnabled = false
        container.layer.anchorPoint = CGPoint(x: 0, y: 0)
        container.layer.cornerRadius = 8
        container.layer.cornerCurve = .continuous
        container.layer.borderWidth = 0.5
        container.clipsToBounds = true
        container.alpha = 0

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 120, height: 24), configuration: cfg)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.scrollView.isScrollEnabled = false
        wv.scrollView.showsVerticalScrollIndicator = false
        wv.scrollView.showsHorizontalScrollIndicator = false
        wv.isUserInteractionEnabled = false
        wv.isHidden = false
        wv.navigationDelegate = self
        wv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(wv)
        addSubview(container)

        legendContainer = container
        legendWebView = wv
        updateLegendChromeColors()
        wv.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    private func updateLegendChromeColors() {
        guard let container = legendContainer else { return }
        let bg = (backgroundColor ?? SFDesignTokens.surfaceElevated).resolvedColor(with: traitCollection)
        container.backgroundColor = bg.withAlphaComponent(0.86)
        container.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.35).cgColor
    }

    private func layoutLegendContainer() {
        guard let container = legendContainer else { return }
        let z = max(0.1, contentZoomScale)
        container.transform = .identity
        container.bounds = CGRect(origin: .zero, size: legendBaseSize)
        container.center = CGPoint(x: 8 * z, y: 8 * z)
        container.transform = CGAffineTransform(scaleX: z, y: z)
    }

    private func resolvedLegendLatexItems() -> [(latex: String, hexColor: String, dashed: Bool)] {
        let shownExprs = Array(expressions.prefix(4)).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !shownExprs.isEmpty else { return [] }
        let hexPalette = ["#007AFF", "#FF3B30", "#34C759", "#FF9500"]
        let darkHexPalette = ["#0A84FF", "#FF453A", "#30D158", "#FF9F0A"]
        let isDark = traitCollection.userInterfaceStyle == .dark
        let pal = isDark ? darkHexPalette : hexPalette
        return shownExprs.enumerated().map { idx, expr in
            let latex: String
            if let customTex = curveLatexLabels, customTex.indices.contains(idx), !customTex[idx].isEmpty {
                latex = customTex[idx]
            } else {
                let converted: String
                if case .success(let tex) = RustMathBridge.calculate(expr, op: 7), !tex.isEmpty {
                    converted = tex
                } else {
                    converted = expr
                }
                latex = Self.named(converted, index: idx)
            }
            return (SFLatexSanitizer.sanitize(latex), pal[idx % pal.count], dashedCurveIndices.contains(idx))
        }
    }

    private func refreshLegendIfNeeded() {
        guard window != nil, let container = legendContainer, let wv = legendWebView, legendWebReady else { return }
        let items = resolvedLegendLatexItems()
        let z = max(0.1, contentZoomScale)
        let logicalMaxW = max(80, bounds.width / z - 16)
        guard !items.isEmpty, bounds.width >= 90, bounds.height >= 70 else {
            if legendHasRenderedContent {
                legendHasRenderedContent = false
                container.alpha = 0
                lastLegendRenderKey = ""
                setNeedsDisplay()
            }
            return
        }
        let isDark = traitCollection.userInterfaceStyle == .dark
        let key = items.map { "\($0.latex)|\($0.hexColor)|\($0.dashed)" }.joined(separator: ";;") + "::\(isDark)::\(Int(logicalMaxW.rounded()))"
        guard key != lastLegendRenderKey else { return }
        lastLegendRenderKey = key

        let payload: [[String: Any]] = items.map { ["latex": $0.latex, "color": $0.hexColor, "dashed": $0.dashed] }
        let textColor = isDark ? "#f1f5f9" : "#1d273b"
        let script = """
        const formulaEl = document.getElementById('formula');
        if (formulaEl) formulaEl.style.display = 'none';
        document.body.classList.remove('preview');
        document.body.style.margin = '0';
        document.body.style.padding = '0';
        document.body.style.overflow = 'hidden';
        let box = document.getElementById('sf-legend');
        if (!box) {
          box = document.createElement('div');
          box.id = 'sf-legend';
          box.style.display = 'inline-flex';
          box.style.flexDirection = 'column';
          box.style.gap = '3px';
          box.style.padding = '5px 8px';
          box.style.boxSizing = 'border-box';
          box.style.whiteSpace = 'nowrap';
          document.body.appendChild(box);
        }
        box.style.maxWidth = maxW + 'px';
        box.style.color = textColor;
        box.style.fontSize = '12px';
        box.innerHTML = '';
        for (const it of items) {
          const row = document.createElement('div');
          row.style.display = 'flex';
          row.style.alignItems = 'center';
          row.style.gap = '6px';
          row.style.overflow = 'hidden';
          const bar = document.createElement('span');
          bar.style.display = 'inline-block';
          bar.style.width = '16px';
          bar.style.flex = '0 0 16px';
          bar.style.height = '0';
          bar.style.borderTop = (it.dashed ? '2px dashed ' : '2.2px solid ') + it.color;
          const tex = document.createElement('span');
          tex.style.display = 'inline-block';
          tex.style.lineHeight = '1.25';
          try {
            tex.innerHTML = katex.renderToString(it.latex, { displayMode: false, throwOnError: false });
          } catch (e) {
            tex.textContent = it.latex;
          }
          row.appendChild(bar);
          row.appendChild(tex);
          box.appendChild(row);
        }
        if (document.fonts && document.fonts.ready) {
          await Promise.race([document.fonts.ready, new Promise(r => setTimeout(r, 400))]);
        }
        await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
        const r = box.getBoundingClientRect();
        return { width: Math.ceil(Math.min(maxW, Math.max(24, Math.max(box.scrollWidth, r.width)))), height: Math.ceil(Math.max(18, Math.max(box.scrollHeight, r.height))) };
        """
        wv.callAsyncJavaScript(script, arguments: ["items": payload, "textColor": textColor, "maxW": Double(logicalMaxW)], in: nil, in: .page) { [weak self] result in
            guard let self, self.lastLegendRenderKey == key,
                  case .success(let raw) = result,
                  let dict = raw as? [String: Any],
                  let w = (dict["width"] as? NSNumber)?.doubleValue,
                  let h = (dict["height"] as? NSNumber)?.doubleValue,
                  w > 0, h > 0 else { return }
            self.legendBaseSize = CGSize(width: CGFloat(w), height: CGFloat(h))
            self.legendHasRenderedContent = true
            self.layoutLegendContainer()
            self.legendContainer?.alpha = 1
            self.setNeedsDisplay()
        }
    }

    private var lastRecovery = -Double.infinity

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        legendWebReady = false
        legendHasRenderedContent = false
        setNeedsDisplay()
        lastLegendRenderKey = ""
        let now = CACurrentMediaTime()
        guard now - lastRecovery > 10,
              let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") else {
            legendContainer?.alpha = 0
            return
        }
        lastRecovery = now
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        legendWebReady = true
        lastLegendRenderKey = ""
        refreshLegendIfNeeded()
    }

    private var effectiveRenderScale: CGFloat {
        if let ws = window?.screen.scale, ws > 0 { return ws }
        if traitCollection.displayScale > 0 { return traitCollection.displayScale }
        return UIScreen.main.scale > 0 ? UIScreen.main.scale : 2.0
    }

    private func syncScaleIfNeeded() {
        let s = effectiveRenderScale
        if contentScaleFactor != s { contentScaleFactor = s }
        if layer.contentsScale != s { layer.contentsScale = s }
        if lastSyncedSize != bounds.size || abs(lastSyncedScale - s) > 0.01 {
            lastSyncedSize = bounds.size
            lastSyncedScale = s
            setNeedsDisplay()
        }
    }

    public static func sampleStepCount(plotWidthPoints: CGFloat, scale: CGFloat) -> Int {
        guard plotWidthPoints.isFinite, scale.isFinite else { return 160 }
        let samples = (plotWidthPoints * max(1, scale) * 0.6).rounded()
        return Int(min(640, max(160, samples)))
    }

    /// Computes a human-friendly grid step in `{0.5, 1, 2, 5} × 10^k` targeting ~46 pt spacing (preferred 36–56 pt).
    public static func niceTickStep(minVal: Double, maxVal: Double, pixelSpan: CGFloat, targetSpacing: CGFloat = 46) -> Double {
        let span = maxVal - minVal
        guard span.isFinite, span > 1e-12, pixelSpan > 8 else { return 1.0 }
        let rawStep = span * Double(targetSpacing / pixelSpan)
        guard rawStep.isFinite, rawStep > 0 else { return 1.0 }
        let exp = floor(log10(rawStep))
        let base = pow(10.0, exp)
        let candidates = [0.5 * base, 1.0 * base, 2.0 * base, 5.0 * base, 10.0 * base]
        let preferred = candidates.filter { c in
            let px = CGFloat(c / span) * pixelSpan
            return px >= 36 && px <= 56
        }
        let pool = preferred.isEmpty ? candidates : preferred
        return pool.min(by: { abs(CGFloat($0 / span) * pixelSpan - targetSpacing) < abs(CGFloat($1 / span) * pixelSpan - targetSpacing) }) ?? base
    }

    private static func formatTick(_ value: Double) -> String {
        let v = abs(value) < 1e-9 ? 0.0 : value // prohibit -0
        if v == 0 { return "0" }
        let absV = abs(v)
        if absV >= 1e5 || absV < 1e-3 {
            return String(format: "%.1g", v)
        }
        if abs(v - v.rounded()) < 1e-9 {
            return String(Int64(v.rounded()))
        }
        var s = String(format: "%.4f", v)
        while s.contains(".") && s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    private func evalPoint(_ expr: String, x: Double) -> Double? {
        guard case .success(let valStr) = RustMathBridge.calculate(expr, op: 1, a: x),
              let y = Double(valStr.trimmingCharacters(in: .whitespacesAndNewlines)),
              y.isFinite, abs(y) < 1e5 else {
            return nil
        }
        return y
    }

    private func sampleCurveAdaptive(expr: String, xMin: Double, xMax: Double, steps: Int, ySpan: Double) -> [CGPoint?] {
        let dx = (xMax - xMin) / Double(steps)
        var rawXs = [Double](repeating: 0, count: steps + 1)
        var rawYs = [Double?](repeating: nil, count: steps + 1)
        for i in 0...steps {
            let x = i == steps ? xMax : (xMin + dx * Double(i))
            rawXs[i] = x
            rawYs[i] = evalPoint(expr, x: x)
        }

        let jumpThreshold = max(1e-3, ySpan * 1.15)
        var out: [CGPoint?] = []
        out.reserveCapacity(steps + 32)
        var subdivBudget = 240

        func emitSegment(x0: Double, y0: Double, x1: Double, y1: Double, depth: Int) {
            let jump = abs(y1 - y0)
            if depth >= 3 || subdivBudget <= 0 {
                if jump > jumpThreshold {
                    // Discontinuity / pole break — never connect vertically.
                    out.append(nil)
                }
                out.append(CGPoint(x: x1, y: y1))
                return
            }
            if jump > ySpan * 0.22 {
                subdivBudget -= 1
                let xm = 0.5 * (x0 + x1)
                guard let ym = evalPoint(expr, x: xm) else {
                    out.append(nil)
                    return
                }
                // Detect opposite-sign asymptotic pole blowup
                let sameDirection = (y1 - ym) * (ym - y0) >= 0
                if !sameDirection && jump > ySpan * 0.45 {
                    out.append(nil)
                    out.append(CGPoint(x: x1, y: y1))
                    return
                }
                emitSegment(x0: x0, y0: y0, x1: xm, y1: ym, depth: depth + 1)
                emitSegment(x0: xm, y0: ym, x1: x1, y1: y1, depth: depth + 1)
            } else {
                out.append(CGPoint(x: x1, y: y1))
            }
        }

        for i in 0..<steps {
            let x0 = rawXs[i], x1 = rawXs[i + 1]
            let y0 = rawYs[i], y1 = rawYs[i + 1]
            if i == 0 {
                out.append(y0.map { CGPoint(x: x0, y: $0) })
            }
            guard let a = y0, let b = y1 else {
                if (out.last ?? nil) != nil { out.append(nil) }
                if let y1 { out.append(CGPoint(x: x1, y: y1)) }
                continue
            }
            if (out.last ?? nil) == nil {
                out.append(CGPoint(x: x0, y: a))
            }
            emitSegment(x0: x0, y0: a, x1: x1, y1: b, depth: 0)
        }
        return out
    }

    private func ensureSampled(plotWidth: CGFloat, scale: CGFloat) {
        let steps = Self.sampleStepCount(plotWidthPoints: plotWidth, scale: scale)
        let key = SampleCacheKey(
            expressions: Array(expressions.prefix(4)),
            xMin: xMin,
            xMax: xMax,
            steps: steps,
            scaleKey: Int((scale * 10).rounded())
        )
        guard cacheKey != key else { return }
        let ySpan = max(1e-3, yMax - yMin)
        var sampled: [[CGPoint?]] = []
        sampled.reserveCapacity(key.expressions.count)
        for rawExpr in key.expressions {
            let expr = rawExpr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !expr.isEmpty else {
                sampled.append([])
                continue
            }
            sampled.append(sampleCurveAdaptive(expr: expr, xMin: xMin, xMax: xMax, steps: steps, ySpan: ySpan))
        }
        cacheKey = key
        cachedCurves = sampled
    }

    /// Draw directly into the caller's UIKit graphics context. This keeps PDF curves
    /// vector-based and avoids allocating a full-card bitmap for a small thumbnail.
    public func drawCard(in rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 0, rect.height > 0 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: rect.minX, y: rect.minY)
        let local = CGRect(origin: .zero, size: rect.size)
        ctx.clip(to: local)
        drawGraph(in: ctx, fullBounds: local, scale: 2, offscreen: true)
    }

    /// Synchronously renders a crisp image at the requested point size and scale without requiring a window.
    public func renderOffscreen(size: CGSize, scale: CGFloat = 2.0) -> UIImage {
        guard size.width.isFinite, size.height.isFinite, scale.isFinite else { return UIImage() }
        let targetSize = CGSize(width: max(20, size.width), height: max(20, size.height))
        let pixelWidth = targetSize.width * max(1, scale)
        let pixelHeight = targetSize.height * max(1, scale)
        guard pixelWidth <= 16384, pixelHeight <= 16384, pixelWidth * pixelHeight <= 32_000_000 else { return UIImage() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1.0, scale)
        format.opaque = true
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { rendererCtx in
            let ctx = rendererCtx.cgContext
            drawGraph(in: ctx, fullBounds: CGRect(origin: .zero, size: targetSize), scale: max(1.0, scale), offscreen: true)
        }
    }

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        drawGraph(in: ctx, fullBounds: bounds, scale: effectiveRenderScale)
    }

    private func drawGraph(in ctx: CGContext, fullBounds: CGRect, scale: CGFloat, offscreen: Bool = false) {
        guard fullBounds.width > 12, fullBounds.height > 12,
              xMax.isFinite, xMin.isFinite, yMax.isFinite, yMin.isFinite,
              (xMax - xMin).isFinite, (yMax - yMin).isFinite,
              xMax > xMin, yMax > yMin else { return }

        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)

        let bg = (backgroundColor ?? SFDesignTokens.surfaceElevated).resolvedColor(with: traitCollection)
        ctx.setFillColor(bg.cgColor)
        ctx.fill(fullBounds)

        let plotRect = fullBounds
        let toX: (Double) -> CGFloat = { x in
            plotRect.minX + CGFloat((x - self.xMin) / (self.xMax - self.xMin)) * plotRect.width
        }
        let toY: (Double) -> CGFloat = { y in
            plotRect.maxY - CGFloat((y - self.yMin) / (self.yMax - self.yMin)) * plotRect.height
        }
        @inline(__always) func snapPx(_ v: CGFloat, lineWidth: CGFloat) -> CGFloat {
            let halfOffset = (Int((lineWidth * scale).rounded()) % 2 == 1) ? (0.5 / scale) : 0
            return (v * scale).rounded() / scale + halfOffset
        }

        // Minor grid with nice 1/2/5 × 10^k (including 0.5) step targeting ~46 pt
        let xStep = Self.niceTickStep(minVal: xMin, maxVal: xMax, pixelSpan: plotRect.width)
        let yStep = Self.niceTickStep(minVal: yMin, maxVal: yMax, pixelSpan: plotRect.height)

        ctx.setStrokeColor(UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(0.5)
        let maxGridLines = 40
        var countX = 0
        let firstX = ceil(xMin / xStep) * xStep
        var gx = firstX
        while gx <= xMax + xStep * 1e-6 && countX < maxGridLines {
            let px = snapPx(toX(gx), lineWidth: 0.5)
            ctx.move(to: CGPoint(x: px, y: plotRect.minY))
            ctx.addLine(to: CGPoint(x: px, y: plotRect.maxY))
            gx += xStep
            countX += 1
        }
        var countY = 0
        let firstY = ceil(yMin / yStep) * yStep
        var gy = firstY
        while gy <= yMax + yStep * 1e-6 && countY < maxGridLines {
            let py = snapPx(toY(gy), lineWidth: 0.5)
            ctx.move(to: CGPoint(x: plotRect.minX, y: py))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: py))
            gy += yStep
            countY += 1
        }
        ctx.strokePath()

        // Optional segmented definite integral shading (never fills across discontinuities)
        if let integral = shadedIntegralRange {
            let lo = min(integral.a, integral.b)
            let hi = max(integral.a, integral.b)
            if lo.isFinite, hi.isFinite, (hi - lo).isFinite, hi - lo > 1e-6 {
                let key = IntegralCacheKey(expression: integral.expression, a: lo, b: hi)
                if integralCacheKey != key {
                    let count = 96
                    var pts: [CGPoint?] = []
                    pts.reserveCapacity(count + 1)
                    let yJump = max(1e-3, (yMax - yMin) * 1.15)
                    var prevY: Double?
                    for i in 0...count {
                        let x = lo + (hi - lo) * (Double(i) / Double(count))
                        if let y = evalPoint(integral.expression, x: x) {
                            if let py = prevY, abs(y - py) > yJump {
                                pts.append(nil)
                            }
                            pts.append(CGPoint(x: x, y: y))
                            prevY = y
                        } else {
                            pts.append(nil)
                            prevY = nil
                        }
                    }
                    integralCacheKey = key
                    cachedIntegralPts = pts
                }
                let y0 = toY(0)
                ctx.saveGState()
                ctx.setFillColor(SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).withAlphaComponent(0.22).cgColor)
                var seg: [CGPoint] = []
                func flushSeg() {
                    guard seg.count >= 2 else { seg.removeAll(keepingCapacity: true); return }
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: toX(Double(seg[0].x)), y: y0))
                    for wp in seg {
                        ctx.addLine(to: CGPoint(x: toX(Double(wp.x)), y: toY(Double(wp.y))))
                    }
                    ctx.addLine(to: CGPoint(x: toX(Double(seg.last!.x)), y: y0))
                    ctx.closePath()
                    ctx.fillPath()
                    seg.removeAll(keepingCapacity: true)
                }
                for wp in cachedIntegralPts {
                    if let wp { seg.append(wp) } else { flushSeg() }
                }
                flushSeg()
                ctx.restoreGState()
            }
        }

        // Principal axes (1 pt)
        ctx.setStrokeColor(UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1.0)
        let hasXAxis = yMin <= 0 && yMax >= 0
        let hasYAxis = xMin <= 0 && xMax >= 0
        let x0 = snapPx(toX(0), lineWidth: 1.0)
        let y0 = snapPx(toY(0), lineWidth: 1.0)
        if hasYAxis {
            ctx.move(to: CGPoint(x: x0, y: plotRect.minY))
            ctx.addLine(to: CGPoint(x: x0, y: plotRect.maxY))
        }
        if hasXAxis {
            ctx.move(to: CGPoint(x: plotRect.minX, y: y0))
            ctx.addLine(to: CGPoint(x: plotRect.maxX, y: y0))
        }
        ctx.strokePath()

        // Tick labels (no -0, no duplicate origin)
        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: UIColor.tertiaryLabel.resolvedColor(with: traitCollection)
        ]
        if hasXAxis && hasYAxis {
            ("0" as NSString).draw(at: CGPoint(x: min(plotRect.maxX - 12, max(plotRect.minX + 3, x0 + 3)), y: min(plotRect.maxY - 13, max(plotRect.minY + 2, y0 + 2))), withAttributes: tickAttrs)
        }
        if hasXAxis {
            var cx = 0
            var tx = firstX
            while tx <= xMax + xStep * 1e-6 && cx < maxGridLines {
                defer { tx += xStep; cx += 1 }
                if abs(tx) < xStep * 1e-6 { continue }
                let px = toX(tx)
                if px < plotRect.minX + 12 || px > plotRect.maxX - 18 { continue }
                let s = Self.formatTick(tx) as NSString
                s.draw(at: CGPoint(x: px - 5, y: min(plotRect.maxY - 13, max(plotRect.minY + 2, y0 + 2))), withAttributes: tickAttrs)
            }
        }
        if hasYAxis {
            var cy = 0
            var ty = firstY
            while ty <= yMax + yStep * 1e-6 && cy < maxGridLines {
                defer { ty += yStep; cy += 1 }
                if abs(ty) < yStep * 1e-6 { continue }
                let py = toY(ty)
                if py < plotRect.minY + 10 || py > plotRect.maxY - 14 { continue }
                let s = Self.formatTick(ty) as NSString
                s.draw(at: CGPoint(x: min(plotRect.maxX - 24, max(plotRect.minX + 3, x0 + 4)), y: py - 6), withAttributes: tickAttrs)
            }
        }

        // Sample & draw curves (clipped safely to plot bounds with generous vertical overshoot)
        ensureSampled(plotWidth: plotRect.width, scale: scale)
        let palette: [UIColor] = [.systemBlue, .systemRed, .systemGreen, .systemOrange]
        let yGuard = plotRect.height * 2.0

        for (ci, pts) in cachedCurves.enumerated() where !pts.isEmpty {
            ctx.saveGState()
            let strokeColor = palette[ci % palette.count].resolvedColor(with: traitCollection)
            ctx.setStrokeColor(strokeColor.cgColor)
            let isDashed = dashedCurveIndices.contains(ci)
            ctx.setLineWidth(isDashed ? 1.9 : 2.2)
            if isDashed {
                ctx.setLineDash(phase: 0, lengths: [6, 4])
            }
            var started = false
            for worldPt in pts {
                guard let worldPt else {
                    started = false
                    continue
                }
                let py = toY(Double(worldPt.y))
                if !py.isFinite || py < plotRect.minY - yGuard || py > plotRect.maxY + yGuard {
                    started = false
                    continue
                }
                let pt = CGPoint(x: toX(Double(worldPt.x)), y: py)
                if !started {
                    ctx.move(to: pt)
                    started = true
                } else {
                    ctx.addLine(to: pt)
                }
            }
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Top-left legend fallback (skipped when the KaTeX WKWebView legend is live).
        let showCGLegend = offscreen || !(legendHasRenderedContent && legendContainer != nil && window != nil)
        let shownExprs = Array(expressions.prefix(4)).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if showCGLegend && !shownExprs.isEmpty && plotRect.width >= 90 && plotRect.height >= 70 {
            let z = max(0.1, contentZoomScale)
            let legendFont = UIFont.monospacedSystemFont(ofSize: 12.5 * z, weight: .medium)
            let textColor = UIColor.label.resolvedColor(with: traitCollection)
            let pillBg = bg.withAlphaComponent(0.84)
            let rowH: CGFloat = legendFont.lineHeight + 3 * z
            let padX: CGFloat = 8 * z
            let padY: CGFloat = 4 * z
            let barW: CGFloat = 16 * z
            let gap: CGFloat = 6 * z
            let labelTexts = Self.labels(for: shownExprs, custom: curveLabels)
            let maxTextW = labelTexts.reduce(CGFloat(0)) { acc, s in
                max(acc, (s as NSString).size(withAttributes: [.font: legendFont]).width)
            }
            let naturalW = padX * 2 + barW + gap + ceil(maxTextW)
            let legendW = min(max(40 * z, plotRect.width - 16 * z), naturalW)
            let legendH = CGFloat(shownExprs.count) * rowH + padY * 2
            let legendRect = CGRect(x: plotRect.minX + 8 * z, y: plotRect.minY + 8 * z, width: legendW, height: legendH)
            let pillPath = UIBezierPath(roundedRect: legendRect, cornerRadius: 8 * z)
            ctx.saveGState()
            ctx.setFillColor(pillBg.cgColor)
            ctx.addPath(pillPath.cgPath)
            ctx.fillPath()
            ctx.setStrokeColor(UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.35).cgColor)
            ctx.setLineWidth(0.5 * z)
            ctx.addPath(pillPath.cgPath)
            ctx.strokePath()

            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            for (i, labelText) in labelTexts.enumerated() {
                let ry = legendRect.minY + padY + CGFloat(i) * rowH + rowH * 0.5
                let swColor = palette[i % palette.count].resolvedColor(with: traitCollection)
                ctx.saveGState()
                ctx.setStrokeColor(swColor.cgColor)
                ctx.setLineWidth(2.2 * z)
                if dashedCurveIndices.contains(i) {
                    ctx.setLineDash(phase: 0, lengths: [4 * z, 3 * z])
                }
                ctx.move(to: CGPoint(x: legendRect.minX + padX, y: ry))
                ctx.addLine(to: CGPoint(x: legendRect.minX + padX + barW, y: ry))
                ctx.strokePath()
                ctx.restoreGState()

                let textRect = CGRect(
                    x: legendRect.minX + padX + barW + gap,
                    y: legendRect.minY + padY + CGFloat(i) * rowH + 1 * z,
                    width: max(0, legendRect.width - padX * 2 - barW - gap),
                    height: rowH
                )
                (labelText as NSString).draw(
                    in: textRect,
                    withAttributes: [.font: legendFont, .foregroundColor: textColor, .paragraphStyle: para]
                )
            }
            ctx.restoreGState()
        }

        ctx.restoreGState()
    }
}

/// Math Workbench backed by Rust `sf-math`, offline KaTeX result rendering,
/// 36-item adaptive symbol collection, unfolded 12-op grid, elastic vertical graph,
/// and pinned 3-action footer (V19 §32–§36, 100% pure UIKit).
public final class CalculatorPanelViewController: UIViewController, WKNavigationDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIScrollViewDelegate {
    private let inputField = UITextField()
    private let symbolLayout = UICollectionViewFlowLayout()
    private let symbolCollectionView: UICollectionView
    private var symbolHeightConstraint: NSLayoutConstraint!
    private let symbolFadeView = RightEdgeFadeView()
    private var isLargeSymbolLayout: Bool?
    private var lastLayoutSize: CGSize = .zero
    private var lastLayoutCategory: UIContentSizeCategory?

    private let paramAField = UITextField()
    private let paramBField = UITextField()
    private let angleSeg = UISegmentedControl(items: ["RAD", "DEG"])

    private let opGridStack = UIStackView()
    private var activeOpCode: Int32 = 3
    private var lastOpCols: Int = 0
    private var opButtons: [(Int32, UIButton)] = []

    private let resultCard = UIView()
    private let resultTopBox = UIView()
    private let opBadgeLabel = UILabel()
    private let copyResultBtn = SFDesignTokens.button()
    private let resultWebView: WKWebView
    private let outputLabel = UILabel()
    private let resultDivider = UIView()
    private let graphView = GraphViewportView()

    private let footerBar = UIView()
    private let footerActions = UIStackView()
    private let outerScroll = UIScrollView()

    private var webReady = false
    private var renderID = UUID()
    private var lastResultText: String?
    private var lastResultLatex: String?

    public var isEmbedded: Bool = false
    public var initialExpression: String?
    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onInsertGraphCard: ((SFGraphCard) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?

    // Testing accessors
    public var resultWebViewForTesting: WKWebView { resultWebView }
    public var graphViewForTesting: GraphViewportView { graphView }
    public var lastResultLatexForTesting: String? { lastResultLatex }
    public var symbolCollectionViewForTesting: UICollectionView { symbolCollectionView }
    public var isLargeSymbolLayoutForTesting: Bool { isLargeSymbolLayout ?? false }
    public var opButtonCountForTesting: Int { opButtons.count }
    public var footerBarForTesting: UIView { footerBar }
    public var resultCardForTesting: UIView { resultCard }
    public var inputFieldForTesting: UITextField { inputField }
    public func insertSymbolForTesting(_ item: SFMathSymbolItem) { applySymbolItem(item) }
    public func triggerPlotOpForTesting() { performPlotOperation() }

    deinit {
        resultWebView.stopLoading()
        resultWebView.navigationDelegate = nil
    }

    // Unfolded 12 operations preserving original op codes (V19 §33.3).
    private let allOps: [(String, Int32)] = [
        ("化简", 0), ("展开", 2), ("数值", 1), ("LaTeX", 7),
        ("求导", 3), ("二阶导", 4), ("原函数", 8), ("定积分", 6),
        ("绘函数", -1), ("零点", 5), ("极值", 11), ("切线(a)", 9)
    ]

    private var activeSymbols: [SFMathSymbolItem] {
        (isLargeSymbolLayout ?? false) ? SFMathSymbolItem.all36 : SFMathSymbolItem.compactOrdered36
    }

    public override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        self.resultWebView = WKWebView(frame: .zero, configuration: config)
        self.symbolLayout.estimatedItemSize = .zero
        self.symbolCollectionView = UICollectionView(frame: .zero, collectionViewLayout: symbolLayout)
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "数学工作台"
        SFDesignTokens.styleForm(view)

        let keyboardBar = UIToolbar()
        keyboardBar.sizeToFit()
        keyboardBar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]

        // 1. Expression input
        inputField.placeholder = "x^3 - 3*x"
        inputField.text = initialExpression?.isEmpty == false ? initialExpression : "x^3 - 3*x"
        styleRecessedField(inputField, prefix: " f(x) = ", height: 38)
        inputField.clearButtonMode = .whileEditing
        inputField.autocapitalizationType = .none
        inputField.autocorrectionType = .no
        inputField.font = .monospacedSystemFont(ofSize: 15, weight: .medium)
        inputField.accessibilityLabel = "数学表达式"
        inputField.inputAccessoryView = keyboardBar

        // 2. 36-key Symbol Collection (compact 2×18 horizontal / large 4×9 vertical)
        let symbolHost = UIView()
        symbolHost.translatesAutoresizingMaskIntoConstraints = false
        symbolCollectionView.backgroundColor = .clear
        symbolCollectionView.showsHorizontalScrollIndicator = true
        symbolCollectionView.showsVerticalScrollIndicator = false
        symbolCollectionView.dataSource = self
        symbolCollectionView.delegate = self
        symbolCollectionView.register(MathSymbolCell.self, forCellWithReuseIdentifier: MathSymbolCell.reuseID)
        symbolCollectionView.translatesAutoresizingMaskIntoConstraints = false
        symbolFadeView.translatesAutoresizingMaskIntoConstraints = false
        symbolFadeView.isHidden = true
        symbolHost.addSubview(symbolCollectionView)
        symbolHost.addSubview(symbolFadeView)
        symbolHeightConstraint = symbolHost.heightAnchor.constraint(equalToConstant: 66)
        symbolHeightConstraint.isActive = true
        NSLayoutConstraint.activate([
            symbolCollectionView.topAnchor.constraint(equalTo: symbolHost.topAnchor),
            symbolCollectionView.bottomAnchor.constraint(equalTo: symbolHost.bottomAnchor),
            symbolCollectionView.leadingAnchor.constraint(equalTo: symbolHost.leadingAnchor),
            symbolCollectionView.trailingAnchor.constraint(equalTo: symbolHost.trailingAnchor),

            symbolFadeView.topAnchor.constraint(equalTo: symbolHost.topAnchor),
            symbolFadeView.bottomAnchor.constraint(equalTo: symbolHost.bottomAnchor),
            symbolFadeView.trailingAnchor.constraint(equalTo: symbolHost.trailingAnchor),
            symbolFadeView.widthAnchor.constraint(equalToConstant: 18)
        ])

        // 3. Parameters row
        paramAField.text = "0"
        paramAField.accessibilityLabel = "参数 a"
        styleRecessedField(paramAField, prefix: " a = ", height: 34)
        paramAField.keyboardType = .numbersAndPunctuation
        paramAField.inputAccessoryView = keyboardBar

        paramBField.text = "2"
        paramBField.accessibilityLabel = "参数 b"
        styleRecessedField(paramBField, prefix: " b = ", height: 34)
        paramBField.keyboardType = .numbersAndPunctuation
        paramBField.inputAccessoryView = keyboardBar

        angleSeg.selectedSegmentIndex = 0
        angleSeg.accessibilityLabel = "角度单位"
        for field in [inputField, paramAField, paramBField] {
            field.addAction(UIAction { [weak self] _ in self?.clearResult() }, for: .editingChanged)
        }
        angleSeg.addAction(UIAction { [weak self] _ in self?.clearResult() }, for: .valueChanged)
        angleSeg.heightAnchor.constraint(equalToConstant: 34).isActive = true
        angleSeg.widthAnchor.constraint(equalToConstant: 96).isActive = true

        let paramRow = UIStackView(arrangedSubviews: [paramAField, paramBField, angleSeg])
        paramRow.axis = .horizontal
        paramRow.spacing = 8
        paramRow.distribution = .fill
        paramAField.widthAnchor.constraint(equalTo: paramBField.widthAnchor).isActive = true

        // 4. Unfolded 12-op grid (4×3 narrow / 6×2 wide)
        opGridStack.axis = .vertical
        opGridStack.spacing = 6
        opGridStack.distribution = .fillEqually
        buildOpButtonsPool()
        rebuildOpGrid(columns: 4)

        // 5. Top-bottom composite Result + elastic Graph card
        buildCompositeResultCard()

        // 6. Pinned bottom 3-action bar OUTSIDE UIScrollView
        buildFooterBar()

        let contentStack = UIStackView(arrangedSubviews: [
            inputField,
            symbolHost,
            paramRow,
            opGridStack,
            resultCard
        ])
        inputField.setContentHuggingPriority(.required, for: .vertical)
        symbolHost.setContentHuggingPriority(.required, for: .vertical)
        paramRow.setContentHuggingPriority(.required, for: .vertical)
        opGridStack.setContentHuggingPriority(.required, for: .vertical)
        contentStack.axis = .vertical
        contentStack.spacing = 10
        contentStack.setCustomSpacing(6, after: inputField)
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        outerScroll.translatesAutoresizingMaskIntoConstraints = false
        outerScroll.keyboardDismissMode = .interactive
        outerScroll.showsVerticalScrollIndicator = true
        outerScroll.alwaysBounceVertical = true
        outerScroll.addSubview(contentStack)
        view.addSubview(outerScroll)
        view.addSubview(footerBar)

        let stackMinH = contentStack.heightAnchor.constraint(greaterThanOrEqualTo: outerScroll.frameLayoutGuide.heightAnchor, constant: -20)
        stackMinH.priority = UILayoutPriority(999)
        let stackPrefH = contentStack.heightAnchor.constraint(equalTo: outerScroll.frameLayoutGuide.heightAnchor, constant: -20)
        stackPrefH.priority = UILayoutPriority(240)

        NSLayoutConstraint.activate([
            outerScroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            outerScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            outerScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            outerScroll.bottomAnchor.constraint(equalTo: footerBar.topAnchor),

            footerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            contentStack.topAnchor.constraint(equalTo: outerScroll.contentLayoutGuide.topAnchor, constant: 10),
            contentStack.bottomAnchor.constraint(equalTo: outerScroll.contentLayoutGuide.bottomAnchor, constant: -10),
            contentStack.leadingAnchor.constraint(equalTo: outerScroll.contentLayoutGuide.leadingAnchor, constant: 14),
            contentStack.trailingAnchor.constraint(equalTo: outerScroll.contentLayoutGuide.trailingAnchor, constant: -14),
            contentStack.widthAnchor.constraint(equalTo: outerScroll.frameLayoutGuide.widthAnchor, constant: -28),
            stackMinH,
            stackPrefH
        ])

        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") {
            resultWebView.navigationDelegate = self
            resultWebView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }

        graphView.expressions = plotExpressions()
        runCalc(op: 3, autoPlot: true)
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        let buttons = footerActions.arrangedSubviews
        let required = buttons.reduce(CGFloat(28), { $0 + $1.intrinsicContentSize.width })
            + CGFloat(max(0, buttons.count - 1)) * footerActions.spacing
        let vertical = required > size.width || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        if footerActions.axis != (vertical ? .vertical : .horizontal) {
            footerActions.axis = vertical ? .vertical : .horizontal
            footerActions.alignment = vertical ? .fill : .center
        }
        let isLarge = (size.width >= 580 && size.height >= 620)
        let cat = traitCollection.preferredContentSizeCategory
        let crossedThreshold = (isLargeSymbolLayout != isLarge)
        let movedSignificantly = abs(size.width - lastLayoutSize.width) > 1 || abs(size.height - lastLayoutSize.height) > 1 || lastLayoutCategory != cat

        if crossedThreshold || movedSignificantly {
            lastLayoutSize = size
            lastLayoutCategory = cat
            let wasLarge = isLargeSymbolLayout
            isLargeSymbolLayout = isLarge

            let targetCols = size.width >= 580 ? 6 : 4
            if targetCols != lastOpCols {
                rebuildOpGrid(columns: targetCols)
            }

            let scale = max(1, traitCollection.displayScale > 0 ? traitCollection.displayScale : 2)
            symbolLayout.minimumInteritemSpacing = 6
            symbolLayout.minimumLineSpacing = 6
            symbolLayout.sectionInset = .zero
            if isLarge {
                symbolCollectionView.isScrollEnabled = false
                symbolCollectionView.alwaysBounceHorizontal = false
                symbolLayout.scrollDirection = .vertical
                let availW = max(200, size.width - 28)
                let itemW = floor(((availW - 8 * 6) / 9.0) * scale) / scale
                symbolLayout.itemSize = CGSize(width: max(28, itemW), height: 30)
                symbolHeightConstraint.constant = 138 // 4*30 + 3*6
                symbolFadeView.isHidden = true
            } else {
                symbolCollectionView.isScrollEnabled = true
                symbolCollectionView.alwaysBounceHorizontal = true
                symbolLayout.scrollDirection = .horizontal
                symbolLayout.itemSize = CGSize(width: 56, height: 30)
                symbolHeightConstraint.constant = 66 // 2*30 + 6
                updateCompactFadeVisibility()
            }
            if wasLarge != isLarge {
                symbolCollectionView.reloadData()
                symbolCollectionView.setContentOffset(.zero, animated: false)
            }
            symbolLayout.invalidateLayout()
        }

        symbolFadeView.updateColor()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            updateOpButtonHighlights()
            symbolFadeView.updateColor()
            if let latex = lastResultLatex {
                renderKaTeX(latex)
            }
        }
    }

    // MARK: - Symbol Collection (UICollectionView)

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        activeSymbols.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: MathSymbolCell.reuseID, for: indexPath) as! MathSymbolCell
        cell.configure(activeSymbols[indexPath.item])
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        applySymbolItem(activeSymbols[indexPath.item])
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === symbolCollectionView {
            updateCompactFadeVisibility()
        }
    }

    private func updateCompactFadeVisibility() {
        guard !(isLargeSymbolLayout ?? false) else {
            symbolFadeView.isHidden = true
            return
        }
        let maxOffset = symbolCollectionView.contentSize.width - symbolCollectionView.bounds.width
        symbolFadeView.isHidden = maxOffset <= 1 || symbolCollectionView.contentOffset.x >= maxOffset - 1
    }

    private func applySymbolItem(_ item: SFMathSymbolItem) {
        // Respect active IME marked composition (never truncate or commit mid-composition).
        guard inputField.markedTextRange == nil else { return }
        switch item.action {
        case .runOp(let op):
            activeOpCode = op
            updateOpButtonHighlights()
            runCalc(op: op, autoPlot: true)
        case .insert(let template, let cursorOffset):
            clearResult()
            guard let range = inputField.selectedTextRange else {
                inputField.text = (inputField.text ?? "") + template
                return
            }
            let start = range.start
            inputField.replace(range, withText: template)
            if let pos = inputField.position(from: start, offset: cursorOffset) {
                inputField.selectedTextRange = inputField.textRange(from: pos, to: pos)
            }
        case .wrap(let prefix, let suffix, let emptyOffset):
            clearResult()
            guard let range = inputField.selectedTextRange else {
                inputField.text = (inputField.text ?? "") + prefix + suffix
                return
            }
            let selected = inputField.text(in: range) ?? ""
            let start = range.start
            let replacement = prefix + selected + suffix
            inputField.replace(range, withText: replacement)
            let offset = selected.isEmpty ? emptyOffset : replacement.utf16.count
            if let pos = inputField.position(from: start, offset: offset) {
                inputField.selectedTextRange = inputField.textRange(from: pos, to: pos)
            }
        }
        if !item.engineSupported, let note = item.unsupportedNote {
            opBadgeLabel.text = "输入提示"
            outputLabel.textColor = .secondaryLabel
            outputLabel.text = note
            resultWebView.alpha = 0
            outputLabel.isHidden = false
        }
    }

    // MARK: - Composite Result + Elastic Graph Card

    private func buildCompositeResultCard() {
        resultCard.backgroundColor = SFDesignTokens.surfaceElevated
        resultCard.layer.cornerRadius = 12
        resultCard.layer.cornerCurve = .continuous
        resultCard.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(resultCard, color: UIColor.separator, width: resultCard.layer.borderWidth)
        resultCard.clipsToBounds = true
        resultCard.setContentHuggingPriority(.defaultLow, for: .vertical)
        resultCard.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        resultTopBox.translatesAutoresizingMaskIntoConstraints = false
        resultDivider.translatesAutoresizingMaskIntoConstraints = false
        resultDivider.backgroundColor = UIColor.separator.withAlphaComponent(0.55)
        graphView.translatesAutoresizingMaskIntoConstraints = false
        graphView.layer.cornerRadius = 0
        graphView.setContentHuggingPriority(.defaultLow, for: .vertical)
        graphView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        opBadgeLabel.text = "求导"
        opBadgeLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        opBadgeLabel.textColor = .secondaryLabel
        opBadgeLabel.translatesAutoresizingMaskIntoConstraints = false

        copyResultBtn.setImage(
            UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)),
            for: .normal
        )
        copyResultBtn.tintColor = .secondaryLabel
        copyResultBtn.accessibilityLabel = "复制 LaTeX 结果"
        SFDesignTokens.applyIconInteraction(to: copyResultBtn, tooltip: "点按复制 LaTeX，长按复制纯文本")
        copyResultBtn.translatesAutoresizingMaskIntoConstraints = false
        copyResultBtn.addAction(UIAction { [weak self] _ in self?.copyResult(asLatex: true) }, for: .touchUpInside)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleCopyLongPress(_:)))
        copyResultBtn.addGestureRecognizer(longPress)

        resultWebView.isOpaque = false
        resultWebView.backgroundColor = .clear
        resultWebView.scrollView.backgroundColor = .clear
        resultWebView.scrollView.isScrollEnabled = false
        resultWebView.isHidden = false
        resultWebView.alpha = 0
        resultWebView.translatesAutoresizingMaskIntoConstraints = false

        outputLabel.numberOfLines = 0
        outputLabel.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
        outputLabel.textColor = .label
        outputLabel.accessibilityLabel = "计算结果"
        outputLabel.text = "f'(x) = 3x^2 - 3"
        outputLabel.setContentHuggingPriority(.required, for: .vertical)
        outputLabel.translatesAutoresizingMaskIntoConstraints = false

        resultTopBox.addSubview(opBadgeLabel)
        resultTopBox.addSubview(copyResultBtn)
        resultTopBox.addSubview(outputLabel)
        resultTopBox.addSubview(resultWebView)

        resultCard.addSubview(resultTopBox)
        resultCard.addSubview(resultDivider)
        resultCard.addSubview(graphView)

        resultTopBox.setContentHuggingPriority(.required, for: .vertical)
        resultTopBox.setContentCompressionResistancePriority(.required, for: .vertical)
        let topPrefH = resultTopBox.heightAnchor.constraint(equalToConstant: 84)
        topPrefH.priority = UILayoutPriority(740)

        let graphMinH = graphView.heightAnchor.constraint(greaterThanOrEqualToConstant: 210)
        graphMinH.priority = .required

        NSLayoutConstraint.activate([
            resultTopBox.topAnchor.constraint(equalTo: resultCard.topAnchor),
            resultTopBox.leadingAnchor.constraint(equalTo: resultCard.leadingAnchor),
            resultTopBox.trailingAnchor.constraint(equalTo: resultCard.trailingAnchor),
            resultTopBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 84),
            topPrefH,

            opBadgeLabel.topAnchor.constraint(equalTo: resultTopBox.topAnchor, constant: 8),
            opBadgeLabel.leadingAnchor.constraint(equalTo: resultTopBox.leadingAnchor, constant: 10),

            copyResultBtn.topAnchor.constraint(equalTo: resultTopBox.topAnchor, constant: 2),
            copyResultBtn.trailingAnchor.constraint(equalTo: resultTopBox.trailingAnchor, constant: -2),
            copyResultBtn.widthAnchor.constraint(equalToConstant: 32),
            copyResultBtn.heightAnchor.constraint(equalToConstant: 32),

            outputLabel.topAnchor.constraint(equalTo: opBadgeLabel.bottomAnchor, constant: 4),
            outputLabel.leadingAnchor.constraint(equalTo: resultTopBox.leadingAnchor, constant: 10),
            outputLabel.trailingAnchor.constraint(equalTo: resultTopBox.trailingAnchor, constant: -10),
            outputLabel.bottomAnchor.constraint(lessThanOrEqualTo: resultTopBox.bottomAnchor, constant: -8),

            resultWebView.topAnchor.constraint(equalTo: opBadgeLabel.bottomAnchor, constant: 2),
            resultWebView.leadingAnchor.constraint(equalTo: resultTopBox.leadingAnchor, constant: 6),
            resultWebView.trailingAnchor.constraint(equalTo: resultTopBox.trailingAnchor, constant: -6),
            resultWebView.bottomAnchor.constraint(equalTo: resultTopBox.bottomAnchor, constant: -6),
            resultWebView.heightAnchor.constraint(greaterThanOrEqualToConstant: 54),

            resultDivider.topAnchor.constraint(equalTo: resultTopBox.bottomAnchor),
            resultDivider.leadingAnchor.constraint(equalTo: resultCard.leadingAnchor),
            resultDivider.trailingAnchor.constraint(equalTo: resultCard.trailingAnchor),
            resultDivider.heightAnchor.constraint(equalToConstant: 0.5),

            graphView.topAnchor.constraint(equalTo: resultDivider.bottomAnchor),
            graphView.leadingAnchor.constraint(equalTo: resultCard.leadingAnchor),
            graphView.trailingAnchor.constraint(equalTo: resultCard.trailingAnchor),
            graphView.bottomAnchor.constraint(equalTo: resultCard.bottomAnchor),
            graphMinH
        ])
    }

    private func buildFooterBar() {
        footerBar.translatesAutoresizingMaskIntoConstraints = false
        footerBar.backgroundColor = SFDesignTokens.formBackground

        let sep = UIView()
        sep.backgroundColor = SFDesignTokens.hairlineBorder
        sep.translatesAutoresizingMaskIntoConstraints = false
        footerBar.addSubview(sep)

        let insertFormulaBtn = makeCapsuleButton(title: "插入公式", primary: false) { [weak self] in
            guard let self else { return }
            let expr = (self.lastResultLatex?.isEmpty == false ? self.lastResultLatex : self.lastResultText) ?? self.inputField.text ?? ""
            guard !expr.isEmpty else { return }
            self.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 120, y: 220, width: 380, height: 68), latex: expr, fontSize: 32))
            if !self.isEmbedded { self.dismiss(animated: true) }
        }
        let ggbBtn = makeCapsuleButton(title: "送到 GeoGebra", primary: false) { [weak self] in
            guard let self else { return }
            let expr = self.inputField.text ?? ""
            let cmd: String
            switch RustMathBridge.latexToGeoGebra(expr) {
            case .success(let c) where !c.isEmpty: cmd = c
            default: cmd = "f(x)=\(expr)"
            }
            let callback = self.onSendToGeoGebra
            if self.isEmbedded {
                callback?(cmd)
            } else {
                self.dismiss(animated: true) { callback?(cmd) }
            }
        }
        let insertGraphBtn = makeCapsuleButton(title: "插入图像卡", primary: true) { [weak self] in
            guard let self else { return }
            if self.graphView.expressions.isEmpty { self.performPlotOperation() }
            guard !self.graphView.expressions.isEmpty else { return }
            self.onInsertGraphCard?(self.graphView.makeCard(worldRect: CGRect(x: 140, y: 260, width: 380, height: 240)))
            if !self.isEmbedded { self.dismiss(animated: true) }
        }

        let row = footerActions
        [insertFormulaBtn, ggbBtn, insertGraphBtn].forEach(row.addArrangedSubview)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        footerBar.addSubview(row)

        NSLayoutConstraint.activate([
            sep.topAnchor.constraint(equalTo: footerBar.topAnchor),
            sep.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 0.5),

            row.topAnchor.constraint(equalTo: footerBar.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: footerBar.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -14)
        ])
    }

    private func makeCapsuleButton(title: String, primary: Bool, action: @escaping () -> Void) -> UIButton {
        let b = SFDesignTokens.button()
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 11)
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        if primary {
            cfg.baseBackgroundColor = SFDesignTokens.actionFill
            cfg.baseForegroundColor = SFDesignTokens.onActionFill
        } else {
            cfg.baseBackgroundColor = SFDesignTokens.surfaceElevated
            cfg.baseForegroundColor = .label
            cfg.background.strokeColor = .separator
            cfg.background.strokeWidth = 0.5
        }
        b.configuration = cfg
        b.titleLabel?.numberOfLines = 1
        b.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    private func styleRecessedField(_ field: UITextField, prefix: String, height: CGFloat) {
        field.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.tertiarySystemFill
                : UIColor(red: 0xEF / 255.0, green: 0xF1 / 255.0, blue: 0xF3 / 255.0, alpha: 1.0)
        }
        field.layer.cornerRadius = 10
        field.layer.cornerCurve = .continuous
        field.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(field, color: UIColor.separator, width: field.layer.borderWidth)
        field.borderStyle = .none
        field.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
        let prefixLabel = UILabel()
        prefixLabel.text = prefix
        prefixLabel.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        prefixLabel.textColor = .secondaryLabel
        prefixLabel.sizeToFit()
        field.leftView = prefixLabel
        field.leftViewMode = .always
        field.heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    private func buildOpButtonsPool() {
        opButtons.removeAll()
        for (label, op) in allOps {
            let btn = SFDesignTokens.button()
            btn.setTitle(label, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .semibold)
            btn.titleLabel?.numberOfLines = 1
            btn.titleLabel?.adjustsFontSizeToFitWidth = true
            btn.titleLabel?.minimumScaleFactor = 0.8
            btn.layer.cornerRadius = 9
            btn.layer.cornerCurve = .continuous
            btn.layer.borderWidth = 0.5
            btn.heightAnchor.constraint(equalToConstant: 32).isActive = true
            btn.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.activeOpCode = op
                self.updateOpButtonHighlights()
                if op == -1 {
                    self.performPlotOperation()
                } else {
                    self.runCalc(op: op, autoPlot: true)
                }
            }, for: .touchUpInside)
            opButtons.append((op, btn))
        }
        updateOpButtonHighlights()
    }

    private func rebuildOpGrid(columns: Int) {
        lastOpCols = columns
        for row in opGridStack.arrangedSubviews {
            opGridStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        var idx = 0
        while idx < opButtons.count {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 6
            row.distribution = .fillEqually
            for c in 0..<columns {
                if idx + c < opButtons.count {
                    row.addArrangedSubview(opButtons[idx + c].1)
                } else {
                    row.addArrangedSubview(UIView())
                }
            }
            opGridStack.addArrangedSubview(row)
            idx += columns
        }
    }

    private func updateOpButtonHighlights() {
        let activeBg = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? SFDesignTokens.brandAccent.withAlphaComponent(0.24)
                : UIColor(red: 0xE8 / 255.0, green: 0xEF / 255.0, blue: 0xFA / 255.0, alpha: 1.0)
        }
        for (op, btn) in opButtons {
            let active = (op == activeOpCode)
            btn.backgroundColor = active ? activeBg : SFDesignTokens.surfaceElevated
            btn.setTitleColor(active ? SFDesignTokens.brandAccent : .label, for: .normal)
            btn.layer.borderColor = (active ? SFDesignTokens.brandAccent.withAlphaComponent(0.5) : UIColor.separator)
                .resolvedColor(with: traitCollection).cgColor
        }
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    @objc private func handleCopyLongPress(_ gr: UILongPressGestureRecognizer) {
        guard gr.state == .began else { return }
        copyResult(asLatex: false)
    }

    private func copyResult(asLatex: Bool) {
        let text = asLatex ? (lastResultLatex ?? lastResultText) : lastResultText
        guard let text, !text.isEmpty else { return }
        UIPasteboard.general.string = text
        opBadgeLabel.text = asLatex ? "已复制 LaTeX" : "已复制纯文本"
    }

    private func performPlotOperation() {
        let exprs = plotExpressions()
        guard !exprs.isEmpty else { showError("请输入有效函数"); return }
        activeOpCode = -1
        updateOpButtonHighlights()
        opBadgeLabel.text = "绘函数"
        let labels = GraphViewportView.labels(for: exprs)
        let latexList = GraphViewportView.labels(for: exprs.map { toLatex($0) })
        let displayLatex = latexList.joined(separator: ",\\quad ")
        lastResultText = exprs.joined(separator: "; ")
        lastResultLatex = displayLatex
        outputLabel.textColor = .label
        outputLabel.text = labels.joined(separator: "; ")
        renderKaTeX(displayLatex)
        graphView.curveLabels = labels
        graphView.curveLatexLabels = latexList
        graphView.dashedCurveIndices = []
        graphView.shadedIntegralRange = nil
        graphView.expressions = exprs
    }

    private func clearResult() {
        renderID = UUID()
        lastResultText = nil
        lastResultLatex = nil
        resultWebView.alpha = 0
        outputLabel.isHidden = false
        outputLabel.text = nil
        opBadgeLabel.text = nil
        graphView.expressions = []
        graphView.curveLabels = []
        graphView.curveLatexLabels = []
        graphView.dashedCurveIndices = []
        graphView.shadedIntegralRange = nil
    }

    private func showError(_ message: String) {
        clearResult()
        outputLabel.textColor = .systemRed
        outputLabel.text = message
    }

    private func expression() -> String? {
        var expr = (inputField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else { showError("请输入表达式"); return nil }
        if let unsupported = SFMathSymbolItem.firstUnsupportedToken(in: expr) {
            showError(unsupported.unsupportedNote ?? "当前引擎暂不支持符号「\(unsupported.title)」")
            return nil
        }
        if angleSeg.selectedSegmentIndex == 1 {
            if case .success(let converted) = RustMathBridge.calculate(expr, op: 10) {
                expr = converted
            } else {
                showError("错误：无法转换角度表达式")
                return nil
            }
        }
        return expr
    }

    private func plotExpressions() -> [String] {
        let raw = inputField.text ?? ""
        let parts = raw.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var out: [String] = []
        for p in parts.prefix(4) {
            guard SFMathSymbolItem.firstUnsupportedToken(in: p) == nil else { return [] }
            if angleSeg.selectedSegmentIndex == 1 {
                guard case .success(let converted) = RustMathBridge.calculate(p, op: 10) else { return [] }
                out.append(converted)
            } else {
                out.append(p)
            }
        }
        return out
    }

    private func opTitle(for op: Int32) -> String {
        switch op {
        case 0: return "化简"
        case 1: return "数值"
        case 2: return "展开"
        case 3: return "求导"
        case 4: return "二阶导"
        case 5: return "零点"
        case 6: return "定积分"
        case 7: return "LaTeX"
        case 8: return "原函数"
        case 9: return "切线(a)"
        case 11: return "极值"
        default: return "结果"
        }
    }

    private func toLatex(_ expr: String) -> String {
        if case .success(let tex) = RustMathBridge.calculate(expr, op: 7), !tex.isEmpty {
            return tex
        }
        return expr
    }

    private func normalizeResultLatex(_ raw: String) -> String {
        let sanitized = SFLatexSanitizer.sanitize(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitized.isEmpty else { return "" }
        // Wrap contiguous CJK runs in `\text{...}` when outside an existing `\text{`.
        if sanitized.range(of: "\\text{") != nil { return sanitized }
        var out = ""
        var cjkBuf = ""
        func flushCJK() {
            if !cjkBuf.isEmpty {
                out += "\\text{\(cjkBuf)}"
                cjkBuf.removeAll(keepingCapacity: true)
            }
        }
        for scalar in sanitized.unicodeScalars {
            let v = scalar.value
            let isCJK = (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x3000...0x303F).contains(v) || (0xFF00...0xFFEF).contains(v)
            if isCJK {
                cjkBuf.unicodeScalars.append(scalar)
            } else {
                flushCJK()
                out.unicodeScalars.append(scalar)
            }
        }
        flushCJK()
        return out
    }

    public func runCalc(op: Int32, autoPlot: Bool = false) {
        guard let expr = expression(), !expr.isEmpty else { return }
        activeOpCode = op
        updateOpButtonHighlights()
        opBadgeLabel.text = opTitle(for: op)
        let needsInterval = [5, 6, 11].contains(op)
        let needsPoint = needsInterval || op == 1 || op == 9
        let a = needsPoint ? Double((paramAField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) : 0
        let b = needsInterval ? Double((paramBField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) : 0
        guard let a, let b, a.isFinite, b.isFinite else {
            showError(needsInterval ? "请输入有效的区间端点 a、b" : "请输入有效的参数 a")
            return
        }

        switch RustMathBridge.calculate(expr, op: op, a: a, b: b) {
        case .success(let val):
            lastResultText = val
            let exprTex = toLatex(expr)
            let trimmedVal = val.trimmingCharacters(in: .whitespacesAndNewlines)
            let valTex: String
            if trimmedVal.isEmpty && op == 5 {
                valTex = "\\text{区间内无零点}"
            } else if trimmedVal.isEmpty && op == 11 {
                valTex = "\\text{区间内无极值}"
            } else if (op == 5 || op == 11) && trimmedVal.contains(",") {
                valTex = trimmedVal
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .joined(separator: ",\\; ")
            } else {
                valTex = (op == 7) ? val : toLatex(val)
            }
            let displayLatex: String
            switch op {
            case 3: displayLatex = "f'(x) = \(valTex)"
            case 4: displayLatex = "f''(x) = \(valTex)"
            case 6: displayLatex = "\\int_{\(paramAField.text ?? "0")}^{\(paramBField.text ?? "2")}\\left(\(exprTex)\\right)\\,dx = \(valTex)"
            case 8: displayLatex = "F(x) = \(valTex) + C"
            case 9: displayLatex = "y = \(valTex)"
            default: displayLatex = valTex
            }
            lastResultLatex = displayLatex
            outputLabel.textColor = .label
            outputLabel.text = trimmedVal.isEmpty && op == 5 ? "区间内无零点"
                : (trimmedVal.isEmpty && op == 11 ? "区间内无极值" : "= \(val)")
            renderKaTeX(displayLatex)

            if autoPlot {
                if [3, 4, 8, 9].contains(op) {
                    let secondLabel: String
                    let secondLatex: String
                    switch op {
                    case 3:
                        secondLabel = "f'(x) = \(val)"
                        secondLatex = "f'(x) = \(valTex)"
                    case 4:
                        secondLabel = "f''(x) = \(val)"
                        secondLatex = "f''(x) = \(valTex)"
                    case 8:
                        secondLabel = "F(x) = \(val)"
                        secondLatex = "F(x) = \(valTex)"
                    default:
                        secondLabel = "切线: \(val)"
                        secondLatex = "\\text{切线: } y = \(valTex)"
                    }
                    graphView.shadedIntegralRange = nil
                    graphView.dashedCurveIndices = [1]
                    graphView.curveLabels = ["f(x) = \(expr)", secondLabel]
                    graphView.curveLatexLabels = ["f(x) = \(exprTex)", secondLatex]
                    graphView.expressions = [expr, val]
                } else if op == 6 {
                    graphView.dashedCurveIndices = []
                    graphView.curveLabels = ["f(x) = \(expr)"]
                    graphView.curveLatexLabels = ["f(x) = \(exprTex)"]
                    graphView.expressions = [expr]
                    graphView.shadedIntegralRange = (expression: expr, a: a, b: b)
                } else {
                    let list = plotExpressions()
                    graphView.dashedCurveIndices = []
                    graphView.shadedIntegralRange = nil
                    graphView.curveLabels = GraphViewportView.labels(for: list)
                    graphView.curveLatexLabels = GraphViewportView.labels(for: list.map { toLatex($0) })
                    graphView.expressions = list
                }
            }
        case .failure(let err):
            showError("错误: \(err)")
        }
    }

    private func renderKaTeX(_ latex: String) {
        let requestID = UUID()
        renderID = requestID
        resultWebView.alpha = 0
        outputLabel.isHidden = false
        guard webReady else { return }
        let normalized = normalizeResultLatex(latex)
        let isDark = traitCollection.userInterfaceStyle == .dark
        let color = isDark ? "#f1f5f9" : "#1d273b"
        let script = """
        if (typeof window.__sfRenderKaTeX === 'function') {
          return await window.__sfRenderKaTeX(latex, 18, color, true, false);
        }
        return { ok: false };
        """
        resultWebView.callAsyncJavaScript(script, arguments: ["latex": normalized, "color": color], in: nil, in: .page) { [weak self] result in
            guard let self, self.renderID == requestID else { return }
            if case .success(let raw) = result,
               let dict = raw as? [String: Any],
               let w = (dict["width"] as? NSNumber)?.doubleValue,
               let h = (dict["height"] as? NSNumber)?.doubleValue,
               w > 0, h > 0 {
                self.resultWebView.alpha = 1
                self.outputLabel.isHidden = true
            } else {
                self.resultWebView.alpha = 0
                self.outputLabel.isHidden = false
            }
        }
    }

    private var lastRecovery = -Double.infinity

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        renderID = UUID()
        webReady = false
        resultWebView.alpha = 0
        outputLabel.isHidden = false
        let now = CACurrentMediaTime()
        guard now - lastRecovery > 10,
              let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") else {
            outputLabel.isHidden = false
            return
        }
        lastRecovery = now
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webReady = true
        webView.evaluateJavaScript("document.body.classList.add('preview');", completionHandler: nil)
        if let latex = lastResultLatex {
            renderKaTeX(latex)
        }
    }
}
