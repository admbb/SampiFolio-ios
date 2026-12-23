import UIKit
import SFModel
import SFMath
import SFUIKitDesign

/// Pure UIKit LaTeX formula editor with live preview, symbol bar, and HS/University presets.
public final class FormulaEditorViewController: UIViewController {
    public var onInsertFormula: ((SFFormulaItem) -> Void)?

    private let latexView = UITextView()
    private let previewLabel = UILabel()
    private let sizeSlider = UISlider()

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "公式编辑器（LaTeX）"
        view.backgroundColor = .systemGroupedBackground

        latexView.font = .monospacedSystemFont(ofSize: 16, weight: .regular)
        latexView.text = "\\int_a^b f(x)\\,dx = F(b) - F(a)"
        latexView.layer.cornerRadius = 12
        latexView.backgroundColor = .secondarySystemGroupedBackground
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
        previewLabel.backgroundColor = .secondarySystemGroupedBackground
        previewLabel.layer.cornerRadius = 12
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
        symScroll.heightAnchor.constraint(equalToConstant: 40).isActive = true

        let presetScroll = UIScrollView()
        let presetStack = UIStackView()
        presetStack.axis = .vertical
        presetStack.spacing = 6
        presetStack.translatesAutoresizingMaskIntoConstraints = false
        presetScroll.addSubview(presetStack)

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

        let insertBtn = UIButton(type: .system)
        insertBtn.setTitle("插入公式到画布", for: .normal)
        insertBtn.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        insertBtn.backgroundColor = SFDesignTokens.accentBlue
        insertBtn.setTitleColor(.white, for: .normal)
        insertBtn.layer.cornerRadius = 12
        insertBtn.heightAnchor.constraint(equalToConstant: 48).isActive = true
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
            self.dismiss(animated: true)
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [previewLabel, latexView, symScroll, sizeSlider, presetScroll, insertBtn])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -14),
            symStack.topAnchor.constraint(equalTo: symScroll.topAnchor),
            symStack.bottomAnchor.constraint(equalTo: symScroll.bottomAnchor),
            symStack.leadingAnchor.constraint(equalTo: symScroll.leadingAnchor),
            symStack.trailingAnchor.constraint(equalTo: symScroll.trailingAnchor),
            symStack.heightAnchor.constraint(equalTo: symScroll.heightAnchor),
            presetStack.topAnchor.constraint(equalTo: presetScroll.topAnchor),
            presetStack.bottomAnchor.constraint(equalTo: presetScroll.bottomAnchor),
            presetStack.leadingAnchor.constraint(equalTo: presetScroll.leadingAnchor),
            presetStack.trailingAnchor.constraint(equalTo: presetScroll.trailingAnchor),
            presetStack.widthAnchor.constraint(equalTo: presetScroll.widthAnchor)
        ])

        NotificationCenter.default.addObserver(
            self, selector: #selector(handleTextChange), name: UITextView.textDidChangeNotification, object: latexView
        )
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
