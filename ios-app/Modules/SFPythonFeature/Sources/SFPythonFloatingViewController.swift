import UIKit
import WebKit
import SFUIKitDesign

public enum SFPythonInsertion {
    case formula(String, CGSize)
    case image(String, Data)
    case text(String)
}

public final class SFPythonFloatingViewController: UIViewController, UITextViewDelegate, WKNavigationDelegate {
    public var guideTargets: [UIView] { [runButton, resultCard] }
    public var onExecutionResult: ((UIView) -> Void)?
    public let headerView = UIStackView()
    public var usesDarkPaper: (() -> Bool)?
    public var onInsert: ((SFPythonInsertion, String) -> Void)?
    public var onUpdate: ((SFPythonInsertion, String) -> Void)? {
        didSet {
            update.isHidden = onUpdate == nil
            refreshFooterActions()
        }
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

    private let headerIcon = UIImageView()
    private let headerTitle = UILabel()
    private let engineButton = SFDesignTokens.button()
    private let engineChevron = UIImageView()
    private let runButton = SFDesignTokens.button()
    private let resetButton = SFDesignTokens.compactButton()
    private let headerDivider = UIView()

    private let snippetsRow = UIStackView()
    private var selectedSnippetTitle: String? = "解方程"

    private let editorCard = UIView()
    private let editorTopBar = UIView()
    private let editorTopLabel = UILabel()
    private let editorCopyButton = SFDesignTokens.compactButton()
    private let editorClearButton = SFDesignTokens.compactButton()
    private let editorTopDivider = UIView()
    private let editor = UITextView()

    private let resultCard = UIView()
    private let previewHost = UIView()
    private let preview = WKWebView()
    private let emptyPreviewView = UIStackView()
    private let emptyPreviewIcon = UIImageView()
    private let emptyPreviewLabel = UILabel()
    private let terminalDivider = UIView()
    private let terminal = UITextView()

    private let update = SFDesignTokens.button()
    private let insert = SFDesignTokens.button()
    private let console = SFDesignTokens.button()
    private let textButton = SFDesignTokens.button()

    private var revision = 0
    private var output: SFPythonInsertion?
    private var currentInsertTitle = "插入图像"
    private var isTerminalExpanded = false
    private var terminalStdout = ""
    private var terminalStderr = ""
    private var terminalStatusNote = ""
    private var ready = false
    private var previewNavigation: WKNavigation?
    private var updateOnRender = false
    private var pending: (() -> Void)?
    private var lastRenderableResult: SFPythonResult?
    private var lastWebCrashTime: CFTimeInterval?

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

    private var visibleExamples: [(title: String, code: String, isCloudExclusive: Bool)] {
        let offline = offlineExamples.map { ($0.0, $0.1, false) }
        guard mode == .modalCloud else { return offline }
        return offline + cloudExamples.map { ($0.0, $0.1, true) }
    }

    public var executionModeForTesting: SFPythonExecutionMode { mode }
    public var engineButtonForTesting: UIButton { engineButton }
    public var snippetTitlesForTesting: [String] {
        snippetsRow.arrangedSubviews.compactMap { ($0 as? UIButton)?.configuration?.title }
    }
    public var emptyPreviewHiddenForTesting: Bool { emptyPreviewView.isHidden }
    public var terminalAttributedTextForTesting: NSAttributedString { terminal.attributedText }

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

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = headerView.bounds.width
        guard width > 0 else { return }
        let buttonWidth = engineButton.intrinsicContentSize.width + runButton.intrinsicContentSize.width
        let remaining = width - buttonWidth - 32 - 1 - 18 - 32
        if headerIcon.isHidden != (remaining < 116) { headerIcon.isHidden = remaining < 116 }
        if headerTitle.isHidden != (remaining < 46) { headerTitle.isHidden = remaining < 46 }
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        configureHeader()
        configureSnippetsStrip()
        configureEditorCard()
        configureResultCard()
        configureFooter()

        let bodyStack = UIStackView(arrangedSubviews: [editorCard, resultCard])
        bodyStack.axis = .vertical
        bodyStack.spacing = 8

        let rootStack = UIStackView(arrangedSubviews: [
            strip(snippetsRow, 32),
            bodyStack,
            makeFooterBar()
        ])
        rootStack.axis = .vertical
        rootStack.spacing = 8
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10)
        ])

        let split = resultCard.heightAnchor.constraint(equalTo: bodyStack.heightAnchor, multiplier: 0.42)
        split.priority = .defaultHigh
        split.isActive = true

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
                (controller: Self, _) in
                controller.applyThemeColors()
            }
        }

        clearOutput()
        applyThemeColors()

        configObserver = NotificationCenter.default.addObserver(
            forName: .sfModalPythonConfigDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self, let config = notification.object as? SFModalPythonConfig, config === self.config else { return }
            if self.mode == .modalCloud && !self.config.isConfigured {
                self.applyMode(.offline)
            } else {
                self.refreshEngineButton()
            }
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard #unavailable(iOS 17.0) else { return }
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            applyThemeColors()
        }
    }

    public func switchModeForTesting(_ target: SFPythonExecutionMode) {
        loadViewIfNeeded()
        applyMode(target)
    }

    // MARK: - Appearance & Tokens

    private var isDarkInterface: Bool {
        traitCollection.userInterfaceStyle == .dark
    }

    private func brandSoftFill() -> UIColor {
        SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)
            .withAlphaComponent(isDarkInterface ? 0.22 : 0.14)
    }

    private func neutralCircleFill() -> UIColor {
        UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
    }

    private func applyThemeColors() {
        let hairline = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection)
        let elevated = SFDesignTokens.surfaceElevated.resolvedColor(with: traitCollection)
        let brand = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)

        headerIcon.tintColor = brand
        headerTitle.textColor = .label
        headerDivider.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.55)

        resetButton.backgroundColor = neutralCircleFill()
        resetButton.tintColor = .label

        editorCard.backgroundColor = isDarkInterface ? elevated : .white
        editorCard.layer.borderColor = hairline.cgColor
        editorTopDivider.backgroundColor = hairline
        editorTopLabel.textColor = .secondaryLabel
        editorCopyButton.tintColor = .secondaryLabel
        editorClearButton.tintColor = .secondaryLabel
        editor.textColor = .label

        resultCard.backgroundColor = isDarkInterface
            ? elevated
            : UIColor(red: 0.969, green: 0.973, blue: 0.965, alpha: 1.0)
        resultCard.layer.borderColor = hairline.cgColor
        emptyPreviewIcon.tintColor = .tertiaryLabel
        emptyPreviewLabel.textColor = .secondaryLabel
        terminalDivider.backgroundColor = hairline

        refreshEngineButton()
        refreshRunButton()
        refreshSnippetStyles()
        refreshFooterActions()
        renderTerminalText()
    }

    // MARK: - View Construction

    private func configureHeader() {
        headerView.axis = .horizontal
        headerView.alignment = .center
        headerView.spacing = 6
        headerView.isLayoutMarginsRelativeArrangement = true
        headerView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 6)

        headerIcon.image = UIImage(
            systemName: "chevron.left.forwardslash.chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        headerIcon.contentMode = .scaleAspectFit
        headerIcon.setContentHuggingPriority(.required, for: .horizontal)
        headerIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        headerTitle.text = "Python 演算"
        SFDesignTokens.styleToolTitle(headerTitle)
        headerTitle.textColor = .label
        headerTitle.adjustsFontSizeToFitWidth = true
        headerTitle.minimumScaleFactor = 0.72
        headerTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerTitle.setContentHuggingPriority(.defaultLow, for: .horizontal)

        engineButton.showsMenuAsPrimaryAction = true
        engineButton.titleLabel?.adjustsFontSizeToFitWidth = true
        engineButton.titleLabel?.minimumScaleFactor = 0.75
        engineButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        engineButton.setContentHuggingPriority(.required, for: .horizontal)
        engineButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        SFDesignTokens.applyNoPlatterHover(to: engineButton)

        engineChevron.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9.5, weight: .bold)
        )
        engineChevron.contentMode = .scaleAspectFit
        engineChevron.isUserInteractionEnabled = false
        engineChevron.translatesAutoresizingMaskIntoConstraints = false
        engineButton.addSubview(engineChevron)
        NSLayoutConstraint.activate([
            engineChevron.trailingAnchor.constraint(equalTo: engineButton.trailingAnchor, constant: -9),
            engineChevron.centerYAnchor.constraint(equalTo: engineButton.centerYAnchor)
        ])

        SFDesignTokens.styleHeaderAction(resetButton, symbol: "arrow.counterclockwise", label: "重置环境")
        resetButton.clipsToBounds = true
        resetButton.widthAnchor.constraint(equalToConstant: 32).isActive = true
        resetButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        resetButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        resetButton.setContentHuggingPriority(.required, for: .horizontal)
        SFDesignTokens.applyNoPlatterHover(to: resetButton)
        resetButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.activeExecutor.reset()
            self.finishExecutingState()
            self.clearOutput()
        }, for: .touchUpInside)

        runButton.accessibilityLabel = "运行代码"
        runButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        runButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        runButton.setContentHuggingPriority(.required, for: .horizontal)
        SFDesignTokens.applyNoPlatterHover(to: runButton)
        runButton.addTarget(self, action: #selector(handleRunOrStop), for: .touchUpInside)

        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        headerDivider.heightAnchor.constraint(equalToConstant: 16).isActive = true

        [headerIcon, headerTitle, engineButton, resetButton, runButton, headerDivider].forEach {
            headerView.addArrangedSubview($0)
        }
        headerView.setCustomSpacing(8, after: runButton)

        refreshEngineButton()
        refreshRunButton()
    }

    private func configureSnippetsStrip() {
        snippetsRow.axis = .horizontal
        snippetsRow.alignment = .center
        snippetsRow.spacing = 6
        rebuildSnippets()
    }

    private func configureEditorCard() {
        editorCard.layer.cornerRadius = 14
        editorCard.layer.cornerCurve = .continuous
        editorCard.layer.borderWidth = 0.5
        editorCard.clipsToBounds = true

        editorTopBar.translatesAutoresizingMaskIntoConstraints = false
        editorTopLabel.text = "源码 · ⌘↵ 运行"
        editorTopLabel.font = .systemFont(ofSize: 11, weight: .medium)
        editorTopLabel.translatesAutoresizingMaskIntoConstraints = false

        configureMicroEditorButton(editorCopyButton, symbol: "doc.on.doc", label: "复制源码") { [weak self] in
            guard let self else { return }
            UIPasteboard.general.string = self.editor.text
        }
        configureMicroEditorButton(editorClearButton, symbol: "trash", label: "清空源码") { [weak self] in
            guard let self else { return }
            self.editor.text = ""
            self.selectedSnippetTitle = nil
            self.refreshSnippetStyles()
            self.clearOutput()
        }

        editorTopBar.addSubview(editorTopLabel)
        editorTopBar.addSubview(editorCopyButton)
        editorTopBar.addSubview(editorClearButton)

        editorTopDivider.translatesAutoresizingMaskIntoConstraints = false

        editor.backgroundColor = .clear
        editor.textContainerInset = UIEdgeInsets(top: 8, left: 10, bottom: 10, right: 10)
        editor.font = .monospacedSystemFont(ofSize: 13.5, weight: .regular)
        editor.smartQuotesType = .no
        editor.smartDashesType = .no
        editor.autocorrectionType = .no
        editor.autocapitalizationType = .none
        editor.spellCheckingType = .no
        editor.smartInsertDeleteType = .no
        editor.accessibilityLabel = "Python 源码"
        editor.text = offlineExamples[1].1
        editor.delegate = self
        editor.translatesAutoresizingMaskIntoConstraints = false

        editorCard.addSubview(editorTopBar)
        editorCard.addSubview(editorTopDivider)
        editorCard.addSubview(editor)

        NSLayoutConstraint.activate([
            editorTopBar.topAnchor.constraint(equalTo: editorCard.topAnchor),
            editorTopBar.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor),
            editorTopBar.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor),
            editorTopBar.heightAnchor.constraint(equalToConstant: 44),

            editorTopLabel.leadingAnchor.constraint(equalTo: editorTopBar.leadingAnchor, constant: 12),
            editorTopLabel.trailingAnchor.constraint(lessThanOrEqualTo: editorCopyButton.leadingAnchor, constant: -6),
            editorTopLabel.centerYAnchor.constraint(equalTo: editorTopBar.centerYAnchor),

            editorClearButton.trailingAnchor.constraint(equalTo: editorTopBar.trailingAnchor, constant: -10),
            editorClearButton.centerYAnchor.constraint(equalTo: editorTopBar.centerYAnchor),

            editorCopyButton.trailingAnchor.constraint(equalTo: editorClearButton.leadingAnchor, constant: -20),
            editorCopyButton.centerYAnchor.constraint(equalTo: editorTopBar.centerYAnchor),

            editorTopDivider.topAnchor.constraint(equalTo: editorTopBar.bottomAnchor),
            editorTopDivider.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor),
            editorTopDivider.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor),
            editorTopDivider.heightAnchor.constraint(equalToConstant: 0.5),

            editor.topAnchor.constraint(equalTo: editorTopDivider.bottomAnchor),
            editor.leadingAnchor.constraint(equalTo: editorCard.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: editorCard.trailingAnchor),
            editor.bottomAnchor.constraint(equalTo: editorCard.bottomAnchor)
        ])
    }

    private func configureMicroEditorButton(_ button: UIButton, symbol: String, label: String, action: @escaping () -> Void) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setImage(
            UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)),
            for: .normal
        )
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        SFDesignTokens.applyIconInteraction(to: button, tooltip: label)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private func configureResultCard() {
        resultCard.layer.cornerRadius = 14
        resultCard.layer.cornerCurve = .continuous
        resultCard.layer.borderWidth = 0.5
        resultCard.clipsToBounds = true

        previewHost.backgroundColor = .clear
        previewHost.translatesAutoresizingMaskIntoConstraints = false

        preview.isOpaque = false
        preview.scrollView.backgroundColor = .clear
        preview.backgroundColor = .clear
        preview.navigationDelegate = self
        preview.isUserInteractionEnabled = false
        preview.translatesAutoresizingMaskIntoConstraints = false
        loadPreviewHTML()

        emptyPreviewIcon.image = UIImage(
            systemName: "function",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        )
        emptyPreviewIcon.contentMode = .scaleAspectFit

        emptyPreviewLabel.text = "点击「运行」或选择上方模板开始演算"
        emptyPreviewLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        emptyPreviewLabel.textAlignment = .center
        emptyPreviewLabel.numberOfLines = 0

        emptyPreviewView.axis = .vertical
        emptyPreviewView.alignment = .center
        emptyPreviewView.spacing = 6
        emptyPreviewView.isUserInteractionEnabled = false
        emptyPreviewView.translatesAutoresizingMaskIntoConstraints = false
        emptyPreviewView.addArrangedSubview(emptyPreviewIcon)
        emptyPreviewView.addArrangedSubview(emptyPreviewLabel)

        previewHost.addSubview(preview)
        previewHost.addSubview(emptyPreviewView)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: previewHost.topAnchor),
            preview.leadingAnchor.constraint(equalTo: previewHost.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: previewHost.trailingAnchor),
            preview.bottomAnchor.constraint(equalTo: previewHost.bottomAnchor),

            emptyPreviewView.centerXAnchor.constraint(equalTo: previewHost.centerXAnchor),
            emptyPreviewView.centerYAnchor.constraint(equalTo: previewHost.centerYAnchor),
            emptyPreviewView.leadingAnchor.constraint(greaterThanOrEqualTo: previewHost.leadingAnchor, constant: 16),
            emptyPreviewView.trailingAnchor.constraint(lessThanOrEqualTo: previewHost.trailingAnchor, constant: -16)
        ])

        terminalDivider.translatesAutoresizingMaskIntoConstraints = false
        let dividerHeight = terminalDivider.heightAnchor.constraint(equalToConstant: 0.5)
        dividerHeight.priority = UILayoutPriority(999)
        dividerHeight.isActive = true

        terminal.isEditable = false
        terminal.backgroundColor = .clear
        terminal.textContainerInset = UIEdgeInsets(top: 6, left: 10, bottom: 8, right: 10)
        terminal.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        let termMax = terminal.heightAnchor.constraint(lessThanOrEqualToConstant: 88)
        termMax.isActive = true
        let termMin = terminal.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        termMin.priority = .defaultHigh
        termMin.isActive = true

        let resultStack = UIStackView(arrangedSubviews: [previewHost, terminalDivider, terminal])
        resultStack.axis = .vertical
        resultStack.spacing = 0
        resultStack.translatesAutoresizingMaskIntoConstraints = false
        resultCard.addSubview(resultStack)
        NSLayoutConstraint.activate([
            resultStack.topAnchor.constraint(equalTo: resultCard.topAnchor),
            resultStack.leadingAnchor.constraint(equalTo: resultCard.leadingAnchor),
            resultStack.trailingAnchor.constraint(equalTo: resultCard.trailingAnchor),
            resultStack.bottomAnchor.constraint(equalTo: resultCard.bottomAnchor)
        ])
    }

    private func configureFooter() {
        console.accessibilityLabel = "切换终端显示"
        SFDesignTokens.applyNoPlatterHover(to: console)
        console.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.isTerminalExpanded.toggle()
            self.updateTerminalVisibility()
            self.refreshFooterActions()
        }, for: .touchUpInside)

        textButton.accessibilityLabel = "插入终端文本"
        SFDesignTokens.applyNoPlatterHover(to: textButton)
        textButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.terminal.text.isEmpty else { return }
            self.onInsert?(.text(self.terminal.text), self.editor.text)
        }, for: .touchUpInside)

        update.isHidden = onUpdate == nil
        update.accessibilityLabel = "更新原卡片"
        SFDesignTokens.applyNoPlatterHover(to: update)
        update.addAction(UIAction { [weak self] _ in self?.execute(updating: true) }, for: .touchUpInside)

        insert.accessibilityLabel = "插入画布"
        SFDesignTokens.applyNoPlatterHover(to: insert)
        insert.addAction(UIAction { [weak self] _ in
            guard let self, let output = self.output else { return }
            self.onInsert?(output, self.editor.text)
        }, for: .touchUpInside)
    }

    private func makeFooterBar() -> UIView {
        let leftGroup = UIStackView(arrangedSubviews: [console, textButton])
        leftGroup.axis = .horizontal
        leftGroup.alignment = .center
        leftGroup.spacing = 6

        let rightGroup = UIStackView(arrangedSubviews: [update, insert])
        rightGroup.axis = .horizontal
        rightGroup.alignment = .center
        rightGroup.spacing = 8

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [leftGroup, spacer, rightGroup])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        let scroll = strip(row, 38)
        row.widthAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.widthAnchor).isActive = true
        return scroll
    }

    // MARK: - Control Styling Helpers

    private func refreshEngineButton() {
        let isCloud = (mode == .modalCloud)
        let fg = isCloud ? SFDesignTokens.brandAccent.resolvedColor(with: traitCollection) : UIColor.label
        let bg = isCloud ? brandSoftFill() : neutralCircleFill()

        var cfg = UIButton.Configuration.filled()
        cfg.title = isCloud ? "云端" : "离线"
        cfg.image = UIImage(
            systemName: isCloud ? "cloud.fill" : "cpu",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        cfg.imagePadding = 4
        cfg.cornerStyle = .capsule
        cfg.buttonSize = .small
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 22)
        cfg.baseForegroundColor = fg
        cfg.baseBackgroundColor = bg
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        engineButton.configuration = cfg
        engineChevron.tintColor = fg.withAlphaComponent(0.75)
        engineButton.accessibilityLabel = isCloud ? "当前引擎：云端 Modal" : "当前引擎：离线 CPython"
        engineButton.menu = UIMenu(title: "Python 执行引擎", children: [
            UIAction(
                title: "离线 CPython（零延迟）",
                image: UIImage(systemName: "cpu"),
                state: mode == .offline ? .on : .off
            ) { [weak self] _ in
                self?.applyMode(.offline)
            },
            UIAction(
                title: "云端 Modal（SciPy / pandas / sklearn）",
                image: UIImage(systemName: "cloud.fill"),
                state: mode == .modalCloud ? .on : .off
            ) { [weak self] _ in
                guard let self else { return }
                if self.config.isConfigured {
                    self.applyMode(.modalCloud)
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

    private func refreshRunButton() {
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        cfg.imagePadding = 5
        cfg.baseForegroundColor = SFDesignTokens.onActionFill
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12.5, weight: .semibold)
            return out
        }

        if isExecuting {
            cfg.title = "停止"
            cfg.image = UIImage(
                systemName: "stop.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 10.5, weight: .bold)
            )
            cfg.baseBackgroundColor = UIColor.systemRed.withAlphaComponent(0.12)
            cfg.baseForegroundColor = .systemRed
            runButton.isEnabled = true
            runButton.accessibilityLabel = mode == .modalCloud ? "停止云端运行" : "停止离线运行"
        } else {
            cfg.title = "运行"
            cfg.image = UIImage(
                systemName: "play.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
            )
            cfg.baseBackgroundColor = SFDesignTokens.actionFill
            runButton.isEnabled = true
            runButton.accessibilityLabel = "运行代码"
        }
        runButton.configuration = cfg
    }

    private func refreshSnippetStyles() {
        let secondaryBg = SFDesignTokens.surfaceSecondary.resolvedColor(with: traitCollection)
        let activeBg = brandSoftFill()
        let activeFg = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)
        let examplesByTitle = Dictionary(uniqueKeysWithValues: visibleExamples.map { ($0.title, $0.isCloudExclusive) })

        for case let button as UIButton in snippetsRow.arrangedSubviews {
            guard let title = button.configuration?.title else { continue }
            let selected = (title == selectedSnippetTitle)
            let isCloud = examplesByTitle[title] ?? false
            var cfg = UIButton.Configuration.filled()
            cfg.title = title
            cfg.cornerStyle = .capsule
            cfg.buttonSize = .small
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
            cfg.baseBackgroundColor = selected ? activeBg : secondaryBg
            cfg.baseForegroundColor = selected ? activeFg : .label
            cfg.imagePadding = 4
            if isCloud {
                cfg.image = UIImage(
                    systemName: "cloud",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
                )
            }
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 12, weight: .medium)
                return out
            }
            button.configuration = cfg
        }
    }

    private func refreshFooterActions() {
        let secondaryBg = SFDesignTokens.surfaceSecondary.resolvedColor(with: traitCollection)
        let activeBg = brandSoftFill()
        let activeFg = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)

        var consoleCfg = UIButton.Configuration.filled()
        consoleCfg.title = "终端"
        consoleCfg.image = UIImage(
            systemName: "terminal",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        )
        consoleCfg.imagePadding = 4
        consoleCfg.cornerStyle = .capsule
        consoleCfg.buttonSize = .small
        consoleCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        consoleCfg.baseBackgroundColor = isTerminalExpanded ? activeBg : secondaryBg
        consoleCfg.baseForegroundColor = isTerminalExpanded ? activeFg : .label
        consoleCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        console.configuration = consoleCfg

        let hasTerminalText = !isExecuting && (!terminalStdout.isEmpty || !terminalStderr.isEmpty)
        var textCfg = UIButton.Configuration.filled()
        textCfg.title = "存文本"
        textCfg.image = UIImage(
            systemName: "doc.text",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        )
        textCfg.imagePadding = 4
        textCfg.cornerStyle = .capsule
        textCfg.buttonSize = .small
        textCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        textCfg.baseBackgroundColor = secondaryBg
        textCfg.baseForegroundColor = .label
        textCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        textButton.configuration = textCfg
        textButton.isEnabled = hasTerminalText

        var updateCfg = UIButton.Configuration.filled()
        updateCfg.title = "更新原卡片"
        updateCfg.image = UIImage(
            systemName: "arrow.triangle.2.circlepath",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        )
        updateCfg.imagePadding = 4
        updateCfg.cornerStyle = .capsule
        updateCfg.buttonSize = .small
        updateCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 11, bottom: 6, trailing: 11)
        updateCfg.baseBackgroundColor = activeBg
        updateCfg.baseForegroundColor = activeFg
        updateCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        update.configuration = updateCfg
        update.isEnabled = !isExecuting

        var insertCfg = UIButton.Configuration.filled()
        insertCfg.title = currentInsertTitle
        insertCfg.image = UIImage(
            systemName: "plus.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        insertCfg.imagePadding = 4
        insertCfg.cornerStyle = .capsule
        insertCfg.buttonSize = .small
        insertCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        insertCfg.baseBackgroundColor = SFDesignTokens.actionFill
        insertCfg.baseForegroundColor = SFDesignTokens.onActionFill
        insertCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        insert.configuration = insertCfg
        insert.isEnabled = (output != nil && !isExecuting)
    }

    private func updateTerminalVisibility() {
        terminal.isHidden = !isTerminalExpanded
        terminalDivider.isHidden = !isTerminalExpanded
    }

    private func renderTerminalText() {
        let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let combined = NSMutableAttributedString()
        func append(_ text: String, color: UIColor) {
            guard !text.isEmpty else { return }
            if combined.length > 0 {
                combined.append(NSAttributedString(string: "\n", attributes: [.font: font, .foregroundColor: color]))
            }
            combined.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        }
        append(terminalStatusNote, color: .secondaryLabel)
        append(terminalStdout, color: .secondaryLabel)
        append(terminalStderr, color: .systemRed)
        terminal.attributedText = combined
    }

    // MARK: - Mode & Settings

    private func applyMode(_ target: SFPythonExecutionMode) {
        guard mode != target else { return }
        if target == .modalCloud && !config.selectMode(target) {
            presentModalSettings(switchToCloudOnSave: true)
            return
        }
        clearOutput()
        mode = target
        // Selecting offline can synchronously notify us after credential removal.
        if target == .offline && config.executionMode != target { config.selectMode(target) }
        refreshEngineButton()
        refreshRunButton()
        selectedSnippetTitle = visibleExamples.first(where: { $0.code == editor.text })?.title
        rebuildSnippets()
    }

    private func presentModalSettings(switchToCloudOnSave: Bool) {
        let vc = SFModalPythonSettingsViewController(config: config, executor: modalExecutor)
        vc.onSaved = { [weak self] in
            guard let self else { return }
            if switchToCloudOnSave && self.config.isConfigured {
                self.applyMode(.modalCloud)
            } else {
                self.refreshEngineButton()
            }
        }
        vc.onConfigChanged = { [weak self] in
            guard let self else { return }
            if self.mode == .modalCloud && !self.config.isConfigured {
                self.applyMode(.offline)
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
        for item in visibleExamples {
            var cfg = UIButton.Configuration.filled()
            cfg.title = item.title
            cfg.cornerStyle = .capsule
            cfg.buttonSize = .small
            let button = SFDesignTokens.button(configuration: cfg, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.selectedSnippetTitle = item.title
                self.applySnippet(item.title, code: item.code)
                self.refreshSnippetStyles()
                self.clearOutput()
            })
            SFDesignTokens.applyNoPlatterHover(to: button)
            snippetsRow.addArrangedSubview(button)
        }
        refreshSnippetStyles()
    }

    private func strip(_ row: UIStackView, _ height: CGFloat) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = true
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
        } else if allTemplates.contains(where: { $0.1 == editor.text }) || editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            editor.text = code
        } else {
            editor.insertText((editor.text.isEmpty ? "" : "\n") + code + "\n")
        }
    }

    public func loadSource(_ code: String) {
        loadViewIfNeeded()
        clearOutput()
        editor.text = code
        selectedSnippetTitle = visibleExamples.first(where: { $0.code == code })?.title
        refreshSnippetStyles()
        offlineExecutor.reset()
        modalExecutor.reset()
    }

    public func textViewDidChange(_ textView: UITextView) {
        guard textView === editor else { return }
        let match = visibleExamples.first(where: { $0.code == textView.text })?.title
        if match != selectedSnippetTitle {
            selectedSnippetTitle = match
            refreshSnippetStyles()
        }
        clearOutput()
    }

    // MARK: - Output & Execution

    private func clearOutput() {
        revision &+= 1
        if isExecuting {
            if mode == .modalCloud {
                modalExecutor.cancelCurrentRequest()
            } else if let offline = offlineExecutor as? SFOfflinePythonExecutor {
                offline.cancelCurrentRequest()
            } else {
                offlineExecutor.reset()
            }
            finishExecutingState()
        }
        pending = nil
        output = nil
        currentInsertTitle = "插入图像"
        lastRenderableResult = nil
        updateOnRender = false
        terminalStdout = ""
        terminalStderr = ""
        terminalStatusNote = ""
        isTerminalExpanded = false
        preview.isHidden = true
        emptyPreviewView.isHidden = false
        renderTerminalText()
        updateTerminalVisibility()
        refreshFooterActions()
    }

    private func log(stdout: String = "", stderr: String = "", statusNote: String = "") {
        terminalStdout = stdout
        terminalStderr = stderr
        terminalStatusNote = statusNote
        isTerminalExpanded = true
        renderTerminalText()
        updateTerminalVisibility()
        refreshFooterActions()
    }

    private func finishExecutingState() {
        isExecuting = false
        refreshRunButton()
        refreshFooterActions()
    }

    @objc private func handleRunOrStop() {
        if isExecuting {
            clearOutput()
            log(statusNote: mode == .modalCloud ? "已取消云端运行" : "已取消离线运行")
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
        refreshRunButton()
        refreshFooterActions()
        if currentMode == .modalCloud {
            log(statusNote: "云端运行中…")
        }
        activeExecutor.execute(editor.text) { [weak self] result in
            guard let self else { return }
            guard token == self.revision else { return }
            self.finishExecutingState()
            self.onExecutionResult?(self.resultCard)
            let hasText = !result.stdout.isEmpty || !result.stderr.isEmpty
            if hasText {
                self.log(stdout: result.stdout, stderr: result.stderr)
            } else {
                self.terminalStdout = ""
                self.terminalStderr = ""
                self.terminalStatusNote = ""
                self.isTerminalExpanded = false
                self.renderTerminalText()
                self.updateTerminalVisibility()
                self.refreshFooterActions()
            }
            guard !result.latex.isEmpty || !result.svgs.isEmpty else {
                if !hasText {
                    self.log(statusNote: "执行完成，末行输入表达式可预览结果。")
                }
                return
            }
            self.lastRenderableResult = result
            self.updateOnRender = updating
            self.preview.isHidden = false
            self.emptyPreviewView.isHidden = true
            self.view.layoutIfNeeded()
            let render = { [weak self] in
                self?.render(result, updating: updating, token: token)
            }
            if self.ready {
                render()
            } else {
                self.pending = { render() }
                if self.previewNavigation == nil { self.loadPreviewHTML() }
            }
        }
    }

    private func loadPreviewHTML() {
        ready = false
        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") {
            previewNavigation = preview.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        if previewNavigation == nil { previewLoadFailed() }
    }

    private func previewLoadFailed() {
        ready = false
        previewNavigation = nil
        guard pending != nil else { return }
        pending = nil
        log(stdout: terminalStdout, stderr: "无法加载离线预览资源")
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation === previewNavigation { previewLoadFailed() }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if navigation === previewNavigation { previewLoadFailed() }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === previewNavigation else { return }
        previewNavigation = nil
        ready = true
        pending?()
        pending = nil
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        previewNavigation = nil
        pending = nil
        guard let saved = lastRenderableResult else { return }
        revision &+= 1
        let now = CACurrentMediaTime()
        if let lastWebCrashTime, now - lastWebCrashTime <= 15 {
            log(stderr: "预览渲染进程重复停止，请重新点击运行")
            return
        }
        lastWebCrashTime = now
        let token = revision
        let updating = updateOnRender
        pending = { [weak self] in
            self?.render(saved, updating: updating, token: token)
        }
        loadPreviewHTML()
    }

    private func render(_ result: SFPythonResult, updating: Bool, token: Int) {
        // Keep generated SVG in an image context. Never inject it as markup.
        let script = """
        window.__sfPreviewToken = token;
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
        if (window.__sfPreviewToken !== token) return {};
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
        preview.callAsyncJavaScript(script, arguments: ["latex": result.latex, "svg": svg, "token": token,
            "dark": dark, "paperDark": usesDarkPaper?() ?? dark,
            "color": dark ? "#f8fafc" : "#0f172a"], in: nil, in: .page) { [weak self] response in
            guard let self, token == self.revision else { return }
            let info = (try? response.get()) as? [String: Any]
            if let encoded = info?["png"] as? String {
                DispatchQueue.global(qos: .userInitiated).async {
                    let png = Data(base64Encoded: encoded)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, token == self.revision else { return }
                        guard let png else { self.log(stderr: "图像转换失败"); return }
                        self.publish(.image(svg, png), title: "插入图像", updating: updating)
                    }
                }
            } else if info?["ok"] as? Bool == true, let w = info?["width"] as? NSNumber,
                      let h = info?["height"] as? NSNumber {
                self.publish(.formula(result.latex, CGSize(width: w.doubleValue, height: h.doubleValue)),
                             title: "插入公式", updating: updating)
            } else {
                self.log(stderr: info?["error"] as? String ?? "预览渲染失败")
            }
        }
    }

    private func publish(_ value: SFPythonInsertion, title: String, updating: Bool) {
        updateOnRender = false
        output = value
        currentInsertTitle = title
        refreshFooterActions()
        if updating { onUpdate?(value, editor.text) }
    }
}
