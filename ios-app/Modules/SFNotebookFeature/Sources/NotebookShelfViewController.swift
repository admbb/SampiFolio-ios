import UIKit
import SFModel
import SFStorage
import SFUIKitDesign

/// Full Notebook Shelf, paper template selector (11 styles / 5 themes / opacity / density),
/// A4/Infinite canvas toggle, and `.mathnote` v2 import/export hub.
public final class NotebookShelfViewController: UIViewController {
    private let library = NotebookLibraryStore()
    public var activeNotebookId: String = "default-ipad-notebook"
    public var currentStyle: SFPaperStyle = .grid
    public var currentTheme: SFPaperTheme = .warmIvory
    public var currentOpacity: UInt8 = 100
    public var currentMode: SFCanvasMode = .a4Paged

    public var onSelectPaper: ((SFPaperStyle, SFPaperTheme, UInt8) -> Void)?
    public var onSelectMode: ((SFCanvasMode) -> Void)?
    public var onSelectNotebook: ((SFNotebookMeta) -> Void)?
    public var onImportPDF: (() -> Void)?
    public var onImportMathnote: (() -> Void)?
    public var onExportMathnote: (() -> Void)?
    public var onOpenProblemBank: (() -> Void)?
    public var onOpenWebDav: (() -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "笔记书架与底纸"
        view.backgroundColor = .systemGroupedBackground

        let scroll = UIScrollView()
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)

        // Quick actions row
        let actions = UIStackView(arrangedSubviews: [
            makeBtn("新建笔记", color: SFDesignTokens.accentBlue) { [weak self] in self?.promptNewNotebook() },
            makeBtn("导入 PDF", color: .systemIndigo) { [weak self] in self?.dismiss(animated: true); self?.onImportPDF?() },
            makeBtn("题库", color: .systemOrange) { [weak self] in self?.dismiss(animated: true); self?.onOpenProblemBank?() },
            makeBtn("WebDAV", color: .systemTeal) { [weak self] in self?.dismiss(animated: true); self?.onOpenWebDav?() }
        ])
        actions.spacing = 8
        actions.distribution = .fillEqually
        stack.addArrangedSubview(actions)

        let mathnoteRow = UIStackView(arrangedSubviews: [
            makeBtn("导入 .mathnote", color: .secondarySystemGroupedBackground, textColor: .label) { [weak self] in self?.dismiss(animated: true); self?.onImportMathnote?() },
            makeBtn("导出 .mathnote", color: .secondarySystemGroupedBackground, textColor: .label) { [weak self] in self?.dismiss(animated: true); self?.onExportMathnote?() }
        ])
        mathnoteRow.spacing = 8
        mathnoteRow.distribution = .fillEqually
        stack.addArrangedSubview(mathnoteRow)

        // Canvas mode toggle
        let modeSeg = UISegmentedControl(items: SFCanvasMode.allCases.map(\.displayName))
        modeSeg.selectedSegmentIndex = Int(currentMode.rawValue)
        modeSeg.addAction(UIAction { [weak self] _ in
            guard let mode = SFCanvasMode(rawValue: UInt8(modeSeg.selectedSegmentIndex)) else { return }
            self?.currentMode = mode
            self?.onSelectMode?(mode)
        }, for: .valueChanged)
        stack.addArrangedSubview(makeHeader("画布模式"))
        stack.addArrangedSubview(modeSeg)

        // Notebook list
        stack.addArrangedSubview(makeHeader("我的笔记本"))
        for meta in library.loadNotebooks() {
            let b = UIButton(type: .system)
            let active = meta.id == activeNotebookId ? "（当前）" : ""
            b.setTitle("[\(meta.subject)] \(meta.title) \(active)", for: .normal)
            b.contentHorizontalAlignment = .leading
            b.backgroundColor = meta.id == activeNotebookId ? SFDesignTokens.accentBlue.withAlphaComponent(0.14) : .secondarySystemGroupedBackground
            b.layer.cornerRadius = 10
            b.contentEdgeInsets = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
            b.addAction(UIAction { [weak self] _ in
                self?.onSelectNotebook?(meta)
                self?.dismiss(animated: true)
            }, for: .touchUpInside)
            stack.addArrangedSubview(b)
        }

        // Paper themes
        stack.addArrangedSubview(makeHeader("纸张主题（0ms Metal 解析切换）"))
        let themeRow = UIStackView()
        themeRow.spacing = 6
        themeRow.distribution = .fillEqually
        for theme in SFPaperTheme.allCases {
            let tb = UIButton(type: .system)
            tb.setTitle(theme.displayName, for: .normal)
            tb.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
            tb.backgroundColor = .secondarySystemGroupedBackground
            tb.layer.cornerRadius = 8
            tb.layer.borderWidth = theme == currentTheme ? 2 : 0
            tb.layer.borderColor = SFDesignTokens.accentBlue.cgColor
            tb.heightAnchor.constraint(equalToConstant: 36).isActive = true
            tb.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.currentTheme = theme
                self.onSelectPaper?(self.currentStyle, theme, self.currentOpacity)
                self.dismiss(animated: true)
            }, for: .touchUpInside)
            themeRow.addArrangedSubview(tb)
        }
        stack.addArrangedSubview(themeRow)

        // Opacity slider
        stack.addArrangedSubview(makeHeader("网格透明度：\(currentOpacity)%"))
        let opSlider = UISlider()
        opSlider.minimumValue = 0
        opSlider.maximumValue = 100
        opSlider.value = Float(currentOpacity)
        opSlider.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.currentOpacity = UInt8(opSlider.value.rounded())
            self.onSelectPaper?(self.currentStyle, self.currentTheme, self.currentOpacity)
        }, for: .valueChanged)
        stack.addArrangedSubview(opSlider)

        // 11 Paper styles
        stack.addArrangedSubview(makeHeader("11 种数学底纸（解析抗锯齿 fwidth）"))
        for style in SFPaperStyle.allCases {
            let btn = UIButton(type: .system)
            btn.setTitle(style.displayName + (style == currentStyle ? "  ✓" : ""), for: .normal)
            btn.contentHorizontalAlignment = .leading
            btn.backgroundColor = .secondarySystemGroupedBackground
            btn.layer.cornerRadius = 10
            btn.contentEdgeInsets = UIEdgeInsets(top: 11, left: 16, bottom: 11, right: 16)
            btn.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                self.currentStyle = style
                self.onSelectPaper?(style, self.currentTheme, self.currentOpacity)
                self.dismiss(animated: true)
            }, for: .touchUpInside)
            stack.addArrangedSubview(btn)
        }

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -32)
        ])
    }

    private func makeHeader(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .preferredFont(forTextStyle: .subheadline)
        l.textColor = .secondaryLabel
        return l
    }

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

    private func promptNewNotebook() {
        let alert = UIAlertController(title: "新建笔记本", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "标题（如：高三导数专题）" }
        alert.addTextField { $0.placeholder = "学科（默认：数学）" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "创建", style: .default) { [weak self] _ in
            guard let self = self else { return }
            let title = alert.textFields?[0].text ?? "新建笔记"
            let subj = alert.textFields?[1].text ?? "数学"
            let meta = self.library.createNotebook(title: title, subject: subj.isEmpty ? "数学" : subj)
            self.onSelectNotebook?(meta)
            self.dismiss(animated: true)
        })
        present(alert, animated: true)
    }
}
