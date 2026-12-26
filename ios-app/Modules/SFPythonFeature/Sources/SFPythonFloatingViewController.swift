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

    private let executor: SFPythonExecutor = SFOfflinePythonExecutor()
    private let editor = UITextView()
    private let terminal = UITextView()
    private let preview = WKWebView()
    private let runButton = UIButton(type: .system)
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
    private let examples = [
        ("化简", "sp.simplify((x**2 - 1) / (x - 1))"),
        ("解方程", "import sympy as sp\nsp.solve(x**2 - 5*x + 6, x)"),
        ("求导", "sp.diff(sp.sin(x) * x**2, x)"),
        ("积分", "sp.integrate(x**2, (x, 0, 3))"),
        ("函数绘图", "import numpy as np\nimport matplotlib.pyplot as plt\nu = np.linspace(-3, 3, 201)\nplt.plot(u, u**2)\nplt.title(\"二次函数\")\nplt.grid(True)"),
        ("统计柱状图", "import matplotlib.pyplot as plt\nplt.bar(['甲', '乙', '丙'], [3, 7, 5])\nplt.title('分组统计')")
    ]

    public override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(runCode))]
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        headerView.isLayoutMarginsRelativeArrangement = true
        headerView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 4)
        let title = UILabel()
        title.text = "Python 演算"
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.adjustsFontSizeToFitWidth = true
        let reset = UIButton(type: .system)
        reset.setTitle("重置", for: .normal)
        reset.accessibilityLabel = "重置环境"
        reset.addAction(UIAction { [weak self] _ in
            self?.executor.reset()
            self?.clearOutput()
        }, for: .touchUpInside)
        runButton.setTitle("▶ 运行", for: .normal)
        runButton.addTarget(self, action: #selector(runCode), for: .touchUpInside)
        headerView.alignment = .center
        headerView.spacing = 8
        [title, runButton, reset].forEach(headerView.addArrangedSubview)
        [runButton, reset].forEach { $0.heightAnchor.constraint(equalToConstant: 44).isActive = true }

        let snippets = UIStackView()
        snippets.spacing = 6
        for (label, code) in examples {
            var config = UIButton.Configuration.tinted()
            config.title = label
            config.cornerStyle = .capsule
            config.buttonSize = .small
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.applySnippet(label, code: code)
                self.clearOutput()
            })
            snippets.addArrangedSubview(button)
        }

        editor.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        editor.smartQuotesType = .no
        editor.smartDashesType = .no
        editor.autocorrectionType = .no
        editor.autocapitalizationType = .none
        editor.spellCheckingType = .no
        editor.smartInsertDeleteType = .no
        editor.accessibilityLabel = "Python 源码"
        editor.text = examples[1].1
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
        update.addAction(UIAction { [weak self] _ in self?.execute(updating: true) }, for: .touchUpInside)
        insert.addAction(UIAction { [weak self] _ in
            guard let self, let output = self.output else { return }
            self.onInsert?(output, self.editor.text)
        }, for: .touchUpInside)
        console.setTitle("终端", for: .normal)
        console.addAction(UIAction { [weak self] _ in self?.terminal.isHidden.toggle() }, for: .touchUpInside)
        textButton.setTitle("插入文本框", for: .normal)
        textButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onInsert?(.text(self.terminal.text), self.editor.text)
        }, for: .touchUpInside)
        let actions = UIStackView(arrangedSubviews: [update, insert, console, textButton])
        actions.spacing = 14
        let stack = UIStackView(arrangedSubviews: [strip(snippets, 36), editor, preview, terminal, strip(actions, 40)])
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
        let lines = editor.text.components(separatedBy: "\n")
        if lines.count == 3, lines[0] == "from sympy.parsing.latex import parse_latex",
           lines[1].hasPrefix("expr = parse_latex("), operations.values.contains(lines[2]),
           let operation = operations[label] {
            editor.text = (Array(lines.prefix(2)) + [operation]).joined(separator: "\n")
        } else if examples.contains(where: { $0.1 == editor.text }) {
            editor.text = code
        } else {
            editor.insertText((editor.text.isEmpty ? "" : "\n") + code + "\n")
        }
    }

    public func loadSource(_ code: String) {
        loadViewIfNeeded()
        editor.text = code
        executor.reset()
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

    @objc private func runCode() { execute(updating: false) }

    private func execute(updating: Bool) {
        guard runButton.isEnabled else { return }
        clearOutput()
        let token = revision
        runButton.isEnabled = false
        update.isEnabled = false
        runButton.setTitle("运行中", for: .normal)
        executor.execute(editor.text) { [weak self] result in
            guard let self else { return }
            self.runButton.isEnabled = true
            self.update.isEnabled = true
            self.runButton.setTitle("▶ 运行", for: .normal)
            guard token == self.revision else { return }
            let text = [result.stdout, result.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
            if !text.isEmpty { self.log(text) }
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
