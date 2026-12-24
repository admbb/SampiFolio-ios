import UIKit
import UniformTypeIdentifiers
import SFModel
import SFStorage
import SFUIKitDesign

/// Notebook library drawer: always pure floating overlay (never pushes workspace chrome).
final class BookshelfDrawerView: UIView, UIDropInteractionDelegate {
    private enum FilterMode: Int {
        case all = 0
        case recent = 1
        case favorite = 2
    }

    private enum SortMode: Int {
        case updatedDesc = 0
        case nameAsc = 1
        case subjectAsc = 2
    }

    private let scrim = UIView()
    private let panel = UIView()
    private let panelGlass = SFGlassMaterialView(shape: .rightCorners(24), fallbackColor: SFDesignTokens.formBackground, showsFallbackBorder: false)
    private let listStack = UIStackView()
    private let library = NotebookLibraryStore()
    private let searchField = UISearchTextField()
    private let sortBtn = UIButton(type: .system)
    private let trashRowBtn = UIButton(type: .system)
    private let webdavDot = UIView()
    private var filterButtons: [FilterMode: UIButton] = [:]
    private var filterMode: FilterMode = .all
    private var sortMode: SortMode = .updatedDesc
    private var notebooks: [SFNotebookMeta] = []
    private var panelLeading: NSLayoutConstraint?
    let isDocked = false
    static let dockedWidth: CGFloat = 320

    var activeNotebookId: String = "default-ipad-notebook"
    var currentPaperStyle: SFPaperStyle = .grid
    var isOpenInWorkspace: ((String) -> Bool)?
    var onSelectNotebook: ((SFNotebookMeta) -> Void)?
    var onCreateNotebook: ((_ title: String, _ subject: String, _ cover: SFBookCover, _ customCoverJPEG: Data?, _ style: SFPaperStyle) -> Void)?
    var onUpdateNotebookMeta: ((SFNotebookMeta) -> Void)?
    var onRenameNotebook: ((SFNotebookMeta) -> Void)?
    var onDeleteNotebook: ((SFNotebookMeta) -> Void)?
    var onOpenTrash: (() -> Void)?
    var trashCount: Int = 0 {
        didSet { updateTrashRowTitle() }
    }
    var onImportMathnote: (() -> Void)?
    var onDropImportURL: ((URL) -> Void)?
    var onOpenProblemBank: (() -> Void)?
    var onOpenWebDav: (() -> Void)?
    var onOpenPaperSettings: (() -> Void)?
    var onOpenAppSettings: (() -> Void)?
    var onPresentPanel: ((UIViewController) -> Void)?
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

        // Header: SampiFolio semibold + tiny pencil.tip accent + single 30x30 close button
        let titleLabel = UILabel()
        titleLabel.text = "SampiFolio"
        titleLabel.font = .systemFont(ofSize: 21, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 1
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.85
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.accessibilityTraits = .header

        let brandNib = UIImageView(image: UIImage(
            systemName: "pencil.tip",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        ))
        brandNib.tintColor = SFDesignTokens.brandAccent.withAlphaComponent(0.72)
        brandNib.contentMode = .scaleAspectFit

        let brandGroup = UIStackView(arrangedSubviews: [titleLabel, brandNib])
        brandGroup.axis = .horizontal
        brandGroup.alignment = .center
        brandGroup.spacing = 6

        let closeBtn = UIButton(type: .system)
        let closeCircle = UIView()
        closeCircle.isUserInteractionEnabled = false
        closeCircle.backgroundColor = SFDesignTokens.surfaceSecondary
        closeCircle.layer.cornerRadius = 15
        closeCircle.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.addSubview(closeCircle)
        closeBtn.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)), for: .normal)
        closeBtn.tintColor = .secondaryLabel
        SFDesignTokens.applyIconInteraction(to: closeBtn, tooltip: "关闭书架")
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.addAction(UIAction { [weak self] _ in self?.dismissDrawer() }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            closeCircle.widthAnchor.constraint(equalToConstant: 30),
            closeCircle.heightAnchor.constraint(equalToConstant: 30),
            closeCircle.centerXAnchor.constraint(equalTo: closeBtn.centerXAnchor),
            closeCircle.centerYAnchor.constraint(equalTo: closeBtn.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 44),
            closeBtn.heightAnchor.constraint(equalToConstant: 44)
        ])

        let header = UIStackView(arrangedSubviews: [brandGroup, UIView(), closeBtn])
        header.alignment = .center

        // Search field: 36 pt, 11 pt continuous, soft light gray fill (no harsh border)
        searchField.placeholder = "搜索笔记本或学科"
        searchField.accessibilityLabel = "搜索笔记本或学科"
        searchField.autocorrectionType = .no
        searchField.font = .systemFont(ofSize: 14, weight: .regular)
        searchField.backgroundColor = SFDesignTokens.surfaceSecondary
        searchField.layer.cornerRadius = 11
        searchField.layer.cornerCurve = .continuous
        searchField.clipsToBounds = true
        searchField.borderStyle = .none
        searchField.heightAnchor.constraint(equalToConstant: 36).isActive = true
        searchField.addAction(UIAction { [weak self] _ in self?.renderNotebooks() }, for: .editingChanged)

        // Single-line horizontal actions: New (~58%) + Import (~42%)
        let newBtn = makeTopActionButton("新建笔记", symbol: "plus", color: SFDesignTokens.brandAccent, fg: .white, topHighlight: true) { [weak self] in
            self?.presentNewNotebookSheet()
        }
        let importBtn = makeTopActionButton("导入", symbol: "square.and.arrow.down", color: SFDesignTokens.surfaceSecondary, fg: .label, topHighlight: false) { [weak self] in
            self?.dismissDrawer()
            self?.onImportMathnote?()
        }
        let topActions = UIStackView(arrangedSubviews: [newBtn, importBtn])
        topActions.axis = .horizontal
        topActions.spacing = 8
        topActions.alignment = .fill
        topActions.distribution = .fill
        newBtn.widthAnchor.constraint(equalTo: topActions.widthAnchor, multiplier: 0.58, constant: -4).isActive = true

        // Filter capsules (28 pt)
        let filterRow = UIStackView()
        filterRow.axis = .horizontal
        filterRow.spacing = 6
        filterRow.alignment = .center
        for (mode, label) in [(FilterMode.all, "全部"), (.recent, "最近"), (.favorite, "收藏")] {
            let b = makeFilterCapsule(label, mode: mode)
            filterButtons[mode] = b
            filterRow.addArrangedSubview(b)
        }
        filterRow.addArrangedSubview(UIView())
        updateFilterChips()

        // Group heading + sort menu button
        sortBtn.setImage(UIImage(systemName: "arrow.up.arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)), for: .normal)
        sortBtn.tintColor = .secondaryLabel
        sortBtn.showsMenuAsPrimaryAction = true
        sortBtn.widthAnchor.constraint(equalToConstant: 32).isActive = true
        sortBtn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        SFDesignTokens.applyIconInteraction(to: sortBtn, tooltip: "排序方式")
        updateSortMenu()

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        listStack.axis = .vertical
        listStack.spacing = 8
        listStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(listStack)

        // Bottom fixed 2×2 utility grid
        let footerSep = UIView()
        footerSep.backgroundColor = SFDesignTokens.hairlineBorder
        footerSep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

        let utilProblem = makeUtilTile("题库与错题", symbol: "checklist", tint: SFDesignTokens.accentIndigo) { [weak self] in
            self?.dismissDrawer(); self?.onOpenProblemBank?()
        }
        let utilPaper = makeUtilTile("纸张设置", symbol: "doc.text", tint: UIColor(red: 0.25, green: 0.48, blue: 0.50, alpha: 1.0)) { [weak self] in
            self?.dismissDrawer(); self?.onOpenPaperSettings?()
        }
        let utilWebDav = makeUtilTile("WebDAV 同步", symbol: "icloud", tint: UIColor(red: 0.22, green: 0.50, blue: 0.85, alpha: 1.0)) { [weak self] in
            self?.dismissDrawer(); self?.onOpenWebDav?()
        }
        webdavDot.backgroundColor = .systemGreen
        webdavDot.layer.cornerRadius = 3
        webdavDot.isUserInteractionEnabled = false
        webdavDot.translatesAutoresizingMaskIntoConstraints = false
        utilWebDav.addSubview(webdavDot)
        NSLayoutConstraint.activate([
            webdavDot.widthAnchor.constraint(equalToConstant: 6),
            webdavDot.heightAnchor.constraint(equalToConstant: 6),
            webdavDot.trailingAnchor.constraint(equalTo: utilWebDav.trailingAnchor, constant: -8),
            webdavDot.bottomAnchor.constraint(equalTo: utilWebDav.bottomAnchor, constant: -8)
        ])
        let utilSettings = makeUtilTile("应用设置", symbol: "gearshape.fill", tint: .secondaryLabel) { [weak self] in
            self?.dismissDrawer(); self?.onOpenAppSettings?()
        }

        let utilRow1 = UIStackView(arrangedSubviews: [utilProblem, utilPaper])
        utilRow1.axis = .horizontal
        utilRow1.spacing = 8
        utilRow1.distribution = .fillEqually
        let utilRow2 = UIStackView(arrangedSubviews: [utilWebDav, utilSettings])
        utilRow2.axis = .horizontal
        utilRow2.spacing = 8
        utilRow2.distribution = .fillEqually
        let utilGrid = UIStackView(arrangedSubviews: [utilRow1, utilRow2])
        utilGrid.axis = .vertical
        utilGrid.spacing = 8

        trashRowBtn.backgroundColor = SFDesignTokens.surfaceElevated.withAlphaComponent(0.75)
        trashRowBtn.layer.cornerRadius = 12
        trashRowBtn.layer.cornerCurve = .continuous
        trashRowBtn.layer.borderWidth = 0.5
        trashRowBtn.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        trashRowBtn.contentHorizontalAlignment = .leading
        trashRowBtn.heightAnchor.constraint(equalToConstant: 38).isActive = true

        var trashCfg = UIButton.Configuration.plain()
        trashCfg.image = UIImage(systemName: "trash", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        trashCfg.imagePadding = 6
        trashCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        trashCfg.titleLineBreakMode = .byTruncatingTail
        trashCfg.baseForegroundColor = .label
        trashCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 12, weight: .medium)
            return copy
        }
        trashRowBtn.configuration = trashCfg
        trashRowBtn.addAction(UIAction { [weak self] _ in
            self?.dismissDrawer()
            self?.onOpenTrash?()
        }, for: .touchUpInside)
        updateTrashRowTitle()

        let topSection = UIStackView(arrangedSubviews: [header, searchField, topActions, filterRow])
        topSection.axis = .vertical
        topSection.spacing = 10
        topSection.setCustomSpacing(4, after: header)
        topSection.translatesAutoresizingMaskIntoConstraints = false

        let footerSection = UIStackView(arrangedSubviews: [footerSep, trashRowBtn, utilGrid])
        footerSection.axis = .vertical
        footerSection.spacing = 10
        footerSection.translatesAutoresizingMaskIntoConstraints = false

        panelGlass.contentView.addSubview(topSection)
        panelGlass.contentView.addSubview(scroll)
        panelGlass.contentView.addSubview(footerSection)

        let leading = panel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -360)
        panelLeading = leading
        let preferredWidth = panel.widthAnchor.constraint(equalToConstant: Self.dockedWidth)
        preferredWidth.priority = UILayoutPriority(999)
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

            topSection.topAnchor.constraint(equalTo: panel.safeAreaLayoutGuide.topAnchor, constant: 12),
            topSection.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 14),
            topSection.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -14),

            scroll.topAnchor.constraint(equalTo: topSection.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 14),
            scroll.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -14),
            scroll.bottomAnchor.constraint(equalTo: footerSection.topAnchor, constant: -8),

            footerSection.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 14),
            footerSection.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -14),
            footerSection.bottomAnchor.constraint(equalTo: panel.keyboardLayoutGuide.topAnchor, constant: -12),

            listStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -8),
            listStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func presentDrawer() {
        refreshWebDavStatus()
        reloadList()
        isOpen = true
        isHidden = false
        onDockedWidthChanged?(0)
        layoutIfNeeded()
        panelLeading?.constant = 0
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.scrim.alpha = 1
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

    /// Kept for API compatibility; bookshelf is locked as pure overlay (`isDocked == false`).
    func updatePresentation(canDock: Bool) {
        onDockedWidthChanged?(0)
    }

    private func updateTrashRowTitle() {
        var cfg = trashRowBtn.configuration
        cfg?.title = trashCount > 0 ? "回收站（\(trashCount)）" : "回收站"
        trashRowBtn.configuration = cfg
        trashRowBtn.accessibilityLabel = trashCount > 0 ? "回收站，共 \(trashCount) 项" : "回收站"
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 浅/深色切换时同步刷新回收站按钮的 hairline 边框色（CGColor 不随动态色自动更新）。
        trashRowBtn.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    func reloadList() {
        notebooks = library.loadNotebooks()
        refreshWebDavStatus()
        renderNotebooks()
    }

    private func refreshWebDavStatus() {
        let raw = UserDefaults.standard.string(forKey: "sf.webdav.url")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        webdavDot.isHidden = raw.isEmpty
    }

    private func updateFilterChips() {
        for (mode, btn) in filterButtons {
            let active = (mode == filterMode)
            var cfg = btn.configuration ?? .filled()
            cfg.baseBackgroundColor = active ? SFDesignTokens.brandAccent : SFDesignTokens.surfaceSecondary
            cfg.baseForegroundColor = active ? .white : .secondaryLabel
            btn.configuration = cfg
        }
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
                self?.renderNotebooks()
            }
        })
    }

    private func filteredAndSortedNotebooks(query: String) -> [SFNotebookMeta] {
        var books = notebooks
        switch filterMode {
        case .all:
            break
        case .recent:
            let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
            let recent = books.filter { $0.updatedAt >= cutoff }
            books = recent.isEmpty ? Array(books.sorted { $0.updatedAt > $1.updatedAt }.prefix(5)) : recent
        case .favorite:
            books = books.filter { $0.isFavorite }
        }
        if !query.isEmpty {
            books = books.filter {
                $0.title.localizedCaseInsensitiveContains(query) || $0.subject.localizedCaseInsensitiveContains(query)
            }
        }
        switch sortMode {
        case .updatedDesc:
            books.sort { $0.updatedAt > $1.updatedAt }
        case .nameAsc:
            books.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .subjectAsc:
            books.sort {
                let cmp = $0.subject.localizedStandardCompare($1.subject)
                if cmp == .orderedSame {
                    return $0.title.localizedStandardCompare($1.title) == .orderedAscending
                }
                return cmp == .orderedAscending
            }
        }
        return books
    }

    private func renderNotebooks() {
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let query = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let books = filteredAndSortedNotebooks(query: query)

        let heading = UILabel()
        heading.text = query.isEmpty ? "我的笔记本 · \(books.count)" : "搜索结果 · \(books.count)"
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        heading.textColor = .secondaryLabel
        let headingRow = UIStackView(arrangedSubviews: [heading, UIView(), sortBtn])
        headingRow.alignment = .center
        listStack.addArrangedSubview(headingRow)

        if books.isEmpty {
            let empty = UILabel()
            if !query.isEmpty {
                empty.text = "没有找到匹配的笔记本。"
            } else if filterMode == .favorite {
                empty.text = "暂无收藏笔记，点右侧 ⋯ 可收藏。"
            } else {
                empty.text = "还没有笔记本。轻点“新建笔记”开始。"
            }
            empty.font = .systemFont(ofSize: 13, weight: .regular)
            empty.textColor = .secondaryLabel
            empty.numberOfLines = 0
            listStack.addArrangedSubview(empty)
        }

        for meta in books {
            listStack.addArrangedSubview(makeNotebookRow(meta))
        }

        if query.isEmpty && books.count <= 3 {
            listStack.addArrangedSubview(makeDashedGuideBox())
        }
    }

    private func makeNotebookRow(_ meta: SFNotebookMeta) -> UIView {
        let isCurrent = meta.id == activeNotebookId
        let row = UIButton(type: .system)
        row.backgroundColor = .clear
        row.accessibilityLabel = "\(meta.title)，\(meta.subject)" + (isCurrent ? "，当前笔记本" : "")
        row.accessibilityHint = "轻点打开笔记本"
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true

        let cover = NotebookCoverThumbnailView()
        cover.cornerRadius = 6
        cover.configure(
            cover: meta.cover,
            paperStyle: meta.paperStyle,
            customImageFileName: meta.customCoverImageName,
            library: library
        )
        cover.translatesAutoresizingMaskIntoConstraints = false
        cover.widthAnchor.constraint(equalToConstant: 40).isActive = true
        cover.heightAnchor.constraint(equalToConstant: 52).isActive = true

        let titleLabel = UILabel()
        titleLabel.text = meta.title
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail

        let titleLine = UIStackView(arrangedSubviews: [titleLabel])
        titleLine.axis = .horizontal
        titleLine.alignment = .center
        titleLine.spacing = 6
        if isCurrent {
            let badge = UILabel()
            badge.text = " 当前 "
            badge.font = .systemFont(ofSize: 11, weight: .semibold)
            badge.textColor = SFDesignTokens.brandAccent
            badge.backgroundColor = SFDesignTokens.brandAccent.withAlphaComponent(0.14)
            badge.layer.cornerRadius = 6
            badge.layer.cornerCurve = .continuous
            badge.clipsToBounds = true
            badge.setContentCompressionResistancePriority(.required, for: .horizontal)
            titleLine.addArrangedSubview(badge)
        }
        if meta.isFavorite {
            let star = UIImageView(image: UIImage(systemName: "star.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)))
            star.tintColor = UIColor.systemOrange.withAlphaComponent(0.85)
            star.setContentCompressionResistancePriority(.required, for: .horizontal)
            titleLine.addArrangedSubview(star)
        }
        titleLine.addArrangedSubview(UIView())

        let details = UILabel()
        details.text = "\(meta.subject) · \(meta.paperStyle.displayName) · \(meta.pageCount) 页"
        details.font = .systemFont(ofSize: 12, weight: .regular)
        details.textColor = .secondaryLabel
        details.lineBreakMode = .byTruncatingTail

        let labels = UIStackView(arrangedSubviews: [titleLine, details])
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
            content.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 10),
            content.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -2),
            content.topAnchor.constraint(equalTo: row.topAnchor, constant: 9),
            content.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -9)
        ])

        row.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.dismissDrawer()
            self.onSelectNotebook?(meta)
        }, for: .touchUpInside)

        let notebookMenu = UIMenu(children: [
            UIAction(
                title: meta.isFavorite ? "取消收藏" : "收藏",
                image: UIImage(systemName: meta.isFavorite ? "star.slash" : "star")
            ) { [weak self] _ in
                guard let self else { return }
                var updated = meta
                updated.isFavorite.toggle()
                _ = self.library.updateNotebook(updated)
                self.onUpdateNotebookMeta?(updated)
                self.reloadList()
            },
            UIAction(title: "更换封面", image: UIImage(systemName: "photo")) { [weak self] _ in
                self?.presentEditCoverSheet(for: meta)
            },
            UIAction(title: "重命名 / 修改学科", image: UIImage(systemName: "pencil")) { [weak self] _ in
                self?.dismissDrawer()
                self?.onRenameNotebook?(meta)
            },
            UIAction(title: "移到回收站", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                guard let self else { return }
                let alert = SFGlassDialog(
                    title: "将“\(meta.title)”移到回收站？",
                    message: "笔记本将在回收站保留 30 天，期间可随时恢复。",
                    preferredStyle: .alert
                )
                alert.addAction(SFDialogAction(title: "取消", style: .cancel))
                alert.addAction(SFDialogAction(title: "移到回收站", style: .destructive) { [weak self] _ in
                    self?.onDeleteNotebook?(meta)
                })
                self.onRequestAlert?(alert)
            }
        ])
        row.menu = notebookMenu

        let menuButton = UIButton(type: .system)
        menuButton.setImage(UIImage(systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
        menuButton.tintColor = .secondaryLabel
        menuButton.accessibilityLabel = "\(meta.title)，更多操作"
        menuButton.showsMenuAsPrimaryAction = true
        menuButton.menu = notebookMenu
        menuButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
        menuButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        SFDesignTokens.applyIconInteraction(to: menuButton, tooltip: "更多操作")

        let rowContainer = UIStackView(arrangedSubviews: [row, menuButton])
        rowContainer.alignment = .center
        rowContainer.spacing = 2
        rowContainer.layer.cornerRadius = 14
        rowContainer.layer.cornerCurve = .continuous
        if isCurrent {
            rowContainer.backgroundColor = SFDesignTokens.brandAccent.withAlphaComponent(0.11)
            rowContainer.layer.borderWidth = 0.5
            rowContainer.layer.borderColor = SFDesignTokens.brandAccent.withAlphaComponent(0.35).cgColor
        } else {
            rowContainer.backgroundColor = SFDesignTokens.surfaceElevated.withAlphaComponent(0.65)
            rowContainer.layer.borderWidth = 0.5
            rowContainer.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        }
        return rowContainer
    }

    private func makeDashedGuideBox() -> UIView {
        let box = DashedGuideButton()
        box.heightAnchor.constraint(equalToConstant: 56).isActive = true
        box.addAction(UIAction { [weak self] _ in
            self?.presentNewNotebookSheet()
        }, for: .touchUpInside)
        box.addInteraction(UIDropInteraction(delegate: self))
        return box
    }

    private func presentNewNotebookSheet() {
        let sheet = NewNotebookSheetViewController(mode: .create(defaultStyle: currentPaperStyle))
        sheet.onCreate = { [weak self] title, subject, cover, customJPEG, style in
            self?.dismissDrawer()
            self?.onCreateNotebook?(title, subject, cover, customJPEG, style)
        }
        let panelVC = SFGlassPanelController(root: sheet, width: 460, keepBackground: true)
        onPresentPanel?(panelVC)
    }

    private func presentEditCoverSheet(for meta: SFNotebookMeta) {
        let sheet = NewNotebookSheetViewController(mode: .editCover(notebook: meta, library: library))
        sheet.onSaveCover = { [weak self] cover, customJPEG, clearCustom in
            guard let self else { return }
            var updated = meta
            updated.cover = cover
            if let customJPEG, let savedName = self.library.saveCoverImageData(customJPEG, for: meta.id) {
                NotebookCoverThumbnailView.invalidateCache(for: self.library.coverImageURL(fileName: savedName))
                updated.customCoverImageName = savedName
            } else if clearCustom {
                if let old = meta.customCoverImageName {
                    NotebookCoverThumbnailView.invalidateCache(for: self.library.coverImageURL(fileName: old))
                    self.library.deleteCoverImage(fileName: old)
                }
                updated.customCoverImageName = nil
            }
            _ = self.library.updateNotebook(updated)
            self.onUpdateNotebookMeta?(updated)
            self.reloadList()
        }
        let panelVC = SFGlassPanelController(root: sheet, width: 460, keepBackground: true)
        onPresentPanel?(panelVC)
    }

    // MARK: - UIDropInteractionDelegate (PDF / .mathnote drag & drop onto guide box)

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: [
            UTType.pdf.identifier,
            "org.sampifolio.mathnote",
            UTType.fileURL.identifier
        ])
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
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("sf-drop-\(UUID().uuidString).\(ext)")
            try? FileManager.default.copyItem(at: url, to: temp)
            DispatchQueue.main.async { [weak self] in
                self?.dismissDrawer()
                self?.onDropImportURL?(temp)
            }
        }
    }

    private func makeTopActionButton(_ title: String, symbol: String, color: UIColor, fg: UIColor, topHighlight: Bool, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = title
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        config.imagePadding = 5
        config.baseBackgroundColor = color
        config.baseForegroundColor = fg
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        config.titleLineBreakMode = .byTruncatingTail
        config.background.cornerRadius = 11
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 14, weight: .semibold)
            return copy
        }
        b.configuration = config
        b.titleLabel?.numberOfLines = 1
        b.titleLabel?.adjustsFontSizeToFitWidth = true
        b.titleLabel?.minimumScaleFactor = 0.85
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        b.layer.cornerRadius = 11
        b.layer.cornerCurve = .continuous
        b.clipsToBounds = true
        if topHighlight {
            let sheen = UIView()
            sheen.isUserInteractionEnabled = false
            sheen.backgroundColor = UIColor.white.withAlphaComponent(0.18)
            sheen.translatesAutoresizingMaskIntoConstraints = false
            b.addSubview(sheen)
            NSLayoutConstraint.activate([
                sheen.topAnchor.constraint(equalTo: b.topAnchor),
                sheen.leadingAnchor.constraint(equalTo: b.leadingAnchor),
                sheen.trailingAnchor.constraint(equalTo: b.trailingAnchor),
                sheen.heightAnchor.constraint(equalToConstant: 1)
            ])
        }
        b.heightAnchor.constraint(equalToConstant: 40).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    private func makeFilterCapsule(_ title: String, mode: FilterMode) -> UIButton {
        let b = UIButton(type: .system)
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 11, bottom: 4, trailing: 11)
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 12, weight: .semibold)
            return copy
        }
        b.configuration = cfg
        b.titleLabel?.numberOfLines = 1
        b.titleLabel?.adjustsFontSizeToFitWidth = true
        b.titleLabel?.minimumScaleFactor = 0.85
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        b.setContentHuggingPriority(.required, for: .horizontal)
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        b.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.filterMode = mode
            self.updateFilterChips()
            self.renderNotebooks()
        }, for: .touchUpInside)
        return b
    }

    private func makeUtilTile(_ title: String, symbol: String, tint: UIColor, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.backgroundColor = SFDesignTokens.surfaceElevated.withAlphaComponent(0.75)
        b.layer.cornerRadius = 12
        b.layer.cornerCurve = .continuous
        b.layer.borderWidth = 0.5
        b.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        b.heightAnchor.constraint(equalToConstant: 38).isActive = true

        var cfg = UIButton.Configuration.plain()
        cfg.title = title
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        cfg.imagePadding = 6
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.baseForegroundColor = .label
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 12, weight: .medium)
            return copy
        }
        b.configuration = cfg
        b.titleLabel?.numberOfLines = 1
        b.titleLabel?.adjustsFontSizeToFitWidth = true
        b.titleLabel?.minimumScaleFactor = 0.85
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        b.imageView?.tintColor = tint
        b.tintColor = tint
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }
}

private final class DashedGuideButton: UIButton {
    private let borderLayer = CAShapeLayer()
    private let guideLabel = UILabel()

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.12) {
                self.alpha = self.isHighlighted ? 0.65 : 1.0
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor { traits in
            let base = traits.userInterfaceStyle == .dark ? UIColor.tertiarySystemFill : UIColor.secondarySystemFill
            let factor: CGFloat = traits.userInterfaceStyle == .dark ? 0.45 : 0.35
            guard let argb = SFDesignTokens.argb(from: base, traitCollection: traits) else {
                return base.resolvedColor(with: traits).withAlphaComponent(0.08)
            }
            let a = CGFloat((argb >> 24) & 0xFF) / 255.0
            let scaledAlpha = UInt32((max(0.04, min(1.0, a * factor)) * 255.0).rounded())
            return SFDesignTokens.uiColor(argb: (scaledAlpha << 24) | (argb & 0x00FFFFFF))
        }
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous

        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 1.25
        borderLayer.lineDashPattern = [5, 4]
        layer.addSublayer(borderLayer)

        guideLabel.text = "+ 新建或拖入 PDF 讲义"
        guideLabel.font = .systemFont(ofSize: 13, weight: .medium)
        guideLabel.textColor = .secondaryLabel
        guideLabel.textAlignment = .center
        guideLabel.numberOfLines = 1
        guideLabel.adjustsFontSizeToFitWidth = true
        guideLabel.minimumScaleFactor = 0.85
        guideLabel.isUserInteractionEnabled = false
        guideLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(guideLabel)
        NSLayoutConstraint.activate([
            guideLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            guideLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            guideLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            guideLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func updateStrokeColor() {
        let color = traitCollection.userInterfaceStyle == .dark ? UIColor.tertiaryLabel : UIColor.separator
        borderLayer.strokeColor = color.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            updateStrokeColor()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateStrokeColor()
        borderLayer.frame = bounds
        borderLayer.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.625, dy: 0.625), cornerRadius: 14).cgPath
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

/// Minimal glass More Hub (V15 §24.1 & §25):
/// - Header: `更多` + `gearshape` (App Settings) + `xmark` (no Pin, no divider)
/// - Hot 3-up (68pt): `分屏对照`, `专注全屏`, `导出` (UIMenu, no dropdown arrow)
/// - Classroom 2×2 (48pt): `课堂计时器`, `聚光灯演示`, `局域网协作`, `外接投影` (UIMenu, no arrow)
/// - Conditional page tape bar (shown only when `tapeCount > 0`)
/// - Library 3-up (68pt): `资源中心`, `公式速查`, `题库错题`
final class MoreHubViewController: UIViewController {
    enum Action {
        case exportPDF
        case exportAllPDF
        case exportPNG
        case toggleCompare
        case toggleFocusMode
        case openCollab
        case openProblemBank
        case openResourceCenter
        case openFormulaLibrary
        case openAppSettings
        case openTimer
        case openSpotlight
        case selectPresentationMode(Int)
        case toggleProjectionFitMode
        case tapeHideAll
        case tapeRevealAll
        case tapeClearAll
    }

    var isEmbedded = false
    var tapeCount = 0
    var compareActive = false
    var focusActive = false
    var timerActive = false
    var spotlightActive = false
    var presentationModeProvider: (() -> Int)?
    var projectionFitModeProvider: (() -> Int)?
    var onAction: ((Action) -> Void)?

    private var exportBtn = UIButton(type: .system)
    private var projectionBtn = UIButton(type: .system)
    private var scrollView = UIScrollView()
    private var contentStack = UIStackView()

    var exportMenuForTesting: UIMenu? { exportBtn.menu }
    var projectionMenuForTesting: UIMenu? { projectionBtn.menu }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "更多"
        let hasTape = tapeCount > 0
        preferredContentSize = CGSize(width: 360, height: hasTape ? 418 : 366)
        view.backgroundColor = .clear

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = false
        scrollView.showsVerticalScrollIndicator = true

        contentStack.axis = .vertical
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        // 1. Hot 3-up row (68pt)
        let compareTile = makeHotTile(title: "分屏对照", symbol: "rectangle.split.2x1", active: compareActive) { [weak self] in
            self?.dispatchAction(.toggleCompare)
        }
        let focusTile = makeHotTile(title: "专注全屏", symbol: "arrow.up.left.and.arrow.down.right", active: focusActive) { [weak self] in
            self?.dispatchAction(.toggleFocusMode)
        }
        exportBtn = makeHotTile(title: "导出", symbol: "square.and.arrow.up", active: false, action: nil)
        exportBtn.showsMenuAsPrimaryAction = true
        exportBtn.menu = makeExportMenu()

        let hotRow = UIStackView(arrangedSubviews: [compareTile, focusTile, exportBtn])
        hotRow.axis = .horizontal
        hotRow.spacing = 8
        hotRow.distribution = .fillEqually
        contentStack.addArrangedSubview(hotRow)

        // 2. Classroom & collaboration 2×2 (48pt)
        contentStack.addArrangedSubview(makeSectionLabel("课堂与协作"))
        let timerRow = makeCompactRow(title: "课堂计时器", symbol: "timer", active: timerActive) { [weak self] in
            self?.dispatchAction(.openTimer)
        }
        let spotlightRow = makeCompactRow(title: "聚光灯演示", symbol: "flashlight.on.fill", active: spotlightActive) { [weak self] in
            self?.dispatchAction(.openSpotlight)
        }
        let collabRow = makeCompactRow(title: "局域网协作", symbol: "person.2", active: false) { [weak self] in
            self?.dispatchAction(.openCollab)
        }
        projectionBtn = makeCompactRow(title: "外接投影", symbol: "airplayvideo", active: false, action: nil)
        projectionBtn.showsMenuAsPrimaryAction = true
        refreshProjectionMenu()

        let classRow1 = UIStackView(arrangedSubviews: [timerRow, spotlightRow])
        classRow1.axis = .horizontal
        classRow1.spacing = 8
        classRow1.distribution = .fillEqually
        let classRow2 = UIStackView(arrangedSubviews: [collabRow, projectionBtn])
        classRow2.axis = .horizontal
        classRow2.spacing = 8
        classRow2.distribution = .fillEqually
        contentStack.addArrangedSubview(classRow1)
        contentStack.addArrangedSubview(classRow2)

        // 3. Conditional study tape bulk bar (only when tapeCount > 0)
        if tapeCount > 0 {
            let tapeRow = UIStackView(arrangedSubviews: [
                makeTextPill("全部盖上", color: .label, action: .tapeHideAll),
                makeTextPill("全部揭开", color: SFDesignTokens.brandText, action: .tapeRevealAll),
                makeTextPill("清除本页", color: .systemRed, action: .tapeClearAll)
            ])
            tapeRow.axis = .horizontal
            tapeRow.spacing = 8
            tapeRow.distribution = .fillEqually
            contentStack.addArrangedSubview(tapeRow)
        }

        // 4. Library 3-up row (68pt)
        contentStack.addArrangedSubview(makeSectionLabel("笔记与知识库"))
        let resTile = makeHotTile(title: "资源中心", symbol: "books.vertical", active: false) { [weak self] in
            self?.dispatchAction(.openResourceCenter)
        }
        let formulaTile = makeHotTile(title: "公式速查", symbol: "sum", active: false) { [weak self] in
            self?.dispatchAction(.openFormulaLibrary)
        }
        let problemTile = makeHotTile(title: "题库错题", symbol: "checklist", active: false) { [weak self] in
            self?.dispatchAction(.openProblemBank)
        }
        let libRow = UIStackView(arrangedSubviews: [resTile, formulaTile, problemTile])
        libRow.axis = .horizontal
        libRow.spacing = 8
        libRow.distribution = .fillEqually
        contentStack.addArrangedSubview(libRow)

        if !isEmbedded {
            let glass = SFGlassMaterialView(shape: .rounded(24), fallbackColor: .systemGroupedBackground, showsFallbackBorder: false)
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.isUserInteractionEnabled = false
            view.addSubview(glass)

            let titleLabel = UILabel()
            titleLabel.text = "更多"
            titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
            titleLabel.textColor = .label
            titleLabel.accessibilityTraits = .header
            titleLabel.translatesAutoresizingMaskIntoConstraints = false

            let settingsBtn = makeHeaderCircleBtn(symbol: "gearshape.fill", label: "应用设置") { [weak self] in
                self?.dispatchAction(.openAppSettings)
            }
            let closeBtn = makeHeaderCircleBtn(symbol: "xmark", label: "关闭更多面板") { [weak self] in
                self?.dismiss(animated: true)
            }

            view.addSubview(titleLabel)
            view.addSubview(settingsBtn)
            view.addSubview(closeBtn)
            view.addSubview(scrollView)

            NSLayoutConstraint.activate([
                glass.topAnchor.constraint(equalTo: view.topAnchor),
                glass.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                glass.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: view.trailingAnchor),

                titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                titleLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                titleLabel.heightAnchor.constraint(equalToConstant: 52),

                closeBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
                closeBtn.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
                closeBtn.widthAnchor.constraint(equalToConstant: 44),
                closeBtn.heightAnchor.constraint(equalToConstant: 44),

                settingsBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -2),
                settingsBtn.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
                settingsBtn.widthAnchor.constraint(equalToConstant: 44),
                settingsBtn.heightAnchor.constraint(equalToConstant: 44),

                scrollView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor),
                scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
                scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        } else {
            view.addSubview(scrollView)
            NSLayoutConstraint.activate([
                scrollView.topAnchor.constraint(equalTo: view.topAnchor),
                scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        }

        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -10),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 10),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -10),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -20)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let needsScroll = scrollView.bounds.height > 0 && contentStack.bounds.height + 10 > scrollView.bounds.height + 2
        if scrollView.isScrollEnabled != needsScroll { scrollView.isScrollEnabled = needsScroll }
        if scrollView.alwaysBounceVertical != needsScroll { scrollView.alwaysBounceVertical = needsScroll }
    }

    func refreshProjectionMenu() {
        let mode = presentationModeProvider?() ?? 0
        let fit = projectionFitModeProvider?() ?? UserDefaults.standard.integer(forKey: "sf.projection.fitMode")
        let statusSection = UIMenu(title: "画面状态", options: .displayInline, children: [
            UIAction(title: "实时同步", state: mode == 0 ? .on : .off) { [weak self] _ in
                self?.onAction?(.selectPresentationMode(0))
                self?.refreshProjectionMenu()
            },
            UIAction(title: "冻结画面", state: mode == 1 ? .on : .off) { [weak self] _ in
                self?.onAction?(.selectPresentationMode(1))
                self?.refreshProjectionMenu()
            },
            UIAction(title: "黑屏", state: mode == 2 ? .on : .off) { [weak self] _ in
                self?.onAction?(.selectPresentationMode(2))
                self?.refreshProjectionMenu()
            }
        ])
        let fitSection = UIMenu(title: "", options: .displayInline, children: [
            UIAction(
                title: fit == 0 ? "切换投影比例（当前：完整适配）" : "切换投影比例（当前：铺满裁切）",
                image: UIImage(systemName: "airplayvideo")
            ) { [weak self] _ in
                self?.onAction?(.toggleProjectionFitMode)
                self?.refreshProjectionMenu()
            }
        ])
        projectionBtn.menu = UIMenu(children: [statusSection, fitSection])
    }

    private func makeExportMenu() -> UIMenu {
        UIMenu(children: [
            UIAction(title: "导出当前页 PDF", image: UIImage(systemName: "doc.richtext")) { [weak self] _ in
                self?.dispatchAction(.exportPDF)
            },
            UIAction(title: "导出整本 PDF", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.dispatchAction(.exportAllPDF)
            },
            UIAction(title: "导出当前页 PNG", image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in
                self?.dispatchAction(.exportPNG)
            }
        ])
    }

    private func dispatchAction(_ action: Action) {
        let cb = onAction
        if isEmbedded {
            cb?(action)
        } else {
            dismiss(animated: true) { cb?(action) }
        }
    }

    private func makeHeaderCircleBtn(symbol: String, label: String, onTap: @escaping () -> Void) -> UIButton {
        let btn = UIButton(type: .system)
        btn.accessibilityLabel = label
        btn.translatesAutoresizingMaskIntoConstraints = false
        let bg = UIView()
        bg.isUserInteractionEnabled = false
        bg.backgroundColor = UIColor.label.withAlphaComponent(0.06)
        bg.layer.cornerRadius = 16
        bg.layer.cornerCurve = .continuous
        bg.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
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
        btn.addAction(UIAction { _ in onTap() }, for: .touchUpInside)
        return btn
    }

    private func makeSectionLabel(_ text: String) -> UIView {
        let holder = UIView()
        holder.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let l = UILabel()
        l.text = text
        l.font = .systemFont(ofSize: 12, weight: .medium)
        l.textColor = .secondaryLabel
        l.accessibilityTraits = .header
        l.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 2),
            l.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -2),
            l.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -2)
        ])
        return holder
    }

    private static func cardBackground(active: Bool) -> UIColor {
        if active {
            return SFDesignTokens.brandAccent.withAlphaComponent(0.14)
        }
        return UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.08)
                : UIColor.white.withAlphaComponent(0.62)
        }
    }

    private func makeHotTile(title: String, symbol: String, active: Bool, action: (() -> Void)?) -> UIButton {
        let btn = UIButton(type: .system)
        btn.accessibilityLabel = title
        btn.layer.cornerRadius = 14
        btn.layer.cornerCurve = .continuous
        btn.backgroundColor = Self.cardBackground(active: active)
        btn.heightAnchor.constraint(equalToConstant: 68).isActive = true

        let fg: UIColor = active ? SFDesignTokens.brandText : .label
        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)))
        icon.tintColor = fg
        icon.contentMode = .scaleAspectFit
        icon.isUserInteractionEnabled = false

        let lbl = UILabel()
        lbl.text = title
        lbl.font = .systemFont(ofSize: 12, weight: .medium)
        lbl.textColor = fg
        lbl.textAlignment = .center
        lbl.numberOfLines = 1
        lbl.adjustsFontSizeToFitWidth = true
        lbl.minimumScaleFactor = 0.8
        lbl.isUserInteractionEnabled = false

        let stack = UIStackView(arrangedSubviews: [icon, lbl])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        btn.addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 24),
            icon.heightAnchor.constraint(equalToConstant: 24),
            stack.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: btn.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: btn.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: btn.trailingAnchor, constant: -4)
        ])
        if let action {
            btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
        }
        return btn
    }

    private func makeCompactRow(title: String, symbol: String, active: Bool, action: (() -> Void)?) -> UIButton {
        let btn = UIButton(type: .system)
        btn.accessibilityLabel = title
        btn.layer.cornerRadius = 14
        btn.layer.cornerCurve = .continuous
        btn.backgroundColor = Self.cardBackground(active: active)
        btn.heightAnchor.constraint(equalToConstant: 48).isActive = true

        let fg: UIColor = active ? SFDesignTokens.brandText : .label
        let badge = UIView()
        badge.isUserInteractionEnabled = false
        badge.backgroundColor = (active ? SFDesignTokens.brandAccent : UIColor.label).withAlphaComponent(active ? 0.16 : 0.08)
        badge.layer.cornerRadius = 8
        badge.layer.cornerCurve = .continuous
        badge.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)))
        icon.tintColor = fg
        icon.contentMode = .scaleAspectFit
        icon.isUserInteractionEnabled = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)

        let lbl = UILabel()
        lbl.text = title
        lbl.font = .systemFont(ofSize: 14, weight: .medium)
        lbl.textColor = fg
        lbl.numberOfLines = 1
        lbl.lineBreakMode = .byTruncatingTail
        lbl.isUserInteractionEnabled = false

        let row = UIStackView(arrangedSubviews: [badge, lbl])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        btn.addSubview(row)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 28),
            badge.heightAnchor.constraint(equalToConstant: 28),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: btn.centerYAnchor)
        ])
        if let action {
            btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
        }
        return btn
    }

    private func makeTextPill(_ title: String, color: UIColor, action: Action) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.setTitleColor(color, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        b.backgroundColor = Self.cardBackground(active: false)
        b.layer.cornerRadius = 12
        b.layer.cornerCurve = .continuous
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        b.addAction(UIAction { [weak self] _ in self?.dispatchAction(action) }, for: .touchUpInside)
        return b
    }
}

/// Non-modal right-edge docked panel host aligned with Android `sideSheet` on wide landscape iPads.
/// Keeps the Metal canvas interactive beside it and supports pinning while inserting multiple items.
/// Custom Liquid Glass hub for the top-right `⊞` Math Toolbox button (V16 §I).
/// Shares identical concentric `24 pt` / `14 pt` geometry, single-layer glass, no Pin,
/// no header divider, and zero overlap with `MoreHubViewController`.
final class MathToolboxHubViewController: UIViewController {
    enum Action: Equatable {
        case openReference
        case toggleBookmark
        case ocrFormula
        case ocrText
        case openAI
        case toggleGeoGebra
        case toggleScratchpad
        case openScientificCalc
        case openExcalidraw
        case toggleBrowser
    }

    var isEmbedded = false
    var isCompact = false
    var bookmarked = false
    var geoActive = false
    var scratchpadActive = false
    var browserActive = false
    var onAction: ((Action) -> Void)?

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "数学工具箱"
        preferredContentSize = CGSize(width: 360, height: isCompact ? 378 : 322)
        view.backgroundColor = .clear

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = false
        scrollView.showsVerticalScrollIndicator = false

        contentStack.axis = .vertical
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        // Optional compact quick row (ONLY when top-right pill hid 资料预览 / 书签)
        if isCompact {
            let refRow = makeCompactCard(title: "资料预览", symbol: "folder", active: false) { [weak self] in
                self?.dispatch(.openReference)
            }
            let bmRow = makeCompactCard(title: bookmarked ? "取消书签" : "添加书签", symbol: bookmarked ? "bookmark.fill" : "bookmark", active: bookmarked) { [weak self] in
                self?.dispatch(.toggleBookmark)
            }
            let quickRow = UIStackView(arrangedSubviews: [refRow, bmRow])
            quickRow.axis = .horizontal
            quickRow.spacing = 8
            quickRow.distribution = .fillEqually
            contentStack.addArrangedSubview(quickRow)
        }

        // Section 1: 手写识别 (2-column equal tiles)
        contentStack.addArrangedSubview(makeSectionLabel("手写识别"))
        let ocrFormula = makeTile(title: "手写转公式", symbol: "function") { [weak self] in
            self?.dispatch(.ocrFormula)
        }
        let ocrText = makeTile(title: "手写转文字", symbol: "text.viewfinder") { [weak self] in
            self?.dispatch(.ocrText)
        }
        let ocrRow = UIStackView(arrangedSubviews: [ocrFormula, ocrText])
        ocrRow.axis = .horizontal
        ocrRow.spacing = 8
        ocrRow.distribution = .fillEqually
        contentStack.addArrangedSubview(ocrRow)

        // Section 2: 学习浮窗 (2-column compact 48pt cards)
        contentStack.addArrangedSubview(makeSectionLabel("学习浮窗"))
        let aiCard = makeCompactCard(title: "AI 数学助教", symbol: "sparkles", active: false) { [weak self] in
            self?.dispatch(.openAI)
        }
        let geoCard = makeCompactCard(title: "GeoGebra", symbol: "point.3.connected.trianglepath.dotted", active: geoActive) { [weak self] in
            self?.dispatch(.toggleGeoGebra)
        }
        let scratchCard = makeCompactCard(title: "随堂草稿纸", symbol: "note.text", active: scratchpadActive) { [weak self] in
            self?.dispatch(.toggleScratchpad)
        }
        let calcCard = makeCompactCard(title: "科学计算器", symbol: "plus.slash.minus", active: false) { [weak self] in
            self?.dispatch(.openScientificCalc)
        }
        let excalCard = makeCompactCard(title: "图形元件库", symbol: "square.on.circle", active: false) { [weak self] in
            self?.dispatch(.openExcalidraw)
        }
        let browserCard = makeCompactCard(title: "内置浏览器", symbol: "globe", active: browserActive) { [weak self] in
            self?.dispatch(.toggleBrowser)
        }
        let winRow1 = UIStackView(arrangedSubviews: [aiCard, geoCard])
        winRow1.axis = .horizontal
        winRow1.spacing = 8
        winRow1.distribution = .fillEqually
        let winRow2 = UIStackView(arrangedSubviews: [scratchCard, calcCard])
        winRow2.axis = .horizontal
        winRow2.spacing = 8
        winRow2.distribution = .fillEqually
        let winRow3 = UIStackView(arrangedSubviews: [excalCard, browserCard])
        winRow3.axis = .horizontal
        winRow3.spacing = 8
        winRow3.distribution = .fillEqually
        contentStack.addArrangedSubview(winRow1)
        contentStack.addArrangedSubview(winRow2)
        contentStack.addArrangedSubview(winRow3)

        if !isEmbedded {
            let glass = SFGlassMaterialView(shape: .rounded(24), fallbackColor: SFDesignTokens.formBackground, showsFallbackBorder: false)
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.isUserInteractionEnabled = false
            view.addSubview(glass)

            let titleLabel = UILabel()
            titleLabel.text = "数学工具箱"
            titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
            titleLabel.textColor = .label
            titleLabel.accessibilityTraits = .header
            titleLabel.translatesAutoresizingMaskIntoConstraints = false

            let closeBtn = makeHeaderCloseBtn()
            view.addSubview(titleLabel)
            view.addSubview(closeBtn)
            view.addSubview(scrollView)

            NSLayoutConstraint.activate([
                glass.topAnchor.constraint(equalTo: view.topAnchor),
                glass.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                glass.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: view.trailingAnchor),

                titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                titleLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                titleLabel.heightAnchor.constraint(equalToConstant: 52),

                closeBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
                closeBtn.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
                closeBtn.widthAnchor.constraint(equalToConstant: 44),
                closeBtn.heightAnchor.constraint(equalToConstant: 44),

                scrollView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor),
                scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
                scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        } else {
            view.addSubview(scrollView)
            NSLayoutConstraint.activate([
                scrollView.topAnchor.constraint(equalTo: view.topAnchor),
                scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        }

        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -10),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 10),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -10),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -20)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let needsScroll = scrollView.bounds.height > 0 && contentStack.bounds.height + 10 > scrollView.bounds.height + 2
        if scrollView.isScrollEnabled != needsScroll { scrollView.isScrollEnabled = needsScroll }
        if scrollView.alwaysBounceVertical != needsScroll { scrollView.alwaysBounceVertical = needsScroll }
    }

    private func dispatch(_ action: Action) {
        if !isEmbedded {
            let cb = onAction
            dismiss(animated: true) { cb?(action) }
        } else {
            onAction?(action)
        }
    }

    private func makeSectionLabel(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .systemFont(ofSize: 12, weight: .semibold)
        l.textColor = .secondaryLabel
        l.accessibilityTraits = .header
        return l
    }

    private func makeHeaderCloseBtn() -> UIButton {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.accessibilityLabel = "关闭数学工具箱"
        let bg = UIView()
        bg.isUserInteractionEnabled = false
        bg.backgroundColor = SFDesignTokens.surfaceSecondary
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
        btn.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        return btn
    }

    private func makeTile(title: String, symbol: String, handler: @escaping () -> Void) -> UIButton {
        let btn = UIButton(type: .system)
        btn.backgroundColor = SFDesignTokens.surfaceElevated
        btn.layer.cornerRadius = 14
        btn.layer.cornerCurve = .continuous
        btn.accessibilityLabel = title
        btn.heightAnchor.constraint(equalToConstant: 68).isActive = true

        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)))
        icon.tintColor = SFDesignTokens.brandAccent
        icon.isUserInteractionEnabled = false
        icon.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .label
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        btn.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: btn.centerYAnchor)
        ])
        btn.addAction(UIAction { _ in handler() }, for: .touchUpInside)
        return btn
    }

    private func makeCompactCard(title: String, symbol: String, active: Bool, handler: @escaping () -> Void) -> UIButton {
        let btn = UIButton(type: .system)
        btn.backgroundColor = active ? SFDesignTokens.brandAccent.withAlphaComponent(0.14) : SFDesignTokens.surfaceElevated
        btn.layer.cornerRadius = 14
        btn.layer.cornerCurve = .continuous
        if active {
            btn.layer.borderWidth = 1
            btn.layer.borderColor = SFDesignTokens.brandAccent.withAlphaComponent(0.45).cgColor
        }
        btn.accessibilityLabel = title
        btn.accessibilityTraits = active ? [.button, .selected] : .button
        btn.heightAnchor.constraint(equalToConstant: 48).isActive = true

        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)))
        icon.tintColor = active ? SFDesignTokens.brandAccent : .label
        icon.contentMode = .scaleAspectFit
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        icon.isUserInteractionEnabled = false

        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = active ? SFDesignTokens.brandText : .label
        label.lineBreakMode = .byTruncatingTail
        label.isUserInteractionEnabled = false

        let row = UIStackView(arrangedSubviews: [icon, label])
        row.alignment = .center
        row.spacing = 8
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        btn.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(lessThanOrEqualTo: btn.trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: btn.centerYAnchor)
        ])
        btn.addAction(UIAction { _ in handler() }, for: .touchUpInside)
        return btn
    }
}

final class SideDockedPanelHostView: UIView {
    enum HeaderStyle {
        case standard
        case insertOnly
        case minimal
    }

    struct TrailingHeaderAction {
        let symbol: String
        let accessibilityLabel: String
        let handler: () -> Void
    }

    private let glass = SFGlassPanelView()
    private let titleLabel = UILabel()
    private let extraBtn = UIButton(type: .system)
    private let closeBtn = UIButton(type: .system)
    private let contentContainer = UIView()
    private var headerStyle: HeaderStyle = .standard
    private var extraHandler: (() -> Void)?
    private weak var embeddedVC: UIViewController?

    var isPinned: Bool { false }
    var isShowing: Bool { !isHidden }
    var onVisibilityChanged: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        backgroundColor = .clear
        if !SFDesignTokens.usesNativeGlass {
            layer.cornerRadius = 24
            layer.cornerCurve = .continuous
            SFDesignTokens.applyFloatingShadow(to: self, opacity: 0.10, radius: 18, offsetY: 6)
        }
        addSubview(glass)

        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.72
        titleLabel.textColor = .label
        titleLabel.accessibilityTraits = .header

        extraBtn.isHidden = true
        extraBtn.tintColor = .secondaryLabel
        extraBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        extraBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        Self.installMinimalCircle(on: extraBtn, symbol: "gearshape.fill")
        extraBtn.addAction(UIAction { [weak self] _ in
            self?.extraHandler?()
        }, for: .touchUpInside)

        closeBtn.accessibilityLabel = "关闭侧边面板"
        closeBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        Self.installMinimalCircle(on: closeBtn, symbol: "xmark")
        closeBtn.addAction(UIAction { [weak self] _ in self?.hide() }, for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), extraBtn, closeBtn])
        header.alignment = .center
        header.spacing = 2
        header.translatesAutoresizingMaskIntoConstraints = false

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.layer.cornerRadius = 14
        contentContainer.layer.cornerCurve = .continuous
        contentContainer.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        contentContainer.clipsToBounds = true

        glass.contentView.addSubview(header)
        glass.contentView.addSubview(contentContainer)

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            header.heightAnchor.constraint(equalToConstant: 48),

            contentContainer.topAnchor.constraint(equalTo: header.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private static func installMinimalCircle(on btn: UIButton, symbol: String) {
        let bg = UIView()
        bg.tag = 901
        bg.isUserInteractionEnabled = false
        bg.backgroundColor = SFDesignTokens.surfaceSecondary
        bg.layer.cornerRadius = 16
        bg.layer.cornerCurve = .continuous
        bg.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        icon.tag = 902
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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func show(
        _ vc: UIViewController,
        title: String,
        in parent: UIViewController,
        style: HeaderStyle = .standard,
        trailingAction: TrailingHeaderAction? = nil
    ) {
        headerStyle = style

        if let trailingAction {
            extraHandler = trailingAction.handler
            extraBtn.accessibilityLabel = trailingAction.accessibilityLabel
            if let icon = extraBtn.viewWithTag(902) as? UIImageView {
                icon.image = UIImage(systemName: trailingAction.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
            }
            extraBtn.isHidden = false
        } else {
            extraHandler = nil
            extraBtn.isHidden = true
        }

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
        headerStyle = .standard
        extraHandler = nil
        extraBtn.isHidden = true
        clearEmbedded()
        isHidden = true
        onVisibilityChanged?(false)
    }

    func hideIfUnpinned() {
        hide()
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
