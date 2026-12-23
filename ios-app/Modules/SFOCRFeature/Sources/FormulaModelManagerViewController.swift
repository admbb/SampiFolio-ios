import UIKit
import UniformTypeIdentifiers
import SFUIKitDesign

/// Pure UIKit management sheet for downloading, resuming, verifying, importing,
/// releasing memory for, and deleting `PP-FormulaNet_plus-M` ONNX weights.
public final class FormulaModelManagerViewController: UIViewController, UIDocumentPickerDelegate {
    private static let customMirrorDefaultsKey = "sf.ocr.ppformulanet.customMirrorURL"

    private let service: FormulaRecognitionService
    private var selectedModelID: FormulaModelID

    private var store: FormulaModelStore { service.store(for: selectedModelID) }

    public var onModelChanged: (() -> Void)?

    private let modelControl = UISegmentedControl(items: FormulaModelID.allCases.map(\.shortName))
    private let modelSummaryLabel = UILabel()
    private let statusBadge = UILabel()
    private let statusTitleLabel = UILabel()
    private let statusDetailLabel = UILabel()
    private let digestLabel = UILabel()
    private let progressCard = UIView()
    private let progressPhaseLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let progressDetailLabel = UILabel()
    private let pauseResumeBtn = UIButton(type: .system)
    private let cancelBtn = UIButton(type: .system)
    public var opensDownloadSources = false
    private let scroll = UIScrollView()
    private let mirrorField = UITextField()
    private let modelScopeBtn = UIButton(type: .system)
    private let hfMirrorBtn = UIButton(type: .system)
    private let huggingFaceBtn = UIButton(type: .system)
    private let customDownloadBtn = UIButton(type: .system)
    private let importBtn = UIButton(type: .system)
    private let verifyBtn = UIButton(type: .system)
    private let releaseBtn = UIButton(type: .system)
    private let deleteBtn = UIButton(type: .system)
    private let specLabel = UILabel()

    private var lastDownloadSource: FormulaModelSource = .modelScopeWithFallback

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

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard opensDownloadSources else { return }
        opensDownloadSources = false
        let firstSource = modelScopeBtn.isHidden ? hfMirrorBtn : modelScopeBtn
        let target = firstSource.convert(firstSource.bounds, to: scroll)
        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        let y = max(-scroll.adjustedContentInset.top, min(target.minY - 48, bottom))
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: !UIAccessibility.isReduceMotionEnabled)
        UIAccessibility.post(notification: .layoutChanged, argument: firstSource)
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "公式模型管理"
        SFDesignTokens.styleForm(view)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)

        // 0. Model Selector Card
        let selectorCard = makeCard()
        let selHeading = makeSectionLabel("选择本地公式识别模型（零内置权重）")
        if let idx = FormulaModelID.allCases.firstIndex(of: selectedModelID) {
            modelControl.selectedSegmentIndex = idx
        }
        modelControl.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let idx = self.modelControl.selectedSegmentIndex
            guard FormulaModelID.allCases.indices.contains(idx) else { return }
            let next = FormulaModelID.allCases[idx]
            self.selectedModelID = next
            self.service.selectedModel = next
            self.lastDownloadSource = next.defaultSource
            self.onModelChanged?()
            self.refreshUI()
        }, for: .valueChanged)
        modelSummaryLabel.font = .preferredFont(forTextStyle: .footnote)
        modelSummaryLabel.adjustsFontForContentSizeCategory = true
        modelSummaryLabel.textColor = .secondaryLabel
        modelSummaryLabel.numberOfLines = 0
        let selStack = UIStackView(arrangedSubviews: [selHeading, modelControl, modelSummaryLabel])
        selStack.axis = .vertical
        selStack.spacing = 8
        selStack.translatesAutoresizingMaskIntoConstraints = false
        selectorCard.addSubview(selStack)
        pin(selStack, to: selectorCard, inset: 14)
        stack.addArrangedSubview(selectorCard)

        // 1. Status Card
        let statusCard = makeCard()
        let statusTitleRow = UIStackView()
        statusTitleRow.alignment = .center
        statusTitleRow.spacing = 10
        let icon = SFDesignTokens.makeIconBadge(symbol: "cpu", tint: SFDesignTokens.accent, size: 36)
        statusTitleLabel.text = selectedModelID.displayName
        statusTitleLabel.font = .preferredFont(forTextStyle: .headline)
        statusTitleLabel.adjustsFontForContentSizeCategory = true
        statusTitleLabel.numberOfLines = 0
        statusBadge.font = .preferredFont(forTextStyle: .caption1)
        statusBadge.adjustsFontForContentSizeCategory = true
        statusBadge.textAlignment = .center
        statusBadge.layer.cornerRadius = 10
        statusBadge.layer.masksToBounds = true
        statusBadge.setContentHuggingPriority(.required, for: .horizontal)
        statusTitleRow.addArrangedSubview(icon)
        statusTitleRow.addArrangedSubview(statusTitleLabel)
        statusTitleRow.addArrangedSubview(UIView())
        statusTitleRow.addArrangedSubview(statusBadge)

        statusDetailLabel.font = .preferredFont(forTextStyle: .footnote)
        statusDetailLabel.adjustsFontForContentSizeCategory = true
        statusDetailLabel.textColor = .secondaryLabel
        statusDetailLabel.numberOfLines = 0

        digestLabel.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .monospacedSystemFont(ofSize: 11.5, weight: .regular))
        digestLabel.adjustsFontForContentSizeCategory = true
        digestLabel.textColor = .tertiaryLabel
        digestLabel.numberOfLines = 0

        let statusStack = UIStackView(arrangedSubviews: [statusTitleRow, statusDetailLabel, digestLabel])
        statusStack.axis = .vertical
        statusStack.spacing = 8
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusCard.addSubview(statusStack)
        pin(statusStack, to: statusCard, inset: 14)
        stack.addArrangedSubview(statusCard)

        // 2. Progress Card
        styleCard(progressCard)
        progressCard.isHidden = true
        progressPhaseLabel.font = .preferredFont(forTextStyle: .subheadline)
        progressPhaseLabel.adjustsFontForContentSizeCategory = true
        progressDetailLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
        progressDetailLabel.adjustsFontForContentSizeCategory = true
        progressDetailLabel.textColor = .secondaryLabel
        progressDetailLabel.numberOfLines = 0
        progressView.progressTintColor = SFDesignTokens.accent

        configureButton(pauseResumeBtn, title: "暂停", bg: SFDesignTokens.accentAmber.withAlphaComponent(0.16), fg: SFDesignTokens.accentAmber, height: 38) { [weak self] in
            self?.handlePauseResume()
        }
        configureButton(cancelBtn, title: "取消并清理", bg: SFDesignTokens.accentRose.withAlphaComponent(0.14), fg: SFDesignTokens.accentRose, height: 38) { [weak self] in
            self?.store.cancelDownload(deletePartial: true)
            self?.progressCard.isHidden = true
            self?.refreshUI()
        }
        let progBtnRow = SFAdaptiveActionStack(arrangedSubviews: [pauseResumeBtn, cancelBtn])
        progBtnRow.spacing = 8
        progBtnRow.distribution = .fillEqually
        let progStack = UIStackView(arrangedSubviews: [progressPhaseLabel, progressView, progressDetailLabel, progBtnRow])
        progStack.axis = .vertical
        progStack.spacing = 8
        progStack.translatesAutoresizingMaskIntoConstraints = false
        progressCard.addSubview(progStack)
        pin(progStack, to: progressCard, inset: 14)
        stack.addArrangedSubview(progressCard)

        // 3. Download Sources Card
        let dlCard = makeCard()
        let dlHeading = makeSectionLabel("下载模型")
        configureButton(modelScopeBtn, title: "从 ModelScope 主源下载", bg: SFDesignTokens.primaryFill, fg: .white, height: 44) { [weak self] in
            self?.startDownload(.modelScopeWithFallback)
        }
        configureButton(hfMirrorBtn, title: "从 HF-Mirror 国内镜像下载（推荐）", bg: SFDesignTokens.accent.withAlphaComponent(0.14), fg: SFDesignTokens.accent, height: 42) { [weak self] in
            self?.startDownload(.hfMirrorWithFallback)
        }
        configureButton(huggingFaceBtn, title: "从 Hugging Face 官方下载", bg: .tertiarySystemFill, fg: .label, height: 40) { [weak self] in
            self?.startDownload(.huggingFace)
        }

        mirrorField.placeholder = "自定义 HTTPS 镜像（如 https://hf-mirror.com）或局域网 http://192.168.x.x:8080/..."
        SFDesignTokens.styleInput(mirrorField)
        mirrorField.autocapitalizationType = .none
        mirrorField.autocorrectionType = .no
        mirrorField.keyboardType = .URL
        mirrorField.text = UserDefaults.standard.string(forKey: Self.customMirrorDefaultsKey)

        let presetRow = SFAdaptiveActionStack()
        presetRow.minimumHorizontalWidth = 340
        presetRow.axis = .horizontal
        presetRow.spacing = 6
        presetRow.distribution = .fillEqually
        for preset in FormulaModelSpec.presetMirrors {
            let chip = UIButton(type: .system)
            chip.setTitle(preset.label, for: .normal)
            SFDesignTokens.styleActionButton(chip)
            chip.backgroundColor = UIColor.tertiarySystemFill
            chip.setTitleColor(.label, for: .normal)
            chip.layer.cornerRadius = 18
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            chip.addAction(UIAction { [weak self] _ in
                self?.mirrorField.text = preset.url
            }, for: .touchUpInside)
            presetRow.addArrangedSubview(chip)
        }

        configureButton(customDownloadBtn, title: "从自定义镜像 / 局域网下载", bg: .tertiarySystemFill, fg: .label, height: 40) { [weak self] in
            self?.startCustomMirrorDownload()
        }

        let dlStack = UIStackView(arrangedSubviews: [dlHeading, modelScopeBtn, hfMirrorBtn, huggingFaceBtn, mirrorField, presetRow, customDownloadBtn])
        dlStack.axis = .vertical
        dlStack.spacing = 10
        dlStack.translatesAutoresizingMaskIntoConstraints = false
        dlCard.addSubview(dlStack)
        pin(dlStack, to: dlCard, inset: 14)
        stack.addArrangedSubview(dlCard)

        // 4. Local Folder Import & Maintenance Card
        let opsCard = makeCard()
        let opsHeading = makeSectionLabel("本地导入与维护")
        configureButton(importBtn, title: "从本地文件夹导入模型", bg: SFDesignTokens.accentTeal.withAlphaComponent(0.14), fg: SFDesignTokens.accentTeal, height: 42) { [weak self] in
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
            picker.delegate = self
            picker.allowsMultipleSelection = false
            self?.present(picker, animated: true)
        }
        configureButton(verifyBtn, title: "校验已安装模型 SHA-256", bg: .tertiarySystemFill, fg: .label, height: 40) { [weak self] in
            self?.runIntegrityCheck()
        }
        configureButton(releaseBtn, title: "立即释放推理会话内存", bg: .tertiarySystemFill, fg: .label, height: 40) { [weak self] in
            self?.service.releaseMemory()
            self?.showAlert(title: "已释放", message: "ONNX 推理会话已从内存卸载，下次识别时按需重新加载。")
        }
        configureButton(deleteBtn, title: "一键删除本地模型", bg: SFDesignTokens.accentRose.withAlphaComponent(0.14), fg: SFDesignTokens.accentRose, height: 42) { [weak self] in
            self?.confirmDelete()
        }
        let opsStack = UIStackView(arrangedSubviews: [opsHeading, importBtn, verifyBtn, releaseBtn, deleteBtn])
        opsStack.axis = .vertical
        opsStack.spacing = 8
        opsStack.translatesAutoresizingMaskIntoConstraints = false
        opsCard.addSubview(opsStack)
        pin(opsStack, to: opsCard, inset: 14)
        stack.addArrangedSubview(opsCard)

        // 5. Optional Third Model Spec (PaddleOCR-VL-0.9B) & Online Fallback Note
        let vlCard = makeCard()
        let vlHeading = makeSectionLabel("可选第三模型：\(PaddleVlModelSpec.displayName)")
        let vlDesc = UILabel()
        vlDesc.numberOfLines = 0
        vlDesc.font = .preferredFont(forTextStyle: .caption1)
        vlDesc.textColor = .secondaryLabel
        vlDesc.text = PaddleVlModelSpec.statusNote
        let q8Label = UILabel()
        q8Label.text = "启用 Q8 高精度量化档"
        q8Label.font = .preferredFont(forTextStyle: .subheadline)
        q8Label.adjustsFontForContentSizeCategory = true
        q8Label.numberOfLines = 0
        let q8Switch = UISwitch()
        q8Switch.onTintColor = SFDesignTokens.switchTint
        q8Switch.accessibilityLabel = "使用 Q8 模型"
        q8Switch.isOn = PaddleVlModelSpec.useQ8
        q8Switch.addAction(UIAction { [weak vlDesc] _ in
            PaddleVlModelSpec.useQ8 = q8Switch.isOn
            vlDesc?.text = PaddleVlModelSpec.statusNote
        }, for: .valueChanged)
        let q8Row = UIStackView(arrangedSubviews: [q8Label, UIView(), q8Switch])
        q8Row.alignment = .center
        let copyVlURLBtn = UIButton(type: .system)
        copyVlURLBtn.setTitle("复制 HF-Mirror 镜像地址", for: .normal)
        SFDesignTokens.styleActionButton(copyVlURLBtn)
        copyVlURLBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        copyVlURLBtn.accessibilityLabel = "复制 PaddleOCR-VL 镜像地址"
        copyVlURLBtn.addAction(UIAction { _ in
            UIPasteboard.general.string = PaddleVlModelSpec.defaultMirrorURL
        }, for: .touchUpInside)
        let vlStack = UIStackView(arrangedSubviews: [vlHeading, vlDesc, q8Row, copyVlURLBtn])
        vlStack.axis = .vertical
        vlStack.spacing = 8
        vlStack.translatesAutoresizingMaskIntoConstraints = false
        vlCard.addSubview(vlStack)
        pin(vlStack, to: vlCard, inset: 14)
        stack.addArrangedSubview(vlCard)

        // 6. Verified Model Specs Footer
        let specCard = makeCard()
        specLabel.numberOfLines = 0
        specLabel.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .monospacedSystemFont(ofSize: 11, weight: .regular))
        specLabel.adjustsFontForContentSizeCategory = true
        specLabel.textColor = .secondaryLabel
        specLabel.translatesAutoresizingMaskIntoConstraints = false
        specCard.addSubview(specLabel)
        pin(specLabel, to: specCard, inset: 14)
        stack.addArrangedSubview(specCard)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])

        refreshUI()
    }

    // MARK: - Actions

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
        lastDownloadSource = source
        progressCard.isHidden = false
        progressView.progress = 0
        progressPhaseLabel.text = "正在连接 \(source.displayName)…"
        progressDetailLabel.text = "正在准备断点续传"
        pauseResumeBtn.setTitle("暂停", for: .normal)
        setDownloadButtonsEnabled(false)

        store.startDownload(
            source: source,
            progress: { [weak self] p in
                self?.renderProgress(p)
            },
            completion: { [weak self] result in
                guard let self = self else { return }
                self.setDownloadButtonsEnabled(true)
                switch result {
                case .success(let meta):
                    self.progressCard.isHidden = true
                    self.onModelChanged?()
                    self.refreshUI()
                    self.showAlert(
                        title: "安装成功",
                        message: "已通过 SHA-256 校验并原子安装（\(Self.formatBytes(meta.totalSizeBytes))）。"
                    )
                case .failure(let err):
                    if case FormulaModelError.paused = err {
                        self.progressPhaseLabel.text = "已暂停（保留已下载缓存，可断点续传）"
                        self.pauseResumeBtn.setTitle("继续下载", for: .normal)
                    } else if case FormulaModelError.cancelled = err {
                        self.progressCard.isHidden = true
                    } else {
                        self.progressPhaseLabel.text = "下载未完成"
                        self.progressDetailLabel.text = err.localizedDescription
                        self.pauseResumeBtn.setTitle("重试", for: .normal)
                    }
                    self.refreshUI()
                }
            }
        )
    }

    private func handlePauseResume() {
        if store.isDownloading {
            store.pauseDownload()
        } else {
            startDownload(lastDownloadSource)
        }
    }

    private func runIntegrityCheck() {
        progressCard.isHidden = false
        progressView.progress = 0
        progressPhaseLabel.text = "正在流式校验 SHA-256…"
        progressDetailLabel.text = ""
        setDownloadButtonsEnabled(false)
        store.verifyInstalledModel(
            progress: { [weak self] p in
                self?.renderProgress(p)
            },
            completion: { [weak self] result in
                guard let self = self else { return }
                self.setDownloadButtonsEnabled(true)
                self.progressCard.isHidden = true
                switch result {
                case .success(let meta):
                    let tag = meta.isOfficialDigestVerified ? "官方 SHA-256 匹配" : "自定义权重元数据一致"
                    self.showAlert(title: "校验通过", message: "\(tag)，词表可正常解析。")
                case .failure(let err):
                    self.showAlert(title: "校验失败", message: "\(err.localizedDescription)\n建议删除后重新下载或导入。")
                }
                self.refreshUI()
            }
        )
    }

    private func confirmDelete() {
        let alert = SFGlassDialog(
            title: "删除本地公式模型？",
            message: "将卸载内存会话并删除已安装权重与未完成缓存（识别将自动降级回 Apple Vision）。",
            preferredStyle: .alert
        )
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            do {
                try self.store.deleteModel()
                self.onModelChanged?()
                self.refreshUI()
            } catch {
                self.showAlert(title: "删除失败", message: error.localizedDescription)
            }
        })
        present(alert, animated: true)
    }

    // MARK: - UIDocumentPickerDelegate (Local Folder Import)

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let folderURL = urls.first else { return }
        progressCard.isHidden = false
        progressView.progress = 0
        progressPhaseLabel.text = "正在从本地文件夹导入…"
        progressDetailLabel.text = folderURL.lastPathComponent
        setDownloadButtonsEnabled(false)
        store.importFromFolder(
            url: folderURL,
            progress: { [weak self] p in
                self?.renderProgress(p)
            },
            completion: { [weak self] result in
                guard let self = self else { return }
                self.setDownloadButtonsEnabled(true)
                self.progressCard.isHidden = true
                switch result {
                case .success(let meta):
                    self.onModelChanged?()
                    self.refreshUI()
                    let verifyNote = meta.isOfficialDigestVerified
                        ? "已匹配官方 SHA-256 哈希。"
                        : "注意：文件哈希与官方发布版本不同，已作为自定义权重安装。"
                    self.showAlert(title: "导入完成", message: "\(Self.formatBytes(meta.totalSizeBytes)) · \(verifyNote)")
                case .failure(let err):
                    self.showAlert(title: "导入失败", message: err.localizedDescription)
                    self.refreshUI()
                }
            }
        )
    }

    // MARK: - UI Refresh Helpers

    private func renderProgress(_ p: FormulaDownloadProgress) {
        progressCard.isHidden = false
        progressView.progress = Float(p.fractionCompleted)
        let hostSuffix = p.sourceHost.map { " · \($0)" } ?? ""
        progressPhaseLabel.text = "\(p.phase.rawValue)\(hostSuffix)"
        let pct = Int((p.fractionCompleted * 100).rounded())
        let speedText = p.bytesPerSecond > 1024 ? " · \(Self.formatBytes(Int64(p.bytesPerSecond)))/s" : ""
        progressDetailLabel.text = "\(p.fileName)\n\(Self.formatBytes(p.bytesCompleted)) / \(Self.formatBytes(p.bytesTotal)) (\(pct)%)\(speedText)"
    }

    private func refreshUI() {
        let model = selectedModelID
        statusTitleLabel.text = model.displayName
        modelSummaryLabel.text = model.summary
        modelScopeBtn.isHidden = !model.hasModelScopeSource
        if model.hasModelScopeSource {
            modelScopeBtn.setTitle("从 ModelScope 主源下载（约 \(Self.formatBytes(model.totalExpectedBytes))）", for: .normal)
            hfMirrorBtn.setTitle("从 HF-Mirror 国内镜像下载", for: .normal)
            hfMirrorBtn.backgroundColor = SFDesignTokens.accent.withAlphaComponent(0.14)
            hfMirrorBtn.setTitleColor(SFDesignTokens.accent, for: .normal)
            huggingFaceBtn.setTitle("从 Hugging Face 官方下载", for: .normal)
            huggingFaceBtn.backgroundColor = .tertiarySystemFill
            huggingFaceBtn.setTitleColor(.label, for: .normal)
        } else {
            hfMirrorBtn.setTitle("从 HF-Mirror 国内镜像下载（约 \(Self.formatBytes(model.totalExpectedBytes))）", for: .normal)
            hfMirrorBtn.backgroundColor = SFDesignTokens.primaryFill
            hfMirrorBtn.setTitleColor(.white, for: .normal)
            huggingFaceBtn.setTitle("从 Hugging Face 官方下载", for: .normal)
            huggingFaceBtn.backgroundColor = SFDesignTokens.accent.withAlphaComponent(0.14)
            huggingFaceBtn.setTitleColor(SFDesignTokens.accent, for: .normal)
        }

        switch model {
        case .ppFormulaNetPlusM:
            specLabel.text = """
            仓库：\(FormulaModelSpec.repositoryID)
            模型：\(FormulaModelSpec.onnxFile.repoRelativePath)
            词表：\(FormulaModelSpec.configFile.repoRelativePath)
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
            解码：6 层 KV-Cache（use_cache_branch BOOL [1]，EOS=2）
            ORT ：v\(PPFormulaNetEngine.runtimeVersion)（最低要求 \(Pix2TextModelSpec.minimumONNXRuntimeVersion)）
            存储：Application Support/SampiFolioModels/\(model.rawValue)（排除 iCloud 备份）
            编码 SHA-256：\(Pix2TextModelSpec.encoderFile.expectedSHA256.prefix(24))…
            解码 SHA-256：\(Pix2TextModelSpec.decoderFile.expectedSHA256.prefix(24))…
            词表 SHA-256：\(Pix2TextModelSpec.tokenizerFile.expectedSHA256.prefix(24))…
            """
        }

        let partial = store.partialDownloadedBytes()
        if let meta = store.readMetadata(), store.hasInstalledFiles {
            if meta.isOfficialDigestVerified {
                statusBadge.text = "  已就绪  "
                statusBadge.backgroundColor = SFDesignTokens.accentTeal.withAlphaComponent(0.16)
                statusBadge.textColor = SFDesignTokens.accentTeal
            } else {
                statusBadge.text = "  自定义权重  "
                statusBadge.backgroundColor = SFDesignTokens.accentAmber.withAlphaComponent(0.16)
                statusBadge.textColor = SFDesignTokens.accentAmber
            }
            let dateStr = ISO8601DateFormatter().string(from: meta.installedAt).prefix(10)
            statusDetailLabel.text = "来源：\(meta.sourceLabel) · 大小：\(Self.formatBytes(meta.totalSizeBytes)) · 安装日期：\(dateStr)\n当前已设为首选公式识别模型（未打入 .ipa，已排除 iCloud 备份）。"
            let decLine = meta.decoderSHA256.map { "\nDecoder SHA-256: \($0.prefix(20))…" } ?? ""
            digestLabel.text = "ONNX SHA-256: \(meta.onnxSHA256.prefix(20))…\(decLine)\n词表: \(meta.tokenizerFileName) (\(meta.tokenizerSHA256.prefix(12))…)"
            verifyBtn.isEnabled = true
            releaseBtn.isEnabled = true
            deleteBtn.isEnabled = true
        } else if partial > 0 {
            statusBadge.text = "  可续传  "
            statusBadge.backgroundColor = SFDesignTokens.accentAmber.withAlphaComponent(0.16)
            statusBadge.textColor = SFDesignTokens.accentAmber
            statusDetailLabel.text = "已缓存未完成分片 \(Self.formatBytes(partial)) / 约 \(Self.formatBytes(model.totalExpectedBytes))。点击下载将自动断点续传。"
            digestLabel.text = "当前识别将自动使用已安装的另一模型或降级回 Apple Vision。"
            verifyBtn.isEnabled = false
            releaseBtn.isEnabled = false
            deleteBtn.isEnabled = true
        } else {
            statusBadge.text = "  未安装  "
            statusBadge.backgroundColor = UIColor.secondarySystemFill
            statusBadge.textColor = .secondaryLabel
            statusDetailLabel.text = "未安装 \(model.displayName)。零内置权重，可按需下载或从本地文件夹导入。"
            digestLabel.text = "当前识别将自动使用已安装的另一模型或降级回 Apple Vision。"
            verifyBtn.isEnabled = false
            releaseBtn.isEnabled = false
            deleteBtn.isEnabled = false
        }
    }

    private func setDownloadButtonsEnabled(_ enabled: Bool) {
        modelControl.isEnabled = enabled
        modelScopeBtn.isEnabled = enabled
        hfMirrorBtn.isEnabled = enabled
        huggingFaceBtn.isEnabled = enabled
        customDownloadBtn.isEnabled = enabled
        importBtn.isEnabled = enabled
    }

    private func makeCard() -> UIView {
        let v = UIView()
        styleCard(v)
        return v
    }

    private func styleCard(_ v: UIView) {
        SFDesignTokens.styleContentSurface(v)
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

    private func configureButton(
        _ b: UIButton,
        title: String,
        bg: UIColor,
        fg: UIColor,
        height: CGFloat,
        action: @escaping () -> Void
    ) {
        b.setTitle(title, for: .normal)
        b.setTitleColor(fg, for: .normal)
        SFDesignTokens.styleActionButton(b)
        b.backgroundColor = bg
        b.layer.cornerRadius = SFDesignTokens.cornerControl
        b.layer.cornerCurve = .continuous
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: max(44, height)).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private func pin(_ child: UIView, to parent: UIView, inset: CGFloat) {
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset)
        ])
    }

    private func showAlert(title: String, message: String) {
        let alert = SFGlassDialog(title: title, message: message, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        formatter.countStyle = .binary
        return formatter.string(fromByteCount: max(0, bytes))
    }
}
