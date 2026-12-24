import UIKit
import SFModel
import SFUIKitDesign

/// On-device OCR review & dispatch sheet separating:
/// - `.text`: Apple Vision handwriting-to-text
/// - `.formula`: Local ONNX formula models (`Pix2Text-MFR-1.5` / `PP-FormulaNet_plus-M`)
///   with seamless Vision fallback & model management prompt
public final class OCRResultViewController: UIViewController, SFPanelActionProviding {
    private let service = FormulaRecognitionService.shared
    private let sourceImage: UIImage
    private var mode: SFOCRMode

    private let sourceTagBanner = UIView()
    private let sourceTagLabel = UILabel()
    private let modeControl = UISegmentedControl(items: ["公式", "文字"])
    private let fallbackBanner = UIView()
    private let fallbackLabel = UILabel()
    private let textView = UITextView()
    private let statusLabel = UILabel()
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
    public var onInsertText: ((SFTextCard) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?
    public var onSendToCalculator: ((String) -> Void)?
    public var isEmbedded = false
    public var onClosePanel: (() -> Void)?

    public init(sourceImage: UIImage, mode: SFOCRMode = .formula, sourceTag: String? = nil) {
        self.sourceImage = sourceImage
        self.mode = mode
        self.sourceTag = sourceTag
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        SFDesignTokens.styleForm(view)
        view.tintColor = SFDesignTokens.brandAccent
        updateTitle()

        // Source tag banner (shown only when `sourceTag` is non-empty)
        sourceTagBanner.backgroundColor = SFDesignTokens.selectionFill
        sourceTagBanner.layer.cornerRadius = SFDesignTokens.cornerControl
        sourceTagBanner.layer.cornerCurve = .continuous
        sourceTagBanner.layer.borderWidth = 0.7
        sourceTagBanner.layer.borderColor = SFDesignTokens.brandAccent.withAlphaComponent(0.32).cgColor

        let tagIcon = UIImageView(image: UIImage(
            systemName: "tag",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
        ))
        tagIcon.tintColor = SFDesignTokens.brandText
        tagIcon.contentMode = .scaleAspectFit
        tagIcon.setContentHuggingPriority(.required, for: .horizontal)
        tagIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        sourceTagLabel.font = .preferredFont(forTextStyle: .footnote)
        sourceTagLabel.adjustsFontForContentSizeCategory = true
        sourceTagLabel.textColor = SFDesignTokens.brandText
        sourceTagLabel.numberOfLines = 0

        let tagRow = UIStackView(arrangedSubviews: [tagIcon, sourceTagLabel])
        tagRow.alignment = .center
        tagRow.spacing = 8
        tagRow.translatesAutoresizingMaskIntoConstraints = false
        sourceTagBanner.addSubview(tagRow)
        NSLayoutConstraint.activate([
            tagRow.topAnchor.constraint(equalTo: sourceTagBanner.topAnchor, constant: 8),
            tagRow.bottomAnchor.constraint(equalTo: sourceTagBanner.bottomAnchor, constant: -8),
            tagRow.leadingAnchor.constraint(equalTo: sourceTagBanner.leadingAnchor, constant: 12),
            tagRow.trailingAnchor.constraint(equalTo: sourceTagBanner.trailingAnchor, constant: -12)
        ])
        updateSourceTagBanner()

        modeControl.selectedSegmentIndex = mode.rawValue
        modeControl.selectedSegmentTintColor = SFDesignTokens.primaryFill
        modeControl.setTitleTextAttributes([.foregroundColor: UIColor.white], for: .selected)
        modeControl.setTitleTextAttributes([.foregroundColor: UIColor.label], for: .normal)
        modeControl.addAction(UIAction { [weak self] _ in
            guard let self = self,
                  let next = SFOCRMode(rawValue: self.modeControl.selectedSegmentIndex) else { return }
            self.mode = next
            self.updateTitle()
            self.runRecognition()
        }, for: .valueChanged)

        let preview = UIImageView(image: sourceImage)
        preview.isAccessibilityElement = true
        preview.accessibilityLabel = "待识别的图片"
        preview.contentMode = .scaleAspectFit
        SFDesignTokens.styleContentSurface(preview)
        preview.clipsToBounds = true
        preview.heightAnchor.constraint(equalToConstant: 142).isActive = true

        // Fallback / missing model banner
        fallbackBanner.backgroundColor = SFDesignTokens.accentAmber.withAlphaComponent(0.14)
        fallbackBanner.layer.cornerRadius = SFDesignTokens.cornerCard
        fallbackBanner.layer.cornerCurve = .continuous
        fallbackBanner.layer.borderWidth = 0.6
        fallbackBanner.layer.borderColor = SFDesignTokens.accentAmber.withAlphaComponent(0.35).cgColor
        fallbackBanner.isHidden = true

        fallbackLabel.font = .preferredFont(forTextStyle: .footnote)
        fallbackLabel.adjustsFontForContentSizeCategory = true
        fallbackLabel.textColor = .label
        fallbackLabel.numberOfLines = 0

        let getModelBtn = UIButton(type: .system)
        getModelBtn.setTitle("获取模型", for: .normal)
        getModelBtn.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
        getModelBtn.titleLabel?.adjustsFontForContentSizeCategory = true
        getModelBtn.setTitleColor(.white, for: .normal)
        getModelBtn.backgroundColor = SFDesignTokens.accentAmber
        getModelBtn.layer.cornerRadius = SFDesignTokens.cornerControl
        getModelBtn.layer.cornerCurve = .continuous
        SFDesignTokens.padButton(getModelBtn, vertical: 6, horizontal: 10)
        getModelBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        getModelBtn.setContentHuggingPriority(.required, for: .horizontal)
        getModelBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        getModelBtn.addAction(UIAction { [weak self] _ in
            self?.openModelManager()
        }, for: .touchUpInside)

        let bannerRow = SFAdaptiveActionStack(arrangedSubviews: [fallbackLabel, getModelBtn])
        bannerRow.minimumHorizontalWidth = 300
        bannerRow.spacing = 10
        bannerRow.translatesAutoresizingMaskIntoConstraints = false
        fallbackBanner.addSubview(bannerRow)
        NSLayoutConstraint.activate([
            bannerRow.topAnchor.constraint(equalTo: fallbackBanner.topAnchor, constant: 10),
            bannerRow.bottomAnchor.constraint(equalTo: fallbackBanner.bottomAnchor, constant: -10),
            bannerRow.leadingAnchor.constraint(equalTo: fallbackBanner.leadingAnchor, constant: 12),
            bannerRow.trailingAnchor.constraint(equalTo: fallbackBanner.trailingAnchor, constant: -10)
        ])

        statusLabel.text = "正在本地识别…"
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0

        textView.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .regular))
        textView.adjustsFontForContentSizeCategory = true
        textView.tintColor = SFDesignTokens.brandAccent
        textView.accessibilityLabel = "识别结果，可编辑"
        SFDesignTokens.styleContentSurface(textView)
        textView.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
        let keyboardBar = UIToolbar()
        keyboardBar.tintColor = SFDesignTokens.brandAccent
        keyboardBar.sizeToFit()
        keyboardBar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        textView.inputAccessoryView = keyboardBar

        let btnRow1 = SFAdaptiveActionStack(arrangedSubviews: [
            makeBtn("插入公式", color: SFDesignTokens.primaryFill) { [weak self] in
                guard let self = self else { return }
                let t = SFLatexSanitizer.sanitize(self.textView.text ?? "")
                guard !t.isEmpty else {
                    self.statusLabel.text = "当前内容为空，无法插入公式"
                    return
                }
                guard self.confirmInsertIfNeeded(contentToCopy: t) else { return }
                self.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 120, y: 200, width: 420, height: 84), latex: t))
                self.finish()
            },
            makeBtn("插入文本卡", color: SFDesignTokens.subtleFill, textColor: .label) { [weak self] in
                guard let self = self else { return }
                let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else {
                    self.statusLabel.text = "当前内容为空，无法插入文本卡"
                    return
                }
                guard self.confirmInsertIfNeeded(contentToCopy: t) else { return }
                self.onInsertText?(SFTextCard(worldRect: CGRect(x: 120, y: 240, width: 380, height: 120), text: t))
                self.finish()
            },
            makeBtn("复制结果", color: .secondarySystemGroupedBackground, textColor: .label) { [weak self] in
                guard let self = self else { return }
                let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                UIPasteboard.general.string = t
                self.statusLabel.text = "已复制到剪贴板"
            }
        ])
        btnRow1.spacing = 8
        btnRow1.distribution = .fillEqually

        let btnRow2 = SFAdaptiveActionStack(arrangedSubviews: [
            makeBtn("在线识别", color: SFDesignTokens.selectionFill, textColor: SFDesignTokens.brandText) { [weak self] in
                self?.runOnlineOCR()
            },
            makeBtn("在线设置", color: .secondarySystemGroupedBackground, textColor: .label) { [weak self] in
                self?.openOnlineOCRSettings()
            },
            makeBtn("本地模型", color: SFDesignTokens.selectionFill, textColor: SFDesignTokens.brandText) { [weak self] in
                self?.openModelManager()
            }
        ])
        btnRow2.spacing = 8
        btnRow2.distribution = .fillEqually

        let btnRow3 = SFAdaptiveActionStack(arrangedSubviews: [
            makeBtn("发 GeoGebra", color: SFDesignTokens.subtleFill, textColor: .label) { [weak self] in
                guard let self = self else { return }
                let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                let callback = self.onSendToGeoGebra
                self.finish { callback?(t) }
            },
            makeBtn("送入计算器", color: SFDesignTokens.subtleFill, textColor: .label) { [weak self] in
                guard let self = self else { return }
                let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                let callback = self.onSendToCalculator
                self.finish { callback?(t) }
            }
        ])
        btnRow3.spacing = 8
        btnRow3.distribution = .fillEqually

        let stack = UIStackView(arrangedSubviews: [
            sourceTagBanner,
            modeControl,
            SFDesignTokens.sectionLabel("原图"),
            preview,
            fallbackBanner,
            SFDesignTokens.sectionLabel("识别结果"),
            statusLabel,
            textView,
            btnRow1,
            btnRow2,
            btnRow3
        ])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -14),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 140)
        ])

        runRecognition()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        fallbackBanner.layer.borderColor = SFDesignTokens.accentAmber.resolvedColor(with: traitCollection).withAlphaComponent(0.35).cgColor
        sourceTagBanner.layer.borderColor = SFDesignTokens.brandAccent.resolvedColor(with: traitCollection).withAlphaComponent(0.32).cgColor
    }

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        service.releaseMemory()
    }

    private func updateTitle() {
        title = mode == .formula ? "手写转公式" : "手写转文字"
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

    /// Invokes `onConfirmInsert` if installed; when rejected, keeps the result open and warns clearly.
    private func confirmInsertIfNeeded(contentToCopy: String) -> Bool {
        guard let guardFn = onConfirmInsert else { return true }
        if guardFn(sourceTag) { return true }

        let trimmed = sourceTag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let originNote = trimmed.isEmpty
            ? "当前打开的页面或笔记本已发生变化"
            : "此结果来自「\(trimmed)」，当前打开的页面或笔记本已发生变化"
        statusLabel.text = "已阻止跨页插入，可复制结果或切回原页"

        let dialog = SFGlassDialog(
            title: "来源页面已切换",
            message: "\(originNote)，已阻止自动写入以防错插。\n你可以先复制结果，或切回原页面后再插入。",
            preferredStyle: .alert
        )
        dialog.addAction(SFDialogAction(title: "复制结果", style: .default) { [weak self] _ in
            UIPasteboard.general.string = contentToCopy
            self?.statusLabel.text = "已复制到剪贴板"
        })
        dialog.addAction(SFDialogAction(title: "取消", style: .cancel))
        present(dialog, animated: true)
        return false
    }

    private func runOnlineOCR() {
        recognitionGeneration &+= 1
        let gen = recognitionGeneration
        statusLabel.text = "正在调用 \(OnlineOcrClient.currentProvider.displayName) 在线识别…"
        let img = sourceImage
        Task { @MainActor [weak self] in
            do {
                let text = try await OnlineOcrClient.recognize(image: img)
                guard let self = self, self.recognitionGeneration == gen else { return }
                self.fallbackBanner.isHidden = true
                self.textView.text = text
                self.statusLabel.text = "\(OnlineOcrClient.currentProvider.displayName) 在线识别完成（可编辑后再插入）"
            } catch {
                guard let self = self, self.recognitionGeneration == gen else { return }
                self.statusLabel.text = "在线识别失败：\(error.localizedDescription)"
            }
        }
    }

    private func openOnlineOCRSettings() {
        let vc = OnlineOcrSettingsViewController()
        present(SFGlassPanelController(root: vc, width: 580), animated: true)
    }

    private func runRecognition() {
        guard let cg = sourceImage.cgImage else {
            statusLabel.text = "无法读取图像像素。"
            fallbackBanner.isHidden = true
            return
        }
        recognitionGeneration &+= 1
        let gen = recognitionGeneration
        fallbackBanner.isHidden = true
        let activeName = service.resolvedInstalledModel()?.displayName ?? service.selectedModel.displayName
        statusLabel.text = mode == .formula
            ? "正在使用 \(activeName) 本地识别公式…"
            : "正在使用 Apple Vision 识别文字…"

        service.recognize(cgImage: cg, mode: mode) { [weak self] outcome in
            guard let self = self, self.recognitionGeneration == gen else { return }
            switch outcome {
            case .ppFormulaNet(let latex, let elapsedMs):
                self.fallbackBanner.isHidden = true
                self.textView.text = latex
                let secs = String(format: "%.2fs", Double(elapsedMs) / 1000.0)
                self.statusLabel.text = "PP-FormulaNet_plus-M 识别完成（\(secs) · 可编辑后再插入）"
            case .pix2textMFR(let latex, let elapsedMs):
                self.fallbackBanner.isHidden = true
                self.textView.text = latex
                let secs = String(format: "%.2fs", Double(elapsedMs) / 1000.0)
                self.statusLabel.text = "Pix2Text-MFR-1.5（KV Cache）识别完成（\(secs) · 可编辑后再插入）"
            case .paddleOCRVL(let latex, let elapsedMs):
                self.fallbackBanner.isHidden = true
                self.textView.text = latex
                let secs = String(format: "%.2fs", Double(elapsedMs) / 1000.0)
                self.statusLabel.text = "PaddleOCR-VL-0.9B 识别完成（\(secs) · 可编辑后再插入）"
            case .visionFallback(let text, let reason):
                self.textView.text = text
                self.fallbackLabel.text = reason.userHint
                self.fallbackBanner.isHidden = !reason.shouldPromptModelManager
                self.statusLabel.text = text.isEmpty
                    ? "未识别到内容，可下载模型或手动编辑"
                    : "已降级为 Apple Vision 识别（可编辑后再插入）"
            case .visionText(let text):
                self.fallbackBanner.isHidden = true
                self.textView.text = text
                self.statusLabel.text = text.isEmpty
                    ? "未识别到文字，可手动补全"
                    : "Apple Vision 文字识别完成（可编辑后再插入）"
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
            guard let self = self, self.mode == .formula else { return }
            self.runRecognition()
        }
        present(SFGlassPanelController(root: vc), animated: true)
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func finish(completion: (() -> Void)? = nil) {
        if isEmbedded {
            onClosePanel?()
            completion?()
        } else {
            dismiss(animated: true, completion: completion)
        }
    }

    private func makeBtn(_ title: String, color: UIColor, textColor: UIColor = .white, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        SFDesignTokens.styleActionButton(b)
        b.backgroundColor = color
        b.setTitleColor(textColor, for: .normal)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }
}
