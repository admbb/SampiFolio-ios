import UIKit
import WebKit
import SFModel
import SFMath
import SFUIKitDesign

/// Pure UIKit LaTeX formula editor with sticky preview/input/symbol header,
/// font-size stepper, optional card background picker, crisp 2-column KaTeX preset grid,
/// and keyboard-aware converged footer (100% pure UIKit).
public final class FormulaEditorViewController: UIViewController, WKNavigationDelegate, UITextViewDelegate {
    private enum PresetCategory: Int, CaseIterable {
        case common = 0
        case highSchool = 1
        case calculus = 2
        case linearAlgebra = 3

        var title: String {
            switch self {
            case .common: return "常用"
            case .highSchool: return "高中"
            case .calculus: return "微积分"
            case .linearAlgebra: return "线代"
            }
        }
    }

    public var initialFormula: SFFormulaItem?
    public var isEmbedded: Bool = false
    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?

    private let previewContainer = RecessedMicroGridView(cornerRadius: 14)
    private let previewBgTintView = UIView()
    private let previewWebView: WKWebView
    private let previewErrorLabel = UILabel()

    private let sizeStepper = UIView()
    private let minusSizeBtn = SFDesignTokens.compactButton()
    private let sizeValueLabel = UILabel()
    private let plusSizeBtn = SFDesignTokens.compactButton()
    private var selectedFontSize: Int = 34

    private let bgPicker = SFCardBackgroundPicker()

    private let latexContainer = UIView()
    private let latexView = UITextView()
    private let clearInlineBtn = SFDesignTokens.compactButton()

    private let symScrollWrap = UIView()
    private let symScroll = UIScrollView()
    private let symFadeMask = CAGradientLayer()

    private var categoryButtons: [PresetCategory: UIButton] = [:]
    private var selectedCategory: PresetCategory = .common
    private let presetScrollView = UIScrollView()
    private let presetStack = UIStackView()
    /// Strongly typed cache key so LaTeX formulas containing `|` (absolute value, norms, etc.)
    /// are never truncated by string delimiter splitting.
    public struct SFFormulaThumbCacheKey: Hashable {
        public let latex: String
        public let isDark: Bool

        public init(latex: String, isDark: Bool) {
            self.latex = latex
            self.isDark = isDark
        }
    }

    private var presetImageViews: [SFFormulaThumbCacheKey: [UIImageView]] = [:]

    private let copyBtn = SFDesignTokens.button()
    private let ggbBtn = SFDesignTokens.button()
    private let insertBtn = SFDesignTokens.button()

    // Single reusable offscreen WKWebView for serial preset card rendering (alpha MUST be 1.0!)
    private let thumbWebView: WKWebView
    private var thumbReady = false
    private var thumbQueue: [SFFormulaThumbCacheKey] = []
    private var thumbRendering = false
    private var thumbCache: [SFFormulaThumbCacheKey: UIImage] = [:]

    private static let latexCmdRegex = try? NSRegularExpression(pattern: "\\\\[A-Za-z]+")
    private static let latexSymRegex = try? NSRegularExpression(pattern: "[{}_^]")

    private var previewReady = false
    private var previewDebounce: DispatchWorkItem?
    private var lastMeasuredSize = CGSize(width: 440, height: 84)
    private var isApplyingHighlight = false
    private var handledTextChangeInSnippet = false
    private(set) public var highlightInvocationCountForTesting = 0

    public var thumbWebViewAlphaForTesting: CGFloat { thumbWebView.alpha }
    public var selectedFontSizeForTesting: Int { selectedFontSize }
    public var selectedBackgroundARGBForTesting: UInt32 { bgPicker.selectedARGB }
    public var latexTextViewForTesting: UITextView { latexView }
    public func insertSnippetForTesting(_ text: String, cursorBack: Int = 0) {
        insertSnippet(text, cursorBack: cursorBack)
    }

    public override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        self.previewWebView = WKWebView(frame: .zero, configuration: config)

        let thumbConfig = WKWebViewConfiguration()
        thumbConfig.websiteDataStore = .nonPersistent()
        self.thumbWebView = WKWebView(frame: CGRect(x: -1000, y: -1000, width: 220, height: 48), configuration: thumbConfig)
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "公式编辑器"
        SFDesignTokens.styleForm(view)

        buildPreview()
        let bgRow = buildBackgroundRow()
        buildLatexInput()
        buildSymbolBar()
        let categoryRow = buildCategoryRow()
        buildPresetsSection()
        let footer = buildFooter()

        // Sticky top header: preview + bg picker + error + source input + symbol bar
        let headerStack = UIStackView(arrangedSubviews: [
            previewContainer,
            bgRow,
            previewErrorLabel,
            latexContainer,
            symScrollWrap
        ])
        headerStack.axis = .vertical
        headerStack.spacing = 8
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerStack)

        let headerDivider = UIView()
        headerDivider.backgroundColor = SFDesignTokens.hairlineBorder
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerDivider)

        // Independent bottom scroll: category row + 2-column preset cards
        let presetContentStack = UIStackView(arrangedSubviews: [categoryRow, presetStack])
        presetContentStack.axis = .vertical
        presetContentStack.spacing = 10
        presetContentStack.translatesAutoresizingMaskIntoConstraints = false

        presetScrollView.translatesAutoresizingMaskIntoConstraints = false
        presetScrollView.showsVerticalScrollIndicator = false
        presetScrollView.keyboardDismissMode = .interactive
        presetScrollView.addSubview(presetContentStack)
        view.addSubview(presetScrollView)
        view.addSubview(footer)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            headerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            headerDivider.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 10),
            headerDivider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            presetScrollView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            presetScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            presetScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            presetScrollView.bottomAnchor.constraint(equalTo: footer.topAnchor),

            presetContentStack.topAnchor.constraint(equalTo: presetScrollView.contentLayoutGuide.topAnchor, constant: 10),
            presetContentStack.leadingAnchor.constraint(equalTo: presetScrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            presetContentStack.trailingAnchor.constraint(equalTo: presetScrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            presetContentStack.bottomAnchor.constraint(equalTo: presetScrollView.contentLayoutGuide.bottomAnchor, constant: -12),
            presetContentStack.widthAnchor.constraint(equalTo: presetScrollView.frameLayoutGuide.widthAnchor, constant: -32),

            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])

        // Keep offscreen thumbnail WebView at alpha = 1.0 so takeSnapshot produces crisp full-opacity glyphs.
        thumbWebView.isOpaque = false
        thumbWebView.backgroundColor = .clear
        thumbWebView.isUserInteractionEnabled = false
        thumbWebView.alpha = 1.0
        thumbWebView.navigationDelegate = self
        thumbWebView.frame = CGRect(x: -1000, y: -1000, width: 220, height: 48)
        view.addSubview(thumbWebView)

        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") {
            let dir = url.deletingLastPathComponent()
            previewWebView.loadFileURL(url, allowingReadAccessTo: dir)
            thumbWebView.loadFileURL(url, allowingReadAccessTo: dir)
        } else {
            previewErrorLabel.text = "未找到内置 KaTeX 渲染资源（katex/index.html）。"
            previewErrorLabel.isHidden = false
        }

        if let item = initialFormula {
            latexView.text = item.latex
            selectedFontSize = Int(min(512, max(1, item.fontSize)).rounded())
            sizeValueLabel.text = "\(selectedFontSize) pt"
            bgPicker.selectedARGB = item.bgColorARGB
            updatePreviewBackground()
            insertBtn.configuration?.title = "保存修改"
            title = "编辑公式"
        }
        updateAppearanceColors()
        applySyntaxHighlight()
        updateClearButtonVisibility()
        renderPresetList()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        symFadeMask.frame = symScrollWrap.bounds
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateAppearanceColors()
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) != false {
            applySyntaxHighlight()
            schedulePreviewUpdate(immediate: true)
            renderPresetList()
        }
    }

    deinit {
        previewDebounce?.cancel()
        previewWebView.navigationDelegate = nil
        thumbWebView.navigationDelegate = nil
    }

    // MARK: - Section Builders

    private func buildPreview() {
        previewContainer.heightAnchor.constraint(equalToConstant: 92).isActive = true
        previewContainer.clipsToBounds = true

        previewBgTintView.translatesAutoresizingMaskIntoConstraints = false
        previewBgTintView.isUserInteractionEnabled = false
        previewBgTintView.backgroundColor = .clear
        previewContainer.addSubview(previewBgTintView)

        previewWebView.translatesAutoresizingMaskIntoConstraints = false
        previewWebView.isOpaque = false
        previewWebView.backgroundColor = .clear
        previewWebView.scrollView.backgroundColor = .clear
        previewWebView.scrollView.isScrollEnabled = false
        previewWebView.scrollView.showsVerticalScrollIndicator = false
        previewWebView.scrollView.showsHorizontalScrollIndicator = false
        previewWebView.navigationDelegate = self
        previewContainer.addSubview(previewWebView)

        // Compact 26pt capsule font-size stepper overlaid at top-right of preview
        sizeStepper.translatesAutoresizingMaskIntoConstraints = false
        sizeStepper.backgroundColor = SFDesignTokens.surfaceElevated.withAlphaComponent(0.92)
        sizeStepper.layer.cornerRadius = 13
        sizeStepper.layer.cornerCurve = .continuous
        sizeStepper.layer.borderWidth = 0.5
        sizeStepper.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor

        let symCfg = UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        minusSizeBtn.setImage(UIImage(systemName: "minus", withConfiguration: symCfg), for: .normal)
        minusSizeBtn.tintColor = .label
        minusSizeBtn.accessibilityLabel = "减小字号"
        minusSizeBtn.translatesAutoresizingMaskIntoConstraints = false
        minusSizeBtn.addAction(UIAction { [weak self] _ in self?.stepFontSize(by: -2) }, for: .touchUpInside)

        plusSizeBtn.setImage(UIImage(systemName: "plus", withConfiguration: symCfg), for: .normal)
        plusSizeBtn.tintColor = .label
        plusSizeBtn.accessibilityLabel = "增大字号"
        plusSizeBtn.translatesAutoresizingMaskIntoConstraints = false
        plusSizeBtn.addAction(UIAction { [weak self] _ in self?.stepFontSize(by: 2) }, for: .touchUpInside)

        sizeValueLabel.text = "\(selectedFontSize) pt"
        sizeValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        sizeValueLabel.textColor = .secondaryLabel
        sizeValueLabel.textAlignment = .center
        sizeValueLabel.translatesAutoresizingMaskIntoConstraints = false

        let stepStack = UIStackView(arrangedSubviews: [minusSizeBtn, sizeValueLabel, plusSizeBtn])
        stepStack.axis = .horizontal
        stepStack.alignment = .center
        stepStack.spacing = 2
        stepStack.translatesAutoresizingMaskIntoConstraints = false
        sizeStepper.addSubview(stepStack)
        previewContainer.addSubview(sizeStepper)

        NSLayoutConstraint.activate([
            previewBgTintView.topAnchor.constraint(equalTo: previewContainer.topAnchor),
            previewBgTintView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
            previewBgTintView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
            previewBgTintView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),

            previewWebView.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 4),
            previewWebView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -4),
            previewWebView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 6),
            previewWebView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -6),

            sizeStepper.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 8),
            sizeStepper.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -8),
            sizeStepper.heightAnchor.constraint(equalToConstant: 26),

            stepStack.topAnchor.constraint(equalTo: sizeStepper.topAnchor),
            stepStack.bottomAnchor.constraint(equalTo: sizeStepper.bottomAnchor),
            stepStack.leadingAnchor.constraint(equalTo: sizeStepper.leadingAnchor, constant: 2),
            stepStack.trailingAnchor.constraint(equalTo: sizeStepper.trailingAnchor, constant: -2),

            minusSizeBtn.widthAnchor.constraint(equalToConstant: 26),
            minusSizeBtn.heightAnchor.constraint(equalToConstant: 26),
            plusSizeBtn.widthAnchor.constraint(equalToConstant: 26),
            plusSizeBtn.heightAnchor.constraint(equalToConstant: 26),
            sizeValueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 36)
        ])

        previewErrorLabel.font = .systemFont(ofSize: 12, weight: .regular)
        previewErrorLabel.textColor = .systemRed
        previewErrorLabel.numberOfLines = 0
        previewErrorLabel.isHidden = true
    }

    private func buildBackgroundRow() -> UIStackView {
        let label = UILabel()
        label.text = "背景"
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .secondaryLabel
        label.setContentHuggingPriority(.required, for: .horizontal)

        bgPicker.selectedARGB = 0x00000000
        bgPicker.onSelectionChanged = { [weak self] _ in
            guard let self else { return }
            self.updatePreviewBackground()
            self.schedulePreviewUpdate(immediate: true)
        }

        let row = UIStackView(arrangedSubviews: [label, bgPicker, UIView()])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        return row
    }

    private func stepFontSize(by delta: Int) {
        selectedFontSize = max(22, min(64, selectedFontSize + delta))
        sizeValueLabel.text = "\(selectedFontSize) pt"
        minusSizeBtn.isEnabled = selectedFontSize > 22
        plusSizeBtn.isEnabled = selectedFontSize < 64
        schedulePreviewUpdate()
    }

    private func updatePreviewBackground() {
        if let bgColor = SFCardBackgroundPicker.uiColor(for: bgPicker.selectedARGB) {
            previewBgTintView.backgroundColor = bgColor
        } else {
            previewBgTintView.backgroundColor = .clear
        }
    }

    private func buildLatexInput() {
        latexContainer.layer.cornerRadius = 10
        latexContainer.layer.cornerCurve = .continuous
        latexContainer.layer.borderWidth = 0.5
        latexContainer.translatesAutoresizingMaskIntoConstraints = false
        latexContainer.heightAnchor.constraint(equalToConstant: 56).isActive = true

        latexView.backgroundColor = .clear
        latexView.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        latexView.accessibilityLabel = "LaTeX 公式"
        latexView.text = "\\int_a^b f(x)\\,dx = F(b) - F(a)"
        latexView.textContainerInset = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 36)
        latexView.autocapitalizationType = .none
        latexView.autocorrectionType = .no
        latexView.delegate = self
        let keyboardBar = UIToolbar()
        keyboardBar.sizeToFit()
        keyboardBar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        latexView.inputAccessoryView = keyboardBar
        latexView.translatesAutoresizingMaskIntoConstraints = false

        clearInlineBtn.setImage(
            UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)),
            for: .normal
        )
        clearInlineBtn.tintColor = .tertiaryLabel
        SFDesignTokens.applyIconInteraction(to: clearInlineBtn, tooltip: "清空输入")
        clearInlineBtn.translatesAutoresizingMaskIntoConstraints = false
        clearInlineBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.latexView.text = ""
            self.applySyntaxHighlight()
            self.updateClearButtonVisibility()
            self.schedulePreviewUpdate(immediate: true)
        }, for: .touchUpInside)

        latexContainer.addSubview(latexView)
        latexContainer.addSubview(clearInlineBtn)
        NSLayoutConstraint.activate([
            latexView.topAnchor.constraint(equalTo: latexContainer.topAnchor),
            latexView.bottomAnchor.constraint(equalTo: latexContainer.bottomAnchor),
            latexView.leadingAnchor.constraint(equalTo: latexContainer.leadingAnchor),
            latexView.trailingAnchor.constraint(equalTo: latexContainer.trailingAnchor),

            clearInlineBtn.topAnchor.constraint(equalTo: latexContainer.topAnchor, constant: 6),
            clearInlineBtn.trailingAnchor.constraint(equalTo: latexContainer.trailingAnchor, constant: -6),
            clearInlineBtn.widthAnchor.constraint(equalToConstant: 28),
            clearInlineBtn.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    private func buildSymbolBar() {
        symScrollWrap.translatesAutoresizingMaskIntoConstraints = false
        symScrollWrap.heightAnchor.constraint(equalToConstant: 38).isActive = true

        symScroll.showsHorizontalScrollIndicator = true
        symScroll.translatesAutoresizingMaskIntoConstraints = false
        symScrollWrap.addSubview(symScroll)

        let symStack = UIStackView()
        symStack.axis = .horizontal
        symStack.spacing = 6
        symStack.alignment = .center
        symStack.translatesAutoresizingMaskIntoConstraints = false
        symScroll.addSubview(symStack)

        struct SymbolChip {
            let display: String
            let latex: String
            let cursorBack: Int
        }
        let mappedSymbols: [SymbolChip] = [
            SymbolChip(display: "a/b", latex: "\\frac{}{}", cursorBack: 3),
            SymbolChip(display: "√□", latex: "\\sqrt{}", cursorBack: 1),
            SymbolChip(display: "x²", latex: "^2", cursorBack: 0),
            SymbolChip(display: "xₙ", latex: "_{n}", cursorBack: 0),
            SymbolChip(display: "∫", latex: "\\int_{a}^{b}", cursorBack: 0),
            SymbolChip(display: "∑", latex: "\\sum_{i=1}^{n}", cursorBack: 0),
            SymbolChip(display: "lim", latex: "\\lim_{x\\to 0}", cursorBack: 0),
            SymbolChip(display: "sin", latex: "\\sin", cursorBack: 0),
            SymbolChip(display: "cos", latex: "\\cos", cursorBack: 0),
            SymbolChip(display: "tan", latex: "\\tan", cursorBack: 0),
            SymbolChip(display: "ln", latex: "\\ln", cursorBack: 0),
            SymbolChip(display: "π", latex: "\\pi", cursorBack: 0),
            SymbolChip(display: "α", latex: "\\alpha", cursorBack: 0),
            SymbolChip(display: "β", latex: "\\beta", cursorBack: 0),
            SymbolChip(display: "θ", latex: "\\theta", cursorBack: 0),
            SymbolChip(display: "λ", latex: "\\lambda", cursorBack: 0),
            SymbolChip(display: "±", latex: "\\pm", cursorBack: 0),
            SymbolChip(display: "≥", latex: "\\ge", cursorBack: 0),
            SymbolChip(display: "≤", latex: "\\le", cursorBack: 0),
            SymbolChip(display: "≠", latex: "\\neq", cursorBack: 0),
            SymbolChip(display: "∞", latex: "\\infty", cursorBack: 0),
            SymbolChip(display: "→", latex: "\\to", cursorBack: 0)
        ]

        for entry in mappedSymbols {
            let b = SFDesignTokens.button()
            b.setTitle(entry.display, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: entry.display.count >= 3 ? 12 : 15, weight: .medium)
            b.setTitleColor(.label, for: .normal)
            b.backgroundColor = SFDesignTokens.surfaceSecondary
            b.layer.cornerRadius = 9
            b.layer.cornerCurve = .continuous
            b.accessibilityLabel = "插入 \(entry.display)"
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
            b.heightAnchor.constraint(equalToConstant: 34).isActive = true
            b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
            b.addAction(UIAction { [weak self] _ in
                self?.insertSnippet(entry.latex, cursorBack: entry.cursorBack)
            }, for: .touchUpInside)
            symStack.addArrangedSubview(b)
        }

        symFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        symFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        symFadeMask.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        symFadeMask.locations = [0, 0.90, 1]
        symScrollWrap.layer.mask = symFadeMask

        NSLayoutConstraint.activate([
            symScroll.topAnchor.constraint(equalTo: symScrollWrap.topAnchor),
            symScroll.bottomAnchor.constraint(equalTo: symScrollWrap.bottomAnchor),
            symScroll.leadingAnchor.constraint(equalTo: symScrollWrap.leadingAnchor),
            symScroll.trailingAnchor.constraint(equalTo: symScrollWrap.trailingAnchor),
            symStack.topAnchor.constraint(equalTo: symScroll.contentLayoutGuide.topAnchor),
            symStack.bottomAnchor.constraint(equalTo: symScroll.contentLayoutGuide.bottomAnchor),
            symStack.leadingAnchor.constraint(equalTo: symScroll.contentLayoutGuide.leadingAnchor),
            symStack.trailingAnchor.constraint(equalTo: symScroll.contentLayoutGuide.trailingAnchor, constant: -18),
            symStack.heightAnchor.constraint(equalTo: symScroll.frameLayoutGuide.heightAnchor)
        ])
    }

    private func buildPresetsSection() {
        presetStack.axis = .vertical
        presetStack.spacing = 8
    }

    private func buildCategoryRow() -> UIStackView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.alignment = .center
        for cat in PresetCategory.allCases {
            let b = SFDesignTokens.button()
            var cfg = UIButton.Configuration.filled()
            cfg.title = cat.title
            cfg.cornerStyle = .capsule
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
                var copy = attr
                copy.font = .systemFont(ofSize: 12, weight: .semibold)
                return copy
            }
            b.configuration = cfg
            b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            b.addAction(UIAction { [weak self] _ in
                self?.selectedCategory = cat
                self?.updateCategoryChips()
                self?.renderPresetList()
            }, for: .touchUpInside)
            categoryButtons[cat] = b
            row.addArrangedSubview(b)
        }
        row.addArrangedSubview(UIView())
        updateCategoryChips()
        return row
    }

    private func buildFooter() -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = SFDesignTokens.formBackground.withAlphaComponent(0.96)

        let sep = UIView()
        sep.backgroundColor = SFDesignTokens.hairlineBorder
        sep.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(sep)

        var copyCfg = UIButton.Configuration.filled()
        copyCfg.title = "复制 LaTeX"
        copyCfg.baseBackgroundColor = SFDesignTokens.surfaceSecondary
        copyCfg.baseForegroundColor = .label
        copyCfg.cornerStyle = .capsule
        copyCfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
        copyCfg.titleLineBreakMode = .byTruncatingTail
        copyCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 13, weight: .semibold)
            return copy
        }
        copyBtn.configuration = copyCfg
        copyBtn.titleLabel?.numberOfLines = 1
        copyBtn.setContentHuggingPriority(.required, for: .horizontal)
        copyBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        copyBtn.heightAnchor.constraint(equalToConstant: 42).isActive = true
        copyBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            UIPasteboard.general.string = self.latexView.text ?? ""
            var flash = self.copyBtn.configuration
            flash?.title = "已复制 ✓"
            self.copyBtn.configuration = flash
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
                guard let self else { return }
                var restore = self.copyBtn.configuration
                restore?.title = "复制 LaTeX"
                self.copyBtn.configuration = restore
            }
        }, for: .touchUpInside)

        var ggbCfg = UIButton.Configuration.filled()
        ggbCfg.title = "送到 GGB"
        ggbCfg.baseBackgroundColor = SFDesignTokens.surfaceSecondary
        ggbCfg.baseForegroundColor = .label
        ggbCfg.cornerStyle = .capsule
        ggbCfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
        ggbCfg.titleLineBreakMode = .byTruncatingTail
        ggbCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 13, weight: .semibold)
            return copy
        }
        ggbBtn.configuration = ggbCfg
        ggbBtn.titleLabel?.numberOfLines = 1
        ggbBtn.setContentHuggingPriority(.required, for: .horizontal)
        ggbBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        ggbBtn.heightAnchor.constraint(equalToConstant: 42).isActive = true
        ggbBtn.isHidden = (onSendToGeoGebra == nil)
        ggbBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let raw = SFLatexSanitizer.sanitize(self.latexView.text ?? "")
            guard !raw.isEmpty else { return }
            let cmd: String
            switch RustMathBridge.latexToGeoGebra(raw) {
            case .success(let c) where !c.isEmpty: cmd = c
            default: cmd = raw
            }
            let callback = self.onSendToGeoGebra
            if self.isEmbedded {
                callback?(cmd)
            } else {
                self.dismiss(animated: true) { callback?(cmd) }
            }
        }, for: .touchUpInside)

        var insertCfg = UIButton.Configuration.filled()
        insertCfg.title = "插入画布"
        insertCfg.baseBackgroundColor = SFDesignTokens.actionFill
        insertCfg.baseForegroundColor = SFDesignTokens.onActionFill
        insertCfg.cornerStyle = .capsule
        insertCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 14, weight: .semibold)
            return copy
        }
        insertBtn.configuration = insertCfg
        insertBtn.heightAnchor.constraint(equalToConstant: 42).isActive = true
        insertBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let sanitized = SFLatexSanitizer.sanitize(self.latexView.text ?? "")
            guard !sanitized.isEmpty else { return }
            let boxW = max(120, min(960, self.lastMeasuredSize.width))
            let boxH = max(52, min(520, self.lastMeasuredSize.height))
            let item = SFFormulaItem(
                worldRect: CGRect(x: 120, y: 180, width: boxW, height: boxH),
                latex: sanitized,
                fontSize: self.initialFormula.flatMap { $0.fontSize.rounded() == CGFloat(self.selectedFontSize) ? $0.fontSize : nil }
                    ?? CGFloat(self.selectedFontSize),
                tintARGB: self.initialFormula?.tintARGB ?? 0xFF0F172A,
                bgColorARGB: self.bgPicker.selectedARGB
            )
            self.onInsertFormula?(item)
            if !self.isEmbedded {
                self.dismiss(animated: true)
            }
        }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [copyBtn, ggbBtn, insertBtn])
        row.axis = .horizontal
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)

        NSLayoutConstraint.activate([
            sep.topAnchor.constraint(equalTo: container.topAnchor),
            sep.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 0.5),

            row.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 10),
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
        ])
        return container
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        ggbBtn.isHidden = (onSendToGeoGebra == nil)
    }

    // MARK: - Helpers & Syntax Highlighting

    private func updateAppearanceColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        latexContainer.backgroundColor = isDark
            ? SFDesignTokens.surfaceSecondary
            : UIColor(red: 0xEF / 255.0, green: 0xF1 / 255.0, blue: 0xF3 / 255.0, alpha: 1.0)
        latexContainer.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        previewContainer.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        sizeStepper.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        updatePreviewBackground()
        previewContainer.setNeedsDisplay()
    }

    private func updateCategoryChips() {
        let selectedBg = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? SFDesignTokens.brandAccent.withAlphaComponent(0.22)
                : UIColor(red: 0xE8 / 255.0, green: 0xEF / 255.0, blue: 0xFA / 255.0, alpha: 1.0)
        }
        for (cat, b) in categoryButtons {
            let active = (cat == selectedCategory)
            var cfg = b.configuration ?? .filled()
            cfg.baseBackgroundColor = active ? selectedBg : SFDesignTokens.surfaceSecondary
            cfg.baseForegroundColor = active ? SFDesignTokens.brandAccent : .secondaryLabel
            b.configuration = cfg
        }
    }

    private func filteredPresets() -> [SFFormulaPreset] {
        let all = SFFormulaPresets.all
        switch selectedCategory {
        case .common:
            return Array(all.prefix(6))
        case .highSchool:
            return all.filter { $0.category == "高中" }
        case .calculus:
            return all.filter { p in
                p.category == "大学" && (p.title.contains("积分") || p.title.contains("泰勒") || p.title.contains("洛必达") || p.title.contains("牛顿") || p.title.contains("欧拉"))
            }
        case .linearAlgebra:
            return all.filter { p in
                p.category == "大学" && (p.title.contains("特征值") || p.title.contains("柯西"))
            }
        }
    }

    private func renderPresetList() {
        presetStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        presetImageViews.removeAll()
        let isDark = traitCollection.userInterfaceStyle == .dark
        let items = filteredPresets()

        var idx = 0
        while idx < items.count {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            row.spacing = 8

            row.addArrangedSubview(makePresetCard(items[idx], isDark: isDark))
            if idx + 1 < items.count {
                row.addArrangedSubview(makePresetCard(items[idx + 1], isDark: isDark))
            } else {
                let spacer = UIView()
                spacer.isUserInteractionEnabled = false
                row.addArrangedSubview(spacer)
            }
            presetStack.addArrangedSubview(row)
            idx += 2
        }
        drainThumbQueue()
    }

    private func makePresetCard(_ preset: SFFormulaPreset, isDark: Bool) -> UIControl {
        let card = UIControl()
        card.backgroundColor = SFDesignTokens.surfaceElevated
        card.layer.cornerRadius = 12
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(card, color: SFDesignTokens.hairlineBorder, width: card.layer.borderWidth)
        card.heightAnchor.constraint(equalToConstant: 74).isActive = true

        let titleLabel = UILabel()
        titleLabel.text = preset.title
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .secondaryLabel
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isUserInteractionEnabled = false

        let imgView = UIImageView()
        imgView.contentMode = .scaleAspectFit
        imgView.isUserInteractionEnabled = false
        imgView.translatesAutoresizingMaskIntoConstraints = false

        let cacheKey = SFFormulaThumbCacheKey(latex: preset.latex, isDark: isDark)
        if let cached = thumbCache[cacheKey] {
            imgView.image = cached
        } else {
            presetImageViews[cacheKey, default: []].append(imgView)
            enqueueThumbRender(cacheKey: cacheKey)
        }

        let inner = UIStackView(arrangedSubviews: [titleLabel, imgView])
        inner.axis = .vertical
        inner.alignment = .fill
        inner.spacing = 4
        inner.isUserInteractionEnabled = false
        inner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            imgView.heightAnchor.constraint(equalToConstant: 38)
        ])

        card.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.latexView.text = preset.latex
            self.applySyntaxHighlight()
            self.updateClearButtonVisibility()
            self.schedulePreviewUpdate(immediate: true)
        }, for: .touchUpInside)

        return card
    }

    private func enqueueThumbRender(cacheKey: SFFormulaThumbCacheKey) {
        if !thumbQueue.contains(cacheKey) {
            thumbQueue.append(cacheKey)
        }
    }

    private func drainThumbQueue() {
        guard thumbReady, !thumbRendering, !thumbQueue.isEmpty else { return }
        let key = thumbQueue.removeFirst()
        guard thumbCache[key] == nil else {
            drainThumbQueue()
            return
        }
        let latex = key.latex
        let color = key.isDark ? "#f1f5f9" : "#0f172a"
        thumbRendering = true
        inFlightThumb = key
        let ticket = UUID()
        thumbTicket = ticket
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.thumbTicket == ticket, self.thumbRendering else { return }
            self.thumbTicket = UUID()
            self.inFlightThumb = nil
            self.thumbRendering = false
            self.drainThumbQueue()
        }

        let script = """
        if (typeof window.__sfRenderKaTeX === 'function') {
          return await window.__sfRenderKaTeX(latex, 16, color, false, false);
        }
        return null;
        """
        thumbWebView.callAsyncJavaScript(script, arguments: ["latex": latex, "color": color], in: nil, in: .page) { [weak self] result in
            guard let self, self.thumbTicket == ticket else { return }
            guard case .success(let raw) = result,
                  let dict = raw as? [String: Any], dict["ok"] as? Bool == true else {
                self.inFlightThumb = nil
                self.thumbRendering = false
                self.drainThumbQueue()
                return
            }
            let cfg = WKSnapshotConfiguration()
            cfg.rect = CGRect(x: 0, y: 0, width: self.thumbWebView.bounds.width, height: self.thumbWebView.bounds.height)
            cfg.afterScreenUpdates = true
            self.thumbWebView.takeSnapshot(with: cfg) { [weak self] img, _ in
                guard let self, self.thumbTicket == ticket else { return }
                self.inFlightThumb = nil
                if let img {
                    self.thumbCache[key] = img
                    for iv in self.presetImageViews.removeValue(forKey: key) ?? [] {
                        iv.image = img
                    }
                }
                self.thumbRendering = false
                self.drainThumbQueue()
            }
        }
    }

    private func insertSnippet(_ text: String, cursorBack: Int) {
        if latexView.markedTextRange != nil {
            latexView.unmarkText()
        }
        handledTextChangeInSnippet = false
        latexView.insertText(text)
        if cursorBack > 0, let range = latexView.selectedTextRange {
            if let target = latexView.position(from: range.start, offset: -cursorBack) {
                latexView.selectedTextRange = latexView.textRange(from: target, to: target)
            }
        }
        if !handledTextChangeInSnippet {
            applySyntaxHighlight()
            updateClearButtonVisibility()
            schedulePreviewUpdate()
        }
    }

    private func updateClearButtonVisibility() {
        clearInlineBtn.isHidden = (latexView.text ?? "").isEmpty
    }

    private func applySyntaxHighlight() {
        guard !isApplyingHighlight, latexView.markedTextRange == nil else { return }
        let storage = latexView.textStorage
        let fullRange = NSRange(location: 0, length: storage.length)
        isApplyingHighlight = true
        defer { isApplyingHighlight = false }
        highlightInvocationCountForTesting += 1

        let baseFont = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        storage.beginEditing()
        storage.setAttributes([.font: baseFont, .foregroundColor: UIColor.label], range: fullRange)
        if let cmdRegex = Self.latexCmdRegex {
            let color = SFDesignTokens.brandAccent
            for m in cmdRegex.matches(in: storage.string, range: fullRange) {
                storage.addAttribute(.foregroundColor, value: color, range: m.range)
            }
        }
        if let symRegex = Self.latexSymRegex {
            let color = UIColor.secondaryLabel
            for m in symRegex.matches(in: storage.string, range: fullRange) {
                storage.addAttribute(.foregroundColor, value: color, range: m.range)
            }
        }
        storage.endEditing()
        latexView.typingAttributes = [.font: baseFont, .foregroundColor: UIColor.label]
    }

    public func textViewDidChange(_ textView: UITextView) {
        handledTextChangeInSnippet = true
        applySyntaxHighlight()
        updateClearButtonVisibility()
        schedulePreviewUpdate()
    }

    // MARK: - WKNavigationDelegate

    private var thumbTicket = UUID()
    private var inFlightThumb: SFFormulaThumbCacheKey?
    private var lastRecovery: [ObjectIdentifier: Double] = [:]

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        thumbCache.removeAll()
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let thumb = webView === thumbWebView
        if thumb {
            thumbReady = false
            thumbTicket = UUID()
            thumbRendering = false
            if let key = inFlightThumb { enqueueThumbRender(cacheKey: key) }
            inFlightThumb = nil
        } else {
            previewID = UUID()
            previewReady = false
        }
        let id = ObjectIdentifier(webView)
        let now = CACurrentMediaTime()
        guard now - (lastRecovery[id] ?? -Double.infinity) > 10,
              let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") else {
            if !thumb {
                previewErrorLabel.text = "预览暂不可用，请重新打开编辑器"
                previewErrorLabel.isHidden = false
            }
            return
        }
        lastRecovery[id] = now
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("document.body.classList.add('preview');", completionHandler: nil)
        if webView === previewWebView {
            previewReady = true
            updatePreview()
        } else if webView === thumbWebView {
            thumbReady = true
            drainThumbQueue()
        }
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private var previewID = UUID()

    private func schedulePreviewUpdate(immediate: Bool = false) {
        previewID = UUID()
        previewDebounce?.cancel()
        if immediate {
            updatePreview()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.updatePreview()
        }
        previewDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func updatePreview() {
        guard previewReady else { return }
        let requestID = previewID
        let sanitized = SFLatexSanitizer.sanitize(latexView.text ?? "")
        if sanitized.isEmpty {
            previewErrorLabel.isHidden = true
            lastMeasuredSize = CGSize(width: 240, height: 68)
            previewWebView.callAsyncJavaScript(
                "if (typeof window.__sfRenderKaTeX === 'function') { return await window.__sfRenderKaTeX('', 26, color, true, false); } return null;",
                arguments: ["color": "#0f172a"],
                in: nil,
                in: .page,
                completionHandler: nil
            )
            return
        }

        let isDark = traitCollection.userInterfaceStyle == .dark
        let hasLightBg = ((bgPicker.selectedARGB >> 24) & 0xFF) > 0
        let previewColor = (!hasLightBg && isDark) ? "#f1f5f9" : "#0f172a"
        let targetFontSize = Double(max(22, min(64, selectedFontSize)))
        let script = """
        if (typeof window.__sfRenderKaTeX === 'function') {
          return await window.__sfRenderKaTeX(latex, previewSize, color, true, false);
        }
        return { ok: false, width: 0, height: 0, error: 'KaTeX 预览脚本未就绪' };
        """
        let args: [String: Any] = [
            "latex": sanitized,
            "previewSize": min(32.0, targetFontSize),
            "color": previewColor
        ]
        previewWebView.callAsyncJavaScript(script, arguments: args, in: nil, in: .page) { [weak self] result in
            guard let self, self.previewID == requestID else { return }
            switch result {
            case .success(let raw):
                if let dict = raw as? [String: Any] {
                    let errMsg = (dict["error"] as? String) ?? ""
                    self.previewErrorLabel.text = errMsg.isEmpty ? nil : "LaTeX 语法错误：\(errMsg)"
                    self.previewErrorLabel.isHidden = errMsg.isEmpty

                    let w = (dict["width"] as? NSNumber)?.doubleValue ?? 440
                    let h = (dict["height"] as? NSNumber)?.doubleValue ?? 84
                    let previewUsed = min(32.0, targetFontSize)
                    let ratio = targetFontSize / max(1.0, previewUsed)
                    self.lastMeasuredSize = CGSize(
                        width: max(120, min(960, w * ratio)),
                        height: max(52, min(520, h * ratio))
                    )
                }
            case .failure(let err):
                self.previewErrorLabel.text = "预览渲染失败：\(err.localizedDescription)"
                self.previewErrorLabel.isHidden = false
            }
        }
    }
}

/// Recessed warm-white / dark adaptive micro-grid backdrop used by formula preview and element cards.
final class RecessedMicroGridView: UIView {
    private let gridLayer = CAShapeLayer()

    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        clipsToBounds = true
        gridLayer.fillColor = UIColor.clear.cgColor
        gridLayer.lineWidth = 0.5
        layer.addSublayer(gridLayer)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    private func updateColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        backgroundColor = isDark
            ? UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1.0)
            : UIColor(red: 0.98, green: 0.984, blue: 0.976, alpha: 1.0)
        layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        gridLayer.strokeColor = (isDark ? UIColor.white : UIColor(red: 0.847, green: 0.867, blue: 0.886, alpha: 1.0))
            .withAlphaComponent(isDark ? 0.08 : 0.45).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath()
        let step: CGFloat = 12
        var x: CGFloat = step
        while x < bounds.width {
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: bounds.height))
            x += step
        }
        var y: CGFloat = step
        while y < bounds.height {
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: bounds.width, y: y))
            y += step
        }
        gridLayer.path = path.cgPath
    }
}
