import UIKit
import ImageIO
import SFModel
import SFStorage
import SFNetwork
import SFUIKitDesign

/// Shared top glass segmented control for switching between Page Manager and Problem Bank.
@MainActor
private func makeSharedTopTabSwitcher(
    selectedIndex: Int,
    onSelect: @escaping (Int) -> Void
) -> (container: UIView, segmented: UISegmentedControl) {
    let glass = SFGlassMaterialView(
        interactive: true,
        shape: .rounded(14),
        fallbackColor: .secondarySystemGroupedBackground
    )
    glass.translatesAutoresizingMaskIntoConstraints = false

    let seg = UISegmentedControl(items: ["页面管理", "题库与错题"])
    seg.selectedSegmentIndex = selectedIndex
    seg.selectedSegmentTintColor = SFDesignTokens.selectionFill
    seg.setTitleTextAttributes([
        .foregroundColor: SFDesignTokens.brandText,
        .font: UIFont.preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
    ], for: .selected)
    seg.setTitleTextAttributes([
        .foregroundColor: UIColor.label,
        .font: UIFont.preferredFont(forTextStyle: .subheadline)
    ], for: .normal)
    seg.accessibilityLabel = "页面与题库切换"
    seg.translatesAutoresizingMaskIntoConstraints = false
    seg.addAction(UIAction { [weak seg] _ in
        guard let seg else { return }
        onSelect(seg.selectedSegmentIndex)
    }, for: .valueChanged)

    glass.contentView.addSubview(seg)
    NSLayoutConstraint.activate([
        seg.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: 4),
        seg.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -4),
        seg.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 4),
        seg.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -4),
        glass.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
    ])
    return (glass, seg)
}

extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight]
        ])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}

/// Multi-page management sheet: switch, add, duplicate, bookmark filter, optional PDF thumbnails, jump, delete,
/// and shared top glass tab switcher to jump into Problem Bank without losing filter/search state.
public final class PageManagerSheetViewController: UIViewController {
    public var notebookId: String = "default-ipad-notebook"
    public var pageCount: Int = 1
    public var currentPageIndex: Int = 0
    public var bookmarkedPages: Set<Int> = []
    public var thumbnailProvider: ((Int, @escaping (UIImage?) -> Void) -> Void)?
    public var showsTopSwitcher: Bool = true

    public var onSelectPage: ((Int) -> Void)?
    public var onAddPage: (() -> Void)?
    public var onDuplicatePage: ((Int) -> Void)?
    public var onDeletePage: ((Int) -> Void)?
    public var onToggleBookmark: ((Int) -> Void)?
    public var onSetBookmark: ((Int, Bool, @escaping (Bool) -> Void) -> Void)?
    private var pendingBookmarks: [Int: UUID] = [:]
    public var onInsertProblem: ((SFProblemMeta) -> Void)?
    public var onSwitchTab: ((Int) -> Void)?

    private var bookmarkFilterOnly = false
    private let windowSize = 100
    private var windowStart = 0
    private let listStack = UIStackView()
    private let filterSeg = UISegmentedControl(items: ["全部页面", "仅书签"])
    private var thumbBorderViews: [UIView] = []
    private let pageContentContainer = UIView()
    private var embeddedProblemBank: ProblemBankViewController?
    private var topSwitcherSeg: UISegmentedControl?

    public override func viewDidLoad() {
        super.viewDidLoad()
        pageCount = max(1, pageCount)
        currentPageIndex = min(max(0, currentPageIndex), pageCount - 1)
        bookmarkedPages = bookmarkedPages.filter { (0..<pageCount).contains($0) }
        windowStart = (currentPageIndex / windowSize) * windowSize
        title = "页面管理（共 \(pageCount) 页）"
        SFDesignTokens.styleForm(view)

        let outerStack = UIStackView()
        outerStack.axis = .vertical
        outerStack.spacing = 12
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(outerStack)

        NSLayoutConstraint.activate([
            outerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            outerStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            outerStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            outerStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])

        if showsTopSwitcher {
            let switcher = makeSharedTopTabSwitcher(selectedIndex: 0) { [weak self] idx in
                self?.handleTabSwitch(to: idx)
            }
            topSwitcherSeg = switcher.segmented
            outerStack.addArrangedSubview(switcher.container)
        }

        pageContentContainer.translatesAutoresizingMaskIntoConstraints = false
        outerStack.addArrangedSubview(pageContentContainer)

        let addBtn = SFDesignTokens.button()
        var addStyle = SFDesignTokens.actionConfiguration("新建空白页", role: .primary)
        addStyle.image = UIImage(systemName: "plus")
        addStyle.imagePadding = 8
        addBtn.configuration = addStyle
        addBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        addBtn.addAction(UIAction { [weak self] _ in
            self?.onAddPage?()
            self?.dismiss(animated: true)
        }, for: .touchUpInside)

        let jumpBtn = SFDesignTokens.button()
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
            self.windowStart = self.bookmarkFilterOnly ? 0 : (self.currentPageIndex / self.windowSize) * self.windowSize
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
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        pageContentContainer.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: pageContentContainer.topAnchor),
            stack.leadingAnchor.constraint(equalTo: pageContentContainer.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: pageContentContainer.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: pageContentContainer.bottomAnchor),
            listStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            listStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        reloadPages()
    }

    private func handleTabSwitch(to idx: Int) {
        if let onSwitchTab = onSwitchTab {
            if idx != 0 {
                topSwitcherSeg?.selectedSegmentIndex = 0
                dismiss(animated: true) { onSwitchTab(idx) }
            }
            return
        }
        guard let outerStack = pageContentContainer.superview as? UIStackView else { return }
        if idx == 0 {
            title = "页面管理（共 \(pageCount) 页）"
            pageContentContainer.isHidden = false
            embeddedProblemBank?.view.isHidden = true
        } else {
            title = "题库与错题本"
            if embeddedProblemBank == nil {
                let pb = ProblemBankViewController()
                pb.showsTopSwitcher = false
                pb.notebookId = notebookId
                pb.currentPageIndex = currentPageIndex
                pb.onJumpToPage = { [weak self] page in self?.onSelectPage?(page) }
                pb.onInsertProblem = { [weak self] meta in self?.onInsertProblem?(meta) }
                addChild(pb)
                pb.view.translatesAutoresizingMaskIntoConstraints = false
                outerStack.addArrangedSubview(pb.view)
                pb.didMove(toParent: self)
                embeddedProblemBank = pb
            }
            pageContentContainer.isHidden = true
            embeddedProblemBank?.view.isHidden = false
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        let sep = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        for v in thumbBorderViews { v.layer.borderColor = sep }
    }

    private func addWindowButton(_ title: String, start: Int) {
        let button = SFDesignTokens.button(configuration: SFDesignTokens.actionConfiguration(title, role: .secondary))
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.windowStart = start
            self.reloadPages()
            (self.listStack.superview as? UIScrollView)?.setContentOffset(.zero, animated: false)
        }, for: .touchUpInside)
        listStack.addArrangedSubview(button)
    }

    private func reloadPages() {
        filterSeg.setTitle("仅书签 (\(bookmarkedPages.count))", forSegmentAt: 1)
        thumbBorderViews.removeAll()
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        // Bound thumbnail requests and view creation for long imported PDFs.
        let marks = bookmarkFilterOnly ? bookmarkedPages.sorted() : nil
        let count = marks?.count ?? pageCount
        guard count > 0 else {
            let empty = UILabel()
            empty.text = "暂无书签页面。点击星标即可收藏重点页。"
            empty.textColor = .secondaryLabel
            empty.numberOfLines = 0
            listStack.addArrangedSubview(empty)
            return
        }

        windowStart = min(windowStart, ((count - 1) / windowSize) * windowSize)
        let end = windowStart + min(windowSize, count - windowStart)
        if windowStart > 0 { addWindowButton("上一组页面", start: windowStart - windowSize) }
        for offset in windowStart..<end {
            let idx = marks?[offset] ?? offset
            let row = UIStackView()
            row.spacing = 8
            row.alignment = .center
            row.isLayoutMarginsRelativeArrangement = true
            row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 8)
            row.backgroundColor = idx == currentPageIndex ? SFDesignTokens.selectionFill : SFDesignTokens.surfaceElevated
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
                    DispatchQueue.main.async { [weak thumb] in thumb?.image = img }
                }
                row.addArrangedSubview(thumb)
            }

            let selectBtn = SFDesignTokens.button()
            let mark = bookmarkedPages.contains(idx) ? " ★" : ""
            let cur = idx == currentPageIndex ? "（当前）" : ""
            selectBtn.setTitle("第 \(idx + 1) 页\(mark) \(cur)", for: .normal)
            selectBtn.titleLabel?.font = .preferredFont(forTextStyle: .body)
            selectBtn.titleLabel?.adjustsFontForContentSizeCategory = true
            selectBtn.titleLabel?.numberOfLines = 0
            selectBtn.contentHorizontalAlignment = .leading
            selectBtn.setTitleColor(idx == currentPageIndex ? SFDesignTokens.brandText : .label, for: .normal)
            selectBtn.backgroundColor = .clear
            SFDesignTokens.padButton(selectBtn, vertical: 14, horizontal: 2)
            selectBtn.addAction(UIAction { [weak self] _ in
                self?.onSelectPage?(idx)
                self?.dismiss(animated: true)
            }, for: .touchUpInside)

            let starBtn = SFDesignTokens.button()
            starBtn.setImage(UIImage(systemName: bookmarkedPages.contains(idx) ? "star.fill" : "star"), for: .normal)
            starBtn.tintColor = .systemOrange
            starBtn.accessibilityLabel = bookmarkedPages.contains(idx) ? "移除第 \(idx + 1) 页书签" : "为第 \(idx + 1) 页添加书签"
            starBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
            starBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
            starBtn.isEnabled = pendingBookmarks[idx] == nil
            starBtn.addAction(UIAction { [weak self, weak starBtn] _ in
                guard let self, self.pendingBookmarks[idx] == nil else { return }
                let request = UUID()
                let book = self.notebookId
                self.pendingBookmarks[idx] = request
                starBtn?.isEnabled = false
                let desired = !self.bookmarkedPages.contains(idx)
                let finish: (Bool) -> Void = { [weak self] ok in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.pendingBookmarks[idx] == request else { return }
                        self.pendingBookmarks[idx] = nil
                        guard self.notebookId == book, idx < self.pageCount else { return }
                        if ok {
                            if desired { self.bookmarkedPages.insert(idx) }
                            else { self.bookmarkedPages.remove(idx) }
                        }
                        self.reloadPages()
                    }
                }
                if let save = self.onSetBookmark { save(idx, desired, finish) }
                else if let toggle = self.onToggleBookmark { toggle(idx); finish(true) }
                else { finish(false) }
            }, for: .touchUpInside)

            var pageActions: [UIMenuElement] = [UIAction(title: "复制页面", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                self?.onDuplicatePage?(idx)
                self?.dismiss(animated: true)
            }]
            if pageCount > 1 {
                pageActions.append(UIAction(title: "删除页面", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    guard let self, let remove = self.onDeletePage else { return }
                    self.dismiss(animated: true) { remove(idx) }
                })
            }
            let menuButton = SFDesignTokens.button()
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
        if end < count { addWindowButton("下一组页面", start: end) }
    }

    private func promptJumpToPage() {
        let alert = SFGlassDialog(title: "跳转到页面", message: "输入页码（1–\(pageCount)）", preferredStyle: .alert)
        alert.addTextField { $0.keyboardType = .numberPad; $0.placeholder = "\(self.currentPageIndex + 1)" }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "跳转", style: .default, allowsCommandReturn: true) { [weak self, weak alert] _ in
            guard let self = self else { return }
            let raw = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let num = Int(raw), (1...self.pageCount).contains(num) else {
                let err = SFGlassDialog(
                    title: "页码无效",
                    message: "请输入 1 到 \(self.pageCount) 之间的整数页码。",
                    preferredStyle: .alert
                )
                err.addAction(SFDialogAction(title: "好", style: .default, allowsCommandReturn: true))
                self.present(err, animated: true)
                return
            }
            self.onSelectPage?(num - 1)
            self.dismiss(animated: true)
        })
        present(alert, animated: true)
    }
}

/// Upgraded B8 Problem Bank: cross-notebook search, adaptive 2-col grid, distinct favorite (`bookmark`)
/// vs difficulty (`难度 X/5 ★`), combo filters (stage/mastery/favorite/mistake/tags AND-OR/difficulty),
/// explicit `插入当前页 ＋` button, and multi-select Student/Teacher Handout PDF builder.
public final class ProblemBankViewController: UIViewController {
    public var notebookId: String = "default-ipad-notebook"
    public var currentPageIndex: Int = 0
    public var library: NotebookLibraryStore = NotebookLibraryStore()
    public var showsTopSwitcher: Bool = true
    public var notebookTitles: [String: String] = [:]
    public var onJumpToPage: ((Int) -> Void)?
    public var onInsertProblem: ((SFProblemMeta) -> Void)?
    public var onSwitchTab: ((Int) -> Void)?
    public var maskedRegionsProvider: ((SFProblemMeta) -> [CGRect])?
    /// Injected on-device assistant for "本地智能打标"; nil hides the tagging entry.
    public var localAssistant: LocalAssistantService?
    /// Injected local OCR recognizer for "识别图片文字"; nil hides the OCR entry.
    public var ocrRecognizer: LocalOCRRecognizer?

    private enum Scope: Int {
        case currentNotebook = 0
        case allNotebooks = 1
    }

    private enum TagMatchMode: Int {
        case any = 0 // OR
        case all = 1 // AND
    }

    private static let problemThumbCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 120
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    // Serialize problem edits from different windows and keep disk/JSON work
    // off UIKit's main actor. A newer scope or refresh supersedes older reads.
    private static let libraryQueue = DispatchQueue(label: "com.sampifolio.problems", qos: .userInitiated)
    private var readID = UUID()
    private var isLoading = false
    private var scope: Scope = .currentNotebook
    private var problems: [SFProblemMeta] = []
    private var searchText: String = ""
    private var searchDebounce: DispatchWorkItem?
    private var filterMistakeOnly = false
    private var filterFavoriteOnly = false
    private var filterStage: SFTeachingStage? = nil
    private var filterMastery: SFProblemMastery? = nil
    private var filterDifficulty: Int? = nil
    private var selectedTags: Set<String> = []
    private var tagMatchMode: TagMatchMode = .any
    private var showAdvancedFilters = false

    private var isMultiSelectMode = false
    private var selectedProblemIds: [String] = [] // Ordered for handout generation
    private var lastGridColumns: Int = 0

    private let contentContainer = UIView()
    private var embeddedPageManager: PageManagerSheetViewController?
    private var topSwitcherSeg: UISegmentedControl?

    deinit {
        searchDebounce?.cancel()
    }

    public override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        Self.problemThumbCache.removeAllObjects()
    }

    private enum BankMode: Int {
        case all = 0
        case mistakes = 1
        case knowledge = 2
    }

    private var bankMode: BankMode = .all
    private let modeSeg = UISegmentedControl(items: ["题库", "错题本", "知识点"])
    private let scopeMenuBtn = SFDesignTokens.button()
    private let searchField = UITextField()
    public var guideTargets: [UIView] { [searchField, filterToggleBtn] }
    private let filterToggleBtn = SFDesignTokens.button()
    private let stageWrap = UIView()
    private let stageScroll = UIScrollView()
    private let stageStack = UIStackView()
    private let stageFadeMask = CAGradientLayer()
    private let advancedFilterPanel = UIView()
    private let masterySeg = UISegmentedControl(items: ["全部", "未学习", "学习中", "已掌握"])
    private let difficultySeg = UISegmentedControl(items: ["全部", "1★", "2★", "3★", "4★", "5★"])
    private let tagMatchSeg = UISegmentedControl(items: ["任一标签 (OR)", "全部标签 (AND)"])
    private let tagChipsStack = UIStackView()
    private let scrollView = UIScrollView()
    private let listStack = UIStackView()
    private let normalFooterBar = UIView()
    private let batchBar = SFGlassMaterialView(interactive: false, shape: .rounded(18), fallbackColor: .secondarySystemGroupedBackground)
    private let batchCountLabel = UILabel()
    private var batchExportBtn: UIButton!
    private var resultCountLabel = UILabel()

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "题库与错题本"
        SFDesignTokens.styleForm(view)
        let outerStack = UIStackView()
        outerStack.axis = .vertical
        outerStack.spacing = 10
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(outerStack)

        NSLayoutConstraint.activate([
            outerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            outerStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            outerStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            outerStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        ])

        if showsTopSwitcher {
            let switcher = makeSharedTopTabSwitcher(selectedIndex: 1) { [weak self] idx in
                self?.handleTabSwitch(to: idx)
            }
            topSwitcherSeg = switcher.segmented
            outerStack.addArrangedSubview(switcher.container)
        }

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        outerStack.addArrangedSubview(contentContainer)

        setupContentUI()
        rebuildStageChips()
        reloadDataFromStore()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = stageWrap.bounds.width
        if w > 24 {
            stageFadeMask.frame = stageWrap.bounds
            let fadeStart = NSNumber(value: Float(max(0.5, (w - 18) / w)))
            stageFadeMask.locations = [0, fadeStart, 1]
            stageWrap.layer.mask = stageFadeMask
        }
        let width = scrollView.bounds.width
        guard width > 40 else { return }
        let cols = width >= 600 ? 2 : 1
        if cols != lastGridColumns {
            lastGridColumns = cols
            reloadList()
        }
    }

    private func handleTabSwitch(to idx: Int) {
        if let onSwitchTab = onSwitchTab {
            if idx != 1 {
                topSwitcherSeg?.selectedSegmentIndex = 1
                onSwitchTab(idx)
            }
            return
        }
        guard let outerStack = contentContainer.superview as? UIStackView else { return }
        if idx == 1 {
            title = "题库与错题本"
            contentContainer.isHidden = false
            embeddedPageManager?.view.isHidden = true
        } else {
            title = "页面管理"
            if embeddedPageManager == nil {
                let pm = PageManagerSheetViewController()
                pm.showsTopSwitcher = false
                pm.notebookId = notebookId
                pm.pageCount = min(max(0, currentPageIndex), Int(UInt32.max) - 1) + 1
                pm.currentPageIndex = currentPageIndex
                pm.onSelectPage = { [weak self] page in self?.onJumpToPage?(page) }
                pm.onInsertProblem = { [weak self] meta in self?.onInsertProblem?(meta) }
                addChild(pm)
                pm.view.translatesAutoresizingMaskIntoConstraints = false
                outerStack.addArrangedSubview(pm.view)
                pm.didMove(toParent: self)
                embeddedPageManager = pm
            }
            contentContainer.isHidden = true
            embeddedPageManager?.view.isHidden = false
        }
    }

    private func setupContentUI() {

        // Single 34 pt mode segmented control
        modeSeg.selectedSegmentIndex = 0
        modeSeg.backgroundColor = SFDesignTokens.recessed
        modeSeg.selectedSegmentTintColor = SFDesignTokens.surfaceElevated
        modeSeg.setTitleTextAttributes([
            .foregroundColor: UIColor.label,
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold)
        ], for: .selected)
        modeSeg.setTitleTextAttributes([
            .foregroundColor: UIColor.secondaryLabel,
            .font: UIFont.systemFont(ofSize: 13, weight: .medium)
        ], for: .normal)
        modeSeg.heightAnchor.constraint(equalToConstant: 34).isActive = true
        modeSeg.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.bankMode = BankMode(rawValue: self.modeSeg.selectedSegmentIndex) ?? .all
            self.filterMistakeOnly = (self.bankMode == .mistakes)
            if self.bankMode == .knowledge {
                self.showAdvancedFilters = true
                self.advancedFilterPanel.isHidden = false
                self.updateFilterToggleAppearance()
            }
            self.rebuildStageChips()
            self.reloadList()
        }, for: .valueChanged)

        // 36 pt recessed search field + adjacent 36×36 filter toggle icon button
        searchField.placeholder = "搜索标题、知识点、标签、题干…"
        searchField.accessibilityLabel = "搜索题目"
        searchField.font = .systemFont(ofSize: 14, weight: .regular)
        searchField.backgroundColor = SFDesignTokens.recessed
        searchField.layer.cornerRadius = 10
        searchField.layer.cornerCurve = .continuous
        searchField.layer.borderWidth = 1
        SFDesignTokens.setBorder(searchField, color: SFDesignTokens.hairlineBorder, width: searchField.layer.borderWidth)
        let searchIconWrap = UIView(frame: CGRect(x: 0, y: 0, width: 34, height: 36))
        let searchIcon = UIImageView(image: UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)))
        searchIcon.tintColor = .secondaryLabel
        searchIcon.frame = CGRect(x: 10, y: 10, width: 16, height: 16)
        searchIconWrap.addSubview(searchIcon)
        searchField.leftView = searchIconWrap
        searchField.leftViewMode = .always
        searchField.clearButtonMode = .whileEditing
        searchField.returnKeyType = .search
        searchField.heightAnchor.constraint(equalToConstant: 36).isActive = true
        searchField.addAction(UIAction { [weak self] _ in
            guard let self, self.searchField.markedTextRange == nil else { return }
            self.searchDebounce?.cancel()
            let nextText = self.searchField.text ?? ""
            if nextText.isEmpty {
                self.searchText = ""
                self.reloadList()
                return
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.searchText = self.searchField.text ?? ""
                self.reloadList()
            }
            self.searchDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
        }, for: .editingChanged)
        searchField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.searchDebounce?.cancel()
            self.searchText = self.searchField.text ?? ""
            self.reloadList()
            self.searchField.resignFirstResponder()
        }, for: .editingDidEndOnExit)

        filterToggleBtn.setImage(UIImage(systemName: "line.3.horizontal.decrease.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)), for: .normal)
        filterToggleBtn.tintColor = SFDesignTokens.brandAccent
        filterToggleBtn.backgroundColor = SFDesignTokens.surfaceElevated
        filterToggleBtn.layer.cornerRadius = 10
        filterToggleBtn.layer.cornerCurve = .continuous
        filterToggleBtn.layer.borderWidth = 1
        SFDesignTokens.setBorder(filterToggleBtn, color: SFDesignTokens.hairlineBorder, width: filterToggleBtn.layer.borderWidth)
        SFDesignTokens.applyIconInteraction(to: filterToggleBtn, tooltip: "展开或收起筛选")
        filterToggleBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        filterToggleBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        filterToggleBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.showAdvancedFilters.toggle()
            self.advancedFilterPanel.isHidden = !self.showAdvancedFilters
            self.updateFilterToggleAppearance()
        }, for: .touchUpInside)

        let searchRow = UIStackView(arrangedSubviews: [searchField, filterToggleBtn])
        searchRow.axis = .horizontal
        searchRow.spacing = 8
        searchRow.alignment = .center

        // Horizontal 28 pt chips with 18 pt right-edge fade mask
        stageWrap.translatesAutoresizingMaskIntoConstraints = false
        stageWrap.heightAnchor.constraint(equalToConstant: 32).isActive = true
        stageScroll.showsHorizontalScrollIndicator = true
        stageScroll.translatesAutoresizingMaskIntoConstraints = false
        stageWrap.addSubview(stageScroll)
        stageStack.spacing = 6
        stageStack.alignment = .center
        stageStack.translatesAutoresizingMaskIntoConstraints = false
        stageScroll.addSubview(stageStack)
        stageFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        stageFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        stageFadeMask.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        NSLayoutConstraint.activate([
            stageScroll.topAnchor.constraint(equalTo: stageWrap.topAnchor),
            stageScroll.bottomAnchor.constraint(equalTo: stageWrap.bottomAnchor),
            stageScroll.leadingAnchor.constraint(equalTo: stageWrap.leadingAnchor),
            stageScroll.trailingAnchor.constraint(equalTo: stageWrap.trailingAnchor),
            stageStack.topAnchor.constraint(equalTo: stageScroll.contentLayoutGuide.topAnchor),
            stageStack.bottomAnchor.constraint(equalTo: stageScroll.contentLayoutGuide.bottomAnchor),
            stageStack.leadingAnchor.constraint(equalTo: stageScroll.contentLayoutGuide.leadingAnchor),
            stageStack.trailingAnchor.constraint(equalTo: stageScroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stageStack.heightAnchor.constraint(equalTo: stageScroll.frameLayoutGuide.heightAnchor)
        ])

        buildAdvancedFilterPanel()

        resultCountLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        resultCountLabel.textColor = .secondaryLabel

        scopeMenuBtn.showsMenuAsPrimaryAction = true
        scopeMenuBtn.heightAnchor.constraint(equalToConstant: 28).isActive = true
        updateScopeMenu()

        let countRow = UIStackView(arrangedSubviews: [resultCountLabel, UIView(), scopeMenuBtn])
        countRow.axis = .horizontal
        countRow.alignment = .center

        // Scrollable card grid
        scrollView.keyboardDismissMode = .interactive
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        listStack.axis = .vertical
        listStack.spacing = 10
        listStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(listStack)

        buildNormalFooterBar()
        buildBatchBar()

        let stack = UIStackView(arrangedSubviews: [
            modeSeg,
            searchRow,
            stageWrap,
            advancedFilterPanel,
            countRow,
            scrollView,
            normalFooterBar,
            batchBar
        ])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            stack.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
            listStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -8),
            listStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])
    }

    private func buildAdvancedFilterPanel() {
        SFDesignTokens.styleContentSurface(advancedFilterPanel)
        advancedFilterPanel.isHidden = true

        masterySeg.selectedSegmentIndex = 0
        masterySeg.selectedSegmentTintColor = SFDesignTokens.selectionFill
        masterySeg.setTitleTextAttributes([.foregroundColor: SFDesignTokens.brandText], for: .selected)
        masterySeg.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            switch self.masterySeg.selectedSegmentIndex {
            case 1: self.filterMastery = .notStarted
            case 2: self.filterMastery = .learning
            case 3: self.filterMastery = .mastered
            default: self.filterMastery = nil
            }
            self.updateFilterToggleAppearance()
            self.reloadList()
        }, for: .valueChanged)

        difficultySeg.selectedSegmentIndex = 0
        difficultySeg.selectedSegmentTintColor = SFDesignTokens.selectionFill
        difficultySeg.setTitleTextAttributes([.foregroundColor: SFDesignTokens.brandText], for: .selected)
        difficultySeg.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let idx = self.difficultySeg.selectedSegmentIndex
            self.filterDifficulty = idx == 0 ? nil : idx
            self.updateFilterToggleAppearance()
            self.reloadList()
        }, for: .valueChanged)

        tagMatchSeg.selectedSegmentIndex = 0
        tagMatchSeg.selectedSegmentTintColor = SFDesignTokens.selectionFill
        tagMatchSeg.setTitleTextAttributes([.foregroundColor: SFDesignTokens.brandText], for: .selected)
        tagMatchSeg.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.tagMatchMode = TagMatchMode(rawValue: self.tagMatchSeg.selectedSegmentIndex) ?? .any
            self.reloadList()
        }, for: .valueChanged)

        let tagScroll = UIScrollView()
        tagScroll.showsHorizontalScrollIndicator = true
        tagChipsStack.spacing = 6
        tagChipsStack.alignment = .center
        tagChipsStack.translatesAutoresizingMaskIntoConstraints = false
        tagScroll.addSubview(tagChipsStack)
        tagScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        NSLayoutConstraint.activate([
            tagChipsStack.topAnchor.constraint(equalTo: tagScroll.contentLayoutGuide.topAnchor),
            tagChipsStack.bottomAnchor.constraint(equalTo: tagScroll.contentLayoutGuide.bottomAnchor),
            tagChipsStack.leadingAnchor.constraint(equalTo: tagScroll.contentLayoutGuide.leadingAnchor),
            tagChipsStack.trailingAnchor.constraint(equalTo: tagScroll.contentLayoutGuide.trailingAnchor),
            tagChipsStack.heightAnchor.constraint(equalTo: tagScroll.frameLayoutGuide.heightAnchor)
        ])

        let resetBtn = SFDesignTokens.button()
        resetBtn.setTitle("重置筛选", for: .normal)
        resetBtn.setTitleColor(SFDesignTokens.brandText, for: .normal)
        resetBtn.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
        resetBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        resetBtn.addAction(UIAction { [weak self] _ in self?.resetAllFilters() }, for: .touchUpInside)

        let tagHeader = UIStackView(arrangedSubviews: [
            SFGlassComponents.label("多标签筛选", .footnote, weight: .semibold, color: .secondaryLabel),
            UIView(),
            resetBtn
        ])
        tagHeader.alignment = .center

        let panelStack = UIStackView(arrangedSubviews: [
            labeledRow("掌握度", masterySeg),
            labeledRow("难度", difficultySeg),
            tagHeader,
            tagMatchSeg,
            tagScroll
        ])
        panelStack.axis = .vertical
        panelStack.spacing = 8
        panelStack.isLayoutMarginsRelativeArrangement = true
        panelStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        panelStack.translatesAutoresizingMaskIntoConstraints = false
        advancedFilterPanel.addSubview(panelStack)
        NSLayoutConstraint.activate([
            panelStack.topAnchor.constraint(equalTo: advancedFilterPanel.topAnchor),
            panelStack.bottomAnchor.constraint(equalTo: advancedFilterPanel.bottomAnchor),
            panelStack.leadingAnchor.constraint(equalTo: advancedFilterPanel.leadingAnchor),
            panelStack.trailingAnchor.constraint(equalTo: advancedFilterPanel.trailingAnchor)
        ])
    }

    private func labeledRow(_ title: String, _ control: UIView) -> UIStackView {
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        lbl.textColor = .secondaryLabel
        lbl.widthAnchor.constraint(equalToConstant: 52).isActive = true
        let row = UIStackView(arrangedSubviews: [lbl, control])
        row.spacing = 8
        row.alignment = .center
        return row
    }

    private func updateScopeMenu() {
        var cfg = UIButton.Configuration.filled()
        cfg.title = (scope == .currentNotebook) ? "当前本 ▾" : "全部笔记 ▾"
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = SFDesignTokens.recessed
        cfg.baseForegroundColor = .secondaryLabel
        cfg.background.strokeColor = SFDesignTokens.hairlineBorder
        cfg.background.strokeWidth = 1
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 12, weight: .semibold)
            return copy
        }
        scopeMenuBtn.configuration = cfg
        scopeMenuBtn.menu = UIMenu(children: [
            UIAction(title: "当前本", state: scope == .currentNotebook ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.scope = .currentNotebook
                self.updateScopeMenu()
                self.reloadDataFromStore()
            },
            UIAction(title: "全部笔记", state: scope == .allNotebooks ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.scope = .allNotebooks
                self.updateScopeMenu()
                self.reloadDataFromStore()
            }
        ])
    }

    private func buildNormalFooterBar() {
        let sep = UIView()
        sep.backgroundColor = SFDesignTokens.hairlineBorder
        sep.translatesAutoresizingMaskIntoConstraints = false
        normalFooterBar.addSubview(sep)

        let batchBtn = SFDesignTokens.button()
        var bCfg = UIButton.Configuration.filled()
        bCfg.title = "批量选题"
        bCfg.image = UIImage(systemName: "checklist", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        bCfg.imagePadding = 6
        bCfg.baseBackgroundColor = SFDesignTokens.recessed
        bCfg.baseForegroundColor = .label
        bCfg.cornerStyle = .capsule
        bCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 14, weight: .semibold)
            return copy
        }
        batchBtn.configuration = bCfg
        batchBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        batchBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.isMultiSelectMode = true
            self.updateMultiSelectAppearance()
            self.reloadList()
        }, for: .touchUpInside)

        let addBtn = SFDesignTokens.button()
        var aCfg = UIButton.Configuration.filled()
        aCfg.title = "录入当前页"
        aCfg.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        aCfg.imagePadding = 6
        aCfg.baseBackgroundColor = SFDesignTokens.actionFill
        aCfg.baseForegroundColor = SFDesignTokens.onActionFill
        aCfg.cornerStyle = .capsule
        aCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 14, weight: .semibold)
            return copy
        }
        addBtn.configuration = aCfg
        addBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        addBtn.addAction(UIAction { [weak self] _ in self?.presentAddProblemEditor() }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [batchBtn, addBtn])
        row.axis = .horizontal
        row.spacing = 10
        row.distribution = .fillEqually
        row.translatesAutoresizingMaskIntoConstraints = false
        normalFooterBar.addSubview(row)

        NSLayoutConstraint.activate([
            sep.topAnchor.constraint(equalTo: normalFooterBar.topAnchor),
            sep.leadingAnchor.constraint(equalTo: normalFooterBar.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: normalFooterBar.trailingAnchor),
            sep.heightAnchor.constraint(equalToConstant: 0.5),

            row.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 10),
            row.leadingAnchor.constraint(equalTo: normalFooterBar.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: normalFooterBar.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: normalFooterBar.bottomAnchor)
        ])
    }

    private func buildBatchBar() {
        batchBar.isHidden = true
        batchCountLabel.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        batchCountLabel.textColor = .label

        let doneBtn = SFDesignTokens.button()
        doneBtn.setTitle("完成", for: .normal)
        doneBtn.setTitleColor(.label, for: .normal)
        doneBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        doneBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.isMultiSelectMode = false
            self.updateMultiSelectAppearance()
            self.reloadList()
        }, for: .touchUpInside)

        let clearBtn = SFDesignTokens.button()
        clearBtn.setTitle("清空", for: .normal)
        clearBtn.setTitleColor(SFDesignTokens.brandText, for: .normal)
        clearBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        clearBtn.addAction(UIAction { [weak self] _ in
            self?.selectedProblemIds.removeAll()
            self?.updateBatchBar()
            self?.reloadList()
        }, for: .touchUpInside)

        let exportBtn = SFDesignTokens.button()
        var cfg = UIButton.Configuration.filled()
        cfg.title = "生成讲义 PDF"
        cfg.image = UIImage(systemName: "doc.richtext")
        cfg.imagePadding = 6
        cfg.baseBackgroundColor = SFDesignTokens.actionFill
        cfg.baseForegroundColor = SFDesignTokens.onActionFill
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        exportBtn.configuration = cfg
        exportBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        exportBtn.addAction(UIAction { [weak self] _ in self?.presentHandoutPreview() }, for: .touchUpInside)
        batchExportBtn = exportBtn

        let row = UIStackView(arrangedSubviews: [batchCountLabel, UIView(), doneBtn, clearBtn, exportBtn])
        row.spacing = 10
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        batchBar.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: batchBar.contentView.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: batchBar.contentView.bottomAnchor, constant: -8),
            row.leadingAnchor.constraint(equalTo: batchBar.contentView.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: batchBar.contentView.trailingAnchor, constant: -10)
        ])
    }

    public func updateContext(notebook: String, page: Int) {
        currentPageIndex = min(max(0, page), Int(UInt32.max) - 1)
        guard notebook != notebookId else { return }
        if let manager = embeddedPageManager {
            manager.willMove(toParent: nil)
            manager.view.removeFromSuperview()
            manager.removeFromParent()
            embeddedPageManager = nil
            contentContainer.isHidden = false
            topSwitcherSeg?.selectedSegmentIndex = 1
            title = "题库与错题本"
        }
        notebookId = notebook
        selectedProblemIds.removeAll()
        refreshLibrary()
    }

    public func refreshLibrary() {
        guard isViewLoaded else { return }
        reloadDataFromStore()
    }

    private nonisolated static func selectionKey(_ item: SFProblemMeta) -> String {
        "\(item.notebookId.utf8.count):\(item.notebookId)\(item.id)"
    }

    private func reloadDataFromStore() {
        let request = UUID()
        readID = request
        let book = notebookId
        let allBooks = scope == .allNotebooks
        isLoading = true
        problems.removeAll()
        tagChipsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        reloadList()
        Self.libraryQueue.async { [weak self, library] in
            let titles = Dictionary(library.loadNotebooks().map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
            let items: [SFProblemMeta]
            if allBooks {
                items = library.loadAllProblems()
            } else {
                items = titles[book] == nil ? [] : library.loadProblems(notebookId: book)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.readID == request, self.notebookId == book, self.library === library else { return }
                self.isLoading = false
                self.notebookTitles = titles
                self.problems = items
                let available = Set(items.map(Self.selectionKey))
                self.selectedProblemIds.removeAll { !available.contains($0) }
                self.rebuildTagChips()
                self.reloadList()
            }
        }
    }

    private func activeAdvancedFilterCount() -> Int {
        var count = 0
        if filterMastery != nil { count += 1 }
        if filterDifficulty != nil { count += 1 }
        if !selectedTags.isEmpty { count += 1 }
        return count
    }

    private func updateFilterToggleAppearance() {
        let count = activeAdvancedFilterCount()
        let active = showAdvancedFilters || count > 0
        filterToggleBtn.backgroundColor = active
            ? (traitCollection.userInterfaceStyle == .dark ? SFDesignTokens.brandAccent.withAlphaComponent(0.28) : UIColor(red: 0.910, green: 0.937, blue: 0.980, alpha: 1.0))
            : SFDesignTokens.surfaceElevated
        filterToggleBtn.tintColor = active ? SFDesignTokens.brandAccent : .secondaryLabel
        filterToggleBtn.accessibilityValue = count > 0 ? "已启用 \(count) 项筛选" : nil
    }

    private func updateMultiSelectAppearance() {
        updateBatchBar()
    }

    private func updateBatchBar() {
        let visible = isMultiSelectMode
        normalFooterBar.isHidden = visible
        batchBar.isHidden = !visible
        batchCountLabel.text = "已选 \(selectedProblemIds.count) 题"
        batchExportBtn.isEnabled = !isLoading && !selectedProblemIds.isEmpty
    }

    private func resetAllFilters() {
        filterStage = nil
        filterMastery = nil
        filterDifficulty = nil
        filterFavoriteOnly = false
        filterMistakeOnly = bankMode == .mistakes
        selectedTags.removeAll()
        searchDebounce?.cancel()
        searchText = ""
        searchField.text = ""
        masterySeg.selectedSegmentIndex = 0
        difficultySeg.selectedSegmentIndex = 0
        tagMatchMode = .any
        tagMatchSeg.selectedSegmentIndex = 0
        rebuildStageChips()
        rebuildTagChips()
        updateFilterToggleAppearance()
        reloadList()
    }

    private func rebuildStageChips() {
        stageStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let favChip = makeChip(
            "仅收藏",
            symbol: filterFavoriteOnly ? "bookmark.fill" : "bookmark",
            active: filterFavoriteOnly
        ) { [weak self] in
            guard let self = self else { return }
            self.filterFavoriteOnly.toggle()
            self.rebuildStageChips()
            self.reloadList()
        }
        favChip.accessibilityLabel = "仅显示已收藏题目"
        stageStack.addArrangedSubview(favChip)

        let mistakeChip = makeChip(
            "仅错题",
            symbol: "exclamationmark.triangle",
            active: filterMistakeOnly,
            activeFill: UIColor.systemRed.withAlphaComponent(0.14),
            activeTint: .systemRed
        ) { [weak self] in
            guard let self = self else { return }
            self.filterMistakeOnly.toggle()
            if self.bankMode == .mistakes && !self.filterMistakeOnly {
                self.bankMode = .all
                self.modeSeg.selectedSegmentIndex = BankMode.all.rawValue
            }
            self.rebuildStageChips()
            self.reloadList()
        }
        stageStack.addArrangedSubview(mistakeChip)

        let allBtn = makeChip("全部阶段", active: filterStage == nil) { [weak self] in
            guard let self = self else { return }
            self.filterStage = nil
            self.rebuildStageChips()
            self.reloadList()
        }
        stageStack.addArrangedSubview(allBtn)

        for stage in SFTeachingStage.allCases {
            let chip = makeChip(stage.rawValue, active: filterStage == stage) { [weak self] in
                guard let self = self else { return }
                self.filterStage = (self.filterStage == stage) ? nil : stage
                self.rebuildStageChips()
                self.reloadList()
            }
            stageStack.addArrangedSubview(chip)
        }
    }

    private func rebuildTagChips() {
        tagChipsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var tagSet: Set<String> = []
        for p in problems {
            for t in p.effectiveTags {
                tagSet.insert(t)
            }
        }
        selectedTags.formIntersection(tagSet)
        updateFilterToggleAppearance()
        let sortedTags = tagSet.sorted()
        if sortedTags.isEmpty {
            let hint = UILabel()
            hint.text = "暂无标签（可在编辑题目时添加）"
            hint.font = .preferredFont(forTextStyle: .caption1)
            hint.textColor = .secondaryLabel
            tagChipsStack.addArrangedSubview(hint)
            return
        }
        for tag in sortedTags {
            let active = selectedTags.contains(tag)
            let chip = makeChip("#\(tag)", symbol: "tag", active: active) { [weak self] in
                guard let self = self else { return }
                if self.selectedTags.contains(tag) {
                    self.selectedTags.remove(tag)
                } else {
                    self.selectedTags.insert(tag)
                }
                self.rebuildTagChips()
                self.updateFilterToggleAppearance()
                self.reloadList()
            }
            tagChipsStack.addArrangedSubview(chip)
        }
    }

    private func makeChip(
        _ title: String,
        symbol: String? = nil,
        active: Bool,
        activeFill: UIColor? = nil,
        activeTint: UIColor? = nil,
        action: @escaping () -> Void
    ) -> UIButton {
        let resolvedFill = activeFill ?? SFDesignTokens.selectionFill
        let resolvedTint = activeTint ?? UIColor.label
        let b = SFDesignTokens.button()
        var cfg = UIButton.Configuration.filled()
        cfg.title = title
        cfg.cornerStyle = .capsule
        if let symbol = symbol {
            cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
            cfg.imagePadding = 4
        }
        cfg.baseBackgroundColor = active ? resolvedFill : SFDesignTokens.surfaceElevated
        cfg.baseForegroundColor = active ? resolvedTint : .secondaryLabel
        cfg.background.strokeColor = active ? .clear : SFDesignTokens.hairlineBorder
        cfg.background.strokeWidth = active ? 0 : 1
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 11, bottom: 4, trailing: 11)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: active ? .semibold : .medium)
            return out
        }
        b.configuration = cfg
        b.titleLabel?.numberOfLines = 1
        b.titleLabel?.lineBreakMode = .byTruncatingTail
        b.layer.cornerRadius = 14
        b.layer.cornerCurve = .continuous
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        b.setContentHuggingPriority(.required, for: .horizontal)
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    public static func matchesSearchQuery(_ item: SFProblemMeta, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let haystack = ([item.title, item.subject, item.topic, item.knowledgeTag, item.latex, item.answerHint] + item.tags)
            .joined(separator: " ")
        return haystack.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current) != nil
    }

    private func filteredProblems() -> [SFProblemMeta] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return problems.filter { item in
            if filterMistakeOnly && !item.isMistake { return false }
            if filterFavoriteOnly && !item.isFavorite { return false }
            if let stage = filterStage, item.stage != stage { return false }
            if let mastery = filterMastery, item.mastery != mastery { return false }
            if let diff = filterDifficulty, item.difficulty != diff { return false }
            if !selectedTags.isEmpty {
                let itemTags = Set(item.effectiveTags)
                switch tagMatchMode {
                case .any:
                    if itemTags.isDisjoint(with: selectedTags) { return false }
                case .all:
                    if !selectedTags.isSubset(of: itemTags) { return false }
                }
            }
            if !query.isEmpty && !Self.matchesSearchQuery(item, query: query) {
                return false
            }
            return true
        }
    }

    private func reloadList() {
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if isLoading {
            resultCountLabel.text = "正在加载题库…"
            updateBatchBar()
            return
        }
        let items = filteredProblems()
        let scopeName = (scope == .currentNotebook) ? "当前本" : "全部笔记"
        resultCountLabel.text = "\(scopeName) · 共匹配 \(items.count) / \(problems.count) 题"

        if items.isEmpty {
            let emptyCard = DashedProblemEmptyCard(
                title: problems.isEmpty ? "暂无归档题目" : "暂无匹配题目",
                subtitle: problems.isEmpty
                    ? "点击下方「录入当前页」将页面题目归档至题库。"
                    : "可尝试调整筛选条件或清空搜索关键词。",
                onTapAdd: { [weak self] in self?.presentAddProblemEditor() }
            )
            listStack.addArrangedSubview(emptyCard)
            updateBatchBar()
            return
        }

        let cols = (lastGridColumns > 0) ? lastGridColumns : ((view.bounds.width >= 632) ? 2 : 1)
        var i = 0
        while i < items.count {
            if cols == 2 {
                let pair = UIStackView()
                pair.axis = .horizontal
                pair.spacing = 12
                pair.distribution = .fillEqually
                pair.alignment = .fill
                pair.addArrangedSubview(makeProblemCard(items[i]))
                if i + 1 < items.count {
                    pair.addArrangedSubview(makeProblemCard(items[i + 1]))
                } else {
                    let spacer = UIView()
                    spacer.isUserInteractionEnabled = false
                    pair.addArrangedSubview(spacer)
                }
                listStack.addArrangedSubview(pair)
                i += 2
            } else {
                listStack.addArrangedSubview(makeProblemCard(items[i]))
                i += 1
            }
        }
        updateBatchBar()
    }

    private nonisolated static func downsampleImage(at url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cg)
    }

    private func makeProblemCard(_ item: SFProblemMeta) -> UIView {
        let selectedIdx = selectedProblemIds.firstIndex(of: Self.selectionKey(item))
        let isSelected = (selectedIdx != nil)

        let card = UIView()
        card.backgroundColor = isSelected ? SFDesignTokens.selectionFill : SFDesignTokens.surfaceElevated
        card.layer.cornerRadius = SFDesignTokens.cornerCard
        card.layer.cornerCurve = .continuous
        SFDesignTokens.setBorder(card, color: isSelected ? SFDesignTokens.brandAccent : SFDesignTokens.hairlineBorder, width: isSelected ? 1 : 0.5)

        let inner = UIStackView()
        inner.axis = .vertical
        inner.spacing = 8
        inner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8)
        ])

        // Header row: optional selection order badge + title + favorite bookmark + more menu
        let header = UIStackView()
        header.spacing = 6
        header.alignment = .center

        if isMultiSelectMode {
            let orderBadge = UILabel()
            orderBadge.text = selectedIdx.map { "\($0 + 1)" } ?? "+"
            orderBadge.font = .preferredFont(forTextStyle: .caption1).withWeight(.bold)
            orderBadge.textAlignment = .center
            orderBadge.textColor = isSelected ? SFDesignTokens.onActionFill : SFDesignTokens.brandText
            orderBadge.backgroundColor = isSelected ? SFDesignTokens.actionFill : SFDesignTokens.selectionFill
            orderBadge.layer.cornerRadius = 13
            orderBadge.layer.masksToBounds = true
            orderBadge.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                orderBadge.widthAnchor.constraint(equalToConstant: 26),
                orderBadge.heightAnchor.constraint(equalToConstant: 26)
            ])
            orderBadge.accessibilityLabel = isSelected ? "已选中，第 \((selectedIdx ?? 0) + 1) 题" : "未选中"
            header.addArrangedSubview(orderBadge)
        }

        let titleLabel = UILabel()
        titleLabel.text = item.title
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 2
        titleLabel.textColor = .label
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        header.addArrangedSubview(titleLabel)

        // Favorite uses bookmark icon (distinct from difficulty star indicator!)
        let favBtn = SFDesignTokens.button()
        favBtn.setImage(UIImage(systemName: item.isFavorite ? "bookmark.fill" : "bookmark"), for: .normal)
        favBtn.tintColor = item.isFavorite ? SFDesignTokens.brandAccent : .secondaryLabel
        favBtn.accessibilityLabel = item.isFavorite ? "取消收藏" : "收藏"
        favBtn.accessibilityHint = item.title
        favBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        favBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        favBtn.addAction(UIAction { [weak self] _ in
            self?.mutateProblem(id: item.id, inNotebook: item.notebookId) { $0.isFavorite.toggle() }
        }, for: .touchUpInside)
        header.addArrangedSubview(favBtn)

        let menuBtn = SFDesignTokens.button()
        menuBtn.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        menuBtn.tintColor = .secondaryLabel
        menuBtn.accessibilityLabel = "\(item.title)，更多操作"
        menuBtn.showsMenuAsPrimaryAction = true
        menuBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        menuBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        menuBtn.menu = makeCardMenu(for: item)
        header.addArrangedSubview(menuBtn)

        inner.addArrangedSubview(header)

        // Badges row: stage · mastery · mistake · notebook (if allNotebooks) · tags
        let badgeRow = UIStackView()
        badgeRow.spacing = 6
        badgeRow.alignment = .center
        badgeRow.addArrangedSubview(makeBadge(item.stage.rawValue, fill: SFDesignTokens.selectionFill, text: SFDesignTokens.brandText))

        let masteryBtn = SFDesignTokens.button()
        let masteryColor: UIColor
        let masteryBg: UIColor
        switch item.mastery {
        case .notStarted:
            masteryColor = .secondaryLabel
            masteryBg = SFDesignTokens.subtleFill
        case .learning:
            masteryColor = .systemOrange
            masteryBg = UIColor.systemOrange.withAlphaComponent(0.14)
        case .mastered:
            masteryColor = .systemGreen
            masteryBg = UIColor.systemGreen.withAlphaComponent(0.14)
        }
        masteryBtn.setTitle(item.mastery.displayName, for: .normal)
        masteryBtn.titleLabel?.font = .preferredFont(forTextStyle: .caption2).withWeight(.semibold)
        masteryBtn.setTitleColor(masteryColor, for: .normal)
        masteryBtn.backgroundColor = masteryBg
        masteryBtn.layer.cornerRadius = 6
        masteryBtn.layer.cornerCurve = .continuous
        SFDesignTokens.padButton(masteryBtn, vertical: 3, horizontal: 7)
        masteryBtn.accessibilityLabel = "掌握度：\(item.mastery.displayName)，轻点切换"
        masteryBtn.addAction(UIAction { [weak self] _ in
            self?.mutateProblem(id: item.id, inNotebook: item.notebookId) { $0.mastery = $0.mastery.next }
        }, for: .touchUpInside)
        badgeRow.addArrangedSubview(masteryBtn)

        if item.isMistake {
            badgeRow.addArrangedSubview(makeBadge("错题", fill: UIColor.systemRed.withAlphaComponent(0.14), text: .systemRed))
        }
        if scope == .allNotebooks {
            let nbName = notebookTitles[item.notebookId] ?? item.notebookId
            badgeRow.addArrangedSubview(makeBadge(nbName, fill: SFDesignTokens.subtleFill, text: .secondaryLabel))
        }
        badgeRow.addArrangedSubview(UIView())
        inner.addArrangedSubview(badgeRow)

        let tagsLine = item.effectiveTags
        if !tagsLine.isEmpty || !item.subject.isEmpty {
            let metaText = ([item.subject] + tagsLine.prefix(4).map { "#\($0)" }).joined(separator: "  ")
            let metaLbl = UILabel()
            metaLbl.text = metaText
            metaLbl.font = .preferredFont(forTextStyle: .caption1)
            metaLbl.textColor = .secondaryLabel
            metaLbl.numberOfLines = 1
            metaLbl.lineBreakMode = .byTruncatingTail
            inner.addArrangedSubview(metaLbl)
        }

        // Optional snippet + thumbnail (async downsampled off main thread)
        let snippetText = !item.latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? item.latex.trimmingCharacters(in: .whitespacesAndNewlines)
            : (item.answerHint.isEmpty ? "" : "提示：\(item.answerHint)")
        let thumbURL = item.imageFileName.flatMap { library.problemImageURL(fileName: $0) }

        if !snippetText.isEmpty || thumbURL != nil {
            let bodyRow = UIStackView()
            bodyRow.spacing = 8
            bodyRow.alignment = .top
            if let thumbURL {
                let iv = UIImageView()
                iv.contentMode = .scaleAspectFill
                iv.clipsToBounds = true
                iv.layer.cornerRadius = 8
                iv.backgroundColor = SFDesignTokens.surfaceSecondary
                iv.translatesAutoresizingMaskIntoConstraints = false
                let token = thumbURL.path
                iv.accessibilityIdentifier = token
                NSLayoutConstraint.activate([
                    iv.widthAnchor.constraint(equalToConstant: 56),
                    iv.heightAnchor.constraint(equalToConstant: 42)
                ])
                let cacheKey = token as NSString
                if let cached = Self.problemThumbCache.object(forKey: cacheKey) {
                    iv.image = cached
                } else {
                    DispatchQueue.global(qos: .utility).async { [weak iv] in
                        let downsampled = Self.downsampleImage(at: thumbURL, maxPixelSize: 168)
                        DispatchQueue.main.async {
                            if let img = downsampled {
                                let cost = img.cgImage.map { $0.bytesPerRow * $0.height }
                                    ?? Int(img.size.width * img.scale * img.size.height * img.scale * 4)
                                Self.problemThumbCache.setObject(img, forKey: cacheKey, cost: cost)
                            }
                            guard let iv, iv.accessibilityIdentifier == token else { return }
                            if let img = downsampled {
                                iv.image = img
                            } else {
                                iv.isHidden = true
                            }
                        }
                    }
                }
                bodyRow.addArrangedSubview(iv)
            }
            if !snippetText.isEmpty {
                let snippet = UILabel()
                snippet.text = snippetText
                snippet.font = .preferredFont(forTextStyle: .footnote)
                snippet.textColor = .secondaryLabel
                snippet.numberOfLines = 2
                bodyRow.addArrangedSubview(snippet)
            }
            inner.addArrangedSubview(bodyRow)
        }

        // Footer row: distinct difficulty label + honest source link status + explicit `插入当前页 ＋`
        let footer = UIStackView()
        footer.spacing = 8
        footer.alignment = .center

        let diff = max(1, min(5, item.difficulty))
        let diffLabel = UILabel()
        diffLabel.text = "难度 \(diff)/5 " + String(repeating: "★", count: diff) + String(repeating: "☆", count: 5 - diff)
        diffLabel.font = .preferredFont(forTextStyle: .caption1)
        diffLabel.textColor = .secondaryLabel
        diffLabel.accessibilityLabel = "难度 \(diff)/5"
        diffLabel.setContentHuggingPriority(.required, for: .horizontal)
        footer.addArrangedSubview(diffLabel)

        let sourceBtn = makeSourceStatusButton(for: item)
        footer.addArrangedSubview(sourceBtn)
        footer.addArrangedSubview(UIView())

        let insertBtn = SFDesignTokens.button()
        var insCfg = UIButton.Configuration.plain()
        insCfg.title = "插入当前页"
        insCfg.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(scale: .small))
        insCfg.imagePlacement = .trailing
        insCfg.imagePadding = 4
        insCfg.baseForegroundColor = SFDesignTokens.brandText
        insCfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10)
        insCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .preferredFont(forTextStyle: .caption1).withWeight(.semibold)
            return out
        }
        insertBtn.configuration = insCfg
        insertBtn.backgroundColor = SFDesignTokens.selectionFill
        insertBtn.layer.cornerRadius = 10
        insertBtn.layer.cornerCurve = .continuous
        insertBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        insertBtn.accessibilityLabel = "将「\(item.title)」插入当前页"
        insertBtn.addAction(UIAction { [weak self] _ in self?.insertProblem(item) }, for: .touchUpInside)
        footer.addArrangedSubview(insertBtn)

        inner.addArrangedSubview(footer)

        // Tap card in multi-select mode to toggle ordered selection
        if isMultiSelectMode {
            let tap = UITapGestureRecognizer(target: self, action: #selector(cardTapped(_:)))
            card.accessibilityValue = Self.selectionKey(item)
            card.addGestureRecognizer(tap)
            card.isUserInteractionEnabled = true
        }

        return card
    }

    @objc private func cardTapped(_ gesture: UITapGestureRecognizer) {
        guard isMultiSelectMode, let id = gesture.view?.accessibilityValue else { return }
        toggleSelection(problemId: id)
    }

    private func toggleSelection(problemId: String) {
        if let idx = selectedProblemIds.firstIndex(of: problemId) {
            selectedProblemIds.remove(at: idx)
        } else {
            selectedProblemIds.append(problemId)
        }
        updateBatchBar()
        reloadList()
    }

    private func makeBadge(_ text: String, fill: UIColor, text textColor: UIColor) -> UILabel {
        let lbl = UILabel()
        lbl.text = "  \(text)  "
        lbl.font = .preferredFont(forTextStyle: .caption2).withWeight(.semibold)
        lbl.textColor = textColor
        lbl.backgroundColor = fill
        lbl.layer.cornerRadius = 6
        lbl.layer.masksToBounds = true
        lbl.setContentHuggingPriority(.required, for: .horizontal)
        lbl.heightAnchor.constraint(greaterThanOrEqualToConstant: 22).isActive = true
        return lbl
    }

    private func makeSourceStatusButton(for item: SFProblemMeta) -> UIButton {
        let btn = SFDesignTokens.button()
        guard item.pageIndex >= 0, item.pageIndex < Int(UInt32.max) else {
            btn.setTitle("源页无效", for: .normal)
            btn.isEnabled = false
            return btn
        }
        btn.titleLabel?.font = .preferredFont(forTextStyle: .caption1)
        btn.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true

        switch item.sourceStatus {
        case "pendingLink":
            btn.setTitle("待关联", for: .normal)
            btn.setTitleColor(.systemOrange, for: .normal)
            btn.accessibilityLabel = "待关联源页"
        case "sourceRemoved":
            btn.setTitle("源页已移除", for: .normal)
            btn.setTitleColor(.tertiaryLabel, for: .normal)
            btn.accessibilityLabel = "源页已移除"
        default:
            if item.notebookId == notebookId {
                btn.setTitle("第\(item.pageIndex + 1)页", for: .normal)
                btn.setImage(UIImage(systemName: "arrow.up.right", withConfiguration: UIImage.SymbolConfiguration(scale: .small)), for: .normal)
                btn.semanticContentAttribute = .forceRightToLeft
                btn.setTitleColor(SFDesignTokens.brandText, for: .normal)
                btn.tintColor = SFDesignTokens.brandText
                btn.accessibilityLabel = "跳转到第 \(item.pageIndex + 1) 页"
            } else {
                btn.setTitle("跨本 P\(item.pageIndex + 1)", for: .normal)
                btn.setTitleColor(.secondaryLabel, for: .normal)
                btn.accessibilityLabel = "来自其他笔记第 \(item.pageIndex + 1) 页"
            }
        }

        btn.addAction(UIAction { [weak self] _ in
            self?.handleSourceTap(item)
        }, for: .touchUpInside)
        return btn
    }

    private func handleSourceTap(_ item: SFProblemMeta) {
        if item.sourceStatus == "pendingLink" {
            showInfo(title: "待关联源页", message: "此题尚未绑定有效源页面，不会跳转到错误页码。可在「编辑」中更新关联状态。")
            return
        }
        if item.sourceStatus == "sourceRemoved" {
            showInfo(title: "源页已移除", message: "此题原本关联的页面已被删除，题干与解析仍安全保留，无法跳转。")
            return
        }
        if item.notebookId != notebookId {
            let nbName = notebookTitles[item.notebookId] ?? item.notebookId
            showInfo(title: "跨笔记题目", message: "此题来源为「\(nbName)」第 \(item.pageIndex + 1) 页。请先切换到该笔记本后跳转，或直接点击「插入当前页」。")
            return
        }
        onJumpToPage?(item.pageIndex)
        dismiss(animated: true)
    }

    private func insertProblem(_ item: SFProblemMeta) {
        if let onInsert = onInsertProblem {
            onInsert(item)
            dismiss(animated: true)
        } else {
            showInfo(title: "已准备插入", message: "已选择「\(item.title)」。当前入口未绑定画布插入回调，请从笔记工作台打开题库以直接插入当前页。")
        }
    }

    private func makeCardMenu(for item: SFProblemMeta) -> UIMenu {
        var actions: [UIMenuElement] = [
            UIAction(title: "插入当前页", image: UIImage(systemName: "plus")) { [weak self] _ in
                self?.insertProblem(item)
            },
            UIAction(
                title: item.isFavorite ? "取消收藏" : "收藏题目",
                image: UIImage(systemName: item.isFavorite ? "bookmark" : "bookmark.fill")
            ) { [weak self] _ in
                self?.mutateProblem(id: item.id, inNotebook: item.notebookId) { $0.isFavorite.toggle() }
            },
            UIAction(
                title: item.isMistake ? "移出错题本" : "标为错题",
                image: UIImage(systemName: "exclamationmark.triangle")
            ) { [weak self] _ in
                self?.mutateProblem(id: item.id, inNotebook: item.notebookId) { $0.isMistake.toggle() }
            },
            UIAction(
                title: selectedProblemIds.contains(Self.selectionKey(item)) ? "移出讲义清单" : "加入讲义清单",
                image: UIImage(systemName: "doc.richtext")
            ) { [weak self] _ in
                guard let self = self else { return }
                if !self.isMultiSelectMode {
                    self.isMultiSelectMode = true
                    self.updateMultiSelectAppearance()
                }
                self.toggleSelection(problemId: Self.selectionKey(item))
            }
        ]

        let masteryMenu = UIMenu(title: "掌握度", children: SFProblemMastery.allCases.map { state in
            UIAction(title: state.displayName, state: item.mastery == state ? .on : .off) { [weak self] _ in
                self?.mutateProblem(id: item.id, inNotebook: item.notebookId) { $0.mastery = state }
            }
        })

        actions.append(masteryMenu)
        actions.append(UIAction(title: "编辑详情", image: UIImage(systemName: "pencil")) { [weak self] _ in
            self?.presentEditProblemEditor(item)
        })
        actions.append(UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.confirmDeleteProblem(item)
        })
        return UIMenu(children: actions)
    }

    private func writeProblems(
        in book: String,
        completion: ((Bool) -> Void)? = nil,
        edit: @escaping @Sendable (inout [SFProblemMeta]) -> Bool
    ) {
        Self.libraryQueue.async { [weak self, library] in
            let active = library.loadNotebooks().contains { $0.id == book }
            var list = active ? library.loadProblems(notebookId: book) : []
            let saved = active && !library.isCatalogReadOnlyDueToCorruption
                && edit(&list) && library.saveProblems(list, notebookId: book)
            DispatchQueue.main.async { [weak self] in
                completion?(saved)
                guard let self, self.library === library else { return }
                self.reloadDataFromStore()
                if !saved && completion == nil {
                    self.showInfo(title: "题目未更新", message: "题目可能已变更或笔记已移入回收站，请检查后重试。")
                }
            }
        }
    }

    private func mutateProblem(id: String, inNotebook ownerNotebookId: String, _ transform: @escaping @Sendable (inout SFProblemMeta) -> Void) {
        let target = ownerNotebookId.isEmpty ? notebookId : ownerNotebookId
        writeProblems(in: target) { list in
            guard let idx = list.firstIndex(where: { $0.id == id && $0.notebookId == target }) else { return false }
            transform(&list[idx])
            list[idx].updatedAt = Date()
            return true
        }
    }

    private func presentAddProblemEditor() {
        let draft = SFProblemMeta(
            title: "",
            knowledgeTag: "函数与导数",
            difficulty: 3,
            isMistake: filterMistakeOnly,
            stage: filterStage ?? .example,
            pageIndex: max(0, min(currentPageIndex, Int(UInt32.max) - 1)),
            answerHint: "",
            notebookId: notebookId,
            subject: "数学",
            tags: []
        )
        presentEditor(draft, isNew: true)
    }

    private func presentEditProblemEditor(_ item: SFProblemMeta) {
        presentEditor(item, isNew: false)
    }

    // Legacy records without updatedAt acquire a fresh timestamp on decode.
    // Compare persisted content so those records remain editable.
    private nonisolated static func unchangedIndex(of item: SFProblemMeta, in list: [SFProblemMeta]) -> Int? {
        list.firstIndex { candidate in
            guard candidate.id == item.id else { return false }
            var copy = candidate
            copy.updatedAt = item.updatedAt
            return copy == item
        }
    }

    private func presentEditor(_ item: SFProblemMeta, isNew: Bool) {
        let originalBook = notebookId
        let editor = ProblemEditorViewController(
            problem: item,
            isNew: isNew,
            localAssistant: localAssistant,
            ocrRecognizer: ocrRecognizer,
            imageLoader: { [library] in library.loadProblemImage(fileName: $0) }
        ) { [weak self] updated, finish in
            guard let self, self.notebookId == originalBook else { finish(false); return }
            self.writeProblems(in: item.notebookId, completion: finish) { list in
                if isNew {
                    guard !list.contains(where: { $0.id == item.id }) else { return false }
                    list.insert(updated, at: 0)
                } else {
                    guard let idx = Self.unchangedIndex(of: item, in: list) else { return false }
                    list[idx] = updated
                }
                return true
            }
        }
        let nav = UINavigationController(rootViewController: editor)
        present(nav, animated: true)
    }

    private func confirmDeleteProblem(_ item: SFProblemMeta) {
        let alert = SFGlassDialog(title: "删除题目？", message: item.title, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            self.writeProblems(in: item.notebookId) { list in
                guard let idx = Self.unchangedIndex(of: item, in: list) else { return false }
                list.remove(at: idx)
                return true
            }
        })
        present(alert, animated: true)
    }

    private func presentHandoutPreview() {
        let map = Dictionary(problems.map { (Self.selectionKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = selectedProblemIds.compactMap { map[$0] }
        guard !ordered.isEmpty else {
            showInfo(title: "尚未选题", message: "请先勾选至少 1 道题目再生成讲义 PDF。")
            return
        }
        let nbTitle = notebookTitles[notebookId] ?? "数学"
        let preview = HandoutPreviewSheetViewController(
            problems: ordered,
            defaultTitle: "\(nbTitle)讲义",
            imageLoader: { [library] fileName in
                library.loadProblemImage(fileName: fileName).flatMap { UIImage(data: $0) }
            },
            maskedRegionsProvider: maskedRegionsProvider
        )
        let book = notebookId
        preview.onSelectionUpdated = { [weak self] newOrder in
            guard let self, self.notebookId == book else { return }
            let available = Set(self.problems.map(Self.selectionKey))
            self.selectedProblemIds = newOrder.map(Self.selectionKey).filter { available.contains($0) }
            self.reloadList()
        }
        let nav = UINavigationController(rootViewController: preview)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
    }

    private func showInfo(title: String, message: String) {
        let alert = SFGlassDialog(title: title, message: message, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "好", style: .default, allowsCommandReturn: true))
        present(alert, animated: true)
    }
}

/// Modal editor sheet for creating or editing full B8 `SFProblemMeta` records.
private final class ProblemEditorViewController: UIViewController {
    private var draft: SFProblemMeta
    private let isNew: Bool
    private let onSave: (SFProblemMeta, @escaping (Bool) -> Void) -> Void

    private let titleField = UITextField()
    private let subjectField = UITextField()
    private let tagsField = UITextField()
    private let stageSeg = UISegmentedControl(items: SFTeachingStage.allCases.map(\.rawValue))
    private let masterySeg = UISegmentedControl(items: SFProblemMastery.allCases.map(\.displayName))
    private let diffSeg = UISegmentedControl(items: ["1", "2", "3", "4", "5"])
    private let statusSeg = UISegmentedControl(items: ["已关联", "待关联", "已移除"])
    private let favoriteSwitch = UISwitch()
    private let mistakeSwitch = UISwitch()
    private let latexView = UITextView()
    private let hintField = UITextField()
    private let answerField = UITextField()
    private let solutionView = UITextView()

    private let localAssistant: LocalAssistantService?
    private let imageLoader: (@Sendable (String) -> Data?)?
    private let ocrRecognizer: LocalOCRRecognizer?
    private var assistantTask: Task<Void, Never>?
    private let tagButton: UIButton = {
        let config = SFDesignTokens.actionConfiguration("本地智能打标", role: .primary)
        return SFDesignTokens.button(configuration: config)
    }()
    private let ocrButton: UIButton = {
        let config = SFDesignTokens.actionConfiguration("识别图片文字", role: .secondary)
        return SFDesignTokens.button(configuration: config)
    }()
    private let tagStatusLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        return label
    }()

    init(
        problem: SFProblemMeta,
        isNew: Bool,
        localAssistant: LocalAssistantService? = nil,
        ocrRecognizer: LocalOCRRecognizer? = nil,
        imageLoader: (@Sendable (String) -> Data?)? = nil,
        onSave: @escaping (SFProblemMeta, @escaping (Bool) -> Void) -> Void
    ) {
        self.draft = problem
        self.isNew = isNew
        self.localAssistant = localAssistant
        self.ocrRecognizer = ocrRecognizer
        self.imageLoader = imageLoader
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = isNew ? "录入题目（第 \(draft.pageIndex + 1) 页）" : "编辑题目"
        SFDesignTokens.styleForm(view)

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancelTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "保存", style: .done, target: self, action: #selector(saveTapped))
        navigationItem.rightBarButtonItem?.tintColor = SFDesignTokens.brandText

        titleField.text = draft.title
        titleField.placeholder = "题目标题（如：含参单调性讨论）"
        SFDesignTokens.styleInput(titleField)

        subjectField.text = draft.subject
        subjectField.placeholder = "学科（默认：数学）"
        SFDesignTokens.styleInput(subjectField)

        tagsField.text = draft.effectiveTags.joined(separator: ", ")
        tagsField.placeholder = "标签（逗号分隔，如：导数, 压轴题）"
        SFDesignTokens.styleInput(tagsField)

        stageSeg.selectedSegmentIndex = SFTeachingStage.allCases.firstIndex(of: draft.stage) ?? 2
        stageSeg.selectedSegmentTintColor = SFDesignTokens.selectionFill
        stageSeg.setTitleTextAttributes([.foregroundColor: SFDesignTokens.brandText], for: .selected)

        masterySeg.selectedSegmentIndex = SFProblemMastery.allCases.firstIndex(of: draft.mastery) ?? 0
        masterySeg.selectedSegmentTintColor = SFDesignTokens.selectionFill
        masterySeg.setTitleTextAttributes([.foregroundColor: SFDesignTokens.brandText], for: .selected)

        diffSeg.selectedSegmentIndex = max(1, min(5, draft.difficulty)) - 1
        diffSeg.selectedSegmentTintColor = SFDesignTokens.selectionFill
        diffSeg.setTitleTextAttributes([.foregroundColor: SFDesignTokens.brandText], for: .selected)

        switch draft.sourceStatus {
        case "pendingLink": statusSeg.selectedSegmentIndex = 1
        case "sourceRemoved": statusSeg.selectedSegmentIndex = 2
        default: statusSeg.selectedSegmentIndex = 0
        }

        favoriteSwitch.isOn = draft.isFavorite
        favoriteSwitch.onTintColor = SFDesignTokens.brandAccent
        mistakeSwitch.isOn = draft.isMistake
        mistakeSwitch.onTintColor = .systemRed

        styleTextView(latexView, text: draft.latex, height: 84)
        hintField.text = draft.answerHint
        hintField.placeholder = "答案提示 / 易错要点（仅教师版讲义导出）"
        SFDesignTokens.styleInput(hintField)

        answerField.text = draft.answer
        answerField.placeholder = "参考答案（仅教师版讲义导出）"
        SFDesignTokens.styleInput(answerField)

        styleTextView(solutionView, text: draft.solution, height: 110)

        var sections: [UIView] = []
        if localAssistant != nil || ocrRecognizer != nil {
            sections.append(buildAssistantSection())
        }
        let stack = UIStackView(arrangedSubviews: sections + [
            SFDesignTokens.sectionLabel("基本信息"),
            titleField, subjectField, tagsField,
            labeled("教学阶段", stageSeg),
            labeled("掌握度", masterySeg),
            labeled("难度等级", diffSeg),
            labeled("源页状态", statusSeg),
            switchRow("收藏题目", favoriteSwitch),
            switchRow("加入错题本", mistakeSwitch),
            SFDesignTokens.sectionLabel("题干 / LaTeX（学生版与教师版均可见）"),
            latexView,
            SFDesignTokens.sectionLabel("答案与解析（仅教师版导出，学生版彻底移除）"),
            hintField, answerField, solutionView
        ])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
    }

    private func styleTextView(_ tv: UITextView, text: String, height: CGFloat) {
        tv.text = text
        tv.font = .preferredFont(forTextStyle: .body)
        tv.backgroundColor = SFDesignTokens.surfaceElevated
        tv.layer.cornerRadius = SFDesignTokens.cornerControl
        tv.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        tv.heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    private func labeled(_ title: String, _ control: UIView) -> UIStackView {
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        lbl.textColor = .secondaryLabel
        lbl.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let row = UIStackView(arrangedSubviews: [lbl, control])
        row.spacing = 8
        row.alignment = .center
        return row
    }

    private func switchRow(_ title: String, _ toggle: UISwitch) -> UIStackView {
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .preferredFont(forTextStyle: .body)
        let row = UIStackView(arrangedSubviews: [lbl, UIView(), toggle])
        row.alignment = .center
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return row
    }

    deinit { assistantTask?.cancel() }

    private func cancelAssistant() {
        assistantTask?.cancel()
        assistantTask = nil
        tagButton.isEnabled = true
        ocrButton.isEnabled = true
        tagStatusLabel.text = nil
    }

    @objc private func cancelTapped() {
        cancelAssistant()
        dismiss(animated: true)
    }

    @objc private func ocrTapped() {
        guard let recognizer = ocrRecognizer else { return }
        guard let fileName = draft.imageFileName, !fileName.isEmpty else {
            tagStatusLabel.text = "题目未关联图片，无法识别文字。请先圈题或手动输入题干。"
            return
        }
        cancelAssistant()
        ocrButton.isEnabled = false
        tagStatusLabel.text = "正在识别图片文字…"
        let loader = imageLoader
        assistantTask = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.ocrButton.isEnabled = true } }
            let data = await Self.loadImage(fileName, loader: loader, compress: false)
            guard !Task.isCancelled else { return }
            guard let data, !data.isEmpty else {
                self?.tagStatusLabel.text = "无法加载题目图片。"
                return
            }
            let text = await recognizer(data)
            guard !Task.isCancelled, let self else { return }
            if let text, !text.isEmpty {
                self.applyOCRText(text)
                self.tagStatusLabel.text = "已识别并填入题干，请核对后保存。"
            } else {
                self.tagStatusLabel.text = "未能识别出文字，请手动输入。"
            }
        }
    }

    private func applyOCRText(_ text: String) {
        let existing = latexView.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        latexView.text = existing.isEmpty ? text : existing + "\n" + text
    }

    private func buildAssistantSection() -> UIView {
        var buttons: [UIView] = []
        if localAssistant != nil {
            tagButton.addTarget(self, action: #selector(tagTapped), for: .touchUpInside)
            buttons.append(tagButton)
        }
        if ocrRecognizer != nil {
            ocrButton.addTarget(self, action: #selector(ocrTapped), for: .touchUpInside)
            buttons.append(ocrButton)
        }

        let buttonsRow = UIStackView(arrangedSubviews: buttons)
        buttonsRow.axis = .horizontal
        buttonsRow.spacing = 8
        buttonsRow.distribution = .fillEqually

        let section = UIStackView(arrangedSubviews: [buttonsRow, tagStatusLabel])
        section.axis = .vertical
        section.spacing = 8
        return section
    }

    @objc private func tagTapped() {
        guard let assistant = localAssistant else { return }
        cancelAssistant()
        tagButton.isEnabled = false
        tagStatusLabel.text = "正在分析…"

        // 主线程：采集纯文本输入（读 UI 控件），避免跨线程访问 UIKit 状态。
        let title = titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let latex = latexView.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let problemID = draft.id
        let notebookID = draft.notebookId
        let schemaVersion = draft.schemaVersion
        let imageFileName = draft.imageFileName
        let loader = imageLoader

        assistantTask = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.tagButton.isEnabled = true } }
            let availability = await assistant.availability()
            guard !Task.isCancelled else { return }
            guard availability.state.isUsable else {
                self?.tagStatusLabel.text = availability.message
                return
            }
            let imageData = await Self.loadImage(imageFileName, loader: loader, compress: true)
            guard !Task.isCancelled else { return }
            let input = ProblemAssistantInput(
                problemID: problemID,
                notebookID: notebookID,
                draftVersion: schemaVersion,
                title: (title?.isEmpty == false) ? title : nil,
                latex: (latex?.isEmpty == false) ? latex : nil,
                ocrText: nil,
                imageData: imageData
            )
            guard !input.isEmpty else {
                self?.tagStatusLabel.text = "请先填写题干或关联题目图片，再进行智能打标。"
                return
            }
            do {
                let suggestion = try await assistant.tagProblem(input)
                guard !Task.isCancelled, let self, self.viewIfLoaded?.window != nil else { return }
                self.tagStatusLabel.text = ""
                self.presentTagSuggestion(suggestion)
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? LocalAssistantError)?.errorDescription ?? error.localizedDescription
                self?.tagStatusLabel.text = "打标失败：\(message)"
            }
        }
    }

    private nonisolated static func loadImage(_ fileName: String?, loader: (@Sendable (String) -> Data?)?, compress: Bool) async -> Data? {
        guard let fileName, !fileName.isEmpty, !Task.isCancelled, let data = loader?(fileName) else { return nil }
        guard compress else { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: SFImagePreparer.defaultMaxLongEdge
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return SFImagePreparer.jpegData(from: image)
    }

    private func presentTagSuggestion(_ suggestion: ProblemTagSuggestion) {
        // Respect manual edits made while the model was running.
        var current = draft
        current.title = titleField.text ?? ""
        current.answerHint = hintField.text ?? ""
        current.tags = parsedTags()
        let sheet = ProblemTaggingSheetViewController(suggestion: suggestion, existing: current) { [weak self] applied in
            self?.applyTag(applied)
        }
        let nav = UINavigationController(rootViewController: sheet)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
    }

    private func parsedTags() -> [String] {
        (tagsField.text ?? "")
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "、" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func applyTag(_ applied: ProblemTaggingSheetViewController.AppliedFields) {
        if let title = applied.title { titleField.text = title }
        if !applied.tags.isEmpty {
            let existingTags = parsedTags()
            var merged: [String] = []
            var seen: Set<String> = []
            for tag in existingTags + applied.tags where !seen.contains(tag) {
                seen.insert(tag)
                merged.append(tag)
            }
            tagsField.text = merged.joined(separator: ", ")
        }
        if let difficulty = applied.difficulty {
            diffSeg.selectedSegmentIndex = max(1, min(5, difficulty)) - 1
        }
        if let hint = applied.hint { hintField.text = hint }
    }

    @objc private func saveTapped() {
        let title = titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        draft.title = title.isEmpty ? (mistakeSwitch.isOn ? "未命名错题" : "未命名题目") : title
        let subject = subjectField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        draft.subject = subject.isEmpty ? "数学" : subject

        draft.tags = parsedTags()
        draft.knowledgeTag = draft.tags.first ?? "数学"
        draft.topic = draft.knowledgeTag

        let stages = SFTeachingStage.allCases
        draft.stage = stages[max(0, min(stages.count - 1, stageSeg.selectedSegmentIndex))]
        let masteries = SFProblemMastery.allCases
        draft.mastery = masteries[max(0, min(masteries.count - 1, masterySeg.selectedSegmentIndex))]
        draft.difficulty = diffSeg.selectedSegmentIndex + 1

        switch statusSeg.selectedSegmentIndex {
        case 1: draft.sourceStatus = "pendingLink"
        case 2: draft.sourceStatus = "sourceRemoved"
        default: draft.sourceStatus = "linked"
        }

        draft.isFavorite = favoriteSwitch.isOn
        draft.isMistake = mistakeSwitch.isOn
        draft.latex = latexView.text ?? ""
        draft.answerHint = hintField.text ?? ""
        draft.answer = answerField.text ?? ""
        draft.solution = solutionView.text ?? ""
        draft.schemaVersion = max(2, draft.schemaVersion)
        draft.updatedAt = Date()

        cancelAssistant()
        navigationItem.rightBarButtonItem?.isEnabled = false
        navigationItem.leftBarButtonItem?.isEnabled = false
        navigationController?.isModalInPresentation = true
        view.isUserInteractionEnabled = false
        onSave(draft) { [weak self] saved in
            guard let self else { return }
            self.navigationController?.isModalInPresentation = false
            if saved {
                self.dismiss(animated: true)
                return
            }
            self.view.isUserInteractionEnabled = true
            self.navigationItem.rightBarButtonItem?.isEnabled = true
            self.navigationItem.leftBarButtonItem?.isEnabled = true
            let alert = SFGlassDialog(title: "保存失败", message: "请检查笔记、题目是否已变更或存储空间是否充足。已保留当前输入。", preferredStyle: .alert)
            alert.addAction(SFDialogAction(title: "好", style: .default, allowsCommandReturn: true))
            self.present(alert, animated: true)
        }
    }
}

/// Interactive Student / Teacher Handout PDF preview sheet with reorder up/down and share export.
public final class HandoutPreviewSheetViewController: UIViewController {
    private var orderedProblems: [SFProblemMeta]
    private let imageLoader: (String) -> UIImage?
    private let maskedRegionsProvider: ((SFProblemMeta) -> [CGRect])?
    public var onSelectionUpdated: (([SFProblemMeta]) -> Void)?

    private let titleField = UITextField()
    private let editionSeg = UISegmentedControl(items: ["学生版（无答案）", "教师版（含答案解析）"])
    private let densitySeg = UISegmentedControl(items: ["1 题 / 页", "2 题 / 页"])
    private let solutionsSwitch = UISwitch()
    private let securityBanner = UILabel()
    private let previewImageView = UIImageView()
    private let pageLabel = UILabel()
    private let prevPageBtn = SFDesignTokens.button()
    private let nextPageBtn = SFDesignTokens.button()
    private let orderStack = UIStackView()

    private let previewQueue = DispatchQueue(label: "com.sampifolio.handout.preview", qos: .userInitiated)
    private var previewWork: DispatchWorkItem?
    private var previewID = UUID()
    private var currentPDFData = Data()
    private var previewPageIndex = 0
    private var totalPreviewPages = 1

    public init(
        problems: [SFProblemMeta],
        defaultTitle: String = "数学讲义",
        imageLoader: @escaping (String) -> UIImage?,
        maskedRegionsProvider: ((SFProblemMeta) -> [CGRect])? = nil
    ) {
        self.orderedProblems = problems
        self.imageLoader = imageLoader
        self.maskedRegionsProvider = maskedRegionsProvider
        super.init(nibName: nil, bundle: nil)
        self.titleField.text = defaultTitle
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "讲义 PDF 预览"
        SFDesignTokens.styleForm(view)

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "xmark"),
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )
        navigationItem.leftBarButtonItem?.accessibilityLabel = "关闭讲义预览"

        titleField.placeholder = "讲义标题"
        SFDesignTokens.styleInput(titleField)
        titleField.addAction(UIAction { [weak self] _ in self?.regeneratePDF() }, for: .editingDidEnd)

        editionSeg.selectedSegmentIndex = 0
        editionSeg.selectedSegmentTintColor = SFDesignTokens.selectionFill
        editionSeg.setTitleTextAttributes([.foregroundColor: SFDesignTokens.brandText], for: .selected)
        editionSeg.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.solutionsSwitch.isEnabled = (self.editionSeg.selectedSegmentIndex == 1)
            self.previewPageIndex = 0
            self.regeneratePDF()
        }, for: .valueChanged)

        densitySeg.selectedSegmentIndex = 1
        densitySeg.selectedSegmentTintColor = SFDesignTokens.selectionFill
        densitySeg.setTitleTextAttributes([.foregroundColor: SFDesignTokens.brandText], for: .selected)
        densitySeg.addAction(UIAction { [weak self] _ in
            self?.previewPageIndex = 0
            self?.regeneratePDF()
        }, for: .valueChanged)

        solutionsSwitch.isOn = true
        solutionsSwitch.isEnabled = false
        solutionsSwitch.onTintColor = SFDesignTokens.brandAccent
        solutionsSwitch.addAction(UIAction { [weak self] _ in self?.regeneratePDF() }, for: .valueChanged)
        let solLabel = UILabel()
        solLabel.text = "教师版包含详细解析"
        solLabel.font = .preferredFont(forTextStyle: .subheadline)
        let solRow = UIStackView(arrangedSubviews: [solLabel, UIView(), solutionsSwitch])
        solRow.alignment = .center

        securityBanner.numberOfLines = 0
        securityBanner.font = .preferredFont(forTextStyle: .caption1)
        securityBanner.textColor = SFDesignTokens.brandText

        let previewCard = UIView()
        SFDesignTokens.styleContentSurface(previewCard)
        previewImageView.contentMode = .scaleAspectFit
        previewImageView.backgroundColor = .white
        previewImageView.layer.cornerRadius = 8
        previewImageView.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(previewImageView, color: UIColor.separator, width: previewImageView.layer.borderWidth)
        previewImageView.clipsToBounds = true
        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewImageView.heightAnchor.constraint(equalToConstant: 310).isActive = true

        prevPageBtn.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        prevPageBtn.accessibilityLabel = "上一页"
        prevPageBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        prevPageBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        prevPageBtn.addAction(UIAction { [weak self] _ in
            guard let self = self, self.previewPageIndex > 0 else { return }
            self.previewPageIndex -= 1
            self.renderCurrentPreviewPage()
        }, for: .touchUpInside)

        nextPageBtn.setImage(UIImage(systemName: "chevron.right"), for: .normal)
        nextPageBtn.accessibilityLabel = "下一页"
        nextPageBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        nextPageBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        nextPageBtn.addAction(UIAction { [weak self] _ in
            guard let self = self, self.previewPageIndex + 1 < self.totalPreviewPages else { return }
            self.previewPageIndex += 1
            self.renderCurrentPreviewPage()
        }, for: .touchUpInside)

        pageLabel.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        pageLabel.textAlignment = .center

        let pagerRow = UIStackView(arrangedSubviews: [prevPageBtn, pageLabel, nextPageBtn])
        pagerRow.alignment = .center
        pagerRow.distribution = .equalCentering

        let previewStack = UIStackView(arrangedSubviews: [previewImageView, pagerRow])
        previewStack.axis = .vertical
        previewStack.spacing = 6
        previewStack.isLayoutMarginsRelativeArrangement = true
        previewStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12)
        previewStack.translatesAutoresizingMaskIntoConstraints = false
        previewCard.addSubview(previewStack)
        NSLayoutConstraint.activate([
            previewStack.topAnchor.constraint(equalTo: previewCard.topAnchor),
            previewStack.bottomAnchor.constraint(equalTo: previewCard.bottomAnchor),
            previewStack.leadingAnchor.constraint(equalTo: previewCard.leadingAnchor),
            previewStack.trailingAnchor.constraint(equalTo: previewCard.trailingAnchor)
        ])

        orderStack.axis = .vertical
        orderStack.spacing = 8

        let exportBtn = SFDesignTokens.button()
        var expCfg = UIButton.Configuration.filled()
        expCfg.title = "导出 / 分享 PDF"
        expCfg.image = UIImage(systemName: "square.and.arrow.up")
        expCfg.imagePadding = 8
        expCfg.baseBackgroundColor = SFDesignTokens.actionFill
        expCfg.baseForegroundColor = SFDesignTokens.onActionFill
        expCfg.cornerStyle = .medium
        expCfg.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18)
        exportBtn.configuration = expCfg
        exportBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        exportBtn.addAction(UIAction { [weak self, weak exportBtn] _ in
            if let exportBtn { self?.sharePDF(from: exportBtn) }
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            titleField,
            editionSeg,
            densitySeg,
            solRow,
            securityBanner,
            previewCard,
            SFDesignTokens.sectionLabel("题目顺序（支持上移 / 下移）"),
            orderStack,
            exportBtn
        ])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])

        rebuildOrderList()
        regeneratePDF()
    }

    @objc private func closeTapped() { dismiss(animated: true) }

    private func currentOptions() -> HandoutPDFGenerator.HandoutOptions {
        let isTeacher = (editionSeg.selectedSegmentIndex == 1)
        let perPage = (densitySeg.selectedSegmentIndex == 0) ? 1 : 2
        let rawTitle = titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return HandoutPDFGenerator.HandoutOptions(
            problemsPerPage: perPage,
            isTeacherEdition: isTeacher,
            title: rawTitle.isEmpty ? "数学讲义" : rawTitle,
            includeSolutions: solutionsSwitch.isOn
        )
    }

    private func regeneratePDF(then completion: (() -> Void)? = nil) {
        let options = currentOptions()
        securityBanner.text = options.isTeacherEdition
            ? (options.includeSolutions ? "教师版包含参考答案、提示与解析。" : "教师版包含参考答案与提示。")
            : "学生版已省略答案、提示和解析字段。请检查题图中的答案是否已遮盖。"
        securityBanner.textColor = options.isTeacherEdition ? .secondaryLabel : SFDesignTokens.brandText

        previewWork?.cancel()
        let request = UUID()
        previewID = request
        currentPDFData = Data()
        previewImageView.image = nil
        prevPageBtn.isEnabled = false
        nextPageBtn.isEnabled = false
        pageLabel.text = "正在生成讲义…"
        let problems = orderedProblems
        let loader = imageLoader
        let masks = problems.reduce(into: [String: [CGRect]]()) { result, problem in
            result[problem.id] = maskedRegionsProvider?(problem) ?? []
        }
        let work = DispatchWorkItem { [weak self] in
            let pdf = HandoutPDFGenerator.generatePDF(
                problems: problems, imageLoader: loader,
                maskedRegionsProvider: { masks[$0.id] ?? [] }, options: options
            )
            DispatchQueue.main.async { [weak self] in
                guard let self, self.previewID == request else { return }
                self.currentPDFData = pdf
                self.renderCurrentPreviewPage()
                if !pdf.isEmpty { completion?() }
            }
        }
        previewWork = work
        previewQueue.async(execute: work)
    }

    private func renderCurrentPreviewPage() {
        previewWork?.cancel()
        previewID = UUID()
        previewImageView.image = nil
        guard let provider = CGDataProvider(data: currentPDFData as CFData),
              let doc = CGPDFDocument(provider), doc.numberOfPages > 0 else {
            pageLabel.text = "预览生成失败"
            prevPageBtn.isEnabled = false
            nextPageBtn.isEnabled = false
            return
        }
        totalPreviewPages = doc.numberOfPages
        previewPageIndex = max(0, min(previewPageIndex, totalPreviewPages - 1))
        pageLabel.text = "第 \(previewPageIndex + 1) / \(totalPreviewPages) 页"
        prevPageBtn.isEnabled = previewPageIndex > 0
        nextPageBtn.isEnabled = previewPageIndex + 1 < totalPreviewPages

        let request = previewID
        let index = previewPageIndex
        let work = DispatchWorkItem { [weak self] in
            let image = Self.renderPage(index, in: doc)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.previewID == request else { return }
                self.previewWork = nil
                self.previewImageView.image = image
                if image == nil { self.pageLabel.text = "预览生成失败" }
            }
        }
        previewWork = work
        previewQueue.async(execute: work)
    }

    private nonisolated static func renderPage(_ index: Int, in doc: CGPDFDocument) -> UIImage? {
        guard let page = doc.page(at: index + 1) else { return nil }
        let pageBox = page.getBoxRect(.mediaBox)
        let targetScale: CGFloat = 1.6
        let renderSize = CGSize(width: max(1, pageBox.width * targetScale), height: max(1, pageBox.height * targetScale))
        return SFDesignTokens.renderSRGBImage(size: renderSize, scale: 1.0, opaque: true) { cg in
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: renderSize))
            cg.translateBy(x: 0, y: renderSize.height)
            cg.scaleBy(x: targetScale, y: -targetScale)
            cg.drawPDFPage(page)
        }
    }

    private func rebuildOrderList() {
        orderStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if orderedProblems.isEmpty {
            let empty = UILabel()
            empty.text = "清单已空，请关闭后重新选题。"
            empty.textColor = .secondaryLabel
            orderStack.addArrangedSubview(empty)
            return
        }
        for (idx, item) in orderedProblems.enumerated() {
            let row = UIStackView()
            row.spacing = 6
            row.alignment = .center
            row.isLayoutMarginsRelativeArrangement = true
            row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 8)
            SFDesignTokens.styleContentSurface(row)

            let num = UILabel()
            num.text = "\(idx + 1)."
            num.font = .preferredFont(forTextStyle: .subheadline).withWeight(.bold)
            num.textColor = SFDesignTokens.brandText
            num.setContentHuggingPriority(.required, for: .horizontal)

            let titleLbl = UILabel()
            titleLbl.text = item.title
            titleLbl.font = .preferredFont(forTextStyle: .subheadline)
            titleLbl.numberOfLines = 1
            titleLbl.lineBreakMode = .byTruncatingTail

            let upBtn = SFDesignTokens.button()
            upBtn.setTitle("上移", for: .normal)
            upBtn.isEnabled = idx > 0
            upBtn.accessibilityLabel = "上移「\(item.title)」"
            upBtn.setContentHuggingPriority(.required, for: .horizontal)
            upBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
            upBtn.addAction(UIAction { [weak self] _ in
                guard let self, idx > 0, self.orderedProblems.indices.contains(idx), self.orderedProblems[idx] == item else { return }
                self.orderedProblems.swapAt(idx, idx - 1)
                self.onSelectionUpdated?(self.orderedProblems)
                self.rebuildOrderList()
                self.regeneratePDF()
            }, for: .touchUpInside)

            let downBtn = SFDesignTokens.button()
            downBtn.setTitle("下移", for: .normal)
            downBtn.isEnabled = idx + 1 < orderedProblems.count
            downBtn.accessibilityLabel = "下移「\(item.title)」"
            downBtn.setContentHuggingPriority(.required, for: .horizontal)
            downBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
            downBtn.addAction(UIAction { [weak self] _ in
                guard let self, idx + 1 < self.orderedProblems.count, self.orderedProblems[idx] == item else { return }
                self.orderedProblems.swapAt(idx, idx + 1)
                self.onSelectionUpdated?(self.orderedProblems)
                self.rebuildOrderList()
                self.regeneratePDF()
            }, for: .touchUpInside)

            let rmBtn = SFDesignTokens.button()
            rmBtn.setImage(UIImage(systemName: "trash"), for: .normal)
            rmBtn.tintColor = .systemRed
            rmBtn.accessibilityLabel = "从讲义移除「\(item.title)」"
            rmBtn.widthAnchor.constraint(equalToConstant: 40).isActive = true
            rmBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
            rmBtn.addAction(UIAction { [weak self] _ in
                guard let self, self.orderedProblems.indices.contains(idx), self.orderedProblems[idx] == item else { return }
                self.orderedProblems.remove(at: idx)
                self.onSelectionUpdated?(self.orderedProblems)
                self.rebuildOrderList()
                self.regeneratePDF()
            }, for: .touchUpInside)

            row.addArrangedSubview(num)
            row.addArrangedSubview(titleLbl)
            row.addArrangedSubview(upBtn)
            row.addArrangedSubview(downBtn)
            row.addArrangedSubview(rmBtn)
            orderStack.addArrangedSubview(row)
        }
    }

    private func sharePDF(from anchor: UIView) {
        regeneratePDF { [weak self, weak anchor] in
            guard let self, let anchor else { return }
            self.shareGeneratedPDF(from: anchor)
        }
    }

    private func shareGeneratedPDF(from anchor: UIView) {
        let options = currentOptions()
        let edition = options.isTeacherEdition ? "教师版" : "学生版"
        let safeTitle = options.title
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        // Two iPad windows can share identically named handouts concurrently.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = directory.appendingPathComponent("\(safeTitle.prefix(56))-\(edition).pdf")
        let data = currentPDFData
        let request = previewID
        anchor.isUserInteractionEnabled = false
        previewQueue.async { [weak self, weak anchor] in
            let cleanup = {
                DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: directory) }
            }
            let failure: String?
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try data.write(to: fileURL, options: [.atomic])
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
            DispatchQueue.main.async { [weak self, weak anchor] in
                anchor?.isUserInteractionEnabled = true
                guard let self, let anchor, self.previewID == request, self.viewIfLoaded?.window != nil,
                      self.presentedViewController == nil else { cleanup(); return }
                if let failure {
                    cleanup()
                    let err = SFGlassDialog(title: "导出失败", message: failure, preferredStyle: .alert)
                    err.addAction(SFDialogAction(title: "好", style: .default, allowsCommandReturn: true))
                    self.present(err, animated: true)
                    return
                }
                let activity = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
                activity.completionWithItemsHandler = { _, _, _, _ in cleanup() }
                activity.popoverPresentationController?.sourceView = anchor
                activity.popoverPresentationController?.sourceRect = anchor.bounds
                self.present(activity, animated: true)
            }
        }
    }
}

/// WebDAV backup & sync settings backed by Keychain credentials (zero plaintext passwords).
public final class WebDavSettingsViewController: UIViewController {
    private let urlField = UITextField()
    private let userField = UITextField()
    private let passField = UITextField()
    private let autoSwitch = UISwitch()
    private let intervalSeg = UISegmentedControl(items: ["退后台自动备份", "每 15 分钟自动备份"])
    private let deltaAutoSwitch = UISwitch()
    private let deltaStatusLabel = UILabel()
    private var requestControls: [UIControl] = []
    private var requestInFlight = false
    private var knownSyncSettings: [SFSyncAccountScope: Bool] = [:]
    private let lastBackupLabel = UILabel()
    private let statusLabel = UILabel()
    public var currentDeviceID: String?
    public var currentNotebookTitle: String = "当前笔记本"
    public var isDeltaSyncEnabledForBook: Bool = false {
        didSet { deltaAutoSwitch.isOn = isDeltaSyncEnabledForBook }
    }
    public var onDeltaSyncEnabledChanged: ((Bool) -> Void)?
    public var onIncrementalSyncRequested: ((WebDavSyncClient, String, String) async -> SFSyncStatusSnapshot)?
    public var onOpenTrashRequested: (() -> Void)?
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
        for field in [urlField, userField] {
            field.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.passField.text = nil
                self.isDeltaSyncEnabledForBook = self.accountScope.flatMap { self.knownSyncSettings[$0] } ?? false
                self.deltaStatusLabel.text = "账号已变更，请核对凭据与自动同步设置。"
                self.statusLabel.text = nil
            }, for: .editingChanged)
        }
        if let scope = accountScope { knownSyncSettings[scope] = isDeltaSyncEnabledForBook }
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
            if self.autoSwitch.isOn && self.saveCredentials() == nil {
                self.autoSwitch.isOn = false
                return
            }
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

        deltaAutoSwitch.onTintColor = SFDesignTokens.switchTint
        deltaAutoSwitch.accessibilityLabel = "当前笔记本自动增量同步"
        deltaAutoSwitch.isOn = isDeltaSyncEnabledForBook
        deltaAutoSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let enable = self.deltaAutoSwitch.isOn
            // The switch reflects committed state until the dialog is accepted.
            self.deltaAutoSwitch.isOn = self.isDeltaSyncEnabledForBook
            guard self.onDeltaSyncEnabledChanged != nil, !self.requestInFlight else { return }
            if enable {
                let preview = SFGlassDialog(
                    title: "启用双向增量同步？",
                    message: "将为「\(self.currentNotebookTitle)」启用 sync-v1 双向增量同步：仅交换新增笔迹、去重附件与回收站事件，同名不同 ID 不会互相覆盖。",
                    preferredStyle: .alert
                )
                preview.addAction(SFDialogAction(title: "取消", style: .cancel))
                preview.addAction(SFDialogAction(title: "启用", style: .default) { [weak self] _ in
                    self?.commitDeltaSetting(true)
                })
                self.present(preview, animated: true)
            } else {
                self.commitDeltaSetting(false)
            }
        }, for: .valueChanged)

        let deltaTitle = UILabel()
        deltaTitle.text = "当前笔记本自动增量同步"
        deltaTitle.font = .preferredFont(forTextStyle: .body)
        deltaTitle.adjustsFontForContentSizeCategory = true
        let deltaAutoRow = UIStackView(arrangedSubviews: [deltaTitle, UIView(), deltaAutoSwitch])
        deltaAutoRow.alignment = .center

        deltaStatusLabel.numberOfLines = 0
        deltaStatusLabel.font = .preferredFont(forTextStyle: .footnote)
        deltaStatusLabel.adjustsFontForContentSizeCategory = true
        deltaStatusLabel.textColor = .secondaryLabel
        deltaStatusLabel.text = "状态：离线 / 未运行 · 待传 0 · 上/下载 0 B"

        let deltaSyncBtn = makeBtn("立即双向增量同步（sync-v1）", role: .primary) { [weak self] in
            self?.triggerIncrementalSync()
        }
        let openTrashBtn = makeBtn("打开回收站", role: .secondary) { [weak self] in
            self?.onOpenTrashRequested?()
        }

        let testBtn = makeBtn("保存并检测连通性", role: .secondary) { [weak self] in
            self?.testConnection()
        }
        let backupBtn = makeBtn("立即上传整本备份（旧版）", role: .secondary) { [weak self] in
            self?.triggerBackup()
        }
        let listBtn = makeBtn("查看远端设备备份并合并（旧版）", role: .secondary) { [weak self] in
            self?.listRemoteDevices()
        }
        let mergeBtn = makeBtn("按设备 UUID 手动合并（旧版）", role: .secondary) { [weak self] in
            self?.promptMerge()
        }

        requestControls = [urlField, userField, passField, testBtn, deltaSyncBtn, deltaAutoSwitch,
                           openTrashBtn, backupBtn, listBtn, mergeBtn, autoSwitch]
        setRequestInFlight(false)
        let stack = UIStackView(arrangedSubviews: [
            urlField, userField, passField,
            testBtn,
            SFDesignTokens.sectionLabel("双向增量同步（sync-v1）"),
            deltaSyncBtn, deltaAutoRow, deltaStatusLabel, openTrashBtn,
            SFDesignTokens.sectionLabel("整本备份与恢复（旧版兼容）"),
            backupBtn, listBtn, mergeBtn,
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

    private var accountScope: SFSyncAccountScope? {
        let address = urlField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: address) else { return nil }
        return SFSyncAccountScope(endpoint: url, username: userField.text ?? "")
    }

    private func commitDeltaSetting(_ enabled: Bool) {
        // The application handler resolves the scope from saved credentials.
        guard let handler = onDeltaSyncEnabledChanged, let (url, user, _) = saveCredentials() else { return }
        handler(enabled)
        knownSyncSettings[SFSyncAccountScope(endpoint: url, username: user)] = enabled
        isDeltaSyncEnabledForBook = enabled
    }

    private func setRequestInFlight(_ busy: Bool) {
        requestInFlight = busy
        requestControls.forEach { $0.isEnabled = !busy }
        intervalSeg.isEnabled = !busy && autoSwitch.isOn
        deltaAutoSwitch.isEnabled = !busy && onDeltaSyncEnabledChanged != nil
    }

    private func saveCredentials() -> (URL, String, String)? {
        guard !requestInFlight else { return nil }
        let raw = urlField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, (1...65535).contains(url.port ?? 443),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            statusLabel.text = "请输入有效的 WebDAV HTTPS 地址"
            return nil
        }
        let user = userField.text ?? ""
        let pass = passField.text ?? ""
        let key = "webdav-password." + raw
        let stored = pass.isEmpty ? KeychainStore.delete(key: key) : KeychainStore.save(key: key, value: pass)
        guard stored else {
            statusLabel.text = "无法更新钥匙串，未更改同步账号。"
            return nil
        }
        UserDefaults.standard.set(true, forKey: "sf.webdav.url.scoped")
        UserDefaults.standard.set(raw, forKey: "sf.webdav.url")
        UserDefaults.standard.set(user, forKey: "sf.webdav.user")
        return (url, user, pass)
    }

    private func testConnection() {
        guard let (url, user, pass) = saveCredentials() else { return }
        statusLabel.text = "正在检测 PROPFIND…"
        let client = WebDavSyncClient(endpoint: url)
        setRequestInFlight(true)
        Task { @MainActor [weak self] in
            let res = await client.checkReachability(username: user, password: pass)
            guard let self else { return }
            self.setRequestInFlight(false)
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

    private func triggerIncrementalSync() {
        guard let handler = onIncrementalSyncRequested else {
            deltaStatusLabel.text = "当前上下文未配置增量同步处理器。"
            return
        }
        guard let (url, user, pass) = saveCredentials() else { return }
        deltaStatusLabel.text = "状态：同步中…"
        let client = WebDavSyncClient(endpoint: url)
        setRequestInFlight(true)
        Task { @MainActor [weak self] in
            let snap = await handler(client, user, pass)
            guard let self else { return }
            self.setRequestInFlight(false)
            let phaseText: String
            switch snap.phase {
            case .offline: phaseText = "离线"
            case .syncing: phaseText = "同步中…"
            case .synced: phaseText = "已同步"
            case .needsAttention(_, let msg): phaseText = "需处理（\(msg)）"
            }
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm:ss"
            let ts = snap.lastSuccessAt.map { fmt.string(from: $0) } ?? "无"
            self.deltaStatusLabel.text = "状态：\(phaseText) · 上次成功：\(ts) · 待传 \(snap.pendingCount)\n上传 \(snap.uploadedBytes) B（\(snap.logicalRecordsUploaded) 条） · 下载 \(snap.downloadedBytes) B（\(snap.logicalRecordsApplied) 条）"
        }
    }

    private func triggerBackup() {
        guard let handler = onBackupRequested else {
            statusLabel.text = "⚠️ 当前上下文未配置备份处理器，请从笔记页面打开 WebDAV 设置。"
            return
        }
        guard let (url, user, pass) = saveCredentials() else { return }
        statusLabel.text = "正在上传 `.sfwal`…"
        let client = WebDavSyncClient(endpoint: url)
        setRequestInFlight(true)
        Task { @MainActor [weak self] in
            let msg = await handler(client, user, pass)
            self?.setRequestInFlight(false)
            self?.statusLabel.text = msg
            guard UserDefaults.standard.string(forKey: "sf.webdav.url").flatMap({ URL(string: $0) }) == url,
                  UserDefaults.standard.string(forKey: "sf.webdav.user") == user else { return }
            if msg.hasPrefix("✅") {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "sf.webdav.lastBackupAt")
            }
            UserDefaults.standard.set(msg, forKey: "sf.webdav.lastBackupStatus")
            self?.refreshLastBackupLabel()
        }
    }

    private func listRemoteDevices() {
        guard let handler = onListDevicesRequested else {
            statusLabel.text = "⚠️ 当前上下文未配置远端设备列表处理器。"
            return
        }
        guard let (url, user, pass) = saveCredentials() else { return }
        statusLabel.text = "正在拉取远端设备列表…"
        let client = WebDavSyncClient(endpoint: url)
        setRequestInFlight(true)
        Task { @MainActor [weak self] in
            let res = await handler(client, user, pass)
            guard let self else { return }
            self.setRequestInFlight(false)
            switch res {
            case .failure(let err):
                self.statusLabel.text = "❌ 读取远端列表失败：\(err.localizedDescription)"
            case .success(let devices):
                if devices.isEmpty {
                    self.statusLabel.text = "远端尚无当前笔记本的设备备份。"
                    return
                }
                guard self.viewIfLoaded?.window != nil, self.presentedViewController == nil else { return }
                self.statusLabel.text = "共发现 \(devices.count) 台设备备份。"
                let sheet = SFGlassDialog(title: "选择要合并的远端设备", message: "点选设备日志下载并 CRDT 合并到当前笔记本", preferredStyle: .actionSheet)
                for id in devices {
                    let tag = (id == self.currentDeviceID) ? "（本机）" : ""
                    sheet.addAction(SFDialogAction(title: "\(id)\(tag)", style: .default) { [weak self] _ in
                        self?.mergeDevice(id)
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
            guard let id = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  UUID(uuidString: id) != nil else {
                self?.statusLabel.text = "请输入有效的设备 UUID"
                return
            }
            self?.mergeDevice(id)
        })
        present(alert, animated: true)
    }

    private func mergeDevice(_ id: String) {
        guard WALNotebookStore.isSafeIdentifier(id), let handler = onMergeRequested else {
            statusLabel.text = "设备标识无效或未配置合并处理器。"
            return
        }
        guard let (url, user, pass) = saveCredentials() else { return }
        statusLabel.text = "正在下载并合并 \(id)…"
        setRequestInFlight(true)
        Task { @MainActor [weak self] in
            let result = await handler(WebDavSyncClient(endpoint: url), user, pass, id)
            self?.setRequestInFlight(false)
            self?.statusLabel.text = result
        }
    }

    private func makeBtn(_ title: String, role: SFDesignTokens.ActionRole, action: @escaping () -> Void) -> UIButton {
        let b = SFDesignTokens.button(configuration: SFDesignTokens.actionConfiguration(title, role: role))
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }
}

private final class DashedProblemEmptyCard: UIView {
    private let borderLayer = CAShapeLayer()

    init(title: String, subtitle: String, onTapAdd: @escaping () -> Void) {
        super.init(frame: .zero)
        backgroundColor = SFDesignTokens.surfaceSecondary.withAlphaComponent(0.45)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous

        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 1.0
        borderLayer.lineDashPattern = [5, 4]
        layer.addSublayer(borderLayer)

        let icon = UIImageView(image: UIImage(systemName: "doc.text", withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .regular)))
        icon.tintColor = .tertiaryLabel
        icon.contentMode = .scaleAspectFit

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        let subLabel = UILabel()
        subLabel.text = subtitle
        subLabel.font = .systemFont(ofSize: 12, weight: .regular)
        subLabel.textColor = .secondaryLabel
        subLabel.textAlignment = .center
        subLabel.numberOfLines = 0

        let addBtn = SFDesignTokens.button()
        var cfg = UIButton.Configuration.filled()
        cfg.title = "录入当前页"
        cfg.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        cfg.imagePadding = 5
        cfg.baseBackgroundColor = SFDesignTokens.actionFill
        cfg.baseForegroundColor = SFDesignTokens.onActionFill
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attr in
            var copy = attr
            copy.font = .systemFont(ofSize: 13, weight: .semibold)
            return copy
        }
        addBtn.configuration = cfg
        addBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        addBtn.addAction(UIAction { _ in onTapAdd() }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [icon, titleLabel, subLabel, addBtn])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 28),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -28),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20)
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
