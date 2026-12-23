import UIKit
import SFModel
import SFUIKitDesign

/// On-device Apple Vision OCR review & dispatch sheet.
public final class OCRResultViewController: UIViewController {
    private let ocrEngine = LocalVisionOCREngine()
    private let sourceImage: UIImage
    private let textView = UITextView()
    private let statusLabel = UILabel()

    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onInsertText: ((SFTextCard) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?
    public var onSendToCalculator: ((String) -> Void)?

    public init(sourceImage: UIImage) {
        self.sourceImage = sourceImage
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "手写 / 公式 OCR（Vision）"
        view.backgroundColor = .systemGroupedBackground

        let preview = UIImageView(image: sourceImage)
        preview.contentMode = .scaleAspectFit
        preview.backgroundColor = .secondarySystemGroupedBackground
        preview.layer.cornerRadius = 12
        preview.clipsToBounds = true
        preview.heightAnchor.constraint(equalToConstant: 150).isActive = true

        statusLabel.text = "正在本地识别…"
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel

        textView.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        textView.layer.cornerRadius = 12
        textView.backgroundColor = .secondarySystemGroupedBackground
        let keyboardBar = UIToolbar()
        keyboardBar.sizeToFit()
        keyboardBar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        textView.inputAccessoryView = keyboardBar

        let btnRow1 = UIStackView(arrangedSubviews: [
            makeBtn("插入公式", color: SFDesignTokens.accentBlue) { [weak self] in
                guard let self = self else { return }
                let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                self.onInsertFormula?(SFFormulaItem(worldRect: CGRect(x: 120, y: 200, width: 420, height: 72), latex: t))
                self.dismiss(animated: true)
            },
            makeBtn("插入文本卡", color: .systemIndigo) { [weak self] in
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

        let btnRow2 = UIStackView(arrangedSubviews: [
            makeBtn("发 GeoGebra", color: .systemPurple) { [weak self] in
                guard let self = self else { return }
                let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                let callback = self.onSendToGeoGebra
                self.dismiss(animated: true) { callback?(t) }
            },
            makeBtn("送入计算器", color: .systemTeal) { [weak self] in
                guard let self = self else { return }
                let t = self.textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return }
                let callback = self.onSendToCalculator
                self.dismiss(animated: true) { callback?(t) }
            }
        ])
        btnRow2.spacing = 8
        btnRow2.distribution = .fillEqually

        let stack = UIStackView(arrangedSubviews: [preview, statusLabel, textView, btnRow1, btnRow2])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -14)
        ])

        if let cg = sourceImage.cgImage {
            ocrEngine.recognizeText(in: cg) { [weak self] res in
                switch res {
                case .success(let txt):
                    self?.statusLabel.text = txt.isEmpty ? "未识别到文字，可手动补全" : "识别完成（可编辑后再插入）"
                    self?.textView.text = txt
                case .failure(let err):
                    self?.statusLabel.text = "识别失败：\(err.localizedDescription)"
                }
            }
        }
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func makeBtn(_ title: String, color: UIColor, textColor: UIColor = .white, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        b.backgroundColor = color
        b.setTitleColor(textColor, for: .normal)
        b.layer.cornerRadius = 10
        b.heightAnchor.constraint(equalToConstant: 42).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }
}
