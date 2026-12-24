import UIKit
import WebKit
import SFModel
import SFMath
import SFUIKitDesign

/// Lightweight pure UIKit 2D function graph plotter rendered via Core Graphics.
/// Supports axis tick labels, dashed comparison curves (derivative / tangent / antiderivative),
/// and shaded definite integral regions `[a, b]`.
public final class GraphViewportView: UIView {
    private struct SampleCacheKey: Equatable {
        let expressions: [String]
        let xMin: Double
        let xMax: Double
        let steps: Int
    }

    private struct IntegralCacheKey: Equatable {
        let expression: String
        let a: Double
        let b: Double
    }

    public var expressions: [String] = ["x^3 - 3*x"] {
        didSet {
            if expressions != oldValue {
                invalidateCache()
                setNeedsDisplay()
            }
        }
    }
    public var dashedCurveIndices: Set<Int> = [] {
        didSet {
            if dashedCurveIndices != oldValue { setNeedsDisplay() }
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
        didSet { if yMin != oldValue { setNeedsDisplay() } }
    }
    public var yMax: Double = 5 {
        didSet { if yMax != oldValue { setNeedsDisplay() } }
    }

    private var cacheKey: SampleCacheKey?
    private var cachedCurves: [[CGPoint?]] = []
    private var integralCacheKey: IntegralCacheKey?
    private var cachedIntegralPts: [CGPoint] = []

    private func invalidateCache() {
        cacheKey = nil
        cachedCurves.removeAll()
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = SFDesignTokens.surfaceElevated
        layer.cornerRadius = SFDesignTokens.cornerCard
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        isAccessibilityElement = true
        accessibilityLabel = "函数图像预览"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            setNeedsDisplay()
        }
    }

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(),
              rect.width > 10, rect.height > 10,
              xMax > xMin, yMax > yMin else { return }
        ctx.setFillColor((backgroundColor ?? .white).resolvedColor(with: traitCollection).cgColor)
        ctx.fill(rect)

        let toX: (Double) -> CGFloat = { x in CGFloat((x - self.xMin) / (self.xMax - self.xMin)) * rect.width }
        let toY: (Double) -> CGFloat = { y in rect.height - CGFloat((y - self.yMin) / (self.yMax - self.yMin)) * rect.height }

        // Grid lines
        ctx.setStrokeColor(UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(0.75)
        let xStart = Int(ceil(xMin))
        let xEnd = Int(floor(xMax))
        if xStart <= xEnd {
            for ix in xStart...xEnd {
                let px = toX(Double(ix))
                ctx.move(to: CGPoint(x: px, y: 0))
                ctx.addLine(to: CGPoint(x: px, y: rect.height))
            }
        }
        let yStart = Int(ceil(yMin))
        let yEnd = Int(floor(yMax))
        if yStart <= yEnd {
            for iy in yStart...yEnd {
                let py = toY(Double(iy))
                ctx.move(to: CGPoint(x: 0, y: py))
                ctx.addLine(to: CGPoint(x: rect.width, y: py))
            }
        }
        ctx.strokePath()

        // Optional shaded definite integral region under curve over [a, b]
        if let integral = shadedIntegralRange {
            let lo = min(integral.a, integral.b)
            let hi = max(integral.a, integral.b)
            if hi - lo > 1e-6 {
                let key = IntegralCacheKey(expression: integral.expression, a: lo, b: hi)
                if integralCacheKey != key {
                    let count = 64
                    var pts: [CGPoint] = []
                    pts.reserveCapacity(count + 1)
                    for i in 0...count {
                        let x = lo + (hi - lo) * Double(i) / Double(count)
                        if case .success(let valStr) = RustMathBridge.calculate(integral.expression, op: 1, a: x),
                           let y = Double(valStr.trimmingCharacters(in: .whitespacesAndNewlines)),
                           y.isFinite, abs(y) < 1e4 {
                            pts.append(CGPoint(x: CGFloat(x), y: CGFloat(y)))
                        }
                    }
                    integralCacheKey = key
                    cachedIntegralPts = pts
                }
                if cachedIntegralPts.count >= 2 {
                    let y0 = toY(0)
                    ctx.saveGState()
                    ctx.setFillColor(SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).withAlphaComponent(0.22).cgColor)
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: toX(Double(cachedIntegralPts[0].x)), y: y0))
                    for wp in cachedIntegralPts {
                        ctx.addLine(to: CGPoint(x: toX(Double(wp.x)), y: toY(Double(wp.y))))
                    }
                    ctx.addLine(to: CGPoint(x: toX(Double(cachedIntegralPts.last!.x)), y: y0))
                    ctx.closePath()
                    ctx.fillPath()
                    ctx.restoreGState()
                }
            }
        }

        // Axes
        ctx.setStrokeColor(UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1.25)
        let hasXAxis = yMin <= 0 && yMax >= 0
        let hasYAxis = xMin <= 0 && xMax >= 0
        let x0 = toX(0)
        let y0 = toY(0)
        if hasYAxis {
            ctx.move(to: CGPoint(x: x0, y: 0))
            ctx.addLine(to: CGPoint(x: x0, y: rect.height))
        }
        if hasXAxis {
            ctx.move(to: CGPoint(x: 0, y: y0))
            ctx.addLine(to: CGPoint(x: rect.width, y: y0))
        }
        ctx.strokePath()

        // Lightweight origin & integer tick labels
        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
            .foregroundColor: UIColor.tertiaryLabel.resolvedColor(with: traitCollection)
        ]
        if hasXAxis && hasYAxis {
            ("0" as NSString).draw(at: CGPoint(x: min(rect.width - 10, max(2, x0 + 3)), y: min(rect.height - 12, max(2, y0 + 2))), withAttributes: tickAttrs)
        }
        if hasXAxis && xStart <= xEnd {
            let step = max(1, Int(ceil(Double(xEnd - xStart) / 5.0)))
            for ix in stride(from: xStart, through: xEnd, by: step) where ix != 0 {
                let px = toX(Double(ix))
                if px < 10 || px > rect.width - 16 { continue }
                let s = "\(ix)" as NSString
                s.draw(at: CGPoint(x: px - 4, y: min(rect.height - 12, max(2, y0 + 2))), withAttributes: tickAttrs)
            }
        }
        if hasYAxis && yStart <= yEnd {
            let step = max(1, Int(ceil(Double(yEnd - yStart) / 4.0)))
            for iy in stride(from: yStart, through: yEnd, by: step) where iy != 0 {
                let py = toY(Double(iy))
                if py < 8 || py > rect.height - 14 { continue }
                let s = "\(iy)" as NSString
                s.draw(at: CGPoint(x: min(rect.width - 18, max(2, x0 + 3)), y: py - 5), withAttributes: tickAttrs)
            }
        }

        // Plot sampled curve(s) via Rust evaluator (`op = 1`, substitute x) with caching
        let colors: [UIColor] = [.systemBlue, .systemRed, .systemGreen, .systemOrange]
        let steps = min(140, max(48, Int(rect.width / 2.5)))
        let key = SampleCacheKey(expressions: Array(expressions.prefix(4)), xMin: xMin, xMax: xMax, steps: steps)
        if cacheKey != key {
            var sampled: [[CGPoint?]] = []
            for rawExpr in key.expressions {
                let expr = rawExpr.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !expr.isEmpty else {
                    sampled.append([])
                    continue
                }
                var pts: [CGPoint?] = []
                pts.reserveCapacity(steps + 1)
                for i in 0...steps {
                    let x = xMin + (xMax - xMin) * Double(i) / Double(steps)
                    guard case .success(let valStr) = RustMathBridge.calculate(expr, op: 1, a: x),
                          let y = Double(valStr.trimmingCharacters(in: .whitespacesAndNewlines)),
                          y.isFinite, abs(y) < 1e4 else {
                        pts.append(nil)
                        continue
                    }
                    pts.append(CGPoint(x: CGFloat(x), y: CGFloat(y)))
                }
                sampled.append(pts)
            }
            cacheKey = key
            cachedCurves = sampled
        }

        for (ci, pts) in cachedCurves.enumerated() where !pts.isEmpty {
            ctx.saveGState()
            ctx.setStrokeColor(colors[ci % colors.count].resolvedColor(with: traitCollection).cgColor)
            ctx.setLineWidth(dashedCurveIndices.contains(ci) ? 1.9 : 2.2)
            if dashedCurveIndices.contains(ci) {
                ctx.setLineDash(phase: 0, lengths: [6, 4])
            }
            var started = false
            for worldPt in pts {
                guard let worldPt else {
                    started = false
                    continue
                }
                let pt = CGPoint(x: toX(Double(worldPt.x)), y: toY(Double(worldPt.y)))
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
    }
}

/// Compact single-screen Math Workbench backed by Rust `sf-math`, offline KaTeX result rendering,
/// and dual-curve / shaded-integral live graph preview (100% pure UIKit).
public final class CalculatorPanelViewController: UIViewController, WKNavigationDelegate {
    private let inputField = UITextField()
    private let paramAField = UITextField()
    private let paramBField = UITextField()
    private let angleSeg = UISegmentedControl(items: ["RAD", "DEG"])
    private let opGroupSeg = UISegmentedControl(items: ["代数", "微积分", "图像"])
    private let opButtonsRow = UIStackView()
    private var activeOpCode: Int32 = 3

    private let resultCard = UIView()
    private let resultLeftBox = UIView()
    private let opBadgeLabel = UILabel()
    private let copyResultBtn = UIButton(type: .system)
    private let resultWebView: WKWebView
    private let outputLabel = UILabel()
    private let resultDivider = UIView()
    private let graphView = GraphViewportView()

    private var webReady = false
    private var pendingLatex: String?
    private var lastResultText: String?
    private var lastResultLatex: String?
    private var resultCardIsWide: Bool?
    private var wideConstraints: [NSLayoutConstraint] = []
    private var narrowConstraints: [NSLayoutConstraint] = []
    private var opButtons: [(Int32, UIButton)] = []

    public var isEmbedded: Bool = false
    public var initialExpression: String?
    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onInsertGraphCard: ((SFGraphCard) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?

    public var graphViewForTesting: GraphViewportView { graphView }
    public var opGroupControlForTesting: UISegmentedControl { opGroupSeg }
    public var lastResultLatexForTesting: String? { lastResultLatex }

    private let opGroups: [[(String, Int32)]] = [
        [("化简", 0), ("展开", 2), ("数值", 1), ("LaTeX", 7)],
        [("求导", 3), ("二阶导", 4), ("原函数", 8), ("定积分", 6)],
        [("绘函数", -1), ("零点", 5), ("极值", 11), ("切线(a)", 9)]
    ]

    public override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        self.resultWebView = WKWebView(frame: .zero, configuration: config)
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

        // 1. Recessed semantic expression input (38 pt, #EFF1F3, 10 pt continuous)
        inputField.placeholder = "x^3 - 3*x"
        inputField.text = initialExpression?.isEmpty == false ? initialExpression : "x^3 - 3*x"
        styleRecessedField(inputField, prefix: " f(x) = ", height: 38)
        inputField.clearButtonMode = .whileEditing
        inputField.autocapitalizationType = .none
        inputField.autocorrectionType = .no
        inputField.font = .monospacedSystemFont(ofSize: 15, weight: .medium)
        inputField.accessibilityLabel = "数学表达式"
        inputField.inputAccessoryView = keyboardBar

        // 2. Quick symbol horizontal bar (28 pt)
        let symScroll = UIScrollView()
        symScroll.showsHorizontalScrollIndicator = false
        symScroll.translatesAutoresizingMaskIntoConstraints = false
        symScroll.heightAnchor.constraint(equalToConstant: 28).isActive = true
        let symStack = UIStackView()
        symStack.axis = .horizontal
        symStack.spacing = 6
        symStack.translatesAutoresizingMaskIntoConstraints = false
        for sym in ["x", "^", "()", "√", "π", "sin(", "cos(", "ln(", "e^"] {
            let chip = UIButton(type: .system)
            var cfg = UIButton.Configuration.filled()
            cfg.title = sym
            cfg.baseBackgroundColor = SFDesignTokens.surfaceSecondary
            cfg.baseForegroundColor = .label
            cfg.cornerStyle = .capsule
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
                return out
            }
            chip.configuration = cfg
            chip.heightAnchor.constraint(equalToConstant: 26).isActive = true
            chip.setContentCompressionResistancePriority(.required, for: .horizontal)
            chip.addAction(UIAction { [weak self] _ in self?.insertSymbol(sym) }, for: .touchUpInside)
            symStack.addArrangedSubview(chip)
        }
        symScroll.addSubview(symStack)
        NSLayoutConstraint.activate([
            symStack.topAnchor.constraint(equalTo: symScroll.contentLayoutGuide.topAnchor),
            symStack.bottomAnchor.constraint(equalTo: symScroll.contentLayoutGuide.bottomAnchor),
            symStack.leadingAnchor.constraint(equalTo: symScroll.contentLayoutGuide.leadingAnchor),
            symStack.trailingAnchor.constraint(equalTo: symScroll.contentLayoutGuide.trailingAnchor),
            symStack.centerYAnchor.constraint(equalTo: symScroll.frameLayoutGuide.centerYAnchor)
        ])

        // 3. Compact params row (34 pt)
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
        angleSeg.heightAnchor.constraint(equalToConstant: 34).isActive = true
        angleSeg.widthAnchor.constraint(equalToConstant: 96).isActive = true

        let paramRow = UIStackView(arrangedSubviews: [paramAField, paramBField, angleSeg])
        paramRow.axis = .horizontal
        paramRow.spacing = 8
        paramRow.distribution = .fill
        paramAField.widthAnchor.constraint(equalTo: paramBField.widthAnchor).isActive = true

        // 4. 3-group segmented ops (default 微积分 = 1) + 1 row of 4 buttons (34 pt)
        opGroupSeg.selectedSegmentIndex = 1
        opGroupSeg.heightAnchor.constraint(equalToConstant: 32).isActive = true
        opGroupSeg.addAction(UIAction { [weak self] _ in self?.rebuildOpButtons() }, for: .valueChanged)

        opButtonsRow.axis = .horizontal
        opButtonsRow.spacing = 6
        opButtonsRow.distribution = .fillEqually
        opButtonsRow.heightAnchor.constraint(equalToConstant: 34).isActive = true
        rebuildOpButtons()

        // 5. Composite Result + Graph Card (12 pt rounded white/dark surfaceElevated, 0.5 pt border)
        buildCompositeResultCard()

        // 6. Fixed bottom 3-action bar
        let footerRow = buildFooterActions()

        let contentStack = UIStackView(arrangedSubviews: [
            inputField,
            symScroll,
            paramRow,
            opGroupSeg,
            opButtonsRow,
            resultCard,
            footerRow
        ])
        contentStack.axis = .vertical
        contentStack.spacing = 10
        contentStack.setCustomSpacing(6, after: inputField)
        contentStack.setCustomSpacing(6, after: opGroupSeg)
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.addSubview(contentStack)
        view.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            contentStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 10),
            contentStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -10),
            contentStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 14),
            contentStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -14),
            contentStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -28)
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
        let wide = view.bounds.width >= 460
        if resultCardIsWide != wide {
            resultCardIsWide = wide
            NSLayoutConstraint.deactivate(wide ? narrowConstraints : wideConstraints)
            NSLayoutConstraint.activate(wide ? wideConstraints : narrowConstraints)
        }
        resultCard.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        inputField.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        paramAField.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        paramBField.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            updateOpButtonHighlights()
            if let latex = lastResultLatex {
                renderKaTeX(latex)
            }
        }
    }

    private func buildCompositeResultCard() {
        resultCard.backgroundColor = SFDesignTokens.surfaceElevated
        resultCard.layer.cornerRadius = 12
        resultCard.layer.cornerCurve = .continuous
        resultCard.layer.borderWidth = 0.5
        resultCard.layer.borderColor = UIColor.separator.cgColor
        resultCard.clipsToBounds = true

        resultLeftBox.translatesAutoresizingMaskIntoConstraints = false
        resultDivider.translatesAutoresizingMaskIntoConstraints = false
        resultDivider.backgroundColor = UIColor.separator.withAlphaComponent(0.55)
        graphView.translatesAutoresizingMaskIntoConstraints = false
        graphView.layer.cornerRadius = 0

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
        resultWebView.isHidden = true
        resultWebView.translatesAutoresizingMaskIntoConstraints = false

        outputLabel.numberOfLines = 0
        outputLabel.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
        outputLabel.textColor = .label
        outputLabel.accessibilityLabel = "计算结果"
        outputLabel.text = "f'(x) = 3x^2 - 3"
        outputLabel.translatesAutoresizingMaskIntoConstraints = false

        resultLeftBox.addSubview(opBadgeLabel)
        resultLeftBox.addSubview(copyResultBtn)
        resultLeftBox.addSubview(outputLabel)
        resultLeftBox.addSubview(resultWebView)

        resultCard.addSubview(resultLeftBox)
        resultCard.addSubview(resultDivider)
        resultCard.addSubview(graphView)

        NSLayoutConstraint.activate([
            opBadgeLabel.topAnchor.constraint(equalTo: resultLeftBox.topAnchor, constant: 8),
            opBadgeLabel.leadingAnchor.constraint(equalTo: resultLeftBox.leadingAnchor, constant: 10),

            copyResultBtn.topAnchor.constraint(equalTo: resultLeftBox.topAnchor, constant: 2),
            copyResultBtn.trailingAnchor.constraint(equalTo: resultLeftBox.trailingAnchor, constant: -2),
            copyResultBtn.widthAnchor.constraint(equalToConstant: 32),
            copyResultBtn.heightAnchor.constraint(equalToConstant: 32),

            outputLabel.topAnchor.constraint(equalTo: opBadgeLabel.bottomAnchor, constant: 6),
            outputLabel.leadingAnchor.constraint(equalTo: resultLeftBox.leadingAnchor, constant: 10),
            outputLabel.trailingAnchor.constraint(equalTo: resultLeftBox.trailingAnchor, constant: -10),
            outputLabel.bottomAnchor.constraint(lessThanOrEqualTo: resultLeftBox.bottomAnchor, constant: -8),

            resultWebView.topAnchor.constraint(equalTo: opBadgeLabel.bottomAnchor, constant: 2),
            resultWebView.leadingAnchor.constraint(equalTo: resultLeftBox.leadingAnchor, constant: 6),
            resultWebView.trailingAnchor.constraint(equalTo: resultLeftBox.trailingAnchor, constant: -6),
            resultWebView.bottomAnchor.constraint(equalTo: resultLeftBox.bottomAnchor, constant: -6)
        ])

        wideConstraints = [
            resultCard.heightAnchor.constraint(equalToConstant: 148),
            resultLeftBox.topAnchor.constraint(equalTo: resultCard.topAnchor),
            resultLeftBox.bottomAnchor.constraint(equalTo: resultCard.bottomAnchor),
            resultLeftBox.leadingAnchor.constraint(equalTo: resultCard.leadingAnchor),
            resultLeftBox.widthAnchor.constraint(equalTo: resultCard.widthAnchor, multiplier: 0.45),

            resultDivider.leadingAnchor.constraint(equalTo: resultLeftBox.trailingAnchor),
            resultDivider.topAnchor.constraint(equalTo: resultCard.topAnchor),
            resultDivider.bottomAnchor.constraint(equalTo: resultCard.bottomAnchor),
            resultDivider.widthAnchor.constraint(equalToConstant: 0.5),

            graphView.leadingAnchor.constraint(equalTo: resultDivider.trailingAnchor),
            graphView.trailingAnchor.constraint(equalTo: resultCard.trailingAnchor),
            graphView.topAnchor.constraint(equalTo: resultCard.topAnchor),
            graphView.bottomAnchor.constraint(equalTo: resultCard.bottomAnchor)
        ]
        narrowConstraints = [
            resultLeftBox.topAnchor.constraint(equalTo: resultCard.topAnchor),
            resultLeftBox.leadingAnchor.constraint(equalTo: resultCard.leadingAnchor),
            resultLeftBox.trailingAnchor.constraint(equalTo: resultCard.trailingAnchor),
            resultLeftBox.heightAnchor.constraint(equalToConstant: 96),

            resultDivider.topAnchor.constraint(equalTo: resultLeftBox.bottomAnchor),
            resultDivider.leadingAnchor.constraint(equalTo: resultCard.leadingAnchor),
            resultDivider.trailingAnchor.constraint(equalTo: resultCard.trailingAnchor),
            resultDivider.heightAnchor.constraint(equalToConstant: 0.5),

            graphView.topAnchor.constraint(equalTo: resultDivider.bottomAnchor),
            graphView.leadingAnchor.constraint(equalTo: resultCard.leadingAnchor),
            graphView.trailingAnchor.constraint(equalTo: resultCard.trailingAnchor),
            graphView.bottomAnchor.constraint(equalTo: resultCard.bottomAnchor),
            graphView.heightAnchor.constraint(equalToConstant: 132)
        ]
        NSLayoutConstraint.activate(wideConstraints)
        resultCardIsWide = true
    }

    private func buildFooterActions() -> UIView {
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
            let exprs = self.graphView.expressions.isEmpty ? self.plotExpressions() : self.graphView.expressions
            guard !exprs.isEmpty else { return }
            self.onInsertGraphCard?(SFGraphCard(worldRect: CGRect(x: 140, y: 260, width: 380, height: 240), title: exprs.joined(separator: "; "), expressions: exprs))
            if !self.isEmbedded { self.dismiss(animated: true) }
        }

        let row = UIStackView(arrangedSubviews: [insertFormulaBtn, ggbBtn, UIView(), insertGraphBtn])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.heightAnchor.constraint(equalToConstant: 38).isActive = true
        return row
    }

    private func makeCapsuleButton(title: String, primary: Bool, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        if primary {
            cfg.baseBackgroundColor = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? SFDesignTokens.brandAccent.resolvedColor(with: traits)
                    : UIColor(red: 0x1D / 255.0, green: 0x27 / 255.0, blue: 0x3B / 255.0, alpha: 1.0)
            }
            cfg.baseForegroundColor = .white
        } else {
            cfg.baseBackgroundColor = SFDesignTokens.surfaceElevated
            cfg.baseForegroundColor = .label
            cfg.background.strokeColor = .separator
            cfg.background.strokeWidth = 0.5
        }
        b.configuration = cfg
        b.titleLabel?.numberOfLines = 1
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        b.heightAnchor.constraint(equalToConstant: 36).isActive = true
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
        field.layer.borderColor = UIColor.separator.cgColor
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

    private func insertSymbol(_ sym: String) {
        guard let range = inputField.selectedTextRange else {
            inputField.text = (inputField.text ?? "") + sym
            return
        }
        inputField.replace(range, withText: sym)
        if sym == "()", let pos = inputField.position(from: range.start, offset: 1) {
            inputField.selectedTextRange = inputField.textRange(from: pos, to: pos)
        }
    }

    private func rebuildOpButtons() {
        opButtonsRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        opButtons.removeAll()
        let groupIdx = max(0, min(opGroups.count - 1, opGroupSeg.selectedSegmentIndex))
        for (label, op) in opGroups[groupIdx] {
            let btn = UIButton(type: .system)
            btn.setTitle(label, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
            btn.titleLabel?.numberOfLines = 1
            btn.layer.cornerRadius = 9
            btn.layer.cornerCurve = .continuous
            btn.layer.borderWidth = 0.5
            btn.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.activeOpCode = op
                self.updateOpButtonHighlights()
                if op == -1 {
                    let exprs = self.plotExpressions()
                    guard !exprs.isEmpty else { return }
                    self.opBadgeLabel.text = "绘函数"
                    self.graphView.dashedCurveIndices = []
                    self.graphView.shadedIntegralRange = nil
                    self.graphView.expressions = exprs
                } else {
                    self.runCalc(op: op, autoPlot: true)
                }
            }, for: .touchUpInside)
            opButtons.append((op, btn))
            opButtonsRow.addArrangedSubview(btn)
        }
        updateOpButtonHighlights()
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

    private func expression() -> String? {
        var expr = (inputField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if angleSeg.selectedSegmentIndex == 1 {
            if case .success(let converted) = RustMathBridge.calculate(expr, op: 10) {
                expr = converted
            } else {
                outputLabel.textColor = .systemRed
                outputLabel.text = "错误：无法转换角度表达式"
                resultWebView.isHidden = true
                outputLabel.isHidden = false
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
            if angleSeg.selectedSegmentIndex == 1 {
                if case .success(let converted) = RustMathBridge.calculate(p, op: 10) {
                    out.append(converted)
                }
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

    public func runCalc(op: Int32, autoPlot: Bool = false) {
        guard let expr = expression(), !expr.isEmpty else { return }
        activeOpCode = op
        updateOpButtonHighlights()
        opBadgeLabel.text = opTitle(for: op)
        let a = Double(paramAField.text ?? "") ?? 0
        let b = Double(paramBField.text ?? "") ?? 0

        switch RustMathBridge.calculate(expr, op: op, a: a, b: b) {
        case .success(let val):
            lastResultText = val
            let exprTex = toLatex(expr)
            let valTex = (op == 7) ? val : toLatex(val)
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
            outputLabel.text = "= \(val)"
            renderKaTeX(displayLatex)

            if autoPlot {
                if [3, 4, 8, 9].contains(op) {
                    graphView.shadedIntegralRange = nil
                    graphView.dashedCurveIndices = [1]
                    graphView.expressions = [expr, val]
                } else if op == 6 {
                    graphView.dashedCurveIndices = []
                    graphView.expressions = [expr]
                    graphView.shadedIntegralRange = (expression: expr, a: a, b: b)
                } else {
                    graphView.dashedCurveIndices = []
                    graphView.shadedIntegralRange = nil
                    graphView.expressions = plotExpressions()
                }
            }
        case .failure(let err):
            lastResultText = nil
            lastResultLatex = nil
            resultWebView.isHidden = true
            outputLabel.isHidden = false
            outputLabel.textColor = .systemRed
            outputLabel.text = "错误: \(err)"
        }
    }

    private func renderKaTeX(_ latex: String) {
        guard webReady else {
            pendingLatex = latex
            resultWebView.isHidden = true
            outputLabel.isHidden = false
            return
        }
        let isDark = traitCollection.userInterfaceStyle == .dark
        let color = isDark ? "#f1f5f9" : "#1d273b"
        let script = """
        if (typeof window.__sfRenderKaTeX === 'function') {
          return await window.__sfRenderKaTeX(latex, 18, color, true, false);
        }
        return { ok: false };
        """
        resultWebView.callAsyncJavaScript(script, arguments: ["latex": latex, "color": color], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            if case .success(let raw) = result,
               let dict = raw as? [String: Any],
               (dict["ok"] as? Bool) != false,
               ((dict["error"] as? String) ?? "").isEmpty {
                self.resultWebView.isHidden = false
                self.outputLabel.isHidden = true
            } else {
                self.resultWebView.isHidden = true
                self.outputLabel.isHidden = false
            }
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webReady = true
        if let latex = pendingLatex ?? lastResultLatex {
            pendingLatex = nil
            renderKaTeX(latex)
        }
    }
}
