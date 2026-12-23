import UIKit
import SFModel
import SFStorage
import SFUIKitDesign

/// Notebook library: search and switch notebooks, with secondary actions in a menu.
final class BookshelfDrawerView: UIView {
    private let scrim = UIView()
    private let panel = UIView()
    private let panelGlass = SFGlassMaterialView(shape: .rightCorners(24), fallbackColor: .systemGroupedBackground, showsFallbackBorder: false)
    private let listStack = UIStackView()
    private let library = NotebookLibraryStore()
    private let searchField = UISearchTextField()
    private var notebooks: [SFNotebookMeta] = []
    private var panelLeading: NSLayoutConstraint?
    private(set) var isDocked = false
    static let dockedWidth: CGFloat = 300

    var activeNotebookId: String = "default-ipad-notebook"
    var isOpenInWorkspace: ((String) -> Bool)?
    var onSelectNotebook: ((SFNotebookMeta) -> Void)?
    var onCreateNotebook: ((String, String) -> Void)?
    var onRenameNotebook: ((SFNotebookMeta) -> Void)?
    var onDeleteNotebook: ((SFNotebookMeta) -> Void)?
    var onImportMathnote: (() -> Void)?
    var onOpenProblemBank: (() -> Void)?
    var onOpenWebDav: (() -> Void)?
    var onOpenPaperSettings: (() -> Void)?
    var onOpenAppSettings: (() -> Void)?
    var onRequestAlert: ((SFGlassDialog) -> Void)?
    var onDockedWidthChanged: ((CGFloat) -> Void)?

    private(set) var isOpen = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true

        scrim.translatesAutoresizingMaskIntoConstraints = false
        scrim.backgroundColor = UIColor.black.withAlphaComponent(0.28)
        scrim.alpha = 0
        scrim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissDrawer)))
        addSubview(scrim)

        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.backgroundColor = .clear
        panel.layer.cornerRadius = 24
        panel.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        panel.layer.cornerCurve = .continuous
        panel.layer.shadowColor = UIColor.black.cgColor
        panel.layer.shadowOpacity = SFDesignTokens.usesNativeGlass ? 0 : 0.18
        panel.layer.shadowRadius = 20
        panel.layer.shadowOffset = CGSize(width: 6, height: 0)
        panel.accessibilityViewIsModal = true
        addSubview(panel)
        panelGlass.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(panelGlass)

        let titleLabel = UILabel()
        titleLabel.text = "SampiFolio"
        titleLabel.font = .preferredFont(forTextStyle: .title2)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.accessibilityTraits = .header

        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeBtn.tintColor = .secondaryLabel
        closeBtn.accessibilityLabel = "关闭书架"
        closeBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        closeBtn.addAction(UIAction { [weak self] _ in self?.dismissDrawer() }, for: .touchUpInside)

        let libraryMenu = UIButton(type: .system)
        libraryMenu.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        libraryMenu.accessibilityLabel = "书架更多操作"
        libraryMenu.widthAnchor.constraint(equalToConstant: 44).isActive = true
        libraryMenu.heightAnchor.constraint(equalToConstant: 44).isActive = true
        libraryMenu.showsMenuAsPrimaryAction = true
        libraryMenu.menu = UIMenu(children: [
            UIAction(title: "纸张设置", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                self?.dismissDrawer(); self?.onOpenPaperSettings?()
            },
            UIAction(title: "题库与错题", image: UIImage(systemName: "checklist")) { [weak self] _ in
                self?.dismissDrawer(); self?.onOpenProblemBank?()
            },
            UIAction(title: "WebDAV 同步", image: UIImage(systemName: "icloud")) { [weak self] _ in
                self?.dismissDrawer(); self?.onOpenWebDav?()
            },
            UIAction(title: "应用设置", image: UIImage(systemName: "gearshape.fill")) { [weak self] _ in
                self?.dismissDrawer(); self?.onOpenAppSettings?()
            }
        ])
        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), libraryMenu, closeBtn])
        header.alignment = .center

        let newBtn = makePrimaryBtn("新建笔记", symbol: "plus", color: SFDesignTokens.primaryFill, fg: .white) { [weak self] in
            self?.promptNewNotebook()
        }
        let importBtn = makePrimaryBtn("导入", symbol: "square.and.arrow.down", color: SFDesignTokens.subtleFill, fg: .label) { [weak self] in
            self?.dismissDrawer()
            self?.onImportMathnote?()
        }
        let topActions = SFAdaptiveActionStack(arrangedSubviews: [newBtn, importBtn])
        topActions.minimumHorizontalWidth = 280
        topActions.spacing = 8
        topActions.distribution = .fillEqually

        searchField.placeholder = "搜索笔记本或学科"
        searchField.accessibilityLabel = "搜索笔记本或学科"
        searchField.autocorrectionType = .no
        searchField.addAction(UIAction { [weak self] _ in self?.renderNotebooks() }, for: .editingChanged)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        listStack.axis = .vertical
        listStack.spacing = 8
        listStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(listStack)

        let root = UIStackView(arrangedSubviews: [header, searchField, topActions, scroll])
        root.axis = .vertical
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        panelGlass.contentView.addSubview(root)

        let leading = panel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -360)
        panelLeading = leading
        let preferredWidth = panel.widthAnchor.constraint(equalToConstant: Self.dockedWidth)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            panelGlass.topAnchor.constraint(equalTo: panel.topAnchor),
            panelGlass.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            panelGlass.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            panelGlass.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            scrim.topAnchor.constraint(equalTo: topAnchor),
            scrim.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrim.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: trailingAnchor),

            leading,
            panel.topAnchor.constraint(equalTo: topAnchor),
            panel.bottomAnchor.constraint(equalTo: bottomAnchor),
            preferredWidth,
            panel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),

            root.topAnchor.constraint(equalTo: panel.safeAreaLayoutGuide.topAnchor, constant: 16),
            root.bottomAnchor.constraint(equalTo: panel.keyboardLayoutGuide.topAnchor, constant: -16),
            root.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -16),

            listStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            listStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func presentDrawer() {
        reloadList()
        isOpen = true
        isHidden = false
        onDockedWidthChanged?(isDocked ? Self.dockedWidth : 0)
        layoutIfNeeded()
        panelLeading?.constant = 0
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.scrim.alpha = self.isDocked ? 0 : 1
            self.layoutIfNeeded()
        }
    }

    @objc func dismissDrawer() {
        isOpen = false
        onDockedWidthChanged?(0)
        searchField.resignFirstResponder()
        panelLeading?.constant = -360
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.2, delay: 0, options: [.curveEaseIn, .beginFromCurrentState, .allowUserInteraction]) {
            self.scrim.alpha = 0
            self.layoutIfNeeded()
        } completion: { _ in
            if !self.isOpen { self.isHidden = true }
        }
    }

    func updatePresentation(canDock: Bool) {
        guard isDocked != canDock else { return }
        isDocked = canDock
        panel.accessibilityViewIsModal = !canDock
        panel.layer.cornerRadius = canDock ? 0 : 24
        SFDesignTokens.configureGlassShape(panelGlass, shape: .rightCorners(canDock ? 0 : 24))
        panel.layer.shadowOpacity = (canDock || SFDesignTokens.usesNativeGlass) ? 0 : 0.18
        scrim.alpha = isOpen && !canDock ? 1 : 0
        onDockedWidthChanged?(isOpen && canDock ? Self.dockedWidth : 0)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isOpen && isDocked && !panel.frame.contains(point) { return nil }
        return super.hitTest(point, with: event)
    }

    func reloadList() {
        notebooks = library.loadNotebooks()
        renderNotebooks()
    }

    private func renderNotebooks() {
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let query = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let books = query.isEmpty ? notebooks : notebooks.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.subject.localizedCaseInsensitiveContains(query)
        }
        let heading = UILabel()
        heading.text = query.isEmpty ? "我的笔记本  ·  \(books.count)" : "搜索结果  ·  \(books.count)"
        heading.font = .preferredFont(forTextStyle: .subheadline)
        heading.adjustsFontForContentSizeCategory = true
        heading.textColor = .secondaryLabel
        listStack.addArrangedSubview(heading)

        if books.isEmpty {
            let empty = UILabel()
            empty.text = query.isEmpty ? "还没有笔记本。轻点“新建笔记”开始。" : "没有找到匹配的笔记本。"
            empty.font = .preferredFont(forTextStyle: .body)
            empty.adjustsFontForContentSizeCategory = true
            empty.textColor = .secondaryLabel
            empty.numberOfLines = 0
            listStack.addArrangedSubview(empty)
            return
        }
        for meta in books {
            let isCurrent = meta.id == activeNotebookId
            let row = UIButton(type: .system)
            row.backgroundColor = .clear
            row.accessibilityLabel = "\(meta.title)，\(meta.subject)" + (isCurrent ? "，当前笔记本" : "")
            row.accessibilityHint = "轻点打开笔记本"
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true

            let cover = UIView()
            cover.backgroundColor = Self.coverColor(meta.cover)
            cover.layer.cornerRadius = 7
            cover.layer.cornerCurve = .continuous
            cover.widthAnchor.constraint(equalToConstant: 38).isActive = true
            cover.heightAnchor.constraint(equalToConstant: 50).isActive = true

            let title = UILabel()
            title.text = meta.title
            title.font = .preferredFont(forTextStyle: .headline)
            title.adjustsFontForContentSizeCategory = true
            title.numberOfLines = 0
            let details = UILabel()
            details.text = "\(meta.subject) · \(meta.paperStyle.displayName)" + (isCurrent ? " · 当前" : "")
            details.font = .preferredFont(forTextStyle: .footnote)
            details.adjustsFontForContentSizeCategory = true
            details.textColor = .secondaryLabel
            details.numberOfLines = 0
            let labels = UIStackView(arrangedSubviews: [title, details])
            labels.axis = .vertical
            labels.spacing = 4
            let content = UIStackView(arrangedSubviews: [cover, labels])
            content.alignment = .center
            content.spacing = 12
            content.isUserInteractionEnabled = false
            content.isAccessibilityElement = false
            content.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 12),
                content.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -4),
                content.topAnchor.constraint(equalTo: row.topAnchor, constant: 10),
                content.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -10)
            ])
            row.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                if !self.isDocked { self.dismissDrawer() }
                self.onSelectNotebook?(meta)
            }, for: .touchUpInside)
            let notebookMenu = UIMenu(children: [
                UIAction(title: "重命名 / 修改学科", image: UIImage(systemName: "pencil")) { [weak self] _ in
                    self?.dismissDrawer()
                    self?.onRenameNotebook?(meta)
                },
                UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    guard let self = self else { return }
                    if meta.id == self.activeNotebookId || self.isOpenInWorkspace?(meta.id) == true {
                        let a = SFGlassDialog(title: "无法删除", message: "请先关闭或切换到其他笔记。", preferredStyle: .alert)
                        a.addAction(SFDialogAction(title: "好", style: .default))
                        self.onRequestAlert?(a)
                    } else {
                        let alert = SFGlassDialog(title: "删除笔记本？", message: "将删除“\(meta.title)”的本地笔记和相关数据。", preferredStyle: .alert)
                        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
                        alert.addAction(SFDialogAction(title: "删除", style: .destructive) { [weak self] _ in
                            guard let self = self else { return }
                            guard meta.id != self.activeNotebookId, self.isOpenInWorkspace?(meta.id) != true else {
                                let warning = SFGlassDialog(title: "无法删除", message: "请先关闭或切换到其他笔记。", preferredStyle: .alert)
                                warning.addAction(SFDialogAction(title: "好", style: .default))
                                self.onRequestAlert?(warning)
                                return
                            }
                            self.onDeleteNotebook?(meta)
                            self.reloadList()
                        })
                        self.onRequestAlert?(alert)
                    }
                }
            ])
            row.menu = notebookMenu
            let menuButton = UIButton(type: .system)
            menuButton.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
            menuButton.accessibilityLabel = "\(meta.title)，更多操作"
            menuButton.showsMenuAsPrimaryAction = true
            menuButton.menu = notebookMenu
            menuButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
            menuButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
            let rowContainer = UIStackView(arrangedSubviews: [row, menuButton])
            rowContainer.alignment = .center
            rowContainer.spacing = 4
            rowContainer.backgroundColor = isCurrent ? SFDesignTokens.accent.withAlphaComponent(0.14) : .clear
            rowContainer.layer.cornerRadius = 16
            rowContainer.layer.cornerCurve = .continuous
            listStack.addArrangedSubview(rowContainer)
        }
    }

    private func promptNewNotebook() {
        let alert = SFGlassDialog(title: "新建笔记", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "标题（如：导数专题）" }
        alert.addTextField { $0.placeholder = "学科（如：高等数学）" }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "创建", style: .default) { [weak self, weak alert] _ in
            let title = alert?.textFields?[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let subject = alert?.textFields?[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self?.dismissDrawer()
            self?.onCreateNotebook?(title.isEmpty ? "新建笔记" : title, subject.isEmpty ? "数学" : subject)
        })
        onRequestAlert?(alert)
    }

    private func makePrimaryBtn(_ title: String, symbol: String, color: UIColor, fg: UIColor, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = title
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        config.imagePadding = 6
        config.baseBackgroundColor = color
        config.baseForegroundColor = fg
        config.cornerStyle = .large
        b.configuration = config
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    private static func coverColor(_ cover: SFBookCover) -> UIColor {
        switch cover {
        case .navy: return UIColor(red: 0.14, green: 0.25, blue: 0.48, alpha: 1.0)
        case .emerald: return UIColor(red: 0.08, green: 0.49, blue: 0.33, alpha: 1.0)
        case .burgundy: return UIColor(red: 0.56, green: 0.14, blue: 0.22, alpha: 1.0)
        case .amber: return UIColor(red: 0.80, green: 0.48, blue: 0.09, alpha: 1.0)
        case .slate: return UIColor(red: 0.36, green: 0.42, blue: 0.49, alpha: 1.0)
        }
    }
}

/// Preserve the two groups and their controls while a sheet becomes a narrow dock.
private final class HubColumns: UIStackView {
    let first = UIStackView()
    let second = UIStackView()

    init(rowSpacing: CGFloat) {
        super.init(frame: .zero)
        accessibilityIdentifier = "hub.columns"
        translatesAutoresizingMaskIntoConstraints = false
        axis = .vertical
        spacing = 18
        for group in [first, second] {
            group.axis = .vertical
            group.spacing = rowSpacing
            addArrangedSubview(group)
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layoutSubviews() {
        let wide = bounds.width >= 680 && traitCollection.preferredContentSizeCategory <= .extraLarge
        let next: NSLayoutConstraint.Axis = wide ? .horizontal : .vertical
        if axis != next {
            axis = next
            distribution = wide ? .fillEqually : .fill
            alignment = wide ? .top : .fill
        }
        super.layoutSubviews()
    }
}

/// Right-edge Insert Hub matching Android `InsertHubSheet` layout & sections.
final class InsertHubViewController: UIViewController {
    enum Item {
        case tape, paste, image, text, excalidraw, formula, formulaLibrary, scientificCalc, calculator, geogebra, ggbFile, pdf, refPDF, video, slidev, ocrFormula, ocrText
    }

    var isEmbedded = false
    var onSelect: ((Item) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "插入到画布"
        SFDesignTokens.styleForm(view)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let columns = HubColumns(rowSpacing: 10)
        var stack = columns.first
        scroll.addSubview(columns)
        view.addSubview(scroll)

        let scale = view.traitCollection.displayScale
        stack.addArrangedSubview(SFGlassComponents.section("常用工具", icon: "slider.horizontal.3"))
        stack.addArrangedSubview(SFGlassComponents.card([
            makeRow(icon: "rectangle.fill", tint: .systemOrange, title: "答案胶带", subtitle: "点击揭晓 / 遮盖答案", item: .tape),
            makeRow(icon: "doc.on.clipboard", tint: SFDesignTokens.accent, title: "剪贴板粘贴", subtitle: "自动识别图片 / LaTeX 公式 / 文本", item: .paste),
            makeRow(icon: "photo", tint: SFDesignTokens.accent, title: "插入图片", subtitle: "从文件选取并缩放", item: .image),
            makeRow(icon: "doc.text", tint: SFDesignTokens.accent, title: "文本注释", subtitle: "点击画布位置插入文本卡", item: .text)
        ], separatorLeading: 60, displayScale: scale))

        let mediaHeader = SFGlassComponents.section("多媒体与文档", icon: "play.circle")
        stack.addArrangedSubview(mediaHeader)
        stack.setCustomSpacing(16, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
        stack.addArrangedSubview(SFGlassComponents.card([
            makeRow(icon: "doc.richtext", tint: .systemRed, title: "导入 PDF 讲义", subtitle: "在 PDF 页面上书写和批注", item: .pdf),
            makeRow(icon: "rectangle.stack", tint: SFDesignTokens.accentIndigo, title: "参考 PDF 浮窗", subtitle: "可拖拽缩放独立阅读窗口", item: .refPDF),
            makeRow(icon: "play.circle", tint: SFDesignTokens.accentIndigo, title: "视频笔记卡片", subtitle: "浮动视频播放窗口", item: .video),
            makeRow(icon: "rectangle.on.rectangle.angled", tint: SFDesignTokens.accentIndigo, title: "Slidev 课件批注", subtitle: "逐页独立手写批注层", item: .slidev)
        ], separatorLeading: 60, displayScale: scale))

        stack = columns.second
        stack.addArrangedSubview(SFGlassComponents.section("数学与科学", icon: "sum"))
        stack.addArrangedSubview(SFGlassComponents.card([
            makeRow(icon: "square.on.circle", tint: SFDesignTokens.accent, title: "Excalidraw 元件库", subtitle: "坐标系 / 数轴 / 单位圆 / 立体几何", item: .excalidraw),
            makeRow(icon: "sum", tint: SFDesignTokens.accent, title: "LaTeX 公式", subtitle: "KaTeX 矢量公式卡片", item: .formula),
            makeRow(icon: "books.vertical", tint: SFDesignTokens.accentIndigo, title: "公式速查库 (20 表)", subtitle: "按学段浏览，支持拼音检索和导入", item: .formulaLibrary),
            makeRow(icon: "plus.slash.minus", tint: SFDesignTokens.accent, title: "科学计算器", subtitle: "在浮窗中计算三角函数和对数", item: .scientificCalc),
            makeRow(icon: "chart.xyaxis.line", tint: SFDesignTokens.accentIndigo, title: "计算器与绘图工作台", subtitle: "求导 / 积分 / 函数图像", item: .calculator),
            makeRow(icon: "globe", tint: .systemPurple, title: "离线 GeoGebra", subtitle: "动态几何浮动窗口", item: .geogebra),
            makeRow(icon: "doc.badge.arrow.up", tint: .systemPurple, title: "导入 .ggb 文件", subtitle: "在 GeoGebra 浮窗中打开", item: .ggbFile)
        ], separatorLeading: 60, displayScale: scale))

        let ocrHeader = SFGlassComponents.section("手写识别", icon: "text.viewfinder")
        stack.addArrangedSubview(ocrHeader)
        stack.setCustomSpacing(16, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
        stack.addArrangedSubview(SFGlassComponents.card([
            makeRow(icon: "function", tint: SFDesignTokens.accentIndigo, title: "手写转公式", subtitle: "识别当前画布内容为 LaTeX", item: .ocrFormula),
            makeRow(icon: "text.viewfinder", tint: SFDesignTokens.accentIndigo, title: "手写转文字", subtitle: "识别当前画布内容为文本", item: .ocrText)
        ], separatorLeading: 60, displayScale: scale))

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            columns.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            columns.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            columns.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            columns.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            columns.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    private func makeRow(icon: String, tint: UIColor, title: String, subtitle: String, item: Item) -> UIButton {
        let btn = UIButton(type: .system)
        btn.backgroundColor = .clear
        btn.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
        btn.accessibilityLabel = title
        btn.accessibilityHint = subtitle

        let badge = SFDesignTokens.makeIconBadge(symbol: icon, tint: tint, size: 32)
        badge.isUserInteractionEnabled = false

        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.isUserInteractionEnabled = false
        let tLabel = UILabel()
        tLabel.text = title
        tLabel.font = .preferredFont(forTextStyle: .body)
        tLabel.adjustsFontForContentSizeCategory = true
        tLabel.numberOfLines = 0
        tLabel.textColor = .label
        let sLabel = UILabel()
        sLabel.text = subtitle
        sLabel.font = .preferredFont(forTextStyle: .footnote)
        sLabel.adjustsFontForContentSizeCategory = true
        sLabel.numberOfLines = 0
        sLabel.textColor = .secondaryLabel
        textStack.addArrangedSubview(tLabel)
        textStack.addArrangedSubview(sLabel)

        let chevron = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
        chevron.tintColor = .tertiaryLabel
        chevron.isUserInteractionEnabled = false

        let row = UIStackView(arrangedSubviews: [badge, textStack, chevron])
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        btn.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: btn.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: btn.bottomAnchor, constant: -8)
        ])
        btn.configurationUpdateHandler = { b in row.alpha = b.isHighlighted ? 0.5 : 1 }

        btn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let callback = self.onSelect
            if self.isEmbedded {
                callback?(item)
            } else {
                self.dismiss(animated: true) { callback?(item) }
            }
        }, for: .touchUpInside)
        return btn
    }
}

/// More Hub matching Android `MoreHubSheet` layout:
/// Export PNG, Focus Mode, Backup/Restore .mathnote, Collab, WebDAV, Problem Bank, Paper, Rename,
/// Tape bulk actions, Classroom tools, and Pencil-only toggle.
final class MoreHubViewController: UIViewController {
    enum Action {
        case exportPDF
        case exportAllPDF
        case exportPNG
        case toggleCompare
        case toggleFocusMode
        case exportMathnote
        case importMathnote
        case openCollab
        case openWebDav
        case openProblemBank
        case openResourceCenter
        case openFormulaLibrary
        case openPaperSettings
        case openAppSettings
        case renameNotebook
        case openScratchpad
        case openScientificCalc
        case openTimer
        case openSpotlight
        case toggleProjectionFitMode
        case tapeHideAll
        case tapeRevealAll
        case tapeClearAll
        case togglePencilOnly(Bool)
        case togglePerfHUD(Bool)
    }

    var isEmbedded = false
    var pencilOnlyMode = false
    var showPerfHUD = false
    var tapeCount = 0
    var onAction: ((Action) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "更多"
        SFDesignTokens.styleForm(view)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let columns = HubColumns(rowSpacing: 10)
        var stack = columns.first
        scroll.addSubview(columns)
        view.addSubview(scroll)

        stack.addArrangedSubview(SFGlassComponents.section("导出与备份", icon: "square.and.arrow.up"))
        stack.addArrangedSubview(makeCardRow([
            ("doc.richtext", "导出当前页 PDF", .label, .exportPDF),
            ("doc.on.doc", "导出整本 PDF", .label, .exportAllPDF),
            ("photo.on.rectangle", "导出当前页 PNG", .label, .exportPNG),
            ("square.and.arrow.up", "备份 .mathnote", .label, .exportMathnote),
            ("square.and.arrow.down", "恢复 .mathnote", .label, .importMathnote),
            ("icloud", "WebDAV 同步", SFDesignTokens.accent, .openWebDav)
        ]))

        let noteSection = SFGlassComponents.section("当前笔记", icon: "note.text")
        stack.addArrangedSubview(noteSection)
        stack.setCustomSpacing(16, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
        stack.addArrangedSubview(makeCardRow([
            ("books.vertical", "资源中心", .label, .openResourceCenter),
            ("sum", "公式速查库", .label, .openFormulaLibrary),
            ("checklist", "题库与错题本", .label, .openProblemBank),
            ("square.and.pencil", "重命名笔记", .label, .renameNotebook),
            ("slider.horizontal.3", "纸张与底纸", .label, .openPaperSettings),
            ("gearshape.fill", "应用设置", SFDesignTokens.accent, .openAppSettings)
        ]))

        stack = columns.second
        stack.addArrangedSubview(SFGlassComponents.section("工作区", icon: "rectangle.split.2x1"))
        stack.addArrangedSubview(makeCardRow([
            ("rectangle.split.2x1", "左右分屏对照", .label, .toggleCompare),
            ("arrow.up.left.and.arrow.down.right", "专注全屏书写", .label, .toggleFocusMode),
            ("person.2", "局域网协作", .label, .openCollab),
            ("airplayvideo", "切换投影比例", .label, .toggleProjectionFitMode)
        ]))

        // Classroom helpers
        let classSection = SFGlassComponents.section("课堂辅助", icon: "timer")
        stack.addArrangedSubview(classSection)
        stack.setCustomSpacing(16, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
        stack.addArrangedSubview(makeCardRow([
            ("plus.slash.minus", "科学计算器", .label, .openScientificCalc),
            ("note.text", "随堂草稿纸", .label, .openScratchpad),
            ("timer", "课堂计时器", .label, .openTimer),
            ("flashlight.on.fill", "聚光灯演示", .label, .openSpotlight)
        ]))

        // Tape bulk controls if present on page
        if tapeCount > 0 {
            stack.addArrangedSubview(SFGlassComponents.section("本页答案胶带（\(tapeCount) 条）", icon: "rectangle.fill"))
            let tapeRow = UIStackView(arrangedSubviews: [
                makeTextPill("全部盖上", color: .label, action: .tapeHideAll),
                makeTextPill("全部揭开", color: SFDesignTokens.accent, action: .tapeRevealAll),
                makeTextPill("清除本页", color: .systemRed, action: .tapeClearAll)
            ])
            tapeRow.spacing = 8
            tapeRow.distribution = .fillEqually
            stack.addArrangedSubview(tapeRow)
        }

        // Preference & developer switches unified in one calm benchmark card
        let prefSection = SFGlassComponents.section("偏好与调试", icon: "slider.horizontal.3")
        stack.addArrangedSubview(prefSection)
        stack.setCustomSpacing(16, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
        stack.addArrangedSubview(SFGlassComponents.card([
            SFGlassComponents.toggle(
                "仅 Apple Pencil 书写",
                icon: "pencil",
                subtitle: "手指仅用于平移与缩放",
                value: pencilOnlyMode,
                hint: "开启后手指仅用于平移与双指缩放"
            ) { [weak self] on in
                self?.onAction?(.togglePencilOnly(on))
            },
            SFGlassComponents.toggle(
                "性能与内存 HUD",
                icon: "chart.xyaxis.line",
                subtitle: "显示 FPS、瓦片数、内存与 WAL",
                value: showPerfHUD,
                hint: "显示 FPS、瓦片数、物理内存、ONNX 驻留与 WAL 体积"
            ) { [weak self] on in
                self?.onAction?(.togglePerfHUD(on))
            }
        ], separatorLeading: 50, displayScale: view.traitCollection.displayScale))

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            columns.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            columns.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            columns.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            columns.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            columns.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    private func makeSectionHeader(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .preferredFont(forTextStyle: .subheadline)
        l.adjustsFontForContentSizeCategory = true
        l.textColor = .secondaryLabel
        return l
    }

    private func makeCardRow(_ items: [(String, String, UIColor, Action)]) -> UIView {
        let rows: [UIView] = items.map { symbol, title, tint, action in
            SFGlassComponents.navigation(title, icon: symbol, iconTint: tint) { [weak self] in
                guard let self = self else { return }
                let callback = self.onAction
                if self.isEmbedded {
                    callback?(action)
                } else {
                    self.dismiss(animated: true) { callback?(action) }
                }
            }
        }
        return SFGlassComponents.card(rows, separatorLeading: 50, displayScale: view.traitCollection.displayScale)
    }

    private func makeTextPill(_ title: String, color: UIColor, action: Action) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.setTitleColor(color, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        b.backgroundColor = SFDesignTokens.surfaceElevated
        b.layer.cornerRadius = 10
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let callback = self.onAction
            if self.isEmbedded {
                callback?(action)
            } else {
                self.dismiss(animated: true) { callback?(action) }
            }
        }, for: .touchUpInside)
        return b
    }
}

/// Non-modal right-edge docked panel host aligned with Android `sideSheet` on wide landscape iPads.
/// Keeps the Metal canvas interactive beside it and supports pinning while inserting multiple items.
final class SideDockedPanelHostView: UIView {
    private let glass = SFGlassPanelView()
    private let titleLabel = UILabel()
    private let pinBtn = UIButton(type: .system)
    private let contentContainer = UIView()
    private weak var embeddedVC: UIViewController?

    private(set) var isPinned = false {
        didSet {
            pinBtn.setImage(UIImage(systemName: isPinned ? "pin.fill" : "pin"), for: .normal)
            pinBtn.tintColor = isPinned ? SFDesignTokens.accent : .secondaryLabel
            pinBtn.accessibilityValue = isPinned ? "已固定" : "未固定"
        }
    }
    var isShowing: Bool { !isHidden }
    var onVisibilityChanged: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        backgroundColor = .clear
        if !SFDesignTokens.usesNativeGlass {
            layer.cornerRadius = 34
            layer.cornerCurve = .continuous
            SFDesignTokens.applyFloatingShadow(to: self, opacity: 0.10, radius: 18, offsetY: 6)
        }
        addSubview(glass)

        titleLabel.font = .preferredFont(forTextStyle: .title3)
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.72
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.accessibilityTraits = .header

        pinBtn.setImage(UIImage(systemName: "pin"), for: .normal)
        pinBtn.tintColor = .secondaryLabel
        pinBtn.accessibilityLabel = "固定侧边面板"
        pinBtn.accessibilityValue = "未固定"
        pinBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        pinBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        pinBtn.addAction(UIAction { [weak self] _ in
            self?.isPinned.toggle()
        }, for: .touchUpInside)

        let closeBtn = UIButton(type: .close)
        closeBtn.tintColor = .secondaryLabel
        closeBtn.accessibilityLabel = "关闭侧边面板"
        closeBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        closeBtn.addAction(UIAction { [weak self] _ in self?.hide() }, for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), pinBtn, closeBtn])
        header.alignment = .center
        header.spacing = 4
        header.translatesAutoresizingMaskIntoConstraints = false

        let sep = UIView()
        sep.backgroundColor = UIColor.separator.withAlphaComponent(0.4)
        sep.translatesAutoresizingMaskIntoConstraints = false

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.layer.cornerRadius = SFDesignTokens.cornerCard
        contentContainer.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        contentContainer.clipsToBounds = true

        glass.contentView.addSubview(header)
        glass.contentView.addSubview(sep)
        glass.contentView.addSubview(contentContainer)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

            sep.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            sep.leadingAnchor.constraint(equalTo: leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)),

            contentContainer.topAnchor.constraint(equalTo: sep.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func show(_ vc: UIViewController, title: String, in parent: UIViewController) {
        clearEmbedded()
        titleLabel.text = title
        parent.addChild(vc)
        vc.loadViewIfNeeded()
        vc.view.backgroundColor = .clear
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(vc.view)
        NSLayoutConstraint.activate([
            vc.view.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            vc.view.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
            vc.view.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            vc.view.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor)
        ])
        vc.didMove(toParent: parent)
        embeddedVC = vc
        isHidden = false
        onVisibilityChanged?(true)
    }

    func hide() {
        guard !isHidden else { return }
        clearEmbedded()
        isHidden = true
        onVisibilityChanged?(false)
    }

    func hideIfUnpinned() {
        if !isPinned { hide() }
    }

    private func clearEmbedded() {
        if let vc = embeddedVC {
            vc.willMove(toParent: nil)
            vc.view.removeFromSuperview()
            vc.removeFromParent()
            embeddedVC = nil
        }
    }
}
