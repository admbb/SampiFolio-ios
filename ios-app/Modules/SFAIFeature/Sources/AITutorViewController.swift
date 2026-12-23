import UIKit
import SFModel
import SFNetwork
import SFUIKitDesign

private final class AIHeaderLayoutView: UIView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// Answer-first single-row glass AI Math Tutor floating window (V9 §14).
/// Hosts a 52pt custom header inside `SFFloatingToolWindow` (preserving maximize button),
/// 44pt answer toolbar + shared card, 28pt single-row quick prompts, and bottom-docked input card.
public final class AITutorViewController: UIViewController, UITextViewDelegate {
    private let sseClient = AITutorSSEClient()

    // Single-row custom header mounted into SFFloatingToolWindow.titleBar
    private let customHeaderView = AIHeaderLayoutView()
    public var headerView: UIView { customHeaderView }
    private let headerIcon = UIImageView()
    private let headerTitle = UILabel()
    private let newChatBtn = UIButton(type: .system)
    private let templateBtn = UIButton(type: .system)
    private let settingsBtn = UIButton(type: .system)
    private let headerOverflowBtn = UIButton(type: .system)
    private let headerDivider = UIView()

    // Answer toolbar (44pt)
    private let answerToolbar = UIView()
    private let responseModeSeg = UISegmentedControl(items: ["原文", "分块", "公式预览"])
    private let responseModeMenuBtn = UIButton(type: .system)
    private let copyBtn = UIButton(type: .system)
    private let insertBtn = UIButton(type: .system)

    // Shared Answer card (fills remaining vertical height)
    private let answerCard = UIView()
    private let responseView = UITextView()
    private let markdownView = MarkdownBlockStackView()
    private let katexPreviewView = MarkdownKaTeXPreviewView()
    private let emptyStateLabel = UILabel()
    private let cardBanner = UIView()
    private let cardBannerLabel = UILabel()

    // Single-row quick prompts (28pt visual pills inside 44pt touch band)
    private let quickPromptScroll = UIScrollView()
    private let quickPromptStack = UIStackView()

    // Bottom-docked input card
    private let inputCard = UIView()
    private let promptField = UITextView()
    private let promptPlaceholder = UILabel()
    private let attachBtn = UIButton(type: .system)
    private let modelBtn = UIButton(type: .system)
    private let sendStopBtn = UIButton(type: .system)
    private var inputHeightConstraint: NSLayoutConstraint!
    private var promptRowHeightConstraint: NSLayoutConstraint!

    // State
    public var workspaceID: String = "default"
    public var isEmbedded: Bool = false
    public var attachedSnapshot: UIImage? {
        didSet {
            if attachedSourceLabel == nil && attachedSnapshot != nil {
                attachedSourceLabel = "画布"
            }
            refreshAttachmentCapsule()
        }
    }
    private var attachedSourceLabel: String?
    private var userWantsAttachment = true
    private var katexAvailable = true
    private var selectedStage: SFTeachingStage = .example
    private var lastAutoFilledPrompt: String?
    private var streamTask: Task<Void, Never>?
    private var requestID = UUID()
    private var answerText = ""
    private var isStreaming = false
    private var lastStreamRenderTime: CFTimeInterval = 0
    private var lastSubmittedPrompt = ""
    private var lastProviderKey = ""
    private var hideBannerWorkItem: DispatchWorkItem?
    private var headerBreakpoint: Int = -1
    private var shellWidthProvider: (() -> CGFloat)?
    private var userScrolledUp = false

    public var onInsertAnswerCard: ((SFTextCard) -> Void)?
    public var onInsertFormula: ((String) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "AI 数学助教"
        view.backgroundColor = .clear

        buildHeader()
        buildBody()
        restoreLatestConversation()
        rebuildQuickPrompts()
        refreshModelMenu()
        refreshAttachmentCapsule()
        updateAnswerActions()
        updateSendStopButton()
        applyResponseDisplayMode()
    }

    deinit {
        hideBannerWorkItem?.cancel()
        streamTask?.cancel()
        katexPreviewView.releaseWebContent()
    }

    /// Installs the single 52pt custom header into the shared B1 floating shell (keeps maximize button!).
    public func attachHeader(to shell: SFFloatingToolWindow) {
        shellWidthProvider = { [weak shell] in shell?.bounds.width ?? 0 }
        customHeaderView.onLayout = { [weak self, weak shell] in
            guard let self, let shell else { return }
            self.layoutHeader(shellWidth: shell.bounds.width)
        }
        shell.installCustomHeader(
            headerView,
            showsMaximizeButton: true,
            allowsDoubleTapMaximize: false,
            cornerMaskDisabled: true
        )
        shell.layoutIfNeeded()
        layoutHeader(shellWidth: shell.bounds.width)
    }

    /// Always updates attachment source on the live controller (handles open AND recall, V9 §14.7).
    public func updateAttachmentSource(image: UIImage?, label: String?) {
        attachedSnapshot = image
        attachedSourceLabel = (image != nil) ? (label ?? "画布") : nil
        refreshAttachmentCapsule()
    }

    /// Cancels any active streaming request cleanly on window close.
    public func cancelPendingRequest() {
        streamTask?.cancel()
        streamTask = nil
        requestID = UUID()
        isStreaming = false
        updateSendStopButton()
        updateAnswerActions()
        refreshModelMenu()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = boundsWidth()
        layoutHeader(shellWidth: shellWidthProvider?() ?? w)
        updateResponsiveToolbar(width: w)
        updatePromptInputHeight()
    }

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        katexPreviewView.releaseWebContent()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        let fill = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        [newChatBtn, templateBtn, settingsBtn, headerOverflowBtn].forEach { $0.backgroundColor = fill }
        headerDivider.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.55)
        let cardBG = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor.secondarySystemBackground : UIColor.white
        }
        answerCard.backgroundColor = cardBG
        inputCard.backgroundColor = cardBG
        refreshAttachmentCapsule()
    }

    private func boundsWidth() -> CGFloat {
        view.bounds.width > 0 ? view.bounds.width : 460
    }

    // MARK: - Header Construction

    private func buildHeader() {
        headerView.backgroundColor = .clear

        headerIcon.image = UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        headerIcon.tintColor = SFDesignTokens.brandAccent
        headerIcon.contentMode = .scaleAspectFit
        headerIcon.isUserInteractionEnabled = false

        headerTitle.text = "AI 数学助教"
        headerTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        headerTitle.textColor = .label
        headerTitle.lineBreakMode = .byTruncatingTail
        headerTitle.isUserInteractionEnabled = false
        headerTitle.accessibilityTraits = .header

        styleCircleHeaderBtn(newChatBtn, symbol: "arrow.counterclockwise", label: "新对话") { [weak self] in
            self?.confirmNewConversation()
        }
        styleCircleHeaderBtn(templateBtn, symbol: "square.and.pencil", label: "提示词模板") { [weak self] in
            self?.presentPromptSettings()
        }
        styleCircleHeaderBtn(settingsBtn, symbol: "slider.horizontal.3", label: "服务设置") { [weak self] in
            self?.presentServiceSettings()
        }
        styleCircleHeaderBtn(headerOverflowBtn, symbol: "ellipsis", label: "更多助教操作") {}
        headerOverflowBtn.showsMenuAsPrimaryAction = true
        headerOverflowBtn.menu = UIMenu(children: [
            UIAction(title: "新对话", image: UIImage(systemName: "arrow.counterclockwise")) { [weak self] _ in self?.confirmNewConversation() },
            UIAction(title: "提示词模板", image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in self?.presentPromptSettings() },
            UIAction(title: "服务设置", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in self?.presentServiceSettings() }
        ])

        headerDivider.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.55)
        headerDivider.isUserInteractionEnabled = false

        [headerIcon, headerTitle, newChatBtn, templateBtn, settingsBtn, headerOverflowBtn, headerDivider].forEach {
            headerView.addSubview($0)
        }
    }

    private func styleCircleHeaderBtn(_ b: UIButton, symbol: String, label: String, action: @escaping () -> Void) {
        b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)), for: .normal)
        b.tintColor = .label
        b.backgroundColor = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06)
        b.layer.cornerRadius = 16
        b.layer.cornerCurve = .continuous
        b.accessibilityLabel = label
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private func layoutHeader(shellWidth w: CGFloat) {
        let hw = headerView.bounds.width
        guard hw > 10 else { return }
        let rowY: CGFloat = 30
        let bp = w >= 400 ? 2 : (w >= 352 ? 1 : 0)
        if headerBreakpoint != bp {
            headerBreakpoint = bp
            headerTitle.text = bp == 1 ? "AI 助教" : "AI 数学助教"
        }

        let compactActions = (bp == 0)
        newChatBtn.isHidden = compactActions
        templateBtn.isHidden = compactActions
        settingsBtn.isHidden = compactActions
        headerOverflowBtn.isHidden = !compactActions

        var rx = hw - 6
        headerDivider.frame = CGRect(x: rx - 1, y: rowY - 8, width: 1, height: 16)
        rx -= 8
        if compactActions {
            rx -= 32
            headerOverflowBtn.frame = CGRect(x: rx, y: rowY - 16, width: 32, height: 32)
            rx -= 6
        } else {
            for b in [settingsBtn, templateBtn, newChatBtn] {
                rx -= 32
                b.frame = CGRect(x: rx, y: rowY - 16, width: 32, height: 32)
                rx -= 6
            }
        }

        let lx: CGFloat = bp == 0 ? 10 : 12
        headerIcon.frame = CGRect(x: lx, y: rowY - 10, width: 20, height: 20)
        let titleX = lx + 26
        let titleW = max(24, rx - titleX - 4)
        headerTitle.frame = CGRect(x: titleX, y: rowY - 12, width: titleW, height: 24)
    }

    // MARK: - Main Body Construction

    private func buildBody() {
        let cardBG = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor.secondarySystemBackground : UIColor.white
        }

        // Answer toolbar (44pt)
        answerToolbar.translatesAutoresizingMaskIntoConstraints = false
        responseModeSeg.selectedSegmentIndex = 0
        responseModeSeg.setTitleTextAttributes([
            .font: UIFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: UIColor.secondaryLabel
        ], for: .normal)
        responseModeSeg.setTitleTextAttributes([
            .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: UIColor.label
        ], for: .selected)
        responseModeSeg.addAction(UIAction { [weak self] _ in self?.applyResponseDisplayMode() }, for: .valueChanged)
        responseModeSeg.translatesAutoresizingMaskIntoConstraints = false

        var modeMenuCfg = UIButton.Configuration.gray()
        modeMenuCfg.title = "原文"
        modeMenuCfg.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        modeMenuCfg.imagePlacement = .trailing
        modeMenuCfg.imagePadding = 4
        modeMenuCfg.cornerStyle = .capsule
        modeMenuCfg.baseForegroundColor = .label
        responseModeMenuBtn.configuration = modeMenuCfg
        responseModeMenuBtn.showsMenuAsPrimaryAction = true
        responseModeMenuBtn.isHidden = true
        responseModeMenuBtn.translatesAutoresizingMaskIntoConstraints = false
        refreshResponseModeMenu()

        var copyCfg = UIButton.Configuration.plain()
        copyCfg.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium))
        copyCfg.baseForegroundColor = .secondaryLabel
        copyCfg.contentInsets = .init(top: 6, leading: 6, bottom: 6, trailing: 6)
        copyBtn.configuration = copyCfg
        copyBtn.accessibilityLabel = "复制回答"
        copyBtn.addAction(UIAction { [weak self] _ in self?.copyAnswer() }, for: .touchUpInside)
        copyBtn.translatesAutoresizingMaskIntoConstraints = false

        configureInsertButton(iconOnly: false)
        insertBtn.addAction(UIAction { [weak self] _ in self?.insertAnswerCard() }, for: .touchUpInside)
        insertBtn.translatesAutoresizingMaskIntoConstraints = false

        [responseModeSeg, responseModeMenuBtn, copyBtn, insertBtn].forEach { answerToolbar.addSubview($0) }

        // Shared Answer Card (continuous R=16)
        answerCard.translatesAutoresizingMaskIntoConstraints = false
        answerCard.backgroundColor = cardBG
        answerCard.layer.cornerRadius = 16
        answerCard.layer.cornerCurve = .continuous
        answerCard.clipsToBounds = true

        responseView.translatesAutoresizingMaskIntoConstraints = false
        responseView.backgroundColor = .clear
        responseView.isEditable = false
        responseView.font = .preferredFont(forTextStyle: .body)
        responseView.adjustsFontForContentSizeCategory = true
        responseView.textColor = .label
        responseView.textContainerInset = UIEdgeInsets(top: 14, left: 15, bottom: 14, right: 15)
        responseView.delegate = self
        responseView.accessibilityLabel = "助教回答"

        markdownView.translatesAutoresizingMaskIntoConstraints = false
        markdownView.isHidden = true
        markdownView.onCopyLatex = { [weak self] _ in self?.showTransientBanner("已复制公式 LaTeX") }
        markdownView.onInsertFormula = { [weak self] latex in
            guard let self else { return }
            guard let handler = self.onInsertFormula else {
                self.showTransientBanner("当前视图暂不支持插入公式", isError: true)
                return
            }
            handler(latex)
            self.showTransientBanner("已插入公式到画布")
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }

        katexPreviewView.translatesAutoresizingMaskIntoConstraints = false
        katexPreviewView.isHidden = true
        katexPreviewView.onFallbackNeeded = { [weak self] in
            guard let self else { return }
            self.katexAvailable = false
            if self.responseModeSeg.selectedSegmentIndex == 2 {
                self.responseModeSeg.selectedSegmentIndex = 1
                self.applyResponseDisplayMode()
                self.showTransientBanner("未加载离线 KaTeX，已切换到分块排版")
            }
        }

        emptyStateLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyStateLabel.text = "输入题目，或附带画布提问"
        emptyStateLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyStateLabel.adjustsFontForContentSizeCategory = true
        emptyStateLabel.textColor = .tertiaryLabel
        emptyStateLabel.textAlignment = .center
        emptyStateLabel.numberOfLines = 0

        cardBanner.translatesAutoresizingMaskIntoConstraints = false
        cardBanner.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.95)
        cardBanner.layer.cornerRadius = 10
        cardBanner.layer.cornerCurve = .continuous
        cardBanner.isHidden = true
        cardBannerLabel.translatesAutoresizingMaskIntoConstraints = false
        cardBannerLabel.font = .preferredFont(forTextStyle: .caption1)
        cardBannerLabel.adjustsFontForContentSizeCategory = true
        cardBannerLabel.textColor = .secondaryLabel
        cardBannerLabel.numberOfLines = 2
        cardBanner.addSubview(cardBannerLabel)

        [responseView, markdownView, katexPreviewView, emptyStateLabel, cardBanner].forEach { answerCard.addSubview($0) }

        // Single-row quick prompts (28pt pills inside 44pt touch band)
        quickPromptScroll.translatesAutoresizingMaskIntoConstraints = false
        quickPromptScroll.showsHorizontalScrollIndicator = false
        quickPromptScroll.showsVerticalScrollIndicator = false
        quickPromptStack.axis = .horizontal
        quickPromptStack.alignment = .center
        quickPromptStack.spacing = 7
        quickPromptStack.translatesAutoresizingMaskIntoConstraints = false
        quickPromptScroll.addSubview(quickPromptStack)

        // Bottom-docked Input Card (continuous R=16)
        inputCard.translatesAutoresizingMaskIntoConstraints = false
        inputCard.backgroundColor = cardBG
        inputCard.layer.cornerRadius = 16
        inputCard.layer.cornerCurve = .continuous
        inputCard.clipsToBounds = true

        promptField.translatesAutoresizingMaskIntoConstraints = false
        promptField.backgroundColor = .clear
        promptField.font = .preferredFont(forTextStyle: .body)
        promptField.adjustsFontForContentSizeCategory = true
        promptField.textColor = .label
        promptField.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 6, right: 10)
        promptField.delegate = self
        promptField.accessibilityLabel = "输入问题"

        promptPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        promptPlaceholder.text = "输入问题…"
        promptPlaceholder.font = .preferredFont(forTextStyle: .body)
        promptPlaceholder.textColor = .tertiaryLabel
        promptPlaceholder.isUserInteractionEnabled = false

        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        promptField.inputAccessoryView = toolbar

        attachBtn.translatesAutoresizingMaskIntoConstraints = false
        attachBtn.addAction(UIAction { [weak self] _ in self?.handleAttachButtonTapped() }, for: .touchUpInside)

        modelBtn.translatesAutoresizingMaskIntoConstraints = false
        modelBtn.showsMenuAsPrimaryAction = true

        sendStopBtn.translatesAutoresizingMaskIntoConstraints = false
        sendStopBtn.layer.cornerRadius = 19
        sendStopBtn.layer.cornerCurve = .continuous
        sendStopBtn.accessibilityIdentifier = "ai.sendStop"
        sendStopBtn.addAction(UIAction { [weak self] _ in self?.handleSendOrStop() }, for: .touchUpInside)

        [promptField, promptPlaceholder, attachBtn, modelBtn, sendStopBtn].forEach { inputCard.addSubview($0) }
        [answerToolbar, answerCard, quickPromptScroll, inputCard].forEach { view.addSubview($0) }

        inputHeightConstraint = promptField.heightAnchor.constraint(equalToConstant: 46)
        promptRowHeightConstraint = quickPromptScroll.heightAnchor.constraint(equalToConstant: 36)

        NSLayoutConstraint.activate([
            answerToolbar.topAnchor.constraint(equalTo: view.topAnchor),
            answerToolbar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            answerToolbar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            answerToolbar.heightAnchor.constraint(equalToConstant: 44),

            responseModeSeg.leadingAnchor.constraint(equalTo: answerToolbar.leadingAnchor),
            responseModeSeg.centerYAnchor.constraint(equalTo: answerToolbar.centerYAnchor),
            responseModeSeg.heightAnchor.constraint(equalToConstant: 30),

            responseModeMenuBtn.leadingAnchor.constraint(equalTo: answerToolbar.leadingAnchor),
            responseModeMenuBtn.centerYAnchor.constraint(equalTo: answerToolbar.centerYAnchor),
            responseModeMenuBtn.heightAnchor.constraint(equalToConstant: 32),

            insertBtn.trailingAnchor.constraint(equalTo: answerToolbar.trailingAnchor),
            insertBtn.centerYAnchor.constraint(equalTo: answerToolbar.centerYAnchor),
            insertBtn.heightAnchor.constraint(equalToConstant: 32),

            copyBtn.trailingAnchor.constraint(equalTo: insertBtn.leadingAnchor, constant: -4),
            copyBtn.centerYAnchor.constraint(equalTo: answerToolbar.centerYAnchor),
            copyBtn.widthAnchor.constraint(equalToConstant: 36),
            copyBtn.heightAnchor.constraint(equalToConstant: 36),

            answerCard.topAnchor.constraint(equalTo: answerToolbar.bottomAnchor),
            answerCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            answerCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            answerCard.bottomAnchor.constraint(equalTo: quickPromptScroll.topAnchor, constant: -6),

            responseView.topAnchor.constraint(equalTo: answerCard.topAnchor),
            responseView.bottomAnchor.constraint(equalTo: answerCard.bottomAnchor),
            responseView.leadingAnchor.constraint(equalTo: answerCard.leadingAnchor),
            responseView.trailingAnchor.constraint(equalTo: answerCard.trailingAnchor),

            markdownView.topAnchor.constraint(equalTo: answerCard.topAnchor),
            markdownView.bottomAnchor.constraint(equalTo: answerCard.bottomAnchor),
            markdownView.leadingAnchor.constraint(equalTo: answerCard.leadingAnchor),
            markdownView.trailingAnchor.constraint(equalTo: answerCard.trailingAnchor),

            katexPreviewView.topAnchor.constraint(equalTo: answerCard.topAnchor),
            katexPreviewView.bottomAnchor.constraint(equalTo: answerCard.bottomAnchor),
            katexPreviewView.leadingAnchor.constraint(equalTo: answerCard.leadingAnchor),
            katexPreviewView.trailingAnchor.constraint(equalTo: answerCard.trailingAnchor),

            emptyStateLabel.centerXAnchor.constraint(equalTo: answerCard.centerXAnchor),
            emptyStateLabel.centerYAnchor.constraint(equalTo: answerCard.centerYAnchor),
            emptyStateLabel.leadingAnchor.constraint(greaterThanOrEqualTo: answerCard.leadingAnchor, constant: 20),
            emptyStateLabel.trailingAnchor.constraint(lessThanOrEqualTo: answerCard.trailingAnchor, constant: -20),

            cardBanner.topAnchor.constraint(equalTo: answerCard.topAnchor, constant: 8),
            cardBanner.centerXAnchor.constraint(equalTo: answerCard.centerXAnchor),
            cardBanner.leadingAnchor.constraint(greaterThanOrEqualTo: answerCard.leadingAnchor, constant: 12),
            cardBanner.trailingAnchor.constraint(lessThanOrEqualTo: answerCard.trailingAnchor, constant: -12),
            cardBannerLabel.topAnchor.constraint(equalTo: cardBanner.topAnchor, constant: 6),
            cardBannerLabel.bottomAnchor.constraint(equalTo: cardBanner.bottomAnchor, constant: -6),
            cardBannerLabel.leadingAnchor.constraint(equalTo: cardBanner.leadingAnchor, constant: 10),
            cardBannerLabel.trailingAnchor.constraint(equalTo: cardBanner.trailingAnchor, constant: -10),

            quickPromptScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            quickPromptScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            quickPromptScroll.bottomAnchor.constraint(equalTo: inputCard.topAnchor, constant: -4),
            promptRowHeightConstraint,

            quickPromptStack.topAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.topAnchor),
            quickPromptStack.bottomAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.bottomAnchor),
            quickPromptStack.leadingAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.leadingAnchor),
            quickPromptStack.trailingAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.trailingAnchor),
            quickPromptStack.heightAnchor.constraint(equalTo: quickPromptScroll.frameLayoutGuide.heightAnchor),

            inputCard.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            inputCard.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            inputCard.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),

            promptField.topAnchor.constraint(equalTo: inputCard.topAnchor, constant: 2),
            promptField.leadingAnchor.constraint(equalTo: inputCard.leadingAnchor, constant: 4),
            promptField.trailingAnchor.constraint(equalTo: inputCard.trailingAnchor, constant: -4),
            inputHeightConstraint,

            promptPlaceholder.topAnchor.constraint(equalTo: promptField.topAnchor, constant: 10),
            promptPlaceholder.leadingAnchor.constraint(equalTo: promptField.leadingAnchor, constant: 15),

            attachBtn.topAnchor.constraint(equalTo: promptField.bottomAnchor, constant: 4),
            attachBtn.leadingAnchor.constraint(equalTo: inputCard.leadingAnchor, constant: 10),
            attachBtn.bottomAnchor.constraint(equalTo: inputCard.bottomAnchor, constant: -10),
            attachBtn.heightAnchor.constraint(equalToConstant: 32),

            modelBtn.centerYAnchor.constraint(equalTo: attachBtn.centerYAnchor),
            modelBtn.leadingAnchor.constraint(equalTo: attachBtn.trailingAnchor, constant: 8),
            modelBtn.trailingAnchor.constraint(lessThanOrEqualTo: sendStopBtn.leadingAnchor, constant: -8),
            modelBtn.heightAnchor.constraint(equalToConstant: 32),

            sendStopBtn.trailingAnchor.constraint(equalTo: inputCard.trailingAnchor, constant: -12),
            sendStopBtn.centerYAnchor.constraint(equalTo: attachBtn.centerYAnchor),
            sendStopBtn.widthAnchor.constraint(equalToConstant: 38),
            sendStopBtn.heightAnchor.constraint(equalToConstant: 38)
        ])
    }

    private func configureInsertButton(iconOnly: Bool) {
        var cfg = UIButton.Configuration.tinted()
        cfg.cornerStyle = .capsule
        cfg.baseForegroundColor = SFDesignTokens.brandText
        cfg.baseBackgroundColor = SFDesignTokens.selectionFill
        if iconOnly {
            cfg.image = UIImage(systemName: "plus.square.on.square", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
            cfg.title = nil
            cfg.contentInsets = .init(top: 6, leading: 8, bottom: 6, trailing: 8)
        } else {
            cfg.title = "插入画布"
            cfg.contentInsets = .init(top: 6, leading: 12, bottom: 6, trailing: 12)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 13, weight: .semibold)
                return out
            }
        }
        insertBtn.configuration = cfg
        insertBtn.accessibilityLabel = "插入画布"
    }

    private func updateResponsiveToolbar(width w: CGFloat) {
        let ultraNarrow = w < 352
        let narrow = w < 400
        responseModeSeg.isHidden = ultraNarrow
        responseModeMenuBtn.isHidden = !ultraNarrow
        configureInsertButton(iconOnly: narrow)
        let tightH = view.bounds.height > 0 && view.bounds.height < 280
        promptRowHeightConstraint.constant = tightH ? 0 : 36
        quickPromptScroll.isHidden = tightH
    }

    private func refreshResponseModeMenu() {
        let titles = ["原文", "分块", "公式预览"]
        let idx = max(0, min(2, responseModeSeg.selectedSegmentIndex))
        if var cfg = responseModeMenuBtn.configuration {
            cfg.title = titles[idx]
            responseModeMenuBtn.configuration = cfg
        }
        responseModeMenuBtn.menu = UIMenu(children: titles.enumerated().map { i, name in
            UIAction(title: name, state: i == idx ? .on : .off) { [weak self] _ in
                self?.responseModeSeg.selectedSegmentIndex = i
                self?.applyResponseDisplayMode()
            }
        })
    }

    // MARK: - Quick Prompts (single-row mixed stages & templates)

    private func rebuildQuickPrompts() {
        quickPromptStack.arrangedSubviews.forEach {
            quickPromptStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let customs = SFAIPromptSettingsStore.loadQuickPrompts()
        // Default visible order: 例题, 分步讲解, 一题多解, 易错点, 概念, 总结 (+ remaining stages + customs)
        let stageItems: [(String, SFTeachingStage)] = [
            ("例题", .example),
            ("易错点", .mistake),
            ("概念", .concept),
            ("总结", .summary),
            ("导入", .intro),
            ("练习", .practice)
        ]
        let templateItems: [(String, String)] = [
            ("分步讲解", "请分步讲解这道题的思路、关键变形与易错点。"),
            ("一题多解", "请提供至少两种不同思路解法，并对比各自适用场景。")
        ] + customs.map { ($0.title, $0.prompt) }

        func addChip(title: String, selected: Bool, action: @escaping () -> Void) {
            let b = UIButton(type: .system)
            var cfg = UIButton.Configuration.filled()
            cfg.title = title
            cfg.cornerStyle = .capsule
            cfg.baseForegroundColor = selected ? SFDesignTokens.brandText : .secondaryLabel
            cfg.baseBackgroundColor = selected ? SFDesignTokens.selectionFill : UIColor.label.withAlphaComponent(0.05)
            cfg.contentInsets = .init(top: 5, leading: 11, bottom: 5, trailing: 11)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 12, weight: selected ? .semibold : .medium)
                return out
            }
            b.configuration = cfg
            b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            b.addAction(UIAction { _ in action() }, for: .touchUpInside)
            quickPromptStack.addArrangedSubview(b)
        }

        // First: 例题, 分步讲解, 一题多解, 易错点, 概念, 总结
        addChip(title: "例题", selected: selectedStage == .example) { [weak self] in self?.selectStage(.example) }
        for (title, prompt) in templateItems.prefix(2) {
            addChip(title: title, selected: false) { [weak self] in self?.applyTemplatePrompt(prompt) }
        }
        for (title, stage) in stageItems.dropFirst() {
            addChip(title: title, selected: selectedStage == stage) { [weak self] in self?.selectStage(stage) }
        }
        for (title, prompt) in templateItems.dropFirst(2) {
            addChip(title: title, selected: false) { [weak self] in self?.applyTemplatePrompt(prompt) }
        }
    }

    private func selectStage(_ stage: SFTeachingStage) {
        selectedStage = stage
        rebuildQuickPrompts()
    }

    /// Protects IME marked text and user-typed drafts when inserting a prompt template (V9 §14.4).
    private func applyTemplatePrompt(_ prompt: String) {
        guard promptField.markedTextRange == nil else { return }
        let current = promptField.text ?? ""
        if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || current == lastAutoFilledPrompt {
            promptField.text = prompt
            lastAutoFilledPrompt = prompt
        } else if current.contains(prompt) {
            return
        } else {
            let range = promptField.selectedRange
            if let ns = promptField.text as NSString?, range.location <= ns.length {
                let inserted = (range.length == 0 && !current.hasSuffix(" ") && !current.hasSuffix("\n")) ? "\n" + prompt : prompt
                promptField.text = ns.replacingCharacters(in: range, with: inserted)
                promptField.selectedRange = NSRange(location: range.location + inserted.utf16.count, length: 0)
            }
        }
        textViewDidChange(promptField)
    }

    // MARK: - Model Menu & Attachment Logic

    private func refreshModelMenu() {
        let profiles = SFAIModelCatalogStore.loadProfiles()
        let current = SFAIModelCatalogStore.resolveCurrent()
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.image = UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        cfg.imagePadding = 4
        cfg.baseForegroundColor = current == nil ? .secondaryLabel : .label
        cfg.baseBackgroundColor = UIColor.label.withAlphaComponent(0.06)
        cfg.contentInsets = .init(top: 5, leading: 10, bottom: 5, trailing: 10)
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.title = current?.model.displayName ?? "配置服务"
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .medium)
            return out
        }
        modelBtn.configuration = cfg
        modelBtn.accessibilityLabel = "选择模型"
        modelBtn.accessibilityValue = current.map { "\($0.profile.alias) · \($0.model.displayName) · \($0.model.vision.displayName)" } ?? "未配置"

        var menuSections: [UIMenuElement] = []
        for profile in profiles where !profile.models.isEmpty {
            let actions = profile.models.map { entry in
                let isSelected = current?.profile.id == profile.id && current?.model.id == entry.id
                return UIAction(
                    title: "\(entry.displayName) · \(entry.vision.displayName)",
                    state: isSelected ? .on : .off
                ) { [weak self] _ in
                    guard let self, !self.isStreaming else {
                        self?.showTransientBanner("生成中不可切换模型，请先停止", isError: true)
                        return
                    }
                    SFAIModelCatalogStore.saveSelection(SFAISelection(profileID: profile.id, modelEntryID: entry.id))
                    self.refreshModelMenu()
                    self.refreshAttachmentCapsule()
                    self.updateSendStopButton()
                }
            }
            menuSections.append(UIMenu(title: profile.alias, options: .displayInline, children: actions))
        }
        menuSections.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "服务设置…", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                self?.presentServiceSettings()
            }
        ]))
        modelBtn.menu = UIMenu(title: "切换模型", children: menuSections)
    }

    private func refreshAttachmentCapsule() {
        let current = SFAIModelCatalogStore.resolveCurrent()
        let vision = current?.model.vision ?? .unknown
        let hasImage = attachedSnapshot != nil
        let label = attachedSourceLabel ?? "画布"

        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.image = UIImage(systemName: "camera", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        cfg.imagePadding = 4
        cfg.contentInsets = .init(top: 5, leading: 10, bottom: 5, trailing: 10)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .medium)
            return out
        }

        if vision == .supported && hasImage && userWantsAttachment {
            cfg.title = "附带\(label)"
            cfg.baseForegroundColor = SFDesignTokens.brandText
            cfg.baseBackgroundColor = SFDesignTokens.selectionFill
            attachBtn.accessibilityValue = "已开启，来源：\(label)"
        } else if vision == .supported && hasImage && !userWantsAttachment {
            cfg.title = "不附图"
            cfg.baseForegroundColor = .secondaryLabel
            cfg.baseBackgroundColor = UIColor.label.withAlphaComponent(0.06)
            attachBtn.accessibilityValue = "已关闭"
        } else if vision == .textOnly {
            cfg.title = "纯文本"
            cfg.baseForegroundColor = .tertiaryLabel
            cfg.baseBackgroundColor = UIColor.label.withAlphaComponent(0.04)
            attachBtn.accessibilityValue = "当前模型不支持识图"
        } else if vision == .unknown {
            cfg.title = "未确认识图"
            cfg.baseForegroundColor = .tertiaryLabel
            cfg.baseBackgroundColor = UIColor.label.withAlphaComponent(0.04)
            attachBtn.accessibilityValue = "请先在服务设置中确认模型识图能力"
        } else {
            cfg.title = "无截图"
            cfg.baseForegroundColor = .tertiaryLabel
            cfg.baseBackgroundColor = UIColor.label.withAlphaComponent(0.04)
            attachBtn.accessibilityValue = "当前无可用截图"
        }
        attachBtn.configuration = cfg
        attachBtn.accessibilityLabel = "附带画布截图"
    }

    private func handleAttachButtonTapped() {
        guard !isStreaming else {
            showTransientBanner("生成中不可变更附件，请先停止", isError: true)
            return
        }
        let vision = SFAIModelCatalogStore.resolveCurrent()?.model.vision ?? .unknown
        if vision == .textOnly {
            showTransientBanner("当前模型不支持识图，可在服务设置切换支持识图的模型")
            return
        }
        if vision == .unknown {
            showTransientBanner("请先在服务设置中确认模型识图能力")
            return
        }
        if attachedSnapshot == nil {
            showTransientBanner("当前无可用截图，请从画布、选区或草稿打开")
            return
        }
        userWantsAttachment.toggle()
        refreshAttachmentCapsule()
    }

    // MARK: - Send / Stop & Streaming

    private func updateSendStopButton() {
        let hasText = !(promptField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasService = SFAIModelCatalogStore.resolveCurrent()?.profile.hasValidEndpoint == true
        if isStreaming {
            sendStopBtn.backgroundColor = SFDesignTokens.brandAccent
            sendStopBtn.setImage(UIImage(systemName: "stop.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)), for: .normal)
            sendStopBtn.tintColor = .white
            sendStopBtn.accessibilityLabel = "停止生成"
            sendStopBtn.alpha = 1.0
        } else {
            sendStopBtn.backgroundColor = SFDesignTokens.brandAccent
            sendStopBtn.setImage(UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold)), for: .normal)
            sendStopBtn.tintColor = .white
            sendStopBtn.accessibilityLabel = "发送提问"
            sendStopBtn.alpha = (hasText && hasService) ? 1.0 : 0.42
        }
    }

    private func handleSendOrStop() {
        if isStreaming {
            cancelPendingRequest()
            showTransientBanner(answerText.isEmpty ? "已停止生成" : "已停止生成，可复制或插入已输出内容")
            return
        }
        sendPrompt()
    }

    private func sendPrompt() {
        let userText = (promptField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !userText.isEmpty else {
            showTransientBanner("请输入问题后再发送")
            return
        }
        guard let current = SFAIModelCatalogStore.resolveCurrent(), current.profile.hasValidEndpoint,
              let url = URL(string: current.profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            showTransientBanner("请先配置有效的 HTTPS AI 服务", isError: true)
            presentServiceSettings()
            return
        }

        let vision = current.model.vision
        let wantsImage = userWantsAttachment && vision == .supported && attachedSnapshot != nil
        var jpegB64: String?
        if wantsImage, let img = attachedSnapshot {
            guard let jpeg = img.jpegData(compressionQuality: 0.8) else {
                showTransientBanner("无法处理截图，请关闭附图或重试", isError: true)
                return
            }
            jpegB64 = jpeg.base64EncodedString()
        }

        let providerKey = "\(workspaceID)|\(current.profile.endpoint)|\(current.model.modelID)"
        let history = AssistantConversation.shared.historyPayload(for: providerKey, maxTurns: 3)
        let systemPrompt = SFAIPromptSettingsStore.effectiveSystemPrompt(for: selectedStage)
        guard let body = try? SFAIModelCatalogStore.buildChatRequestBody(
            modelID: current.model.modelID,
            systemPrompt: systemPrompt,
            history: history,
            userText: userText,
            attachImage: wantsImage,
            vision: vision,
            jpegBase64: jpegB64
        ) else {
            showTransientBanner("无法构建请求", isError: true)
            return
        }

        let apiKey = SFAIModelCatalogStore.apiKey(for: current.profile.endpoint)
        let id = UUID()
        requestID = id
        lastSubmittedPrompt = userText
        lastProviderKey = providerKey
        answerText = ""
        responseView.text = ""
        userScrolledUp = false
        responseModeSeg.selectedSegmentIndex = 0
        applyResponseDisplayMode()
        isStreaming = true
        lastStreamRenderTime = 0
        updateSendStopButton()
        updateAnswerActions()
        refreshModelMenu()
        showTransientBanner("正在思考…", autoHide: false)

        streamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.sseClient.streamPrompt(endpoint: url, apiKey: apiKey, bodyJSON: body) { [weak self] chunk in
                    DispatchQueue.main.async {
                        guard let self, self.requestID == id else { return }
                        if let data = chunk.data(using: .utf8),
                           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let choices = json["choices"] as? [[String: Any]],
                           let delta = choices.first?["delta"] as? [String: Any],
                           let content = delta["content"] as? String {
                            self.answerText.append(content)
                            let now = CACurrentMediaTime()
                            if now - self.lastStreamRenderTime >= 0.06 {
                                self.lastStreamRenderTime = now
                                self.renderStreamingText()
                            }
                            self.updateAnswerActions()
                        }
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.requestID == id else { return }
                    self.isStreaming = false
                    self.renderStreamingText()
                    let hasText = !self.answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if hasText {
                        AssistantConversation.shared.latestAnswer = self.answerText
                        AssistantConversation.shared.messages.append(SFAIChatMessage(isUser: true, text: self.lastSubmittedPrompt, provider: self.lastProviderKey, complete: true))
                        AssistantConversation.shared.messages.append(SFAIChatMessage(isUser: false, text: self.answerText, provider: self.lastProviderKey, complete: true))
                        if AssistantConversation.shared.messages.count > 60 {
                            AssistantConversation.shared.messages = Array(AssistantConversation.shared.messages.suffix(60))
                        }
                        AssistantConversation.shared.onUpdated?()
                        self.hideBanner()
                        if self.responseModeSeg.selectedSegmentIndex == 0 {
                            self.responseModeSeg.selectedSegmentIndex = self.katexAvailable ? 2 : 1
                            self.applyResponseDisplayMode()
                        }
                    } else {
                        self.showTransientBanner("未收到有效回答，请检查服务配置", isError: true)
                    }
                    self.updateSendStopButton()
                    self.updateAnswerActions()
                    self.refreshModelMenu()
                }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.requestID == id else { return }
                    self.isStreaming = false
                    self.renderStreamingText()
                    self.showTransientBanner("请求未完成：\(message)", isError: true)
                    self.updateSendStopButton()
                    self.updateAnswerActions()
                    self.refreshModelMenu()
                }
            }
        }
    }

    private func renderStreamingText() {
        responseView.text = answerText
        emptyStateLabel.isHidden = !answerText.isEmpty
        if !userScrolledUp {
            let len = responseView.text.utf16.count
            if len > 0 {
                responseView.scrollRangeToVisible(NSRange(location: len - 1, length: 1))
            }
        }
    }

    // MARK: - Actions & Dialogs

    private func copyAnswer() {
        let txt = answerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !txt.isEmpty else { return }
        UIPasteboard.general.string = txt
        showTransientBanner("已复制完整回答")
    }

    private func insertAnswerCard() {
        let txt = answerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !txt.isEmpty, let handler = onInsertAnswerCard else { return }
        let bg = SFAIPromptSettingsStore.noteBackgroundARGB()
        handler(SFTextCard(worldRect: CGRect(x: 120, y: 260, width: 420, height: 180), text: txt, bgColorARGB: bg))
        showTransientBanner("已插入回答卡片到画布")
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func confirmNewConversation() {
        let hasDraft = !(promptField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAnswer = !answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasDraft || hasAnswer || isStreaming else {
            clearConversationState()
            return
        }
        let alert = SFGlassDialog(title: "开启新对话？", message: "将清空当前回答、草稿和进行中的生成，保留服务设置与模板。", preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "新对话", style: .destructive) { [weak self] _ in
            self?.clearConversationState()
        })
        present(alert, animated: true)
    }

    private func clearConversationState() {
        cancelPendingRequest()
        AssistantConversation.shared.clear()
        answerText = ""
        responseView.text = ""
        promptField.text = ""
        lastAutoFilledPrompt = nil
        promptPlaceholder.isHidden = false
        attachedSnapshot = nil
        attachedSourceLabel = nil
        responseModeSeg.selectedSegmentIndex = 0
        applyResponseDisplayMode()
        refreshAttachmentCapsule()
        updateAnswerActions()
        updateSendStopButton()
        updatePromptInputHeight()
    }

    private func presentPromptSettings() {
        let vc = AIPromptSettingsViewController()
        vc.onChanged = { [weak self] in self?.rebuildQuickPrompts() }
        present(SFGlassPanelController(root: vc), animated: true)
    }

    private func presentServiceSettings() {
        let vc = AIServiceSettingsViewController()
        vc.onChanged = { [weak self] in
            self?.refreshModelMenu()
            self?.refreshAttachmentCapsule()
            self?.updateSendStopButton()
        }
        present(SFGlassPanelController(root: vc), animated: true)
    }

    private func restoreLatestConversation() {
        if !AssistantConversation.shared.latestAnswer.isEmpty {
            answerText = AssistantConversation.shared.latestAnswer
            responseView.text = answerText
        }
    }

    private func applyResponseDisplayMode() {
        let idx = responseModeSeg.selectedSegmentIndex
        responseView.isHidden = idx != 0
        markdownView.isHidden = idx != 1
        katexPreviewView.isHidden = idx != 2
        emptyStateLabel.isHidden = !answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if idx == 1 {
            markdownView.render(markdown: answerText)
        } else if idx == 2 {
            if katexAvailable {
                katexPreviewView.render(markdown: answerText)
            } else {
                responseModeSeg.selectedSegmentIndex = 1
                responseView.isHidden = true
                markdownView.isHidden = false
                katexPreviewView.isHidden = true
                markdownView.render(markdown: answerText)
            }
        }
        refreshResponseModeMenu()
    }

    private func updateAnswerActions() {
        let hasAnswer = !answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        emptyStateLabel.isHidden = hasAnswer
        copyBtn.isEnabled = hasAnswer
        insertBtn.isEnabled = hasAnswer && onInsertAnswerCard != nil
    }

    private func showTransientBanner(_ text: String, isError: Bool = false, autoHide: Bool = true) {
        hideBannerWorkItem?.cancel()
        cardBannerLabel.text = text
        cardBannerLabel.textColor = isError ? .systemRed : .secondaryLabel
        cardBanner.isHidden = false
        if autoHide {
            let work = DispatchWorkItem { [weak self] in self?.hideBanner() }
            hideBannerWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
        }
    }

    private func hideBanner() {
        hideBannerWorkItem?.cancel()
        cardBanner.isHidden = true
    }

    private func updatePromptInputHeight() {
        let width = max(120, promptField.bounds.width)
        let fitting = promptField.sizeThatFits(CGSize(width: width, height: 200)).height
        let clamped = max(46, min(96, ceil(fitting)))
        if inputHeightConstraint.constant != clamped {
            inputHeightConstraint.constant = clamped
        }
    }

    @objc private func dismissKeyboard() {
        view.endEditing(true)
    }

    // MARK: - UITextViewDelegate

    public func textViewDidChange(_ textView: UITextView) {
        guard textView === promptField else { return }
        promptPlaceholder.isHidden = !(textView.text ?? "").isEmpty
        updatePromptInputHeight()
        updateSendStopButton()
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === responseView else { return }
        let distFromBottom = scrollView.contentSize.height - (scrollView.contentOffset.y + scrollView.bounds.height)
        userScrolledUp = distFromBottom > 24
    }
}
