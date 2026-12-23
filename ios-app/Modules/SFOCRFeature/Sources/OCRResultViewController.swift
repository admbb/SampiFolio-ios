import UIKit
import SFModel
import SFUIKitDesign

/// On-device OCR review & dispatch sheet separating:
/// - `.text`: Apple Vision handwriting-to-text
/// - `.formula`: `PP-FormulaNet_plus-M` ONNX with seamless Vision fallback & model management prompt
public final class OCRResultViewController: UIViewController {
    private let service = FormulaRecognitionService.shared
    private let sourceImage: UIImage
    private var mode: SFOCRMode

    private let modeControl = UISegmentedControl(items: ["公式", "文字"])
    private let fallbackBanner = UIView()
    private let fallbackLabel = UILabel()
    private let textView = UITextView()
    private let statusLabel = UILabel()
    private var recognitionGeneration = 0

    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onInsertText: ((SFTextCard) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?
    public var onSendToCalculator: ((String) -> Void)?

    public init(sourceImage: UIImage, mode: SFOCRMode = .formula) {
        self.sourceImage = sourceImage
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        updateTitle()

        let manageItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.down.circle"),
            style: .plain,
            target: self,
            action: #selector(openModelManager)
        )
        manageItem.accessibilityLabel = "公式模型管理"
        if let existing = navigationItem.rightBarButtonItem {
            navigationItem.rightBarButtonItems = [existing, manageItem]
        } else {
            navigationItem.rightBarButtonItem = manageItem
        }

        modeControl.selectedSegmentIndex = mode.rawValue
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
        preview.backgroundColor = SFDesignTokens.surfaceElevated
        preview.layer.cornerRadius = SFDesignTokens.cornerCard
        preview.layer.cornerCurve = .continuous
        preview.layer.borderWidth = 0.6
        preview.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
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
        getModelBtn.layer.cornerRadius = 8
        getModelBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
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
        textView.accessibilityLabel = "识别结果，可编辑"
        textView.layer.cornerRadius = SFDesignTokens.cornerCard
        textView.layer.cornerCurve = .continuous
        textView.layer.borderWidth = 0.6
        textView.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        textView.backgroundColor = SFDesignTokens.surfaceElevated
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        let keyboardBar = UIToolbar()
        keyboardBar.sizeToFit()
        keyboardBar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        textView.inputAccessoryView = keyboardBar

        let btnRow1 = SFAdaptiveActionStack(arrangedSubviews: [
            makeBtn("插入公式", color: SFDesignTokens.accentBlue) { [weak self] in
                guard let self = self else { return }
                let t = SFLatexSanitizer.sanitize(self.textView.text ?? "")
                guard !t.isEmpty else { return }
                self.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 120, y: 200, width: 420, height: 84), latex: t))
                self.dismiss(animated: true)
            },
            makeBtn("插入文本卡", color: SFDesignTokens.accentIndigo.withAlphaComponent(0.14), textColor: SFDesignTokens.accentIndigo) { [weak self] in
                guard let self = self else { return }
                let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                self.onInsertText?(SFTextCard(worldRect: CGRect(x: 120, y: 240, width: 380, height: 120), text: t))
                self.dismiss(animated: true)
            },
            makeBtn("复制结果", color: .secondarySystemGroupedBackground, textColor: .label) { [weak self] in
                guard let self = self else { return }
                let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                UIPasteboard.general.string = t
                self.statusLabel.text = "✅ 已复制到剪贴板"
            }
        ])
        btnRow1.spacing = 8
        btnRow1.distribution = .fillEqually

        let btnRow2 = SFAdaptiveActionStack(arrangedSubviews: [
            makeBtn("发 GeoGebra", color: SFDesignTokens.accentViolet.withAlphaComponent(0.14), textColor: SFDesignTokens.accentViolet) { [weak self] in
                guard let self = self else { return }
                let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                let callback = self.onSendToGeoGebra
                self.dismiss(animated: true) { callback?(t) }
            },
            makeBtn("送入计算器", color: SFDesignTokens.accentTeal.withAlphaComponent(0.14), textColor: SFDesignTokens.accentTeal) { [weak self] in
                guard let self = self else { return }
                let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                let callback = self.onSendToCalculator
                self.dismiss(animated: true) { callback?(t) }
            },
            makeBtn("模型设置", color: .secondarySystemGroupedBackground, textColor: SFDesignTokens.accentBlue) { [weak self] in
                self?.openModelManager()
            }
        ])
        btnRow2.spacing = 8
        btnRow2.distribution = .fillEqually

        let stack = UIStackView(arrangedSubviews: [modeControl, preview, fallbackBanner, statusLabel, textView, btnRow1, btnRow2])
        stack.axis = .vertical
        stack.spacing = 10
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

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        service.releaseMemory()
    }

    private func updateTitle() {
        title = mode == .formula ? "手写转公式" : "手写转文字"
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

    @objc private func openModelManager() {
        let vc = FormulaModelManagerViewController()
        vc.onModelChanged = { [weak self] in
            guard let self = self, self.mode == .formula else { return }
            self.runRecognition()
        }
        let nav = UINavigationController(rootViewController: vc)
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak nav] _ in nav?.dismiss(animated: true) }
        )
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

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
