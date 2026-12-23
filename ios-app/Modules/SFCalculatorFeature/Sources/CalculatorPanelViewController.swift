import UIKit
import SFModel
import SFMath
import SFUIKitDesign

/// Lightweight pure UIKit 2D function graph plotter rendered via Core Graphics.
public final class GraphViewportView: UIView {
    private struct SampleCacheKey: Equatable {
        let expressions: [String]
        let xMin: Double
        let xMax: Double
        let steps: Int
    }

    public var expressions: [String] = ["x^3 - 3*x"] {
        didSet {
            if expressions != oldValue {
                invalidateCache()
                setNeedsDisplay()
            }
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

        // Axes
        ctx.setStrokeColor(UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1.5)
        if xMin <= 0 && xMax >= 0 {
            let x0 = toX(0)
            ctx.move(to: CGPoint(x: x0, y: 0))
            ctx.addLine(to: CGPoint(x: x0, y: rect.height))
        }
        if yMin <= 0 && yMax >= 0 {
            let y0 = toY(0)
            ctx.move(to: CGPoint(x: 0, y: y0))
            ctx.addLine(to: CGPoint(x: rect.width, y: y0))
        }
        ctx.strokePath()

        // Plot sampled curve(s) via Rust evaluator (`op = 1`, substitute x) with caching
        let colors: [UIColor] = [.systemBlue, .systemRed, .systemGreen, .systemOrange]
        let steps = min(140, max(40, Int(rect.width / 3)))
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
            ctx.setStrokeColor(colors[ci % colors.count].resolvedColor(with: traitCollection).cgColor)
            ctx.setLineWidth(2.2)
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
        }
    }
}

/// Full scientific & symbolic calculus sheet backed by Rust `sf-math` (zero SwiftUI).
public final class CalculatorPanelViewController: UIViewController {
    private let inputField = UITextField()
    private let paramAField = UITextField()
    private let paramBField = UITextField()
    private let angleSeg = UISegmentedControl(items: ["弧度 RAD", "角度 DEG"])
    private let outputLabel = UILabel()
    private let graphView = GraphViewportView()
    private var lastResultText: String?

    public var isEmbedded: Bool = false
    public var initialExpression: String?
    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onInsertGraphCard: ((SFGraphCard) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?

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

        inputField.placeholder = "例如: x^3 - 3*x 或 sin(x); cos(x)"
        inputField.text = initialExpression?.isEmpty == false ? initialExpression : "x^3 - 3*x"
        SFDesignTokens.styleInput(inputField)
        inputField.autocapitalizationType = .none
        inputField.autocorrectionType = .no
        inputField.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 16, weight: .medium))
        inputField.adjustsFontForContentSizeCategory = true
        inputField.accessibilityLabel = "数学表达式"
        inputField.inputAccessoryView = keyboardBar

        paramAField.placeholder = "a (如 0)"
        paramAField.text = "0"
        paramAField.accessibilityLabel = "参数 a"
        SFDesignTokens.styleInput(paramAField)
        paramAField.keyboardType = .numbersAndPunctuation
        paramAField.inputAccessoryView = keyboardBar

        paramBField.placeholder = "b (如 2)"
        paramBField.text = "2"
        paramBField.accessibilityLabel = "参数 b"
        SFDesignTokens.styleInput(paramBField)
        paramBField.keyboardType = .numbersAndPunctuation
        paramBField.inputAccessoryView = keyboardBar

        angleSeg.selectedSegmentIndex = 0
        angleSeg.accessibilityLabel = "角度单位"
        let paramRow = SFAdaptiveActionStack(arrangedSubviews: [paramAField, paramBField, angleSeg])
        paramRow.spacing = 8
        paramRow.distribution = .fillEqually

        outputLabel.numberOfLines = 0
        outputLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .medium))
        outputLabel.adjustsFontForContentSizeCategory = true
        outputLabel.accessibilityLabel = "计算结果"
        outputLabel.text = "选择计算操作（化简 / 求导 / 积分 / 零点 / 切线 / 极值 / 转 GeoGebra）"

        // All symbolic ops mapped to Rust sf-math
        let opRows: [[(String, Int32)]] = [
            [("化简", 0), ("数值", 1), ("展开", 2), ("求导", 3)],
            [("二阶导", 4), ("定积分", 6), ("零点", 5), ("切线(a)", 9)],
            [("极值", 11), ("原函数", 8), ("LaTeX", 7), ("绘函数", -1)]
        ]
        let opsStack = UIStackView()
        opsStack.axis = .vertical
        opsStack.spacing = 8
        for row in opRows {
            let h = SFAdaptiveActionStack()
            h.spacing = 8
            h.distribution = .fillEqually
            for (label, op) in row {
                let btn = UIButton(type: .system)
                btn.setTitle(label, for: .normal)
                SFDesignTokens.styleActionButton(btn)
                let isPlot = (op == -1)
                btn.backgroundColor = isPlot ? SFDesignTokens.brandAccent : SFDesignTokens.surfaceElevated
                btn.setTitleColor(isPlot ? .white : .label, for: .normal)
                btn.layer.cornerRadius = SFDesignTokens.cornerCard
                btn.layer.cornerCurve = .continuous
                btn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                btn.addAction(UIAction { [weak self] _ in
                    if op == -1 {
                        guard let self else { return }
                        let exprs = self.plotExpressions()
                        guard !exprs.isEmpty else { return }
                        self.graphView.expressions = exprs
                    } else {
                        self?.runCalc(op: op)
                    }
                }, for: .touchUpInside)
                h.addArrangedSubview(btn)
            }
            opsStack.addArrangedSubview(h)
        }

        graphView.heightAnchor.constraint(equalToConstant: 190).isActive = true

        let copyBtn = makeActionButton("复制", color: SFDesignTokens.subtleFill, textColor: .label) { [weak self] in
            guard let self = self, let txt = self.lastResultText, !txt.isEmpty else { return }
            UIPasteboard.general.string = txt
            self.outputLabel.text = "= \(txt)（已复制）"
        }
        let insertFormulaBtn = makeActionButton("插公式", color: SFDesignTokens.primaryFill, textColor: .white) { [weak self] in
            guard let self = self else { return }
            let expr = (self.lastResultText?.isEmpty == false ? self.lastResultText : self.inputField.text) ?? ""
            guard !expr.isEmpty else { return }
            self.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 120, y: 220, width: 380, height: 68), latex: expr, fontSize: 32))
            if !self.isEmbedded { self.dismiss(animated: true) }
        }
        let insertGraphBtn = makeActionButton("插图像", color: SFDesignTokens.subtleFill, textColor: .label) { [weak self] in
            guard let self = self else { return }
            let exprs = self.plotExpressions()
            guard !exprs.isEmpty else { return }
            self.onInsertGraphCard?(SFGraphCard(worldRect: CGRect(x: 140, y: 260, width: 380, height: 240), title: exprs.joined(separator: "; "), expressions: exprs))
            if !self.isEmbedded { self.dismiss(animated: true) }
        }
        let ggbBtn = makeActionButton("发 GGB", color: SFDesignTokens.subtleFill, textColor: .label) { [weak self] in
            guard let self = self else { return }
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
        let exportRow = SFAdaptiveActionStack(arrangedSubviews: [copyBtn, insertFormulaBtn, insertGraphBtn, ggbBtn])
        exportRow.spacing = 6
        exportRow.distribution = .fillEqually

        let scroll = UIScrollView()
        let stack = UIStackView(arrangedSubviews: [SFDesignTokens.sectionLabel("表达式"), inputField, paramRow, SFDesignTokens.sectionLabel("计算"), opsStack, SFDesignTokens.sectionLabel("结果"), outputLabel, graphView, exportRow])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        scroll.addSubview(stack)
        view.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func makeActionButton(_ title: String, color: UIColor, textColor: UIColor = .white, handler: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        SFDesignTokens.styleActionButton(b)
        b.backgroundColor = color
        b.setTitleColor(textColor, for: .normal)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.addAction(UIAction { _ in handler() }, for: .touchUpInside)
        return b
    }

    private func expression() -> String? {
        var expr = inputField.text ?? ""
        if angleSeg.selectedSegmentIndex == 1 {
            if case .success(let converted) = RustMathBridge.calculate(expr, op: 10) {
                expr = converted
            } else {
                outputLabel.text = "错误：无法转换角度表达式"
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

    private func runCalc(op: Int32) {
        guard let expr = expression() else { return }
        let a = Double(paramAField.text ?? "") ?? 0
        let b = Double(paramBField.text ?? "") ?? 0
        switch RustMathBridge.calculate(expr, op: op, a: a, b: b) {
        case .success(let val):
            lastResultText = val
            outputLabel.textColor = .label
            outputLabel.text = "= \(val)"
        case .failure(let err):
            lastResultText = nil
            outputLabel.textColor = .systemRed
            outputLabel.text = "错误: \(err)"
        }
    }
}
