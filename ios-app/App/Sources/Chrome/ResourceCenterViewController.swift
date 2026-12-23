import UIKit
import SFModel
import SFStorage
import SFUIKitDesign

/// Unified 9-category Resource Center mirroring Android `ResourceCenter.kt`:
/// 最近 / 全部笔记 / 我的收藏 / 题型错题库 / 教学课件 / PDF 讲义 / GeoGebra / 元件库 / 视频资源.
final class ResourceCenterViewController: UIViewController {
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

    private static let favoritesKey = "sf.notebooks.favorites"

    var library = NotebookLibraryStore()
    var onSelectNotebook: ((SFNotebookMeta) -> Void)?
    var onOpenProblemBank: (() -> Void)?
    var onOpenSlidev: (() -> Void)?
    var onImportPDF: (() -> Void)?
    var onOpenGeoGebra: (() -> Void)?
    var onOpenLibrary: (() -> Void)?
    var onOpenVideo: (() -> Void)?

    private let searchField = UITextField()
    private let catScroll = UIScrollView()
    private let catStack = UIStackView()
    private let listStack = UIStackView()
    private var selectedCategory: Category = .recent
    private var favorites: Set<String> = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "资源中心"
        SFDesignTokens.styleForm(view)

        favorites = Set(UserDefaults.standard.stringArray(forKey: Self.favoritesKey) ?? [])

        searchField.placeholder = "搜索笔记 / 学科 / 历史视频…"
        SFDesignTokens.styleInput(searchField)
        searchField.clearButtonMode = .whileEditing
        searchField.autocapitalizationType = .none
        searchField.heightAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
        searchField.addAction(UIAction { [weak self] _ in self?.reloadContent() }, for: .editingChanged)

        catScroll.showsHorizontalScrollIndicator = false
        catScroll.heightAnchor.constraint(equalToConstant: 44).isActive = true
        catStack.spacing = 6
        catStack.translatesAutoresizingMaskIntoConstraints = false
        catScroll.addSubview(catStack)
        NSLayoutConstraint.activate([
            catStack.topAnchor.constraint(equalTo: catScroll.contentLayoutGuide.topAnchor),
            catStack.bottomAnchor.constraint(equalTo: catScroll.contentLayoutGuide.bottomAnchor),
            catStack.leadingAnchor.constraint(equalTo: catScroll.contentLayoutGuide.leadingAnchor),
            catStack.trailingAnchor.constraint(equalTo: catScroll.contentLayoutGuide.trailingAnchor),
            catStack.heightAnchor.constraint(equalTo: catScroll.frameLayoutGuide.heightAnchor)
        ])

        for cat in Category.allCases {
            let b = UIButton(type: .system)
            b.tag = cat.rawValue
            b.setTitle(cat.title, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
            b.layer.cornerRadius = 10
            b.layer.cornerCurve = .continuous
            b.clipsToBounds = true
            SFDesignTokens.padButton(b, vertical: 6, horizontal: 12)
            b.addAction(UIAction { [weak self] _ in
                self?.selectedCategory = cat
                self?.updateCategoryChips()
                self?.reloadContent()
            }, for: .touchUpInside)
            catStack.addArrangedSubview(b)
        }
        updateCategoryChips()

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        listStack.axis = .vertical
        listStack.spacing = 8
        listStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(listStack)

        let outer = UIStackView(arrangedSubviews: [searchField, catScroll, scroll])
        outer.axis = .vertical
        outer.spacing = 10
        outer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(outer)

        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            outer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            outer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            outer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            listStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 4),
            listStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            listStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])

        reloadContent()
    }

    private func updateCategoryChips() {
        for case let b as UIButton in catStack.arrangedSubviews {
            let active = b.tag == selectedCategory.rawValue
            let fill = active ? SFDesignTokens.primaryFill : UIColor.tertiarySystemFill
            let fg: UIColor = active ? .white : .label
            b.backgroundColor = fill
            b.setTitleColor(fg, for: .normal)
            b.accessibilityTraits = active ? [.button, .selected] : .button
            if var cfg = b.configuration {
                cfg.baseForegroundColor = fg
                cfg.background.backgroundColor = fill
                cfg.background.cornerRadius = 10
                b.configuration = cfg
            }
            b.configurationUpdateHandler = { button in
                let targetFill: UIColor = active
                    ? (button.isHighlighted ? SFDesignTokens.primaryFillPressed : SFDesignTokens.primaryFill)
                    : UIColor.tertiarySystemFill
                let targetAlpha: CGFloat = (!active && button.isHighlighted) ? 0.65 : 1.0
                if button.backgroundColor != targetFill {
                    button.backgroundColor = targetFill
                }
                if button.configuration?.background.backgroundColor != targetFill {
                    button.configuration?.background.backgroundColor = targetFill
                }
                if button.alpha != targetAlpha {
                    button.alpha = targetAlpha
                }
            }
        }
    }

    private func toggleFavorite(id: String) {
        if favorites.contains(id) { favorites.remove(id) } else { favorites.insert(id) }
        UserDefaults.standard.set(Array(favorites), forKey: Self.favoritesKey)
        reloadContent()
    }

    private func reloadContent() {
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let query = searchField.text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        switch selectedCategory {
        case .recent, .all, .favorites:
            var books = library.loadNotebooks()
            if !query.isEmpty {
                books = books.filter { $0.title.lowercased().contains(query) || $0.subject.lowercased().contains(query) }
            }
            if selectedCategory == .recent {
                books.sort { $0.updatedAt > $1.updatedAt }
            } else if selectedCategory == .all {
                books.sort { $0.title.localizedCompare($1.title) == .orderedAscending }
            } else {
                books = books.filter { favorites.contains($0.id) }
            }
            if books.isEmpty {
                addEmpty(selectedCategory == .favorites ? "暂无收藏笔记，点击任意笔记右侧星标即可收藏。" : "没有匹配的笔记。")
                return
            }
            let rows = books.map { makeNotebookRow($0) }
            listStack.addArrangedSubview(SFGlassComponents.card(rows, separatorLeading: 16, displayScale: traitCollection.displayScale))

        case .problems:
            addShortcutCard(title: "打开题型与错题库", subtitle: "按教学阶段、知识点筛选错题并跳转页面", icon: "star.fill", tint: .systemOrange) { [weak self] in
                let cb = self?.onOpenProblemBank
                self?.dismiss(animated: true) { cb?() }
            }
        case .courses:
            addShortcutCard(title: "打开 Slidev 交互课件", subtitle: "逐页独立批注层 + 屏蔽 Netlify 角标 + 截图插入", icon: "rectangle.on.rectangle.angled", tint: SFDesignTokens.accentIndigo) { [weak self] in
                let cb = self?.onOpenSlidev
                self?.dismiss(animated: true) { cb?() }
            }
        case .pdf:
            addShortcutCard(title: "导入 PDF 讲义作为底纸", subtitle: "流式瓦片光栅化，保持 120Hz 流畅书写", icon: "doc.richtext", tint: SFDesignTokens.brandAccent) { [weak self] in
                let cb = self?.onImportPDF
                self?.dismiss(animated: true) { cb?() }
            }
        case .geogebra:
            addShortcutCard(title: "打开 100% 离线 GeoGebra", subtitle: "函数 / 几何 / 3D / 经典模式 + 自定义模板库", icon: "point.3.connected.trianglepath.dotted", tint: SFDesignTokens.brandAccent) { [weak self] in
                let cb = self?.onOpenGeoGebra
                self?.dismiss(animated: true) { cb?() }
            }
        case .library:
            addShortcutCard(title: "浏览 Excalidraw 元件库与官方市场", subtitle: "本地数学元件 + 在线市场镜像预览安装", icon: "square.grid.2x2", tint: SFDesignTokens.accentIndigo) { [weak self] in
                let cb = self?.onOpenLibrary
                self?.dismiss(animated: true) { cb?() }
            }
        case .video:
            addShortcutCard(title: "打开视频 / 网页 / 抖音链接浮窗", subtitle: "自动提取链接与封面预览 + 历史记录", icon: "play.circle", tint: SFDesignTokens.brandAccent) { [weak self] in
                let cb = self?.onOpenVideo
                self?.dismiss(animated: true) { cb?() }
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

    private func makeNotebookRow(_ meta: SFNotebookMeta) -> UIView {
        let row = UIView()

        let openBtn = UIButton(type: .system)
        openBtn.setTitle("\(meta.title)  ·  \(meta.subject)", for: .normal)
        openBtn.setTitleColor(.label, for: .normal)
        openBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        openBtn.contentHorizontalAlignment = .leading
        openBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        openBtn.addAction(UIAction { [weak self] _ in
            let cb = self?.onSelectNotebook
            self?.dismiss(animated: true) { cb?(meta) }
        }, for: .touchUpInside)

        let fav = favorites.contains(meta.id)
        let starBtn = UIButton(type: .system)
        starBtn.setImage(UIImage(systemName: fav ? "star.fill" : "star"), for: .normal)
        starBtn.tintColor = .systemOrange
        starBtn.accessibilityLabel = fav ? "取消收藏 \(meta.title)" : "收藏 \(meta.title)"
        starBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        starBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        starBtn.addAction(UIAction { [weak self] _ in
            self?.toggleFavorite(id: meta.id)
        }, for: .touchUpInside)

        let h = UIStackView(arrangedSubviews: [openBtn, starBtn])
        h.alignment = .center
        h.spacing = 8
        h.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(h)
        NSLayoutConstraint.activate([
            h.topAnchor.constraint(equalTo: row.topAnchor, constant: 6),
            h.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -6),
            h.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            h.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -8)
        ])
        return row
    }

    private func addShortcutCard(title: String, subtitle: String, icon: String, tint: UIColor, action: @escaping () -> Void) {
        let navRow = SFGlassComponents.navigation(title, icon: icon, iconTint: tint, subtitle: subtitle, onTap: action)
        listStack.addArrangedSubview(SFGlassComponents.card([navRow], displayScale: traitCollection.displayScale))
    }

    private func addEmpty(_ text: String) {
        let l = SFGlassComponents.label(text, .footnote, color: .secondaryLabel)
        listStack.addArrangedSubview(SFGlassComponents.padded(l, top: 8, leading: 4, bottom: 8, trailing: 4))
    }
}
