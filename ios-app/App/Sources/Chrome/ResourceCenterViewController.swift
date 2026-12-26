import UIKit
import UniformTypeIdentifiers
import SFModel
import SFStorage
import SFUIKitDesign

/// Unified 9-category Resource Center mirroring Android `ResourceCenter.kt`:
/// 最近 / 全部笔记 / 我的收藏 / 题型错题库 / 教学课件 / PDF 讲义 / GeoGebra / 元件库 / 视频资源.
final class ResourceCenterViewController: UIViewController, UIDropInteractionDelegate, UIScrollViewDelegate {
    enum Category: Int, CaseIterable {
        case recent = 0
        case all
        case favorites
        case problems
        case courses
        case pdf
        case geogebra
        case library
        case video

        var title: String {
            switch self {
            case .recent: return "最近"
            case .all: return "全部笔记"
            case .favorites: return "收藏"
            case .problems: return "题库错题"
            case .courses: return "教学课件"
            case .pdf: return "PDF 讲义"
            case .geogebra: return "GeoGebra"
            case .library: return "元件库"
            case .video: return "视频"
            }
        }
    }

    private enum SortMode: Int {
        case updatedDesc = 0
        case nameAsc = 1
        case subjectAsc = 2
    }

    private static let favoritesKey = "sf.notebooks.favorites"

    var isEmbedded: Bool = false
    var library = NotebookLibraryStore()
    var onSelectNotebook: ((SFNotebookMeta) -> Void)?
    var onCreateNotebook: (() -> Void)?
    var onDeleteNotebook: ((SFNotebookMeta) -> Void)?
    var onOpenTrash: (() -> Void)?
    var trashCount: Int = 0 {
        didSet { updateTrashButtonTitle() }
    }
    var isNotebookTrashed: ((String) -> Bool)?
    var onUpdateNotebookMeta: ((SFNotebookMeta) -> Void)?
    var onDropImportURL: ((URL) -> Void)?
    var onOpenProblemBank: (() -> Void)?
    var onOpenSlidev: (() -> Void)?
    var onImportPDF: (() -> Void)?
    var onOpenGeoGebra: (() -> Void)?
    var onOpenLibrary: (() -> Void)?
    var onOpenVideo: (() -> Void)?

    private let searchField = UITextField()
    private let catWrap = UIView()
    private let catScroll = UIScrollView()
    private let catStack = UIStackView()
    private let catFadeMask = CAGradientLayer()
    private let sectionHeader = UIView()
    private let sectionTitleLabel = UILabel()
    private let sortBtn = SFDesignTokens.button()
    private let trashBtn = SFDesignTokens.button()
    private let listStack = UIStackView()
    private let footerView = UIView()

    private var selectedCategory: Category = .recent
    private var sortMode: SortMode = .updatedDesc
    private var legacyFavorites: Set<String> = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "资源中心"
        SFDesignTokens.styleForm(view)

        legacyFavorites = Set(UserDefaults.standard.stringArray(forKey: Self.favoritesKey) ?? [])

        // 36 pt recessed search field with magnifyingglass leftView
        searchField.placeholder = "搜索笔记 / 学科 / 课件…"
        searchField.font = .systemFont(ofSize: 14, weight: .regular)
        searchField.textColor = .label
        searchField.clearButtonMode = .whileEditing
        searchField.autocapitalizationType = .none
        searchField.autocorrectionType = .no
        searchField.layer.cornerRadius = 10
        searchField.layer.cornerCurve = .continuous
        searchField.layer.borderWidth = 1
        let iconWrap = UIView(frame: CGRect(x: 0, y: 0, width: 34, height: 36))
        let icon = UIImageView(image: UIImage(
            systemName: "magnifyingglass",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        ))
        icon.tintColor = .secondaryLabel
        icon.contentMode = .scaleAspectFit
        icon.frame = CGRect(x: 10, y: 10, width: 16, height: 16)
        iconWrap.addSubview(icon)
        searchField.leftView = iconWrap
        searchField.leftViewMode = .always
        searchField.heightAnchor.constraint(equalToConstant: 36).isActive = true
        searchField.addAction(UIAction { [weak self] _ in self?.reloadContent() }, for: .editingChanged)

        // 32 pt category scroll with 28 pt capsule chips + 18 pt right-edge fade mask
        catWrap.translatesAutoresizingMaskIntoConstraints = false
        catWrap.heightAnchor.constraint(equalToConstant: 32).isActive = true
        catScroll.showsHorizontalScrollIndicator = true
        catScroll.delegate = self
        catScroll.translatesAutoresizingMaskIntoConstraints = false
        catWrap.addSubview(catScroll)
        catStack.spacing = 6
        catStack.alignment = .center
        catStack.translatesAutoresizingMaskIntoConstraints = false
        catScroll.addSubview(catStack)
        NSLayoutConstraint.activate([
            catScroll.topAnchor.constraint(equalTo: catWrap.topAnchor),
            catScroll.bottomAnchor.constraint(equalTo: catWrap.bottomAnchor),
            catScroll.leadingAnchor.constraint(equalTo: catWrap.leadingAnchor),
            catScroll.trailingAnchor.constraint(equalTo: catWrap.trailingAnchor),
            catStack.topAnchor.constraint(equalTo: catScroll.contentLayoutGuide.topAnchor),
            catStack.bottomAnchor.constraint(equalTo: catScroll.contentLayoutGuide.bottomAnchor),
            catStack.leadingAnchor.constraint(equalTo: catScroll.contentLayoutGuide.leadingAnchor),
            catStack.trailingAnchor.constraint(equalTo: catScroll.contentLayoutGuide.trailingAnchor, constant: -16),
            catStack.heightAnchor.constraint(equalTo: catScroll.frameLayoutGuide.heightAnchor)
        ])

        catFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        catFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        catFadeMask.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]

        for cat in Category.allCases {
            let b = SFDesignTokens.button()
            b.tag = cat.rawValue
            var cfg = UIButton.Configuration.filled()
            cfg.title = cat.title
            cfg.cornerStyle = .capsule
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
                var copy = attr
                copy.font = .systemFont(ofSize: 13, weight: .medium)
                return copy
            }
            b.configuration = cfg
            b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            b.titleLabel?.numberOfLines = 1
            b.titleLabel?.lineBreakMode = .byTruncatingTail
            b.setContentHuggingPriority(.required, for: .horizontal)
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            b.addAction(UIAction { [weak self] _ in
                self?.selectedCategory = cat
                self?.updateCategoryChips()
                self?.reloadContent()
            }, for: .touchUpInside)
            catStack.addArrangedSubview(b)
        }

        // 24 pt section count & sort header
        sectionHeader.translatesAutoresizingMaskIntoConstraints = false
        sectionHeader.heightAnchor.constraint(equalToConstant: 24).isActive = true
        sectionTitleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        sectionTitleLabel.textColor = .secondaryLabel
        sortBtn.setImage(UIImage(systemName: "arrow.up.arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)), for: .normal)
        sortBtn.tintColor = .secondaryLabel
        sortBtn.showsMenuAsPrimaryAction = true
        SFDesignTokens.applyIconInteraction(to: sortBtn, tooltip: "排序方式")
        updateSortMenu()
        trashBtn.tintColor = .secondaryLabel
        trashBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        trashBtn.setImage(UIImage(systemName: "trash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)), for: .normal)
        trashBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        trashBtn.addAction(UIAction { [weak self] _ in
            self?.invokeAction { $0.onOpenTrash?() }
        }, for: .touchUpInside)
        updateTrashButtonTitle()
        let hdrRow = UIStackView(arrangedSubviews: [sectionTitleLabel, UIView(), trashBtn, sortBtn])
        hdrRow.alignment = .center
        hdrRow.spacing = 6
        hdrRow.translatesAutoresizingMaskIntoConstraints = false
        sectionHeader.addSubview(hdrRow)
        NSLayoutConstraint.activate([
            hdrRow.topAnchor.constraint(equalTo: sectionHeader.topAnchor),
            hdrRow.bottomAnchor.constraint(equalTo: sectionHeader.bottomAnchor),
            hdrRow.leadingAnchor.constraint(equalTo: sectionHeader.leadingAnchor, constant: 2),
            hdrRow.trailingAnchor.constraint(equalTo: sectionHeader.trailingAnchor, constant: -2),
            sortBtn.widthAnchor.constraint(equalToConstant: 32),
            sortBtn.heightAnchor.constraint(equalToConstant: 24)
        ])

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        scroll.keyboardDismissMode = .onDrag
        listStack.axis = .vertical
        listStack.spacing = 10
        listStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(listStack)

        buildFooter()

        let topControls = UIStackView(arrangedSubviews: [searchField, catWrap, sectionHeader])
        topControls.axis = .vertical
        topControls.spacing = 8
        topControls.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(topControls)
        view.addSubview(scroll)
        view.addSubview(footerView)

        NSLayoutConstraint.activate([
            topControls.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            topControls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            topControls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            scroll.topAnchor.constraint(equalTo: topControls.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: footerView.topAnchor),

            footerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            listStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 4),
            listStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -18),
            listStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])

        updateAppearanceColors()
        updateCategoryChips()
        reloadContent()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateCategoryFadeMask()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateAppearanceColors()
        updateCategoryChips()
        reloadContent()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === catScroll {
            updateCategoryFadeMask()
        }
    }

    private func updateCategoryFadeMask() {
        let w = catWrap.bounds.width
        guard w > 24 else { return }
        catFadeMask.frame = catWrap.bounds
        let maxOffsetX = max(0, catScroll.contentSize.width - catScroll.bounds.width)
        let canScrollRight = maxOffsetX > 2 && catScroll.contentOffset.x < maxOffsetX - 2
        if canScrollRight {
            let fadeStart = NSNumber(value: Float(max(0.5, (w - 18) / w)))
            catFadeMask.locations = [0, fadeStart, 1]
            catWrap.layer.mask = catFadeMask
        } else {
            catWrap.layer.mask = nil
        }
    }

    private func updateAppearanceColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        searchField.backgroundColor = isDark
            ? .tertiarySystemFill
            : UIColor(red: 0.937, green: 0.945, blue: 0.953, alpha: 1.0)
        searchField.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        footerView.backgroundColor = SFDesignTokens.formBackground.withAlphaComponent(0.92)
    }

    private func buildFooter() {
        footerView.translatesAutoresizingMaskIntoConstraints = false
        let sep = UIView()
        sep.backgroundColor = SFDesignTokens.hairlineBorder
        sep.translatesAutoresizingMaskIntoConstraints = false
        footerView.addSubview(sep)

        let isDark = traitCollection.userInterfaceStyle == .dark
        let importBtn = SFDesignTokens.button()
        var impCfg = UIButton.Configuration.filled()
        impCfg.title = "导入文件"
        impCfg.image = UIImage(systemName: "square.and.arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        impCfg.imagePadding = 6
        impCfg.baseBackgroundColor = isDark ? .tertiarySystemFill : UIColor(red: 0.925, green: 0.933, blue: 0.922, alpha: 1.0)
        impCfg.baseForegroundColor = .label
        impCfg.cornerStyle = .capsule
        impCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 14, weight: .semibold)
            return copy
        }
        importBtn.configuration = impCfg
        importBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        importBtn.addAction(UIAction { [weak self] _ in
            self?.invokeAction { $0.onImportPDF?() }
        }, for: .touchUpInside)

        let newBtn = SFDesignTokens.button()
        var newCfg = UIButton.Configuration.filled()
        newCfg.title = "新建笔记"
        newCfg.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        newCfg.imagePadding = 6
        newCfg.baseBackgroundColor = SFDesignTokens.actionFill
        newCfg.baseForegroundColor = SFDesignTokens.onActionFill
        newCfg.cornerStyle = .capsule
        newCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 14, weight: .semibold)
            return copy
        }
        newBtn.configuration = newCfg
        newBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        newBtn.addAction(UIAction { [weak self] _ in
            self?.invokeAction { $0.onCreateNotebook?() }
        }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [importBtn, newBtn])
        row.axis = .horizontal
        row.spacing = 10
        row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        footerView.addSubview(row)

        NSLayoutConstraint.activate([
            sep.topAnchor.constraint(equalTo: footerView.topAnchor),
            sep.leadingAnchor.constraint(equalTo: footerView.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: footerView.trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 0.5),

            row.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 10),
            row.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -16),
            row.bottomAnchor.constraint(equalTo: footerView.bottomAnchor, constant: -12)
        ])
    }

    private func invokeAction(_ body: @escaping (ResourceCenterViewController) -> Void) {
        if !isEmbedded && presentingViewController != nil {
            dismiss(animated: true) { [weak self] in
                guard let self else { return }
                body(self)
            }
        } else {
            body(self)
        }
    }

    private func updateCategoryChips() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        for case let b as UIButton in catStack.arrangedSubviews {
            let active = b.tag == selectedCategory.rawValue
            var cfg = b.configuration ?? .filled()
            if active {
                cfg.baseBackgroundColor = isDark
                    ? SFDesignTokens.brandAccent.withAlphaComponent(0.28)
                    : UIColor(red: 0.910, green: 0.937, blue: 0.980, alpha: 1.0)
                cfg.baseForegroundColor = isDark ? .white : UIColor(red: 0.114, green: 0.153, blue: 0.231, alpha: 1.0)
                cfg.background.strokeWidth = 0
            } else {
                cfg.baseBackgroundColor = SFDesignTokens.surfaceElevated
                cfg.baseForegroundColor = .secondaryLabel
                cfg.background.strokeColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection)
                cfg.background.strokeWidth = 1
            }
            b.configuration = cfg
            b.accessibilityTraits = active ? [.button, .selected] : .button
        }
    }

    private func updateTrashButtonTitle() {
        trashBtn.setTitle(trashCount > 0 ? " 回收站 \(trashCount)" : " 回收站", for: .normal)
        trashBtn.accessibilityLabel = trashCount > 0 ? "回收站，共 \(trashCount) 项" : "回收站"
    }

    private func updateSortMenu() {
        let options: [(SortMode, String)] = [
            (.updatedDesc, "最近更新"),
            (.nameAsc, "按名称"),
            (.subjectAsc, "按学科")
        ]
        sortBtn.menu = UIMenu(children: options.map { mode, title in
            UIAction(title: title, state: sortMode == mode ? .on : .off) { [weak self] _ in
                self?.sortMode = mode
                self?.updateSortMenu()
                self?.reloadContent()
            }
        })
    }

    private func isBookFavorite(_ meta: SFNotebookMeta) -> Bool {
        meta.isFavorite || legacyFavorites.contains(meta.id)
    }

    private func toggleFavorite(for meta: SFNotebookMeta) {
        var updated = meta
        let next = !isBookFavorite(meta)
        updated.isFavorite = next
        _ = library.updateNotebook(updated)
        onUpdateNotebookMeta?(updated)
        if next {
            legacyFavorites.insert(meta.id)
        } else {
            legacyFavorites.remove(meta.id)
        }
        UserDefaults.standard.set(Array(legacyFavorites), forKey: Self.favoritesKey)
        reloadContent()
    }

    func reloadContent() {
        guard isViewLoaded else { return }
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let query = searchField.text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let showHeader = (selectedCategory == .recent || selectedCategory == .all || selectedCategory == .favorites)
        sectionHeader.isHidden = !showHeader

        switch selectedCategory {
        case .recent, .all, .favorites:
            var books = library.loadNotebooks().filter { !(isNotebookTrashed?($0.id) ?? false) }
            if !query.isEmpty {
                books = books.filter { $0.title.lowercased().contains(query) || $0.subject.lowercased().contains(query) }
            }
            if selectedCategory == .favorites {
                books = books.filter { isBookFavorite($0) }
            }
            switch sortMode {
            case .updatedDesc:
                books.sort { $0.updatedAt > $1.updatedAt }
            case .nameAsc:
                books.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            case .subjectAsc:
                books.sort {
                    let cmp = $0.subject.localizedStandardCompare($1.subject)
                    return cmp == .orderedSame
                        ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                        : cmp == .orderedAscending
                }
            }
            sectionTitleLabel.text = "\(selectedCategory.title) · \(books.count)"
            if books.isEmpty {
                addEmpty(selectedCategory == .favorites ? "暂无收藏笔记，点击任意笔记右侧星标即可收藏。" : "没有匹配的笔记。")
            } else {
                for meta in books {
                    listStack.addArrangedSubview(makeNotebookCard(meta))
                }
            }
            if (selectedCategory == .recent || selectedCategory == .all) && query.isEmpty && books.count <= 3 {
                listStack.addArrangedSubview(makeDashedGuideCard())
            }

        case .problems:
            addShortcutCard(title: "打开题型与错题库", subtitle: "按教学阶段、知识点筛选错题并跳转页面", icon: "star.fill", tint: .systemOrange) { [weak self] in
                self?.invokeAction { $0.onOpenProblemBank?() }
            }
        case .courses:
            addShortcutCard(title: "打开 Slidev 交互课件", subtitle: "逐页独立批注层 + 屏蔽 Netlify 角标 + 截图插入", icon: "rectangle.on.rectangle.angled", tint: SFDesignTokens.accentIndigo) { [weak self] in
                self?.invokeAction { $0.onOpenSlidev?() }
            }
        case .pdf:
            addShortcutCard(title: "导入 PDF 讲义作为底纸", subtitle: "流式瓦片光栅化，保持 120Hz 流畅书写", icon: "doc.richtext", tint: SFDesignTokens.brandAccent) { [weak self] in
                self?.invokeAction { $0.onImportPDF?() }
            }
        case .geogebra:
            addShortcutCard(title: "打开 100% 离线 GeoGebra", subtitle: "函数 / 几何 / 3D / 经典模式 + 自定义模板库", icon: "point.3.connected.trianglepath.dotted", tint: SFDesignTokens.brandAccent) { [weak self] in
                self?.invokeAction { $0.onOpenGeoGebra?() }
            }
        case .library:
            addShortcutCard(title: "浏览 Excalidraw 元件库与官方市场", subtitle: "本地数学元件 + 在线市场镜像预览安装", icon: "square.grid.2x2", tint: SFDesignTokens.accentIndigo) { [weak self] in
                self?.invokeAction { $0.onOpenLibrary?() }
            }
        case .video:
            addShortcutCard(title: "打开视频 / 网页 / 抖音链接浮窗", subtitle: "自动提取链接与封面预览 + 历史记录", icon: "play.circle", tint: SFDesignTokens.brandAccent) { [weak self] in
                self?.invokeAction { $0.onOpenVideo?() }
            }
            if let data = UserDefaults.standard.data(forKey: "sf.video.history"),
               let items = try? JSONDecoder().decode([VideoLauncherViewController.HistoryItem].self, from: data),
               !items.isEmpty {
                listStack.addArrangedSubview(SFGlassComponents.section("最近视频与网页链接", icon: "play.circle", tint: SFDesignTokens.brandAccent))
                let historyRows = items.prefix(8).map { item -> UIView in
                    let lbl = SFGlassComponents.label("• \(item.urlString)", .footnote, color: .secondaryLabel)
                    lbl.numberOfLines = 1
                    lbl.lineBreakMode = .byTruncatingMiddle
                    return SFGlassComponents.padded(lbl, top: 10, leading: 16, bottom: 10, trailing: 16)
                }
                listStack.addArrangedSubview(SFGlassComponents.card(historyRows, separatorLeading: 16, displayScale: traitCollection.displayScale))
            }
        }
    }

    private func makeNotebookCard(_ meta: SFNotebookMeta) -> UIView {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let card = UIView()
        card.backgroundColor = SFDesignTokens.surfaceElevated
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1
        card.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = isDark ? 0 : 0.04
        card.layer.shadowRadius = 4
        card.layer.shadowOffset = CGSize(width: 0, height: 1.5)
        card.heightAnchor.constraint(greaterThanOrEqualToConstant: 68).isActive = true

        let tapBtn = SFDesignTokens.button()
        tapBtn.backgroundColor = .clear
        tapBtn.translatesAutoresizingMaskIntoConstraints = false
        tapBtn.accessibilityLabel = "\(meta.title)，\(meta.subject)"
        tapBtn.addAction(UIAction { [weak self] _ in
            self?.invokeAction { $0.onSelectNotebook?(meta) }
        }, for: .touchUpInside)

        let cover = NotebookCoverThumbnailView()
        cover.cornerRadius = 6
        cover.configure(cover: meta.cover, paperStyle: meta.paperStyle, customImageFileName: meta.customCoverImageName, library: library)
        cover.translatesAutoresizingMaskIntoConstraints = false
        cover.widthAnchor.constraint(equalToConstant: 36).isActive = true
        cover.heightAnchor.constraint(equalToConstant: 46).isActive = true

        let titleLabel = UILabel()
        titleLabel.text = meta.title
        titleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail

        let subjectPill = UILabel()
        subjectPill.text = " \(meta.subject) "
        subjectPill.font = .systemFont(ofSize: 11, weight: .medium)
        subjectPill.textColor = .secondaryLabel
        subjectPill.backgroundColor = isDark ? .tertiarySystemFill : UIColor(red: 0.937, green: 0.945, blue: 0.953, alpha: 1.0)
        subjectPill.layer.cornerRadius = 6
        subjectPill.layer.cornerCurve = .continuous
        subjectPill.clipsToBounds = true
        subjectPill.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topLine = UIStackView(arrangedSubviews: [titleLabel, subjectPill, UIView()])
        topLine.axis = .horizontal
        topLine.alignment = .center
        topLine.spacing = 6

        let subLabel = UILabel()
        subLabel.text = "\(meta.paperStyle.displayName) · \(meta.pageCount) 页 · \(Self.relativeText(for: meta.updatedAt))"
        subLabel.font = .systemFont(ofSize: 12, weight: .regular)
        subLabel.textColor = .secondaryLabel
        subLabel.lineBreakMode = .byTruncatingTail

        let infoStack = UIStackView(arrangedSubviews: [topLine, subLabel])
        infoStack.axis = .vertical
        infoStack.spacing = 4
        infoStack.isUserInteractionEnabled = false

        let fav = isBookFavorite(meta)
        let starBtn = SFDesignTokens.button()
        starBtn.setImage(UIImage(systemName: fav ? "star.fill" : "star", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        starBtn.tintColor = fav ? UIColor(red: 0.961, green: 0.651, blue: 0.137, alpha: 1.0) : .tertiaryLabel
        SFDesignTokens.applyIconInteraction(to: starBtn, tooltip: fav ? "取消收藏" : "收藏")
        starBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        starBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        starBtn.addAction(UIAction { [weak self] _ in
            self?.toggleFavorite(for: meta)
        }, for: .touchUpInside)

        let moreBtn = SFDesignTokens.button()
        moreBtn.setImage(UIImage(systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        moreBtn.tintColor = .secondaryLabel
        moreBtn.showsMenuAsPrimaryAction = true
        moreBtn.widthAnchor.constraint(equalToConstant: 34).isActive = true
        moreBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        moreBtn.menu = UIMenu(children: [
            UIAction(title: "打开", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                self?.invokeAction { $0.onSelectNotebook?(meta) }
            },
            UIAction(title: fav ? "取消收藏" : "收藏", image: UIImage(systemName: fav ? "star.slash" : "star")) { [weak self] _ in
                self?.toggleFavorite(for: meta)
            },
            UIAction(title: "移到回收站", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                guard let self else { return }
                self.onDeleteNotebook?(meta)
            }
        ])
        SFDesignTokens.applyIconInteraction(to: moreBtn, tooltip: "更多操作")

        let h = UIStackView(arrangedSubviews: [cover, infoStack, starBtn, moreBtn])
        h.alignment = .center
        h.spacing = 10
        h.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(tapBtn)
        card.addSubview(h)

        NSLayoutConstraint.activate([
            tapBtn.topAnchor.constraint(equalTo: card.topAnchor),
            tapBtn.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            tapBtn.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            tapBtn.trailingAnchor.constraint(equalTo: starBtn.leadingAnchor),

            h.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            h.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            h.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            h.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6)
        ])
        return card
    }

    private func makeDashedGuideCard() -> UIView {
        let btn = ResourceDashedGuideButton()
        SFDesignTokens.applyNoPlatterHover(to: btn)
        btn.heightAnchor.constraint(equalToConstant: 60).isActive = true
        btn.addAction(UIAction { [weak self] _ in
            self?.invokeAction { $0.onCreateNotebook?() }
        }, for: .touchUpInside)
        btn.addInteraction(UIDropInteraction(delegate: self))
        return btn
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: [UTType.pdf.identifier, "org.sampifolio.mathnote", UTType.fileURL.identifier])
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        guard let item = session.items.first else { return }
        let provider = item.itemProvider
        let types = [UTType.pdf.identifier, "org.sampifolio.mathnote", UTType.fileURL.identifier]
        guard let matched = types.first(where: { provider.hasItemConformingToTypeIdentifier($0) }) else { return }
        provider.loadFileRepresentation(forTypeIdentifier: matched) { [weak self] url, _ in
            guard let url else { return }
            let ext = url.pathExtension.lowercased()
            guard ext == "pdf" || ext == "mathnote" || ext == "json" else { return }
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("sf-rc-drop-\(UUID().uuidString).\(ext)")
            try? FileManager.default.copyItem(at: url, to: temp)
            DispatchQueue.main.async { [weak self] in
                self?.invokeAction { $0.onDropImportURL?(temp) }
            }
        }
    }

    private func addShortcutCard(title: String, subtitle: String, icon: String, tint: UIColor, action: @escaping () -> Void) {
        let navRow = SFGlassComponents.navigation(title, icon: icon, iconTint: tint, subtitle: subtitle, onTap: action)
        listStack.addArrangedSubview(SFGlassComponents.card([navRow], displayScale: traitCollection.displayScale))
    }

    private func addEmpty(_ text: String) {
        let l = SFGlassComponents.label(text, .footnote, color: .secondaryLabel)
        listStack.addArrangedSubview(SFGlassComponents.padded(l, top: 8, leading: 4, bottom: 8, trailing: 4))
    }

    private static func relativeText(for date: Date) -> String {
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .short
        fmt.locale = Locale(identifier: "zh_CN")
        return fmt.localizedString(for: date, relativeTo: Date())
    }
}

private final class ResourceDashedGuideButton: UIButton {
    private let borderLayer = CAShapeLayer()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = SFDesignTokens.surfaceSecondary.withAlphaComponent(0.42)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous

        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 1.0
        borderLayer.lineDashPattern = [5, 4]
        layer.addSublayer(borderLayer)

        label.text = "+ 新建笔记，或拖入 PDF / 教学课件"
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        borderLayer.strokeColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        borderLayer.strokeColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        borderLayer.frame = bounds
        borderLayer.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 14).cgPath
    }
}
