import UIKit
import SFModel
import SFStorage
import SFNetwork
import SFUIKitDesign

/// Multi-page management sheet: switch, add, duplicate, bookmark filter, optional PDF thumbnails, jump, and delete.
public final class PageManagerSheetViewController: UIViewController {
    public var pageCount: Int = 1
    public var currentPageIndex: Int = 0
    public var bookmarkedPages: Set<Int> = []
    public var thumbnailProvider: ((Int, @escaping (UIImage?) -> Void) -> Void)?

    public var onSelectPage: ((Int) -> Void)?
    public var onAddPage: (() -> Void)?
    public var onDuplicatePage: ((Int) -> Void)?
    public var onDeletePage: ((Int) -> Void)?
    public var onToggleBookmark: ((Int) -> Void)?

    private var bookmarkFilterOnly = false
    private let listStack = UIStackView()
    private let filterSeg = UISegmentedControl(items: ["全部页面", "仅书签"])
    private var thumbBorderViews: [UIView] = []

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "页面管理（共 \(pageCount) 页）"
        SFDesignTokens.styleForm(view)

        let addBtn = UIButton(type: .system)
        addBtn.setTitle("新建空白页", for: .normal)
        addBtn.setImage(UIImage(systemName: "plus"), for: .normal)
        var addStyle = UIButton.Configuration.plain()
        addStyle.imagePadding = 8
        addStyle.baseForegroundColor = .white
        addBtn.configuration = addStyle
        SFDesignTokens.styleActionButton(addBtn)
        addBtn.backgroundColor = SFDesignTokens.primaryFill
        addBtn.setTitleColor(.white, for: .normal)
        addBtn.layer.cornerRadius = 12
        addBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        addBtn.addAction(UIAction { [weak self] _ in
            self?.onAddPage?()
            self?.dismiss(animated: true)
        }, for: .touchUpInside)

        let jumpBtn = UIButton(type: .system)
        jumpBtn.setTitle("跳转", for: .normal)
        SFDesignTokens.styleActionButton(jumpBtn)
        jumpBtn.backgroundColor = SFDesignTokens.surfaceElevated
        jumpBtn.layer.cornerRadius = 12
        SFDesignTokens.padButton(jumpBtn, vertical: 8, horizontal: 14)
        jumpBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        jumpBtn.setContentHuggingPriority(.required, for: .horizontal)
        jumpBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        jumpBtn.isHidden = pageCount <= 3
        jumpBtn.addAction(UIAction { [weak self] _ in self?.promptJumpToPage() }, for: .touchUpInside)

        let topRow = UIStackView(arrangedSubviews: [addBtn, jumpBtn])
        topRow.spacing = 8

        filterSeg.setTitle("全部页面 (\(pageCount))", forSegmentAt: 0)
        filterSeg.setTitle("仅书签 (\(bookmarkedPages.count))", forSegmentAt: 1)
        filterSeg.selectedSegmentIndex = 0
        filterSeg.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.bookmarkFilterOnly = (self.filterSeg.selectedSegmentIndex == 1)
            self.reloadPages()
        }, for: .valueChanged)

        let scroll = UIScrollView()
        listStack.axis = .vertical
        listStack.spacing = 8
        listStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(listStack)

        let stack = UIStackView(arrangedSubviews: [topRow, filterSeg, scroll])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            listStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            listStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        reloadPages()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        let sep = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        for v in thumbBorderViews { v.layer.borderColor = sep }
    }

    private func reloadPages() {
        filterSeg.setTitle("仅书签 (\(bookmarkedPages.count))", forSegmentAt: 1)
        thumbBorderViews.removeAll()
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let all = Array(0..<max(1, pageCount))
        let indices = bookmarkFilterOnly ? all.filter { bookmarkedPages.contains($0) } : all
        if indices.isEmpty {
            let empty = UILabel()
            empty.text = "暂无书签页面。点击星标即可收藏重点页。"
            empty.textColor = .secondaryLabel
            empty.numberOfLines = 0
            listStack.addArrangedSubview(empty)
            return
        }

        for idx in indices {
            let row = UIStackView()
            row.spacing = 8
            row.alignment = .center
            row.isLayoutMarginsRelativeArrangement = true
            row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 8)
            row.backgroundColor = idx == currentPageIndex ? SFDesignTokens.accentSoft : SFDesignTokens.surfaceElevated
            row.layer.cornerRadius = SFDesignTokens.cornerCard
            row.layer.cornerCurve = .continuous

            if let thumbProvider = thumbnailProvider {
                let thumb = UIImageView()
                thumb.contentMode = .scaleAspectFit
                thumb.backgroundColor = .white
                thumb.layer.cornerRadius = 6
                thumb.layer.borderWidth = 0.5
                thumb.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
                thumbBorderViews.append(thumb)
                thumb.clipsToBounds = true
                thumb.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    thumb.widthAnchor.constraint(equalToConstant: 42),
                    thumb.heightAnchor.constraint(equalToConstant: 56)
                ])
                thumbProvider(idx) { [weak thumb] img in
                    thumb?.image = img
                }
                row.addArrangedSubview(thumb)
            }

            let selectBtn = UIButton(type: .system)
            let mark = bookmarkedPages.contains(idx) ? " ★" : ""
            let cur = idx == currentPageIndex ? "（当前）" : ""
            selectBtn.setTitle("第 \(idx + 1) 页\(mark) \(cur)", for: .normal)
            selectBtn.titleLabel?.font = .preferredFont(forTextStyle: .body)
            selectBtn.titleLabel?.adjustsFontForContentSizeCategory = true
            selectBtn.titleLabel?.numberOfLines = 0
            selectBtn.contentHorizontalAlignment = .leading
            selectBtn.setTitleColor(.label, for: .normal)
            selectBtn.backgroundColor = .clear
            SFDesignTokens.padButton(selectBtn, vertical: 14, horizontal: 2)
            selectBtn.addAction(UIAction { [weak self] _ in
                self?.onSelectPage?(idx)
                self?.dismiss(animated: true)
            }, for: .touchUpInside)

            let starBtn = UIButton(type: .system)
            starBtn.setImage(UIImage(systemName: bookmarkedPages.contains(idx) ? "star.fill" : "star"), for: .normal)
            starBtn.tintColor = .systemOrange
            starBtn.accessibilityLabel = bookmarkedPages.contains(idx) ? "移除第 \(idx + 1) 页书签" : "为第 \(idx + 1) 页添加书签"
            starBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
            starBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
            starBtn.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                if self.bookmarkedPages.contains(idx) {
                    self.bookmarkedPages.remove(idx)
                } else {
                    self.bookmarkedPages.insert(idx)
                }
                self.onToggleBookmark?(idx)
                self.reloadPages()
            }, for: .touchUpInside)

            var pageActions: [UIMenuElement] = [UIAction(title: "复制页面", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                self?.onDuplicatePage?(idx)
                self?.dismiss(animated: true)
            }]
            if pageCount > 1 {
                pageActions.append(UIAction(title: "删除页面", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.confirmDeletePage(at: idx)
                })
            }
            let menuButton = UIButton(type: .system)
            menuButton.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
            menuButton.accessibilityLabel = "第 \(idx + 1) 页，更多操作"
            menuButton.showsMenuAsPrimaryAction = true
            menuButton.menu = UIMenu(children: pageActions)
            menuButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
            menuButton.heightAnchor.constraint(equalToConstant: 44).isActive = true

            row.addArrangedSubview(selectBtn)
            row.addArrangedSubview(starBtn)
            row.addArrangedSubview(menuButton)
            listStack.addArrangedSubview(row)
        }
    }

    private func confirmDeletePage(at index: Int) {
        let alert = SFGlassDialog(title: "删除第 \(index + 1) 页？", message: "此页面及其内容将被删除。", preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            self.onDeletePage?(index)
            self.dismiss(animated: true)
        })
        present(alert, animated: true)
    }

    private func promptJumpToPage() {
        let alert = SFGlassDialog(title: "跳转到页面", message: "输入页码（1–\(pageCount)）", preferredStyle: .alert)
        alert.addTextField { $0.keyboardType = .numberPad; $0.placeholder = "\(self.currentPageIndex + 1)" }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "跳转", style: .default) { [weak self, weak alert] _ in
            guard let self = self else { return }
            let raw = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let num = Int(raw), (1...self.pageCount).contains(num) else {
                let err = SFGlassDialog(
                    title: "页码无效",
                    message: "请输入 1 到 \(self.pageCount) 之间的整数页码。",
                    preferredStyle: .alert
                )
                err.addAction(SFDialogAction(title: "好", style: .default))
                self.present(err, animated: true)
                return
            }
            self.onSelectPage?(num - 1)
            self.dismiss(animated: true)
        })
        present(alert, animated: true)
    }
}

/// Problem bank / teaching stage / mistake book manager aligned with Android `ProblemBankDialog`.
public final class ProblemBankViewController: UIViewController {
    public var notebookId: String = "default-ipad-notebook"
    private let library = NotebookLibraryStore()
    private var problems: [SFProblemMeta] = []
    private var filterMistakeOnly = false
    private var filterStage: SFTeachingStage? = nil
    private let listStack = UIStackView()
    public var currentPageIndex: Int = 0
    public var onJumpToPage: ((Int) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "题库与错题本"
        SFDesignTokens.styleForm(view)
        problems = library.loadProblems(notebookId: notebookId)

        let filterSeg = UISegmentedControl(items: ["全部题目", "仅错题"])
        filterSeg.selectedSegmentIndex = 0
        filterSeg.addAction(UIAction { [weak self] _ in
            self?.filterMistakeOnly = filterSeg.selectedSegmentIndex == 1
            self?.reloadList()
        }, for: .valueChanged)

        let stageScroll = UIScrollView()
        stageScroll.showsHorizontalScrollIndicator = false
        let stageStack = UIStackView()
        stageStack.spacing = 6
        stageStack.alignment = .center
        stageStack.translatesAutoresizingMaskIntoConstraints = false
        stageScroll.addSubview(stageStack)
        stageScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        let allBtn = makeStageChip("全部阶段", active: true) { [weak self] in
            self?.filterStage = nil
            self?.updateStageChips(in: stageStack, selectedTag: -1)
            self?.reloadList()
        }
        allBtn.tag = -1
        stageStack.addArrangedSubview(allBtn)
        for (i, stage) in SFTeachingStage.allCases.enumerated() {
            let chip = makeStageChip(stage.rawValue, active: false) { [weak self] in
                self?.filterStage = stage
                self?.updateStageChips(in: stageStack, selectedTag: i)
                self?.reloadList()
            }
            chip.tag = i
            stageStack.addArrangedSubview(chip)
        }

        let addBtn = UIButton(type: .system)
        addBtn.setTitle("录入当前页为题目", for: .normal)
        SFDesignTokens.styleActionButton(addBtn)
        addBtn.backgroundColor = SFDesignTokens.primaryFill
        addBtn.setTitleColor(.white, for: .normal)
        addBtn.layer.cornerRadius = 10
        addBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        addBtn.addAction(UIAction { [weak self] _ in self?.promptAddProblem() }, for: .touchUpInside)

        let scroll = UIScrollView()
        listStack.axis = .vertical
        listStack.spacing = 8
        listStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(listStack)

        let outer = UIStackView(arrangedSubviews: [filterSeg, stageScroll, addBtn, scroll])
        outer.axis = .vertical
        outer.spacing = 10
        outer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(outer)

        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            outer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            outer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            outer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            stageStack.topAnchor.constraint(equalTo: stageScroll.contentLayoutGuide.topAnchor),
            stageStack.bottomAnchor.constraint(equalTo: stageScroll.contentLayoutGuide.bottomAnchor),
            stageStack.leadingAnchor.constraint(equalTo: stageScroll.contentLayoutGuide.leadingAnchor),
            stageStack.trailingAnchor.constraint(equalTo: stageScroll.contentLayoutGuide.trailingAnchor),
            stageStack.heightAnchor.constraint(equalTo: stageScroll.frameLayoutGuide.heightAnchor),
            listStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            listStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        reloadList()
    }

    private func makeStageChip(_ title: String, active: Bool, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        b.titleLabel?.adjustsFontForContentSizeCategory = true
        b.layer.cornerRadius = 15
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        SFDesignTokens.padButton(b, vertical: 8, horizontal: 12)
        b.backgroundColor = active ? SFDesignTokens.primaryFill : .secondarySystemGroupedBackground
        b.setTitleColor(active ? .white : .label, for: .normal)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    private func updateStageChips(in stack: UIStackView, selectedTag: Int) {
        for case let b as UIButton in stack.arrangedSubviews {
            let active = b.tag == selectedTag
            b.backgroundColor = active ? SFDesignTokens.primaryFill : .secondarySystemGroupedBackground
            b.setTitleColor(active ? .white : .label, for: .normal)
        }
    }

    private func reloadList() {
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var items = filterMistakeOnly ? problems.filter(\.isMistake) : problems
        if let stage = filterStage {
            items = items.filter { $0.stage == stage }
        }
        if items.isEmpty {
            let empty = UILabel()
            empty.text = "暂无匹配题目，点击上方按钮将当前页归档到题库。"
            empty.textColor = .secondaryLabel
            empty.numberOfLines = 0
            listStack.addArrangedSubview(empty)
            return
        }
        for item in items {
            let row = UIStackView()
            row.spacing = 6
            row.alignment = .center
            row.isLayoutMarginsRelativeArrangement = true
            row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 6)
            SFDesignTokens.styleContentSurface(row)

            let card = UIButton(type: .system)
            let stars = String(repeating: "★", count: item.difficulty)
            let flag = item.isMistake ? " [错题]" : ""
            let hintSuffix = item.answerHint.isEmpty ? "" : "\n提示：\(item.answerHint)"
            card.setTitle("\(item.title)\(flag)\n\(item.stage.rawValue) · \(item.knowledgeTag) · \(stars) · 第\(item.pageIndex + 1)页\(hintSuffix)", for: .normal)
            card.titleLabel?.numberOfLines = 0
            card.titleLabel?.font = .preferredFont(forTextStyle: .body)
            card.titleLabel?.adjustsFontForContentSizeCategory = true
            card.contentHorizontalAlignment = .leading
            card.setTitleColor(.label, for: .normal)
            SFDesignTokens.padButton(card, vertical: 10, horizontal: 2)
            card.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            card.addAction(UIAction { [weak self] _ in
                self?.onJumpToPage?(item.pageIndex)
                self?.dismiss(animated: true)
            }, for: .touchUpInside)

            let menuButton = UIButton(type: .system)
            menuButton.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
            menuButton.accessibilityLabel = "\(item.title)，更多操作"
            menuButton.showsMenuAsPrimaryAction = true
            menuButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
            menuButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
            menuButton.menu = UIMenu(children: [
                UIAction(title: item.isMistake ? "移出错题本" : "标为错题", image: UIImage(systemName: "exclamationmark.triangle")) { [weak self] _ in
                    guard let self = self, let idx = self.problems.firstIndex(where: { $0.id == item.id }) else { return }
                    self.problems[idx].isMistake.toggle()
                    self.library.saveProblems(self.problems, notebookId: self.notebookId)
                    self.reloadList()
                },
                UIAction(title: "编辑", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.editProblem(item) },
                UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.deleteProblem(item) }
            ])

            row.addArrangedSubview(card)
            row.addArrangedSubview(menuButton)
            listStack.addArrangedSubview(row)
        }
    }

    private func promptAddProblem() {
        let alert = SFGlassDialog(title: "录入题目", message: "关联第 \(currentPageIndex + 1) 页", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "题目标题（如：含参单调性讨论）" }
        alert.addTextField { $0.placeholder = "知识点（如：导数 / 解析几何）" }
        alert.addTextField { $0.placeholder = "难度 1–5（默认 3）"; $0.keyboardType = .numberPad }
        alert.addTextField { $0.placeholder = "答案提示 / 易错要点（可选）" }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "保存为普通题", style: .default) { [weak self, weak alert] _ in
            guard let alert else { return }
            let diff = Int(alert.textFields?[2].text ?? "") ?? 3
            let hint = alert.textFields?[3].text ?? ""
            self?.saveProblem(title: alert.textFields?[0].text ?? "未命名题目", tag: alert.textFields?[1].text ?? "数学", difficulty: diff, answerHint: hint, mistake: false)
        })
        alert.addAction(SFDialogAction(title: "标记为错题", style: .destructive) { [weak self, weak alert] _ in
            guard let alert else { return }
            let diff = Int(alert.textFields?[2].text ?? "") ?? 3
            let hint = alert.textFields?[3].text ?? ""
            self?.saveProblem(title: alert.textFields?[0].text ?? "未命名错题", tag: alert.textFields?[1].text ?? "易错", difficulty: diff, answerHint: hint, mistake: true)
        })
        present(alert, animated: true)
    }

    private func saveProblem(title: String, tag: String, difficulty: Int, answerHint: String, mistake: Bool) {
        let meta = SFProblemMeta(
            title: title.isEmpty ? "未命名题目" : title,
            knowledgeTag: tag.isEmpty ? "数学" : tag,
            difficulty: difficulty,
            isMistake: mistake,
            stage: mistake ? .mistake : (filterStage ?? .example),
            pageIndex: currentPageIndex,
            answerHint: answerHint
        )
        problems.insert(meta, at: 0)
        library.saveProblems(problems, notebookId: notebookId)
        reloadList()
    }

    private func editProblem(_ item: SFProblemMeta) {
        let alert = SFGlassDialog(title: "编辑题目", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.text = item.title; $0.placeholder = "题目标题" }
        alert.addTextField { $0.text = item.knowledgeTag; $0.placeholder = "知识点" }
        alert.addTextField { $0.text = "\(item.difficulty)"; $0.placeholder = "难度 1–5"; $0.keyboardType = .numberPad }
        alert.addTextField { $0.text = item.answerHint; $0.placeholder = "答案提示 / 易错要点" }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "保存", style: .default) { [weak self] _ in
            guard let self = self, let index = self.problems.firstIndex(where: { $0.id == item.id }) else { return }
            self.problems[index].title = alert.textFields?[0].text ?? item.title
            self.problems[index].knowledgeTag = alert.textFields?[1].text ?? item.knowledgeTag
            if let diff = Int(alert.textFields?[2].text ?? "") {
                self.problems[index].difficulty = max(1, min(5, diff))
            }
            self.problems[index].answerHint = alert.textFields?[3].text ?? item.answerHint
            self.library.saveProblems(self.problems, notebookId: self.notebookId)
            self.reloadList()
        })
        present(alert, animated: true)
    }

    private func deleteProblem(_ item: SFProblemMeta) {
        let alert = SFGlassDialog(title: "删除题目？", message: item.title, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            self.problems.removeAll { $0.id == item.id }
            self.library.saveProblems(self.problems, notebookId: self.notebookId)
            self.reloadList()
        })
        present(alert, animated: true)
    }
}

/// WebDAV backup & sync settings backed by Keychain credentials (zero plaintext passwords).
public final class WebDavSettingsViewController: UIViewController {
    private let urlField = UITextField()
    private let userField = UITextField()
    private let passField = UITextField()
    private let autoSwitch = UISwitch()
    private let intervalSeg = UISegmentedControl(items: ["退后台自动备份", "每 15 分钟自动备份"])
    private let lastBackupLabel = UILabel()
    private let statusLabel = UILabel()
    public var currentDeviceID: String?
    public var onBackupRequested: ((WebDavSyncClient, String, String) async -> String)?
    public var onMergeRequested: ((WebDavSyncClient, String, String, String) async -> String)?
    public var onListDevicesRequested: ((WebDavSyncClient, String, String) async -> Result<[String], Error>)?
    public var onAutoBackupPolicyChanged: (() -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "WebDAV 云同步"
        SFDesignTokens.styleForm(view)

        let keyboardBar = UIToolbar()
        keyboardBar.sizeToFit()
        keyboardBar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]

        urlField.placeholder = "https://dav.example.com/sampifolio/"
        urlField.accessibilityLabel = "WebDAV 服务器地址"
        urlField.text = UserDefaults.standard.string(forKey: "sf.webdav.url") ?? ""
        SFDesignTokens.styleInput(urlField)
        urlField.autocapitalizationType = .none
        urlField.keyboardType = .URL
        urlField.inputAccessoryView = keyboardBar

        userField.placeholder = "用户名"
        userField.accessibilityLabel = "WebDAV 用户名"
        userField.text = UserDefaults.standard.string(forKey: "sf.webdav.user") ?? ""
        SFDesignTokens.styleInput(userField)
        userField.autocapitalizationType = .none
        userField.inputAccessoryView = keyboardBar

        passField.placeholder = "密码（加密存入 Keychain）"
        passField.accessibilityLabel = "WebDAV 密码"
        passField.isSecureTextEntry = true
        SFDesignTokens.styleInput(passField)
        passField.inputAccessoryView = keyboardBar
        urlField.addAction(UIAction { [weak self] _ in
            self?.passField.text = nil
        }, for: .editingChanged)
        if let address = urlField.text, !address.isEmpty,
           let saved = KeychainStore.read(key: "webdav-password." + address) ??
               (UserDefaults.standard.string(forKey: "sf.webdav.url") == address &&
                !UserDefaults.standard.bool(forKey: "sf.webdav.url.scoped") ? KeychainStore.read(key: "webdav-password") : nil) {
            passField.text = saved
        }

        statusLabel.numberOfLines = 0
        statusLabel.text = "支持坚果云 / Nextcloud / 自建 WebDAV 同步 `.sfwal` 增量日志。"
        statusLabel.textColor = .secondaryLabel
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true

        autoSwitch.onTintColor = SFDesignTokens.switchTint
        autoSwitch.accessibilityLabel = "自动备份"
        autoSwitch.isOn = UserDefaults.standard.bool(forKey: "sf.webdav.autoBackup")
        autoSwitch.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            UserDefaults.standard.set(self.autoSwitch.isOn, forKey: "sf.webdav.autoBackup")
            self.intervalSeg.isEnabled = self.autoSwitch.isOn
            self.onAutoBackupPolicyChanged?()
        }, for: .valueChanged)

        let autoTitle = UILabel()
        autoTitle.text = "自动备份当前笔记本"
        autoTitle.font = .preferredFont(forTextStyle: .body)
        autoTitle.adjustsFontForContentSizeCategory = true
        autoTitle.numberOfLines = 0
        let autoRow = UIStackView(arrangedSubviews: [autoTitle, UIView(), autoSwitch])
        autoRow.alignment = .center

        intervalSeg.selectedSegmentIndex = UserDefaults.standard.integer(forKey: "sf.webdav.autoInterval") == 1 ? 1 : 0
        intervalSeg.accessibilityLabel = "自动备份频率"
        intervalSeg.isEnabled = autoSwitch.isOn
        intervalSeg.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            UserDefaults.standard.set(self.intervalSeg.selectedSegmentIndex, forKey: "sf.webdav.autoInterval")
            self.onAutoBackupPolicyChanged?()
        }, for: .valueChanged)

        lastBackupLabel.numberOfLines = 0
        lastBackupLabel.font = .preferredFont(forTextStyle: .footnote)
        lastBackupLabel.adjustsFontForContentSizeCategory = true
        lastBackupLabel.textColor = .secondaryLabel
        refreshLastBackupLabel()

        let testBtn = makeBtn("保存并检测连通性", color: SFDesignTokens.primaryFill) { [weak self] in
            self?.testConnection()
        }
        let backupBtn = makeBtn("立即上传备份当前笔记本", color: SFDesignTokens.accent.withAlphaComponent(0.14), textColor: SFDesignTokens.accent) { [weak self] in
            self?.triggerBackup()
        }
        let listBtn = makeBtn("查看远端设备备份并合并", color: SFDesignTokens.accentIndigo.withAlphaComponent(0.14), textColor: SFDesignTokens.accentIndigo) { [weak self] in
            self?.listRemoteDevices()
        }
        let mergeBtn = makeBtn("按设备 UUID 手动合并", color: SFDesignTokens.subtleFill, textColor: .label) { [weak self] in
            self?.promptMerge()
        }

        let stack = UIStackView(arrangedSubviews: [
            urlField, userField, passField,
            testBtn, backupBtn, listBtn, mergeBtn,
            SFDesignTokens.sectionLabel("自动备份策略"),
            autoRow, intervalSeg, lastBackupLabel,
            statusLabel
        ])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func saveCredentials() -> (URL, String, String)? {
        let raw = urlField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            statusLabel.text = "请输入有效的 WebDAV HTTPS 地址"
            return nil
        }
        let user = userField.text ?? ""
        let pass = passField.text ?? ""
        UserDefaults.standard.set(true, forKey: "sf.webdav.url.scoped")
        UserDefaults.standard.set(raw, forKey: "sf.webdav.url")
        UserDefaults.standard.set(user, forKey: "sf.webdav.user")
        if !pass.isEmpty {
            KeychainStore.save(key: "webdav-password." + raw, value: pass)
        } else {
            KeychainStore.delete(key: "webdav-password." + raw)
        }
        return (url, user, pass)
    }

    private func testConnection() {
        guard let (url, user, pass) = saveCredentials() else { return }
        statusLabel.text = "正在检测 PROPFIND…"
        let client = WebDavSyncClient(endpoint: url)
        Task { @MainActor in
            let res = await client.checkReachability(username: user, password: pass)
            switch res {
            case .reachable: statusLabel.text = "✅ 连接成功，可直接备份同步"
            case .authRequired: statusLabel.text = "⚠️ 服务器可达，但需要认证（401），请核对用户名/密码"
            case .unreachable(let msg): statusLabel.text = "❌ 不可达：\(msg)"
            }
        }
    }

    private func refreshLastBackupLabel() {
        let lastStatus = UserDefaults.standard.string(forKey: "sf.webdav.lastBackupStatus") ?? "尚未自动或手动备份"
        if let ts = UserDefaults.standard.object(forKey: "sf.webdav.lastBackupAt") as? TimeInterval, ts > 0 {
            let date = Date(timeIntervalSince1970: ts)
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd HH:mm"
            lastBackupLabel.text = "最近备份：\(fmt.string(from: date)) · \(lastStatus)"
        } else {
            lastBackupLabel.text = "最近备份：\(lastStatus)"
        }
    }

    private func triggerBackup() {
        guard let (url, user, pass) = saveCredentials() else { return }
        guard let handler = onBackupRequested else {
            statusLabel.text = "⚠️ 当前上下文未配置备份处理器，请从笔记页面打开 WebDAV 设置。"
            return
        }
        statusLabel.text = "正在上传 `.sfwal`…"
        let client = WebDavSyncClient(endpoint: url)
        Task { @MainActor in
            let msg = await handler(client, user, pass)
            self.statusLabel.text = msg
            let looksFailed = msg.contains("失败") || msg.contains("错误") || msg.contains("不可达") || msg.contains("无法") || msg.hasPrefix("❌") || msg.hasPrefix("⚠️")
            if !looksFailed {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "sf.webdav.lastBackupAt")
            }
            UserDefaults.standard.set(msg, forKey: "sf.webdav.lastBackupStatus")
            self.refreshLastBackupLabel()
        }
    }

    private func listRemoteDevices() {
        guard let (url, user, pass) = saveCredentials() else { return }
        guard let handler = onListDevicesRequested else {
            statusLabel.text = "⚠️ 当前上下文未配置远端设备列表处理器。"
            return
        }
        statusLabel.text = "正在拉取远端设备列表…"
        let client = WebDavSyncClient(endpoint: url)
        Task { @MainActor in
            let res = await handler(client, user, pass)
            switch res {
            case .failure(let err):
                self.statusLabel.text = "❌ 读取远端列表失败：\(err.localizedDescription)"
            case .success(let devices):
                if devices.isEmpty {
                    self.statusLabel.text = "远端尚无当前笔记本的设备备份。"
                    return
                }
                self.statusLabel.text = "共发现 \(devices.count) 台设备备份。"
                let sheet = SFGlassDialog(title: "选择要合并的远端设备", message: "点选设备日志下载并 CRDT 合并到当前笔记本", preferredStyle: .actionSheet)
                for id in devices {
                    let tag = (id == self.currentDeviceID) ? "（本机）" : ""
                    sheet.addAction(SFDialogAction(title: "\(id)\(tag)", style: .default) { [weak self] _ in
                        guard let self = self, let mergeHandler = self.onMergeRequested else { return }
                        self.statusLabel.text = "正在下载并合并 \(id)…"
                        Task { @MainActor in
                            self.statusLabel.text = await mergeHandler(client, user, pass, id)
                        }
                    })
                }
                sheet.addAction(SFDialogAction(title: "取消", style: .cancel))
                self.present(sheet, animated: true)
            }
        }
    }

    private func promptMerge() {
        let alert = SFGlassDialog(title: "合并设备日志", message: "输入来源设备 UUID", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "设备 UUID"; $0.autocapitalizationType = .none }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "合并", style: .default) { [weak self, weak alert] _ in
            guard let alert else { return }
            guard let self = self, let id = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), UUID(uuidString: id) != nil,
                  let (url, user, pass) = self.saveCredentials(), let handler = self.onMergeRequested else {
                self?.statusLabel.text = "请输入有效的设备 UUID，并配置合并回调"
                return
            }
            self.statusLabel.text = "正在下载并合并…"
            Task { @MainActor in self.statusLabel.text = await handler(WebDavSyncClient(endpoint: url), user, pass, id) }
        })
        present(alert, animated: true)
    }

    private func makeBtn(_ title: String, color: UIColor, textColor: UIColor = .white, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        SFDesignTokens.styleActionButton(b)
        b.backgroundColor = color
        b.setTitleColor(textColor, for: .normal)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }
}
