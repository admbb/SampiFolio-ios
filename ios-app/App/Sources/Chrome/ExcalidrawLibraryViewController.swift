import UIKit
import UniformTypeIdentifiers
import SFModel
import SFUIKitDesign

/// Excalidraw math & stencil library panel (pure UIKit, zero SwiftUI).
/// Supports bundled stencils, unified "My Elements" filter chips without secondary list navigation,
/// official market with offline caching & cancellable progress installs, local `.excalidrawlib` v1/v2 import,
/// high-DPI transparent PNG insertion, optional vector JSON callback, and drag-and-drop.
final class ExcalidrawLibraryViewController: UIViewController {
    // MARK: - Public API (backwards-compatible)

    /// Legacy high-DPI transparent PNG insertion callback: `(name, size, pngData)`.
    var onInsertStencil: ((String, CGSize, Data) -> Void)?

    /// Optional vector-preserving insertion callback: `(name, renderedImage, singleItemV2JSONData)`.
    var onInsertVectorElement: ((String, UIImage, Data) -> Void)?

    /// Set true when hosted inside a docked side panel instead of a standalone modal sheet.
    var isEmbedded = false

    /// Local drag payload attached to `UIDragItem.localObject` for in-app canvas drops.
    struct DraggedStencilPayload {
        let name: String
        let image: UIImage
        let vectorData: Data
    }

    // MARK: - State Types

    private enum Tab: Int, CaseIterable {
        case bundled = 0
        case mine = 1
        case market = 2

        var searchPlaceholder: String {
            switch self {
            case .bundled: return "搜索元件…"
            case .mine: return "搜索我的元件…"
            case .market: return "搜索官方库名称或描述…"
            }
        }
    }

    private enum BundledCategory: Int, CaseIterable {
        case all = 0
        case coordinate = 1
        case solid = 2
        case plane = 3

        var title: String {
            switch self {
            case .all: return "全部"
            case .coordinate: return "坐标系"
            case .solid: return "立体几何"
            case .plane: return "平面图形"
            }
        }

        func matches(name: String) -> Bool {
            switch self {
            case .all:
                return true
            case .coordinate:
                return name.contains("坐标") || name.contains("数轴") || name.contains("极") || name.contains("函数") || name.contains("轴")
            case .solid:
                return name.contains("体") || name.contains("锥") || name.contains("柱") || name.contains("球") || name.contains("棱") || name.contains("3D") || name.contains("立体")
            case .plane:
                return !Self.coordinate.matches(name: name) && !Self.solid.matches(name: name)
            }
        }
    }

    private enum MineFilter: Equatable {
        case all
        case bundled
        case library(id: String)
    }

    private struct ElementEntry {
        let item: ExcalidrawMarketStore.ParsedLibraryItem
        let ownerLibraryID: String? // nil = bundled
        let ownerLibraryName: String
        var isBuiltIn: Bool { ownerLibraryID == nil }
    }

    fileprivate enum InstallState {
        case idle
        case installing(progress: Double?)
        case installed(InstalledRef)
        case failed(String)

        struct InstalledRef {
            let id: String
            let name: String
        }
    }

    // MARK: - UI Controls

    private let tabSeg = UISegmentedControl(items: ["本地内置", "我的元件", "官方市场"])
    var guideTargets: [UIView] { [searchField, marketToolbar] }
    private let searchField = UITextField()

    private let marketToolbar = UIStackView()
    private let mirrorSwitch = UISwitch()
    private let refreshBtn = SFDesignTokens.button()
    private let importMarketBtn = SFDesignTokens.button()

    private let chipScrollView = UIScrollView()
    private let chipStack = UIStackView()

    private let statusContainer = UIView()
    private let statusIcon = UIImageView()
    private let statusLabel = UILabel()

    private lazy var collectionView: UICollectionView = {
        let cv = UICollectionView(frame: .zero, collectionViewLayout: makeLayout(for: .bundled))
        cv.backgroundColor = .clear
        cv.alwaysBounceVertical = true
        cv.keyboardDismissMode = .onDrag
        cv.dragInteractionEnabled = true
        cv.dataSource = self
        cv.delegate = self
        cv.dragDelegate = self
        cv.register(ElementGridCell.self, forCellWithReuseIdentifier: ElementGridCell.reuseID)
        cv.register(MarketLibraryCell.self, forCellWithReuseIdentifier: MarketLibraryCell.reuseID)
        return cv
    }()

    private let emptyStateView = UIView()
    private let emptyIconView = UIImageView()
    private let emptyTitleLabel = UILabel()
    private let emptySubtitleLabel = UILabel()
    private let emptyActionBtn = SFDesignTokens.button()
    private var emptyActionHandler: (() -> Void)?

    private let toastLabel = UILabel()
    private let bundledHintLabel = UILabel()
    private var toastHideWork: DispatchWorkItem?

    // MARK: - Data & Per-Tab Memory

    private var currentTab: Tab = .bundled
    private var searchTexts: [Tab: String] = [.bundled: "", .mine: "", .market: ""]
    private var scrollOffsets: [Tab: CGPoint] = [:]
    private var activeBundledCategory: BundledCategory = .all
    private var activeMineFilter: MineFilter = .all

    private var bundledItems: [ExcalidrawMarketStore.ParsedLibraryItem] = []
    private var installedLibs: [ExcalidrawMarketStore.InstalledLibrary] = []
    private var installedItemsCache: [String: [ExcalidrawMarketStore.ParsedLibraryItem]] = [:]
    private var officialLibs: [ExcalidrawMarketStore.OfficialLibrary] = []
    private var catalogUpdatedAt: Date?
    private var catalogLoaded = false
    private var isCatalogOffline = false
    private var isLoadingCatalog = false

    private var displayedElements: [ElementEntry] = []
    private var displayedMarkets: [ExcalidrawMarketStore.OfficialLibrary] = []

    private var installTasks: [String: Task<Void, Never>] = [:]
    private var installProgress: [String: Double?] = [:]
    private var installErrors: [String: String] = [:]

    private var lastObservedWidth: CGFloat = 0
    private var lastElementColumnCount: Int = 0
    private var lastMarketColumnCount: Int = 0

    private let renderCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    private let selectionFeedback = UISelectionFeedbackGenerator()
    private static let mirrorDefaultsKey = "sf.excalidraw.useMirror"
    private static let marketPageCap = 120

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Excalidraw 数学元件库"
        SFDesignTokens.styleForm(view)

        bundledItems = ExcalidrawMarketStore.loadBundledMathLibrary()
        installedLibs = ExcalidrawMarketStore.loadInstalled()
        let cached = ExcalidrawMarketStore.cachedCatalogInfo()
        officialLibs = cached.items
        catalogUpdatedAt = cached.updatedAt

        configureControls()
        configureEmptyState()
        configureToast()
        layoutUI()
        applyTabState(to: .bundled, restoreScroll: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        guard width > 0, abs(width - lastObservedWidth) > 1 else { return }
        lastObservedWidth = width

        let nextElementCols = Self.elementColumns(for: width)
        let nextMarketCols = Self.marketColumns(for: width)
        if nextElementCols != lastElementColumnCount || nextMarketCols != lastMarketColumnCount {
            lastElementColumnCount = nextElementCols
            lastMarketColumnCount = nextMarketCols
            collectionView.collectionViewLayout.invalidateLayout()
        }
    }

    deinit {
        installTasks.values.forEach { $0.cancel() }
        toastHideWork?.cancel()
    }

    // MARK: - UI Setup

    private func configureControls() {
        tabSeg.selectedSegmentIndex = 0
        tabSeg.heightAnchor.constraint(equalToConstant: 34).isActive = true
        tabSeg.addAction(UIAction { [weak self] _ in
            guard let self, let next = Tab(rawValue: self.tabSeg.selectedSegmentIndex) else { return }
            self.switchTab(to: next)
        }, for: .valueChanged)

        searchField.placeholder = Tab.bundled.searchPlaceholder
        searchField.font = .systemFont(ofSize: 14, weight: .regular)
        searchField.textColor = .label
        searchField.backgroundColor = SFDesignTokens.recessed
        searchField.layer.cornerRadius = 10
        searchField.layer.cornerCurve = .continuous
        searchField.layer.borderWidth = 1
        SFDesignTokens.setBorder(searchField, color: SFDesignTokens.hairlineBorder, width: searchField.layer.borderWidth)
        let searchIconWrap = UIView(frame: CGRect(x: 0, y: 0, width: 32, height: 36))
        let searchIcon = UIImageView(image: UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)))
        searchIcon.tintColor = .secondaryLabel
        searchIcon.frame = CGRect(x: 10, y: 10, width: 16, height: 16)
        searchIconWrap.addSubview(searchIcon)
        searchField.leftView = searchIconWrap
        searchField.leftViewMode = .always
        searchField.clearButtonMode = .whileEditing
        searchField.autocapitalizationType = .none
        searchField.autocorrectionType = .no
        searchField.returnKeyType = .search
        searchField.heightAnchor.constraint(equalToConstant: 36).isActive = true
        searchField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.searchTexts[self.currentTab] = self.searchField.text ?? ""
            self.refreshVisibleData(resetScroll: true)
        }, for: .editingChanged)

        // Market Toolbar
        marketToolbar.axis = .horizontal
        marketToolbar.alignment = .center
        marketToolbar.spacing = 8

        let mirrorLabel = UILabel()
        mirrorLabel.text = "jsDelivr 镜像"
        mirrorLabel.font = .preferredFont(forTextStyle: .footnote)
        mirrorLabel.adjustsFontForContentSizeCategory = true
        mirrorLabel.textColor = .secondaryLabel

        mirrorSwitch.onTintColor = SFDesignTokens.switchTint
        mirrorSwitch.accessibilityLabel = "使用 jsDelivr 镜像"
        mirrorSwitch.isOn = UserDefaults.standard.bool(forKey: Self.mirrorDefaultsKey)
        mirrorSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            UserDefaults.standard.set(self.mirrorSwitch.isOn, forKey: Self.mirrorDefaultsKey)
            self.catalogLoaded = false
            if self.currentTab == .market {
                self.fetchOfficialCatalog()
            }
        }, for: .valueChanged)

        var importConfig = UIButton.Configuration.tinted()
        importConfig.title = "导入文件"
        importConfig.image = UIImage(systemName: "doc.badge.arrow.up")
        importConfig.imagePadding = 5
        importConfig.cornerStyle = .capsule
        importConfig.baseBackgroundColor = SFDesignTokens.selectionFill
        importConfig.baseForegroundColor = SFDesignTokens.brandText
        importConfig.buttonSize = .small
        importMarketBtn.configuration = importConfig
        importMarketBtn.accessibilityLabel = "导入本地 .excalidrawlib 或 .json 文件"
        importMarketBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        importMarketBtn.addAction(UIAction { [weak self] _ in
            self?.presentDocumentPicker()
        }, for: .touchUpInside)

        var refreshConfig = UIButton.Configuration.gray()
        refreshConfig.title = "刷新"
        refreshConfig.image = UIImage(systemName: "arrow.counterclockwise")
        refreshConfig.imagePadding = 5
        refreshConfig.cornerStyle = .capsule
        refreshConfig.baseForegroundColor = .label
        refreshConfig.buttonSize = .small
        refreshBtn.configuration = refreshConfig
        refreshBtn.accessibilityLabel = "刷新官方市场目录"
        refreshBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        refreshBtn.addAction(UIAction { [weak self] _ in
            self?.fetchOfficialCatalog()
        }, for: .touchUpInside)

        marketToolbar.addArrangedSubview(mirrorLabel)
        marketToolbar.addArrangedSubview(mirrorSwitch)
        marketToolbar.addArrangedSubview(UIView())
        marketToolbar.addArrangedSubview(importMarketBtn)
        marketToolbar.addArrangedSubview(refreshBtn)
        marketToolbar.isHidden = true

        // Filter Chips (bundled & mine)
        chipScrollView.showsHorizontalScrollIndicator = true
        chipScrollView.alwaysBounceHorizontal = true
        chipScrollView.isHidden = false
        chipScrollView.heightAnchor.constraint(equalToConstant: 30).isActive = true
        chipStack.axis = .horizontal
        chipStack.alignment = .center
        chipStack.spacing = 8
        chipStack.translatesAutoresizingMaskIntoConstraints = false
        chipScrollView.addSubview(chipStack)
        NSLayoutConstraint.activate([
            chipStack.topAnchor.constraint(equalTo: chipScrollView.contentLayoutGuide.topAnchor),
            chipStack.bottomAnchor.constraint(equalTo: chipScrollView.contentLayoutGuide.bottomAnchor),
            chipStack.leadingAnchor.constraint(equalTo: chipScrollView.contentLayoutGuide.leadingAnchor),
            chipStack.trailingAnchor.constraint(equalTo: chipScrollView.contentLayoutGuide.trailingAnchor),
            chipStack.heightAnchor.constraint(equalTo: chipScrollView.frameLayoutGuide.heightAnchor)
        ])

        // Status Line
        statusIcon.contentMode = .scaleAspectFit
        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        statusIcon.widthAnchor.constraint(equalToConstant: 15).isActive = true
        statusIcon.heightAnchor.constraint(equalToConstant: 15).isActive = true
        statusIcon.isHidden = true

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0

        let statusRow = UIStackView(arrangedSubviews: [statusIcon, statusLabel])
        statusRow.axis = .horizontal
        statusRow.alignment = .center
        statusRow.spacing = 6
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusContainer.addSubview(statusRow)
        NSLayoutConstraint.activate([
            statusRow.topAnchor.constraint(equalTo: statusContainer.topAnchor),
            statusRow.bottomAnchor.constraint(equalTo: statusContainer.bottomAnchor),
            statusRow.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor),
            statusRow.trailingAnchor.constraint(equalTo: statusContainer.trailingAnchor)
        ])
    }

    private func configureEmptyState() {
        emptyIconView.tintColor = .tertiaryLabel
        emptyIconView.contentMode = .scaleAspectFit
        emptyIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            emptyIconView.widthAnchor.constraint(equalToConstant: 36),
            emptyIconView.heightAnchor.constraint(equalToConstant: 36)
        ])

        emptyTitleLabel.font = .preferredFont(forTextStyle: .headline)
        emptyTitleLabel.adjustsFontForContentSizeCategory = true
        emptyTitleLabel.textColor = .label
        emptyTitleLabel.textAlignment = .center
        emptyTitleLabel.numberOfLines = 0

        emptySubtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        emptySubtitleLabel.adjustsFontForContentSizeCategory = true
        emptySubtitleLabel.textColor = .secondaryLabel
        emptySubtitleLabel.textAlignment = .center
        emptySubtitleLabel.numberOfLines = 0

        var actionCfg = UIButton.Configuration.filled()
        actionCfg.cornerStyle = .capsule
        actionCfg.baseBackgroundColor = SFDesignTokens.actionFill
        actionCfg.baseForegroundColor = SFDesignTokens.onActionFill
        actionCfg.contentInsets = .init(top: 10, leading: 18, bottom: 10, trailing: 18)
        emptyActionBtn.configuration = actionCfg
        emptyActionBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        emptyActionBtn.addAction(UIAction { [weak self] _ in
            self?.emptyActionHandler?()
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [emptyIconView, emptyTitleLabel, emptySubtitleLabel, emptyActionBtn])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor, constant: -16),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: emptyStateView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: emptyStateView.trailingAnchor, constant: -24)
        ])
    }

    private func configureToast() {
        toastLabel.font = .preferredFont(forTextStyle: .footnote)
        toastLabel.adjustsFontForContentSizeCategory = true
        toastLabel.textColor = .white
        toastLabel.backgroundColor = SFDesignTokens.primaryFill.withAlphaComponent(0.95)
        toastLabel.textAlignment = .center
        toastLabel.numberOfLines = 1
        toastLabel.lineBreakMode = .byTruncatingMiddle
        toastLabel.layer.cornerRadius = 18
        toastLabel.layer.cornerCurve = .continuous
        toastLabel.clipsToBounds = true
        toastLabel.alpha = 0
        toastLabel.isUserInteractionEnabled = false
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        SFDesignTokens.applyFloatingShadow(to: toastLabel, opacity: 0.16, radius: 10, offsetY: 4)
    }

    private func layoutUI() {
        let horizontalInset: CGFloat = isEmbedded ? 12 : 16
        let headerStack = UIStackView(arrangedSubviews: [tabSeg, searchField, marketToolbar, chipScrollView, statusContainer])
        headerStack.axis = .vertical
        headerStack.spacing = 10
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        bundledHintLabel.text = "轻点或拖拽元件即可插入画布"
        bundledHintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        bundledHintLabel.textColor = .tertiaryLabel
        bundledHintLabel.textAlignment = .center
        bundledHintLabel.translatesAutoresizingMaskIntoConstraints = false

        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerStack)
        view.addSubview(collectionView)
        view.addSubview(bundledHintLabel)
        view.addSubview(toastLabel)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: horizontalInset),
            headerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -horizontalInset),

            collectionView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 6),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bundledHintLabel.topAnchor, constant: -2),

            bundledHintLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            bundledHintLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            bundledHintLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -6),
            bundledHintLabel.heightAnchor.constraint(equalToConstant: 18),

            toastLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
            toastLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            toastLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
            toastLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
        ])
    }

    // MARK: - Responsive Column Calculation

    private static func marketColumns(for width: CGFloat) -> Int {
        if width < 360 { return 1 }
        if width > 560 { return 3 }
        return 2
    }

    private static func elementColumns(for width: CGFloat) -> Int {
        let desired: Int
        if width < 360 {
            desired = 2
        } else if width > 960 {
            desired = 6
        } else if width > 800 {
            desired = 5
        } else if width > 560 {
            desired = 4
        } else {
            desired = 3
        }
        // Constrain by minimum card width so touch targets stay comfortably >= 44pt.
        let available = max(120, width - 32)
        let spacing: CGFloat = 10
        let maxByMinWidth = max(2, Int((available + spacing) / (104 + spacing)))
        return min(desired, maxByMinWidth)
    }

    private func makeLayout(for tab: Tab) -> UICollectionViewLayout {
        let horizontalInset: CGFloat = isEmbedded ? 12 : 16
        let spacing: CGFloat = 10
        return UICollectionViewCompositionalLayout { [weak self] _, env in
            let containerWidth = env.container.effectiveContentSize.width
            let activeTab = self?.currentTab ?? tab
            switch activeTab {
            case .market:
                let cols = Self.marketColumns(for: containerWidth)
                let itemSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0 / CGFloat(cols)),
                    heightDimension: .estimated(188)
                )
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let groupSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .estimated(188)
                )
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: cols)
                group.interItemSpacing = .fixed(spacing)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = spacing
                section.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: horizontalInset, bottom: 28, trailing: horizontalInset)
                return section

            case .bundled, .mine:
                let cols = Self.elementColumns(for: containerWidth)
                let cardWidth = floor((containerWidth - horizontalInset * 2 - spacing * CGFloat(cols - 1)) / CGFloat(cols))
                let cardHeight = max(124, cardWidth + (activeTab == .mine ? 46 : 36))
                let itemSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0 / CGFloat(cols)),
                    heightDimension: .fractionalHeight(1.0)
                )
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let groupSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .absolute(cardHeight)
                )
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: cols)
                group.interItemSpacing = .fixed(spacing)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = spacing
                section.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: horizontalInset, bottom: 16, trailing: horizontalInset)
                return section
            }
        }
    }

    // MARK: - Tab Switching & Per-Tab State Persistence

    private func switchTab(to next: Tab) {
        guard next != currentTab else { return }
        searchTexts[currentTab] = searchField.text ?? ""
        scrollOffsets[currentTab] = collectionView.contentOffset
        tabSeg.selectedSegmentIndex = next.rawValue
        applyTabState(to: next, restoreScroll: true)
    }

    private func applyTabState(to tab: Tab, restoreScroll: Bool) {
        currentTab = tab
        searchField.text = searchTexts[tab] ?? ""
        searchField.placeholder = tab.searchPlaceholder

        marketToolbar.isHidden = (tab != .market)
        chipScrollView.isHidden = (tab == .market)
        statusContainer.isHidden = (tab == .bundled)
        bundledHintLabel.isHidden = (tab != .bundled)

        if tab == .bundled {
            rebuildBundledFilterChips()
        } else if tab == .mine {
            installedLibs = ExcalidrawMarketStore.loadInstalled()
            validateActiveMineFilter()
            rebuildFilterChips()
        } else if tab == .market {
            installedLibs = ExcalidrawMarketStore.loadInstalled()
            if !catalogLoaded && !isLoadingCatalog {
                fetchOfficialCatalog()
            }
        }

        collectionView.dragInteractionEnabled = (tab != .market)
        collectionView.setCollectionViewLayout(makeLayout(for: tab), animated: false)
        refreshVisibleData(resetScroll: !restoreScroll)

        if restoreScroll, let saved = scrollOffsets[tab] {
            view.layoutIfNeeded()
            let maxY = max(-collectionView.adjustedContentInset.top, collectionView.contentSize.height - collectionView.bounds.height + collectionView.adjustedContentInset.bottom)
            let clampedY = min(max(saved.y, -collectionView.adjustedContentInset.top), maxY)
            collectionView.setContentOffset(CGPoint(x: 0, y: clampedY), animated: false)
        }
    }

    private func validateActiveMineFilter() {
        if case .library(let id) = activeMineFilter,
           !installedLibs.contains(where: { $0.id == id }) {
            activeMineFilter = .all
        }
    }

    // MARK: - Data Preparation

    private func queryText() -> String {
        (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func refreshVisibleData(resetScroll: Bool) {
        let query = queryText()
        switch currentTab {
        case .bundled:
            let filtered = bundledItems.filter {
                activeBundledCategory.matches(name: $0.name)
                    && (query.isEmpty || $0.name.lowercased().contains(query))
            }
            displayedElements = filtered.map {
                ElementEntry(item: $0, ownerLibraryID: nil, ownerLibraryName: "本地内置")
            }
            if displayedElements.isEmpty {
                showEmptyState(
                    symbol: "folder",
                    title: query.isEmpty ? "暂无内置元件" : "没有匹配的元件",
                    subtitle: query.isEmpty ? "请检查安装包资源。" : "试试其他关键词或清除搜索。",
                    actionTitle: query.isEmpty ? nil : "清除搜索",
                    action: query.isEmpty ? nil : { [weak self] in self?.clearCurrentSearch() }
                )
            } else {
                collectionView.backgroundView = nil
            }

        case .mine:
            let entries = buildMineEntries(filter: activeMineFilter, query: query)
            displayedElements = entries
            let filterName: String
            switch activeMineFilter {
            case .all:
                filterName = "全部（已去重）"
            case .bundled:
                filterName = "本地内置"
            case .library(let id):
                filterName = installedLibs.first(where: { $0.id == id })?.name ?? "已选库"
            }
            setStatus("\(filterName) · 共 \(entries.count) 项，长按用户库可卸载。", icon: nil, tint: .secondaryLabel)
            if entries.isEmpty {
                if !query.isEmpty {
                    showEmptyState(
                        symbol: "folder",
                        title: "没有匹配的元件",
                        subtitle: "当前筛选「\(filterName)」下没有找到「\(query)」。",
                        actionTitle: "清除搜索",
                        action: { [weak self] in self?.clearCurrentSearch() }
                    )
                } else {
                    showEmptyState(
                        symbol: "doc.badge.arrow.up",
                        title: "此元件库暂无内容",
                        subtitle: "可导入本地 .excalidrawlib 文件，或前往「官方市场」安装。",
                        actionTitle: "导入 .excalidrawlib",
                        action: { [weak self] in self?.presentDocumentPicker() }
                    )
                }
            } else {
                collectionView.backgroundView = nil
            }

        case .market:
            let filtered = officialLibs.filter {
                query.isEmpty
                    || $0.name.lowercased().contains(query)
                    || $0.description.lowercased().contains(query)
            }
            displayedMarkets = Array(filtered.prefix(Self.marketPageCap))
            updateMarketStatus(totalFiltered: filtered.count)
            if displayedMarkets.isEmpty {
                if isLoadingCatalog {
                    showEmptyState(
                        symbol: "icloud",
                        title: "正在拉取官方目录…",
                        subtitle: "如遇网络较慢，可切换 jsDelivr 镜像。",
                        actionTitle: nil,
                        action: nil
                    )
                } else if officialLibs.isEmpty {
                    showEmptyState(
                        symbol: isCatalogOffline ? "exclamationmark.triangle" : "icloud",
                        title: isCatalogOffline ? "离线且暂无缓存目录" : "暂未加载官方目录",
                        subtitle: "请检查网络连接，或切换 jsDelivr 镜像后重试，也可直接导入本地文件。",
                        actionTitle: "重试刷新",
                        action: { [weak self] in self?.fetchOfficialCatalog() }
                    )
                } else {
                    showEmptyState(
                        symbol: "folder",
                        title: "没有匹配的官方库",
                        subtitle: "未找到包含「\(query)」的元件库。",
                        actionTitle: "清除搜索",
                        action: { [weak self] in self?.clearCurrentSearch() }
                    )
                }
            } else {
                collectionView.backgroundView = nil
            }
        }

        collectionView.reloadData()
        if resetScroll {
            collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false)
        }
    }

    private func buildMineEntries(filter: MineFilter, query: String) -> [ElementEntry] {
        var result: [ElementEntry] = []
        var seenIDs = Set<String>()

        func appendItems(_ items: [ExcalidrawMarketStore.ParsedLibraryItem], ownerID: String?, ownerName: String, dedup: Bool) {
            for item in items {
                if dedup && !seenIDs.insert(item.id).inserted { continue }
                if !query.isEmpty
                    && !item.name.lowercased().contains(query)
                    && !ownerName.lowercased().contains(query) {
                    continue
                }
                result.append(ElementEntry(item: item, ownerLibraryID: ownerID, ownerLibraryName: ownerName))
            }
        }

        switch filter {
        case .all:
            appendItems(bundledItems, ownerID: nil, ownerName: "本地内置", dedup: true)
            for lib in installedLibs {
                let items = loadedItems(for: lib)
                appendItems(items, ownerID: lib.id, ownerName: lib.name, dedup: true)
            }
        case .bundled:
            appendItems(bundledItems, ownerID: nil, ownerName: "本地内置", dedup: false)
        case .library(let id):
            if let lib = installedLibs.first(where: { $0.id == id }) {
                let items = loadedItems(for: lib)
                appendItems(items, ownerID: lib.id, ownerName: lib.name, dedup: false)
            }
        }
        return result
    }

    private func loadedItems(for lib: ExcalidrawMarketStore.InstalledLibrary) -> [ExcalidrawMarketStore.ParsedLibraryItem] {
        if let cached = installedItemsCache[lib.id] {
            return cached
        }
        let parsed = (try? ExcalidrawMarketStore.loadItems(for: lib)) ?? []
        installedItemsCache[lib.id] = parsed
        return parsed
    }

    private func updateMarketStatus(totalFiltered: Int) {
        if isLoadingCatalog {
            setStatus("正在拉取 Excalidraw 官方目录…", icon: "icloud", tint: SFDesignTokens.brandText)
        } else if isCatalogOffline {
            var detail = "离线模式 · 显示缓存目录（\(totalFiltered) 个库）"
            if let date = catalogUpdatedAt {
                detail += " · 缓存于 \(Self.shortDateFormatter.string(from: date))"
            }
            setStatus(detail, icon: "exclamationmark.triangle", tint: .systemOrange)
        } else {
            let capNote = totalFiltered > Self.marketPageCap ? "（显示前 \(Self.marketPageCap) 个，可用搜索筛选）" : ""
            setStatus("官方市场共 \(totalFiltered) 个元件库\(capNote)，支持一键安装或导入本地文件。", icon: nil, tint: .secondaryLabel)
        }
    }

    private func setStatus(_ text: String, icon: String?, tint: UIColor) {
        statusLabel.text = text
        statusLabel.textColor = (icon == nil) ? .secondaryLabel : tint
        if let icon, let img = UIImage(systemName: icon) {
            statusIcon.image = img
            statusIcon.tintColor = tint
            statusIcon.isHidden = false
        } else {
            statusIcon.isHidden = true
        }
    }

    private func showEmptyState(
        symbol: String,
        title: String,
        subtitle: String,
        actionTitle: String?,
        action: (() -> Void)?
    ) {
        emptyIconView.image = UIImage(systemName: symbol)
        emptyTitleLabel.text = title
        emptySubtitleLabel.text = subtitle
        if let actionTitle, let action {
            var cfg = emptyActionBtn.configuration ?? .filled()
            cfg.title = actionTitle
            emptyActionBtn.configuration = cfg
            emptyActionBtn.isHidden = false
            emptyActionHandler = action
        } else {
            emptyActionBtn.isHidden = true
            emptyActionHandler = nil
        }
        collectionView.backgroundView = emptyStateView
    }

    private func clearCurrentSearch() {
        searchField.text = ""
        searchTexts[currentTab] = ""
        refreshVisibleData(resetScroll: true)
    }

    // MARK: - Filter Chips (Bundled & My Elements)

    private func rebuildBundledFilterChips() {
        chipStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for cat in BundledCategory.allCases {
            let count = bundledItems.filter { cat.matches(name: $0.name) }.count
            let title = cat == .all ? "\(cat.title) \(count)" : cat.title
            let chip = makeChip(
                title: title,
                selected: activeBundledCategory == cat,
                icon: nil,
                isImport: false,
                ownerLibForUninstall: nil
            ) { [weak self] in
                self?.activeBundledCategory = cat
                self?.rebuildBundledFilterChips()
                self?.refreshVisibleData(resetScroll: true)
            }
            chipStack.addArrangedSubview(chip)
        }
    }

    private func rebuildFilterChips() {
        chipStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let allChip = makeChip(
            title: "全部",
            selected: activeMineFilter == .all,
            icon: nil,
            isImport: false,
            ownerLibForUninstall: nil
        ) { [weak self] in
            self?.activeMineFilter = .all
            self?.rebuildFilterChips()
            self?.refreshVisibleData(resetScroll: true)
        }
        chipStack.addArrangedSubview(allChip)

        let builtInChip = makeChip(
            title: "本地内置 (\(bundledItems.count))",
            selected: activeMineFilter == .bundled,
            icon: nil,
            isImport: false,
            ownerLibForUninstall: nil
        ) { [weak self] in
            self?.activeMineFilter = .bundled
            self?.rebuildFilterChips()
            self?.refreshVisibleData(resetScroll: true)
        }
        chipStack.addArrangedSubview(builtInChip)

        for lib in installedLibs {
            let count = lib.itemCount ?? loadedItems(for: lib).count
            let chip = makeChip(
                title: "\(lib.name) (\(count))",
                selected: activeMineFilter == .library(id: lib.id),
                icon: nil,
                isImport: false,
                ownerLibForUninstall: lib
            ) { [weak self] in
                self?.activeMineFilter = .library(id: lib.id)
                self?.rebuildFilterChips()
                self?.refreshVisibleData(resetScroll: true)
            }
            chipStack.addArrangedSubview(chip)
        }

        let importChip = makeChip(
            title: "导入 .excalidrawlib",
            selected: false,
            icon: "plus",
            isImport: true,
            ownerLibForUninstall: nil
        ) { [weak self] in
            self?.presentDocumentPicker()
        }
        chipStack.addArrangedSubview(importChip)
    }

    private func makeChip(
        title: String,
        selected: Bool,
        icon: String?,
        isImport: Bool,
        ownerLibForUninstall: ExcalidrawMarketStore.InstalledLibrary?,
        onTap: @escaping () -> Void
    ) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.title = title
        config.image = icon.flatMap { UIImage(systemName: $0) }
        config.imagePadding = 4
        config.contentInsets = .init(top: 4, leading: 12, bottom: 4, trailing: 12)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }

        let isDark = traitCollection.userInterfaceStyle == .dark
        if selected {
            config.baseBackgroundColor = isDark
                ? SFDesignTokens.brandAccent.withAlphaComponent(0.24)
                : UIColor(red: 0.910, green: 0.937, blue: 0.980, alpha: 1.0)
            config.baseForegroundColor = SFDesignTokens.brandAccent
            config.background.strokeColor = SFDesignTokens.brandAccent.withAlphaComponent(0.35)
            config.background.strokeWidth = 0.75
        } else if isImport {
            config.baseBackgroundColor = .clear
            config.baseForegroundColor = SFDesignTokens.brandAccent
            config.background.strokeColor = SFDesignTokens.brandAccent.withAlphaComponent(0.45)
            config.background.strokeWidth = 1
        } else {
            config.baseBackgroundColor = SFDesignTokens.surfaceElevated
            config.baseForegroundColor = .secondaryLabel
            config.background.strokeColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection)
            config.background.strokeWidth = 1
        }

        let button = LibraryFilterChipButton(configuration: config, primaryAction: UIAction { _ in onTap() })
        SFDesignTokens.applyNoPlatterHover(to: button)
        button.uninstallLibrary = ownerLibForUninstall
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.accessibilityTraits = selected ? [.button, .selected] : [.button]

        if let lib = ownerLibForUninstall {
            button.accessibilityHint = "长按或使用操作可卸载此元件库"
            button.onRequestUninstall = { [weak self] target in
                self?.confirmUninstall(target)
            }
            let menuInteraction = UIContextMenuInteraction(delegate: button)
            button.addInteraction(menuInteraction)
            button.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "卸载元件库 \(lib.name)") { [weak self] _ in
                    self?.confirmUninstall(lib)
                    return true
                }
            ]
        }
        return button
    }

    // MARK: - Uninstall Flow (lightweight inline confirmation bar, no UIAlertController)

    private var uninstallConfirmBar: UIView?

    private func confirmUninstall(_ lib: ExcalidrawMarketStore.InstalledLibrary) {
        uninstallConfirmBar?.removeFromSuperview()
        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.backgroundColor = SFDesignTokens.surfaceElevated
        bar.layer.cornerRadius = 14
        bar.layer.cornerCurve = .continuous
        bar.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(bar, color: SFDesignTokens.hairlineBorder, width: bar.layer.borderWidth)
        SFDesignTokens.applyFloatingShadow(to: bar, opacity: 0.16, radius: 12, offsetY: 4)

        let msg = UILabel()
        msg.text = "卸载「\(lib.name)」？"
        msg.font = .systemFont(ofSize: 13, weight: .medium)
        msg.textColor = .label
        msg.numberOfLines = 1
        msg.lineBreakMode = .byTruncatingMiddle

        let cancelBtn = SFDesignTokens.button()
        cancelBtn.setTitle("取消", for: .normal)
        cancelBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        cancelBtn.setTitleColor(.secondaryLabel, for: .normal)
        cancelBtn.addAction(UIAction { [weak self] _ in
            self?.uninstallConfirmBar?.removeFromSuperview()
            self?.uninstallConfirmBar = nil
        }, for: .touchUpInside)

        let delBtn = SFDesignTokens.button()
        delBtn.setTitle("卸载", for: .normal)
        delBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        delBtn.setTitleColor(.systemRed, for: .normal)
        delBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.uninstallConfirmBar?.removeFromSuperview()
            self.uninstallConfirmBar = nil
            ExcalidrawMarketStore.uninstall(id: lib.id)
            self.installedItemsCache.removeValue(forKey: lib.id)
            self.installedLibs = ExcalidrawMarketStore.loadInstalled()
            self.validateActiveMineFilter()
            if self.currentTab == .mine {
                self.rebuildFilterChips()
            }
            self.refreshVisibleData(resetScroll: false)
            self.showToast("已卸载「\(lib.name)」")
        }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [msg, UIView(), cancelBtn, delBtn])
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(row)
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: bar.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14)
        ])
        uninstallConfirmBar = bar
    }

    // MARK: - Official Market Fetch & Install

    private func fetchOfficialCatalog() {
        catalogLoaded = true
        isLoadingCatalog = true
        isCatalogOffline = false
        if currentTab == .market {
            updateMarketStatus(totalFiltered: officialLibs.count)
            collectionView.reloadData()
        }
        let mirror = mirrorSwitch.isOn
        Task { @MainActor [weak self] in
            do {
                let fetched = try await ExcalidrawMarketStore.fetchCatalog(useMirror: mirror)
                guard let self else { return }
                self.officialLibs = fetched
                self.catalogUpdatedAt = Date()
                self.isLoadingCatalog = false
                self.isCatalogOffline = false
                if self.currentTab == .market {
                    self.refreshVisibleData(resetScroll: false)
                }
            } catch {
                guard let self else { return }
                self.isLoadingCatalog = false
                self.isCatalogOffline = true
                if self.currentTab == .market {
                    self.refreshVisibleData(resetScroll: false)
                }
            }
        }
    }

    private func installState(for lib: ExcalidrawMarketStore.OfficialLibrary) -> InstallState {
        let key = lib.stableID
        if installTasks[key] != nil {
            return .installing(progress: installProgress[key] ?? nil)
        }
        if let installed = ExcalidrawMarketStore.matchedInstalled(for: lib, in: installedLibs) {
            return .installed(.init(id: installed.id, name: installed.name))
        }
        if let err = installErrors[key] {
            return .failed(err)
        }
        return .idle
    }

    private func handleMarketAction(for lib: ExcalidrawMarketStore.OfficialLibrary) {
        let key = lib.stableID
        if let installed = ExcalidrawMarketStore.matchedInstalled(for: lib, in: installedLibs) {
            // Jump straight to "我的元件" filtered to this library.
            activeMineFilter = .library(id: installed.id)
            switchTab(to: .mine)
            return
        }
        if installTasks[key] != nil {
            return
        }

        installErrors.removeValue(forKey: key)
        installProgress[key] = nil
        let mirror = mirrorSwitch.isOn

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let entry = try await ExcalidrawMarketStore.install(lib, useMirror: mirror) { progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.installTasks[key] != nil else { return }
                        self.installProgress[key] = progress
                        self.updateVisibleMarketCell(for: key, progress: progress)
                    }
                }
                guard !Task.isCancelled else { return }
                self.installTasks.removeValue(forKey: key)
                self.installProgress.removeValue(forKey: key)
                self.installedItemsCache.removeValue(forKey: entry.id)
                self.installedLibs = ExcalidrawMarketStore.loadInstalled()
                self.showToast("已安装「\(lib.name)」（\(entry.itemCount ?? 0) 项）")
                self.reloadVisibleMarketCell(for: key)
            } catch ExcalidrawMarketStore.LibraryError.cancelled {
                self.installTasks.removeValue(forKey: key)
                self.installProgress.removeValue(forKey: key)
                self.showToast("已取消安装「\(lib.name)」")
                self.reloadVisibleMarketCell(for: key)
            } catch is CancellationError {
                self.installTasks.removeValue(forKey: key)
                self.installProgress.removeValue(forKey: key)
                self.showToast("已取消安装「\(lib.name)」")
                self.reloadVisibleMarketCell(for: key)
            } catch {
                self.installTasks.removeValue(forKey: key)
                self.installProgress.removeValue(forKey: key)
                let message = error.localizedDescription
                self.installErrors[key] = message
                self.setStatus("安装「\(lib.name)」失败：\(message)", icon: "exclamationmark.triangle", tint: .systemRed)
                self.reloadVisibleMarketCell(for: key)
            }
        }
        installTasks[key] = task
        reloadVisibleMarketCell(for: key)
    }

    private func cancelInstall(for lib: ExcalidrawMarketStore.OfficialLibrary) {
        let key = lib.stableID
        installTasks[key]?.cancel()
        installTasks.removeValue(forKey: key)
        installProgress.removeValue(forKey: key)
        reloadVisibleMarketCell(for: key)
    }

    private func updateVisibleMarketCell(for stableID: String, progress: Double?) {
        guard currentTab == .market,
              let idx = displayedMarkets.firstIndex(where: { $0.stableID == stableID }),
              let cell = collectionView.cellForItem(at: IndexPath(item: idx, section: 0)) as? MarketLibraryCell else {
            return
        }
        cell.updateProgress(progress)
    }

    private func reloadVisibleMarketCell(for stableID: String) {
        guard currentTab == .market,
              let idx = displayedMarkets.firstIndex(where: { $0.stableID == stableID }),
              let cell = collectionView.cellForItem(at: IndexPath(item: idx, section: 0)) as? MarketLibraryCell else {
            return
        }
        let lib = displayedMarkets[idx]
        cell.applyInstallState(installState(for: lib))
    }

    private func previewOfficialLibrary(_ lib: ExcalidrawMarketStore.OfficialLibrary) {
        guard let url = ExcalidrawMarketStore.previewURL(for: lib.preview, useMirror: mirrorSwitch.isOn) else {
            showToast("此元件库暂无预览图")
            return
        }
        setStatus("正在加载「\(lib.name)」预览图…", icon: nil, tint: .secondaryLabel)
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let img = await ExcalidrawMarketStore.loadImage(from: url) else {
                self.setStatus("预览图加载失败，请稍后重试。", icon: "exclamationmark.triangle", tint: .systemOrange)
                return
            }
            if self.currentTab == .market {
                self.updateMarketStatus(totalFiltered: self.officialLibs.count)
            }
            let vc = UIViewController()
            vc.title = lib.name
            vc.view.backgroundColor = .clear
            let iv = UIImageView(image: img)
            iv.contentMode = .scaleAspectFit
            iv.translatesAutoresizingMaskIntoConstraints = false
            vc.view.addSubview(iv)
            NSLayoutConstraint.activate([
                iv.topAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.topAnchor, constant: 16),
                iv.bottomAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
                iv.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor, constant: 16),
                iv.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor, constant: -16)
            ])
            self.present(SFGlassPanelController(root: vc), animated: true)
        }
    }

    // MARK: - Local `.excalidrawlib` / `.json` Import

    private func presentDocumentPicker() {
        var types: [UTType] = [.json]
        if let libType = UTType(filenameExtension: "excalidrawlib") {
            types.insert(libType, at: 0)
        }
        types.append(.data)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = self
        present(picker, animated: true)
    }

    private func handleImportedURL(_ url: URL) {
        do {
            let entry = try ExcalidrawMarketStore.importLocalFile(from: url)
            installedItemsCache.removeValue(forKey: entry.id)
            installedLibs = ExcalidrawMarketStore.loadInstalled()
            let count = entry.itemCount ?? 0
            setStatus("已导入「\(entry.name)」（\(count) 项），离线可用。", icon: nil, tint: .systemGreen)
            showToast("已导入「\(entry.name)」（\(count) 项）")
            activeMineFilter = .library(id: entry.id)
            if currentTab == .mine {
                rebuildFilterChips()
                refreshVisibleData(resetScroll: true)
            } else {
                switchTab(to: .mine)
            }
        } catch {
            let message = error.localizedDescription
            setStatus("导入失败：\(message)", icon: "exclamationmark.triangle", tint: .systemRed)
            showToast("导入失败：\(message)")
        }
    }

    // MARK: - Insertion & Visual Feedback (Panel stays open)

    private func insertElement(_ entry: ElementEntry, at indexPath: IndexPath) {
        let item = entry.item
        let rendered = renderedImage(for: item, targetMax: 340, scale: 2.0)
        guard let png = rendered.pngData() else { return }
        let size = CGSize(width: max(80, rendered.size.width), height: max(80, rendered.size.height))

        selectionFeedback.selectionChanged()
        if let cell = collectionView.cellForItem(at: indexPath) as? ElementGridCell {
            cell.playInsertionFeedback()
        }

        // Keep panel open so teachers can insert multiple stencils in sequence.
        onInsertStencil?(item.name, size, png)
        onInsertVectorElement?(item.name, rendered, item.rawJSONData)
        showToast("已插入「\(item.name)」")
    }

    private func showToast(_ text: String) {
        toastHideWork?.cancel()
        toastLabel.text = "  \(text)  "
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.toastLabel.alpha = 1
        }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseIn]) {
                self?.toastLabel.alpha = 0
            }
        }
        toastHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.45, execute: work)
    }

    // MARK: - Vector Preview Rendering & Cache

    private func renderedImage(
        for item: ExcalidrawMarketStore.ParsedLibraryItem,
        targetMax: CGFloat,
        scale: CGFloat
    ) -> UIImage {
        let key = "\(item.id)@\(Int(targetMax))@\(Int(scale))" as NSString
        if let cached = renderCache.object(forKey: key) {
            return cached
        }
        let img = Self.render(item: item, targetMax: targetMax, scale: scale)
        let cost = img.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        renderCache.setObject(img, forKey: key, cost: cost)
        return img
    }

    private nonisolated static func computeBounds(for elements: [ExcalidrawMarketStore.ParsedElement]) -> CGRect {
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude

        func include(_ x: CGFloat, _ y: CGFloat) {
            guard x.isFinite, y.isFinite else { return }
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
        }

        for el in elements {
            if let pts = el.points, !pts.isEmpty {
                for p in pts where p.count >= 2 {
                    include(el.x + p[0], el.y + p[1])
                }
            } else {
                include(el.x, el.y)
                include(el.x + el.width, el.y + el.height)
            }
        }
        guard minX.isFinite, minY.isFinite, maxX > minX, maxY > minY else {
            return CGRect(x: 0, y: 0, width: 200, height: 160)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private nonisolated static func render(
        item: ExcalidrawMarketStore.ParsedLibraryItem,
        targetMax: CGFloat,
        scale: CGFloat
    ) -> UIImage {
        let raw = computeBounds(for: item.elements)
        let pad: CGFloat = 14
        let contentW = max(1, raw.width)
        let contentH = max(1, raw.height)
        let fit = min((targetMax - pad * 2) / contentW, (targetMax - pad * 2) / contentH)
        let safeFit = max(0.05, min(fit, 10.0))
        let size = CGSize(
            width: max(40, min(targetMax, contentW * safeFit + pad * 2)),
            height: max(40, min(targetMax, contentH * safeFit + pad * 2))
        )

        return SFDesignTokens.renderSRGBImage(size: size, scale: scale, opaque: false, draw: { ctx in
            let offsetX = (size.width - contentW * safeFit) * 0.5 - raw.minX * safeFit
            let offsetY = (size.height - contentH * safeFit) * 0.5 - raw.minY * safeFit
            ctx.translateBy(x: offsetX, y: offsetY)
            ctx.scaleBy(x: safeFit, y: safeFit)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            for el in item.elements {
                ctx.saveGState()
                if let opacity = el.opacity {
                    ctx.setAlpha(max(0.05, min(1.0, opacity / 100.0)))
                }
                if let angle = el.angle, abs(angle) > 0.001 {
                    let cx = el.x + el.width * 0.5
                    let cy = el.y + el.height * 0.5
                    ctx.translateBy(x: cx, y: cy)
                    ctx.rotate(by: angle)
                    ctx.translateBy(x: -cx, y: -cy)
                }

                let stroke = color(hex: el.strokeColor) ?? UIColor(red: 0.145, green: 0.220, blue: 0.361, alpha: 1.0)
                let fill = color(hex: el.backgroundColor)
                let lw = max(1.4, el.strokeWidth ?? 2.0) / max(0.35, min(1.8, safeFit))
                ctx.setStrokeColor(stroke.cgColor)
                ctx.setLineWidth(lw)
                if el.strokeStyle == "dashed" {
                    ctx.setLineDash(phase: 0, lengths: [6 / safeFit, 4 / safeFit])
                } else if el.strokeStyle == "dotted" {
                    ctx.setLineDash(phase: 0, lengths: [2 / safeFit, 4 / safeFit])
                } else {
                    ctx.setLineDash(phase: 0, lengths: [])
                }

                switch el.type {
                case "rectangle":
                    let rect = CGRect(x: el.x, y: el.y, width: el.width, height: el.height).standardized
                    if el.roundness != nil {
                        let radius = min(rect.width, rect.height) * 0.16
                        let path = UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath
                        if let fill {
                            ctx.setFillColor(fill.cgColor)
                            ctx.addPath(path)
                            ctx.fillPath()
                        }
                        ctx.addPath(path)
                        ctx.strokePath()
                    } else {
                        if let fill {
                            ctx.setFillColor(fill.cgColor)
                            ctx.fill(rect)
                        }
                        ctx.stroke(rect)
                    }

                case "ellipse":
                    let rect = CGRect(x: el.x, y: el.y, width: el.width, height: el.height).standardized
                    if let fill {
                        ctx.setFillColor(fill.cgColor)
                        ctx.fillEllipse(in: rect)
                    }
                    ctx.strokeEllipse(in: rect)

                case "diamond":
                    let rect = CGRect(x: el.x, y: el.y, width: el.width, height: el.height).standardized
                    let cx = rect.midX
                    let cy = rect.midY
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: cx, y: rect.minY))
                    ctx.addLine(to: CGPoint(x: rect.maxX, y: cy))
                    ctx.addLine(to: CGPoint(x: cx, y: rect.maxY))
                    ctx.addLine(to: CGPoint(x: rect.minX, y: cy))
                    ctx.closePath()
                    if let fill {
                        ctx.setFillColor(fill.cgColor)
                        ctx.drawPath(using: .fillStroke)
                    } else {
                        ctx.strokePath()
                    }

                case "line", "arrow", "freedraw":
                    guard let pts = el.points, pts.count >= 2, pts[0].count >= 2 else {
                        ctx.restoreGState()
                        continue
                    }
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: el.x + pts[0][0], y: el.y + pts[0][1]))
                    for p in pts.dropFirst() where p.count >= 2 {
                        ctx.addLine(to: CGPoint(x: el.x + p[0], y: el.y + p[1]))
                    }
                    ctx.strokePath()
                    if el.type == "arrow",
                       let last = pts.last, last.count >= 2,
                       pts[pts.count - 2].count >= 2 {
                        let prev = pts[pts.count - 2]
                        let end = CGPoint(x: el.x + last[0], y: el.y + last[1])
                        let start = CGPoint(x: el.x + prev[0], y: el.y + prev[1])
                        let angle = atan2(end.y - start.y, end.x - start.x)
                        let headLen = max(8, lw * 4.2)
                        let spread: CGFloat = 0.45
                        ctx.setLineDash(phase: 0, lengths: [])
                        ctx.beginPath()
                        ctx.move(to: end)
                        ctx.addLine(to: CGPoint(x: end.x - headLen * cos(angle - spread), y: end.y - headLen * sin(angle - spread)))
                        ctx.move(to: end)
                        ctx.addLine(to: CGPoint(x: end.x - headLen * cos(angle + spread), y: end.y - headLen * sin(angle + spread)))
                        ctx.strokePath()
                    }

                case "text":
                    guard let text = el.text, !text.isEmpty else { break }
                    let fontSize = max(10, el.fontSize ?? 16)
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: fontSize, weight: .regular),
                        .foregroundColor: stroke
                    ]
                    let rect = CGRect(x: el.x, y: el.y, width: max(20, el.width), height: max(fontSize * 1.4, el.height))
                    UIGraphicsPushContext(ctx)
                    (text as NSString).draw(in: rect, withAttributes: attrs)
                    UIGraphicsPopContext()

                default:
                    break
                }
                ctx.restoreGState()
            }
        }) ?? UIImage()
    }

    private nonisolated static func color(hex: String?) -> UIColor? {
        guard let raw = hex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty, raw != "transparent", raw != "none" else {
            return nil
        }
        if raw == "black" { return .black }
        if raw == "white" { return .white }
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if cleaned.count == 3, let val = UInt32(cleaned, radix: 16) {
            let r = CGFloat((val >> 8) & 0xF) / 15.0
            let g = CGFloat((val >> 4) & 0xF) / 15.0
            let b = CGFloat(val & 0xF) / 15.0
            return UIColor(red: r, green: g, blue: b, alpha: 1.0)
        }
        if cleaned.count == 6, let val = UInt32(cleaned, radix: 16) {
            let r = CGFloat((val >> 16) & 0xFF) / 255.0
            let g = CGFloat((val >> 8) & 0xFF) / 255.0
            let b = CGFloat(val & 0xFF) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: 1.0)
        }
        if cleaned.count == 8, let val = UInt32(cleaned, radix: 16) {
            let r = CGFloat((val >> 24) & 0xFF) / 255.0
            let g = CGFloat((val >> 16) & 0xFF) / 255.0
            let b = CGFloat((val >> 8) & 0xFF) / 255.0
            let a = CGFloat(val & 0xFF) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: a)
        }
        return nil
    }

    private static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .short
        return df
    }()

    /// Draws a crisp vector checkmark using CoreGraphics (no uninventoried SF Symbol dependency).
    fileprivate static func makeVectorCheckmark(size: CGFloat = 13, color: UIColor = .white) -> UIImage {
        let rendered = SFDesignTokens.renderSRGBImage(size: CGSize(width: size, height: size), scale: 2.0, opaque: false) { cg in
            cg.setStrokeColor(color.cgColor)
            cg.setLineWidth(2.0)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.beginPath()
            cg.move(to: CGPoint(x: size * 0.16, y: size * 0.54))
            cg.addLine(to: CGPoint(x: size * 0.41, y: size * 0.78))
            cg.addLine(to: CGPoint(x: size * 0.85, y: size * 0.24))
            cg.strokePath()
        }
        return (rendered ?? UIImage()).withRenderingMode(.alwaysOriginal)
    }
}

// MARK: - UICollectionViewDataSource & UICollectionViewDelegate

extension ExcalidrawLibraryViewController: UICollectionViewDataSource, UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        currentTab == .market ? displayedMarkets.count : displayedElements.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if currentTab == .market {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: MarketLibraryCell.reuseID, for: indexPath) as! MarketLibraryCell
            let lib = displayedMarkets[indexPath.item]
            let previewURL = ExcalidrawMarketStore.previewURL(for: lib.preview, useMirror: mirrorSwitch.isOn)
            cell.configure(
                library: lib,
                previewURL: previewURL,
                state: installState(for: lib),
                onAction: { [weak self] in self?.handleMarketAction(for: lib) },
                onCancel: { [weak self] in self?.cancelInstall(for: lib) },
                onPreview: { [weak self] in self?.previewOfficialLibrary(lib) }
            )
            return cell
        }

        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ElementGridCell.reuseID, for: indexPath) as! ElementGridCell
        let entry = displayedElements[indexPath.item]
        let preview = renderedImage(for: entry.item, targetMax: 160, scale: 2.0)
        cell.configure(
            name: entry.item.name,
            preview: preview,
            sourceBadge: (currentTab == .mine && activeMineFilter == .all && !entry.isBuiltIn) ? entry.ownerLibraryName : nil
        )
        if let ownerID = entry.ownerLibraryID,
           let lib = installedLibs.first(where: { $0.id == ownerID }) {
            cell.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "卸载所属元件库 \(lib.name)") { [weak self] _ in
                    self?.confirmUninstall(lib)
                    return true
                }
            ]
        } else {
            cell.accessibilityCustomActions = nil
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if currentTab == .market {
            let lib = displayedMarkets[indexPath.item]
            previewOfficialLibrary(lib)
            return
        }
        let entry = displayedElements[indexPath.item]
        insertElement(entry, at: indexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard currentTab != .market, indexPath.item < displayedElements.count else { return nil }
        let entry = displayedElements[indexPath.item]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var actions: [UIMenuElement] = [
                UIAction(title: "插入画布", image: UIImage(systemName: "plus")) { [weak self] _ in
                    self?.insertElement(entry, at: indexPath)
                }
            ]
            if let ownerID = entry.ownerLibraryID,
               let lib = self.installedLibs.first(where: { $0.id == ownerID }) {
                actions.append(
                    UIAction(title: "卸载「\(lib.name)」", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        self?.confirmUninstall(lib)
                    }
                )
            }
            return UIMenu(title: entry.item.name, children: actions)
        }
    }
}

// MARK: - UICollectionViewDragDelegate (B6a Image + B6b Vector JSON)

extension ExcalidrawLibraryViewController: UICollectionViewDragDelegate {
    func collectionView(_ collectionView: UICollectionView, dragSessionWillBegin session: UIDragSession) {
        (parent as? StickerAndAssetHubViewController)?.track(session)
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: UIDragSession) {
        (parent as? StickerAndAssetHubViewController)?.track(nil)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard currentTab != .market, indexPath.item < displayedElements.count else { return [] }
        let entry = displayedElements[indexPath.item]
        let item = entry.item
        let rendered = renderedImage(for: item, targetMax: 340, scale: 2.0)

        let provider = NSItemProvider(object: rendered)
        provider.suggestedName = "\(item.name).png"
        let vectorData = item.rawJSONData
        provider.registerDataRepresentation(forTypeIdentifier: UTType.json.identifier, visibility: .ownProcess) { completion in
            completion(vectorData, nil)
            return nil
        }

        let dragItem = UIDragItem(itemProvider: provider)
        dragItem.localObject = DraggedStencilPayload(name: item.name, image: rendered, vectorData: vectorData)
        return [dragItem]
    }
}

// MARK: - UIDocumentPickerDelegate

extension ExcalidrawLibraryViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        handleImportedURL(url)
    }
}

// MARK: - Filter Chip Button with Context Menu

private final class LibraryFilterChipButton: UIButton {
    var uninstallLibrary: ExcalidrawMarketStore.InstalledLibrary?
    var onRequestUninstall: ((ExcalidrawMarketStore.InstalledLibrary) -> Void)?

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let lib = uninstallLibrary else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(title: lib.name, children: [
                UIAction(title: "卸载「\(lib.name)」", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.onRequestUninstall?(lib)
                }
            ])
        }
    }
}

// MARK: - Element Grid Cell

private final class ElementGridCell: UICollectionViewCell {
    static let reuseID = "ExcalidrawElementGridCell"

    private let previewBox = UIView()
    private let gridLayer = CAShapeLayer()
    private let previewView = UIImageView()
    private let nameLabel = UILabel()
    private let sourceLabel = UILabel()
    private let highlightOverlay = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = SFDesignTokens.surfaceElevated
        contentView.layer.cornerRadius = 14
        contentView.layer.cornerCurve = .continuous
        contentView.layer.borderWidth = 1
        contentView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        contentView.layer.shadowColor = UIColor.black.cgColor
        contentView.layer.shadowOpacity = 0.04
        contentView.layer.shadowRadius = 4
        contentView.layer.shadowOffset = CGSize(width: 0, height: 1.5)

        highlightOverlay.backgroundColor = SFDesignTokens.selectionFill
        highlightOverlay.alpha = 0
        highlightOverlay.layer.cornerRadius = 14
        highlightOverlay.layer.cornerCurve = .continuous
        highlightOverlay.isUserInteractionEnabled = false
        highlightOverlay.translatesAutoresizingMaskIntoConstraints = false

        previewBox.clipsToBounds = true
        previewBox.layer.cornerRadius = 10
        previewBox.layer.cornerCurve = .continuous
        previewBox.layer.borderWidth = 0.5
        previewBox.translatesAutoresizingMaskIntoConstraints = false

        gridLayer.fillColor = UIColor.clear.cgColor
        gridLayer.lineWidth = 0.5
        previewBox.layer.addSublayer(gridLayer)

        previewView.contentMode = .scaleAspectFit
        previewView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        previewView.setContentHuggingPriority(.defaultLow, for: .vertical)
        previewView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewBox.addSubview(previewView)

        nameLabel.font = .systemFont(ofSize: 13, weight: .medium)
        nameLabel.textColor = .label
        nameLabel.textAlignment = .center
        nameLabel.numberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        sourceLabel.font = .systemFont(ofSize: 10, weight: .regular)
        sourceLabel.textColor = .secondaryLabel
        sourceLabel.textAlignment = .center
        sourceLabel.numberOfLines = 1
        sourceLabel.translatesAutoresizingMaskIntoConstraints = false

        let textStack = UIStackView(arrangedSubviews: [nameLabel, sourceLabel])
        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.alignment = .fill
        textStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(highlightOverlay)
        contentView.addSubview(previewBox)
        contentView.addSubview(textStack)

        NSLayoutConstraint.activate([
            highlightOverlay.topAnchor.constraint(equalTo: contentView.topAnchor),
            highlightOverlay.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            highlightOverlay.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            highlightOverlay.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            previewBox.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            previewBox.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            previewBox.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            previewBox.heightAnchor.constraint(equalTo: previewBox.widthAnchor),

            previewView.topAnchor.constraint(equalTo: previewBox.topAnchor, constant: 12),
            previewView.bottomAnchor.constraint(equalTo: previewBox.bottomAnchor, constant: -12),
            previewView.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor, constant: 12),
            previewView.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor, constant: -12),

            textStack.topAnchor.constraint(greaterThanOrEqualTo: previewBox.bottomAnchor, constant: 4),
            textStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            textStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -7)
        ])

        updateColors()
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = "轻点或拖拽插入图形到画布"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    private func updateColors() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        contentView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        previewBox.backgroundColor = isDark
            ? UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1.0)
            : UIColor(red: 0.98, green: 0.984, blue: 0.976, alpha: 1.0)
        previewBox.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        gridLayer.strokeColor = (isDark ? UIColor.white : UIColor(red: 0.847, green: 0.867, blue: 0.886, alpha: 1.0))
            .withAlphaComponent(isDark ? 0.08 : 0.45).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = previewBox.bounds
        let path = UIBezierPath()
        let step: CGFloat = 12
        var x: CGFloat = step
        while x < b.width {
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: b.height))
            x += step
        }
        var y: CGFloat = step
        while y < b.height {
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: b.width, y: y))
            y += step
        }
        gridLayer.path = path.cgPath
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        previewView.image = nil
        sourceLabel.isHidden = true
        highlightOverlay.alpha = 0
        contentView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        contentView.transform = .identity
    }

    func configure(name: String, preview: UIImage, sourceBadge: String?) {
        previewView.image = preview
        nameLabel.text = name
        if let sourceBadge, !sourceBadge.isEmpty {
            sourceLabel.text = sourceBadge
            sourceLabel.isHidden = false
            accessibilityLabel = "\(name)，来自\(sourceBadge)"
        } else {
            sourceLabel.text = nil
            sourceLabel.isHidden = true
            accessibilityLabel = name
        }
    }

    func playInsertionFeedback() {
        contentView.layer.borderColor = SFDesignTokens.brandAccent.cgColor
        contentView.layer.borderWidth = 1.5
        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut]) {
            self.highlightOverlay.alpha = 1
            self.contentView.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
        } completion: { _ in
            UIView.animate(withDuration: 0.28, delay: 0.08, usingSpringWithDamping: 0.72, initialSpringVelocity: 0.2) {
                self.contentView.transform = .identity
                self.highlightOverlay.alpha = 0
            } completion: { _ in
                self.contentView.layer.borderWidth = 1
                self.contentView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: self.traitCollection).cgColor
            }
        }
    }
}

// MARK: - Official Market Library Cell

private final class MarketLibraryCell: UICollectionViewCell {
    static let reuseID = "ExcalidrawMarketLibraryCell"

    private let thumbContainer = UIView()
    private let thumbView = UIImageView()
    private let thumbPlaceholder = UIImageView()
    private let titleLabel = UILabel()
    private let descLabel = UILabel()
    private let statusCapsule = SFDesignTokens.button()
    private let cancelBtn = SFDesignTokens.button()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let spinner = UIActivityIndicatorView(style: .medium)

    private var currentImageURL: URL?
    private var imageTask: Task<Void, Never>?
    private var onAction: (() -> Void)?
    private var onCancel: (() -> Void)?
    private var onPreview: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        SFDesignTokens.styleContentSurface(contentView)
        contentView.layer.borderWidth = 1
        SFDesignTokens.setBorder(contentView, color: SFDesignTokens.hairlineBorder.withAlphaComponent(0.28), width: contentView.layer.borderWidth)

        thumbContainer.backgroundColor = SFDesignTokens.subtleFill.withAlphaComponent(0.6)
        thumbContainer.layer.cornerRadius = 12
        thumbContainer.layer.cornerCurve = .continuous
        thumbContainer.clipsToBounds = true
        thumbContainer.translatesAutoresizingMaskIntoConstraints = false

        let tap = UITapGestureRecognizer(target: self, action: #selector(handlePreviewTap))
        thumbContainer.addGestureRecognizer(tap)
        thumbContainer.isUserInteractionEnabled = true

        thumbPlaceholder.image = UIImage(systemName: "photo")
        thumbPlaceholder.tintColor = .tertiaryLabel
        thumbPlaceholder.contentMode = .scaleAspectFit
        thumbPlaceholder.translatesAutoresizingMaskIntoConstraints = false

        thumbView.contentMode = .scaleAspectFit
        thumbView.translatesAutoresizingMaskIntoConstraints = false

        thumbContainer.addSubview(thumbPlaceholder)
        thumbContainer.addSubview(thumbView)

        titleLabel.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 1

        descLabel.font = .preferredFont(forTextStyle: .footnote)
        descLabel.adjustsFontForContentSizeCategory = true
        descLabel.textColor = .secondaryLabel
        descLabel.numberOfLines = 2

        statusCapsule.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        statusCapsule.addAction(UIAction { [weak self] _ in self?.onAction?() }, for: .touchUpInside)

        var cancelCfg = UIButton.Configuration.gray()
        cancelCfg.cornerStyle = .capsule
        cancelCfg.image = UIImage(systemName: "xmark")
        cancelCfg.baseForegroundColor = .secondaryLabel
        cancelBtn.configuration = cancelCfg
        cancelBtn.accessibilityLabel = "取消安装"
        cancelBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        cancelBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        cancelBtn.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
        cancelBtn.isHidden = true

        spinner.hidesWhenStopped = true
        spinner.color = SFDesignTokens.brandText

        progressBar.trackTintColor = SFDesignTokens.subtleFill
        progressBar.progressTintColor = SFDesignTokens.brandAccent
        progressBar.layer.cornerRadius = 2
        progressBar.clipsToBounds = true
        progressBar.isHidden = true
        progressBar.heightAnchor.constraint(equalToConstant: 4).isActive = true

        let actionRow = UIStackView(arrangedSubviews: [statusCapsule, spinner, UIView(), cancelBtn])
        actionRow.axis = .horizontal
        actionRow.alignment = .center
        actionRow.spacing = 6

        let stack = UIStackView(arrangedSubviews: [thumbContainer, titleLabel, descLabel, progressBar, actionRow])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),

            thumbContainer.heightAnchor.constraint(equalToConstant: 88),

            thumbPlaceholder.centerXAnchor.constraint(equalTo: thumbContainer.centerXAnchor),
            thumbPlaceholder.centerYAnchor.constraint(equalTo: thumbContainer.centerYAnchor),
            thumbPlaceholder.widthAnchor.constraint(equalToConstant: 26),
            thumbPlaceholder.heightAnchor.constraint(equalToConstant: 26),

            thumbView.topAnchor.constraint(equalTo: thumbContainer.topAnchor, constant: 4),
            thumbView.bottomAnchor.constraint(equalTo: thumbContainer.bottomAnchor, constant: -4),
            thumbView.leadingAnchor.constraint(equalTo: thumbContainer.leadingAnchor, constant: 4),
            thumbView.trailingAnchor.constraint(equalTo: thumbContainer.trailingAnchor, constant: -4)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        currentImageURL = nil
        thumbView.image = nil
        thumbPlaceholder.isHidden = false
        progressBar.isHidden = true
        spinner.stopAnimating()
        cancelBtn.isHidden = true
        onAction = nil
        onCancel = nil
        onPreview = nil
    }

    @objc private func handlePreviewTap() {
        onPreview?()
    }

    func configure(
        library: ExcalidrawMarketStore.OfficialLibrary,
        previewURL: URL?,
        state: ExcalidrawLibraryViewController.InstallState,
        onAction: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onPreview: @escaping () -> Void
    ) {
        self.onAction = onAction
        self.onCancel = onCancel
        self.onPreview = onPreview

        titleLabel.text = library.name
        descLabel.text = library.description.isEmpty ? "Excalidraw 官方社区元件库" : library.description
        cancelBtn.accessibilityLabel = "取消安装 \(library.name)"

        applyInstallState(state)
        loadThumbnail(from: previewURL)
    }

    func applyInstallState(_ state: ExcalidrawLibraryViewController.InstallState) {
        switch state {
        case .idle:
            var cfg = UIButton.Configuration.filled()
            cfg.cornerStyle = .capsule
            cfg.title = "安装"
            cfg.image = UIImage(systemName: "square.and.arrow.down")
            cfg.imagePadding = 5
            cfg.baseBackgroundColor = SFDesignTokens.actionFill
            cfg.baseForegroundColor = SFDesignTokens.onActionFill
            cfg.buttonSize = .small
            statusCapsule.configuration = cfg
            statusCapsule.isEnabled = true
            statusCapsule.accessibilityLabel = "安装 \(titleLabel.text ?? "")"
            progressBar.isHidden = true
            spinner.stopAnimating()
            cancelBtn.isHidden = true

        case .installing(let progress):
            var cfg = UIButton.Configuration.tinted()
            cfg.cornerStyle = .capsule
            cfg.title = "安装中"
            cfg.baseBackgroundColor = SFDesignTokens.selectionFill
            cfg.baseForegroundColor = SFDesignTokens.brandText
            cfg.buttonSize = .small
            statusCapsule.configuration = cfg
            statusCapsule.isEnabled = false
            statusCapsule.accessibilityLabel = "正在安装 \(titleLabel.text ?? "")"
            cancelBtn.isHidden = false
            updateProgress(progress)

        case .installed:
            var cfg = UIButton.Configuration.tinted()
            cfg.cornerStyle = .capsule
            cfg.title = "已安装"
            cfg.image = ExcalidrawLibraryViewController.makeVectorCheckmark(size: 13, color: .systemGreen)
            cfg.imagePadding = 5
            cfg.baseBackgroundColor = UIColor.systemGreen.withAlphaComponent(0.16)
            cfg.baseForegroundColor = .systemGreen
            cfg.buttonSize = .small
            statusCapsule.configuration = cfg
            statusCapsule.isEnabled = true
            statusCapsule.accessibilityLabel = "已安装 \(titleLabel.text ?? "")，轻点查看"
            progressBar.isHidden = true
            spinner.stopAnimating()
            cancelBtn.isHidden = true

        case .failed(let message):
            var cfg = UIButton.Configuration.tinted()
            cfg.cornerStyle = .capsule
            cfg.title = "重试"
            cfg.image = UIImage(systemName: "exclamationmark.triangle")
            cfg.imagePadding = 5
            cfg.baseBackgroundColor = UIColor.systemRed.withAlphaComponent(0.14)
            cfg.baseForegroundColor = .systemRed
            cfg.buttonSize = .small
            statusCapsule.configuration = cfg
            statusCapsule.isEnabled = true
            statusCapsule.accessibilityLabel = "安装失败：\(message)，轻点重试"
            progressBar.isHidden = true
            spinner.stopAnimating()
            cancelBtn.isHidden = true
        }
    }

    func updateProgress(_ progress: Double?) {
        if let p = progress {
            spinner.stopAnimating()
            progressBar.isHidden = false
            progressBar.setProgress(Float(max(0.02, min(1.0, p))), animated: true)
            var cfg = statusCapsule.configuration ?? .tinted()
            cfg.title = "安装中 \(Int(round(p * 100)))%"
            statusCapsule.configuration = cfg
        } else {
            progressBar.isHidden = true
            spinner.startAnimating()
            var cfg = statusCapsule.configuration ?? .tinted()
            cfg.title = "安装中"
            statusCapsule.configuration = cfg
        }
    }

    private func loadThumbnail(from url: URL?) {
        imageTask?.cancel()
        imageTask = nil
        currentImageURL = url

        guard let url else {
            thumbView.image = nil
            thumbPlaceholder.isHidden = false
            return
        }

        if let cached = ExcalidrawMarketStore.cachedImage(for: url) {
            thumbView.image = cached
            thumbPlaceholder.isHidden = true
            return
        }

        thumbView.image = nil
        thumbPlaceholder.isHidden = false
        imageTask = Task { @MainActor [weak self] in
            let loaded = await ExcalidrawMarketStore.loadImage(from: url)
            guard let self, !Task.isCancelled, self.currentImageURL == url else { return }
            if let loaded {
                self.thumbView.image = loaded
                self.thumbPlaceholder.isHidden = true
            }
        }
    }
}

extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight]
        ])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
