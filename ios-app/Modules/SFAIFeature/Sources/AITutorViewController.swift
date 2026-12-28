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

/// Pure-UIKit empty-state backdrop featuring micro-grid, radial brand glow,
/// subtle math watermarks, centered badge/title, and 2×2 quick scene cards.
final class AIEmptyStateView: UIView {
    struct Scene {
        let title: String
        let subtitle: String
        let symbol: String
        let prompt: String
    }

    static let scenes: [Scene] = [
        Scene(title: "分步讲解画布", subtitle: "拆解思路与关键变形", symbol: "square.and.pencil", prompt: "请分步讲解这道题的思路、关键变形与易错点。"),
        Scene(title: "一题多解对比", subtitle: "提供多种解法与场景", symbol: "arrow.up.arrow.down", prompt: "请提供至少两种不同思路解法，并对比各自适用场景。"),
        Scene(title: "提炼易错点", subtitle: "标出隐含条件与陷阱", symbol: "exclamationmark.triangle", prompt: "分析这道题最容易出错的 3 个步骤并给出防错检查。"),
        Scene(title: "生成变式题", subtitle: "按同考点出 2 道巩固题", symbol: "rectangle.stack", prompt: "基于此题考点出 2 道难度递进的同类巩固题，答案另列。")
    ]

    var onSelectScene: ((Scene) -> Void)?
    var onSummarizePage: (() -> Void)?
    var onCanvasCommand: (() -> Void)?

    private let gridLayer = CAShapeLayer()
    private let glowLayer = CAGradientLayer()
    private let axisWatermarkLayer = CAShapeLayer()
    private let wmTopLeft = UILabel()
    private let wmBottomRight = UILabel()
    private let badgeView = UIView()
    private let badgeIcon = UIImageView()
    private var sceneCards: [UIControl] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = .clear

        // Micro-grid layer
        gridLayer.fillColor = UIColor.clear.cgColor
        gridLayer.lineWidth = 0.5
        layer.addSublayer(gridLayer)

        // Subtle top-center radial glow
        glowLayer.type = .radial
        glowLayer.startPoint = CGPoint(x: 0.5, y: 0.16)
        glowLayer.endPoint = CGPoint(x: 1.0, y: 0.72)
        layer.addSublayer(glowLayer)

        // Subtle coordinate corner watermark
        axisWatermarkLayer.fillColor = UIColor.clear.cgColor
        axisWatermarkLayer.lineWidth = 1.0
        layer.addSublayer(axisWatermarkLayer)

        for (lbl, txt) in [(wmTopLeft, "∫ f(x)"), (wmBottomRight, "∑")] {
            lbl.text = txt
            lbl.font = .systemFont(ofSize: 30, weight: .light)
            lbl.isUserInteractionEnabled = false
            lbl.translatesAutoresizingMaskIntoConstraints = false
            addSubview(lbl)
        }

        // Foreground centered guidance
        badgeView.layer.cornerRadius = 15
        badgeView.layer.cornerCurve = .continuous
        badgeView.layer.shadowOpacity = 0.16
        badgeView.layer.shadowRadius = 10
        badgeView.layer.shadowOffset = CGSize(width: 0, height: 3)
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.widthAnchor.constraint(equalToConstant: 52).isActive = true
        badgeView.heightAnchor.constraint(equalToConstant: 52).isActive = true

        badgeIcon.image = UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold))
        badgeIcon.tintColor = SFDesignTokens.brandAccent
        badgeIcon.contentMode = .scaleAspectFit
        badgeIcon.translatesAutoresizingMaskIntoConstraints = false
        badgeView.addSubview(badgeIcon)

        let titleLbl = UILabel()
        titleLbl.text = "有什么数学题需要一起梳理？"
        titleLbl.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLbl.textColor = .label
        titleLbl.textAlignment = .center
        titleLbl.numberOfLines = 0

        let subLbl = UILabel()
        subLbl.text = "可直接读取当前画布手写题，或点选下方快捷场景"
        subLbl.font = .systemFont(ofSize: 12.5, weight: .regular)
        subLbl.textColor = .secondaryLabel
        subLbl.textAlignment = .center
        subLbl.numberOfLines = 0

        // 2×2 scene cards
        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = 8
        for rowIdx in 0..<2 {
            let h = UIStackView()
            h.axis = .horizontal
            h.distribution = .fillEqually
            h.spacing = 8
            for colIdx in 0..<2 {
                let scene = Self.scenes[rowIdx * 2 + colIdx]
                let card = makeSceneCard(scene)
                sceneCards.append(card)
                h.addArrangedSubview(card)
            }
            grid.addArrangedSubview(h)
        }

        var summaryConfig = UIButton.Configuration.tinted()
        summaryConfig.title = "本页总结"
        let summaryButton = SFDesignTokens.button(configuration: summaryConfig)
        summaryButton.addAction(UIAction { [weak self] _ in self?.onSummarizePage?() }, for: .touchUpInside)

        var commandConfig = UIButton.Configuration.tinted()
        commandConfig.title = "快捷指令"
        let commandButton = SFDesignTokens.button(configuration: commandConfig)
        commandButton.addAction(UIAction { [weak self] _ in self?.onCanvasCommand?() }, for: .touchUpInside)

        let actionRow = UIStackView(arrangedSubviews: [summaryButton, commandButton])
        actionRow.axis = .horizontal
        actionRow.spacing = 8
        actionRow.distribution = .fillEqually

        let contentStack = UIStackView(arrangedSubviews: [badgeView, titleLbl, subLbl, grid, actionRow])
        contentStack.axis = .vertical
        contentStack.alignment = .center
        contentStack.spacing = 8
        contentStack.setCustomSpacing(16, after: subLbl)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        scroll.addSubview(contentStack)
        let content = scroll.contentLayoutGuide
        let fit = content.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
        fit.priority = .defaultLow

        NSLayoutConstraint.activate([
            wmTopLeft.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            wmTopLeft.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            wmBottomRight.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            wmBottomRight.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),

            badgeIcon.centerXAnchor.constraint(equalTo: badgeView.centerXAnchor),
            badgeIcon.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor),

            grid.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo: scroll.frameLayoutGuide.heightAnchor),
            fit,
            contentStack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            contentStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            contentStack.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 12),
            contentStack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -12)
        ])

        updateThemeColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func makeSceneCard(_ scene: Scene) -> UIControl {
        let card = UIControl()
        card.layer.cornerRadius = 12
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.5
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.04
        card.layer.shadowRadius = 4
        card.layer.shadowOffset = CGSize(width: 0, height: 1)
        card.accessibilityLabel = "\(scene.title)，\(scene.subtitle)"

        let iconWrap = UIView()
        iconWrap.layer.cornerRadius = 11
        iconWrap.isUserInteractionEnabled = false
        iconWrap.translatesAutoresizingMaskIntoConstraints = false
        let iv = UIImageView(image: UIImage(systemName: scene.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        iv.tintColor = SFDesignTokens.brandAccent
        iv.contentMode = .scaleAspectFit
        iv.translatesAutoresizingMaskIntoConstraints = false
        iconWrap.addSubview(iv)
        iconWrap.tag = 701

        let tLbl = UILabel()
        tLbl.text = scene.title
        tLbl.font = .systemFont(ofSize: 12.5, weight: .semibold)
        tLbl.textColor = .label
        tLbl.numberOfLines = 1
        tLbl.adjustsFontSizeToFitWidth = true
        tLbl.minimumScaleFactor = 0.85
        tLbl.isUserInteractionEnabled = false

        let topRow = UIStackView(arrangedSubviews: [iconWrap, tLbl])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 6
        topRow.isUserInteractionEnabled = false

        let dLbl = UILabel()
        dLbl.text = scene.subtitle
        dLbl.font = .systemFont(ofSize: 11, weight: .regular)
        dLbl.textColor = .secondaryLabel
        dLbl.numberOfLines = 1
        dLbl.adjustsFontSizeToFitWidth = true
        dLbl.minimumScaleFactor = 0.85
        dLbl.isUserInteractionEnabled = false

        let v = UIStackView(arrangedSubviews: [topRow, dLbl])
        v.axis = .vertical
        v.spacing = 4
        v.isUserInteractionEnabled = false
        v.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(v)

        NSLayoutConstraint.activate([
            iconWrap.widthAnchor.constraint(equalToConstant: 22),
            iconWrap.heightAnchor.constraint(equalToConstant: 22),
            iv.centerXAnchor.constraint(equalTo: iconWrap.centerXAnchor),
            iv.centerYAnchor.constraint(equalTo: iconWrap.centerYAnchor),

            v.topAnchor.constraint(equalTo: card.topAnchor, constant: 9),
            v.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -9),
            v.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            v.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10)
        ])

        card.addAction(UIAction { [weak self] _ in self?.onSelectScene?(scene) }, for: .touchUpInside)
        return card
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateThemeColors()
    }

    private func updateThemeColors() {
        badgeView.layer.shadowColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).cgColor
        let isDark = traitCollection.userInterfaceStyle == .dark
        let accent = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection)

        gridLayer.strokeColor = (isDark ? UIColor.white : UIColor.label)
            .resolvedColor(with: traitCollection)
            .withAlphaComponent(isDark ? 0.07 : 0.05)
            .cgColor

        glowLayer.colors = [
            accent.withAlphaComponent(isDark ? 0.12 : 0.08).cgColor,
            UIColor.clear.cgColor
        ]

        let wmColor = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(isDark ? 0.055 : 0.048)
        wmTopLeft.textColor = wmColor
        wmBottomRight.textColor = wmColor
        axisWatermarkLayer.strokeColor = wmColor.cgColor

        let softBlue = isDark
            ? accent.withAlphaComponent(0.22)
            : UIColor(red: 0xE8 / 255.0, green: 0xEF / 255.0, blue: 0xFA / 255.0, alpha: 1.0)
        badgeView.backgroundColor = softBlue

        let cardBorder = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        let cardBG = isDark ? SFDesignTokens.surfaceElevated.resolvedColor(with: traitCollection) : UIColor.white
        for card in sceneCards {
            card.backgroundColor = cardBG
            card.layer.borderColor = cardBorder
            card.viewWithTag(701)?.backgroundColor = softBlue
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glowLayer.frame = bounds
        gridLayer.frame = bounds
        axisWatermarkLayer.frame = bounds

        let gridPath = UIBezierPath()
        let step: CGFloat = 12
        var x: CGFloat = step
        while x < bounds.width {
            gridPath.move(to: CGPoint(x: x, y: 0))
            gridPath.addLine(to: CGPoint(x: x, y: bounds.height))
            x += step
        }
        var y: CGFloat = step
        while y < bounds.height {
            gridPath.move(to: CGPoint(x: 0, y: y))
            gridPath.addLine(to: CGPoint(x: bounds.width, y: y))
            y += step
        }
        gridLayer.path = gridPath.cgPath

        // Small coordinate axes watermark at bottom-left
        let ax = UIBezierPath()
        let ox: CGFloat = 18
        let oy = max(40, bounds.height - 18)
        ax.move(to: CGPoint(x: ox, y: oy - 34))
        ax.addLine(to: CGPoint(x: ox, y: oy))
        ax.addLine(to: CGPoint(x: ox + 38, y: oy))
        ax.move(to: CGPoint(x: ox + 4, y: oy - 8))
        ax.addQuadCurve(to: CGPoint(x: ox + 32, y: oy - 28), controlPoint: CGPoint(x: ox + 16, y: oy - 2))
        axisWatermarkLayer.path = ax.cgPath
        updateThemeColors()
    }
}

/// Answer-first AI Math Tutor floating window (Module 11 refactor, 100% pure UIKit).
/// Slim 4-button header, integrated answer toolbar (公式排版 | 原文), pure-UIKit empty state
/// with 2×2 scene cards, follow-up strip, left-aligned attachment chip, custom stage dropdown,
/// and keyboard-aware bottom input card.
public final class AITutorViewController: UIViewController, UITextViewDelegate {
    private let sseClient = AITutorSSEClient()

    // Single-row custom header mounted into SFFloatingToolWindow.titleBar
    private let customHeaderView = AIHeaderLayoutView()
    public var headerView: UIView { customHeaderView }
    private let headerIcon = UIImageView()
    private let headerTitle = UILabel()
    private let newChatBtn = SFDesignTokens.compactButton()
    private let headerOverflowBtn = SFDesignTokens.compactButton()
    private let headerDivider = UIView()

    // Answer card with embedded header toolbar (auto-hidden in empty state)
    private let answerCard = UIView()
    private let answerToolbar = UIView()
    private let answerToolbarSep = UIView()
    private let responseModeSeg = UISegmentedControl(items: ["公式排版", "原文"])
    private let copyBtn = SFDesignTokens.compactButton()
    private let insertBtn = SFDesignTokens.button()
    private let answerBodyContainer = UIView()
    private let responseView = UITextView()
    private let markdownView = MarkdownBlockStackView()
    private let katexPreviewView = MarkdownKaTeXPreviewView()
    private let emptyStateView = AIEmptyStateView()
    private let cardBanner = UIView()
    private let cardBannerLabel = UILabel()
    private var answerToolbarHeightConstraint: NSLayoutConstraint!

    // Follow-up strip (visible ONLY when an answer exists)
    private let quickPromptScroll = UIScrollView()
    private let quickPromptStack = UIStackView()
    private var promptRowHeightConstraint: NSLayoutConstraint!

    // Bottom-docked Input Card
    public var guideTargets: [UIView] { [inputCard, answerBodyContainer] }
    public var onFirstResponse: ((UIView) -> Void)?
    private let inputCard = UIView()
    private let attachChip = UIView()
    private let attachThumb = UIImageView()
    private let attachChipLabel = UILabel()
    private let attachRemoveBtn = SFDesignTokens.compactButton()
    private var attachChipHeightConstraint: NSLayoutConstraint!

    private let promptField = UITextView()
    private let promptPlaceholder = UILabel()
    private var inputHeightConstraint: NSLayoutConstraint!

    private let stageBtn = SFDesignTokens.button()
    private let modelBtn = SFDesignTokens.button()
    private let cameraBtn = SFDesignTokens.compactButton()
    private let sendStopBtn = SFDesignTokens.compactButton()

    // State
    public var workspaceID: String = "default" {
        didSet {
            guard AssistantConversation.normalizedWorkspaceKey(oldValue) !=
                    AssistantConversation.normalizedWorkspaceKey(workspaceID) else { return }
            cancelPendingRequest()
            userWantsAttachment = true
            guard isViewLoaded else {
                attachedSnapshot = nil
                return
            }
            resetPanel()
            restoreLatestConversation()
            applyResponseDisplayMode()
            updateAnswerActions()
        }
    }
    private var conversation: AssistantConversation {
        AssistantConversation.session(for: workspaceID)
    }
    public var isEmbedded: Bool = false
    public var attachedSnapshot: UIImage? {
        didSet {
            attachedSourceLabel = attachedSnapshot == nil ? nil : "当前画布"
            refreshAttachmentUI()
        }
    }
    private var attachedSourceLabel: String?
    private var userWantsAttachment = true
    private var katexAvailable = true
    private var selectedStage: SFTeachingStage = .free
    private var lastAutoFilledPrompt: String?
    private var streamTask: Task<Void, Never>?
    private var requestID = UUID()
    private var answerText = ""
    private var isStreaming = false
    private var lastStreamRenderTime: CFTimeInterval = 0
    private var lastSubmittedPrompt = ""
    private var displayedService: (profile: SFAIServiceProfile, model: SFAIModelEntry)?
    private var hasService: Bool { displayedService?.profile.hasValidEndpoint == true }
    private var hideBannerWorkItem: DispatchWorkItem?
    private var shellWidthProvider: (() -> CGFloat)?
    private var userScrolledUp = false

    public var onInsertAnswerCard: ((SFTextCard) -> Void)?
    public var onInsertFormula: ((String) -> Void)?
    public var onSummarizePage: (() -> Void)?
    public var onCanvasCommand: (() -> Void)?

    public var emptyStateViewForTesting: UIView { emptyStateView }
    public var responseModeControlForTesting: UISegmentedControl { responseModeSeg }
    public var stageButtonForTesting: UIButton { stageBtn }
    public var headerButtonCountForTesting: Int {
        [newChatBtn, headerOverflowBtn].filter { !$0.isHidden }.count
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "AI"
        view.backgroundColor = .clear

        buildHeader()
        buildBody()
        NotificationCenter.default.addObserver(self, selector: #selector(syncModelSettings), name: .sfAIModelsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(syncPromptSettings), name: .sfAIPromptsChanged, object: nil)
        restoreLatestConversation()
        rebuildQuickPrompts()
        refreshStageMenu()
        refreshModelMenu()
        refreshAttachmentUI()
        updateAnswerActions()
        updateSendStopButton()
        applyResponseDisplayMode()
    }

    deinit {
        hideBannerWorkItem?.cancel()
        streamTask?.cancel()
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
        attachedSourceLabel = (image != nil) ? (label ?? "当前画布") : nil
        refreshAttachmentUI()
    }

    /// Cancels any active streaming request cleanly on window close.
    public func cancelPendingRequest() {
        requestID = UUID()
        streamTask?.cancel()
        streamTask = nil
        guard isStreaming else { return }
        isStreaming = false
        guard isViewLoaded else { return }
        hideBanner()
        renderStreamingText()
        restoreUnansweredPrompt()
        updateSendStopButton()
        updateAnswerActions()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width > 0 ? view.bounds.width : 460
        layoutHeader(shellWidth: shellWidthProvider?() ?? w)
        updatePromptInputHeight()
    }

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        katexPreviewView.releaseWebContent()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateCardBordersAndColors()
        refreshStageMenu()
        refreshAttachmentUI()
        updateSendStopButton()
    }

    private func updateCardBordersAndColors() {
        [newChatBtn, headerOverflowBtn].forEach { $0.backgroundColor = SFDesignTokens.headerButtonFill }
        headerDivider.backgroundColor = UIColor.separator.withAlphaComponent(0.55)
        answerCard.backgroundColor = SFDesignTokens.warmCard
        inputCard.backgroundColor = SFDesignTokens.surfaceElevated
        let border = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        answerCard.layer.borderColor = border
        inputCard.layer.borderColor = border
        attachChip.layer.borderColor = border
    }

    // MARK: - Slim 4-Control Header

    private func buildHeader() {
        headerView.backgroundColor = .clear

        headerIcon.image = UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        headerIcon.tintColor = SFDesignTokens.brandAccent
        headerIcon.contentMode = .scaleAspectFit
        headerIcon.isUserInteractionEnabled = false

        headerTitle.text = "AI"
        SFDesignTokens.styleToolTitle(headerTitle)
        headerTitle.textColor = .label
        headerTitle.lineBreakMode = .byTruncatingTail
        headerTitle.isUserInteractionEnabled = false
        headerTitle.accessibilityTraits = .header

        styleCircleHeaderBtn(newChatBtn, symbol: "arrow.counterclockwise", label: "新对话") { [weak self] in
            self?.confirmNewConversation()
        }
        styleCircleHeaderBtn(headerOverflowBtn, symbol: "ellipsis", label: "更多助教设置") {}
        headerOverflowBtn.showsMenuAsPrimaryAction = true
        headerOverflowBtn.menu = UIMenu(children: [
            UIAction(title: "提示词与阶段设置", image: UIImage(systemName: "square.and.pencil")) { [weak self] _ in
                self?.presentPromptSettings()
            },
            UIAction(title: "AI 服务与模型设置", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                self?.presentServiceSettings()
            }
        ])

        headerDivider.backgroundColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.55)
        headerDivider.isUserInteractionEnabled = false

        [headerIcon, headerTitle, newChatBtn, headerOverflowBtn, headerDivider].forEach {
            headerView.addSubview($0)
        }
    }

    private func styleCircleHeaderBtn(_ b: UIButton, symbol: String, label: String, action: @escaping () -> Void) {
        SFDesignTokens.styleHeaderAction(b, symbol: symbol, label: label)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private func layoutHeader(shellWidth w: CGFloat) {
        let hw = headerView.bounds.width
        guard hw > 10 else { return }
        let rowY: CGFloat = 30
        headerTitle.text = "AI"

        var rx = hw - 6
        headerDivider.frame = CGRect(x: rx - 1, y: rowY - 8, width: 1, height: 16)
        rx -= 8
        for b in [headerOverflowBtn, newChatBtn] {
            rx -= 32
            b.frame = CGRect(x: rx, y: rowY - 16, width: 32, height: 32)
            rx -= 6
        }

        let lx: CGFloat = 12
        headerIcon.frame = CGRect(x: lx, y: rowY - 10, width: 20, height: 20)
        headerIcon.isHidden = rx - lx < 94
        let titleX = lx + (headerIcon.isHidden ? 0 : 26)
        let titleW = max(0, rx - titleX - 4)
        headerTitle.frame = CGRect(x: titleX, y: rowY - 12, width: titleW, height: 24)
    }

    // MARK: - Body Construction

    private func buildBody() {
        // Shared Answer Card (integrated toolbar + content + pure-UIKit empty state)
        answerCard.translatesAutoresizingMaskIntoConstraints = false
        answerCard.layer.cornerRadius = SFDesignTokens.cornerCard
        answerCard.layer.cornerCurve = .continuous
        answerCard.layer.borderWidth = 0.5
        answerCard.clipsToBounds = true

        answerToolbar.translatesAutoresizingMaskIntoConstraints = false
        answerToolbar.clipsToBounds = true
        answerToolbarHeightConstraint = answerToolbar.heightAnchor.constraint(equalToConstant: 0)
        answerToolbarHeightConstraint.isActive = true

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

        var copyCfg = UIButton.Configuration.plain()
        copyCfg.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .medium))
        copyCfg.baseForegroundColor = .secondaryLabel
        copyCfg.contentInsets = .init(top: 6, leading: 6, bottom: 6, trailing: 6)
        copyBtn.configuration = copyCfg
        copyBtn.accessibilityLabel = "复制回答"
        copyBtn.addAction(UIAction { [weak self] _ in self?.copyAnswer() }, for: .touchUpInside)
        copyBtn.translatesAutoresizingMaskIntoConstraints = false

        var insCfg = UIButton.Configuration.filled()
        insCfg.title = "插入画布"
        insCfg.image = UIImage(systemName: "plus.square.on.square", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        insCfg.imagePadding = 4
        insCfg.cornerStyle = .capsule
        insCfg.baseBackgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? SFDesignTokens.brandAccent.withAlphaComponent(0.22)
                : UIColor(red: 0xE8 / 255.0, green: 0xEF / 255.0, blue: 0xFA / 255.0, alpha: 1.0)
        }
        insCfg.baseForegroundColor = SFDesignTokens.brandAccent
        insCfg.contentInsets = .init(top: 5, leading: 10, bottom: 5, trailing: 10)
        insCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        insertBtn.configuration = insCfg
        insertBtn.accessibilityLabel = "插入画布"
        insertBtn.addAction(UIAction { [weak self] _ in self?.insertAnswerCard() }, for: .touchUpInside)
        insertBtn.translatesAutoresizingMaskIntoConstraints = false

        answerToolbarSep.backgroundColor = SFDesignTokens.hairlineBorder
        answerToolbarSep.translatesAutoresizingMaskIntoConstraints = false
        [responseModeSeg, copyBtn, insertBtn, answerToolbarSep].forEach { answerToolbar.addSubview($0) }

        answerBodyContainer.translatesAutoresizingMaskIntoConstraints = false

        responseView.translatesAutoresizingMaskIntoConstraints = false
        responseView.backgroundColor = .clear
        responseView.isEditable = false
        responseView.font = .preferredFont(forTextStyle: .body)
        responseView.adjustsFontForContentSizeCategory = true
        responseView.textColor = .label
        responseView.textContainerInset = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        responseView.delegate = self
        responseView.accessibilityLabel = "助教回答"

        markdownView.translatesAutoresizingMaskIntoConstraints = false
        markdownView.isHidden = true
        markdownView.onCopyLatex = { [weak self] _ in self?.showTransientBanner("已复制公式 LaTeX") }
        markdownView.onInsertFormula = { [weak self] latex in
            self?.handleSingleFormulaInsert(latex)
        }

        katexPreviewView.translatesAutoresizingMaskIntoConstraints = false
        katexPreviewView.onInsertFormula = { [weak self] latex in
            self?.handleSingleFormulaInsert(latex)
        }
        katexPreviewView.onFallbackNeeded = { [weak self] in
            guard let self else { return }
            self.katexAvailable = false
            if self.responseModeSeg.selectedSegmentIndex == 0 {
                self.applyResponseDisplayMode()
            }
        }

        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.onSelectScene = { [weak self] scene in
            guard let self, !self.isStreaming else { return }
            self.promptField.text = scene.prompt
            self.lastAutoFilledPrompt = scene.prompt
            self.textViewDidChange(self.promptField)
            if self.hasService {
                self.sendPrompt()
            }
        }
        emptyStateView.onSummarizePage = { [weak self] in
            self?.onSummarizePage?()
        }
        emptyStateView.onCanvasCommand = { [weak self] in
            self?.onCanvasCommand?()
        }

        cardBanner.translatesAutoresizingMaskIntoConstraints = false
        cardBanner.backgroundColor = SFDesignTokens.surfaceElevated
        cardBanner.layer.cornerRadius = 10
        cardBanner.layer.cornerCurve = .continuous
        cardBanner.isHidden = true
        cardBannerLabel.translatesAutoresizingMaskIntoConstraints = false
        cardBannerLabel.font = .systemFont(ofSize: 12, weight: .medium)
        cardBannerLabel.textColor = .secondaryLabel
        cardBannerLabel.numberOfLines = 2
        cardBanner.addSubview(cardBannerLabel)

        [responseView, markdownView, katexPreviewView, emptyStateView, cardBanner].forEach { answerBodyContainer.addSubview($0) }
        [answerToolbar, answerBodyContainer].forEach { answerCard.addSubview($0) }

        // Follow-up strip (ONLY shown when an answer exists)
        quickPromptScroll.translatesAutoresizingMaskIntoConstraints = false
        quickPromptScroll.showsHorizontalScrollIndicator = true
        quickPromptScroll.showsVerticalScrollIndicator = false
        quickPromptScroll.clipsToBounds = true
        quickPromptStack.axis = .horizontal
        quickPromptStack.alignment = .center
        quickPromptStack.spacing = 6
        quickPromptStack.translatesAutoresizingMaskIntoConstraints = false
        quickPromptScroll.addSubview(quickPromptStack)
        promptRowHeightConstraint = quickPromptScroll.heightAnchor.constraint(equalToConstant: 0)

        // Bottom-docked Input Card
        inputCard.translatesAutoresizingMaskIntoConstraints = false
        inputCard.layer.cornerRadius = SFDesignTokens.cornerCard
        inputCard.layer.cornerCurve = .continuous
        inputCard.layer.borderWidth = 0.5
        inputCard.clipsToBounds = true

        // Left-aligned compact canvas attachment chip (36 pt tall)
        attachChip.translatesAutoresizingMaskIntoConstraints = false
        attachChip.backgroundColor = SFDesignTokens.surfaceSecondary
        attachChip.layer.cornerRadius = 10
        attachChip.layer.cornerCurve = .continuous
        attachChip.layer.borderWidth = 0.5
        attachChip.clipsToBounds = true
        attachChipHeightConstraint = attachChip.heightAnchor.constraint(equalToConstant: 0)

        attachThumb.translatesAutoresizingMaskIntoConstraints = false
        attachThumb.contentMode = .scaleAspectFill
        attachThumb.layer.cornerRadius = 6
        attachThumb.clipsToBounds = true

        attachChipLabel.translatesAutoresizingMaskIntoConstraints = false
        attachChipLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        attachChipLabel.textColor = .label
        attachChipLabel.lineBreakMode = .byTruncatingTail

        attachRemoveBtn.translatesAutoresizingMaskIntoConstraints = false
        attachRemoveBtn.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)), for: .normal)
        attachRemoveBtn.tintColor = .secondaryLabel
        attachRemoveBtn.accessibilityLabel = "移除画布截图"
        attachRemoveBtn.addAction(UIAction { [weak self] _ in
            guard let self, !self.isStreaming else { return }
            self.userWantsAttachment = false
            self.refreshAttachmentUI()
        }, for: .touchUpInside)

        [attachThumb, attachChipLabel, attachRemoveBtn].forEach { attachChip.addSubview($0) }

        promptField.translatesAutoresizingMaskIntoConstraints = false
        promptField.backgroundColor = .clear
        promptField.font = .preferredFont(forTextStyle: .body)
        promptField.adjustsFontForContentSizeCategory = true
        promptField.textColor = .label
        promptField.textContainerInset = UIEdgeInsets(top: 8, left: 10, bottom: 4, right: 10)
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


        stageBtn.translatesAutoresizingMaskIntoConstraints = false
        stageBtn.showsMenuAsPrimaryAction = true

        modelBtn.translatesAutoresizingMaskIntoConstraints = false
        modelBtn.showsMenuAsPrimaryAction = true

        cameraBtn.translatesAutoresizingMaskIntoConstraints = false
        cameraBtn.setImage(UIImage(systemName: "camera", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)), for: .normal)
        cameraBtn.tintColor = .secondaryLabel
        cameraBtn.backgroundColor = SFDesignTokens.surfaceSecondary
        cameraBtn.layer.cornerRadius = 15
        cameraBtn.layer.cornerCurve = .continuous
        cameraBtn.accessibilityLabel = "附带画布截图"
        cameraBtn.addAction(UIAction { [weak self] _ in self?.handleCameraTapped() }, for: .touchUpInside)

        sendStopBtn.translatesAutoresizingMaskIntoConstraints = false
        sendStopBtn.layer.cornerRadius = 18
        sendStopBtn.layer.cornerCurve = .continuous
        sendStopBtn.accessibilityIdentifier = "ai.sendStop"
        sendStopBtn.addAction(UIAction { [weak self] _ in self?.handleSendOrStop() }, for: .touchUpInside)

        [attachChip, promptField, promptPlaceholder, stageBtn, modelBtn, cameraBtn, sendStopBtn].forEach { inputCard.addSubview($0) }
        // At minimum height the toolbar, prompt chips and editor exceed the viewport.
        let bodyScroll = UIScrollView()
        bodyScroll.accessibilityIdentifier = "ai.bodyScroll"
        bodyScroll.translatesAutoresizingMaskIntoConstraints = false
        bodyScroll.contentInsetAdjustmentBehavior = .never
        bodyScroll.keyboardDismissMode = .interactive
        view.addSubview(bodyScroll)
        [answerCard, quickPromptScroll, inputCard].forEach { bodyScroll.addSubview($0) }
        let body = bodyScroll.contentLayoutGuide
        let viewport = bodyScroll.frameLayoutGuide
        let fitHeight = body.heightAnchor.constraint(equalTo: viewport.heightAnchor)
        fitHeight.priority = UILayoutPriority(999)
        let keyboardLimit = bodyScroll.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor)
        keyboardLimit.priority = UILayoutPriority(999)
        let fillBottom = bodyScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        fillBottom.priority = UILayoutPriority(751)
        NSLayoutConstraint.activate([
            bodyScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bodyScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bodyScroll.topAnchor.constraint(equalTo: view.topAnchor),
            bodyScroll.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor),
            keyboardLimit,
            fillBottom,
            body.widthAnchor.constraint(equalTo: viewport.widthAnchor),
            body.heightAnchor.constraint(greaterThanOrEqualTo: viewport.heightAnchor),
            fitHeight,
            answerBodyContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 80),
            responseModeSeg.trailingAnchor.constraint(lessThanOrEqualTo: copyBtn.leadingAnchor, constant: -4)
        ])

        inputHeightConstraint = promptField.heightAnchor.constraint(equalToConstant: 42)

        NSLayoutConstraint.activate([
            answerCard.topAnchor.constraint(equalTo: body.topAnchor, constant: 4),
            answerCard.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 8),
            answerCard.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -8),
            answerCard.bottomAnchor.constraint(equalTo: quickPromptScroll.topAnchor, constant: -6),

            answerToolbar.topAnchor.constraint(equalTo: answerCard.topAnchor),
            answerToolbar.leadingAnchor.constraint(equalTo: answerCard.leadingAnchor),
            answerToolbar.trailingAnchor.constraint(equalTo: answerCard.trailingAnchor),
            answerToolbarHeightConstraint,

            responseModeSeg.leadingAnchor.constraint(equalTo: answerToolbar.leadingAnchor, constant: 10),
            responseModeSeg.centerYAnchor.constraint(equalTo: answerToolbar.centerYAnchor),
            responseModeSeg.heightAnchor.constraint(equalToConstant: 28),

            insertBtn.trailingAnchor.constraint(equalTo: answerToolbar.trailingAnchor, constant: -10),
            insertBtn.centerYAnchor.constraint(equalTo: answerToolbar.centerYAnchor),
            insertBtn.heightAnchor.constraint(equalToConstant: 28),

            copyBtn.trailingAnchor.constraint(equalTo: insertBtn.leadingAnchor, constant: -4),
            copyBtn.centerYAnchor.constraint(equalTo: answerToolbar.centerYAnchor),
            copyBtn.widthAnchor.constraint(equalToConstant: 32),
            copyBtn.heightAnchor.constraint(equalToConstant: 32),

            answerToolbarSep.leadingAnchor.constraint(equalTo: answerToolbar.leadingAnchor),
            answerToolbarSep.trailingAnchor.constraint(equalTo: answerToolbar.trailingAnchor),
            answerToolbarSep.bottomAnchor.constraint(equalTo: answerToolbar.bottomAnchor),
            answerToolbarSep.heightAnchor.constraint(equalToConstant: 0.5),

            answerBodyContainer.topAnchor.constraint(equalTo: answerToolbar.bottomAnchor),
            answerBodyContainer.leadingAnchor.constraint(equalTo: answerCard.leadingAnchor),
            answerBodyContainer.trailingAnchor.constraint(equalTo: answerCard.trailingAnchor),
            answerBodyContainer.bottomAnchor.constraint(equalTo: answerCard.bottomAnchor),

            responseView.topAnchor.constraint(equalTo: answerBodyContainer.topAnchor),
            responseView.bottomAnchor.constraint(equalTo: answerBodyContainer.bottomAnchor),
            responseView.leadingAnchor.constraint(equalTo: answerBodyContainer.leadingAnchor),
            responseView.trailingAnchor.constraint(equalTo: answerBodyContainer.trailingAnchor),

            markdownView.topAnchor.constraint(equalTo: answerBodyContainer.topAnchor),
            markdownView.bottomAnchor.constraint(equalTo: answerBodyContainer.bottomAnchor),
            markdownView.leadingAnchor.constraint(equalTo: answerBodyContainer.leadingAnchor),
            markdownView.trailingAnchor.constraint(equalTo: answerBodyContainer.trailingAnchor),

            katexPreviewView.topAnchor.constraint(equalTo: answerBodyContainer.topAnchor),
            katexPreviewView.bottomAnchor.constraint(equalTo: answerBodyContainer.bottomAnchor),
            katexPreviewView.leadingAnchor.constraint(equalTo: answerBodyContainer.leadingAnchor),
            katexPreviewView.trailingAnchor.constraint(equalTo: answerBodyContainer.trailingAnchor),

            emptyStateView.topAnchor.constraint(equalTo: answerBodyContainer.topAnchor),
            emptyStateView.bottomAnchor.constraint(equalTo: answerBodyContainer.bottomAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: answerBodyContainer.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: answerBodyContainer.trailingAnchor),

            cardBanner.topAnchor.constraint(equalTo: answerBodyContainer.topAnchor, constant: 8),
            cardBanner.centerXAnchor.constraint(equalTo: answerBodyContainer.centerXAnchor),
            cardBanner.leadingAnchor.constraint(greaterThanOrEqualTo: answerBodyContainer.leadingAnchor, constant: 12),
            cardBanner.trailingAnchor.constraint(lessThanOrEqualTo: answerBodyContainer.trailingAnchor, constant: -12),
            cardBannerLabel.topAnchor.constraint(equalTo: cardBanner.topAnchor, constant: 6),
            cardBannerLabel.bottomAnchor.constraint(equalTo: cardBanner.bottomAnchor, constant: -6),
            cardBannerLabel.leadingAnchor.constraint(equalTo: cardBanner.leadingAnchor, constant: 10),
            cardBannerLabel.trailingAnchor.constraint(equalTo: cardBanner.trailingAnchor, constant: -10),

            quickPromptScroll.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 8),
            quickPromptScroll.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -8),
            quickPromptScroll.bottomAnchor.constraint(equalTo: inputCard.topAnchor, constant: -4),
            promptRowHeightConstraint,

            quickPromptStack.topAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.topAnchor),
            quickPromptStack.bottomAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.bottomAnchor),
            quickPromptStack.leadingAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.leadingAnchor),
            quickPromptStack.trailingAnchor.constraint(equalTo: quickPromptScroll.contentLayoutGuide.trailingAnchor),
            quickPromptStack.heightAnchor.constraint(equalToConstant: 32),

            inputCard.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 8),
            inputCard.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -8),
            inputCard.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -8),

            attachChip.topAnchor.constraint(equalTo: inputCard.topAnchor, constant: 8),
            attachChip.leadingAnchor.constraint(equalTo: inputCard.leadingAnchor, constant: 10),
            attachChip.widthAnchor.constraint(lessThanOrEqualToConstant: 180),
            attachChipHeightConstraint,

            attachThumb.leadingAnchor.constraint(equalTo: attachChip.leadingAnchor, constant: 4),
            attachThumb.centerYAnchor.constraint(equalTo: attachChip.centerYAnchor),
            attachThumb.widthAnchor.constraint(equalToConstant: 28),
            attachThumb.heightAnchor.constraint(equalToConstant: 28),

            attachChipLabel.leadingAnchor.constraint(equalTo: attachThumb.trailingAnchor, constant: 6),
            attachChipLabel.centerYAnchor.constraint(equalTo: attachChip.centerYAnchor),

            attachRemoveBtn.leadingAnchor.constraint(equalTo: attachChipLabel.trailingAnchor, constant: 4),
            attachRemoveBtn.trailingAnchor.constraint(equalTo: attachChip.trailingAnchor, constant: -4),
            attachRemoveBtn.centerYAnchor.constraint(equalTo: attachChip.centerYAnchor),
            attachRemoveBtn.widthAnchor.constraint(equalToConstant: 24),
            attachRemoveBtn.heightAnchor.constraint(equalToConstant: 24),

            promptField.topAnchor.constraint(equalTo: attachChip.bottomAnchor, constant: 2),
            promptField.leadingAnchor.constraint(equalTo: inputCard.leadingAnchor, constant: 4),
            promptField.trailingAnchor.constraint(equalTo: inputCard.trailingAnchor, constant: -4),
            inputHeightConstraint,

            promptPlaceholder.topAnchor.constraint(equalTo: promptField.topAnchor, constant: 8),
            promptPlaceholder.leadingAnchor.constraint(equalTo: promptField.leadingAnchor, constant: 15),

            stageBtn.topAnchor.constraint(equalTo: promptField.bottomAnchor, constant: 4),
            stageBtn.leadingAnchor.constraint(equalTo: inputCard.leadingAnchor, constant: 10),
            stageBtn.bottomAnchor.constraint(equalTo: inputCard.bottomAnchor, constant: -8),
            stageBtn.heightAnchor.constraint(equalToConstant: 30),

            modelBtn.centerYAnchor.constraint(equalTo: stageBtn.centerYAnchor),
            modelBtn.leadingAnchor.constraint(equalTo: stageBtn.trailingAnchor, constant: 6),
            modelBtn.trailingAnchor.constraint(lessThanOrEqualTo: cameraBtn.leadingAnchor, constant: -6),
            modelBtn.heightAnchor.constraint(equalToConstant: 30),

            cameraBtn.centerYAnchor.constraint(equalTo: stageBtn.centerYAnchor),
            cameraBtn.trailingAnchor.constraint(equalTo: sendStopBtn.leadingAnchor, constant: -8),
            cameraBtn.widthAnchor.constraint(equalToConstant: 30),
            cameraBtn.heightAnchor.constraint(equalToConstant: 30),

            sendStopBtn.trailingAnchor.constraint(equalTo: inputCard.trailingAnchor, constant: -10),
            sendStopBtn.centerYAnchor.constraint(equalTo: stageBtn.centerYAnchor),
            sendStopBtn.widthAnchor.constraint(equalToConstant: 36),
            sendStopBtn.heightAnchor.constraint(equalToConstant: 36)
        ])

        updateCardBordersAndColors()
    }

    // MARK: - Follow-up Strip & Stage Dropdown

    private func rebuildQuickPrompts() {
        quickPromptStack.arrangedSubviews.forEach {
            quickPromptStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let customs = SFAIPromptSettingsStore.loadQuickPrompts()
        let defaults: [(String, String)] = [
            ("一题多解", "请提供至少两种不同思路解法，并对比各自适用场景。"),
            ("再讲通俗点", "请用更通俗直观的语言再解释一遍关键步骤。"),
            ("出 2 道变式题", "基于此题考点出 2 道难度递进的同类巩固题，答案另列。")
        ]
        for (title, prompt) in defaults + customs.map({ ($0.title, $0.prompt) }) {
            let b = SFDesignTokens.button()
            var cfg = UIButton.Configuration.filled()
            cfg.title = title
            cfg.cornerStyle = .capsule
            cfg.baseForegroundColor = .secondaryLabel
            cfg.baseBackgroundColor = SFDesignTokens.surfaceSecondary
            cfg.contentInsets = .init(top: 5, leading: 11, bottom: 5, trailing: 11)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 12, weight: .medium)
                return out
            }
            b.configuration = cfg
            b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            b.addAction(UIAction { [weak self] _ in self?.applyTemplatePrompt(prompt) }, for: .touchUpInside)
            quickPromptStack.addArrangedSubview(b)
        }
    }

    private func refreshStageMenu() {
        let name = SFAIPromptSettingsStore.displayName(for: selectedStage)
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.title = name
        cfg.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold))
        cfg.imagePlacement = .trailing
        cfg.imagePadding = 4
        cfg.baseForegroundColor = SFDesignTokens.brandAccent
        cfg.baseBackgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? SFDesignTokens.brandAccent.withAlphaComponent(0.22)
                : UIColor(red: 0xE8 / 255.0, green: 0xEF / 255.0, blue: 0xFA / 255.0, alpha: 1.0)
        }
        cfg.contentInsets = .init(top: 5, leading: 10, bottom: 5, trailing: 9)
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        stageBtn.configuration = cfg
        stageBtn.accessibilityLabel = "当前阶段：\(name)"
        stageBtn.menu = UIMenu(title: "选择教学阶段", children: SFTeachingStage.allCases.map { stage in
            UIAction(
                title: SFAIPromptSettingsStore.displayName(for: stage),
                state: stage == selectedStage ? .on : .off
            ) { [weak self] _ in
                self?.selectedStage = stage
                self?.refreshStageMenu()
            }
        })
    }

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
            if let ns = promptField.text as NSString?, range.location <= ns.length, range.length <= ns.length - range.location {
                let inserted = (range.length == 0 && !current.hasSuffix(" ") && !current.hasSuffix("\n")) ? "\n" + prompt : prompt
                promptField.text = ns.replacingCharacters(in: range, with: inserted)
                promptField.selectedRange = NSRange(location: range.location + inserted.utf16.count, length: 0)
            }
        }
        textViewDidChange(promptField)
    }

    // MARK: - Model Menu & Attachment Chip

    @objc private func syncPromptSettings() {
        rebuildQuickPrompts()
        refreshStageMenu()
    }

    @objc private func syncModelSettings() {
        let previous = displayedService
        refreshModelMenu()
        if attachedSnapshot != nil, userWantsAttachment,
           previous?.profile.id != displayedService?.profile.id ||
           previous?.profile.endpoint != displayedService?.profile.endpoint ||
           previous?.model != displayedService?.model {
            userWantsAttachment = false
            showTransientBanner("服务或模型已变更。如需发送截图，请重新选择附件。")
        }
        refreshAttachmentUI()
        updateSendStopButton()
    }

    private func refreshModelMenu() {
        let profiles = SFAIModelCatalogStore.loadProfiles()
        let current = SFAIModelCatalogStore.resolveCurrent()
        displayedService = current
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.image = UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        cfg.imagePadding = 4
        cfg.baseForegroundColor = current == nil ? .secondaryLabel : .label
        cfg.baseBackgroundColor = SFDesignTokens.surfaceSecondary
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
                    NotificationCenter.default.post(name: .sfAIModelsChanged, object: self)
                }
            }
            menuSections.append(UIMenu(title: profile.alias, options: .displayInline, children: actions))
        }
        menuSections.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "AI 服务与模型设置…", image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                self?.presentServiceSettings()
            }
        ]))
        modelBtn.menu = UIMenu(title: "切换模型", children: menuSections)
    }

    private func refreshAttachmentUI() {
        guard attachChipHeightConstraint != nil else { return }
        let vision = displayedService?.model.vision ?? .unknown
        let showChip = (attachedSnapshot != nil && userWantsAttachment && vision == .supported)
        attachChip.isHidden = !showChip
        attachChipHeightConstraint.constant = showChip ? 36 : 0
        attachThumb.image = showChip ? attachedSnapshot : nil
        if showChip {
            attachChipLabel.text = attachedSourceLabel ?? "当前画布"
        }
        cameraBtn.isHidden = showChip
        cameraBtn.tintColor = (vision == .supported && attachedSnapshot != nil) ? .label : .tertiaryLabel
    }

    private func handleCameraTapped() {
        guard !isStreaming else {
            showTransientBanner("生成中不可变更附件，请先停止", isError: true)
            return
        }
        let vision = displayedService?.model.vision ?? .unknown
        if vision == .textOnly {
            showTransientBanner("当前模型不支持识图，可切换豆包 Vision 等模型")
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
        userWantsAttachment = true
        refreshAttachmentUI()
    }

    // MARK: - Send / Stop & Streaming

    private func updateSendStopButton() {
        let hasText = !(promptField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let setup = !isStreaming && !hasService
        let active = isStreaming || (hasText && hasService)
        sendStopBtn.isEnabled = active || setup
        sendStopBtn.backgroundColor = active ? SFDesignTokens.actionFill : SFDesignTokens.recessed
        sendStopBtn.tintColor = active ? SFDesignTokens.onActionFill : (setup ? .label : .tertiaryLabel)
        let config = UIImage.SymbolConfiguration(pointSize: isStreaming ? 12 : 15, weight: .bold)
        sendStopBtn.setImage(UIImage(systemName: isStreaming ? "stop.fill" : (setup ? "gearshape.fill" : "arrow.up"), withConfiguration: config), for: .normal)
        sendStopBtn.accessibilityLabel = isStreaming ? "停止生成" : (setup ? "配置 AI 服务" : "发送提问")
    }

    private func handleSendOrStop() {
        if isStreaming {
            cancelPendingRequest()
            showTransientBanner(answerText.isEmpty ? "已停止生成" : "已停止生成，可复制或插入已输出内容")
            return
        }
        guard hasService else {
            presentServiceSettings()
            return
        }
        sendPrompt()
    }

    public func appendOrPrefillPrompt(_ text: String, focus: Bool = true) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        loadViewIfNeeded()
        let draft = promptField.text ?? ""
        promptField.text = draft.isEmpty || draft.hasSuffix("\n") ? draft + text : draft + "\n" + text
        promptField.selectedRange = NSRange(location: promptField.textStorage.length, length: 0)
        textViewDidChange(promptField)
        if focus { promptField.becomeFirstResponder() }
    }

    public override var keyCommands: [UIKeyCommand]? {
        let command = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(sendFromKeyboard))
        command.discoverabilityTitle = "发送提问"
        command.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [command]
    }

    @objc private func sendFromKeyboard() {
        guard promptField.isFirstResponder, promptField.markedTextRange == nil, !isStreaming,
              !(promptField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        sendPrompt()
    }

    @discardableResult
    func beginPromptSubmission(_ text: String) -> UUID {
        loadViewIfNeeded()
        streamTask?.cancel()
        requestID = UUID()
        lastSubmittedPrompt = text
        isStreaming = true
        answerText = ""
        responseView.text = ""
        responseView.setContentOffset(.zero, animated: false)
        userScrolledUp = false
        lastStreamRenderTime = 0
        responseModeSeg.selectedSegmentIndex = 1
        applyResponseDisplayMode()
        updateAnswerActions()
        promptField.text = ""
        textViewDidChange(promptField)
        showTransientBanner("正在思考…", autoHide: false)
        return requestID
    }

    func restoreUnansweredPrompt() {
        guard answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (promptField.text ?? "").isEmpty, !lastSubmittedPrompt.isEmpty else { return }
        promptField.text = lastSubmittedPrompt
        textViewDidChange(promptField)
    }

    private func sendPrompt() {
        guard !isStreaming, promptField.markedTextRange == nil else { return }
        let userText = (promptField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !userText.isEmpty else {
            showTransientBanner("请输入问题后再发送")
            return
        }
        guard let current = SFAIModelCatalogStore.resolveCurrent(),
              let url = SFAIServiceProfile.validatedURL(current.profile.endpoint) else {
            showTransientBanner("请先配置有效的 AI 服务与密钥", isError: true)
            presentServiceSettings()
            return
        }

        // A second workspace may have changed the global selection since this menu was built.
        guard displayedService?.profile.id == current.profile.id,
              displayedService?.profile.endpoint == current.profile.endpoint,
              displayedService?.model == current.model else {
            syncModelSettings()
            showTransientBanner("服务或模型已变更，请确认附件后重新发送")
            return
        }
        let image = userWantsAttachment && current.model.vision == .supported ? attachedSnapshot : nil
        let provider = "\(AssistantConversation.normalizedWorkspaceKey(workspaceID))|\(current.profile.endpoint)|\(current.model.modelID)"
        let history = conversation.historyPayload(for: provider, maxTurns: 3)
        let system = SFAIPromptSettingsStore.effectiveSystemPrompt(for: selectedStage)
        let id = beginPromptSubmission(userText)
        let client = sseClient
        streamTask = Task { @MainActor [weak self] in
            do {
                let (body, key) = try await Self.prepareRequest(
                    endpoint: current.profile.endpoint, model: current.model, system: system,
                    history: history, prompt: userText, image: image
                )
                try Task.checkCancellation()
                try await client.streamPrompt(endpoint: url, apiKey: key, bodyJSON: body, validateChat: true) { [weak self] text in
                    await self?.receiveDelta(text, id: id)
                }
                try Task.checkCancellation()
                self?.finishSubmission(id: id, provider: provider, error: nil)
            } catch {
                guard !Task.isCancelled else { return }
                self?.finishSubmission(id: id, provider: provider, error: error)
            }
        }
    }

    // Never hold the controller across image compression, Keychain access or the network wait.
    private nonisolated static func prepareRequest(
        endpoint: String, model: SFAIModelEntry, system: String, history: [[String: String]],
        prompt: String, image: UIImage?
    ) async throws -> (Data, String) {
        try Task.checkCancellation()
        let key = try SFAIModelCatalogStore.requestKey(SFAIModelCatalogStore.apiKey(for: endpoint), endpoint: endpoint)
        var jpegBase64: String?
        if let image {
            guard image.size.width * image.size.height * image.scale * image.scale <= 16_000_000,
                  let jpeg = image.jpegData(compressionQuality: 0.8), jpeg.count <= 6 * 1024 * 1024 else {
                throw AITutorError.serverErrorEvent("无法处理截图，请关闭附图或重试")
            }
            jpegBase64 = jpeg.base64EncodedString()
        }
        try Task.checkCancellation()
        let body = try SFAIModelCatalogStore.buildChatRequestBody(
            modelID: model.modelID, systemPrompt: system, history: history, userText: prompt,
            attachImage: image != nil, vision: model.vision, jpegBase64: jpegBase64
        )
        return (body, key)
    }

    func receiveDelta(_ text: String, id: UUID) {
        guard isStreaming, requestID == id, !text.isEmpty else { return }
        if answerText.isEmpty { onFirstResponse?(inputCard) }
        answerText.append(text)
        let now = CACurrentMediaTime()
        if lastStreamRenderTime == 0 || now - lastStreamRenderTime >= 0.08 {
            lastStreamRenderTime = now
            renderStreamingText()
            updateAnswerActions()
        }
    }

    func finishSubmission(id: UUID, provider: String, error: Error?) {
        guard isStreaming, requestID == id else { return }
        streamTask = nil
        isStreaming = false
        renderStreamingText()
        updateAnswerActions()
        updateSendStopButton()
        if let error {
            let message: String
            switch (error as? URLError)?.code {
            case .timedOut: message = "等待回答超时，请重试"
            case .networkConnectionLost, .notConnectedToInternet: message = "网络已断开，回答可能不完整"
            default: message = error.localizedDescription
            }
            restoreUnansweredPrompt()
            showTransientBanner("请求未完成：\(message)", isError: true)
            return
        }
        guard !answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            restoreUnansweredPrompt()
            showTransientBanner("未收到有效回答，请检查服务配置", isError: true)
            return
        }

        let session = conversation
        session.latestAnswer = answerText
        session.messages.append(SFAIChatMessage(isUser: true, text: lastSubmittedPrompt, provider: provider, complete: true))
        session.messages.append(SFAIChatMessage(isUser: false, text: answerText, provider: provider, complete: true))
        if session.messages.count > 60 { session.messages.removeFirst(session.messages.count - 60) }
        hideBanner()
        if !userScrolledUp { responseModeSeg.selectedSegmentIndex = 0 }
        applyResponseDisplayMode()
        session.onUpdated?()
    }

    private func renderStreamingText() {
        let rendered = responseView.textStorage.length
        let source = answerText as NSString
        if rendered < source.length {
            let suffix = source.substring(from: rendered)
            responseView.textStorage.append(NSAttributedString(string: suffix, attributes: [
                .font: responseView.font ?? UIFont.preferredFont(forTextStyle: .body),
                .foregroundColor: responseView.textColor ?? UIColor.label
            ]))
        }
        if responseView.isHidden && !answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            hideBanner()
            responseModeSeg.selectedSegmentIndex = 1
            applyResponseDisplayMode()
        }
        if !userScrolledUp {
            let len = responseView.textStorage.length
            if len > 0 {
                responseView.scrollRangeToVisible(NSRange(location: len, length: 0))
            }
        }
    }

    // MARK: - Actions & Dialogs

    private func handleSingleFormulaInsert(_ latex: String) {
        guard let handler = onInsertFormula else {
            showTransientBanner("当前视图暂不支持插入公式", isError: true)
            return
        }
        handler(latex)
        showTransientBanner("已插入公式到画布")
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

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
        showTransientBanner("已插入解答卡片到画布")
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
        resetPanel()
        conversation.clear()
    }

    private func resetPanel() {
        hideBanner()
        lastSubmittedPrompt = ""
        userScrolledUp = false
        userWantsAttachment = true
        answerText = ""
        responseView.text = ""
        promptField.text = ""
        lastAutoFilledPrompt = nil
        promptPlaceholder.isHidden = false
        attachedSnapshot = nil
        responseModeSeg.selectedSegmentIndex = 0
        applyResponseDisplayMode()
        katexPreviewView.releaseWebContent()
        markdownView.render(markdown: "")
        updateAnswerActions()
        updateSendStopButton()
        updatePromptInputHeight()
    }

    private func presentPromptSettings() {
        let vc = AIPromptSettingsViewController()
        present(SFGlassPanelController(root: vc), animated: true)
    }

    private func presentServiceSettings() {
        let vc = AIServiceSettingsViewController()
        present(SFGlassPanelController(root: vc), animated: true)
    }

    private func restoreLatestConversation() {
        let session = conversation
        if !session.latestAnswer.isEmpty {
            answerText = session.latestAnswer
            responseView.text = answerText
        }
    }

    private func applyResponseDisplayMode() {
        let hasAnswer = !answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let idx = responseModeSeg.selectedSegmentIndex
        emptyStateView.isHidden = hasAnswer

        if !hasAnswer {
            responseView.isHidden = true
            markdownView.isHidden = true
            katexPreviewView.isHidden = true
            return
        }

        if idx == 1 {
            responseView.isHidden = false
            markdownView.isHidden = true
            katexPreviewView.isHidden = true
        } else if katexAvailable {
            responseView.isHidden = true
            markdownView.isHidden = true
            katexPreviewView.isHidden = false
            katexPreviewView.render(markdown: answerText)
        } else {
            responseView.isHidden = true
            markdownView.isHidden = false
            katexPreviewView.isHidden = true
            markdownView.render(markdown: answerText)
        }
    }

    private func updateAnswerActions() {
        let hasAnswer = !answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        emptyStateView.isHidden = hasAnswer || isStreaming
        responseModeSeg.isEnabled = !isStreaming
        answerToolbarHeightConstraint.constant = hasAnswer ? 42 : 0
        answerToolbar.isHidden = !hasAnswer
        promptRowHeightConstraint.constant = hasAnswer ? 32 : 0
        quickPromptScroll.isHidden = !hasAnswer
        copyBtn.isEnabled = hasAnswer
        insertBtn.isEnabled = hasAnswer && onInsertAnswerCard != nil
    }

    private func showTransientBanner(_ text: String, isError: Bool = false, autoHide: Bool = true) {
        hideBannerWorkItem?.cancel()
        cardBannerLabel.text = text
        cardBannerLabel.textColor = isError ? .systemRed : .secondaryLabel
        cardBanner.isHidden = false
        answerBodyContainer.bringSubviewToFront(cardBanner)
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
        let clamped: CGFloat = (promptField.text ?? "").isEmpty ? 42 : max(42, min(92, ceil(fitting)))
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
        guard scrollView === responseView, scrollView.isDragging || scrollView.isDecelerating else { return }
        let distFromBottom = scrollView.contentSize.height - (scrollView.contentOffset.y + scrollView.bounds.height)
        userScrolledUp = distFromBottom > 24
    }
}
