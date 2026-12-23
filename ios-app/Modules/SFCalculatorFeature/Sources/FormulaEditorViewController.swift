import UIKit
import SFModel
import SFMath
import SFUIKitDesign

/// Pure UIKit LaTeX formula editor with live preview, symbol bar, and HS/University presets.
public final class FormulaEditorViewController: UIViewController {
    public var isEmbedded: Bool = false
    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?

    private let latexView = UITextView()
    private let previewLabel = UILabel()
    private let sizeSlider = UISlider()
    private let sizeLabel = UILabel()

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "公式编辑器"
        view.backgroundColor = .systemGroupedBackground

        latexView.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
        latexView.text = "\\int_a^b f(x)\\,dx = F(b) - F(a)"
        latexView.layer.cornerRadius = SFDesignTokens.cornerCard
        latexView.layer.cornerCurve = .continuous
        latexView.layer.borderWidth = 0.6
        latexView.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        latexView.backgroundColor = SFDesignTokens.surfaceElevated
        latexView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        latexView.autocapitalizationType = .none
        latexView.autocorrectionType = .no
        let keyboardBar = UIToolbar()
        keyboardBar.sizeToFit()
        keyboardBar.items = [UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil), UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))]
        latexView.inputAccessoryView = keyboardBar
        latexView.heightAnchor.constraint(equalToConstant: 88).isActive = true

        previewLabel.numberOfLines = 0
        previewLabel.textAlignment = .center
        previewLabel.font = UIFont(name: "KaTeX_Math-Italic", size: 28) ?? .italicSystemFont(ofSize: 28)
        previewLabel.backgroundColor = SFDesignTokens.surfaceElevated
        previewLabel.layer.cornerRadius = SFDesignTokens.cornerCard
        previewLabel.layer.cornerCurve = .continuous
        previewLabel.layer.borderWidth = 0.6
        previewLabel.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        previewLabel.layer.masksToBounds = true
        previewLabel.heightAnchor.constraint(equalToConstant: 90).isActive = true
        updatePreview()

        let symScroll = UIScrollView()
        symScroll.showsHorizontalScrollIndicator = false
        let symStack = UIStackView()
        symStack.spacing = 6
        symStack.translatesAutoresizingMaskIntoConstraints = false
        symScroll.addSubview(symStack)
        for sym in SFFormulaPresets.symbols {
            let b = UIButton(type: .system)
            b.setTitle(sym, for: .normal)
            b.titleLabel?.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
            b.backgroundColor = .tertiarySystemGroupedBackground
            b.layer.cornerRadius = 8
            b.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
            b.addAction(UIAction { [weak self] _ in
                self?.latexView.insertText(sym)
                self?.updatePreview()
            }, for: .touchUpInside)
            symStack.addArrangedSubview(b)
        }
        symScroll.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let presetScroll = UIScrollView()
        let presetStack = UIStackView()
        presetStack.axis = .vertical
        presetStack.spacing = 6
        presetStack.translatesAutoresizingMaskIntoConstraints = false
        presetScroll.addSubview(presetStack)
        presetScroll.heightAnchor.constraint(equalToConstant: 200).isActive = true

        for p in SFFormulaPresets.all {
            let btn = UIButton(type: .system)
            btn.setTitle("[\(p.category)] \(p.title)   \(p.latex)", for: .normal)
            btn.contentHorizontalAlignment = .leading
            btn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
            btn.backgroundColor = .secondarySystemGroupedBackground
            btn.layer.cornerRadius = 10
            btn.contentEdgeInsets = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            btn.addAction(UIAction { [weak self] _ in
                self?.latexView.text = p.latex
                self?.updatePreview()
            }, for: .touchUpInside)
            presetStack.addArrangedSubview(btn)
        }

        sizeSlider.minimumValue = 22
        sizeSlider.maximumValue = 64
        sizeSlider.value = 34
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        sizeLabel.textColor = .secondaryLabel
        sizeLabel.text = "字号：34pt"
        sizeLabel.widthAnchor.constraint(equalToConstant: 86).isActive = true
        sizeSlider.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.sizeLabel.text = "字号：\(Int(self.sizeSlider.value.rounded()))pt"
        }, for: .valueChanged)
        let sizeRow = UIStackView(arrangedSubviews: [sizeLabel, sizeSlider])
        sizeRow.spacing = 10
        sizeRow.alignment = .center

        let clearBtn = UIButton(type: .system)
        clearBtn.setTitle("清空", for: .normal)
        clearBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        clearBtn.backgroundColor = SFDesignTokens.subtleFill
        clearBtn.setTitleColor(.label, for: .normal)
        clearBtn.layer.cornerRadius = SFDesignTokens.cornerCard
        clearBtn.layer.cornerCurve = .continuous
        clearBtn.heightAnchor.constraint(equalToConstant: 46).isActive = true
        clearBtn.addAction(UIAction { [weak self] _ in
            self?.latexView.text = ""
            self?.updatePreview()
        }, for: .touchUpInside)

        let ggbBtn = UIButton(type: .system)
        ggbBtn.setTitle("发 GGB", for: .normal)
        ggbBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        ggbBtn.backgroundColor = SFDesignTokens.accentViolet.withAlphaComponent(0.14)
        ggbBtn.setTitleColor(SFDesignTokens.accentViolet, for: .normal)
        ggbBtn.layer.cornerRadius = SFDesignTokens.cornerCard
        ggbBtn.layer.cornerCurve = .continuous
        ggbBtn.heightAnchor.constraint(equalToConstant: 46).isActive = true
        ggbBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let raw = self.latexView.text.trimmingCharacters(in: .whitespacesAndNewlines)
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

        let insertBtn = UIButton(type: .system)
        insertBtn.setTitle("插入公式", for: .normal)
        insertBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        insertBtn.backgroundColor = SFDesignTokens.accentBlue
        insertBtn.setTitleColor(.white, for: .normal)
        insertBtn.layer.cornerRadius = SFDesignTokens.cornerCard
        insertBtn.layer.cornerCurve = .continuous
        insertBtn.heightAnchor.constraint(equalToConstant: 46).isActive = true
        insertBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let raw = self.latexView.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return }
            let item = SFFormulaItem(
                worldRect: CGRect(x: 120, y: 180, width: 440, height: 84),
                latex: raw,
                fontSize: CGFloat(self.sizeSlider.value),
                tintARGB: 0xFF0F172A
            )
            self.onInsertFormula?(item)
            if !self.isEmbedded {
                self.dismiss(animated: true)
            }
        }, for: .touchUpInside)

        let btnRow = SFAdaptiveActionStack(arrangedSubviews: [clearBtn, ggbBtn, insertBtn])
        btnRow.spacing = 8
        btnRow.distribution = .fillEqually

        let stack = UIStackView(arrangedSubviews: [previewLabel, latexView, symScroll, sizeRow, presetScroll, btnRow])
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
            symStack.topAnchor.constraint(equalTo: symScroll.contentLayoutGuide.topAnchor),
            symStack.bottomAnchor.constraint(equalTo: symScroll.contentLayoutGuide.bottomAnchor),
            symStack.leadingAnchor.constraint(equalTo: symScroll.contentLayoutGuide.leadingAnchor),
            symStack.trailingAnchor.constraint(equalTo: symScroll.contentLayoutGuide.trailingAnchor),
            symStack.heightAnchor.constraint(equalTo: symScroll.frameLayoutGuide.heightAnchor),
            presetStack.topAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.topAnchor),
            presetStack.bottomAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.bottomAnchor),
            presetStack.leadingAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.leadingAnchor),
            presetStack.trailingAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.trailingAnchor),
            presetStack.widthAnchor.constraint(equalTo: presetScroll.frameLayoutGuide.widthAnchor)
        ])

        NotificationCenter.default.addObserver(
            self, selector: #selector(handleTextChange), name: UITextView.textDidChangeNotification, object: latexView
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    @objc private func handleTextChange() { updatePreview() }

    private func updatePreview() {
        previewLabel.text = latexView.text
            .replacingOccurrences(of: "\\int", with: "∫")
            .replacingOccurrences(of: "\\sum", with: "∑")
            .replacingOccurrences(of: "\\infty", with: "∞")
            .replacingOccurrences(of: "\\pi", with: "π")
            .replacingOccurrences(of: "\\pm", with: "±")
            .replacingOccurrences(of: "\\ge", with: "≥")
            .replacingOccurrences(of: "\\le", with: "≤")
            .replacingOccurrences(of: "\\to", with: "→")
            .replacingOccurrences(of: "\\,", with: " ")
    }
}
