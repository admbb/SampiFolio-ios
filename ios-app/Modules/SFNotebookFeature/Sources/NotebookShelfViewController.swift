import UIKit
import SFModel
import SFStorage
import SFUIKitDesign

/// Notebook shelf & template selector (pure UIKit).
public final class NotebookShelfViewController: UIViewController {
    public var onSelectPaper: ((SFPaperStyle, SFPaperTheme) -> Void)?
    public var onImportPDF: (() -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "笔记与底纸"
        view.backgroundColor = .systemGroupedBackground

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let pdfBtn = UIButton(type: .system)
        pdfBtn.setTitle("导入 PDF 到 512×512 瓦片池", for: .normal)
        pdfBtn.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        pdfBtn.backgroundColor = SFDesignTokens.accentBlue
        pdfBtn.setTitleColor(.white, for: .normal)
        pdfBtn.layer.cornerRadius = 12
        pdfBtn.heightAnchor.constraint(equalToConstant: 48).isActive = true
        pdfBtn.addAction(UIAction { [weak self] _ in
            self?.dismiss(animated: true)
            self?.onImportPDF?()
        }, for: .touchUpInside)
        stack.addArrangedSubview(pdfBtn)

        let label = UILabel()
        label.text = "数学底纸样式（Metal Compute 矢量抗锯齿）"
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel
        stack.addArrangedSubview(label)

        let scroll = UIScrollView()
        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(grid)

        for style in SFPaperStyle.allCases {
            let btn = UIButton(type: .system)
            btn.setTitle(style.displayName, for: .normal)
            btn.contentHorizontalAlignment = .leading
            btn.backgroundColor = .secondarySystemGroupedBackground
            btn.layer.cornerRadius = 10
            btn.contentEdgeInsets = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
            btn.addAction(UIAction { [weak self] _ in
                self?.onSelectPaper?(style, .warmIvory)
                self?.dismiss(animated: true)
            }, for: .touchUpInside)
            grid.addArrangedSubview(btn)
        }

        stack.addArrangedSubview(scroll)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            grid.topAnchor.constraint(equalTo: scroll.topAnchor),
            grid.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            grid.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            grid.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
    }
}
