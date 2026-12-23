import UIKit
import SFModel
import SFStorage
import SFUIKitDesign

/// Full Notebook Shelf, paper template selector (11 styles / 5 themes / opacity / density),
/// A4/Infinite canvas toggle, and `.mathnote` v2 import/export hub.
public final class NotebookShelfViewController: UIViewController {
    private let library = NotebookLibraryStore()
    private var adaptiveRows: [UIStackView] = []
    public var isOpenInWorkspace: ((String) -> Bool)?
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
    public var onDensityChanged: ((Float) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "笔记本"
        view.backgroundColor = .systemGroupedBackground
        let densityKey = "sf.paper.density.\(activeNotebookId)"
        let storedDensity = UserDefaults.standard.object(forKey: densityKey) as? Float ?? 1.0
        onDensityChanged?(storedDensity)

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
            makeBtn("导入 PDF", color: SFDesignTokens.accentIndigo.withAlphaComponent(0.14), textColor: SFDesignTokens.accentIndigo) { [weak self] in guard let self = self else { return }; self.dismiss(animated: true, completion: self.onImportPDF) },
            makeBtn("题库", color: SFDesignTokens.accentAmber.withAlphaComponent(0.14), textColor: SFDesignTokens.accentAmber) { [weak self] in guard let self = self else { return }; self.dismiss(animated: true, completion: self.onOpenProblemBank) },
            makeBtn("WebDAV", color: SFDesignTokens.accentTeal.withAlphaComponent(0.14), textColor: SFDesignTokens.accentTeal) { [weak self] in guard let self = self else { return }; self.dismiss(animated: true, completion: self.onOpenWebDav) }
        ])
        actions.spacing = 8
        actions.distribution = .fillEqually
        adaptiveRows.append(actions)
        stack.addArrangedSubview(actions)

        let mathnoteRow = UIStackView(arrangedSubviews: [
            makeBtn("导入 .mathnote", color: .secondarySystemGroupedBackground, textColor: .label) { [weak self] in guard let self = self else { return }; self.dismiss(animated: true, completion: self.onImportMathnote) },
            makeBtn("导出 .mathnote", color: .secondarySystemGroupedBackground, textColor: .label) { [weak self] in guard let self = self else { return }; self.dismiss(animated: true, completion: self.onExportMathnote) }
        ])
        mathnoteRow.spacing = 8
        mathnoteRow.distribution = .fillEqually
        adaptiveRows.append(mathnoteRow)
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
            b.menu = UIMenu(children: [
                UIAction(title: "重命名", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.renameNotebook(meta) },
                UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.deleteNotebook(meta) }
            ])
            stack.addArrangedSubview(b)
        }

        // Paper themes with live color swatches
        stack.addArrangedSubview(makeHeader("纸张颜色"))
        let themeRow = UIStackView()
        themeRow.spacing = 6
        themeRow.distribution = .fillEqually
        adaptiveRows.append(themeRow)
        for theme in SFPaperTheme.allCases {
            let pageRGB = SFColorUtil.rgbaTuple(argb: theme.pageARGB)
            let ruleRGB = SFColorUtil.rgbaTuple(argb: theme.ruleARGB)
            let tb = UIButton(type: .system)
            tb.setTitle(theme.displayName, for: .normal)
            tb.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
            tb.backgroundColor = UIColor(red: CGFloat(pageRGB.0), green: CGFloat(pageRGB.1), blue: CGFloat(pageRGB.2), alpha: 1)
            tb.setTitleColor(theme.isDark ? .white : .label, for: .normal)
            tb.layer.cornerRadius = 10
            tb.layer.borderWidth = theme == currentTheme ? 2.5 : 1.0
            tb.layer.borderColor = (theme == currentTheme
                ? SFDesignTokens.accentBlue
                : UIColor(red: CGFloat(ruleRGB.0), green: CGFloat(ruleRGB.1), blue: CGFloat(ruleRGB.2), alpha: 1)).cgColor
            tb.heightAnchor.constraint(equalToConstant: 44).isActive = true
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
        let opacityHeader = makeHeader("网格透明度：\(currentOpacity)%")
        stack.addArrangedSubview(opacityHeader)
        let opSlider = UISlider()
        opSlider.minimumValue = 0
        opSlider.maximumValue = 100
        opSlider.value = Float(currentOpacity)
        opSlider.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.currentOpacity = UInt8(opSlider.value.rounded())
            opacityHeader.text = "网格透明度：\(self.currentOpacity)%"
            self.onSelectPaper?(self.currentStyle, self.currentTheme, self.currentOpacity)
        }, for: .valueChanged)
        stack.addArrangedSubview(opSlider)

        stack.addArrangedSubview(makeHeader("纸张密度"))
        let density = UISegmentedControl(items: ["紧凑", "标准", "宽松"])
        let values: [Float] = [0.75, 1.0, 1.25]
        density.selectedSegmentIndex = values.enumerated().min(by: { abs($0.element - storedDensity) < abs($1.element - storedDensity) })?.offset ?? 1
        density.addAction(UIAction { [weak self] _ in
            guard values.indices.contains(density.selectedSegmentIndex) else { return }
            let value = values[density.selectedSegmentIndex]
            UserDefaults.standard.set(value, forKey: densityKey)
            self?.onDensityChanged?(value)
        }, for: .valueChanged)
        stack.addArrangedSubview(density)

        // 11 Paper styles
        stack.addArrangedSubview(makeHeader("纸张样式"))
        for style in SFPaperStyle.allCases {
            let btn = UIButton(type: .system)
            btn.setTitle(style.displayName + (style == currentStyle ? "  ✓" : ""), for: .normal)
            btn.contentHorizontalAlignment = .leading
            btn.backgroundColor = style == currentStyle ? SFDesignTokens.accentSoft : SFDesignTokens.surfaceElevated
            btn.layer.cornerRadius = SFDesignTokens.cornerCard
            btn.layer.cornerCurve = .continuous
            btn.layer.borderWidth = style == currentStyle ? 1.2 : 0.6
            btn.layer.borderColor = (style == currentStyle ? SFDesignTokens.accentBlue.withAlphaComponent(0.5) : SFDesignTokens.hairlineBorder).cgColor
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

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let useVerticalRows = view.bounds.width < 520 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        for row in adaptiveRows {
            let axis: NSLayoutConstraint.Axis = useVerticalRows ? .vertical : .horizontal
            if row.axis != axis { row.axis = axis }
        }
    }

    private func makeHeader(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .preferredFont(forTextStyle: .subheadline)
        l.adjustsFontForContentSizeCategory = true
        l.numberOfLines = 0
        l.textColor = .secondaryLabel
        return l
    }

    private func makeBtn(_ title: String, color: UIColor, textColor: UIColor = .white, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        b.titleLabel?.adjustsFontForContentSizeCategory = true
        b.titleLabel?.numberOfLines = 2
        b.titleLabel?.textAlignment = .center
        b.backgroundColor = color
        b.setTitleColor(textColor, for: .normal)
        b.layer.cornerRadius = SFDesignTokens.cornerCard
        b.layer.cornerCurve = .continuous
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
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

    private func renameNotebook(_ meta: SFNotebookMeta) {
        let alert = UIAlertController(title: "重命名笔记本", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = meta.title }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            guard let self = self, let title = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return }
            var books = self.library.loadNotebooks()
            guard let index = books.firstIndex(where: { $0.id == meta.id }) else { return }
            books[index].title = title
            self.library.saveNotebooks(books)
            self.dismiss(animated: true)
        })
        present(alert, animated: true)
    }

    private func deleteNotebook(_ meta: SFNotebookMeta) {
        guard meta.id != activeNotebookId, isOpenInWorkspace?(meta.id) != true else {
            let alert = UIAlertController(title: "笔记本仍在使用", message: "请先在所有窗口中关闭此笔记本。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
            return
        }
        let alert = UIAlertController(title: "删除笔记本？", message: "将删除“\(meta.title)”的本地笔记、题库和日志备份。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            self?.library.deleteNotebook(id: meta.id)
            self?.dismiss(animated: true)
        })
        present(alert, animated: true)
    }
}
