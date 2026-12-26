import UIKit
import WebKit
import SFUIKitDesign

public enum SFPythonInsertion {
    case formula(String, CGSize)
    case image(String, Data)
    case text(String)
}

public final class SFPythonFloatingViewController: UIViewController, UITextViewDelegate, WKNavigationDelegate {
    public let headerView = UIStackView()
    public var usesDarkPaper: (() -> Bool)?
    public var onInsert: ((SFPythonInsertion, String) -> Void)?
    public var onUpdate: ((SFPythonInsertion, String) -> Void)? {
        didSet { update.isHidden = onUpdate == nil }
    }

    private let config: SFModalPythonConfig
    private let offlineExecutor: SFPythonExecutor
    private let modalExecutor: SFModalPythonExecutor
    private var mode: SFPythonExecutionMode
    private var activeExecutor: SFPythonExecutor {
        mode == .modalCloud ? modalExecutor : offlineExecutor
    }
    private var isExecuting = false
    private var configObserver: NSObjectProtocol?

    private let editor = UITextView()
    private let terminal = UITextView()
    private let preview = WKWebView()
    private let engineButton = UIButton(type: .system)
    private let runButton = UIButton(type: .system)
    private let resetButton = UIButton(type: .system)
    private let snippetsRow = UIStackView()
    private let update = UIButton(type: .system)
    private let insert = UIButton(type: .system)
    private let console = UIButton(type: .system)
    private let textButton = UIButton(type: .system)
    private var revision = 0
    private var output: SFPythonInsertion?
    private var ready = false
    private var pending: (() -> Void)?
    private var lastRenderableResult: SFPythonResult?
    private var lastWebCrashTime: CFTimeInterval = 0

    private let offlineExamples: [(String, String)] = [
        ("化简", "sp.simplify((x**2 - 1) / (x - 1))"),
        ("解方程", "import sympy as sp\nsp.solve(x**2 - 5*x + 6, x)"),
        ("求导", "sp.diff(sp.sin(x) * x**2, x)"),
        ("积分", "sp.integrate(x**2, (x, 0, 3))"),
        ("函数绘图", "import numpy as np\nimport matplotlib.pyplot as plt\nu = np.linspace(-3, 3, 201)\nplt.plot(u, u**2)\nplt.title(\"二次函数\")\nplt.grid(True)"),
        ("统计柱状图", "import matplotlib.pyplot as plt\nplt.bar(['甲', '乙', '丙'], [3, 7, 5])\nplt.title('分组统计')")
    ]

    private let cloudExamples: [(String, String)] = [
        ("SciPy 积分", "import numpy as np\nfrom scipy import integrate\nval, err = integrate.quad(lambda u: np.sin(u) / u if u != 0 else 1.0, 0, np.pi)\nprint(f'数值积分 = {val:.6f} (误差约 {err:.1e})')\nround(float(val), 6)"),
        ("pandas 统计", "import pandas as pd\ndf = pd.DataFrame({'语文': [82, 91, 78, 88, 95], '数学': [76, 94, 85, 89, 98]})\nprint(df.describe().round(2).to_string())"),
        ("sklearn 拟合", "import numpy as np\nimport matplotlib.pyplot as plt\nfrom sklearn.linear_model import LinearRegression\nxs = np.array([1, 2, 3, 4, 5, 6], dtype=float).reshape(-1, 1)\nys = np.array([2.1, 3.9, 6.2, 7.8, 10.3, 12.1])\nmodel = LinearRegression().fit(xs, ys)\nprint(f'斜率 k={model.coef_[0]:.3f}, 截距 b={model.intercept_:.3f}, R^2={model.score(xs, ys):.4f}')\nplt.scatter(xs, ys, label='观测数据')\nplt.plot(xs, model.predict(xs), label='线性拟合')\nplt.title('线性回归拟合')\nplt.legend()\nplt.grid(True)")
    ]

    private var visibleExamples: [(String, String)] {
        mode == .modalCloud ? (offlineExamples + cloudExamples) : offlineExamples
    }

    public var executionModeForTesting: SFPythonExecutionMode { mode }
    public var engineButtonForTesting: UIButton { engineButton }
    public var snippetTitlesForTesting: [String] {
        snippetsRow.arrangedSubviews.compactMap { ($0 as? UIButton)?.configuration?.title }
    }

    public convenience init() {
        self.init(
            config: .shared,
            offlineExecutor: SFOfflinePythonExecutor(),
            modalExecutor: SFModalPythonExecutor(config: .shared)
        )
    }

    public init(
        config: SFModalPythonConfig,
        offlineExecutor: SFPythonExecutor = SFOfflinePythonExecutor(),
        modalExecutor: SFModalPythonExecutor? = nil
    ) {
        self.config = config
        self.offlineExecutor = offlineExecutor
        self.modalExecutor = modalExecutor ?? SFModalPythonExecutor(config: config)
        self.mode = (config.executionMode == .modalCloud && config.isConfigured) ? .modalCloud : .offline
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
        modalExecutor.cancelCurrentRequest()
    }

    public override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(handleRunOrStop))]
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        headerView.isLayoutMarginsRelativeArrangement = true
        headerView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 4)
        let title = UILabel()
        title.text = "Python 演算"
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.72
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)

        engineButton.showsMenuAsPrimaryAction = true
        engineButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        engineButton.setContentHuggingPriority(.required, for: .horizontal)
        SFDesignTokens.applyNoPlatterHover(to: engineButton)
        refreshEngineButton()

        resetButton.setTitle("重置", for: .normal)
        resetButton.accessibilityLabel = "重置环境"
        resetButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        resetButton.setContentHuggingPriority(.required, for: .horizontal)
        SFDesignTokens.applyNoPlatterHover(to: resetButton)
        resetButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.activeExecutor.reset()
            self.finishExecutingState()
            self.clearOutput()
        }, for: .touchUpInside)

        runButton.setTitle("▶ 运行", for: .normal)
        runButton.accessibilityLabel = "运行代码"
        runButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        runButton.setContentHuggingPriority(.required, for: .horizontal)
        SFDesignTokens.applyNoPlatterHover(to: runButton)
        runButton.addTarget(self, action: #selector(handleRunOrStop), for: .touchUpInside)

        headerView.alignment = .center
        headerView.spacing = 6
        [title, engineButton, runButton, resetButton].forEach(headerView.addArrangedSubview)
        [engineButton, runButton, resetButton].forEach {
            $0.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }

        snippetsRow.spacing = 6
        rebuildSnippets()

        editor.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        editor.smartQuotesType = .no
        editor.smartDashesType = .no
        editor.autocorrectionType = .no
        editor.autocapitalizationType = .none
        editor.spellCheckingType = .no
        editor.smartInsertDeleteType = .no
        editor.accessibilityLabel = "Python 源码"
        editor.text = offlineExamples[1].1
        editor.delegate = self
        terminal.isEditable = false
        terminal.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        terminal.heightAnchor.constraint(lessThanOrEqualToConstant: 82).isActive = true
        terminal.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        for textView in [editor, terminal] {
            textView.backgroundColor = .secondarySystemBackground
            textView.layer.cornerRadius = 10
        }
        preview.isOpaque = false
        preview.scrollView.backgroundColor = .clear
        preview.backgroundColor = .clear
        preview.navigationDelegate = self
        preview.isUserInteractionEnabled = false
        loadPreviewHTML()
        update.setTitle("更新原卡片", for: .normal)
        update.isHidden = true
        SFDesignTokens.applyNoPlatterHover(to: update)
        update.addAction(UIAction { [weak self] _ in self?.execute(updating: true) }, for: .touchUpInside)
        SFDesignTokens.applyNoPlatterHover(to: insert)
        insert.addAction(UIAction { [weak self] _ in
            guard let self, let output = self.output else { return }
            self.onInsert?(output, self.editor.text)
        }, for: .touchUpInside)
        console.setTitle("终端", for: .normal)
        SFDesignTokens.applyNoPlatterHover(to: console)
        console.addAction(UIAction { [weak self] _ in self?.terminal.isHidden.toggle() }, for: .touchUpInside)
        textButton.setTitle("插入文本框", for: .normal)
        SFDesignTokens.applyNoPlatterHover(to: textButton)
        textButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onInsert?(.text(self.terminal.text), self.editor.text)
        }, for: .touchUpInside)
        let actions = UIStackView(arrangedSubviews: [update, insert, console, textButton])
        actions.spacing = 14
        let stack = UIStackView(arrangedSubviews: [strip(snippetsRow, 36), editor, preview, terminal, strip(actions, 40)])
        stack.axis = .vertical
        stack.spacing = 6
        let glass = SFGlassMaterialView()
        view.addSubview(glass)
        glass.contentView.addSubview(stack)
        for (child, parent, inset) in [(glass as UIView, view!, CGFloat.zero), (stack as UIView, glass.contentView, CGFloat(8))] {
            child.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
                child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
                child.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
                child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset)
            ])
        }
        let split = preview.heightAnchor.constraint(equalTo: stack.heightAnchor, multiplier: 0.38)
        split.priority = .defaultHigh
        split.isActive = true
        clearOutput()

        configObserver = NotificationCenter.default.addObserver(
            forName: .sfModalPythonConfigDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if self.mode == .modalCloud && !self.config.isConfigured {
                self.applyMode(.offline, cancelInFlight: true)
            } else {
                self.refreshEngineButton()
            }
        }
    }

    public func switchModeForTesting(_ target: SFPythonExecutionMode) {
        loadViewIfNeeded()
        applyMode(target, cancelInFlight: true)
    }

    private func refreshEngineButton() {
        let isCloud = (mode == .modalCloud)
        var cfg = UIButton.Configuration.tinted()
        cfg.title = isCloud ? "云端" : "离线"
        cfg.image = UIImage(
            systemName: isCloud ? "cloud.fill" : "cpu",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        cfg.imagePadding = 4
        cfg.cornerStyle = .capsule
        cfg.buttonSize = .small
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 8, bottom: 5, trailing: 8)
        cfg.baseForegroundColor = isCloud ? SFDesignTokens.brandText : .label
        cfg.baseBackgroundColor = isCloud ? SFDesignTokens.selectionFill : SFDesignTokens.subtleFill
        engineButton.configuration = cfg
        engineButton.accessibilityLabel = isCloud ? "当前引擎：云端 Modal" : "当前引擎：离线 CPython"
        engineButton.menu = UIMenu(title: "Python 执行引擎", children: [
            UIAction(
                title: "离线 CPython（零延迟）",
                image: UIImage(systemName: "cpu"),
                state: mode == .offline ? .on : .off
            ) { [weak self] _ in
                self?.applyMode(.offline, cancelInFlight: true)
            },
            UIAction(
                title: "云端 Modal（SciPy / pandas / sklearn）",
                image: UIImage(systemName: "cloud.fill"),
                state: mode == .modalCloud ? .on : .off
            ) { [weak self] _ in
                guard let self else { return }
                if self.config.isConfigured {
                    self.applyMode(.modalCloud, cancelInFlight: true)
                } else {
                    self.presentModalSettings(switchToCloudOnSave: true)
                }
            },
            UIAction(
                title: "配置 Modal 服务…",
                image: UIImage(systemName: "gearshape.fill")
            ) { [weak self] _ in
                self?.presentModalSettings(switchToCloudOnSave: false)
            }
        ])
    }

    private func applyMode(_ target: SFPythonExecutionMode, cancelInFlight: Bool) {
        if target == .modalCloud && !config.isConfigured {
            presentModalSettings(switchToCloudOnSave: true)
            return
        }
        let changed = (mode != target)
        if cancelInFlight && isExecuting {
            modalExecutor.cancelCurrentRequest()
            finishExecutingState()
        }
        mode = target
        _ = config.selectMode(target)
        refreshEngineButton()
        if changed {
            rebuildSnippets()
        }
    }

    private func presentModalSettings(switchToCloudOnSave: Bool) {
        let vc = SFModalPythonSettingsViewController(config: config, executor: modalExecutor)
        vc.onSaved = { [weak self] in
            guard let self else { return }
            if switchToCloudOnSave && self.config.isConfigured {
                self.applyMode(.modalCloud, cancelInFlight: true)
            } else {
                self.refreshEngineButton()
            }
        }
        vc.onConfigChanged = { [weak self] in
            guard let self else { return }
            if self.mode == .modalCloud && !self.config.isConfigured {
                self.applyMode(.offline, cancelInFlight: true)
            } else {
                self.refreshEngineButton()
            }
        }
        present(vc.makeFormSheetNavigationController(), animated: true)
    }

    private func rebuildSnippets() {
        snippetsRow.arrangedSubviews.forEach {
            snippetsRow.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        for (label, code) in visibleExamples {
            var config = UIButton.Configuration.tinted()
            config.title = label
            config.cornerStyle = .capsule
            config.buttonSize = .small
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.applySnippet(label, code: code)
                self.clearOutput()
            })
            SFDesignTokens.applyNoPlatterHover(to: button)
            snippetsRow.addArrangedSubview(button)
        }
    }

    private func strip(_ row: UIStackView, _ height: CGFloat) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        let guide = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            scroll.heightAnchor.constraint(equalToConstant: height),
            row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            row.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            row.topAnchor.constraint(equalTo: guide.topAnchor),
            row.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        ])
        return scroll
    }

    private func applySnippet(_ label: String, code: String) {
        let operations = ["化简": "sp.simplify(expr)", "解方程": "sp.solve(expr, x)",
                          "求导": "sp.diff(expr, x)", "积分": "sp.integrate(expr, x)",
                          "函数绘图": "plot_expr(expr, x)"]
        let allTemplates = offlineExamples + cloudExamples
        let lines = editor.text.components(separatedBy: "\n")
        if lines.count == 3, lines[0] == "from sympy.parsing.latex import parse_latex",
           lines[1].hasPrefix("expr = parse_latex("), operations.values.contains(lines[2]),
           let operation = operations[label] {
            editor.text = (Array(lines.prefix(2)) + [operation]).joined(separator: "\n")
        } else if allTemplates.contains(where: { $0.1 == editor.text }) {
            editor.text = code
        } else {
            editor.insertText((editor.text.isEmpty ? "" : "\n") + code + "\n")
        }
    }

    public func loadSource(_ code: String) {
        loadViewIfNeeded()
        if isExecuting {
            modalExecutor.cancelCurrentRequest()
            finishExecutingState()
        }
        editor.text = code
        activeExecutor.reset()
        clearOutput()
    }

    public func textViewDidChange(_ textView: UITextView) { clearOutput() }

    private func clearOutput() {
        revision += 1
        pending = nil
        output = nil
        lastRenderableResult = nil
        terminal.text = ""
        [insert, terminal, console, textButton, preview].forEach { $0.isHidden = true }
    }

    private func log(_ message: String) {
        terminal.text = message
        terminal.isHidden = false
        console.isHidden = false
        textButton.isHidden = false
    }

    private func finishExecutingState() {
        isExecuting = false
        runButton.isEnabled = true
        update.isEnabled = true
        runButton.setTitle("▶ 运行", for: .normal)
        runButton.accessibilityLabel = "运行代码"
    }

    @objc private func handleRunOrStop() {
        if isExecuting {
            if mode == .modalCloud {
                modalExecutor.cancelCurrentRequest()
            }
            return
        }
        execute(updating: false)
    }

    private func execute(updating: Bool) {
        guard !isExecuting else { return }
        clearOutput()
        let token = revision
        let currentMode = mode
        isExecuting = true
        update.isEnabled = false
        if currentMode == .modalCloud {
            runButton.isEnabled = true
            runButton.setTitle("■ 停止", for: .normal)
            runButton.accessibilityLabel = "停止云端运行"
            log("云端运行中…")
        } else {
            runButton.isEnabled = false
            runButton.setTitle("运行中", for: .normal)
            runButton.accessibilityLabel = "运行中"
        }
        activeExecutor.execute(editor.text) { [weak self] result in
            guard let self else { return }
            guard token == self.revision else { return }
            self.finishExecutingState()
            let text = [result.stdout, result.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
            if !text.isEmpty { self.log(text) }
            else { self.terminal.text = ""; self.terminal.isHidden = true; self.console.isHidden = true; self.textButton.isHidden = true }
            guard !result.latex.isEmpty || !result.svgs.isEmpty else {
                if text.isEmpty { self.log("执行完成，末行输入表达式可预览结果。") }
                return
            }
            self.lastRenderableResult = result
            self.preview.isHidden = false
            self.view.layoutIfNeeded()
            let render = { [weak self] in
                self?.render(result, updating: updating, token: token)
            }
            if self.ready { render() } else { self.pending = { render() } }
        }
    }

    private func loadPreviewHTML() {
        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") {
            preview.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        pending = nil
        log("无法加载离线预览资源")
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        pending?()
        pending = nil
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        pending = nil
        let now = CACurrentMediaTime()
        guard now - lastWebCrashTime > 15 else {
            log("预览渲染进程重复停止，请重新点击运行")
            return
        }
        lastWebCrashTime = now
        if let saved = lastRenderableResult {
            let token = revision
            pending = { [weak self] in
                self?.render(saved, updating: false, token: token)
            }
        }
        loadPreviewHTML()
    }

    private func render(_ result: SFPythonResult, updating: Bool, token: Int) {
        // Keep generated SVG in an image context. Never inject it as markup.
        let script = """
        document.querySelector('img')?.remove();
        document.body.classList.add('preview');
        document.getElementById('formula').style.display = svg ? 'none' : 'inline-block';
        if (!svg) return await window.__sfRenderKaTeX(latex, 22, color, true, true);
        const img = new Image();
        img.style = 'width:100vw;height:100vh;object-fit:contain';
        const themed = svg.replace('<svg ', '<svg fill="#f8fafc" ').replaceAll('#000000', '#f8fafc');
        const url = value => 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(value);
        img.src = url(dark ? themed : svg);
        await img.decode();
        document.body.appendChild(img);
        const c = document.createElement('canvas');
        c.width = 1728; c.height = 1152;
        const texture = new Image();
        texture.src = url(paperDark ? themed : svg);
        await texture.decode();
        c.getContext('2d').drawImage(texture,0,0,c.width,c.height);
        return {png:c.toDataURL('image/png').split(',')[1]};
        """
        let dark = traitCollection.userInterfaceStyle == .dark
        let svg = result.svgs.first ?? ""
        preview.callAsyncJavaScript(script, arguments: ["latex": result.latex, "svg": svg,
            "dark": dark, "paperDark": usesDarkPaper?() ?? dark,
            "color": dark ? "#f8fafc" : "#0f172a"], in: nil, in: .page) { [weak self] response in
            guard let self, token == self.revision else { return }
            let info = (try? response.get()) as? [String: Any]
            if let encoded = info?["png"] as? String {
                DispatchQueue.global(qos: .userInitiated).async {
                    let png = Data(base64Encoded: encoded)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, token == self.revision else { return }
                        guard let png else { self.log("图像转换失败"); return }
                        self.publish(.image(svg, png), title: "插入图像卡", updating: updating)
                    }
                }
            } else if info?["ok"] as? Bool == true, let w = info?["width"] as? NSNumber,
                      let h = info?["height"] as? NSNumber {
                self.publish(.formula(result.latex, CGSize(width: w.doubleValue, height: h.doubleValue)),
                             title: "插入公式卡", updating: updating)
            } else {
                self.log(info?["error"] as? String ?? "预览渲染失败")
            }
        }
    }

    private func publish(_ value: SFPythonInsertion, title: String, updating: Bool) {
        output = value
        insert.setTitle(title, for: .normal)
        insert.isHidden = false
        if updating { onUpdate?(value, editor.text) }
    }
}
