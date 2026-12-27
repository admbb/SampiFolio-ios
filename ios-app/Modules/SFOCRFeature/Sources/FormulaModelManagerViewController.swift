import UIKit
import UniformTypeIdentifiers
import SFUIKitDesign

/// Pure UIKit management sheet for comparing, verifying, downloading, resuming,
/// importing, releasing memory for, and deleting local ONNX formula recognition
/// models (`Pix2Text-MFR-1.5` and `PP-FormulaNet_plus-M`).
///
/// Strictly zero bundled weights and zero SwiftUI.
public final class FormulaModelManagerViewController: UIViewController, UIDocumentPickerDelegate {
    private static let customMirrorDefaultsKey = "sf.ocr.ppformulanet.customMirrorURL"
    private static let comparisonOrder: [FormulaModelID] = [.pix2textMFR15, .ppFormulaNetPlusM, .paddleOCRVL09B]
    private static let sideBySideWidthThreshold: CGFloat = 900

    private enum ModelLifecycleState: Equatable {
        case notInstalled
        case resumable(Int64)
        case downloading(fileName: String, fraction: Double)
        case verifying(String)
        case loading
        case inferring
        case readyResident
        case readyIdle(officialVerified: Bool)
        case released
        case error(String)

        var badgeText: String {
            switch self {
            case .notInstalled: return "未安装"
            case .resumable: return "可续传"
            case .downloading: return "下载中"
            case .verifying: return "校验中"
            case .loading: return "加载中"
            case .inferring: return "推理中"
            case .readyResident: return "已就绪"
            case .readyIdle(let verified): return verified ? "已就绪" : "已就绪 · 自定义"
            case .released: return "已释放"
            case .error: return "异常"
            }
        }

        var detailHint: String? {
            switch self {
            case .readyResident: return "会话常驻内存"
            case .readyIdle: return "权重已就绪（按需加载）"
            case .released: return "已释放内存（不删权重，下次识别重载）"
            case .loading: return "正在加载推理会话"
            case .inferring: return "正在执行公式推理"
            case .verifying(let file): return file.isEmpty ? "正在校验 SHA-256" : "正在校验 \(file)"
            case .downloading(let file, let fraction):
                let pct = Int((fraction * 100).rounded())
                return "\(file)（\(pct)%）"
            case .error(let msg): return msg
            case .resumable, .notInstalled: return nil
            }
        }

        var tintColor: UIColor {
            switch self {
            case .readyResident, .readyIdle: return SFDesignTokens.brandAccent
            case .downloading, .verifying, .loading, .inferring: return SFDesignTokens.brandText
            case .released: return .secondaryLabel
            case .resumable: return SFDesignTokens.accentAmber
            case .error: return SFDesignTokens.accentRose
            case .notInstalled: return .secondaryLabel
            }
        }

        var backgroundColor: UIColor {
            switch self {
            case .readyResident, .readyIdle, .downloading, .verifying, .loading, .inferring:
                return SFDesignTokens.selectionFill
            case .resumable:
                return SFDesignTokens.accentAmber.withAlphaComponent(0.15)
            case .error:
                return SFDesignTokens.accentRose.withAlphaComponent(0.14)
            case .released, .notInstalled:
                return UIColor.secondarySystemFill
            }
        }

        var textColor: UIColor {
            switch self {
            case .readyResident, .readyIdle, .downloading, .verifying, .loading, .inferring:
                return SFDesignTokens.brandText
            case .resumable:
                return SFDesignTokens.accentAmber
            case .error:
                return SFDesignTokens.accentRose
            case .released, .notInstalled:
                return .secondaryLabel
            }
        }
    }

    private struct ComparisonCardViews {
        let modelID: FormulaModelID
        let container: UIControl
        let iconBox: UIView
        let roleBadge: UILabel
        let activeBadge: UILabel
        let kvCacheBadge: UILabel
        let residencyBadge: UILabel
        let residencyDot: UIView
        let residencyDetailLabel: UILabel
        let titleLabel: UILabel
        let summaryLabel: UILabel
        let filesValueLabel: UILabel
        let diskValueLabel: UILabel
        let digestValueLabel: UILabel
        let sourceValueLabel: UILabel
        let managingLabel: UILabel
        let actionBtn: UIButton
    }

    private let service: FormulaRecognitionService
    /// Model currently focused for management in the lower section.
    private var selectedModelID: FormulaModelID
    private var store: FormulaModelStore { service.store(for: selectedModelID) }

    public var onModelChanged: (() -> Void)?
    public var opensDownloadSources = false

    public var guideTargets: [UIView] { [comparisonStack, dlCard] }
    private let scroll = UIScrollView()
    private let contentStack = UIStackView()
    private let comparisonStack = UIStackView()
    private var comparisonCards: [FormulaModelID: ComparisonCardViews] = [:]

    // Lower section: focused model status & progress
    private let manageHeadingLabel = UILabel()
    private let manageSubtitleLabel = UILabel()
    private let manageDigestLabel = UILabel()
    private let progressCard = UIView()
    private let progressPhaseLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let progressDetailLabel = UILabel()
    private let pauseResumeBtn = SFDesignTokens.button()
    private let cancelBtn = SFDesignTokens.button()

    // Lower section: collapsible download sources & maintenance
    private let dlCard = UIView()
    private let dlBodyStack = UIStackView()
    private let dlChevronView = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
    private let dlSummaryLabel = UILabel()
    private var isDownloadSourcesExpanded = false
    private let modelScopeBtn = SFDesignTokens.button()
    private let hfMirrorBtn = SFDesignTokens.button()
    private let huggingFaceBtn = SFDesignTokens.button()
    private let mirrorField = UITextField()
    private let customDownloadBtn = SFDesignTokens.button()
    private let importBtn = SFDesignTokens.button()
    private let verifyBtn = SFDesignTokens.button()
    private let redownloadBtn = SFDesignTokens.button()
    private let releaseBtn = SFDesignTokens.button()
    private let deleteBtn = SFDesignTokens.button()
    private let specLabel = UILabel()

    // Live per-model state tracking (honestly reflecting actual store/operation state)
    private var lastDownloadSources: [FormulaModelID: FormulaModelSource] = [:]
    private weak var tierControl: UISegmentedControl?
    private weak var tierSwitch: UISwitch?
    private var isFileDownload = false
    private var activeOperationModelID: FormulaModelID?
    private var transientStates: [FormulaModelID: ModelLifecycleState] = [:]
    private var releasedModels = Set<FormulaModelID>()
    private var ppSessionLoadedSnapshot = false

    public init(
        store: FormulaModelStore = .shared,
        service: FormulaRecognitionService = .shared
    ) {
        self.service = service
        self.selectedModelID = service.selectedModel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "公式模型管理"
        SFDesignTokens.styleForm(view)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive

        contentStack.axis = .vertical
        contentStack.spacing = 14
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(contentStack)
        view.addSubview(scroll)

        buildUpperComparisonSection()
        buildProgressSection()
        buildDownloadSourcesSection()
        buildMaintenanceSection()
        buildSpecsFooterSection()

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            contentStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            contentStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            contentStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            contentStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])

        refreshUI()
        pollSessionResidency()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateComparisonLayoutAxis()
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pollSessionResidency()
        guard opensDownloadSources else { return }
        opensDownloadSources = false
        scrollToDownloadSources()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle
            || previousTraitCollection?.accessibilityContrast != traitCollection.accessibilityContrast {
            refreshCardBorders()
        }
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            updateComparisonLayoutAxis()
        }
    }

    // MARK: - Section Builders

    private func buildUpperComparisonSection() {
        let header = UIStackView()
        header.axis = .vertical
        header.spacing = 4
        let heading = makeSectionTitle("本地公式模型对比（零内置权重）")
        let sub = UILabel()
        sub.text = "默认推荐 Pix2Text MFR 1.5；切换首选模型前会先校验 SHA-256 完整性，异常时保留上一可用模型。"
        sub.font = .preferredFont(forTextStyle: .footnote)
        sub.adjustsFontForContentSizeCategory = true
        sub.textColor = .secondaryLabel
        sub.numberOfLines = 0
        header.addArrangedSubview(heading)
        header.addArrangedSubview(sub)
        contentStack.addArrangedSubview(header)

        comparisonStack.axis = .horizontal
        comparisonStack.spacing = 12
        comparisonStack.distribution = .fillEqually
        comparisonStack.alignment = .fill

        for modelID in Self.comparisonOrder {
            let card = buildComparisonCard(for: modelID)
            comparisonCards[modelID] = card
            comparisonStack.addArrangedSubview(card.container)
        }
        contentStack.addArrangedSubview(comparisonStack)
    }

    private func buildComparisonCard(for modelID: FormulaModelID) -> ComparisonCardViews {
        let container = UIControl()
        SFDesignTokens.styleContentSurface(container, drawsBorder: false)
        container.layer.borderWidth = 1
        container.layer.borderColor = UIColor.separator.withAlphaComponent(0.28).cgColor
        container.addAction(UIAction { [weak self] _ in
            self?.focusModelForManagement(modelID)
        }, for: .touchUpInside)
        container.accessibilityLabel = "\(modelID.displayName) 模型卡片"
        container.accessibilityHint = "点按以管理此模型的下载、校验与维护"

        let iconBox = SFDesignTokens.makeIconBadge(symbol: "cpu", tint: SFDesignTokens.brandAccent, size: 34)

        let titleLabel = UILabel()
        titleLabel.text = modelID.displayName
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let activeBadge = makePillLabel(
            text: "✓ 当前首选",
            bg: SFDesignTokens.selectionFill,
            fg: SFDesignTokens.brandText,
            borderColor: SFDesignTokens.brandAccent.withAlphaComponent(0.45)
        )
        activeBadge.isHidden = true

        let roleText: String
        switch modelID {
        case .pix2textMFR15: roleText = "轻量常驻"
        case .ppFormulaNetPlusM: roleText = "高精度公式"
        case .paddleOCRVL09B: roleText = "多模态图文"
        }
        let roleBadge = makePillLabel(
            text: roleText,
            bg: UIColor.tertiarySystemFill,
            fg: .secondaryLabel
        )

        let topRow = UIStackView(arrangedSubviews: [iconBox, titleLabel])
        topRow.alignment = .center
        topRow.spacing = 10

        let badgeRow = SFAdaptiveActionStack()
        badgeRow.minimumHorizontalWidth = 245
        badgeRow.axis = .horizontal
        badgeRow.spacing = 6
        badgeRow.alignment = .center
        badgeRow.addArrangedSubview(activeBadge)
        badgeRow.addArrangedSubview(roleBadge)

        let kvCacheBadge = makePillLabel(
            text: "KV Cache",
            bg: SFDesignTokens.selectionFill,
            fg: SFDesignTokens.brandText
        )
        let hasKVCache = modelID.decoderFile != nil
        kvCacheBadge.isHidden = !hasKVCache
        if hasKVCache {
            badgeRow.addArrangedSubview(kvCacheBadge)
        }
        badgeRow.addArrangedSubview(UIView())

        // Residency pill with colored dot
        let residencyDot = UIView()
        residencyDot.translatesAutoresizingMaskIntoConstraints = false
        residencyDot.layer.cornerRadius = 4
        NSLayoutConstraint.activate([
            residencyDot.widthAnchor.constraint(equalToConstant: 8),
            residencyDot.heightAnchor.constraint(equalToConstant: 8)
        ])

        let residencyBadge = UILabel()
        residencyBadge.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .semibold))
        residencyBadge.adjustsFontForContentSizeCategory = true
        residencyBadge.setContentHuggingPriority(.required, for: .horizontal)

        let residencyPill = UIView()
        residencyPill.layer.cornerRadius = 10
        residencyPill.layer.cornerCurve = .continuous
        let residencyInner = UIStackView(arrangedSubviews: [residencyDot, residencyBadge])
        residencyInner.alignment = .center
        residencyInner.spacing = 6
        residencyInner.translatesAutoresizingMaskIntoConstraints = false
        residencyPill.addSubview(residencyInner)
        NSLayoutConstraint.activate([
            residencyInner.topAnchor.constraint(equalTo: residencyPill.topAnchor, constant: 4),
            residencyInner.bottomAnchor.constraint(equalTo: residencyPill.bottomAnchor, constant: -4),
            residencyInner.leadingAnchor.constraint(equalTo: residencyPill.leadingAnchor, constant: 9),
            residencyInner.trailingAnchor.constraint(equalTo: residencyPill.trailingAnchor, constant: -9)
        ])

        let residencyDetailLabel = UILabel()
        residencyDetailLabel.font = .preferredFont(forTextStyle: .caption2)
        residencyDetailLabel.adjustsFontForContentSizeCategory = true
        residencyDetailLabel.textColor = .secondaryLabel
        residencyDetailLabel.numberOfLines = 0

        let residencyRow = UIStackView(arrangedSubviews: [residencyPill, residencyDetailLabel, UIView()])
        residencyRow.alignment = .center
        residencyRow.spacing = 8

        let summaryLabel = UILabel()
        summaryLabel.text = modelID.summary
        summaryLabel.font = .preferredFont(forTextStyle: .footnote)
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.textColor = .secondaryLabel
        summaryLabel.numberOfLines = 0

        let filesValueLabel = makeMetricValueLabel()
        let diskValueLabel = makeMetricValueLabel()
        let digestValueLabel = makeMetricValueLabel()
        let sourceValueLabel = makeMetricValueLabel()

        let metricsBox = UIStackView(arrangedSubviews: [
            makeMetricRow(title: "预期规模", valueLabel: filesValueLabel),
            makeMetricRow(title: "磁盘占用", valueLabel: diskValueLabel),
            makeMetricRow(title: "完整性校验", valueLabel: digestValueLabel),
            makeMetricRow(title: "下载来源", valueLabel: sourceValueLabel)
        ])
        metricsBox.axis = .vertical
        metricsBox.spacing = 5
        metricsBox.isLayoutMarginsRelativeArrangement = true
        metricsBox.directionalLayoutMargins = .init(top: 10, leading: 10, bottom: 10, trailing: 10)
        metricsBox.backgroundColor = UIColor.tertiarySystemFill.withAlphaComponent(0.55)
        metricsBox.layer.cornerRadius = SFDesignTokens.cornerControl
        metricsBox.layer.cornerCurve = .continuous

        let managingLabel = UILabel()
        managingLabel.text = "当前在下方管理此模型"
        managingLabel.font = .preferredFont(forTextStyle: .caption2)
        managingLabel.adjustsFontForContentSizeCategory = true
        managingLabel.textColor = SFDesignTokens.brandText
        managingLabel.textAlignment = .center

        let actionBtn = SFDesignTokens.button()
        SFDesignTokens.styleActionButton(actionBtn)
        actionBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        actionBtn.addAction(UIAction { [weak self] _ in
            self?.handleCardPrimaryAction(for: modelID)
        }, for: .touchUpInside)

        var arranged: [UIView] = [
            topRow,
            badgeRow,
            residencyRow,
            summaryLabel
        ]
        if modelID == .paddleOCRVL09B {
            let tierSeg = UISegmentedControl(items: ["Q4 约 856MB", "Q8 约 1.29GB"])
            tierSeg.selectedSegmentIndex = PaddleVlModelSpec.useQ8 ? 1 : 0
            tierSeg.heightAnchor.constraint(equalToConstant: 28).isActive = true
            tierControl = tierSeg
            tierSeg.addAction(UIAction { [weak self, weak tierSeg] _ in
                guard let tierSeg else { return }
                self?.tierSwitch?.isOn = tierSeg.selectedSegmentIndex == 1
                PaddleVlModelSpec.useQ8 = (tierSeg.selectedSegmentIndex == 1)
                self?.refreshUI()
            }, for: .valueChanged)
            arranged.append(tierSeg)
        }
        arranged.append(contentsOf: [
            metricsBox,
            UIView(),
            managingLabel,
            actionBtn
        ])
        let inner = UIStackView(arrangedSubviews: arranged)
        inner.axis = .vertical
        inner.spacing = 9
        inner.isUserInteractionEnabled = true
        inner.translatesAutoresizingMaskIntoConstraints = false
        // Allow tapping non-button areas of the card to focus it via the outer UIControl,
        // while keeping primary action button and embedded Q4/Q8 segmented toggle interactive.
        for v in inner.arrangedSubviews where v !== actionBtn && !(v is UISegmentedControl) {
            v.isUserInteractionEnabled = false
        }
        container.addSubview(inner)
        pin(inner, to: container, inset: 14)

        return ComparisonCardViews(
            modelID: modelID,
            container: container,
            iconBox: iconBox,
            roleBadge: roleBadge,
            activeBadge: activeBadge,
            kvCacheBadge: kvCacheBadge,
            residencyBadge: residencyBadge,
            residencyDot: residencyDot,
            residencyDetailLabel: residencyDetailLabel,
            titleLabel: titleLabel,
            summaryLabel: summaryLabel,
            filesValueLabel: filesValueLabel,
            diskValueLabel: diskValueLabel,
            digestValueLabel: digestValueLabel,
            sourceValueLabel: sourceValueLabel,
            managingLabel: managingLabel,
            actionBtn: actionBtn
        )
    }

    private func buildProgressSection() {
        styleCard(progressCard)
        progressCard.isHidden = true

        progressPhaseLabel.font = .preferredFont(forTextStyle: .subheadline)
        progressPhaseLabel.adjustsFontForContentSizeCategory = true
        progressPhaseLabel.numberOfLines = 0

        progressDetailLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
        progressDetailLabel.adjustsFontForContentSizeCategory = true
        progressDetailLabel.textColor = .secondaryLabel
        progressDetailLabel.numberOfLines = 0

        progressView.progressTintColor = SFDesignTokens.brandAccent
        progressView.trackTintColor = UIColor.tertiarySystemFill

        configureButton(
            pauseResumeBtn,
            title: "暂停",
            symbol: "pause.fill",
            bg: SFDesignTokens.accentAmber.withAlphaComponent(0.16),
            fg: SFDesignTokens.accentAmber,
            height: 40
        ) { [weak self] in
            self?.handlePauseResume()
        }
        configureButton(
            cancelBtn,
            title: "取消并清理",
            symbol: "xmark",
            bg: SFDesignTokens.accentRose.withAlphaComponent(0.14),
            fg: SFDesignTokens.accentRose,
            height: 40
        ) { [weak self] in
            self?.handleCancelDownload()
        }

        let progBtnRow = SFAdaptiveActionStack(arrangedSubviews: [pauseResumeBtn, cancelBtn])
        progBtnRow.minimumHorizontalWidth = 300
        progBtnRow.spacing = 8
        progBtnRow.distribution = .fillEqually

        let progStack = UIStackView(arrangedSubviews: [progressPhaseLabel, progressView, progressDetailLabel, progBtnRow])
        progStack.axis = .vertical
        progStack.spacing = 9
        progStack.translatesAutoresizingMaskIntoConstraints = false
        progressCard.addSubview(progStack)
        pin(progStack, to: progressCard, inset: 14)
        contentStack.addArrangedSubview(progressCard)
    }

    private func buildDownloadSourcesSection() {
        // Management focus header card
        let focusCard = makeCard()
        manageHeadingLabel.font = .preferredFont(forTextStyle: .headline)
        manageHeadingLabel.adjustsFontForContentSizeCategory = true
        manageHeadingLabel.numberOfLines = 0

        manageSubtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        manageSubtitleLabel.adjustsFontForContentSizeCategory = true
        manageSubtitleLabel.textColor = .secondaryLabel
        manageSubtitleLabel.numberOfLines = 0

        manageDigestLabel.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .monospacedSystemFont(ofSize: 11.5, weight: .regular))
        manageDigestLabel.adjustsFontForContentSizeCategory = true
        manageDigestLabel.textColor = .tertiaryLabel
        manageDigestLabel.numberOfLines = 0

        let focusStack = UIStackView(arrangedSubviews: [manageHeadingLabel, manageSubtitleLabel, manageDigestLabel])
        focusStack.axis = .vertical
        focusStack.spacing = 6
        focusStack.translatesAutoresizingMaskIntoConstraints = false
        focusCard.addSubview(focusStack)
        pin(focusStack, to: focusCard, inset: 14)
        contentStack.addArrangedSubview(focusCard)

        styleCard(dlCard)
        let dlHeaderBtn = UIControl()
        dlHeaderBtn.heightAnchor.constraint(equalToConstant: 52).isActive = true
        let globeIcon = UIImageView(image: UIImage(systemName: "globe", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)))
        globeIcon.tintColor = SFDesignTokens.brandAccent
        globeIcon.contentMode = .scaleAspectFit
        globeIcon.setContentHuggingPriority(.required, for: .horizontal)
        let dlTitle = UILabel()
        dlTitle.text = "下载源与镜像"
        dlTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        dlTitle.textColor = .label
        dlSummaryLabel.text = "魔搭 ModelScope · 点击展开"
        dlSummaryLabel.font = .systemFont(ofSize: 12, weight: .regular)
        dlSummaryLabel.textColor = .secondaryLabel
        dlChevronView.tintColor = .secondaryLabel
        dlChevronView.contentMode = .scaleAspectFit
        dlChevronView.setContentHuggingPriority(.required, for: .horizontal)
        let hdrRow = UIStackView(arrangedSubviews: [globeIcon, dlTitle, UIView(), dlSummaryLabel, dlChevronView])
        hdrRow.axis = .horizontal
        hdrRow.alignment = .center
        hdrRow.spacing = 8
        hdrRow.isUserInteractionEnabled = false
        hdrRow.translatesAutoresizingMaskIntoConstraints = false
        dlHeaderBtn.addSubview(hdrRow)
        NSLayoutConstraint.activate([
            hdrRow.leadingAnchor.constraint(equalTo: dlHeaderBtn.leadingAnchor),
            hdrRow.trailingAnchor.constraint(equalTo: dlHeaderBtn.trailingAnchor),
            hdrRow.centerYAnchor.constraint(equalTo: dlHeaderBtn.centerYAnchor)
        ])
        dlHeaderBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setDownloadSourcesExpanded(!self.isDownloadSourcesExpanded, animated: true)
        }, for: .touchUpInside)

        configureButton(
            modelScopeBtn,
            title: "从 ModelScope 主源下载",
            symbol: "arrow.down.circle",
            bg: SFDesignTokens.brandAccent,
            fg: .white,
            height: 40
        ) { [weak self] in
            self?.dlSummaryLabel.text = "魔搭 ModelScope · 点击收起"
            self?.startDownload(.modelScopeWithFallback)
        }
        configureButton(
            hfMirrorBtn,
            title: "从 HF-Mirror 国内镜像下载",
            symbol: "arrow.down.circle",
            bg: SFDesignTokens.selectionFill,
            fg: SFDesignTokens.brandText,
            height: 40
        ) { [weak self] in
            self?.dlSummaryLabel.text = "HF-Mirror · 点击收起"
            self?.startDownload(.hfMirrorWithFallback)
        }
        configureButton(
            huggingFaceBtn,
            title: "从 Hugging Face 官方下载",
            symbol: "globe",
            bg: .tertiarySystemFill,
            fg: .label,
            height: 40
        ) { [weak self] in
            self?.dlSummaryLabel.text = "Hugging Face · 点击收起"
            self?.startDownload(.huggingFace)
        }

        mirrorField.placeholder = "自定义 HTTPS 镜像（如 https://hf-mirror.com）"
        mirrorField.font = .systemFont(ofSize: 13, weight: .regular)
        mirrorField.backgroundColor = SFDesignTokens.recessed
        mirrorField.layer.cornerRadius = 10
        mirrorField.layer.cornerCurve = .continuous
        mirrorField.layer.borderWidth = 1
        SFDesignTokens.setBorder(mirrorField, color: SFDesignTokens.hairlineBorder, width: mirrorField.layer.borderWidth)
        mirrorField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        mirrorField.leftViewMode = .always
        mirrorField.heightAnchor.constraint(equalToConstant: 36).isActive = true
        mirrorField.autocapitalizationType = .none
        mirrorField.autocorrectionType = .no
        mirrorField.keyboardType = .URL
        mirrorField.text = UserDefaults.standard.string(forKey: Self.customMirrorDefaultsKey)

        let presetRow = SFAdaptiveActionStack()
        presetRow.minimumHorizontalWidth = 365
        presetRow.axis = .horizontal
        presetRow.spacing = 6
        presetRow.distribution = .fillEqually
        for preset in FormulaModelSpec.presetMirrors {
            let chip = SFDesignTokens.button()
            var cfg = UIButton.Configuration.filled()
            cfg.title = preset.label
            cfg.cornerStyle = .capsule
            cfg.baseBackgroundColor = SFDesignTokens.selectionFill
            cfg.baseForegroundColor = SFDesignTokens.brandText
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
                var copy = attr
                copy.font = .systemFont(ofSize: 12, weight: .semibold)
                return copy
            }
            chip.configuration = cfg
            chip.heightAnchor.constraint(equalToConstant: 28).isActive = true
            chip.addAction(UIAction { [weak self] _ in
                self?.mirrorField.text = preset.url
            }, for: .touchUpInside)
            presetRow.addArrangedSubview(chip)
        }

        configureButton(
            customDownloadBtn,
            title: "从自定义镜像下载",
            symbol: "globe",
            bg: .tertiarySystemFill,
            fg: .label,
            height: 38
        ) { [weak self] in
            self?.startCustomMirrorDownload()
        }

        dlBodyStack.axis = .vertical
        dlBodyStack.spacing = 8
        dlBodyStack.isHidden = !isDownloadSourcesExpanded
        [hfMirrorBtn, modelScopeBtn, huggingFaceBtn, presetRow, mirrorField, customDownloadBtn].forEach {
            dlBodyStack.addArrangedSubview($0)
        }

        let dlStack = UIStackView(arrangedSubviews: [dlHeaderBtn, dlBodyStack])
        dlStack.axis = .vertical
        dlStack.spacing = 4
        dlStack.translatesAutoresizingMaskIntoConstraints = false
        dlCard.addSubview(dlStack)
        NSLayoutConstraint.activate([
            dlStack.topAnchor.constraint(equalTo: dlCard.topAnchor, constant: 4),
            dlStack.bottomAnchor.constraint(equalTo: dlCard.bottomAnchor, constant: -8),
            dlStack.leadingAnchor.constraint(equalTo: dlCard.leadingAnchor, constant: 14),
            dlStack.trailingAnchor.constraint(equalTo: dlCard.trailingAnchor, constant: -14)
        ])
        contentStack.addArrangedSubview(dlCard)
    }

    private func setDownloadSourcesExpanded(_ expanded: Bool, animated: Bool) {
        isDownloadSourcesExpanded = expanded
        dlSummaryLabel.text = expanded ? "点击收起" : "魔搭 ModelScope · 点击展开"
        let apply = {
            self.dlBodyStack.isHidden = !expanded
            self.dlChevronView.transform = expanded ? CGAffineTransform(rotationAngle: .pi * 0.5) : .identity
            self.view.layoutIfNeeded()
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseInOut, .allowUserInteraction], animations: apply)
        } else {
            apply()
        }
    }

    private func buildMaintenanceSection() {
        let opsCard = makeCard()
        let opsHeading = makeSectionLabel("本地导入与维护")

        configureButton(
            importBtn,
            title: "从本地文件夹导入模型",
            symbol: "folder",
            bg: SFDesignTokens.selectionFill,
            fg: SFDesignTokens.brandText,
            height: 44
        ) { [weak self] in
            guard let self = self else { return }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
            picker.delegate = self
            picker.allowsMultipleSelection = false
            self.present(picker, animated: true)
        }

        configureButton(
            verifyBtn,
            title: "校验已安装模型 SHA-256",
            symbol: "checklist",
            bg: .tertiarySystemFill,
            fg: .label,
            height: 42
        ) { [weak self] in
            self?.runIntegrityCheck(for: self?.selectedModelID)
        }

        configureButton(
            redownloadBtn,
            title: "重新下载（校验后覆盖）",
            symbol: "arrow.counterclockwise",
            bg: .tertiarySystemFill,
            fg: .label,
            height: 42
        ) { [weak self] in
            self?.confirmRedownload()
        }

        configureButton(
            releaseBtn,
            title: "释放推理会话内存（保留本地权重）",
            symbol: "cpu",
            bg: .tertiarySystemFill,
            fg: .label,
            height: 42
        ) { [weak self] in
            self?.handleReleaseMemory()
        }

        configureButton(
            deleteBtn,
            title: "删除本地模型权重",
            symbol: "trash",
            bg: SFDesignTokens.accentRose.withAlphaComponent(0.14),
            fg: SFDesignTokens.accentRose,
            height: 44
        ) { [weak self] in
            self?.confirmDelete()
        }

        let releaseHint = UILabel()
        releaseHint.text = "说明：「释放推理会话内存」仅卸载已加载的 ONNX 会话，不会删除本地权重，下次识别时自动按需重载。"
        releaseHint.font = .preferredFont(forTextStyle: .caption2)
        releaseHint.adjustsFontForContentSizeCategory = true
        releaseHint.textColor = .secondaryLabel
        releaseHint.numberOfLines = 0

        let opsStack = UIStackView(arrangedSubviews: [
            opsHeading,
            importBtn,
            verifyBtn,
            redownloadBtn,
            releaseBtn,
            releaseHint,
            deleteBtn
        ])
        opsStack.axis = .vertical
        opsStack.spacing = 8
        opsStack.translatesAutoresizingMaskIntoConstraints = false
        opsCard.addSubview(opsStack)
        pin(opsStack, to: opsCard, inset: 14)
        contentStack.addArrangedSubview(opsCard)
    }

    private func buildPaddleVLExperimentalSection() {
        let vlCard = makeCard()
        let vlTop = UIStackView()
        vlTop.alignment = .center
        vlTop.spacing = 8

        let vlIcon = SFDesignTokens.makeIconBadge(symbol: "exclamationmark.triangle", tint: SFDesignTokens.accentAmber, size: 30)
        let vlHeading = makeSectionLabel("实验模型：\(PaddleVlModelSpec.displayName)")
        vlHeading.font = .preferredFont(forTextStyle: .subheadline)
        vlHeading.textColor = .label
        let expBadge = makePillLabel(
            text: "未接入本地推理",
            bg: SFDesignTokens.accentAmber.withAlphaComponent(0.15),
            fg: SFDesignTokens.accentAmber
        )
        vlTop.addArrangedSubview(vlIcon)
        vlTop.addArrangedSubview(vlHeading)
        vlTop.addArrangedSubview(UIView())
        vlTop.addArrangedSubview(expBadge)

        let vlDesc = UILabel()
        vlDesc.numberOfLines = 0
        vlDesc.font = .preferredFont(forTextStyle: .caption1)
        vlDesc.adjustsFontForContentSizeCategory = true
        vlDesc.textColor = .secondaryLabel
        vlDesc.text = "\(PaddleVlModelSpec.statusNote)\n当前版本尚未接入 PaddleOCR-VL 本地推理运行时，此处仅保留规格说明与镜像地址。"

        let q8Label = UILabel()
        q8Label.text = "规格偏好：Q8 高精度量化档"
        q8Label.font = .preferredFont(forTextStyle: .subheadline)
        q8Label.adjustsFontForContentSizeCategory = true
        q8Label.numberOfLines = 0
        let q8Switch = UISwitch()
        q8Switch.onTintColor = SFDesignTokens.switchTint
        q8Switch.accessibilityLabel = "使用 Q8 模型规格"
        q8Switch.isOn = PaddleVlModelSpec.useQ8
        tierSwitch = q8Switch
        q8Switch.addAction(UIAction { [weak self, weak vlDesc, weak q8Switch] _ in
            guard let q8Switch else { return }
            self?.tierControl?.selectedSegmentIndex = q8Switch.isOn ? 1 : 0
            PaddleVlModelSpec.useQ8 = q8Switch.isOn
            vlDesc?.text = "\(PaddleVlModelSpec.statusNote)\n当前版本尚未接入 PaddleOCR-VL 本地推理运行时，此处仅保留规格说明与镜像地址。"
        }, for: .valueChanged)
        let q8Row = UIStackView(arrangedSubviews: [q8Label, UIView(), q8Switch])
        q8Row.alignment = .center

        let copyVlURLBtn = SFDesignTokens.button()
        configureButton(
            copyVlURLBtn,
            title: "复制 HF-Mirror 镜像地址",
            symbol: "doc.on.clipboard",
            bg: SFDesignTokens.selectionFill,
            fg: SFDesignTokens.brandText,
            height: 44
        ) { [weak self] in
            UIPasteboard.general.string = PaddleVlModelSpec.defaultMirrorURL
            self?.showAlert(title: "已复制", message: PaddleVlModelSpec.defaultMirrorURL)
        }
        copyVlURLBtn.accessibilityLabel = "复制 PaddleOCR-VL 镜像地址"

        let vlStack = UIStackView(arrangedSubviews: [vlTop, vlDesc, q8Row, copyVlURLBtn])
        vlStack.axis = .vertical
        vlStack.spacing = 9
        vlStack.translatesAutoresizingMaskIntoConstraints = false
        vlCard.addSubview(vlStack)
        pin(vlStack, to: vlCard, inset: 14)
        contentStack.addArrangedSubview(vlCard)
    }

    private func buildSpecsFooterSection() {
        let specCard = makeCard()
        let specHeading = makeSectionLabel("当前管理模型技术规格（真实校验值）")
        specLabel.numberOfLines = 0
        specLabel.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .monospacedSystemFont(ofSize: 11, weight: .regular))
        specLabel.adjustsFontForContentSizeCategory = true
        specLabel.textColor = .secondaryLabel
        let specStack = UIStackView(arrangedSubviews: [specHeading, specLabel])
        specStack.axis = .vertical
        specStack.spacing = 6
        specStack.translatesAutoresizingMaskIntoConstraints = false
        specCard.addSubview(specStack)
        pin(specStack, to: specCard, inset: 14)
        contentStack.addArrangedSubview(specCard)
    }

    // MARK: - Responsive Layout

    private func updateComparisonLayoutAxis() {
        let availableWidth = max(0, scroll.bounds.width - 32)
        let shouldSideBySide = availableWidth >= Self.sideBySideWidthThreshold
            && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let nextAxis: NSLayoutConstraint.Axis = shouldSideBySide ? .horizontal : .vertical
        if comparisonStack.axis != nextAxis {
            comparisonStack.axis = nextAxis
            comparisonStack.distribution = shouldSideBySide ? .fillEqually : .fill
        }
    }

    private func scrollToDownloadSources() {
        setDownloadSourcesExpanded(true, animated: false)
        let firstSource = hfMirrorBtn.isHidden ? modelScopeBtn : hfMirrorBtn
        let target = firstSource.convert(firstSource.bounds, to: scroll)
        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        let y = max(-scroll.adjustedContentInset.top, min(target.minY - 48, bottom))
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: !UIAccessibility.isReduceMotionEnabled)
        UIAccessibility.post(notification: .layoutChanged, argument: firstSource)
    }

    // MARK: - Model Focus & Verified Switching

    private func focusModelForManagement(_ modelID: FormulaModelID) {
        guard activeOperationModelID == nil else {
            showAlert(title: "任务进行中", message: "请先暂停或等待当前模型操作完成。")
            return
        }
        // A paused download's controls belong to the previously focused store.
        if selectedModelID != modelID { progressCard.isHidden = true }
        selectedModelID = modelID
        refreshUI()
    }

    private func handleCardPrimaryAction(for modelID: FormulaModelID) {
        guard activeOperationModelID == nil else {
            showAlert(title: "任务进行中", message: "请先暂停或等待当前模型操作完成。")
            return
        }
        focusModelForManagement(modelID)
        if service.selectedModel == modelID && service.store(for: modelID).hasInstalledFiles {
            scrollToDownloadSources()
            return
        }
        let targetStore = service.store(for: modelID)
        if !targetStore.hasInstalledFiles || targetStore.readMetadata() == nil {
            if targetStore.partialDownloadedBytes() > 0 {
                startDownload(lastDownloadSources[modelID] ?? modelID.defaultSource)
            } else {
                scrollToDownloadSources()
            }
            return
        }
        verifyAndSwitchActiveModel(to: modelID)
    }

    private func verifyAndSwitchActiveModel(to targetModel: FormulaModelID) {
        guard activeOperationModelID == nil else {
            showAlert(title: "任务进行中", message: "请先等待当前下载或校验任务完成。")
            return
        }
        let previousModel = service.selectedModel
        let targetStore = service.store(for: targetModel)

        activeOperationModelID = targetModel
        transientStates[targetModel] = .verifying(targetModel.displayName)
        progressCard.isHidden = false
        progressView.progress = 0
        progressPhaseLabel.text = "切换前校验完整性 · \(targetModel.displayName)"
        progressDetailLabel.text = "正在流式校验 SHA-256 与词表…"
        setInteractiveControlsEnabled(false)
        refreshUI()

        targetStore.verifyInstalledModel(
            progress: { [weak self] p in
                self?.renderProgress(p, modelID: targetModel)
            },
            completion: { [weak self] result in
                guard let self = self else { return }
                self.activeOperationModelID = nil
                self.setInteractiveControlsEnabled(true)
                self.progressCard.isHidden = true
                if case .failure(let error) = result, case FormulaModelError.cancelled = error {
                    self.transientStates[targetModel] = nil
                    self.refreshUI()
                    return
                }
                switch result {
                case .success:
                    self.transientStates[targetModel] = nil
                    self.selectedModelID = targetModel
                    self.service.selectedModel = targetModel
                    self.onModelChanged?()
                    self.refreshUI()
                    self.pollSessionResidency()
                case .failure(let err):
                    // Keep previous working model active on verification failure!
                    self.transientStates[targetModel] = .error("校验失败：\(err.localizedDescription)")
                    self.refreshUI()
                    self.showAlert(
                        title: "校验失败，已保留原模型",
                        message: "\(targetModel.displayName) 完整性校验未通过：\(err.localizedDescription)\n\n已继续保留当前可用模型「\(previousModel.displayName)」。建议重新下载或重新导入该模型。"
                    )
                }
            }
        )
    }

    // MARK: - Download / Import / Verify / Release / Delete

    private func startCustomMirrorDownload() {
        view.endEditing(true)
        let raw = mirrorField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: raw), FormulaModelSpec.isAllowedDownloadURL(url) else {
            showAlert(
                title: "地址无效",
                message: "请输入有效的 HTTPS 地址，或局域网 HTTP 地址（localhost / *.local / 10.* / 172.16-31.* / 192.168.*）。"
            )
            return
        }
        UserDefaults.standard.set(raw, forKey: Self.customMirrorDefaultsKey)
        startDownload(.customMirror(url))
    }

    private func startDownload(_ source: FormulaModelSource) {
        guard activeOperationModelID == nil else {
            showAlert(title: "任务进行中", message: "请先等待或暂停当前操作。")
            return
        }
        let targetModel = selectedModelID
        if targetModel == .paddleOCRVL09B && !PaddleVlOcrEngine.isRuntimeLinked {
            let sizeText = Self.formatBytes(targetModel.totalExpectedBytes)
            let dialog = SFGlassDialog(
                title: "仅预下载权重",
                message: "\(PaddleVlOcrEngine.runtimeUnavailableMessage)\n\n当前档位约 \(sizeText)，确认现在预下载并校验吗？",
                preferredStyle: .alert
            )
            dialog.addAction(SFDialogAction(title: "取消", style: .cancel))
            dialog.addAction(SFDialogAction(title: "仍要预下载", style: .default) { [weak self] _ in
                self?.performDownload(source, targetModel: targetModel)
            })
            present(dialog, animated: true)
            return
        }
        performDownload(source, targetModel: targetModel)
    }

    private func performDownload(_ source: FormulaModelSource, targetModel: FormulaModelID) {
        let targetStore = service.store(for: targetModel)
        isFileDownload = true
        lastDownloadSources[targetModel] = source
        activeOperationModelID = targetModel
        transientStates[targetModel] = .downloading(fileName: targetModel.onnxFile.fileName, fraction: 0)
        releasedModels.remove(targetModel)

        progressCard.isHidden = false
        progressView.progress = 0
        progressPhaseLabel.text = "正在连接 \(source.displayName)…"
        progressDetailLabel.text = "\(targetModel.displayName) · 正在准备断点续传"
        pauseResumeBtn.setTitle(" 暂停", for: .normal)
        pauseResumeBtn.setImage(UIImage(systemName: "pause.fill"), for: .normal)
        setInteractiveControlsEnabled(false)
        refreshUI()

        targetStore.startDownload(
            source: source,
            progress: { [weak self] p in
                self?.renderProgress(p, modelID: targetModel)
            },
            completion: { [weak self] result in
                guard let self = self else { return }
                self.activeOperationModelID = nil
                self.setInteractiveControlsEnabled(true)
                switch result {
                case .success(let meta):
                    self.transientStates[targetModel] = nil
                    self.progressCard.isHidden = true
                    self.onModelChanged?()
                    self.refreshUI()
                    self.pollSessionResidency()
                    self.showAlert(
                        title: "安装成功",
                        message: "\(targetModel.displayName) 已通过 SHA-256 校验并原子安装（\(Self.formatBytes(meta.totalSizeBytes))）。"
                    )
                case .failure(let err):
                    if case FormulaModelError.paused = err {
                        self.transientStates[targetModel] = nil
                        self.progressPhaseLabel.text = "已暂停（保留已下载缓存，可断点续传）"
                        self.pauseResumeBtn.setTitle(" 继续下载", for: .normal)
                        self.pauseResumeBtn.setImage(UIImage(systemName: "play.fill"), for: .normal)
                    } else if case FormulaModelError.cancelled = err {
                        self.transientStates[targetModel] = nil
                        self.progressCard.isHidden = true
                    } else {
                        self.transientStates[targetModel] = .error(err.localizedDescription)
                        self.progressPhaseLabel.text = "下载未完成"
                        self.progressDetailLabel.text = err.localizedDescription
                        self.pauseResumeBtn.setTitle(" 重试", for: .normal)
                        self.pauseResumeBtn.setImage(UIImage(systemName: "arrow.counterclockwise"), for: .normal)
                    }
                    self.refreshUI()
                }
            }
        )
    }

    private func handlePauseResume() {
        let targetModel = activeOperationModelID ?? selectedModelID
        let targetStore = service.store(for: targetModel)
        if targetStore.isDownloading {
            targetStore.pauseDownload()
        } else {
            let source = lastDownloadSources[targetModel] ?? targetModel.defaultSource
            selectedModelID = targetModel
            startDownload(source)
        }
    }

    private func handleCancelDownload() {
        let targetModel = activeOperationModelID ?? selectedModelID
        let targetStore = service.store(for: targetModel)
        targetStore.cancelDownload(deletePartial: isFileDownload || activeOperationModelID == nil)
        if activeOperationModelID != nil {
            progressPhaseLabel.text = "正在取消，等待当前操作结束…"
            cancelBtn.isEnabled = false
            pauseResumeBtn.isEnabled = false
            return
        }
        activeOperationModelID = nil
        transientStates[targetModel] = nil
        progressCard.isHidden = true
        setInteractiveControlsEnabled(true)
        refreshUI()
    }

    private func confirmRedownload() {
        let targetModel = selectedModelID
        let source = lastDownloadSources[targetModel] ?? targetModel.defaultSource
        let dialog = SFGlassDialog(
            title: "重新下载模型？",
            message: "将从「\(source.displayName)」重新下载 \(targetModel.displayName)（约 \(Self.formatBytes(targetModel.totalExpectedBytes))），校验 SHA-256 通过后才原子替换当前文件。",
            preferredStyle: .alert
        )
        dialog.addAction(SFDialogAction(title: "取消", style: .cancel))
        dialog.addAction(SFDialogAction(title: "开始下载", style: .default) { [weak self] _ in
            self?.startDownload(source)
        })
        present(dialog, animated: true)
    }

    private func runIntegrityCheck(for modelID: FormulaModelID?) {
        let targetModel = modelID ?? selectedModelID
        guard activeOperationModelID == nil else {
            showAlert(title: "任务进行中", message: "请先等待当前操作完成。")
            return
        }
        let targetStore = service.store(for: targetModel)
        activeOperationModelID = targetModel
        transientStates[targetModel] = .verifying(targetModel.displayName)
        progressCard.isHidden = false
        progressView.progress = 0
        progressPhaseLabel.text = "正在流式校验 SHA-256 · \(targetModel.displayName)"
        progressDetailLabel.text = ""
        setInteractiveControlsEnabled(false)
        refreshUI()

        targetStore.verifyInstalledModel(
            progress: { [weak self] p in
                self?.renderProgress(p, modelID: targetModel)
            },
            completion: { [weak self] result in
                guard let self = self else { return }
                self.activeOperationModelID = nil
                self.setInteractiveControlsEnabled(true)
                self.progressCard.isHidden = true
                if case .failure(let error) = result, case FormulaModelError.cancelled = error {
                    self.transientStates[targetModel] = nil
                    self.refreshUI()
                    return
                }
                switch result {
                case .success(let meta):
                    self.transientStates[targetModel] = nil
                    let tag = meta.isOfficialDigestVerified ? "官方 SHA-256 匹配" : "自定义权重元数据一致"
                    self.showAlert(title: "校验通过", message: "\(targetModel.displayName)：\(tag)，词表可正常解析。")
                case .failure(let err):
                    self.transientStates[targetModel] = .error(err.localizedDescription)
                    self.showAlert(title: "校验失败", message: "\(err.localizedDescription)\n建议删除后重新下载或重新导入。")
                }
                self.refreshUI()
                self.pollSessionResidency()
            }
        )
    }

    private func handleReleaseMemory() {
        let installedModels = FormulaModelID.allCases.filter { service.store(for: $0).hasInstalledFiles }
        service.releaseMemory()
        ppSessionLoadedSnapshot = false
        for id in installedModels {
            releasedModels.insert(id)
        }
        refreshUI()
        showAlert(
            title: "已释放内存",
            message: "ONNX 推理会话已安全卸载。本地权重文件未被删除，下次执行公式识别时将按需重新加载。"
        )
    }

    private func confirmDelete() {
        let targetModel = selectedModelID
        let targetStore = service.store(for: targetModel)
        let isActive = (service.selectedModel == targetModel)
        let activeNote = isActive ? "\n\n当前它是首选模型；删除后识别将自动使用另一已安装模型，或降级回 Apple Vision。" : ""
        let alert = SFGlassDialog(
            title: "删除 \(targetModel.displayName)？",
            message: "将卸载内存会话并删除已安装权重与未完成缓存（此操作不可撤销）。\(activeNote)",
            preferredStyle: .alert
        )
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "确认删除", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            self.activeOperationModelID = targetModel
            self.progressCard.isHidden = true
            self.setInteractiveControlsEnabled(false)
            targetStore.deleteModel { [weak self] result in
                guard let self = self else { return }
                self.activeOperationModelID = nil
                self.setInteractiveControlsEnabled(true)
                self.refreshUI()
                switch result {
                case .success:
                    self.transientStates[targetModel] = nil
                    self.releasedModels.remove(targetModel)
                    if targetModel == .ppFormulaNetPlusM {
                        self.ppSessionLoadedSnapshot = false
                    }
                    self.onModelChanged?()
                    self.refreshUI()
                case .failure(let error):
                    self.showAlert(title: "删除失败", message: error.localizedDescription)
                }
            }
        })
        present(alert, animated: true)
    }

    // MARK: - UIDocumentPickerDelegate (Local Folder Import)

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let folderURL = urls.first else { return }
        let targetModel = selectedModelID
        let targetStore = service.store(for: targetModel)
        activeOperationModelID = targetModel
        transientStates[targetModel] = .verifying(folderURL.lastPathComponent)
        releasedModels.remove(targetModel)

        progressCard.isHidden = false
        progressView.progress = 0
        progressPhaseLabel.text = "正在从本地文件夹导入 · \(targetModel.displayName)"
        progressDetailLabel.text = folderURL.lastPathComponent
        setInteractiveControlsEnabled(false)
        refreshUI()

        targetStore.importFromFolder(
            url: folderURL,
            progress: { [weak self] p in
                self?.renderProgress(p, modelID: targetModel)
            },
            completion: { [weak self] result in
                guard let self = self else { return }
                self.activeOperationModelID = nil
                self.setInteractiveControlsEnabled(true)
                self.progressCard.isHidden = true
                if case .failure(let error) = result, case FormulaModelError.cancelled = error {
                    self.transientStates[targetModel] = nil
                    self.refreshUI()
                    return
                }
                switch result {
                case .success(let meta):
                    self.transientStates[targetModel] = nil
                    self.onModelChanged?()
                    self.refreshUI()
                    self.pollSessionResidency()
                    let verifyNote = meta.isOfficialDigestVerified
                        ? "已匹配官方 SHA-256 哈希。"
                        : "注意：文件哈希与官方发布版本不同，已作为自定义权重安装。"
                    self.showAlert(title: "导入完成", message: "\(Self.formatBytes(meta.totalSizeBytes)) · \(verifyNote)")
                case .failure(let err):
                    self.transientStates[targetModel] = .error(err.localizedDescription)
                    self.showAlert(title: "导入失败", message: err.localizedDescription)
                    self.refreshUI()
                }
            }
        )
    }

    // MARK: - Progress & State Refresh

    private func renderProgress(_ p: FormulaDownloadProgress, modelID: FormulaModelID) {
        guard activeOperationModelID == modelID, cancelBtn.isEnabled else { return }
        if case .installing = p.phase {
            pauseResumeBtn.isEnabled = false
            cancelBtn.isEnabled = false
        }
        progressCard.isHidden = false
        progressView.progress = Float(p.fractionCompleted)
        let hostSuffix = p.sourceHost.map { " · \($0)" } ?? ""
        progressPhaseLabel.text = "\(p.phase.rawValue)\(hostSuffix)"
        let pct = Int((p.fractionCompleted * 100).rounded())
        var stats = "\(Self.formatBytes(p.bytesCompleted)) / \(Self.formatBytes(p.bytesTotal)) (\(pct)%)"
        if p.bytesPerSecond > 1024 {
            stats += " · \(Self.formatBytes(Int64(p.bytesPerSecond)))/s"
            if let eta = Self.formatETA(remainingBytes: max(0, p.bytesTotal - p.bytesCompleted), bytesPerSecond: p.bytesPerSecond) {
                stats += " · 剩余 \(eta)"
            }
        }
        progressDetailLabel.text = "\(p.fileName)\n\(stats)"

        switch p.phase {
        case .verifying, .installing, .importing:
            transientStates[modelID] = .verifying(p.fileName)
        case .preparing, .downloadingModel, .downloadingDecoder, .downloadingTokenizer:
            transientStates[modelID] = .downloading(fileName: p.fileName, fraction: p.fractionCompleted)
        }
        updateComparisonCards()
    }

    private func pollSessionResidency() {
        service.formulaEngine.isSessionLoaded { [weak self] loaded in
            guard let self = self else { return }
            self.ppSessionLoadedSnapshot = loaded
            if loaded {
                self.releasedModels.remove(.ppFormulaNetPlusM)
            }
            if Pix2TextMFR15Engine.isAnySessionLoaded {
                self.releasedModels.remove(.pix2textMFR15)
            }
            if PaddleVlOcrEngine.isAnySessionLoaded {
                self.releasedModels.remove(.paddleOCRVL09B)
            }
            self.updateComparisonCards()
        }
    }

    private func lifecycleState(for modelID: FormulaModelID) -> ModelLifecycleState {
        if let transient = transientStates[modelID] {
            return transient
        }
        let s = service.store(for: modelID)
        let partial = s.partialDownloadedBytes()
        if let meta = s.readMetadata(), s.hasInstalledFiles {
            let isResident: Bool
            switch modelID {
            case .ppFormulaNetPlusM: isResident = ppSessionLoadedSnapshot
            case .pix2textMFR15: isResident = Pix2TextMFR15Engine.isAnySessionLoaded
            case .paddleOCRVL09B: isResident = PaddleVlOcrEngine.isAnySessionLoaded
            }
            if isResident { return .readyResident }
            if releasedModels.contains(modelID) { return .released }
            return .readyIdle(officialVerified: meta.isOfficialDigestVerified)
        }
        if partial > 0 {
            return .resumable(partial)
        }
        return .notInstalled
    }

    private func refreshUI() {
        updateComparisonCards()
        refreshLowerSection()
        refreshCardBorders()
    }

    private func updateComparisonCards() {
        let activeID = service.selectedModel
        let busy = (activeOperationModelID != nil)

        for modelID in Self.comparisonOrder {
            guard let card = comparisonCards[modelID] else { continue }
            let s = service.store(for: modelID)
            let meta = s.readMetadata()
            let installed = (meta != nil && s.hasInstalledFiles)
            let partial = s.partialDownloadedBytes()
            let state = lifecycleState(for: modelID)
            let isActive = (modelID == activeID)
            let isFocused = (modelID == selectedModelID)

            card.activeBadge.isHidden = !isActive
            card.roleBadge.isHidden = isActive && modelID != .pix2textMFR15

            card.residencyDot.backgroundColor = state.tintColor
            card.residencyBadge.text = state.badgeText
            card.residencyBadge.textColor = state.textColor
            if let pill = card.residencyDot.superview?.superview {
                pill.backgroundColor = state.backgroundColor
            }
            card.residencyDetailLabel.text = state.detailHint
            card.residencyDetailLabel.isHidden = (state.detailHint == nil)

            if modelID == .paddleOCRVL09B {
                card.summaryLabel.text = PaddleVlModelSpec.statusNote
            }

            // Real file count & expected size from FormulaModelSpec / Pix2TextModelSpec
            card.filesValueLabel.text = "\(modelID.allFiles.count) 个文件 · \(Self.formatBytes(modelID.totalExpectedBytes))"

            // Real disk usage from FormulaModelStore
            if let meta, installed {
                if partial > 0 {
                    card.diskValueLabel.text = "\(Self.formatBytes(meta.totalSizeBytes))（另缓存 \(Self.formatBytes(partial))）"
                } else {
                    card.diskValueLabel.text = Self.formatBytes(meta.totalSizeBytes)
                }
            } else if partial > 0 {
                card.diskValueLabel.text = "缓存 \(Self.formatBytes(partial)) / \(Self.formatBytes(modelID.totalExpectedBytes))"
            } else {
                card.diskValueLabel.text = "0 B（未安装）"
            }

            // Real SHA-256 status
            if case .error = state {
                card.digestValueLabel.text = "校验异常"
                card.digestValueLabel.textColor = SFDesignTokens.accentRose
            } else if let meta, installed {
                if meta.isOfficialDigestVerified {
                    card.digestValueLabel.text = "官方 SHA-256 已匹配"
                    card.digestValueLabel.textColor = SFDesignTokens.brandText
                } else {
                    card.digestValueLabel.text = "自定义权重（非官方哈希）"
                    card.digestValueLabel.textColor = SFDesignTokens.accentAmber
                }
            } else {
                card.digestValueLabel.text = "未安装"
                card.digestValueLabel.textColor = .secondaryLabel
            }

            // Source info
            if let meta, installed {
                card.sourceValueLabel.text = meta.sourceLabel
            } else {
                card.sourceValueLabel.text = modelID.hasModelScopeSource
                    ? "ModelScope / HF-Mirror / HF"
                    : "HF-Mirror / Hugging Face"
            }

            card.managingLabel.isHidden = !isFocused

            // Action button state
            card.actionBtn.isEnabled = !busy
            if isActive && installed {
                card.actionBtn.setTitle("✓ 当前首选模型", for: .normal)
                card.actionBtn.backgroundColor = SFDesignTokens.selectionFill
                card.actionBtn.setTitleColor(SFDesignTokens.brandText, for: .normal)
            } else if installed {
                card.actionBtn.setTitle("校验并设为首选", for: .normal)
                card.actionBtn.backgroundColor = SFDesignTokens.actionFill
                card.actionBtn.setTitleColor(SFDesignTokens.onActionFill, for: .normal)
            } else {
                card.actionBtn.setTitle(partial > 0 ? "继续下载" : "下载 / 导入", for: .normal)
                card.actionBtn.backgroundColor = UIColor.tertiarySystemFill
                card.actionBtn.setTitleColor(.label, for: .normal)
            }
        }
    }

    private func refreshCardBorders() {
        let activeID = service.selectedModel
        for modelID in Self.comparisonOrder {
            guard let card = comparisonCards[modelID] else { continue }
            let isActive = (modelID == activeID)
            let isFocused = (modelID == selectedModelID)
            if isActive {
                card.container.layer.borderWidth = 1.8
                card.container.layer.borderColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).cgColor
            } else if isFocused {
                card.container.layer.borderWidth = 1.2
                card.container.layer.borderColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).withAlphaComponent(0.45).cgColor
            } else {
                card.container.layer.borderWidth = 0.5
                card.container.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.35).cgColor
            }
        }
    }

    private func refreshLowerSection() {
        let model = selectedModelID
        let meta = store.readMetadata()
        let installed = (meta != nil && store.hasInstalledFiles)
        let partial = store.partialDownloadedBytes()

        manageHeadingLabel.text = "管理模型：\(model.displayName)"

        if let meta, installed {
            let dateStr = ISO8601DateFormatter().string(from: meta.installedAt).prefix(10)
            let activeTag = (service.selectedModel == model) ? "当前首选模型" : "已安装备用模型"
            manageSubtitleLabel.text = "\(activeTag) · 来源：\(meta.sourceLabel) · 大小：\(Self.formatBytes(meta.totalSizeBytes)) · 安装日期：\(dateStr)\n未打入 .ipa，已排除 iCloud 备份。"
            let decLine = meta.decoderSHA256.map { "\nDecoder SHA-256: \($0.prefix(20))…" } ?? ""
            manageDigestLabel.text = "ONNX SHA-256: \(meta.onnxSHA256.prefix(20))…\(decLine)\n词表: \(meta.tokenizerFileName) (\(meta.tokenizerSHA256.prefix(12))…)"
        } else if partial > 0 {
            manageSubtitleLabel.text = "已缓存未完成分片 \(Self.formatBytes(partial)) / 约 \(Self.formatBytes(model.totalExpectedBytes))。点击下载将自动断点续传。"
            manageDigestLabel.text = "当前识别将自动使用已安装的另一模型或降级回 Apple Vision。"
        } else {
            manageSubtitleLabel.text = "未安装 \(model.displayName)。零内置权重，可按需下载或从本地文件夹导入。"
            manageDigestLabel.text = "当前识别将自动使用已安装的另一模型或降级回 Apple Vision。"
        }

        // Source button priority
        modelScopeBtn.isHidden = !model.hasModelScopeSource
        if model.hasModelScopeSource {
            modelScopeBtn.setTitle("从 ModelScope 主源下载（约 \(Self.formatBytes(model.totalExpectedBytes))）", for: .normal)
            modelScopeBtn.backgroundColor = SFDesignTokens.actionFill
            modelScopeBtn.setTitleColor(SFDesignTokens.onActionFill, for: .normal)
            hfMirrorBtn.setTitle("从 HF-Mirror 国内镜像下载", for: .normal)
            hfMirrorBtn.backgroundColor = SFDesignTokens.selectionFill
            hfMirrorBtn.setTitleColor(SFDesignTokens.brandText, for: .normal)
            huggingFaceBtn.setTitle("从 Hugging Face 官方下载", for: .normal)
            huggingFaceBtn.backgroundColor = .tertiarySystemFill
            huggingFaceBtn.setTitleColor(.label, for: .normal)
        } else {
            hfMirrorBtn.setTitle("从 HF-Mirror 国内镜像下载（约 \(Self.formatBytes(model.totalExpectedBytes))）", for: .normal)
            hfMirrorBtn.backgroundColor = SFDesignTokens.actionFill
            hfMirrorBtn.setTitleColor(SFDesignTokens.onActionFill, for: .normal)
            huggingFaceBtn.setTitle("从 Hugging Face 官方下载", for: .normal)
            huggingFaceBtn.backgroundColor = SFDesignTokens.selectionFill
            huggingFaceBtn.setTitleColor(SFDesignTokens.brandText, for: .normal)
        }

        let busy = (activeOperationModelID != nil)
        verifyBtn.isEnabled = !busy && installed
        redownloadBtn.isEnabled = !busy && (installed || partial > 0 || transientStates[model] != nil)
        releaseBtn.isEnabled = !busy && (FormulaModelID.allCases.contains { service.store(for: $0).hasInstalledFiles })
        deleteBtn.isEnabled = !busy && (installed || partial > 0)

        // Technical specs footer (sourced strictly from verified model specifications)
        switch model {
        case .ppFormulaNetPlusM:
            specLabel.text = """
            仓库：\(FormulaModelSpec.repositoryID)
            模型：\(FormulaModelSpec.onnxFile.repoRelativePath)（\(Self.formatBytes(FormulaModelSpec.onnxFile.expectedSize))）
            词表：\(FormulaModelSpec.configFile.repoRelativePath)（\(Self.formatBytes(FormulaModelSpec.configFile.expectedSize))）
            输入：\(FormulaModelSpec.inputTensorName) FLOAT [batch, 1, 384, 384]
            输出：\(FormulaModelSpec.outputTensorName) INT64 [batch, length]
            ORT ：v\(PPFormulaNetEngine.runtimeVersion)（最低要求 \(FormulaModelSpec.minimumONNXRuntimeVersion)）
            存储：Application Support/SampiFolioModels/\(model.rawValue)（排除 iCloud 备份）
            模型 SHA-256：\(FormulaModelSpec.onnxFile.expectedSHA256.prefix(24))…
            词表 SHA-256：\(FormulaModelSpec.configFile.expectedSHA256.prefix(24))…
            """
        case .pix2textMFR15:
            specLabel.text = """
            仓库：\(Pix2TextModelSpec.repositoryID)
            编码器：\(Pix2TextModelSpec.encoderFile.fileName)（\(Self.formatBytes(Pix2TextModelSpec.encoderFile.expectedSize))）
            解码器：\(Pix2TextModelSpec.decoderFile.fileName)（\(Self.formatBytes(Pix2TextModelSpec.decoderFile.expectedSize))）
            词表：\(Pix2TextModelSpec.tokenizerFile.fileName)（\(Self.formatBytes(Pix2TextModelSpec.tokenizerFile.expectedSize))）
            输入：\(Pix2TextModelSpec.encoderInputName) FLOAT [1, 3, 384, 384]
            解码：\(Pix2TextModelSpec.decoderLayers) 层 KV Cache（use_cache_branch BOOL [1]，EOS=\(Pix2TextModelSpec.eosTokenID)）
            ORT ：v\(PPFormulaNetEngine.runtimeVersion)（最低要求 \(Pix2TextModelSpec.minimumONNXRuntimeVersion)）
            存储：Application Support/SampiFolioModels/\(model.rawValue)（排除 iCloud 备份）
            编码 SHA-256：\(Pix2TextModelSpec.encoderFile.expectedSHA256.prefix(24))…
            解码 SHA-256：\(Pix2TextModelSpec.decoderFile.expectedSHA256.prefix(24))…
            词表 SHA-256：\(Pix2TextModelSpec.tokenizerFile.expectedSHA256.prefix(24))…
            """
        case .paddleOCRVL09B:
            let runtimeNote = PaddleVlOcrEngine.isRuntimeLinked
                ? "本地推理：已链接 llama.cpp mtmd/Metal。"
                : "本地推理：未链接 llama.cpp（仅预下载权重，识别回退 Apple Vision）。"
            specLabel.text = """
            仓库：\(PaddleVlModelSpec.repositoryID)
            主权重：\(PaddleVlModelSpec.mainGGUFFile.fileName)（\(Self.formatBytes(PaddleVlModelSpec.mainGGUFFile.expectedSize))）
            视觉投影：\(PaddleVlModelSpec.mmprojFile.fileName)（\(Self.formatBytes(PaddleVlModelSpec.mmprojFile.expectedSize))）
            档位：\(PaddleVlModelSpec.useQ8 ? "Q8_0（约 1.29 GB）" : "Q4_K_M（约 856 MB）")
            主权重 SHA-256：\(PaddleVlModelSpec.mainGGUFFile.expectedSHA256.prefix(24))…
            投影 SHA-256：\(PaddleVlModelSpec.mmprojFile.expectedSHA256.prefix(24))…
            存储：Application Support/SampiFolioModels/\(model.rawValue)（排除 iCloud 备份）
            \(runtimeNote)
            """
        }
    }

    private func setInteractiveControlsEnabled(_ enabled: Bool) {
        if enabled { isFileDownload = false }
        pauseResumeBtn.isHidden = !enabled && !isFileDownload
        tierControl?.isEnabled = enabled
        tierSwitch?.isEnabled = enabled
        if enabled {
            pauseResumeBtn.isEnabled = true
            cancelBtn.isEnabled = true
        }
        modelScopeBtn.isEnabled = enabled
        hfMirrorBtn.isEnabled = enabled
        huggingFaceBtn.isEnabled = enabled
        customDownloadBtn.isEnabled = enabled
        importBtn.isEnabled = enabled
        verifyBtn.isEnabled = enabled && store.hasInstalledFiles
        redownloadBtn.isEnabled = enabled
        releaseBtn.isEnabled = enabled
        deleteBtn.isEnabled = enabled
        for card in comparisonCards.values {
            card.actionBtn.isEnabled = enabled
        }
    }

    // MARK: - View Helpers

    private func makeCard() -> UIView {
        let v = UIView()
        styleCard(v)
        return v
    }

    private func styleCard(_ v: UIView) {
        SFDesignTokens.styleContentSurface(v)
    }

    private func makeSectionTitle(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .preferredFont(forTextStyle: .headline)
        l.adjustsFontForContentSizeCategory = true
        l.numberOfLines = 0
        l.textColor = .label
        return l
    }

    private func makeSectionLabel(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .preferredFont(forTextStyle: .subheadline)
        l.adjustsFontForContentSizeCategory = true
        l.numberOfLines = 0
        l.textColor = .secondaryLabel
        return l
    }

    private func makePillLabel(
        text: String,
        bg: UIColor,
        fg: UIColor,
        borderColor: UIColor? = nil
    ) -> UILabel {
        let l = UILabel()
        l.text = "  \(text)  "
        l.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11.5, weight: .semibold))
        l.adjustsFontForContentSizeCategory = true
        l.textColor = fg
        l.backgroundColor = bg
        l.layer.cornerRadius = 9
        l.layer.cornerCurve = .continuous
        l.layer.masksToBounds = true
        if let borderColor {
            l.layer.borderWidth = 0.8
            SFDesignTokens.setBorder(l, color: borderColor, width: l.layer.borderWidth)
        }
        l.setContentHuggingPriority(.required, for: .horizontal)
        l.setContentCompressionResistancePriority(.required, for: .horizontal)
        return l
    }

    private func makeMetricValueLabel() -> UILabel {
        let l = UILabel()
        l.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedDigitSystemFont(ofSize: 12, weight: .medium))
        l.adjustsFontForContentSizeCategory = true
        l.textColor = .label
        l.numberOfLines = 0
        l.textAlignment = .right
        return l
    }

    private func makeMetricRow(title: String, valueLabel: UILabel) -> UIStackView {
        let t = UILabel()
        t.text = title
        t.font = .preferredFont(forTextStyle: .caption1)
        t.adjustsFontForContentSizeCategory = true
        t.textColor = .secondaryLabel
        t.setContentHuggingPriority(.required, for: .horizontal)
        t.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [t, valueLabel])
        row.alignment = .firstBaseline
        row.spacing = 8
        return row
    }

    private func configureButton(
        _ b: UIButton,
        title: String,
        symbol: String? = nil,
        bg: UIColor,
        fg: UIColor,
        height: CGFloat,
        action: @escaping () -> Void
    ) {
        if let symbol {
            b.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline, scale: .small)), for: .normal)
            b.setTitle(" \(title)", for: .normal)
        } else {
            b.setTitle(title, for: .normal)
        }
        b.setTitleColor(fg, for: .normal)
        b.tintColor = fg
        SFDesignTokens.styleActionButton(b)
        b.backgroundColor = bg
        b.layer.cornerRadius = SFDesignTokens.cornerControl
        b.layer.cornerCurve = .continuous
        let minimumHeight = b.heightAnchor.constraint(greaterThanOrEqualToConstant: max(44, height))
        minimumHeight.priority = UILayoutPriority(999)
        minimumHeight.isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private func pin(_ child: UIView, to parent: UIView, inset: CGFloat) {
        let bottom = child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset)
        if parent === progressCard { bottom.priority = UILayoutPriority(999) }
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            bottom,
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset)
        ])
    }

    private func showAlert(title: String, message: String) {
        let alert = SFGlassDialog(title: title, message: message, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "好", style: .default, allowsCommandReturn: true))
        present(alert, animated: true)
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .binary
        return formatter.string(fromByteCount: bytes)
    }

    private static func formatETA(remainingBytes: Int64, bytesPerSecond: Double) -> String? {
        guard remainingBytes > 0, bytesPerSecond > 1024 else { return nil }
        let seconds = Double(remainingBytes) / bytesPerSecond
        guard seconds.isFinite, seconds >= 0, seconds < 36000 else { return nil }
        let totalSec = Int(seconds.rounded(.up))
        if totalSec < 60 { return "约 \(totalSec) 秒" }
        let mins = totalSec / 60
        let secs = totalSec % 60
        if mins < 60 { return "约 \(mins) 分 \(secs) 秒" }
        return "约 \(mins / 60) 小时 \(mins % 60) 分"
    }
}
