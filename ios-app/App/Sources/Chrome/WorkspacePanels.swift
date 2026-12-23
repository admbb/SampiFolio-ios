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

/// Insert Hub (V14 §19): 4 hot tiles + 2-column math & media grid, single compositional layout,
/// local drag/drop reordering & 1:1 cross-hot swapping, zero SwiftUI.
final class InsertHubViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    enum Item: String, CaseIterable {
        case tape, paste, image, text, excalidraw, formula, formulaLibrary, scientificCalc, calculator, geogebra, ggbFile, pdf, refPDF, video, slidev, ocrFormula, ocrText
    }

    private static let hotReuseID = "insert.hot"
    private static let rowReuseID = "insert.row"
    private static let headerReuseID = "insert.header"

    var isEmbedded = false
    var onSelect: ((Item) -> Void)?

    private var layoutState: SFInsertHubLayoutState = SFInsertHubLayoutStore.load()
    private var dragSnapshot: SFInsertHubLayoutState?
    private var layoutObserver: NSObjectProtocol?
    private var collectionView: UICollectionView!
    private var sheetCloseBtn: UIButton?
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "插入到画布"
        preferredContentSize = CGSize(width: 360, height: 570)
        view.backgroundColor = .clear

        let layout = makeLayout()
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = false
        collectionView.showsVerticalScrollIndicator = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.register(InsertHotCell.self, forCellWithReuseIdentifier: Self.hotReuseID)
        collectionView.register(InsertRowCell.self, forCellWithReuseIdentifier: Self.rowReuseID)
        collectionView.register(InsertSectionHeaderView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: Self.headerReuseID)

        if !isEmbedded {
            // Standalone sheet presentation gets the same 52pt minimal header (no pin, no divider).
            let glass = SFGlassMaterialView(shape: .rounded(24), fallbackColor: .systemGroupedBackground, showsFallbackBorder: false)
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.isUserInteractionEnabled = false
            view.addSubview(glass)

            let titleLabel = UILabel()
            titleLabel.text = "插入到画布"
            titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
            titleLabel.textColor = .label
            titleLabel.accessibilityTraits = .header
            titleLabel.translatesAutoresizingMaskIntoConstraints = false

            let closeBtn = makeMinimalCloseButton()
            closeBtn.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
            closeBtn.translatesAutoresizingMaskIntoConstraints = false
            sheetCloseBtn = closeBtn

            view.addSubview(titleLabel)
            view.addSubview(closeBtn)
            view.addSubview(collectionView)

            NSLayoutConstraint.activate([
                glass.topAnchor.constraint(equalTo: view.topAnchor),
                glass.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                glass.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: view.trailingAnchor),

                titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                titleLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                titleLabel.heightAnchor.constraint(equalToConstant: 52),

                closeBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
                closeBtn.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
                closeBtn.widthAnchor.constraint(equalToConstant: 44),
                closeBtn.heightAnchor.constraint(equalToConstant: 44),

                collectionView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor),
                collectionView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
                collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        } else {
            view.addSubview(collectionView)
            NSLayoutConstraint.activate([
                collectionView.topAnchor.constraint(equalTo: view.topAnchor),
                collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        }

        layoutObserver = NotificationCenter.default.addObserver(forName: .sfInsertHubLayoutDidChange, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            if let next = note.object as? SFInsertHubLayoutState {
                self.layoutState = next
            } else {
                self.layoutState = SFInsertHubLayoutStore.load()
            }
            self.dragSnapshot = nil
            self.collectionView.reloadData()
            self.updateScrollability()
        }
    }

    deinit {
        if let layoutObserver { NotificationCenter.default.removeObserver(layoutObserver) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateScrollability()
    }

    private func updateScrollability() {
        collectionView.layoutIfNeeded()
        let contentH = collectionView.collectionViewLayout.collectionViewContentSize.height
        let viewH = collectionView.bounds.height
        let needsScroll = viewH > 0 && contentH > viewH + 2
        if collectionView.isScrollEnabled != needsScroll {
            collectionView.isScrollEnabled = needsScroll
        }
        if collectionView.alwaysBounceVertical != needsScroll {
            collectionView.alwaysBounceVertical = needsScroll
        }
    }

    private func makeMinimalCloseButton() -> UIButton {
        let btn = UIButton(type: .system)
        btn.accessibilityLabel = "关闭插入面板"
        let bg = UIView()
        bg.isUserInteractionEnabled = false
        bg.backgroundColor = UIColor.label.withAlphaComponent(0.06)
        bg.layer.cornerRadius = 16
        bg.layer.cornerCurve = .continuous
        bg.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        icon.tintColor = .secondaryLabel
        icon.isUserInteractionEnabled = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        btn.addSubview(bg)
        bg.addSubview(icon)
        NSLayoutConstraint.activate([
            bg.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
            bg.centerYAnchor.constraint(equalTo: btn.centerYAnchor),
            bg.widthAnchor.constraint(equalToConstant: 32),
            bg.heightAnchor.constraint(equalToConstant: 32),
            icon.centerXAnchor.constraint(equalTo: bg.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: bg.centerYAnchor)
        ])
        return btn
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIdx, env in
            guard let kind = SFInsertSectionKind.allCases[safe: sectionIdx] else { return nil }
            let axLarge = (self?.traitCollection.preferredContentSizeCategory ?? .large) >= .accessibilityMedium
            let width = env.container.effectiveContentSize.width
            let sideInset: CGFloat = 10
            let gap: CGFloat = 8
            if kind == .hot {
                let cols = (axLarge || width < 300) ? 2 : 4
                let tileH: CGFloat = axLarge ? 76 : 68
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0 / CGFloat(cols)), heightDimension: .absolute(tileH))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(tileH))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: cols)
                group.interItemSpacing = .fixed(gap)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = gap
                section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: sideInset, bottom: 0, trailing: sideInset)
                return section
            } else {
                let cols = (axLarge || width < 280) ? 1 : 2
                let rowH: CGFloat = axLarge ? 56 : 48
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0 / CGFloat(cols)), heightDimension: .absolute(rowH))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(rowH))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: cols)
                group.interItemSpacing = .fixed(gap)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = gap
                section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: sideInset, bottom: kind == .media ? 10 : 0, trailing: sideInset)
                let headerSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(32))
                let header = NSCollectionLayoutBoundarySupplementaryItem(layoutSize: headerSize, elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)
                section.boundarySupplementaryItems = [header]
                return section
            }
        }
    }

    // MARK: - DataSource & Delegate

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        SFInsertSectionKind.allCases.count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        let kind = SFInsertSectionKind.allCases[section]
        return layoutState.items(in: kind).count
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let view = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: Self.headerReuseID, for: indexPath) as! InsertSectionHeaderView
        view.titleLabel.text = SFInsertSectionKind.allCases[indexPath.section].title
        return view
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let kind = SFInsertSectionKind.allCases[indexPath.section]
        let rawID = layoutState.items(in: kind)[indexPath.item]
        let entry = SFInsertCatalog.entry(for: rawID)!
        let actions = makeAccessibilityActions(for: rawID, section: kind, index: indexPath.item)
        if kind == .hot {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.hotReuseID, for: indexPath) as! InsertHotCell
            cell.configure(with: entry, customActions: actions)
            return cell
        } else {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.rowReuseID, for: indexPath) as! InsertRowCell
            cell.configure(with: entry, customActions: actions)
            return cell
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let kind = SFInsertSectionKind.allCases[indexPath.section]
        let rawID = layoutState.items(in: kind)[indexPath.item]
        guard let item = Item(rawValue: rawID) else { return }
        let callback = onSelect
        if isEmbedded {
            callback?(item)
        } else {
            dismiss(animated: true) { callback?(item) }
        }
    }

    // MARK: - Local Drag & Drop (V14 §19.4)

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        let kind = SFInsertSectionKind.allCases[indexPath.section]
        let rawID = layoutState.items(in: kind)[indexPath.item]
        dragSnapshot = layoutState
        haptic.impactOccurred()
        let provider = NSItemProvider(object: rawID as NSString)
        let dragItem = UIDragItem(itemProvider: provider)
        dragItem.localObject = (rawID, kind)
        return [dragItem]
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: UIDragSession) {
        dragSnapshot = nil
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        guard session.localDragSession != nil, session.items.count == 1 else { return false }
        return session.items.first?.localObject is (String, SFInsertSectionKind)
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        guard let dragItem = session.items.first,
              let (_, sourceSection) = dragItem.localObject as? (String, SFInsertSectionKind),
              let dest = destinationIndexPath,
              let destSection = SFInsertSectionKind.allCases[safe: dest.section] else {
            return UICollectionViewDropProposal(operation: .cancel)
        }
        // Disallow free reordering between the two lower sections (math ↔ media).
        if sourceSection != .hot && destSection != .hot && sourceSection != destSection {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        if sourceSection == destSection {
            return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let item = coordinator.items.first,
              let (sourceID, sourceSection) = item.dragItem.localObject as? (String, SFInsertSectionKind),
              let dest = coordinator.destinationIndexPath,
              let destSection = SFInsertSectionKind.allCases[safe: dest.section],
              let snapshot = dragSnapshot ?? Optional(layoutState) else {
            return
        }
        let next: SFInsertHubLayoutState
        if sourceSection == destSection {
            next = snapshot.movingWithinSection(sourceID, section: sourceSection, toIndex: dest.item)
        } else if sourceSection == .hot {
            let otherList = snapshot.items(in: destSection)
            guard otherList.indices.contains(dest.item) else { return }
            next = snapshot.swappingAcrossHot(hotID: sourceID, otherID: otherList[dest.item])
        } else if destSection == .hot {
            let hotList = snapshot.items(in: .hot)
            guard hotList.indices.contains(dest.item) else { return }
            next = snapshot.swappingAcrossHot(hotID: hotList[dest.item], otherID: sourceID)
        } else {
            return
        }
        if SFInsertHubLayoutStore.save(next, expectedRevision: snapshot.revision) {
            layoutState = SFInsertHubLayoutStore.load()
            collectionView.reloadData()
        } else {
            // Revision conflict from another window: safely reload latest state.
            layoutState = SFInsertHubLayoutStore.load()
            collectionView.reloadData()
        }
        dragSnapshot = nil
    }

    private func makeAccessibilityActions(for rawID: String, section: SFInsertSectionKind, index: Int) -> [UIAccessibilityCustomAction] {
        var actions: [UIAccessibilityCustomAction] = []
        let count = layoutState.items(in: section).count
        if index > 0 {
            actions.append(UIAccessibilityCustomAction(name: "前移") { [weak self] _ in
                guard let self else { return false }
                let next = self.layoutState.movingWithinSection(rawID, section: section, toIndex: index - 1)
                return SFInsertHubLayoutStore.save(next, expectedRevision: self.layoutState.revision)
            })
        }
        if index + 1 < count {
            actions.append(UIAccessibilityCustomAction(name: "后移") { [weak self] _ in
                guard let self else { return false }
                let next = self.layoutState.movingWithinSection(rawID, section: section, toIndex: index + 1)
                return SFInsertHubLayoutStore.save(next, expectedRevision: self.layoutState.revision)
            })
        }
        if section != .hot {
            for (slot, hotID) in layoutState.hot.enumerated() {
                let hotName = SFInsertCatalog.entry(for: hotID)?.shortTitle ?? "高频 \(slot + 1)"
                actions.append(UIAccessibilityCustomAction(name: "替换高频第 \(slot + 1) 项（\(hotName)）") { [weak self] _ in
                    guard let self else { return false }
                    let next = self.layoutState.swappingAcrossHot(hotID: hotID, otherID: rawID)
                    return SFInsertHubLayoutStore.save(next, expectedRevision: self.layoutState.revision)
                })
            }
        }
        actions.append(UIAccessibilityCustomAction(name: "恢复默认排序") { _ in
            SFInsertHubLayoutStore.reset()
            return true
        })
        return actions
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

private final class InsertSectionHeaderView: UICollectionReusableView {
    let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .secondaryLabel
        titleLabel.accessibilityTraits = .header
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}

private final class InsertHotCell: UICollectionViewCell {
    private let card = UIView()
    private let iconView = UIImageView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.08)
                : UIColor.white.withAlphaComponent(0.62)
        }
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .label
        label.textAlignment = .center
        label.numberOfLines = 1
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        label.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [iconView, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),

            stack.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: card.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -4)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isHighlighted: Bool {
        didSet { card.alpha = isHighlighted ? 0.6 : 1.0 }
    }

    func configure(with entry: SFInsertCatalogEntry, customActions: [UIAccessibilityCustomAction]) {
        iconView.image = UIImage(systemName: entry.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .medium))
        iconView.tintColor = entry.tint
        label.text = entry.shortTitle
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = entry.fullTitle
        accessibilityHint = entry.hint
        accessibilityCustomActions = customActions
    }
}

private final class InsertRowCell: UICollectionViewCell {
    private let card = UIView()
    private let badge = UIView()
    private let iconView = UIImageView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.08)
                : UIColor.white.withAlphaComponent(0.62)
        }
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        badge.layer.cornerRadius = 8
        badge.layer.cornerCurve = .continuous
        badge.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(iconView)

        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .label
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        let row = UIStackView(arrangedSubviews: [badge, label])
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            badge.widthAnchor.constraint(equalToConstant: 28),
            badge.heightAnchor.constraint(equalToConstant: 28),
            iconView.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: badge.centerYAnchor),

            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: card.centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isHighlighted: Bool {
        didSet { card.alpha = isHighlighted ? 0.6 : 1.0 }
    }

    func configure(with entry: SFInsertCatalogEntry, customActions: [UIAccessibilityCustomAction]) {
        badge.backgroundColor = entry.tint.withAlphaComponent(0.14)
        iconView.image = UIImage(systemName: entry.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium))
        iconView.tintColor = entry.tint
        label.text = entry.shortTitle
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = entry.fullTitle
        accessibilityHint = entry.hint
        accessibilityCustomActions = customActions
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
    enum HeaderStyle {
        case standard
        case insertOnly
    }

    private let glass = SFGlassPanelView()
    private let titleLabel = UILabel()
    private let pinBtn = UIButton(type: .system)
    private let sep = UIView()
    private let contentContainer = UIView()
    private var headerStyle: HeaderStyle = .standard
    private var savedPinState: Bool = false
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
            header.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            header.heightAnchor.constraint(equalToConstant: 44),

            sep.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            sep.leadingAnchor.constraint(equalTo: leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)),

            contentContainer.topAnchor.constraint(equalTo: sep.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func show(_ vc: UIViewController, title: String, in parent: UIViewController, style: HeaderStyle = .standard) {
        if headerStyle == .standard && style == .insertOnly {
            savedPinState = isPinned
            isPinned = false
        } else if headerStyle == .insertOnly && style == .standard {
            isPinned = savedPinState
        }
        headerStyle = style
        let isInsert = (style == .insertOnly)
        pinBtn.isHidden = isInsert
        sep.isHidden = isInsert
        titleLabel.font = isInsert
            ? .systemFont(ofSize: 17, weight: .semibold)
            : .preferredFont(forTextStyle: .title3)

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
        if headerStyle == .insertOnly {
            headerStyle = .standard
            isPinned = savedPinState
            pinBtn.isHidden = false
            sep.isHidden = false
            titleLabel.font = .preferredFont(forTextStyle: .title3)
        }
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
