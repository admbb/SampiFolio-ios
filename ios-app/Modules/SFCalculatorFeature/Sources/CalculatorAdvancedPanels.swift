import UIKit
import SFModel
import SFMath
import SFUIKitDesign

/// Equation Solver panel: linear (`ax+b=0`), quadratic (`ax²+bx+c=0` with real & complex roots
/// and step-by-step discriminant derivation), and 2×2 linear system (`Cramer's rule`).
final class CalcEquationSolverPanelView: UIView {
    var onInsertFormula: ((SFFormulaItem) -> Void)?

    private let modeSeg = UISegmentedControl(items: ["一元二次", "一元一次", "二元方程组", "三元方程组"])
    private let fieldsStack = UIStackView()
    private let resultView = UITextView()
    private var fields: [UITextField] = []
    private var lastLatex: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func setupUI() {
        modeSeg.selectedSegmentIndex = 0
        modeSeg.accessibilityLabel = "方程类型"
        modeSeg.addAction(UIAction { [weak self] _ in self?.rebuildFields() }, for: .valueChanged)

        fieldsStack.axis = .vertical
        fieldsStack.spacing = 6

        let solveBtn = SFDesignTokens.button(configuration: SFDesignTokens.actionConfiguration("求解并展示步骤", role: .primary))
        solveBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        solveBtn.addAction(UIAction { [weak self] _ in self?.solve() }, for: .touchUpInside)

        let insertBtn = SFDesignTokens.button()
        insertBtn.setTitle("插公式", for: .normal)
        SFDesignTokens.styleActionButton(insertBtn)
        insertBtn.backgroundColor = SFDesignTokens.accentIndigo.withAlphaComponent(0.15)
        insertBtn.setTitleColor(SFDesignTokens.accentIndigo, for: .normal)
        insertBtn.accessibilityLabel = "插入方程解公式"
        insertBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        insertBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        insertBtn.addAction(UIAction { [weak self] _ in
            guard let latex = self?.lastLatex, !latex.isEmpty else { return }
            self?.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 120, y: 220, width: 380, height: 76), latex: latex, fontSize: 30))
        }, for: .touchUpInside)

        let btnRow = SFAdaptiveActionStack(arrangedSubviews: [solveBtn, insertBtn])
        btnRow.minimumHorizontalWidth = 260
        btnRow.spacing = 8

        resultView.isEditable = false
        resultView.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        resultView.adjustsFontForContentSizeCategory = true
        resultView.accessibilityLabel = "方程求解步骤与结果"
        SFDesignTokens.styleContentSurface(resultView)
        resultView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        resultView.text = "输入系数后点「求解并展示步骤」"
        resultView.heightAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true

        let root = UIStackView(arrangedSubviews: [modeSeg, fieldsStack, btnRow, resultView])
        root.axis = .vertical
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(root)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            root.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            root.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            root.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            root.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])

        rebuildFields()
    }

    @objc private func dismissKeyboard() { endEditing(true) }

    private func makeDismissToolbar() -> UIToolbar {
        let bar = UIToolbar()
        bar.sizeToFit()
        bar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        return bar
    }

    private func rebuildFields() {
        fieldsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        fields.removeAll()
        switch modeSeg.selectedSegmentIndex {
        case 0:
            fieldsStack.addArrangedSubview(makeRow([("a", "1"), ("b", "-3"), ("c", "2")]))
            let tip = makeHint("方程形式：ax² + bx + c = 0")
            fieldsStack.addArrangedSubview(tip)
        case 1:
            fieldsStack.addArrangedSubview(makeRow([("a", "2"), ("b", "-6")]))
            fieldsStack.addArrangedSubview(makeHint("方程形式：ax + b = 0"))
        case 2:
            fieldsStack.addArrangedSubview(makeRow([("a₁", "2"), ("b₁", "1"), ("c₁", "5")]))
            fieldsStack.addArrangedSubview(makeRow([("a₂", "1"), ("b₂", "-1"), ("c₂", "1")]))
            fieldsStack.addArrangedSubview(makeHint("a₁x + b₁y = c₁，a₂x + b₂y = c₂"))
        default:
            fieldsStack.addArrangedSubview(makeRow([("a₁", "1"), ("b₁", "1"), ("c₁", "1"), ("d₁", "6")]))
            fieldsStack.addArrangedSubview(makeRow([("a₂", "2"), ("b₂", "-1"), ("c₂", "1"), ("d₂", "3")]))
            fieldsStack.addArrangedSubview(makeRow([("a₃", "1"), ("b₃", "2"), ("c₃", "-1"), ("d₃", "2")]))
            fieldsStack.addArrangedSubview(makeHint("aᵢx + bᵢy + cᵢz = dᵢ（精确有理数克莱姆法则）"))
        }
        solve()
    }

    private func makeRow(_ defs: [(String, String)]) -> UIStackView {
        let row = UIStackView()
        row.spacing = 6
        row.distribution = .fillEqually
        for (label, def) in defs {
            let f = UITextField()
            f.placeholder = label
            f.text = def
            SFDesignTokens.styleInput(f)
            f.keyboardType = .numbersAndPunctuation
            f.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedSystemFont(ofSize: 14, weight: .medium))
            f.adjustsFontForContentSizeCategory = true
            f.textAlignment = .center
            f.accessibilityLabel = label
            f.inputAccessoryView = makeDismissToolbar()
            f.addAction(UIAction { [weak self] _ in
                self?.lastLatex = nil
                self?.resultView.text = ""
            }, for: .editingChanged)
            fields.append(f)
            row.addArrangedSubview(f)
        }
        return row
    }

    private func makeHint(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .systemFont(ofSize: 11.5)
        l.textColor = .secondaryLabel
        return l
    }

    private func num(_ idx: Int) -> Double? {
        guard fields.indices.contains(idx) else { return nil }
        let raw = fields[idx].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let number = Double(raw), number.isFinite else { return nil }
        return number
    }

    private func fmt(_ v: Double) -> String {
        ScientificExpressionEvaluator.formatNumber(v)
    }

    private func solve() {
        lastLatex = nil
        switch modeSeg.selectedSegmentIndex {
        case 0:
            guard let a = num(0), let b = num(1), let c = num(2) else {
                resultView.text = "请输入有效数字系数 a, b, c"
                lastLatex = nil
                return
            }
            if a == 0 {
                solveLinear(a: b, b: c)
                return
            }
            let delta = b * b - 4 * a * c
            guard delta.isFinite, (2 * a).isFinite else {
                resultView.text = "系数超出数值范围，请等比例缩小系数"
                return
            }
            var lines = [
                "① 判别式 Δ = b² - 4ac",
                "   = (\(fmt(b)))² - 4×(\(fmt(a)))×(\(fmt(c))) = \(fmt(delta))"
            ]
            if delta > 0 {
                // Choose the sign that avoids subtracting nearly equal numbers.
                let q = -0.5 * b - copysign(0.5 * sqrt(delta), b)
                let x1 = b.sign == .minus ? q / a : c / q
                let x2 = b.sign == .minus ? c / q : q / a
                guard x1.isFinite, x2.isFinite else {
                    resultView.text = "方程解超出数值范围"
                    return
                }
                lines.append("② Δ > 0，有两个不同实根：")
                lines.append("   x₁ = \(fmt(x1))")
                lines.append("   x₂ = \(fmt(x2))")
                lines.append("   对称轴 x = \(fmt(-b / (2 * a)))")
                lastLatex = "x_1 = \(fmt(x1)),\\; x_2 = \(fmt(x2))"
            } else if delta == 0 {
                let x = -b / (2 * a)
                guard x.isFinite else { resultView.text = "方程解超出数值范围"; return }
                lines.append("② Δ = 0，有两个相等实根：")
                lines.append("   x₁ = x₂ = \(fmt(x))")
                lastLatex = "x_1 = x_2 = \(fmt(x))"
            } else {
                let re = -b / (2 * a)
                let im = sqrt(-delta) / abs(2 * a)
                guard re.isFinite, im.isFinite else { resultView.text = "方程解超出数值范围"; return }
                lines.append("② Δ < 0，无实根，有一对共轭复根：")
                lines.append("   x₁ = \(fmt(re)) + \(fmt(im))i")
                lines.append("   x₂ = \(fmt(re)) - \(fmt(im))i")
                lastLatex = "x = \(fmt(re)) \\pm \(fmt(im))i"
            }
            resultView.text = lines.joined(separator: "\n")
        case 1:
            guard let a = num(0), let b = num(1) else {
                resultView.text = "请输入有效数字系数 a, b"
                lastLatex = nil
                return
            }
            solveLinear(a: a, b: b)
        case 2:
            guard let a1 = num(0), let b1 = num(1), let c1 = num(2),
                  let a2 = num(3), let b2 = num(4), let c2 = num(5) else {
                resultView.text = "请输入全部 6 个有效数字系数"
                lastLatex = nil
                return
            }
            let d = a1 * b2 - a2 * b1
            let dx = c1 * b2 - c2 * b1
            let dy = a1 * c2 - a2 * c1
            var lines = [
                "① 行列式 D = a₁b₂ - a₂b₁ = \(fmt(d))",
                "   Dₓ = \(fmt(dx))，Dᵧ = \(fmt(dy))"
            ]
            guard d.isFinite, dx.isFinite, dy.isFinite else {
                resultView.text = "行列式超出数值范围"
                return
            }
            if d == 0 {
                if (a1 == 0 && b1 == 0 && c1 != 0) || (a2 == 0 && b2 == 0 && c2 != 0) {
                    lines.append("② 方程组无解（常数方程不成立）")
                } else if dx == 0 && dy == 0 {
                    lines.append("② 方程组有无穷多组解")
                } else {
                    lines.append("② 方程组无解（两直线平行）")
                }
                lastLatex = nil
            } else {
                let x = dx / d
                let y = dy / d
                guard x.isFinite, y.isFinite else { resultView.text = "方程解超出数值范围"; return }
                lines.append("② 克莱姆法则求解：")
                lines.append("   x = Dₓ / D = \(fmt(x))")
                lines.append("   y = Dᵧ / D = \(fmt(y))")
                lastLatex = "x = \(fmt(x)),\\; y = \(fmt(y))"
            }
            resultView.text = lines.joined(separator: "\n")
        default:
            var rows: [[SFRational]] = []
            for r in 0..<3 {
                var row: [SFRational] = []
                for c in 0..<4 {
                    guard let q = SFRational.parse(fields[r * 4 + c].text ?? "") else {
                        resultView.text = "请输入全部 12 个整数或分数系数（如 1/2）"
                        lastLatex = nil
                        return
                    }
                    row.append(q)
                }
                rows.append(row)
            }
            resultView.text = SFHighSchoolCalcEngine.solveLinear3x3(rows)
            lastLatex = nil
        }
    }

    private func solveLinear(a: Double, b: Double) {
        if a == 0 {
            resultView.text = b == 0 ? "无穷多解（0 = 0）" : "无解（常数方程不成立）"
            lastLatex = nil
            return
        }
        let x = -b / a
        guard x.isFinite else { resultView.text = "方程解超出数值范围"; return }
        resultView.text = "① 移项：\(fmt(a))x = \(fmt(-b))\n② 求解：x = \(fmt(-b)) / \(fmt(a)) = \(fmt(x))"
        lastLatex = "x = \(fmt(x))"
    }
}

/// Function / Sequence value table generator matching Android `CalcTableMode`.
final class CalcTablePanelView: UIView {
    var onPlotRequested: ((String) -> Void)?
    var onInsertText: ((String) -> Void)?
    var onInsertFormula: ((SFFormulaItem) -> Void)?

    private let exprField = UITextField()
    private let startField = UITextField()
    private let endField = UITextField()
    private let stepField = UITextField()
    private let tableView = UITextView()
    private var lastSummary = ""
    private var lastRows: [(String, String)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    @objc private func dismissKeyboard() { endEditing(true) }

    private func makeDismissToolbar() -> UIToolbar {
        let bar = UIToolbar()
        bar.sizeToFit()
        bar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        return bar
    }

    private func setupUI() {
        let toolbar = makeDismissToolbar()
        exprField.placeholder = "f(x) 或 a(n)，如 x^2 - 1"
        exprField.text = "x^2"
        exprField.accessibilityLabel = "函数表达式"
        SFDesignTokens.styleInput(exprField)
        exprField.autocapitalizationType = .none
        exprField.autocorrectionType = .no
        exprField.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .medium))
        exprField.adjustsFontForContentSizeCategory = true
        exprField.inputAccessoryView = toolbar

        [startField, endField, stepField].forEach {
            SFDesignTokens.styleInput($0)
            $0.keyboardType = .numbersAndPunctuation
            $0.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedSystemFont(ofSize: 14, weight: .medium))
            $0.adjustsFontForContentSizeCategory = true
            $0.textAlignment = .center
            $0.inputAccessoryView = toolbar
        }
        startField.placeholder = "起点"; startField.text = "-3"; startField.accessibilityLabel = "区间起点"
        endField.placeholder = "终点"; endField.text = "3"; endField.accessibilityLabel = "区间终点"
        stepField.placeholder = "步长"; stepField.text = "1"; stepField.accessibilityLabel = "步长"
        let rangeRow = UIStackView(arrangedSubviews: [startField, endField, stepField])
        rangeRow.spacing = 6
        rangeRow.distribution = .fillEqually

        for field in [exprField, startField, endField, stepField] {
            field.addAction(UIAction { [weak self] _ in
                self?.lastRows.removeAll()
                self?.lastSummary = ""
                self?.tableView.text = ""
            }, for: .editingChanged)
        }
        let genBtn = SFDesignTokens.button(configuration: SFDesignTokens.actionConfiguration("生成取值表", role: .primary))
        genBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        genBtn.addAction(UIAction { [weak self] _ in self?.generate() }, for: .touchUpInside)

        let plotBtn = SFDesignTokens.button()
        plotBtn.setTitle("绘函数", for: .normal)
        SFDesignTokens.styleActionButton(plotBtn)
        plotBtn.backgroundColor = SFDesignTokens.accentIndigo.withAlphaComponent(0.15)
        plotBtn.setTitleColor(SFDesignTokens.accentIndigo, for: .normal)
        plotBtn.accessibilityLabel = "绘制函数图像"
        plotBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        plotBtn.addAction(UIAction { [weak self] _ in
            guard let expr = self?.exprField.text?.trimmingCharacters(in: .whitespacesAndNewlines), !expr.isEmpty else { return }
            self?.onPlotRequested?(expr)
        }, for: .touchUpInside)

        let insertTableBtn = SFDesignTokens.button()
        insertTableBtn.setTitle("插入表格", for: .normal)
        SFDesignTokens.styleActionButton(insertTableBtn)
        insertTableBtn.backgroundColor = SFDesignTokens.subtleFill
        insertTableBtn.setTitleColor(.label, for: .normal)
        insertTableBtn.accessibilityLabel = "插入取值表到画布"
        insertTableBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        insertTableBtn.addAction(UIAction { [weak self] _ in
            guard let self = self, !self.lastRows.isEmpty else { return }
            if let onInsertFormula = self.onInsertFormula {
                let body = self.lastRows.prefix(20).map { "\($0.0) & \($0.1)" }.joined(separator: " \\\\ \\hline ")
                let latex = "\\begin{array}{|c|c|} \\hline x & f(x) \\\\ \\hline \(body) \\\\ \\hline \\end{array}"
                let h = max(120, CGFloat(min(20, self.lastRows.count) + 1) * 32 + 24)
                onInsertFormula(SFFormulaItem(worldRect: CGRect(x: 120, y: 220, width: 320, height: h), latex: latex, fontSize: 24))
            } else {
                self.onInsertText?(self.lastSummary)
            }
        }, for: .touchUpInside)

        let btnRow = SFAdaptiveActionStack(arrangedSubviews: [genBtn, plotBtn, insertTableBtn])
        btnRow.minimumHorizontalWidth = 300
        btnRow.spacing = 6
        btnRow.distribution = .fillEqually

        tableView.isEditable = false
        tableView.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        tableView.adjustsFontForContentSizeCategory = true
        tableView.accessibilityLabel = "取值表结果"
        SFDesignTokens.styleContentSurface(tableView)
        tableView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        tableView.heightAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true

        let root = UIStackView(arrangedSubviews: [exprField, rangeRow, btnRow, tableView])
        root.axis = .vertical
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(root)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            root.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            root.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            root.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            root.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        generate()
    }

    private func generate() {
        let raw = (exprField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty,
              let start = Double(startField.text ?? ""),
              let end = Double(endField.text ?? ""),
              let step = Double(stepField.text ?? ""),
              start.isFinite, end.isFinite, step.isFinite, step > 0, end >= start else {
            lastRows.removeAll()
            lastSummary = ""
            tableView.text = "请输入有效表达式与区间（终点 ≥ 起点，步长 > 0）"
            return
        }
        var lines = ["  x / n        |  f(x)", "---------------+----------------"]
        var rows: [(String, String)] = []
        guard let evaluate = try? ScientificExpressionEvaluator.compile(raw, angleUnit: .rad, ans: 0, allowN: true) else {
            lastRows.removeAll()
            tableView.text = "表达式格式错误"
            return
        }
        for index in 0..<100 {
            var x = start + Double(index) * step
            guard x.isFinite else { break }
            if x > end {
                guard x - end <= min(step * 1e-6, end.ulp * 4) else { break }
                x = end
            }
            let xStr = ScientificExpressionEvaluator.formatNumber(x)
            let yStr: String
            do {
                yStr = ScientificExpressionEvaluator.formatNumber(try evaluate(x))
            } catch {
                yStr = "未定义"
            }
            rows.append((xStr, yStr))
            let paddedX = xStr.padding(toLength: max(12, xStr.count), withPad: " ", startingAt: 0)
            lines.append("  \(paddedX) |  \(yStr)")
            if x == end { break }
            if start + Double(index + 1) * step <= x {
                lines.append("步长过小，无法区分相邻取值")
                break
            }
        }
        lastRows = rows
        lastSummary = lines.joined(separator: "\n")
        tableView.text = lastSummary
    }

}

/// 2×2 / 3×3 / 4×4 exact rational Matrix panel matching Android `MatrixPanel` / `ExactMatrixEngine`.
final class CalcMatrixPanelView: UIView {
    var onInsertFormula: ((SFFormulaItem) -> Void)?

    private let dimSeg = UISegmentedControl(items: ["2×2", "3×3", "4×4"])
    private let scalarField = UITextField()
    private let gridAStack = UIStackView()
    private let gridBStack = UIStackView()
    private let resultView = UITextView()
    private let insertBtn = SFDesignTokens.button()
    private var fieldsA: [UITextField] = []
    private var fieldsB: [UITextField] = []
    private var lastLatex: String?
    private var dim: Int { dimSeg.selectedSegmentIndex + 2 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    @objc private func dismissKeyboard() { endEditing(true) }

    private func makeDismissToolbar() -> UIToolbar {
        let bar = UIToolbar()
        bar.sizeToFit()
        bar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        return bar
    }

    private func setupUI() {
        dimSeg.selectedSegmentIndex = 0
        dimSeg.accessibilityLabel = "矩阵维度"
        dimSeg.addAction(UIAction { [weak self] _ in self?.rebuildGrids() }, for: .valueChanged)

        scalarField.addAction(UIAction { [weak self] _ in self?.invalidateMatrixResult() }, for: .editingChanged)
        scalarField.text = "2"
        scalarField.placeholder = "k"
        scalarField.accessibilityLabel = "标量系数 k"
        SFDesignTokens.styleInput(scalarField)
        scalarField.keyboardType = .numbersAndPunctuation
        scalarField.textAlignment = .center
        scalarField.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .medium))
        scalarField.adjustsFontForContentSizeCategory = true
        scalarField.inputAccessoryView = makeDismissToolbar()
        scalarField.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true

        let kRow = UIStackView(arrangedSubviews: [dimSeg, makeCaption("k="), scalarField])
        kRow.spacing = 6
        kRow.alignment = .center

        let labelA = makeCaption("矩阵 A（支持分数如 1/2）")
        let labelB = makeCaption("矩阵 B（A+B / A−B / A×B）")
        gridAStack.axis = .vertical; gridAStack.spacing = 4
        gridBStack.axis = .vertical; gridBStack.spacing = 4

        let opRow1 = makeOpRow([("det", 0), ("rank", 1), ("RREF", 2), ("Aᵀ", 3)])
        let opRow2 = makeOpRow([("A⁻¹", 4), ("伴随", 5), ("kA", 6), ("A^k", 7)])
        let opRow3 = makeOpRow([("A+B", 8), ("A−B", 9), ("A×B", 10), ("tr", 11)])

        resultView.isEditable = false
        resultView.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 12.5, weight: .regular))
        resultView.adjustsFontForContentSizeCategory = true
        resultView.accessibilityLabel = "矩阵计算结果"
        SFDesignTokens.styleContentSurface(resultView)
        resultView.textContainerInset = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        resultView.text = "支持 2×2 / 3×3 / 4×4 精确分数矩阵运算"
        resultView.heightAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true

        insertBtn.setTitle("插入公式", for: .normal)
        SFDesignTokens.styleActionButton(insertBtn)
        insertBtn.backgroundColor = SFDesignTokens.accentIndigo.withAlphaComponent(0.15)
        insertBtn.setTitleColor(SFDesignTokens.accentIndigo, for: .normal)
        insertBtn.accessibilityLabel = "将矩阵结果作为公式插入画布"
        insertBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        insertBtn.isEnabled = false
        insertBtn.addAction(UIAction { [weak self] _ in
            guard let self = self, let latex = self.lastLatex, !latex.isEmpty else { return }
            let h = max(84, CGFloat(self.dim) * 34 + 28)
            self.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 120, y: 220, width: 380, height: h), latex: latex, fontSize: 28))
        }, for: .touchUpInside)

        let root = UIStackView(arrangedSubviews: [kRow, labelA, gridAStack, labelB, gridBStack, opRow1, opRow2, opRow3, resultView, insertBtn])
        root.axis = .vertical
        root.spacing = 6
        root.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(root)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            root.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            root.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            root.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            root.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        rebuildGrids()
    }

    private func makeCaption(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .preferredFont(forTextStyle: .caption1)
        l.adjustsFontForContentSizeCategory = true
        l.textColor = .secondaryLabel
        return l
    }

    private func makeOpRow(_ ops: [(String, Int)]) -> UIStackView {
        let row = UIStackView()
        row.spacing = 4
        row.distribution = .fillEqually
        for (title, tag) in ops {
            let b = SFDesignTokens.button()
            b.setTitle(title, for: .normal)
            SFDesignTokens.styleActionButton(b)
            b.backgroundColor = SFDesignTokens.selectionFill
            b.setTitleColor(SFDesignTokens.brandText, for: .normal)
            b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            b.addAction(UIAction { [weak self] _ in self?.compute(op: tag) }, for: .touchUpInside)
            row.addArrangedSubview(b)
        }
        return row
    }

    private func invalidateMatrixResult() {
        lastLatex = nil
        insertBtn.isEnabled = false
        resultView.text = "请选择矩阵运算"
    }

    private func rebuildGrids() {
        invalidateMatrixResult()
        gridAStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        gridBStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        fieldsA.removeAll()
        fieldsB.removeAll()
        let n = dim
        for r in 0..<n {
            let rowA = UIStackView(); rowA.spacing = 4; rowA.distribution = .fillEqually
            let rowB = UIStackView(); rowB.spacing = 4; rowB.distribution = .fillEqually
            for c in 0..<n {
                let fa = makeCell(defaultText: r == c ? "1" : "0", label: "矩阵 A 第\(r + 1)行第\(c + 1)列")
                let fb = makeCell(defaultText: r == c ? "2" : "0", label: "矩阵 B 第\(r + 1)行第\(c + 1)列")
                fieldsA.append(fa); rowA.addArrangedSubview(fa)
                fieldsB.append(fb); rowB.addArrangedSubview(fb)
            }
            gridAStack.addArrangedSubview(rowA)
            gridBStack.addArrangedSubview(rowB)
        }
    }

    private func makeCell(defaultText: String, label: String) -> UITextField {
        let f = UITextField()
        f.addAction(UIAction { [weak self] _ in self?.invalidateMatrixResult() }, for: .editingChanged)
        f.text = defaultText
        f.accessibilityLabel = label
        SFDesignTokens.styleInput(f)
        f.keyboardType = .numbersAndPunctuation
        f.textAlignment = .center
        f.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 12.5, weight: .medium))
        f.adjustsFontForContentSizeCategory = true
        f.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        f.inputAccessoryView = makeDismissToolbar()
        return f
    }

    private func matrixToLatex(_ m: SFExactMatrixEngine.Matrix) -> String {
        let body = m.map { row in
            row.map { q -> String in
                if q.den == 1 { return "\(q.num)" }
                return q.num < 0 ? "-\\frac{\(abs(q.num))}{\(q.den)}" : "\\frac{\(q.num)}{\(q.den)}"
            }.joined(separator: " & ")
        }.joined(separator: " \\\\ ")
        return "\\begin{bmatrix} \(body) \\end{bmatrix}"
    }

    private func readMatrix(_ fields: [UITextField]) -> SFExactMatrixEngine.Matrix? {
        let n = dim
        var m: SFExactMatrixEngine.Matrix = []
        for r in 0..<n {
            var row: [SFRational] = []
            for c in 0..<n {
                guard let q = SFRational.parse(fields[r * n + c].text ?? "") else { return nil }
                row.append(q)
            }
            m.append(row)
        }
        return m
    }

    private func compute(op: Int) {
        guard let a = readMatrix(fieldsA) else {
            resultView.text = "请输入完整的矩阵 A（支持整数/小数/分数如 1/2）"
            lastLatex = nil
            insertBtn.isEnabled = false
            return
        }
        func overflow() {
            invalidateMatrixResult()
            resultView.text = "分数运算超出范围"
        }
        let n = a.count
        switch op {
        case 0:
            let d = SFExactMatrixEngine.determinant(a)
            guard d.den != 0 else { return overflow() }
            resultView.text = "det(A) = \(d.description)\n≈ \(String(format: "%.6g", d.decimal))"
            lastLatex = "\\det(A) = \(d.description)"
        case 1:
            let (rref, rk) = SFExactMatrixEngine.rrefAndRank(a)
            guard !rref.isEmpty else { return overflow() }
            resultView.text = "rank(A) = \(rk)"
            lastLatex = "\\operatorname{rank}(A) = \(rk)"
        case 2:
            let (rref, rk) = SFExactMatrixEngine.rrefAndRank(a)
            guard !rref.isEmpty else { return overflow() }
            resultView.text = "RREF(A) (rank=\(rk)):\n\(SFExactMatrixEngine.format(rref))"
            lastLatex = "\\operatorname{RREF}(A) = \(matrixToLatex(rref))"
        case 3:
            let t = SFExactMatrixEngine.transpose(a)
            resultView.text = "Aᵀ =\n\(SFExactMatrixEngine.format(t))"
            lastLatex = "A^{\\mathsf{T}} = \(matrixToLatex(t))"
        case 4:
            guard let inv = SFExactMatrixEngine.inverse(a) else {
                resultView.text = "矩阵不可逆或分数运算超出范围"
                lastLatex = nil
                insertBtn.isEnabled = false
                return
            }
            resultView.text = "A⁻¹ =\n\(SFExactMatrixEngine.format(inv))"
            lastLatex = "A^{-1} = \(matrixToLatex(inv))"
        case 5:
            if let adj = SFExactMatrixEngine.adjugate(a) {
                resultView.text = "adj(A) =\n\(SFExactMatrixEngine.format(adj))"
                lastLatex = "\\operatorname{adj}(A) = \(matrixToLatex(adj))"
            } else {
                resultView.text = "无法计算伴随矩阵"
                lastLatex = nil
            }
        case 6:
            guard let k = SFRational.parse(scalarField.text ?? "") else {
                resultView.text = "请输入有效的标量 k"
                lastLatex = nil
                insertBtn.isEnabled = false
                return
            }
            let res = SFExactMatrixEngine.scalarMultiply(a, k: k)
            guard SFExactMatrixEngine.isValid(res) else { return overflow() }
            resultView.text = "\(k.description)·A =\n\(SFExactMatrixEngine.format(res))"
            lastLatex = "\(k.description)A = \(matrixToLatex(res))"
        case 7:
            guard let exp = Int((scalarField.text ?? "").trimmingCharacters(in: .whitespaces)),
                  let p = SFExactMatrixEngine.power(a, exp: exp) else {
                resultView.text = "幂须为 0–12 的整数，且结果不能超出分数范围"
                lastLatex = nil
                insertBtn.isEnabled = false
                return
            }
            resultView.text = "A^\(exp) =\n\(SFExactMatrixEngine.format(p))"
            lastLatex = "A^{\(exp)} = \(matrixToLatex(p))"
        case 8:
            guard let b = readMatrix(fieldsB) else {
                resultView.text = "请输入完整的矩阵 B"
                lastLatex = nil
                insertBtn.isEnabled = false
                return
            }
            let res = SFExactMatrixEngine.add(a, b)
            guard SFExactMatrixEngine.isValid(res) else { return overflow() }
            resultView.text = "A + B =\n\(SFExactMatrixEngine.format(res))"
            lastLatex = "A + B = \(matrixToLatex(res))"
        case 9:
            guard let b = readMatrix(fieldsB) else {
                resultView.text = "请输入完整的矩阵 B"
                lastLatex = nil
                insertBtn.isEnabled = false
                return
            }
            let res = SFExactMatrixEngine.subtract(a, b)
            guard SFExactMatrixEngine.isValid(res) else { return overflow() }
            resultView.text = "A − B =\n\(SFExactMatrixEngine.format(res))"
            lastLatex = "A - B = \(matrixToLatex(res))"
        case 10:
            guard let b = readMatrix(fieldsB) else {
                resultView.text = "请输入完整的矩阵 B"
                lastLatex = nil
                insertBtn.isEnabled = false
                return
            }
            let res = SFExactMatrixEngine.multiply(a, b)
            guard SFExactMatrixEngine.isValid(res) else { return overflow() }
            resultView.text = "A × B =\n\(SFExactMatrixEngine.format(res))"
            lastLatex = "A B = \(matrixToLatex(res))"
        default:
            let tr = (0..<n).reduce(SFRational.zero) { $0 + a[$1][$1] }
            guard tr.den != 0 else { return overflow() }
            resultView.text = "tr(A) = \(tr.description)"
            lastLatex = "\\operatorname{tr}(A) = \(tr.description)"
        }
        insertBtn.isEnabled = (lastLatex != nil)
    }
}

/// High-school & university special calculator panel (Complex, Vector, ∑/∏, Binomial, Φ(z), Taylor, Regression, Statistics).
final class CalcSpecialPanelView: UIView {
    var onPlotRequested: ((String) -> Void)?

    private let opScroll = UIScrollView()
    private let opStack = UIStackView()
    private let inputField = UITextField()
    private let hintLabel = UILabel()
    private let resultView = UITextView()
    private let plotBtn = SFDesignTokens.button()
    private var selectedOp = SFHighSchoolCalcEngine.operations[0]
    private var plottableExpr: String?
    private var calculation: Task<Void, Never>?

    deinit { calculation?.cancel() }

    private func resetCalculation() {
        calculation?.cancel()
        calculation = nil
        plottableExpr = nil
        plotBtn.isHidden = true
        resultView.text = ""
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    @objc private func dismissKeyboard() { endEditing(true) }

    private func setupUI() {
        opScroll.showsHorizontalScrollIndicator = true
        opScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        opStack.spacing = 6
        opStack.translatesAutoresizingMaskIntoConstraints = false
        opScroll.addSubview(opStack)
        NSLayoutConstraint.activate([
            opStack.topAnchor.constraint(equalTo: opScroll.contentLayoutGuide.topAnchor),
            opStack.bottomAnchor.constraint(equalTo: opScroll.contentLayoutGuide.bottomAnchor),
            opStack.leadingAnchor.constraint(equalTo: opScroll.contentLayoutGuide.leadingAnchor),
            opStack.trailingAnchor.constraint(equalTo: opScroll.contentLayoutGuide.trailingAnchor),
            opStack.heightAnchor.constraint(equalTo: opScroll.frameLayoutGuide.heightAnchor)
        ])

        for (i, op) in SFHighSchoolCalcEngine.operations.enumerated() {
            let b = SFDesignTokens.button()
            b.tag = i
            b.setTitle(op.name, for: .normal)
            b.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
            b.titleLabel?.adjustsFontForContentSizeCategory = true
            b.layer.cornerRadius = SFDesignTokens.cornerControl
            b.layer.cornerCurve = .continuous
            b.clipsToBounds = true
            b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            SFDesignTokens.padButton(b, vertical: 6, horizontal: 12)
            b.addAction(UIAction { [weak self] _ in self?.selectOp(at: i) }, for: .touchUpInside)
            opStack.addArrangedSubview(b)
        }

        SFDesignTokens.styleInput(inputField)
        inputField.addAction(UIAction { [weak self] _ in self?.resetCalculation() }, for: .editingChanged)
        inputField.accessibilityLabel = "专项计算参数"
        inputField.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .monospacedSystemFont(ofSize: 13.5, weight: .medium))
        inputField.adjustsFontForContentSizeCategory = true
        inputField.autocapitalizationType = .none
        inputField.autocorrectionType = .no
        inputField.clearButtonMode = .whileEditing
        let bar = UIToolbar()
        bar.sizeToFit()
        bar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        inputField.inputAccessoryView = bar

        hintLabel.font = .preferredFont(forTextStyle: .caption1)
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textColor = .secondaryLabel
        hintLabel.numberOfLines = 0

        let runBtn = SFDesignTokens.button(configuration: SFDesignTokens.actionConfiguration("计算", role: .primary))
        runBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        runBtn.addAction(UIAction { [weak self] _ in self?.execute() }, for: .touchUpInside)

        plotBtn.setTitle("绘回归直线", for: .normal)
        SFDesignTokens.styleActionButton(plotBtn)
        plotBtn.backgroundColor = SFDesignTokens.selectionFill
        plotBtn.setTitleColor(SFDesignTokens.brandText, for: .normal)
        plotBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        plotBtn.isHidden = true
        plotBtn.addAction(UIAction { [weak self] _ in
            guard let expr = self?.plottableExpr else { return }
            self?.onPlotRequested?(expr)
        }, for: .touchUpInside)

        let btnRow = SFAdaptiveActionStack(arrangedSubviews: [runBtn, plotBtn])
        btnRow.minimumHorizontalWidth = 260
        btnRow.spacing = 6
        btnRow.distribution = .fillEqually

        resultView.isEditable = false
        resultView.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        resultView.adjustsFontForContentSizeCategory = true
        resultView.accessibilityLabel = "专项计算结果"
        SFDesignTokens.styleContentSurface(resultView)
        resultView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        resultView.heightAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true

        let root = UIStackView(arrangedSubviews: [opScroll, hintLabel, inputField, btnRow, resultView])
        root.axis = .vertical
        root.spacing = 7
        root.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(root)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            root.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            root.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            root.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            root.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])

        selectOp(at: 0)
    }

    private func selectOp(at idx: Int) {
        selectedOp = SFHighSchoolCalcEngine.operations[idx]
        for case let b as UIButton in opStack.arrangedSubviews {
            let active = b.tag == idx
            let fill = active ? SFDesignTokens.actionFill : UIColor.tertiarySystemFill
            let fg: UIColor = active ? SFDesignTokens.onActionFill : .label
            b.backgroundColor = fill
            b.setTitleColor(fg, for: .normal)
            b.accessibilityTraits = active ? [.button, .selected] : .button
            if var cfg = b.configuration {
                cfg.baseForegroundColor = fg
                cfg.background.backgroundColor = fill
                cfg.background.cornerRadius = SFDesignTokens.cornerControl
                b.configuration = cfg
            }
            b.configurationUpdateHandler = { button in
                let targetFill: UIColor = active
                    ? (button.isHighlighted ? SFDesignTokens.actionFillPressed : SFDesignTokens.actionFill)
                    : UIColor.tertiarySystemFill
                let targetAlpha: CGFloat = (!active && button.isHighlighted) ? 0.65 : 1.0
                if button.backgroundColor != targetFill {
                    button.backgroundColor = targetFill
                }
                if button.configuration?.background.backgroundColor != targetFill {
                    button.configuration?.background.backgroundColor = targetFill
                }
                if button.alpha != targetAlpha {
                    button.alpha = targetAlpha
                }
            }
        }
        hintLabel.text = "\(selectedOp.name) 参数格式：\(selectedOp.hint)"
        inputField.text = selectedOp.preset
        execute()
    }

    private func execute() {
        resetCalculation()
        let op = selectedOp.name
        let input = inputField.text ?? ""
        resultView.text = "计算中…"
        calculation = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) {
                SFHighSchoolCalcEngine.run(op: op, input: input)
            }
            let output = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            self?.display(output)
        }
    }

    private func display(_ out: SFHighSchoolCalcEngine.Output) {
        resultView.text = out.detail.isEmpty ? out.result : "\(out.result)\n\n\(out.detail)"
        plottableExpr = out.plottableExpression
        plotBtn.isHidden = (plottableExpr == nil)
    }
}
