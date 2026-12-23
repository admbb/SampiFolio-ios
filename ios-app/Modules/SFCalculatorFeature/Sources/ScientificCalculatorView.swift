import UIKit
import SFModel
import SFMath
import SFUIKitDesign

/// Self-contained offline scientific expression evaluator supporting DEG/RAD modes,
/// trig/inverse-trig, logarithms, roots, factorial, percent, `π`, `e`, `Ans`,
/// and implicit multiplication (`2π`, `2(3+4)`, `(2)(3)`).
public enum ScientificExpressionEvaluator {
    public enum AngleUnit: Int {
        case deg = 0
        case rad = 1
    }

    public static func evaluate(_ raw: String, angleUnit: AngleUnit, ans: Double) -> Result<Double, SFMathError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(SFMathError("请输入表达式")) }

        let normalized = trimmed
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "√", with: "sqrt")
            .replacingOccurrences(of: "π", with: "pi")
            .replacingOccurrences(of: "²", with: "^2")
            .replacingOccurrences(of: "³", with: "^3")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")

        let tokens: [Token]
        do {
            tokens = try tokenize(normalized)
        } catch let err as SFMathError {
            return .failure(err)
        } catch {
            return .failure(SFMathError("语法错误"))
        }
        guard !tokens.isEmpty else { return .failure(SFMathError("请输入表达式")) }

        var parser = Parser(tokens: insertImplicitMultiplication(tokens), angleUnit: angleUnit, ans: ans)
        do {
            let value = try parser.parseExpression()
            guard parser.index == parser.tokens.count else {
                return .failure(SFMathError("表达式格式错误"))
            }
            guard value.isFinite else {
                return .failure(SFMathError("结果超出数值范围或未定义"))
            }
            return .success(value)
        } catch let err as SFMathError {
            return .failure(err)
        } catch {
            return .failure(SFMathError("计算错误"))
        }
    }

    /// Throwing convenience evaluator used by high-school/university special modules (`xValue` optional).
    public static func evaluate(_ raw: String, isDegrees: Bool, ans: Double, xValue: Double? = nil) throws -> Double {
        let prepared: String
        if let x = xValue {
            let pattern = #"(?<![A-Za-z])x(?![A-Za-z])"#
            if let re = try? NSRegularExpression(pattern: pattern) {
                prepared = re.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "(\(x))")
            } else {
                prepared = raw
            }
        } else {
            prepared = raw
        }
        switch evaluate(prepared, angleUnit: isDegrees ? .deg : .rad, ans: ans) {
        case .success(let v): return v
        case .failure(let e): throw e
        }
    }

    public static func formatNumber(_ value: Double) -> String {
        if !value.isFinite { return "未定义" }
        let cleaned = abs(value) < 1e-12 ? 0.0 : value
        if abs(cleaned) >= 1e12 || (abs(cleaned) > 0 && abs(cleaned) < 1e-7) {
            return String(format: "%.8g", cleaned)
        }
        let rounded = (cleaned * 1e10).rounded() / 1e10
        if rounded.rounded() == rounded && abs(rounded) < 1e15 {
            return String(format: "%.0f", rounded)
        }
        var str = String(format: "%.10f", rounded)
        while str.contains(".") && (str.hasSuffix("0") || str.hasSuffix(".")) {
            let last = str.removeLast()
            if last == "." { break }
        }
        return str
    }

    public static func toDisplayLatex(_ raw: String, result: String) -> String {
        let lhs = raw
            .replacingOccurrences(of: "×", with: "\\times ")
            .replacingOccurrences(of: "÷", with: "\\div ")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "π", with: "\\pi ")
            .replacingOccurrences(of: "√(", with: "\\sqrt{")
        let normalizedLHS = lhs.contains("\\sqrt{") ? closeUnmatchedSqrtBraces(lhs) : lhs
        return "\(normalizedLHS) = \(result)"
    }

    private static func closeUnmatchedSqrtBraces(_ s: String) -> String {
        var out = ""
        var depth = 0
        var i = s.startIndex
        while i < s.endIndex {
            if s[i...].hasPrefix("\\sqrt{") {
                out += "\\sqrt{"
                depth += 1
                i = s.index(i, offsetBy: 6)
                continue
            }
            let ch = s[i]
            if ch == "(" && depth > 0 {
                out.append(ch)
                depth += 1
            } else if ch == ")" && depth > 0 {
                depth -= 1
                out.append(depth == 0 ? "}" : ")")
            } else {
                out.append(ch)
            }
            i = s.index(after: i)
        }
        return out
    }

    private enum Token: Equatable {
        case number(Double)
        case ident(String)
        case op(Character)
        case lparen
        case rparen
        case factorial
        case percent
    }

    private static func tokenize(_ input: String) throws -> [Token] {
        var tokens: [Token] = []
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isNumber || c == "." {
                var numStr = ""
                var seenDot = false
                while i < chars.count && (chars[i].isNumber || chars[i] == ".") {
                    if chars[i] == "." {
                        if seenDot { throw SFMathError("小数点重复") }
                        seenDot = true
                    }
                    numStr.append(chars[i])
                    i += 1
                }
                // Parse optional scientific notation exponent `[eE][+-]?[0-9]+`
                // Only consume if followed by at least one digit so implicit multiplication like `2e` still works.
                if i < chars.count && (chars[i] == "e" || chars[i] == "E") {
                    var expIdx = i + 1
                    var expStr = String(chars[i])
                    if expIdx < chars.count && (chars[expIdx] == "+" || chars[expIdx] == "-") {
                        expStr.append(chars[expIdx])
                        expIdx += 1
                    }
                    let digitStart = expIdx
                    while expIdx < chars.count && chars[expIdx].isNumber {
                        expStr.append(chars[expIdx])
                        expIdx += 1
                    }
                    if expIdx > digitStart {
                        numStr.append(expStr)
                        i = expIdx
                    }
                }
                guard let val = Double(numStr) else { throw SFMathError("数字格式无效") }
                tokens.append(.number(val))
                continue
            }
            if c.isLetter {
                var ident = ""
                while i < chars.count && chars[i].isLetter {
                    ident.append(chars[i])
                    i += 1
                }
                tokens.append(.ident(ident.lowercased()))
                continue
            }
            switch c {
            case "+", "-", "*", "/", "^":
                tokens.append(.op(c))
            case "(":
                tokens.append(.lparen)
            case ")":
                tokens.append(.rparen)
            case "!":
                tokens.append(.factorial)
            case "%":
                tokens.append(.percent)
            default:
                throw SFMathError("不支持的字符：\(c)")
            }
            i += 1
        }
        return tokens
    }

    private static let functions: Set<String> = [
        "sin", "cos", "tan", "asin", "acos", "atan", "ln", "log", "sqrt", "abs", "exp"
    ]

    private static func insertImplicitMultiplication(_ tokens: [Token]) -> [Token] {
        guard tokens.count > 1 else { return tokens }
        var out: [Token] = []
        out.reserveCapacity(tokens.count + 4)
        for idx in 0..<tokens.count {
            if idx > 0 {
                let prev = tokens[idx - 1]
                let curr = tokens[idx]
                let prevEndsValue: Bool = {
                    switch prev {
                    case .number, .rparen, .factorial, .percent: return true
                    case .ident(let name): return !functions.contains(name)
                    default: return false
                    }
                }()
                let currStartsValue: Bool = {
                    switch curr {
                    case .number, .lparen, .ident: return true
                    default: return false
                    }
                }()
                if prevEndsValue && currStartsValue {
                    out.append(.op("*"))
                }
            }
            out.append(tokens[idx])
        }
        return out
    }

    private struct Parser {
        let tokens: [Token]
        let angleUnit: AngleUnit
        let ans: Double
        var index = 0

        mutating func parseExpression() throws -> Double {
            var left = try parseTerm()
            while index < tokens.count {
                if case .op(let c) = tokens[index], c == "+" || c == "-" {
                    index += 1
                    let right = try parseTerm()
                    left = (c == "+") ? (left + right) : (left - right)
                } else {
                    break
                }
            }
            return left
        }

        mutating func parseTerm() throws -> Double {
            var left = try parseUnary()
            while index < tokens.count {
                if case .op(let c) = tokens[index], c == "*" || c == "/" {
                    index += 1
                    let right = try parseUnary()
                    if c == "/" {
                        guard abs(right) > 0 else { throw SFMathError("不能除以 0") }
                        left /= right
                    } else {
                        left *= right
                    }
                } else {
                    break
                }
            }
            return left
        }

        mutating func parseUnary() throws -> Double {
            if index < tokens.count, case .op(let c) = tokens[index], c == "+" || c == "-" {
                index += 1
                let val = try parseUnary()
                return (c == "-") ? -val : val
            }
            return try parsePower()
        }

        mutating func parsePower() throws -> Double {
            let base = try parsePostfix()
            if index < tokens.count, case .op("^") = tokens[index] {
                index += 1
                let exponent = try parseUnary()
                let result = pow(base, exponent)
                guard result.isFinite else { throw SFMathError("幂运算结果未定义") }
                return result
            }
            return base
        }

        mutating func parsePostfix() throws -> Double {
            var val = try parsePrimary()
            while index < tokens.count {
                switch tokens[index] {
                case .factorial:
                    index += 1
                    val = try Self.factorial(val)
                case .percent:
                    index += 1
                    val /= 100.0
                default:
                    return val
                }
            }
            return val
        }

        mutating func parsePrimary() throws -> Double {
            guard index < tokens.count else { throw SFMathError("表达式不完整") }
            switch tokens[index] {
            case .number(let n):
                index += 1
                return n
            case .lparen:
                index += 1
                let val = try parseExpression()
                if index < tokens.count, case .rparen = tokens[index] {
                    index += 1
                } else {
                    throw SFMathError("缺少右括号 )")
                }
                return val
            case .ident(let name):
                index += 1
                switch name {
                case "pi": return .pi
                case "e": return M_E
                case "ans": return ans
                default:
                    guard functions.contains(name) else {
                        throw SFMathError(name == "x" ? "含未知数 x，请切至「工作台」" : "未知符号：\(name)")
                    }
                    let arg: Double
                    if index < tokens.count, case .lparen = tokens[index] {
                        index += 1
                        arg = try parseExpression()
                        if index < tokens.count, case .rparen = tokens[index] {
                            index += 1
                        } else {
                            throw SFMathError("缺少右括号 )")
                        }
                    } else {
                        arg = try parsePrimary()
                    }
                    return try applyFunction(name, to: arg)
                }
            default:
                throw SFMathError("表达式语法错误")
            }
        }

        private func applyFunction(_ name: String, to arg: Double) throws -> Double {
            let radScale: Double = (angleUnit == .deg) ? (.pi / 180.0) : 1.0
            let invScale: Double = (angleUnit == .deg) ? (180.0 / .pi) : 1.0
            switch name {
            case "sin": return sin(arg * radScale)
            case "cos": return cos(arg * radScale)
            case "tan":
                let r = arg * radScale
                if abs(cos(r)) < 1e-12 { throw SFMathError("tan 在此处未定义") }
                return tan(r)
            case "asin":
                guard arg >= -1 && arg <= 1 else { throw SFMathError("asin 定义域为 [-1, 1]") }
                return asin(arg) * invScale
            case "acos":
                guard arg >= -1 && arg <= 1 else { throw SFMathError("acos 定义域为 [-1, 1]") }
                return acos(arg) * invScale
            case "atan": return atan(arg) * invScale
            case "ln":
                guard arg > 0 else { throw SFMathError("ln 参数须 > 0") }
                return log(arg)
            case "log":
                guard arg > 0 else { throw SFMathError("log 参数须 > 0") }
                return log10(arg)
            case "sqrt":
                guard arg >= 0 else { throw SFMathError("平方根参数须 ≥ 0") }
                return sqrt(arg)
            case "abs": return abs(arg)
            case "exp": return exp(arg)
            default: throw SFMathError("未知函数：\(name)")
            }
        }

        private static func factorial(_ n: Double) throws -> Double {
            guard n >= 0, n <= 170, n.rounded() == n else {
                throw SFMathError("阶乘仅支持 0–170 的整数")
            }
            if n <= 1 { return 1 }
            var acc = 1.0
            var k = 2
            while k <= Int(n) {
                acc *= Double(k)
                k += 1
            }
            return acc
        }
    }
}

/// Pure UIKit floating scientific calculator matching Android `CalculatorSheet` keypad layout:
/// live expression preview, DEG/RAD switch, history chips, scientific function rows,
/// 0–9 numeric keypad, and one-tap formula insertion / jump to Calculus Workbench.
public final class ScientificCalculatorView: UIView {
    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onOpenWorkbench: ((String) -> Void)?

    private let tabSeg = UISegmentedControl(items: ["计算", "方程", "取值表", "矩阵", "专项"])
    private let calcContainer = UIStackView()
    private let eqPanel = CalcEquationSolverPanelView()
    private let tablePanel = CalcTablePanelView()
    private let matrixPanel = CalcMatrixPanelView()
    private let specialPanel = CalcSpecialPanelView()

    private let angleSeg = UISegmentedControl(items: ["DEG", "RAD"])
    private let historyScroll = UIScrollView()
    private let historyStack = UIStackView()
    private let expressionField = UITextField()
    private let resultLabel = UILabel()
    private var digitButtons: [UIButton] = []

    private var lastAnswer: Double = 0
    private var committed = false
    private var historySeq = 0
    private var historyItems: [(id: Int, expr: String, result: String)] = []

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = SFDesignTokens.formBackground
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func setupUI() {
        // 1. Top control bar: DEG/RAD + Workbench button
        angleSeg.selectedSegmentIndex = 0
        angleSeg.accessibilityLabel = "角度单位"
        angleSeg.addAction(UIAction { [weak self] _ in
            self?.refreshPreview()
        }, for: .valueChanged)

        let workbenchBtn = UIButton(type: .system)
        workbenchBtn.setTitle("求导 / 绘图", for: .normal)
        workbenchBtn.setImage(UIImage(systemName: "chart.xyaxis.line", withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .small)), for: .normal)
        workbenchBtn.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
        workbenchBtn.titleLabel?.adjustsFontForContentSizeCategory = true
        workbenchBtn.tintColor = SFDesignTokens.accent
        workbenchBtn.backgroundColor = SFDesignTokens.accent.withAlphaComponent(0.12)
        workbenchBtn.layer.cornerRadius = 16
        workbenchBtn.accessibilityLabel = "打开求导与绘图工作台"
        workbenchBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        SFDesignTokens.padButton(workbenchBtn, vertical: 6, horizontal: 10)
        workbenchBtn.addAction(UIAction { [weak self] _ in
            let expr = self?.expressionField.text ?? ""
            self?.onOpenWorkbench?(expr)
        }, for: .touchUpInside)

        let modeBar = UIStackView(arrangedSubviews: [angleSeg, UIView(), workbenchBtn])
        modeBar.alignment = .center
        modeBar.spacing = 8

        // 2. Display card (expression + live preview + history strip)
        let displayCard = UIView()
        SFDesignTokens.styleContentSurface(displayCard)

        historyScroll.showsHorizontalScrollIndicator = false
        historyScroll.isHidden = true
        historyStack.axis = .horizontal
        historyStack.spacing = 6
        historyStack.translatesAutoresizingMaskIntoConstraints = false
        historyScroll.addSubview(historyStack)
        historyScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        expressionField.placeholder = "输入算式或点击下方按键"
        expressionField.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: .monospacedSystemFont(ofSize: 20, weight: .medium))
        expressionField.adjustsFontForContentSizeCategory = true
        expressionField.textColor = .label
        expressionField.textAlignment = .right
        expressionField.autocapitalizationType = .none
        expressionField.autocorrectionType = .no
        expressionField.accessibilityLabel = "计算表达式"
        expressionField.inputView = UIView() // Prefer on-screen keypad while still allowing cursor placement & paste
        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        expressionField.inputAccessoryView = toolbar
        expressionField.addAction(UIAction { [weak self] _ in
            self?.committed = false
            self?.refreshPreview()
        }, for: .editingChanged)

        resultLabel.text = "0"
        resultLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .monospacedDigitSystemFont(ofSize: 26, weight: .bold))
        resultLabel.adjustsFontForContentSizeCategory = true
        resultLabel.textColor = SFDesignTokens.accent
        resultLabel.textAlignment = .right
        resultLabel.adjustsFontSizeToFitWidth = true
        resultLabel.minimumScaleFactor = 0.55
        resultLabel.accessibilityLabel = "计算结果"

        let displayStack = UIStackView(arrangedSubviews: [historyScroll, expressionField, resultLabel])
        displayStack.axis = .vertical
        displayStack.spacing = 4
        displayStack.translatesAutoresizingMaskIntoConstraints = false
        displayCard.addSubview(displayStack)
        NSLayoutConstraint.activate([
            displayStack.topAnchor.constraint(equalTo: displayCard.topAnchor, constant: 10),
            displayStack.bottomAnchor.constraint(equalTo: displayCard.bottomAnchor, constant: -10),
            displayStack.leadingAnchor.constraint(equalTo: displayCard.leadingAnchor, constant: 12),
            displayStack.trailingAnchor.constraint(equalTo: displayCard.trailingAnchor, constant: -12),
            historyStack.topAnchor.constraint(equalTo: historyScroll.contentLayoutGuide.topAnchor),
            historyStack.bottomAnchor.constraint(equalTo: historyScroll.contentLayoutGuide.bottomAnchor),
            historyStack.leadingAnchor.constraint(equalTo: historyScroll.contentLayoutGuide.leadingAnchor),
            historyStack.trailingAnchor.constraint(equalTo: historyScroll.contentLayoutGuide.trailingAnchor),
            historyStack.heightAnchor.constraint(equalTo: historyScroll.frameLayoutGuide.heightAnchor),
            expressionField.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            resultLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
        ])

        // 3. Scientific function keypad (4 rows × 5 cols)
        let sciRows: [[String]] = [
            ["sin(", "cos(", "tan(", "ln(", "log("],
            ["asin(", "acos(", "atan(", "√(", "x²"],
            ["π", "e", "^", "(", ")"],
            ["x", "!", "abs(", "%", "exp("]
        ]

        // 4. Primary numeric & operator keypad (4 rows × 5 cols)
        let numRows: [[String]] = [
            ["7", "8", "9", "⌫", "AC"],
            ["4", "5", "6", "×", "÷"],
            ["1", "2", "3", "+", "−"],
            ["0", ".", "Ans", "插公式", "="]
        ]

        let keypadStack = UIStackView()
        keypadStack.axis = .vertical
        keypadStack.spacing = 6

        for row in sciRows {
            keypadStack.addArrangedSubview(makeKeyRow(row, height: 44, isScientific: true))
        }
        keypadStack.setCustomSpacing(10, after: keypadStack.arrangedSubviews.last!)
        for row in numRows {
            keypadStack.addArrangedSubview(makeKeyRow(row, height: 44, isScientific: false))
        }

        tabSeg.selectedSegmentIndex = 0
        tabSeg.accessibilityLabel = "计算器模式"
        tabSeg.addAction(UIAction { [weak self] _ in self?.switchTab() }, for: .valueChanged)

        eqPanel.onInsertFormula = { [weak self] item in self?.onInsertFormula?(item) }
        tablePanel.onPlotRequested = { [weak self] expr in self?.onOpenWorkbench?(expr) }
        tablePanel.onInsertFormula = { [weak self] item in self?.onInsertFormula?(item) }
        matrixPanel.onInsertFormula = { [weak self] item in self?.onInsertFormula?(item) }
        specialPanel.onPlotRequested = { [weak self] expr in self?.onOpenWorkbench?(expr) }

        calcContainer.axis = .vertical
        calcContainer.spacing = 10
        calcContainer.translatesAutoresizingMaskIntoConstraints = false
        calcContainer.addArrangedSubview(modeBar)
        calcContainer.addArrangedSubview(displayCard)
        calcContainer.addArrangedSubview(keypadStack)

        let calcScroll = UIScrollView()
        calcScroll.keyboardDismissMode = .interactive
        calcScroll.translatesAutoresizingMaskIntoConstraints = false
        calcScroll.addSubview(calcContainer)
        NSLayoutConstraint.activate([
            calcContainer.topAnchor.constraint(equalTo: calcScroll.contentLayoutGuide.topAnchor),
            calcContainer.bottomAnchor.constraint(equalTo: calcScroll.contentLayoutGuide.bottomAnchor, constant: -8),
            calcContainer.leadingAnchor.constraint(equalTo: calcScroll.contentLayoutGuide.leadingAnchor),
            calcContainer.trailingAnchor.constraint(equalTo: calcScroll.contentLayoutGuide.trailingAnchor),
            calcContainer.widthAnchor.constraint(equalTo: calcScroll.frameLayoutGuide.widthAnchor)
        ])

        let contentStack = UIStackView(arrangedSubviews: [calcScroll, eqPanel, tablePanel, matrixPanel, specialPanel])
        contentStack.axis = .vertical
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        tabSeg.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tabSeg)
        addSubview(contentStack)

        NSLayoutConstraint.activate([
            tabSeg.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 10),
            tabSeg.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 10),
            tabSeg.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -10),
            contentStack.topAnchor.constraint(equalTo: tabSeg.bottomAnchor, constant: 10),
            contentStack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 10),
            contentStack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -10),
            contentStack.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor, constant: -10)
        ])
        switchTab()
    }

    @objc private func dismissKeyboard() { endEditing(true) }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        let border = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        for btn in digitButtons {
            btn.layer.borderColor = border
        }
    }

    private func switchTab() {
        let idx = tabSeg.selectedSegmentIndex
        if let calcScroll = calcContainer.superview {
            calcScroll.isHidden = (idx != 0)
        }
        eqPanel.isHidden = (idx != 1)
        tablePanel.isHidden = (idx != 2)
        matrixPanel.isHidden = (idx != 3)
        specialPanel.isHidden = (idx != 4)
    }

    private func makeKeyRow(_ keys: [String], height: CGFloat, isScientific: Bool) -> UIStackView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.distribution = .fillEqually
        for key in keys {
            let btn = UIButton(type: .system)
            btn.setTitle(key, for: .normal)
            btn.layer.cornerRadius = 16
            btn.layer.cornerCurve = .continuous
            btn.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
            btn.titleLabel?.adjustsFontSizeToFitWidth = true
            btn.titleLabel?.minimumScaleFactor = 0.72
            btn.titleLabel?.adjustsFontForContentSizeCategory = true
            btn.accessibilityLabel = {
                switch key {
                case "⌫": return "退格"
                case "AC": return "清空"
                case "=": return "等于"
                case "插公式": return "插入公式到画布"
                case "√(": return "平方根"
                case "x²": return "平方"
                case "π": return "圆周率派"
                case "Ans": return "上次结果"
                default: return key
                }
            }()

            let (bg, fg, weight): (UIColor, UIColor, UIFont.Weight) = {
                if key == "=" {
                    return (SFDesignTokens.primaryFill, .white, .bold)
                }
                if key == "AC" {
                    return (SFDesignTokens.accentRose.withAlphaComponent(0.16), SFDesignTokens.accentRose, .semibold)
                }
                if key == "插公式" {
                    return (SFDesignTokens.accentIndigo.withAlphaComponent(0.15), SFDesignTokens.accentIndigo, .semibold)
                }
                if key == "⌫" {
                    return (SFDesignTokens.accentAmber.withAlphaComponent(0.14), SFDesignTokens.accentAmber, .semibold)
                }
                if ["+", "−", "×", "÷"].contains(key) {
                    return (SFDesignTokens.accent.withAlphaComponent(0.12), SFDesignTokens.accent, .semibold)
                }
                if key.count == 1 && (key.first!.isNumber || key == ".") {
                    return (SFDesignTokens.surfaceElevated, .label, .semibold)
                }
                return (UIColor.tertiarySystemFill, .label, .medium)
            }()

            btn.backgroundColor = bg
            btn.setTitleColor(fg, for: .normal)
            let baseSize: CGFloat = isScientific ? 13 : (key.count > 2 ? 13 : 18)
            btn.titleLabel?.font = UIFontMetrics(forTextStyle: isScientific ? .footnote : .body).scaledFont(for: .systemFont(ofSize: baseSize, weight: weight))
            if !isScientific && key.count == 1 && key.first!.isNumber {
                btn.layer.borderWidth = 0.5
                btn.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
                digitButtons.append(btn)
            }
            btn.addAction(UIAction { [weak self] _ in
                self?.handleKey(key)
            }, for: .touchUpInside)
            row.addArrangedSubview(btn)
        }
        return row
    }

    private func handleKey(_ key: String) {
        switch key {
        case "AC":
            expressionField.text = ""
            resultLabel.text = "0"
            resultLabel.textColor = SFDesignTokens.accent
            committed = false
        case "⌫":
            var text = expressionField.text ?? ""
            if !text.isEmpty {
                let funcs = ["asin(", "acos(", "atan(", "sqrt(", "abs(", "exp(", "sin(", "cos(", "tan(", "log(", "ln(", "Ans", "√("]
                if let matched = funcs.first(where: { text.hasSuffix($0) }) {
                    text.removeLast(matched.count)
                } else {
                    text.removeLast()
                }
            }
            expressionField.text = text
            committed = false
            refreshPreview()
        case "=":
            commitEvaluation()
        case "插公式":
            let expr = (expressionField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !expr.isEmpty else { return }
            let unit = ScientificExpressionEvaluator.AngleUnit(rawValue: angleSeg.selectedSegmentIndex) ?? .deg
            let latex: String
            if case .success(let val) = ScientificExpressionEvaluator.evaluate(expr, angleUnit: unit, ans: lastAnswer) {
                latex = ScientificExpressionEvaluator.toDisplayLatex(expr, result: ScientificExpressionEvaluator.formatNumber(val))
            } else {
                latex = expr
            }
            onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 120, y: 200, width: 380, height: 72), latex: latex, fontSize: 32))
        case "x²":
            appendToken("^2")
        default:
            appendToken(key)
        }
    }

    private func appendToken(_ token: String) {
        let isBinaryOp = ["+", "−", "×", "÷", "^", "!"].contains(token)
        if committed {
            expressionField.text = isBinaryOp ? "Ans" : ""
            committed = false
        }
        let current = expressionField.text ?? ""
        expressionField.text = current + token
        refreshPreview()
    }

    private func containsVariableX(_ expr: String) -> Bool {
        let stripped = expr.lowercased().replacingOccurrences(of: "exp", with: "")
        return stripped.contains("x")
    }

    private func expandHistoryRefs(in raw: String) -> String {
        var out = raw
        for item in historyItems {
            out = out.replacingOccurrences(of: "#\(item.id)", with: "(\(item.result))")
        }
        return out
    }

    private func refreshPreview() {
        let expr = (expressionField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else {
            resultLabel.text = "0"
            resultLabel.textColor = SFDesignTokens.accent
            return
        }
        if containsVariableX(expr) {
            resultLabel.text = "含 x · 点「求导 / 绘图」"
            resultLabel.textColor = .secondaryLabel
            return
        }
        let unit = ScientificExpressionEvaluator.AngleUnit(rawValue: angleSeg.selectedSegmentIndex) ?? .deg
        switch ScientificExpressionEvaluator.evaluate(expandHistoryRefs(in: expr), angleUnit: unit, ans: lastAnswer) {
        case .success(let val):
            resultLabel.text = "= \(ScientificExpressionEvaluator.formatNumber(val))"
            resultLabel.textColor = SFDesignTokens.accent
        case .failure:
            resultLabel.text = "…"
            resultLabel.textColor = .secondaryLabel
        }
    }

    private func commitEvaluation() {
        let expr = (expressionField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else { return }
        if containsVariableX(expr) {
            onOpenWorkbench?(expr)
            return
        }
        let unit = ScientificExpressionEvaluator.AngleUnit(rawValue: angleSeg.selectedSegmentIndex) ?? .deg
        switch ScientificExpressionEvaluator.evaluate(expandHistoryRefs(in: expr), angleUnit: unit, ans: lastAnswer) {
        case .success(let val):
            let formatted = ScientificExpressionEvaluator.formatNumber(val)
            lastAnswer = val
            committed = true
            resultLabel.text = formatted
            resultLabel.textColor = SFDesignTokens.accent
            pushHistory(expr: expr, result: formatted)
        case .failure(let err):
            resultLabel.text = err.message
            resultLabel.textColor = SFDesignTokens.accentRose
        }
    }

    private func pushHistory(expr: String, result: String) {
        historySeq += 1
        historyItems.insert((historySeq, expr, result), at: 0)
        if historyItems.count > 12 {
            historyItems = Array(historyItems.prefix(12))
        }
        historyStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in historyItems {
            let chip = UIButton(type: .system)
            chip.setTitle("#\(item.id) \(item.expr) = \(item.result)", for: .normal)
            chip.titleLabel?.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .monospacedSystemFont(ofSize: 11, weight: .medium))
            chip.titleLabel?.adjustsFontForContentSizeCategory = true
            chip.setTitleColor(.secondaryLabel, for: .normal)
            chip.backgroundColor = UIColor.tertiarySystemFill
            chip.layer.cornerRadius = 8
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            chip.accessibilityLabel = "历史记录 \(item.id)：\(item.expr) 等于 \(item.result)"
            SFDesignTokens.padButton(chip, vertical: 6, horizontal: 10)
            chip.addAction(UIAction { [weak self] _ in
                self?.expressionField.text = item.expr
                self?.committed = false
                self?.refreshPreview()
            }, for: .touchUpInside)
            chip.menu = UIMenu(children: [
                UIAction(title: "回填表达式") { [weak self] _ in
                    self?.expressionField.text = item.expr
                    self?.committed = false
                    self?.refreshPreview()
                },
                UIAction(title: "插入引用 #\(item.id)") { [weak self] _ in
                    guard let self = self else { return }
                    self.expressionField.text = (self.expressionField.text ?? "") + "#\(item.id)"
                    self.committed = false
                    self.refreshPreview()
                }
            ])
            historyStack.addArrangedSubview(chip)
        }
        historyScroll.isHidden = historyItems.isEmpty
    }
}
