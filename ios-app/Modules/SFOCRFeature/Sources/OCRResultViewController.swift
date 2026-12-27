import UIKit
import WebKit
import SFModel
import SFUIKitDesign

/// On-device OCR review & dispatch sheet with single-row header bar, compact original image card,
/// live KaTeX formula preview, optional card background picker, editable syntax-highlighted source,
/// and sticky dual-tier action footer (100% pure UIKit).
public final class OCRResultViewController: UIViewController, WKNavigationDelegate, UITextViewDelegate, SFPanelActionProviding {
    // The service delivers outcomes on the main queue. Tests can supply a delayed result.
    var recognizeLocal: (CGImage, SFOCRMode, @escaping (FormulaRecognitionOutcome) -> Void) -> Void = { image, mode, completion in
        FormulaRecognitionService.shared.recognize(cgImage: image, mode: mode, completion: completion)
    }
    private let sourceImage: UIImage
    private var mode: SFOCRMode

    private let sourceTagBanner = UIView()
    private let sourceTagLabel = UILabel()
    private let modeControl = UISegmentedControl(items: ["公式", "文字"])
    private let onlineBtn = SFDesignTokens.button()
    private let gearBtn = SFDesignTokens.makeGlassCircleHeaderButton(symbol: "gearshape.fill", accessibilityLabel: "识别设置与模型管理")

    private let fallbackBanner = UIView()
    private let fallbackLabel = UILabel()

    private let statusPill = UILabel()
    private let bgPicker = SFCardBackgroundPicker()

    private let resultCard = UIView()
    private let previewHost = UIView()
    private let previewWebView: WKWebView
    private let previewPlaceholder = UILabel()
    private let previewDivider = UIView()
    private let textContainer = UIView()
    private let textView = UITextView()
    private let clearInlineBtn = SFDesignTokens.compactButton()

    private var previewHeightConstraint: NSLayoutConstraint!
    private var textHeightConstraint: NSLayoutConstraint!

    private let altInsertBtn = SFDesignTokens.button()
    private let aiBtn = SFDesignTokens.floatingButton()
    private let pythonBtn = SFDesignTokens.button()
    private let ggbBtn = SFDesignTokens.button()
    private let calcBtn = SFDesignTokens.button()
    private let copyBtn = SFDesignTokens.button()
    private let primaryInsertBtn = SFDesignTokens.button()

    private var previewReady = false
    private var previewDebounce: DispatchWorkItem?
    private var measurement: (latex: String, size: CGSize)?
    private var isApplyingHighlight = false
    private var localInFlight = false
    private var retryLocal = false
    private var onlineTask: Task<Void, Never>?
    private var recognitionGeneration = 0

    /// Optional origin metadata (e.g. "数学笔记本 · 第 3 页") displayed in a brand-blue tag pill
    /// so late OCR results from a switched page/notebook stay clearly attributed.
    public var sourceTag: String? {
        didSet { updateSourceTagBanner() }
    }

    /// Optional guard called before inserting formula or text into the active canvas.
    /// Receives the captured `sourceTag` (if any) and returns `true` to proceed or `false`
    /// to prevent silently inserting a stale result into a different page/notebook.
    public var onConfirmInsert: ((String?) -> Bool)?

    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onCommitFormula: ((SFFormulaItem, @escaping (Bool) -> Void) -> Void)?
    public var onReplaceFormula: ((SFFormulaItem, @escaping (Bool) -> Void) -> Void)?
    public var canReplaceOriginal = false {
        didSet { updateInsertButtons() }
    }
    public var onInsertText: ((SFTextCard) -> Void)?
    public var onCommitText: ((SFTextCard, @escaping (Bool) -> Void) -> Void)?
    private var pendingCommit: UUID?
    private var isCommittingInsert: Bool { pendingCommit != nil }

    private func updateInsertButtons() {
        primaryInsertBtn.isEnabled = !isCommittingInsert
        altInsertBtn.isEnabled = !isCommittingInsert && (mode == .text || canReplaceOriginal)
    }

    private func beginCommit(failure: String) -> (Bool) -> Void {
        invalidateRecognition()
        let id = UUID()
        pendingCommit = id
        updateInsertButtons()
        return { [weak self] success in
            let complete: @MainActor () -> Void = { [weak self] in
                guard let self, self.pendingCommit == id else { return }
                self.pendingCommit = nil
                self.updateInsertButtons()
                if success { self.finish() }
                else { self.setStatus(failure) }
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { complete() }
            } else {
                DispatchQueue.main.async { complete() }
            }
        }
    }
    public var onSendToAI: ((String, SFOCRMode) -> Void)? {
        didSet { aiBtn.isHidden = onSendToAI == nil }
    }
    public var onSendToPython: ((String) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?
    public var onSendToCalculator: ((String) -> Void)?
    public var isEmbedded = false
    public var onClosePanel: (() -> Void)?
    public var currentMode: SFOCRMode { mode }
    public var onModeChanged: ((SFOCRMode) -> Void)?

    public var selectedBackgroundARGBForTesting: UInt32 { bgPicker.selectedARGB }
    public var isPreviewHiddenForTesting: Bool { previewHost.isHidden }
    public var altInsertButtonForTesting: UIButton { altInsertBtn }
    public var ggbButtonForTesting: UIButton { ggbBtn }
    public var calcButtonForTesting: UIButton { calcBtn }

    public init(sourceImage: UIImage, mode: SFOCRMode = .formula, sourceTag: String? = nil) {
        self.sourceImage = sourceImage
        self.mode = mode
        self.sourceTag = sourceTag
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        self.previewWebView = WKWebView(frame: .zero, configuration: cfg)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        onlineTask?.cancel()
        previewDebounce?.cancel()
        previewWebView.navigationDelegate = nil
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        SFDesignTokens.styleForm(view)
        view.tintColor = SFDesignTokens.brandAccent
        updateTitle()

        let topBar = buildTopControlBar()
        buildSourceTagBanner()
        let imageCard = buildCompactImageCard()
        buildFallbackBanner()
        let resultHeadingRow = buildResultHeadingRow()
        let bgRow = buildBackgroundRow()
        buildTwoInOneResultCard()
        let footer = buildDualTierFooter()

        let contentStack = UIStackView(arrangedSubviews: [
            sourceTagBanner,
            imageCard,
            fallbackBanner,
            resultHeadingRow,
            bgRow,
            resultCard
        ])
        contentStack.axis = .vertical
        contentStack.spacing = 8
        contentStack.setCustomSpacing(6, after: resultHeadingRow)
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        scroll.showsVerticalScrollIndicator = false
        scroll.addSubview(contentStack)

        view.addSubview(topBar)
        view.addSubview(scroll)
        view.addSubview(footer)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            scroll.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),

            contentStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 2),
            contentStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -10),
            contentStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),

            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])

        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") {
            previewWebView.navigationDelegate = self
            previewWebView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }

        applyModeLayout()
        updateAppearanceColors()
        updateClearButtonVisibility()
        runRecognition()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        ggbBtn.isHidden = (onSendToGeoGebra == nil)
        calcBtn.isHidden = (onSendToCalculator == nil)
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateAppearanceColors()
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            applySyntaxHighlight()
            schedulePreviewUpdate(immediate: true)
        }
    }

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        FormulaRecognitionService.shared.releaseMemory()
    }

    // MARK: - Top Control Bar

    private func buildTopControlBar() -> UIView {
        modeControl.selectedSegmentIndex = mode.rawValue
        modeControl.heightAnchor.constraint(equalToConstant: 32).isActive = true
        modeControl.setContentCompressionResistancePriority(.required, for: .horizontal)
        modeControl.addAction(UIAction { [weak self] _ in
            guard let self,
                  let next = SFOCRMode(rawValue: self.modeControl.selectedSegmentIndex) else { return }
            self.switchMode(next)
        }, for: .valueChanged)

        var onlineCfg = UIButton.Configuration.filled()
        onlineCfg.title = "在线识别"
        onlineCfg.image = UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        onlineCfg.imagePadding = 4
        onlineCfg.cornerStyle = .capsule
        onlineCfg.baseBackgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? SFDesignTokens.brandAccent.withAlphaComponent(0.22)
                : UIColor(red: 0xE8 / 255.0, green: 0xEF / 255.0, blue: 0xFA / 255.0, alpha: 1.0)
        }
        onlineCfg.baseForegroundColor = SFDesignTokens.brandAccent
        onlineCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        onlineCfg.titleLineBreakMode = .byTruncatingTail
        onlineCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12.5, weight: .semibold)
            return out
        }
        onlineBtn.configuration = onlineCfg
        onlineBtn.titleLabel?.numberOfLines = 1
        onlineBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true
        onlineBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        onlineBtn.addAction(UIAction { [weak self] _ in self?.runOnlineOCR() }, for: .touchUpInside)

        gearBtn.showsMenuAsPrimaryAction = true
        gearBtn.menu = UIMenu(title: "OCR 管理", children: [
            UIAction(title: "本地公式模型管理", image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in
                self?.openModelManager()
            },
            UIAction(title: "在线 OCR 设置", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                self?.openOnlineOCRSettings()
            },
            UIAction(title: "重新本地识别", image: UIImage(systemName: "arrow.counterclockwise")) { [weak self] _ in
                self?.runRecognition()
            }
        ])

        let bar = UIStackView(arrangedSubviews: [modeControl, UIView(), onlineBtn, gearBtn])
        bar.axis = .horizontal
        bar.alignment = .center
        bar.spacing = 8
        bar.translatesAutoresizingMaskIntoConstraints = false
        return bar
    }

    private func buildSourceTagBanner() {
        sourceTagBanner.backgroundColor = SFDesignTokens.selectionFill
        sourceTagBanner.layer.cornerRadius = 9
        sourceTagBanner.layer.cornerCurve = .continuous
        sourceTagBanner.layer.borderWidth = 0.5
        sourceTagBanner.layer.borderColor = SFDesignTokens.brandAccent.withAlphaComponent(0.32).cgColor

        let tagIcon = UIImageView(image: UIImage(
            systemName: "tag",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        ))
        tagIcon.tintColor = SFDesignTokens.brandText
        tagIcon.contentMode = .scaleAspectFit
        tagIcon.setContentHuggingPriority(.required, for: .horizontal)

        sourceTagLabel.font = .systemFont(ofSize: 12, weight: .medium)
        sourceTagLabel.textColor = SFDesignTokens.brandText
        sourceTagLabel.numberOfLines = 1
        sourceTagLabel.lineBreakMode = .byTruncatingMiddle

        let tagRow = UIStackView(arrangedSubviews: [tagIcon, sourceTagLabel])
        tagRow.alignment = .center
        tagRow.spacing = 6
        tagRow.translatesAutoresizingMaskIntoConstraints = false
        sourceTagBanner.addSubview(tagRow)
        let bottom = tagRow.bottomAnchor.constraint(equalTo: sourceTagBanner.bottomAnchor, constant: -6)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            tagRow.topAnchor.constraint(equalTo: sourceTagBanner.topAnchor, constant: 6),
            bottom,
            tagRow.leadingAnchor.constraint(equalTo: sourceTagBanner.leadingAnchor, constant: 10),
            tagRow.trailingAnchor.constraint(equalTo: sourceTagBanner.trailingAnchor, constant: -10)
        ])
        updateSourceTagBanner()
    }

    private func buildCompactImageCard() -> UIView {
        let card = UIControl()
        card.backgroundColor = SFDesignTokens.surfaceElevated
        card.layer.cornerRadius = 12
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(card, color: SFDesignTokens.hairlineBorder, width: card.layer.borderWidth)
        card.clipsToBounds = true
        card.heightAnchor.constraint(equalToConstant: 84).isActive = true
        card.accessibilityLabel = "原图，轻点查看大图"
        card.addAction(UIAction { [weak self] _ in self?.presentFullImagePreview() }, for: .touchUpInside)

        let preview = UIImageView(image: sourceImage)
        preview.contentMode = .scaleAspectFit
        preview.isUserInteractionEnabled = false
        preview.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(preview)

        let badge = UILabel()
        badge.text = " 原图 "
        badge.font = .systemFont(ofSize: 10.5, weight: .semibold)
        badge.textColor = .secondaryLabel
        badge.backgroundColor = SFDesignTokens.formBackground.withAlphaComponent(0.82)
        badge.layer.cornerRadius = 6
        badge.layer.cornerCurve = .continuous
        badge.clipsToBounds = true
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(badge)

        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: card.topAnchor, constant: 4),
            preview.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -4),
            preview.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            preview.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),

            badge.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            badge.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            badge.heightAnchor.constraint(equalToConstant: 18)
        ])
        return card
    }

    private func buildFallbackBanner() {
        fallbackBanner.backgroundColor = SFDesignTokens.accentAmber.withAlphaComponent(0.14)
        fallbackBanner.layer.cornerRadius = 10
        fallbackBanner.layer.cornerCurve = .continuous
        fallbackBanner.layer.borderWidth = 0.5
        fallbackBanner.layer.borderColor = SFDesignTokens.accentAmber.withAlphaComponent(0.35).cgColor
        fallbackBanner.isHidden = true

        fallbackLabel.font = .systemFont(ofSize: 12, weight: .medium)
        fallbackLabel.textColor = .label
        fallbackLabel.numberOfLines = 2
        fallbackLabel.lineBreakMode = .byTruncatingTail

        var btnCfg = UIButton.Configuration.filled()
        btnCfg.title = "获取模型"
        btnCfg.baseBackgroundColor = SFDesignTokens.accentAmber
        btnCfg.baseForegroundColor = .white
        btnCfg.cornerStyle = .capsule
        btnCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        btnCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 11.5, weight: .semibold)
            return out
        }
        let getModelBtn = SFDesignTokens.button()
        getModelBtn.configuration = btnCfg
        getModelBtn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        getModelBtn.setContentHuggingPriority(.required, for: .horizontal)
        getModelBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        getModelBtn.addAction(UIAction { [weak self] _ in self?.openModelManager() }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [fallbackLabel, getModelBtn])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        fallbackBanner.addSubview(row)
        let bottom = row.bottomAnchor.constraint(equalTo: fallbackBanner.bottomAnchor, constant: -6)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: fallbackBanner.topAnchor, constant: 6),
            bottom,
            row.leadingAnchor.constraint(equalTo: fallbackBanner.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: fallbackBanner.trailingAnchor, constant: -8)
        ])
    }

    private func buildResultHeadingRow() -> UIStackView {
        let heading = UILabel()
        heading.text = "识别结果"
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        heading.textColor = .label

        statusPill.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        statusPill.textColor = .secondaryLabel
        statusPill.backgroundColor = SFDesignTokens.surfaceSecondary
        statusPill.layer.cornerRadius = 9
        statusPill.layer.cornerCurve = .continuous
        statusPill.clipsToBounds = true
        statusPill.text = "  正在本地识别…  "
        statusPill.setContentHuggingPriority(.required, for: .horizontal)
        statusPill.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        statusPill.heightAnchor.constraint(equalToConstant: 20).isActive = true

        let row = UIStackView(arrangedSubviews: [heading, UIView(), statusPill])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        return row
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

    private func buildTwoInOneResultCard() {
        resultCard.backgroundColor = SFDesignTokens.surfaceElevated
        resultCard.layer.cornerRadius = 12
        resultCard.layer.cornerCurve = .continuous
        resultCard.layer.borderWidth = 0.5
        resultCard.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        resultCard.clipsToBounds = true

        // Top: live KaTeX preview (formula mode only)
        previewHost.translatesAutoresizingMaskIntoConstraints = false
        previewHost.backgroundColor = .clear
        previewHeightConstraint = previewHost.heightAnchor.constraint(equalToConstant: 74)
        previewHeightConstraint.priority = .defaultHigh
        previewHeightConstraint.isActive = true

        previewWebView.translatesAutoresizingMaskIntoConstraints = false
        previewWebView.isOpaque = false
        previewWebView.backgroundColor = .clear
        previewWebView.scrollView.backgroundColor = .clear
        previewWebView.scrollView.isScrollEnabled = false
        previewWebView.scrollView.showsVerticalScrollIndicator = false
        previewWebView.scrollView.showsHorizontalScrollIndicator = false
        previewHost.addSubview(previewWebView)

        previewPlaceholder.text = "识别后在此实时渲染公式预览"
        previewPlaceholder.font = .systemFont(ofSize: 12, weight: .regular)
        previewPlaceholder.textColor = .tertiaryLabel
        previewPlaceholder.textAlignment = .center
        previewPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        previewHost.addSubview(previewPlaceholder)

        NSLayoutConstraint.activate([
            previewWebView.topAnchor.constraint(equalTo: previewHost.topAnchor),
            previewWebView.bottomAnchor.constraint(equalTo: previewHost.bottomAnchor),
            previewWebView.leadingAnchor.constraint(equalTo: previewHost.leadingAnchor, constant: 6),
            previewWebView.trailingAnchor.constraint(equalTo: previewHost.trailingAnchor, constant: -6),

            previewPlaceholder.centerXAnchor.constraint(equalTo: previewHost.centerXAnchor),
            previewPlaceholder.centerYAnchor.constraint(equalTo: previewHost.centerYAnchor)
        ])

        previewDivider.backgroundColor = SFDesignTokens.hairlineBorder
        previewDivider.translatesAutoresizingMaskIntoConstraints = false
        let dividerHeight = previewDivider.heightAnchor.constraint(equalToConstant: 0.5)
        dividerHeight.priority = .defaultHigh
        dividerHeight.isActive = true

        // Bottom: editable source textView inside recessed container
        textContainer.translatesAutoresizingMaskIntoConstraints = false
        textHeightConstraint = textContainer.heightAnchor.constraint(equalToConstant: 82)
        textHeightConstraint.isActive = true

        textView.backgroundColor = .clear
        textView.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        textView.tintColor = SFDesignTokens.brandAccent
        textView.accessibilityLabel = "识别结果，可编辑"
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 34)
        textView.autocapitalizationType = .none
        textView.autocorrectionType = .no
        textView.delegate = self
        let keyboardBar = UIToolbar()
        keyboardBar.tintColor = SFDesignTokens.brandAccent
        keyboardBar.sizeToFit()
        keyboardBar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        textView.inputAccessoryView = keyboardBar
        textView.translatesAutoresizingMaskIntoConstraints = false

        clearInlineBtn.setImage(
            UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)),
            for: .normal
        )
        clearInlineBtn.tintColor = .tertiaryLabel
        SFDesignTokens.applyIconInteraction(to: clearInlineBtn, tooltip: "清空结果")
        clearInlineBtn.translatesAutoresizingMaskIntoConstraints = false
        clearInlineBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.invalidateRecognition()
            self.setStatus("已清空")
            self.textView.text = ""
            self.applySyntaxHighlight()
            self.updateClearButtonVisibility()
            self.schedulePreviewUpdate(immediate: true)
        }, for: .touchUpInside)

        textContainer.addSubview(textView)
        textContainer.addSubview(clearInlineBtn)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: textContainer.topAnchor),
            textView.bottomAnchor.constraint(equalTo: textContainer.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: textContainer.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: textContainer.trailingAnchor),

            clearInlineBtn.topAnchor.constraint(equalTo: textContainer.topAnchor, constant: 6),
            clearInlineBtn.trailingAnchor.constraint(equalTo: textContainer.trailingAnchor, constant: -6),
            clearInlineBtn.widthAnchor.constraint(equalToConstant: 28),
            clearInlineBtn.heightAnchor.constraint(equalToConstant: 28)
        ])

        let cardStack = UIStackView(arrangedSubviews: [previewHost, previewDivider, textContainer])
        cardStack.axis = .vertical
        cardStack.spacing = 0
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        resultCard.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: resultCard.topAnchor),
            cardStack.bottomAnchor.constraint(equalTo: resultCard.bottomAnchor),
            cardStack.leadingAnchor.constraint(equalTo: resultCard.leadingAnchor),
            cardStack.trailingAnchor.constraint(equalTo: resultCard.trailingAnchor)
        ])
    }

    private func buildDualTierFooter() -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = SFDesignTokens.formBackground.withAlphaComponent(0.96)

        let sep = UIView()
        sep.backgroundColor = SFDesignTokens.hairlineBorder
        sep.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(sep)

        // Upper tier: fixed horizontal transfer row (NEVER wraps!)
        configureSecondaryTransferBtn(altInsertBtn, title: "替换原文", symbol: "arrow.triangle.2.circlepath") { [weak self] in
            guard let self else { return }
            if self.mode == .formula {
                self.replaceOriginalWithFormula()
            } else {
                self.insertAsFormula()
            }
        }
        configureSecondaryTransferBtn(ggbBtn, title: "发 GGB", symbol: "point.3.connected.trianglepath.dotted") { [weak self] in
            guard let self else { return }
            let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            let callback = self.onSendToGeoGebra
            self.finish { callback?(t) }
        }
        configureSecondaryTransferBtn(calcBtn, title: "送计算器", symbol: "plus.slash.minus") { [weak self] in
            guard let self else { return }
            let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            let callback = self.onSendToCalculator
            self.finish { callback?(t) }
        }
        ggbBtn.isHidden = (onSendToGeoGebra == nil)
        calcBtn.isHidden = (onSendToCalculator == nil)

        configureSecondaryTransferBtn(pythonBtn, title: "Python 演算", symbol: "chevron.left.forwardslash.chevron.right") { [weak self] in
            guard let self else { return }
            let latex = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !latex.isEmpty else { return }
            let callback = self.onSendToPython
            self.finish { callback?(latex) }
        }
        pythonBtn.isHidden = mode != .formula || onSendToPython == nil
        configureSecondaryTransferBtn(aiBtn, title: "问 AI", symbol: "sparkles") { [weak self] in
            guard let self, let callback = self.onSendToAI else { return }
            let mode = self.mode
            let text = self.textView.text ?? ""
            let content = mode == .formula ? SFLatexSanitizer.sanitize(text) : text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { self.setStatus("内容为空"); return }
            self.finish { callback(content, mode) }
        }
        aiBtn.isHidden = onSendToAI == nil
        let transfers = UIScrollView()
        transfers.showsHorizontalScrollIndicator = true
        let transferRow = UIStackView(arrangedSubviews: [altInsertBtn, ggbBtn, calcBtn, pythonBtn, aiBtn])
        transferRow.axis = .horizontal
        transferRow.distribution = .fill
        transferRow.spacing = 8
        transferRow.translatesAutoresizingMaskIntoConstraints = false
        transfers.addSubview(transferRow)
        let guide = transfers.contentLayoutGuide
        NSLayoutConstraint.activate([
            transfers.heightAnchor.constraint(equalToConstant: 34),
            transferRow.heightAnchor.constraint(equalTo: transfers.frameLayoutGuide.heightAnchor),
            transferRow.topAnchor.constraint(equalTo: guide.topAnchor),
            transferRow.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            transferRow.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            transferRow.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            transferRow.widthAnchor.constraint(greaterThanOrEqualTo: transfers.frameLayoutGuide.widthAnchor)
        ])

        // Lower tier: Copy + Primary deep ink-blue CTA
        var copyCfg = UIButton.Configuration.filled()
        copyCfg.title = "复制"
        copyCfg.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        copyCfg.imagePadding = 5
        copyCfg.baseBackgroundColor = SFDesignTokens.surfaceSecondary
        copyCfg.baseForegroundColor = .label
        copyCfg.cornerStyle = .capsule
        copyCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 14, weight: .semibold)
            return out
        }
        copyBtn.configuration = copyCfg
        copyBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 104).isActive = true
        copyBtn.heightAnchor.constraint(equalToConstant: 42).isActive = true
        copyBtn.setContentHuggingPriority(.required, for: .horizontal)
        copyBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            UIPasteboard.general.string = t
            self.setStatus("已复制")
            var flash = self.copyBtn.configuration
            flash?.title = "已复制 ✓"
            self.copyBtn.configuration = flash
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
                guard let self else { return }
                var restore = self.copyBtn.configuration
                restore?.title = "复制"
                self.copyBtn.configuration = restore
            }
        }, for: .touchUpInside)

        var primaryCfg = UIButton.Configuration.filled()
        primaryCfg.title = "插入公式"
        primaryCfg.baseBackgroundColor = SFDesignTokens.actionFill
        primaryCfg.baseForegroundColor = SFDesignTokens.onActionFill
        primaryCfg.cornerStyle = .capsule
        primaryCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 14.5, weight: .semibold)
            return out
        }
        primaryInsertBtn.configuration = primaryCfg
        primaryInsertBtn.heightAnchor.constraint(equalToConstant: 42).isActive = true
        primaryInsertBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.mode == .formula {
                self.insertAsFormula()
            } else {
                self.insertAsTextCard()
            }
        }, for: .touchUpInside)

        let primaryRow = UIStackView(arrangedSubviews: [copyBtn, primaryInsertBtn])
        primaryRow.axis = .horizontal
        primaryRow.spacing = 8
        primaryRow.alignment = .center

        let footerStack = UIStackView(arrangedSubviews: [transfers, primaryRow])
        footerStack.axis = .vertical
        footerStack.spacing = 8
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(footerStack)

        NSLayoutConstraint.activate([
            sep.topAnchor.constraint(equalTo: container.topAnchor),
            sep.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 0.5),

            footerStack.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 8),
            footerStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            footerStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            footerStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10)
        ])
        return container
    }

    private func configureSecondaryTransferBtn(_ btn: UIButton, title: String, symbol: String, action: @escaping () -> Void) {
        SFDesignTokens.applyNoPlatterHover(to: btn)
        btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
        cfg.imagePadding = 4
        cfg.baseBackgroundColor = SFDesignTokens.surfaceSecondary
        cfg.baseForegroundColor = .label
        cfg.background.cornerRadius = 10
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12.5, weight: .semibold)
            return out
        }
        btn.configuration = cfg
        btn.layer.cornerRadius = 10
        btn.layer.cornerCurve = .continuous
        btn.clipsToBounds = true
        btn.titleLabel?.numberOfLines = 1
        btn.titleLabel?.adjustsFontSizeToFitWidth = true
        btn.titleLabel?.minimumScaleFactor = 0.85
        btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    // MARK: - Actions & Mode Sync

    public func switchMode(_ next: SFOCRMode) {
        guard mode != next else { return }
        mode = next
        updateTitle()
        if isViewLoaded {
            modeControl.selectedSegmentIndex = next.rawValue
            applyModeLayout()
            runRecognition()
        }
        onModeChanged?(next)
    }

    private func applyModeLayout() {
        let isFormula = (mode == .formula)
        pythonBtn.isHidden = !isFormula || onSendToPython == nil
        previewHost.isHidden = !isFormula
        previewDivider.isHidden = !isFormula
        textHeightConstraint.constant = isFormula ? 82 : 156

        var altCfg = altInsertBtn.configuration
        altCfg?.title = isFormula ? "替换原文" : "插入公式"
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        altCfg?.image = UIImage(
            systemName: isFormula ? "arrow.triangle.2.circlepath" : "function",
            withConfiguration: symbolConfig
        )
        altInsertBtn.configuration = altCfg
        updateInsertButtons()
        altInsertBtn.accessibilityLabel = isFormula ? "删除原手写并替换为公式" : "插入公式"

        var primaryCfg = primaryInsertBtn.configuration
        primaryCfg?.title = isFormula ? "插入公式" : "插入文本卡"
        primaryInsertBtn.configuration = primaryCfg

        applySyntaxHighlight()
        updatePreviewBackground()
        schedulePreviewUpdate(immediate: true)
    }

    private func formulaSize(_ latex: String) -> CGSize {
        if let measurement, measurement.latex == latex { return measurement.size }
        let lines = latex.components(separatedBy: "\n")
        let count = lines.map(\.count).max() ?? 0
        let tall = latex.contains("\\frac") || latex.contains("\\int") || latex.contains("\\sum")
        return CGSize(width: min(960, max(56, 16 + CGFloat(count) * 17)),
                      height: min(520, max(36, CGFloat(lines.count) * (tall ? 74 : 42))))
    }

    private func textSize(_ text: String) -> CGSize {
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: 504, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: UIFont.systemFont(ofSize: 20, weight: .regular)], context: nil)
        return CGSize(width: min(520, max(72, ceil(bounds.width) + 16)),
                      height: min(640, max(36, ceil(bounds.height) + 12)))
    }

    private func insertAsFormula() {
        guard !isCommittingInsert else { return }
        let t = SFLatexSanitizer.sanitize(textView.text ?? "")
        guard !t.isEmpty else {
            setStatus("内容为空")
            return
        }
        guard confirmInsertIfNeeded(contentToCopy: t) else { return }
        let item = SFFormulaItem(
            worldRect: CGRect(origin: CGPoint(x: 120, y: 200), size: formulaSize(t)),
            latex: t,
            bgColorARGB: bgPicker.selectedARGB
        )
        if let onCommitFormula {
            onCommitFormula(item, beginCommit(failure: "插入失败，请检查当前页卡片数量或容量上限"))
            return
        }
        onInsertFormula?(item)
        finish()
    }

    private func replaceOriginalWithFormula() {
        guard !isCommittingInsert else { return }
        let latex = SFLatexSanitizer.sanitize(textView.text ?? "")
        guard !latex.isEmpty else { setStatus("内容为空"); return }
        guard canReplaceOriginal, let replace = onReplaceFormula, confirmInsertIfNeeded(contentToCopy: latex) else { return }
        let item = SFFormulaItem(worldRect: CGRect(origin: .zero, size: formulaSize(latex)), latex: latex, bgColorARGB: bgPicker.selectedARGB)
        replace(item, beginCommit(failure: "替换失败，请重新选择原笔迹"))
    }

    private func insertAsTextCard() {
        guard !isCommittingInsert else { return }
        let t = textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else {
            setStatus("内容为空")
            return
        }
        guard confirmInsertIfNeeded(contentToCopy: t) else { return }
        let card = SFTextCard(
            worldRect: CGRect(origin: CGPoint(x: 120, y: 240), size: textSize(t)),
            text: t,
            bgColorARGB: bgPicker.selectedARGB
        )
        if let onCommitText {
            onCommitText(card, beginCommit(failure: "插入失败，请检查当前页卡片数量或容量上限"))
            return
        }
        onInsertText?(card)
        finish()
    }

    private func presentFullImagePreview() {
        let vc = UIViewController()
        vc.modalPresentationStyle = .formSheet
        vc.view.backgroundColor = SFDesignTokens.formBackground
        let iv = UIImageView(image: sourceImage)
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        vc.view.addSubview(iv)
        let close = SFDesignTokens.makeGlassCircleHeaderButton(symbol: "xmark", accessibilityLabel: "关闭图片预览") { [weak vc] in
            vc?.dismiss(animated: true)
        }
        vc.view.addSubview(close)
        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.topAnchor, constant: 12),
            close.trailingAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            iv.topAnchor.constraint(equalTo: close.bottomAnchor, constant: 8),
            iv.bottomAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            iv.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor, constant: 16),
            iv.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor, constant: -16)
        ])
        present(vc, animated: true)
    }

    private func updateTitle() {
        title = mode == .formula ? "手写转公式" : "手写转文字"
    }

    private func setStatus(_ text: String) {
        statusPill.text = "  \(text)  "
    }

    private func updateSourceTagBanner() {
        let trimmed = sourceTag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            sourceTagBanner.isHidden = true
            sourceTagLabel.text = nil
        } else {
            sourceTagBanner.isHidden = false
            sourceTagLabel.text = "来源：\(trimmed)"
            sourceTagBanner.accessibilityLabel = "识别来源：\(trimmed)"
        }
    }

    private func updateAppearanceColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        textContainer.backgroundColor = isDark
            ? SFDesignTokens.surfaceSecondary
            : UIColor(red: 0xEF / 255.0, green: 0xF1 / 255.0, blue: 0xF3 / 255.0, alpha: 1.0)
        resultCard.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        fallbackBanner.layer.borderColor = SFDesignTokens.accentAmber.resolvedColor(with: traitCollection).withAlphaComponent(0.35).cgColor
        sourceTagBanner.layer.borderColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).withAlphaComponent(0.32).cgColor
        updatePreviewBackground()
    }

    private func updatePreviewBackground() {
        if let bg = SFCardBackgroundPicker.uiColor(for: bgPicker.selectedARGB) {
            previewHost.backgroundColor = bg
        } else {
            previewHost.backgroundColor = SFDesignTokens.surfaceElevated
        }
    }

    private func updateClearButtonVisibility() {
        clearInlineBtn.isHidden = (textView.text ?? "").isEmpty
    }

    private func applySyntaxHighlight() {
        guard mode == .formula, !isApplyingHighlight, textView.markedTextRange == nil else { return }
        let raw = textView.text ?? ""
        let selected = textView.selectedRange
        isApplyingHighlight = true
        defer { isApplyingHighlight = false }

        let baseFont = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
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
        textView.attributedText = attr
        if selected.location <= attr.length, selected.length <= attr.length - selected.location {
            textView.selectedRange = selected
        }
    }

    public func textViewDidChange(_ textView: UITextView) {
        guard !isApplyingHighlight else { return }
        invalidateRecognition()
        setStatus("已编辑")
        applySyntaxHighlight()
        updateClearButtonVisibility()
        schedulePreviewUpdate()
    }

    // MARK: - Live KaTeX Preview

    private var lastRecovery = -Double.infinity

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        previewReady = false
        let now = CACurrentMediaTime()
        guard now - lastRecovery > 10,
              let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") else {
            setStatus("公式预览暂不可用，仍可编辑文本")
            return
        }
        lastRecovery = now
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("document.body.classList.add('preview');", completionHandler: nil)
        previewReady = true
        updatePreview()
    }

    private func schedulePreviewUpdate(immediate: Bool = false) {
        previewDebounce?.cancel()
        guard mode == .formula else { return }
        if immediate {
            updatePreview()
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.updatePreview() }
        previewDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func updatePreview() {
        guard mode == .formula else { return }
        let sanitized = SFLatexSanitizer.sanitize(textView.text ?? "")
        previewPlaceholder.isHidden = !sanitized.isEmpty
        previewWebView.isHidden = sanitized.isEmpty
        guard previewReady, !sanitized.isEmpty else { return }

        let isDark = traitCollection.userInterfaceStyle == .dark
        let hasLightBg = ((bgPicker.selectedARGB >> 24) & 0xFF) > 0
        let color = (!hasLightBg && isDark) ? "#f1f5f9" : "#0f172a"
        let script = """
        if (typeof window.__sfRenderKaTeX === 'function') {
          return await window.__sfRenderKaTeX(latex, 24, color, true, false);
        }
        return { ok: false, width: 0, height: 0 };
        """
        previewWebView.callAsyncJavaScript(script, arguments: ["latex": sanitized, "color": color], in: nil, in: .page) { [weak self] result in
            guard let self, self.mode == .formula,
                  SFLatexSanitizer.sanitize(self.textView.text ?? "") == sanitized else { return }
            self.measurement = nil
            guard case .success(let raw) = result, let dict = raw as? [String: Any],
                  dict["ok"] as? Bool == true, (dict["error"] as? String ?? "").isEmpty,
                  let w = dict["width"] as? NSNumber, let h = dict["height"] as? NSNumber,
                  w.doubleValue > 0, h.doubleValue > 0 else { return }
            // KaTeX preview already includes 12 pt horizontal and 8 pt vertical insets per side.
            let scale = 34.0 / 24.0
            self.measurement = (sanitized, CGSize(
                width: max(56, min(960, ceil((w.doubleValue - 24) * scale) + 16)),
                height: max(36, min(520, ceil((h.doubleValue - 16) * scale) + 12))))
        }
    }

    // MARK: - Guard & Recognition

    /// Invokes `onConfirmInsert` if installed; when rejected, keeps the result open and warns clearly.
    private func confirmInsertIfNeeded(contentToCopy: String) -> Bool {
        guard let guardFn = onConfirmInsert else { return true }
        if guardFn(sourceTag) { return true }

        let trimmed = sourceTag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let originNote = trimmed.isEmpty
            ? "当前打开的页面或笔记本已发生变化"
            : "此结果来自「\(trimmed)」，当前打开的页面或笔记本已发生变化"
        setStatus("已阻止跨页插入")

        let dialog = SFGlassDialog(
            title: "来源页面已切换",
            message: "\(originNote)，已阻止自动写入以防错插。\n你可以先复制结果，或切回原页面后再插入。",
            preferredStyle: .alert
        )
        dialog.addAction(SFDialogAction(title: "复制结果", style: .default, allowsCommandReturn: true) { [weak self] _ in
            UIPasteboard.general.string = contentToCopy
            self?.setStatus("已复制")
        })
        dialog.addAction(SFDialogAction(title: "取消", style: .cancel))
        present(dialog, animated: true)
        return false
    }

    private func setResultText(_ value: String) {
        textView.text = value
        applySyntaxHighlight()
        updateClearButtonVisibility()
        schedulePreviewUpdate(immediate: true)
    }

    private func runOnlineOCR() {
        guard !isCommittingInsert, onlineTask == nil else { return }
        retryLocal = false
        onlineBtn.isEnabled = false
        recognitionGeneration &+= 1
        let gen = recognitionGeneration
        let provider = OnlineOcrClient.currentProvider
        let requestedMode = mode
        setStatus("正在调用 \(provider.displayName)…")
        let img = sourceImage
        onlineTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.recognitionGeneration == gen {
                    self.onlineTask = nil
                    self.onlineBtn.isEnabled = true
                }
            }
            do {
                let text = try await OnlineOcrClient.recognize(image: img, mode: requestedMode, provider: provider)
                guard let self, self.recognitionGeneration == gen else { return }
                self.fallbackBanner.isHidden = true
                self.setResultText(text)
                self.setStatus("\(provider.displayName) 完成")
            } catch {
                guard let self, self.recognitionGeneration == gen else { return }
                if let network = error as? URLError {
                    switch network.code {
                    case .cancelled: return
                    case .timedOut: self.setStatus("识别超时，请稍后重试")
                    case .notConnectedToInternet, .networkConnectionLost: self.setStatus("网络已断开，请检查连接")
                    default: self.setStatus("在线识别连接失败")
                    }
                } else {
                    self.setStatus(error.localizedDescription)
                }
            }
        }
    }

    private func openOnlineOCRSettings() {
        let vc = OnlineOcrSettingsViewController()
        present(SFGlassPanelController(root: vc, width: 580), animated: true)
    }

    private func invalidateRecognition() {
        recognitionGeneration &+= 1
        retryLocal = false
        onlineTask?.cancel()
        onlineTask = nil
        onlineBtn.isEnabled = true
    }

    static func uprightImage(_ image: UIImage) -> CGImage? {
        let width = image.size.width * image.scale
        let height = image.size.height * image.scale
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              max(width, height) <= 32768, width * height <= 64_000_000 else { return nil }
        if image.imageOrientation == .up, let cg = image.cgImage { return cg }
        let scale = min(1, 2048 / max(width, height))
        let size = CGSize(width: max(1, (width * scale).rounded()), height: max(1, (height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }

    private func runRecognition() {
        invalidateRecognition()
        guard !isCommittingInsert else { return }
        guard let cg = Self.uprightImage(sourceImage) else {
            setStatus("无法读取图像")
            fallbackBanner.isHidden = true
            return
        }
        let gen = recognitionGeneration
        fallbackBanner.isHidden = true
        setStatus(mode == .formula ? "正在本地识别…" : "正在 Vision 识别…")

        if localInFlight {
            retryLocal = true
            return
        }
        localInFlight = true
        recognizeLocal(cg, mode) { [weak self] outcome in
            guard let self else { return }
            self.localInFlight = false
            if self.retryLocal {
                self.retryLocal = false
                self.runRecognition()
                return
            }
            guard self.recognitionGeneration == gen else { return }
            switch outcome {
            case .ppFormulaNet(let latex, let elapsedMs):
                self.fallbackBanner.isHidden = true
                self.setResultText(latex)
                self.setStatus(String(format: "PP-FormulaNet · %.2fs", Double(elapsedMs) / 1000.0))
            case .pix2textMFR(let latex, let elapsedMs):
                self.fallbackBanner.isHidden = true
                self.setResultText(latex)
                self.setStatus(String(format: "Pix2Text · %.2fs", Double(elapsedMs) / 1000.0))
            case .paddleOCRVL(let latex, let elapsedMs):
                self.fallbackBanner.isHidden = true
                self.setResultText(latex)
                self.setStatus(String(format: "PaddleOCR-VL · %.2fs", Double(elapsedMs) / 1000.0))
            case .visionFallback(let text, let reason):
                self.setResultText(text)
                self.fallbackLabel.text = reason.userHint
                self.fallbackBanner.isHidden = !reason.shouldPromptModelManager
                self.setStatus(text.isEmpty ? "未识别到内容" : "Vision 回退")
            case .visionText(let text):
                self.fallbackBanner.isHidden = true
                self.setResultText(text)
                self.setStatus(text.isEmpty ? "未识别到文字" : "Vision 完成")
            }
        }
    }

    public var panelAction: UIAction {
        UIAction(title: "公式模型管理", image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in
            self?.openModelManager()
        }
    }

    private func openModelManager() {
        let vc = FormulaModelManagerViewController()
        vc.onModelChanged = { [weak self] in
            guard let self, self.mode == .formula else { return }
            self.runRecognition()
        }
        present(SFGlassPanelController(root: vc), animated: true)
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func finish(completion: (() -> Void)? = nil) {
        invalidateRecognition()
        if isEmbedded {
            onClosePanel?()
            completion?()
        } else {
            dismiss(animated: true, completion: completion)
        }
    }
}
