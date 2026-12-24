import UIKit
import WebKit
import SFModel
import SFMath
import SFUIKitDesign

/// Pure UIKit LaTeX formula editor with recessed micro-grid live KaTeX preview,
/// lightweight syntax highlighting, visual math symbol chips, serial single-WebView
/// rendered preset cards, and fixed keyboard-aware action bar.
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

    public var isEmbedded: Bool = false
    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?

    private let previewContainer = RecessedMicroGridView(cornerRadius: 14)
    private let previewWebView: WKWebView
    private let previewErrorLabel = UILabel()

    private let latexContainer = UIView()
    private let latexView = UITextView()
    private let clearInlineBtn = UIButton(type: .system)

    private let symScrollWrap = UIView()
    private let symScroll = UIScrollView()
    private let symFadeMask = CAGradientLayer()

    private let sizeSlider = UISlider()
    private let sizeBadge = UILabel()

    private var categoryButtons: [PresetCategory: UIButton] = [:]
    private var selectedCategory: PresetCategory = .common
    private let presetStack = UIStackView()
    private var presetImageViews: [String: [UIImageView]] = [:]

    private let copyBtn = UIButton(type: .system)
    private let ggbBtn = UIButton(type: .system)
    private let insertBtn = UIButton(type: .system)

    // Single reusable offscreen WKWebView for serial preset card rendering
    private let thumbWebView: WKWebView
    private var thumbReady = false
    private var thumbQueue: [String] = []
    private var thumbRendering = false
    private var thumbCache: [String: UIImage] = [:]

    private var previewReady = false
    private var previewDebounce: DispatchWorkItem?
    private var lastMeasuredSize = CGSize(width: 440, height: 84)
    private var isApplyingHighlight = false

    public override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        self.previewWebView = WKWebView(frame: .zero, configuration: config)

        let thumbConfig = WKWebViewConfiguration()
        thumbConfig.websiteDataStore = .nonPersistent()
        self.thumbWebView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 72), configuration: thumbConfig)
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "公式编辑器"
        SFDesignTokens.styleForm(view)

        buildPreview()
        buildLatexInput()
        buildSymbolBar()
        buildSizeBar()
        buildPresetsSection()
        let footer = buildFooter()

        let contentStack = UIStackView(arrangedSubviews: [
            previewContainer,
            previewErrorLabel,
            latexContainer,
            symScrollWrap,
            buildSizeRowView(),
            buildCategoryRow(),
            presetStack
        ])
        contentStack.axis = .vertical
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        scroll.showsVerticalScrollIndicator = false
        scroll.addSubview(contentStack)

        view.addSubview(scroll)
        view.addSubview(footer)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),

            contentStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            contentStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -14),
            contentStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),

            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])

        // Keep single offscreen thumbnail WebView attached in view hierarchy with tiny alpha so WebKit renders snapshots.
        thumbWebView.isOpaque = false
        thumbWebView.backgroundColor = .clear
        thumbWebView.isUserInteractionEnabled = false
        thumbWebView.alpha = 0.01
        thumbWebView.navigationDelegate = self
        thumbWebView.frame = CGRect(x: -1000, y: -1000, width: 320, height: 72)
        view.addSubview(thumbWebView)

        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") {
            let dir = url.deletingLastPathComponent()
            previewWebView.loadFileURL(url, allowingReadAccessTo: dir)
            thumbWebView.loadFileURL(url, allowingReadAccessTo: dir)
        } else {
            previewErrorLabel.text = "未找到内置 KaTeX 渲染资源（katex/index.html）。"
            previewErrorLabel.isHidden = false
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
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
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
        previewContainer.heightAnchor.constraint(equalToConstant: 116).isActive = true
        previewContainer.clipsToBounds = true

        previewWebView.translatesAutoresizingMaskIntoConstraints = false
        previewWebView.isOpaque = false
        previewWebView.backgroundColor = .clear
        previewWebView.scrollView.backgroundColor = .clear
        previewWebView.scrollView.isScrollEnabled = false
        previewWebView.scrollView.showsVerticalScrollIndicator = false
        previewWebView.scrollView.showsHorizontalScrollIndicator = false
        previewWebView.navigationDelegate = self
        previewContainer.addSubview(previewWebView)
        NSLayoutConstraint.activate([
            previewWebView.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 4),
            previewWebView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -4),
            previewWebView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 6),
            previewWebView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -6)
        ])

        previewErrorLabel.font = .systemFont(ofSize: 12, weight: .regular)
        previewErrorLabel.textColor = .systemRed
        previewErrorLabel.numberOfLines = 0
        previewErrorLabel.isHidden = true
    }

    private func buildLatexInput() {
        latexContainer.layer.cornerRadius = 12
        latexContainer.layer.cornerCurve = .continuous
        latexContainer.layer.borderWidth = 1
        latexContainer.translatesAutoresizingMaskIntoConstraints = false
        latexContainer.heightAnchor.constraint(equalToConstant: 70).isActive = true

        latexView.backgroundColor = .clear
        latexView.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        latexView.accessibilityLabel = "LaTeX 公式"
        latexView.text = "\\int_a^b f(x)\\,dx = F(b) - F(a)"
        latexView.textContainerInset = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 36)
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
            UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)),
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
            clearInlineBtn.widthAnchor.constraint(equalToConstant: 32),
            clearInlineBtn.heightAnchor.constraint(equalToConstant: 32)
        ])
    }

    private func buildSymbolBar() {
        symScrollWrap.translatesAutoresizingMaskIntoConstraints = false
        symScrollWrap.heightAnchor.constraint(equalToConstant: 42).isActive = true

        symScroll.showsHorizontalScrollIndicator = false
        symScroll.translatesAutoresizingMaskIntoConstraints = false
        symScrollWrap.addSubview(symScroll)

        let symStack = UIStackView()
        symStack.axis = .horizontal
        symStack.spacing = 8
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
            let b = UIButton(type: .system)
            b.setTitle(entry.display, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: entry.display.count >= 3 ? 13 : 16, weight: .medium)
            b.setTitleColor(.label, for: .normal)
            b.backgroundColor = SFDesignTokens.surfaceSecondary
            b.layer.cornerRadius = 10
            b.layer.cornerCurve = .continuous
            b.accessibilityLabel = "插入 \(entry.display)"
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
            b.heightAnchor.constraint(equalToConstant: 40).isActive = true
            b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
            b.addAction(UIAction { [weak self] _ in
                self?.insertSnippet(entry.latex, cursorBack: entry.cursorBack)
            }, for: .touchUpInside)
            symStack.addArrangedSubview(b)
        }

        // Right-edge fade mask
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

    private func buildSizeBar() {
        sizeSlider.minimumValue = 22
        sizeSlider.maximumValue = 64
        sizeSlider.value = 34
        sizeSlider.minimumTrackTintColor = SFDesignTokens.brandAccent
        sizeSlider.accessibilityLabel = "插入公式的字号"
        sizeSlider.accessibilityValue = "34 磅"
        sizeSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let pt = Int(self.sizeSlider.value.rounded())
            self.sizeBadge.text = "\(pt) pt"
            self.sizeSlider.accessibilityValue = "\(pt) 磅"
            self.schedulePreviewUpdate()
        }, for: .valueChanged)

        sizeBadge.text = "34 pt"
        sizeBadge.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        sizeBadge.textColor = .secondaryLabel
        sizeBadge.backgroundColor = SFDesignTokens.surfaceSecondary
        sizeBadge.textAlignment = .center
        sizeBadge.layer.cornerRadius = 7
        sizeBadge.layer.cornerCurve = .continuous
        sizeBadge.clipsToBounds = true
        sizeBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
        sizeBadge.heightAnchor.constraint(equalToConstant: 26).isActive = true
    }

    private func buildSizeRowView() -> UIStackView {
        let label = UILabel()
        label.text = "字号"
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .label
        label.setContentHuggingPriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [label, sizeSlider, sizeBadge])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        return row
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
            let b = UIButton(type: .system)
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
        container.backgroundColor = SFDesignTokens.formBackground.withAlphaComponent(0.92)

        let sep = UIView()
        sep.backgroundColor = SFDesignTokens.hairlineBorder
        sep.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(sep)

        var copyCfg = UIButton.Configuration.filled()
        copyCfg.title = "复制 LaTeX"
        copyCfg.baseBackgroundColor = SFDesignTokens.surfaceSecondary
        copyCfg.baseForegroundColor = .label
        copyCfg.cornerStyle = .capsule
        copyCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 14, weight: .semibold)
            return copy
        }
        copyBtn.configuration = copyCfg
        copyBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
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
        ggbCfg.title = "GGB"
        ggbCfg.baseBackgroundColor = SFDesignTokens.accentViolet.withAlphaComponent(0.14)
        ggbCfg.baseForegroundColor = SFDesignTokens.accentViolet
        ggbCfg.cornerStyle = .capsule
        ggbCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 13, weight: .semibold)
            return copy
        }
        ggbBtn.configuration = ggbCfg
        ggbBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        ggbBtn.widthAnchor.constraint(equalToConstant: 64).isActive = true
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
        insertCfg.title = "插入到画布"
        insertCfg.baseBackgroundColor = SFDesignTokens.brandAccent
        insertCfg.baseForegroundColor = .white
        insertCfg.cornerStyle = .capsule
        insertCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 15, weight: .semibold)
            return copy
        }
        insertBtn.configuration = insertCfg
        insertBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        insertBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let sanitized = SFLatexSanitizer.sanitize(self.latexView.text ?? "")
            guard !sanitized.isEmpty else { return }
            let boxW = max(120, min(960, self.lastMeasuredSize.width))
            let boxH = max(52, min(520, self.lastMeasuredSize.height))
            let item = SFFormulaItem(
                worldRect: CGRect(x: 120, y: 180, width: boxW, height: boxH),
                latex: sanitized,
                fontSize: CGFloat(self.sizeSlider.value),
                tintARGB: 0xFF0F172A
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
        copyBtn.widthAnchor.constraint(equalToConstant: 112).isActive = true
        container.addSubview(row)

        NSLayoutConstraint.activate([
            sep.topAnchor.constraint(equalTo: container.topAnchor),
            sep.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 0.5),

            row.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 10),
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12)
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
            : UIColor(red: 0.937, green: 0.945, blue: 0.953, alpha: 1.0)
        latexContainer.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        previewContainer.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        previewContainer.setNeedsDisplay()
    }

    private func updateCategoryChips() {
        for (cat, b) in categoryButtons {
            let active = (cat == selectedCategory)
            var cfg = b.configuration ?? .filled()
            cfg.baseBackgroundColor = active ? SFDesignTokens.brandAccent : SFDesignTokens.surfaceSecondary
            cfg.baseForegroundColor = active ? .white : .secondaryLabel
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

        for preset in items {
            let card = UIControl()
            card.backgroundColor = SFDesignTokens.surfaceElevated
            card.layer.cornerRadius = 12
            card.layer.cornerCurve = .continuous
            card.layer.borderWidth = 0.5
            card.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
            card.heightAnchor.constraint(equalToConstant: 52).isActive = true

            let titleLabel = UILabel()
            titleLabel.text = preset.title
            titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
            titleLabel.textColor = .label
            titleLabel.isUserInteractionEnabled = false
            titleLabel.setContentHuggingPriority(.required, for: .horizontal)

            let imgView = UIImageView()
            imgView.contentMode = .scaleAspectFit
            imgView.isUserInteractionEnabled = false
            imgView.translatesAutoresizingMaskIntoConstraints = false
            imgView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let cacheKey = "\(preset.latex)|\(isDark)"
            if let cached = thumbCache[cacheKey] {
                imgView.image = cached
            } else {
                presetImageViews[cacheKey, default: []].append(imgView)
                enqueueThumbRender(cacheKey: cacheKey)
            }

            let inner = UIStackView(arrangedSubviews: [titleLabel, UIView(), imgView])
            inner.axis = .horizontal
            inner.alignment = .center
            inner.spacing = 10
            inner.isUserInteractionEnabled = false
            inner.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(inner)
            NSLayoutConstraint.activate([
                inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
                inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
                inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
                inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
                imgView.heightAnchor.constraint(equalToConstant: 36),
                imgView.widthAnchor.constraint(lessThanOrEqualToConstant: 210)
            ])

            card.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.latexView.text = preset.latex
                self.applySyntaxHighlight()
                self.updateClearButtonVisibility()
                self.schedulePreviewUpdate(immediate: true)
            }, for: .touchUpInside)

            presetStack.addArrangedSubview(card)
        }
        drainThumbQueue()
    }

    private func enqueueThumbRender(cacheKey: String) {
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
        let parts = key.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            drainThumbQueue()
            return
        }
        let latex = String(parts[0])
        let isDark = (parts[1] == "true")
        let color = isDark ? "#f1f5f9" : "#0f172a"
        thumbRendering = true

        let script = """
        if (typeof window.__sfRenderKaTeX === 'function') {
          return await window.__sfRenderKaTeX(latex, 18, color, false, false);
        }
        return null;
        """
        thumbWebView.callAsyncJavaScript(script, arguments: ["latex": latex, "color": color], in: nil, in: .page) { [weak self] _ in
            guard let self else { return }
            let cfg = WKSnapshotConfiguration()
            cfg.rect = CGRect(x: 0, y: 0, width: self.thumbWebView.bounds.width, height: self.thumbWebView.bounds.height)
            self.thumbWebView.takeSnapshot(with: cfg) { [weak self] img, _ in
                guard let self else { return }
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
        latexView.insertText(text)
        if cursorBack > 0, let range = latexView.selectedTextRange {
            if let target = latexView.position(from: range.start, offset: -cursorBack) {
                latexView.selectedTextRange = latexView.textRange(from: target, to: target)
            }
        }
        applySyntaxHighlight()
        updateClearButtonVisibility()
        schedulePreviewUpdate()
    }

    private func updateClearButtonVisibility() {
        clearInlineBtn.isHidden = (latexView.text ?? "").isEmpty
    }

    private func applySyntaxHighlight() {
        guard !isApplyingHighlight, latexView.markedTextRange == nil else { return }
        let raw = latexView.text ?? ""
        let selected = latexView.selectedRange
        isApplyingHighlight = true
        defer { isApplyingHighlight = false }

        let baseFont = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        let attr = NSMutableAttributedString(string: raw, attributes: [
            .font: baseFont,
            .foregroundColor: UIColor.label
        ])
        let fullRange = NSRange(location: 0, length: (raw as NSString).length)

        if let cmdRegex = try? NSRegularExpression(pattern: "\\\\[A-Za-z]+") {
            let color = SFDesignTokens.brandAccent
            for m in cmdRegex.matches(in: raw, range: fullRange) {
                attr.addAttribute(.foregroundColor, value: color, range: m.range)
            }
        }
        if let symRegex = try? NSRegularExpression(pattern: "[{}_^]") {
            let color = UIColor.secondaryLabel
            for m in symRegex.matches(in: raw, range: fullRange) {
                attr.addAttribute(.foregroundColor, value: color, range: m.range)
            }
        }

        latexView.attributedText = attr
        if selected.location + selected.length <= attr.length {
            latexView.selectedRange = selected
        }
    }

    public func textViewDidChange(_ textView: UITextView) {
        applySyntaxHighlight()
        updateClearButtonVisibility()
        schedulePreviewUpdate()
    }

    // MARK: - WKNavigationDelegate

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

    private func schedulePreviewUpdate(immediate: Bool = false) {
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
        let previewColor = isDark ? "#f1f5f9" : "#0f172a"
        let targetFontSize = Double(max(20, min(64, sizeSlider.value)))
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
            guard let self else { return }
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
private final class RecessedMicroGridView: UIView {
    private let gridLayer = CAShapeLayer()

    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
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
