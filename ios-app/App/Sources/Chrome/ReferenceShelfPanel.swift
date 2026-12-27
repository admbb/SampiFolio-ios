import UIKit
import WebKit
import SFModel
import SFStorage
import SFUIKitDesign

/// Multi-section Reference Shelf (`overview`, `allPages`, `allFormulaCards`, `allGeoCards`, `allOtherCards`)
/// using a single `UICollectionViewCompositionalLayout`, real page thumbnails, engine page reordering,
/// KaTeX formula thumbnails, and card reuse/focus/delete actions (V15 §23).
final class ReferenceShelfViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate, WKNavigationDelegate {
    enum ViewState: Equatable {
        case overview
        case allPages
        case allFormulaCards
        case allGeoCards
        case allOtherCards
    }

    private enum SectionKind: Int {
        case imports = 0
        case pages = 1
        case formulaCards = 2
        case geoCards = 3
        case otherCards = 4
    }

    private struct FormulaThumbKey: Hashable {
        let latex: String
        let isDark: Bool
    }

    private static let importReuseID = "ref.import"
    private static let pageReuseID = "ref.page"
    private static let cardReuseID = "ref.card"
    private static let emptyReuseID = "ref.empty"
    private static let headerReuseID = "ref.header"

    var isEmbedded = false
    var notebookId: String = "default"
    var pageCount: Int = 1
    var currentPageIndex: Int = 0
    var pageIDs: [String] = []
    var hasPDF: Bool = false
    var bookmarkedPages: Set<Int> = []
    var currentCards: [OverlayCard] = []
    var blobStore: SFMediaBlobStore?
    private var contentRevision = UUID()
    var thumbnailProvider: ((Int, CGSize, @escaping (UIImage?) -> Void) -> Void)?

    var onJumpToPage: ((Int) -> Void)?
    var onAddPage: (() -> Void)?
    var onDuplicatePage: ((Int) -> Void)?
    var onDeletePage: ((Int) -> Void)?
    var onMovePage: ((Int, Int) -> Bool)?
    var onDuplicateCard: ((Int) -> Void)?
    var onFocusCard: ((Int) -> Void)?
    var onDeleteCard: ((Int) -> Void)?
    var onImportPDF: (() -> Void)?
    var onImportImage: (() -> Void)?
    var onImportGgb: (() -> Void)?

    private(set) var viewState: ViewState = .overview
    private var collectionView: UICollectionView!
    private var isDraggingPage = false
    private struct PageDrag {
        let revision: UUID
        let index: Int
    }
    private var hasCenteredInitialPage = false
    private var pendingCenterPage: Int?
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    // Single reusable offscreen WKWebView for serial formula card KaTeX thumbnails (alpha MUST be 1.0!).
    private var formulaWebView: WKWebView?
    private var formulaWebReady = false
    private var formulaThumbQueue: [FormulaThumbKey] = []
    private var renderingFormula: FormulaThumbKey?
    private let formulaThumbCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    var collectionViewForTesting: UICollectionView { collectionView }

    deinit {
        formulaWebView?.stopLoading()
        formulaWebView?.navigationDelegate = nil
        formulaWebView?.removeFromSuperview()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "资料预览"
        preferredContentSize = CGSize(width: 360, height: 570)
        view.backgroundColor = .clear
        view.clipsToBounds = true
        installFormulaThumbWebView()

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.register(RefImportCell.self, forCellWithReuseIdentifier: Self.importReuseID)
        collectionView.register(RefPageCell.self, forCellWithReuseIdentifier: Self.pageReuseID)
        collectionView.register(RefCardCell.self, forCellWithReuseIdentifier: Self.cardReuseID)
        collectionView.register(RefEmptyCell.self, forCellWithReuseIdentifier: Self.emptyReuseID)
        collectionView.register(RefSectionHeaderView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: Self.headerReuseID)

        if !isEmbedded && !(parent is SFGlassPanelController) {
            let glass = SFGlassMaterialView(shape: .rounded(SFDesignTokens.cornerPanel), fallbackColor: SFDesignTokens.formBackground, showsFallbackBorder: false)
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.isUserInteractionEnabled = false
            view.addSubview(glass)

            let titleLabel = UILabel()
            titleLabel.text = "资料预览"
            titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
            titleLabel.textColor = .label
            titleLabel.accessibilityTraits = .header
            titleLabel.translatesAutoresizingMaskIntoConstraints = false

            let closeBtn = makeCloseButton()
            closeBtn.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)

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

                closeBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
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
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !hasCenteredInitialPage {
            hasCenteredInitialPage = true
            scrollCurrentPageIntoView(animated: false)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) != false, isViewLoaded {
            collectionView.reloadData()
        }
    }

    private func installFormulaThumbWebView() {
        guard formulaWebView == nil,
              let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") else { return }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: CGRect(x: -4000, y: -4000, width: 200, height: 112), configuration: cfg)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.scrollView.isScrollEnabled = false
        wv.isUserInteractionEnabled = false
        wv.alpha = 1.0
        wv.navigationDelegate = self
        view.insertSubview(wv, at: 0)
        formulaWebView = wv
        wv.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === formulaWebView else { return }
        formulaWebReady = true
        webView.evaluateJavaScript("document.body.classList.add('preview');", completionHandler: nil)
        drainFormulaThumbQueue()
    }

    private func enqueueFormulaThumb(_ key: FormulaThumbKey) {
        guard renderingFormula != key, formulaThumbCache.object(forKey: formulaToken(for: key) as NSString) == nil else { return }
        installFormulaThumbWebView()
        if !formulaThumbQueue.contains(key) {
            formulaThumbQueue.append(key)
        }
        drainFormulaThumbQueue()
    }

    private func drainFormulaThumbQueue() {
        guard formulaWebReady, renderingFormula == nil, !formulaThumbQueue.isEmpty, let wv = formulaWebView else { return }
        let key = formulaThumbQueue.removeFirst()
        guard formulaThumbCache.object(forKey: formulaToken(for: key) as NSString) == nil else {
            drainFormulaThumbQueue()
            return
        }
        let color = key.isDark ? "#f1f5f9" : "#0f172a"
        let sanitized = SFLatexSanitizer.sanitize(key.latex)
        renderingFormula = key
        let script = """
        if (typeof window.__sfRenderKaTeX === 'function') {
          return await window.__sfRenderKaTeX(latex, 20, color, true, false);
        }
        return null;
        """
        wv.callAsyncJavaScript(script, arguments: ["latex": sanitized, "color": color], in: nil, in: .page) { [weak self, weak wv] result in
            guard let self, let wv, self.formulaWebView === wv else { return }
            guard case .success(let value) = result, value is [String: Any] else {
                self.renderingFormula = nil
                self.drainFormulaThumbQueue()
                return
            }
            let snapCfg = WKSnapshotConfiguration()
            snapCfg.rect = CGRect(origin: .zero, size: wv.bounds.size)
            snapCfg.afterScreenUpdates = true
            wv.takeSnapshot(with: snapCfg) { [weak self, weak wv] img, _ in
                guard let self, let wv, self.formulaWebView === wv else { return }
                if let img, let cg = img.cgImage {
                    self.formulaThumbCache.setObject(img, forKey: self.formulaToken(for: key) as NSString,
                                                     cost: cg.bytesPerRow * cg.height)
                    let token = self.formulaToken(for: key)
                    for case let cell as RefCardCell in self.collectionView.visibleCells where cell.requestToken == token {
                        cell.setFormulaThumbnail(img)
                    }
                }
                self.renderingFormula = nil
                self.drainFormulaThumbQueue()
            }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === formulaWebView else { return }
        formulaWebReady = false
        renderingFormula = nil
        formulaThumbQueue.removeAll()
        webView.navigationDelegate = nil
        webView.removeFromSuperview()
        formulaWebView = nil
        // Keep the text fallback until the next cell request creates a new process.
    }

    private func formulaToken(for key: FormulaThumbKey) -> String {
        "formula|\(key.isDark ? "d" : "l")|\(key.latex)"
    }

    func setViewState(_ next: ViewState, animated: Bool = true) {
        guard viewState != next else { return }
        viewState = next
        let update = {
            self.collectionView.setCollectionViewLayout(self.makeLayout(), animated: false)
            self.collectionView.reloadData()
            self.collectionView.layoutIfNeeded()
        }
        if animated && !UIAccessibility.isReduceMotionEnabled && view.window != nil {
            UIView.transition(with: collectionView, duration: 0.22, options: [.transitionCrossDissolve, .allowUserInteraction], animations: update)
        } else {
            update()
        }
        if next == .overview {
            scrollCurrentPageIntoView(animated: false)
        }
    }

    func updateContent(
        pageCount: Int,
        currentPageIndex: Int,
        pageIDs: [String]? = nil,
        bookmarkedPages: Set<Int>,
        cards: [OverlayCard],
        centerCurrentPage: Bool = false
    ) {
        self.pageCount = max(1, pageCount)
        self.currentPageIndex = max(0, min(self.pageCount - 1, currentPageIndex))
        if let pageIDs { self.pageIDs = pageIDs }
        self.bookmarkedPages = bookmarkedPages
        self.currentCards = cards
        contentRevision = UUID()
        formulaThumbQueue.removeAll()
        if viewState == .allFormulaCards && indexedCards(for: .formulaCards).isEmpty {
            viewState = .overview
        } else if viewState == .allGeoCards && indexedCards(for: .geoCards).isEmpty {
            viewState = .overview
        } else if viewState == .allOtherCards && indexedCards(for: .otherCards).isEmpty {
            viewState = .overview
        }
        if isViewLoaded {
            collectionView.setCollectionViewLayout(makeLayout(), animated: false)
            collectionView.reloadData()
            if centerCurrentPage {
                if isDraggingPage {
                    pendingCenterPage = self.currentPageIndex
                } else {
                    scrollCurrentPageIntoView(animated: true)
                }
            }
        }
    }

    private func scrollCurrentPageIntoView(animated: Bool) {
        guard viewState == .overview || viewState == .allPages else { return }
        let section = activeSections().firstIndex(of: .pages) ?? return_zero()
        guard section < collectionView.numberOfSections,
              currentPageIndex < collectionView.numberOfItems(inSection: section) else { return }
        let path = IndexPath(item: currentPageIndex, section: section)
        let position: UICollectionView.ScrollPosition = viewState == .overview ? .centeredHorizontally : .centeredVertically
        collectionView.scrollToItem(at: path, at: position, animated: animated)
    }

    private func return_zero() -> Int { 0 }

    private func indexedCards(for section: SectionKind) -> [(originalIndex: Int, card: OverlayCard)] {
        var result: [(originalIndex: Int, card: OverlayCard)] = []
        for (idx, card) in currentCards.enumerated() {
            switch (section, card) {
            case (.formulaCards, .formula):
                result.append((idx, card))
            case (.geoCards, .geogebra):
                result.append((idx, card))
            case (.otherCards, .image), (.otherCards, .graph), (.otherCards, .text), (.otherCards, .tape):
                result.append((idx, card))
            default:
                break
            }
        }
        return result
    }

    private func activeSections() -> [SectionKind] {
        switch viewState {
        case .overview:
            var list: [SectionKind] = [.imports, .pages, .formulaCards, .geoCards]
            if !indexedCards(for: .otherCards).isEmpty {
                list.append(.otherCards)
            }
            return list
        case .allPages:
            return [.pages]
        case .allFormulaCards:
            return [.formulaCards]
        case .allGeoCards:
            return [.geoCards]
        case .allOtherCards:
            return [.otherCards]
        }
    }

    private func makeCloseButton() -> UIButton {
        SFDesignTokens.makeGlassCircleHeaderButton(symbol: "xmark", accessibilityLabel: "关闭资料预览")
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIdx, _ in
            guard let self else { return nil }
            let sections = self.activeSections()
            guard sections.indices.contains(sectionIdx) else { return nil }
            switch sections[sectionIdx] {
            case .imports:
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0 / 3.0), heightDimension: .absolute(68))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(68))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: 3)
                group.interItemSpacing = .fixed(8)
                let section = NSCollectionLayoutSection(group: group)
                section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 8, trailing: 10)
                return section

            case .pages:
                if self.viewState == .overview {
                    let itemSize = NSCollectionLayoutSize(widthDimension: .absolute(90), heightDimension: .absolute(152))
                    let item = NSCollectionLayoutItem(layoutSize: itemSize)
                    let groupSize = NSCollectionLayoutSize(widthDimension: .absolute(90), heightDimension: .absolute(152))
                    let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
                    let section = NSCollectionLayoutSection(group: group)
                    section.orthogonalScrollingBehavior = .continuous
                    section.interGroupSpacing = 8
                    section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 8, trailing: 10)
                    let header = NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(34)),
                        elementKind: UICollectionView.elementKindSectionHeader,
                        alignment: .top
                    )
                    section.boundarySupplementaryItems = [header]
                    return section
                } else {
                    let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0 / 3.0), heightDimension: .absolute(178))
                    let item = NSCollectionLayoutItem(layoutSize: itemSize)
                    let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(178))
                    let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: 3)
                    group.interItemSpacing = .fixed(8)
                    let section = NSCollectionLayoutSection(group: group)
                    section.interGroupSpacing = 8
                    section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 12, trailing: 10)
                    let header = NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(34)),
                        elementKind: UICollectionView.elementKindSectionHeader,
                        alignment: .top
                    )
                    section.boundarySupplementaryItems = [header]
                    return section
                }

            case .formulaCards, .geoCards, .otherCards:
                let items = self.indexedCards(for: sections[sectionIdx])
                if items.isEmpty {
                    let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(56))
                    let item = NSCollectionLayoutItem(layoutSize: itemSize)
                    let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(56))
                    let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
                    let section = NSCollectionLayoutSection(group: group)
                    section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 12, trailing: 10)
                    let header = NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(34)),
                        elementKind: UICollectionView.elementKindSectionHeader,
                        alignment: .top
                    )
                    section.boundarySupplementaryItems = [header]
                    return section
                } else if self.viewState == .overview {
                    let itemSize = NSCollectionLayoutSize(widthDimension: .absolute(142), heightDimension: .absolute(128))
                    let item = NSCollectionLayoutItem(layoutSize: itemSize)
                    let groupSize = NSCollectionLayoutSize(widthDimension: .absolute(142), heightDimension: .absolute(128))
                    let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
                    let section = NSCollectionLayoutSection(group: group)
                    section.orthogonalScrollingBehavior = .continuous
                    section.interGroupSpacing = 8
                    section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 12, trailing: 10)
                    let header = NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(34)),
                        elementKind: UICollectionView.elementKindSectionHeader,
                        alignment: .top
                    )
                    section.boundarySupplementaryItems = [header]
                    return section
                } else {
                    let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(0.5), heightDimension: .absolute(128))
                    let item = NSCollectionLayoutItem(layoutSize: itemSize)
                    let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(128))
                    let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, repeatingSubitem: item, count: 2)
                    group.interItemSpacing = .fixed(8)
                    let section = NSCollectionLayoutSection(group: group)
                    section.interGroupSpacing = 8
                    section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 12, trailing: 10)
                    let header = NSCollectionLayoutBoundarySupplementaryItem(
                        layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(34)),
                        elementKind: UICollectionView.elementKindSectionHeader,
                        alignment: .top
                    )
                    section.boundarySupplementaryItems = [header]
                    return section
                }
            }
        }
    }

    // MARK: - DataSource

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        activeSections().count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        let sections = activeSections()
        guard sections.indices.contains(section) else { return 0 }
        let kind = sections[section]
        switch kind {
        case .imports: return 3
        case .pages: return max(1, pageCount)
        case .formulaCards, .geoCards, .otherCards: return max(1, indexedCards(for: kind).count)
        }
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: Self.headerReuseID, for: indexPath) as! RefSectionHeaderView
        let sections = activeSections()
        guard sections.indices.contains(indexPath.section) else {
            header.configure(title: "", primaryTitle: nil, primaryAction: nil, secondaryTitle: nil, secondaryAction: nil)
            return header
        }
        let secKind = sections[indexPath.section]
        switch secKind {
        case .imports:
            header.configure(title: "", primaryTitle: nil, primaryAction: nil, secondaryTitle: nil, secondaryAction: nil)
        case .pages:
            let title = viewState == .allPages ? "全部页面 · 共 \(pageCount) 页" : "笔记页面 · 共 \(pageCount) 页"
            let toggleTitle = viewState == .allPages ? "收起" : "全部"
            header.configure(
                title: title,
                primaryTitle: "+ 新建",
                primaryAction: { [weak self] in self?.onAddPage?() },
                secondaryTitle: toggleTitle,
                secondaryAction: { [weak self] in
                    guard let self else { return }
                    self.setViewState(self.viewState == .allPages ? .overview : .allPages)
                }
            )
        case .formulaCards, .geoCards, .otherCards:
            let items = indexedCards(for: secKind)
            let baseTitle: String
            let expandedTitle: String
            let expandedState: ViewState
            switch secKind {
            case .formulaCards:
                baseTitle = "公式卡片"
                expandedTitle = "全部公式卡片"
                expandedState = .allFormulaCards
            case .geoCards:
                baseTitle = "几何卡片"
                expandedTitle = "全部几何卡片"
                expandedState = .allGeoCards
            default:
                baseTitle = "其他卡片"
                expandedTitle = "全部其他卡片"
                expandedState = .allOtherCards
            }
            if viewState == expandedState {
                header.configure(
                    title: "\(expandedTitle) · 共 \(items.count) 张",
                    primaryTitle: nil,
                    primaryAction: nil,
                    secondaryTitle: "收起",
                    secondaryAction: { [weak self] in self?.setViewState(.overview) }
                )
            } else if items.isEmpty {
                header.configure(title: "\(baseTitle) (0)", primaryTitle: nil, primaryAction: nil, secondaryTitle: nil, secondaryAction: nil)
            } else if items.count <= 2 {
                header.configure(title: "\(baseTitle) (\(items.count))", primaryTitle: nil, primaryAction: nil, secondaryTitle: "轻点复用", secondaryAction: nil, secondaryMuted: true)
            } else {
                header.configure(
                    title: "\(baseTitle) (\(items.count))",
                    primaryTitle: nil,
                    primaryAction: nil,
                    secondaryTitle: "全部",
                    secondaryAction: { [weak self] in self?.setViewState(expandedState) }
                )
            }
        }
        return header
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let sections = activeSections()
        guard sections.indices.contains(indexPath.section) else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: Self.emptyReuseID, for: indexPath)
        }
        let secKind = sections[indexPath.section]
        switch secKind {
        case .imports:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.importReuseID, for: indexPath) as! RefImportCell
            switch indexPath.item {
            case 0: cell.configure(title: "导入 PDF", symbol: "doc.richtext", tint: .systemRed)
            case 1: cell.configure(title: "导入图片", symbol: "photo", tint: SFDesignTokens.brandAccent)
            default: cell.configure(title: "导入 .ggb", symbol: "cube", tint: .systemPurple)
            }
            return cell

        case .pages:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.pageReuseID, for: indexPath) as! RefPageCell
            let idx = indexPath.item
            let isCurrent = (idx == currentPageIndex)
            let isBookmarked = bookmarkedPages.contains(idx)
            let thumbSize = viewState == .allPages ? CGSize(width: 108, height: 153) : CGSize(width: 90, height: 127)
            let token = UUID().uuidString
            cell.configure(pageIndex: idx, isCurrent: isCurrent, isBookmarked: isBookmarked, token: token)
            cell.accessibilityCustomActions = makePageAccessibilityActions(for: idx)
            if let provider = thumbnailProvider {
                provider(idx, thumbSize) { [weak cell] image in
                    DispatchQueue.main.async { [weak cell] in
                        guard let cell, cell.requestToken == token else { return }
                        cell.setThumbnail(image)
                    }
                }
            }
            return cell

        case .formulaCards, .geoCards, .otherCards:
            let items = indexedCards(for: secKind)
            if !items.indices.contains(indexPath.item) {
                let empty = collectionView.dequeueReusableCell(withReuseIdentifier: Self.emptyReuseID, for: indexPath) as! RefEmptyCell
                let text: String
                switch secKind {
                case .formulaCards: text = "本页暂无公式卡片"
                case .geoCards: text = "本页暂无几何卡片"
                default: text = "本页暂无其他卡片"
                }
                empty.configure(text: text)
                return empty
            }
            let entry = items[indexPath.item]
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.cardReuseID, for: indexPath) as! RefCardCell
            cell.configure(with: entry.card, blobStore: blobStore)
            if case .formula(let f) = entry.card {
                let isDark = traitCollection.userInterfaceStyle == .dark
                let key = FormulaThumbKey(latex: f.latex, isDark: isDark)
                cell.requestToken = formulaToken(for: key)
                if let cached = formulaThumbCache.object(forKey: formulaToken(for: key) as NSString) {
                    cell.setFormulaThumbnail(cached)
                } else {
                    enqueueFormulaThumb(key)
                }
            }
            let originalIndex = entry.originalIndex
            let revision = contentRevision
            cell.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "复制") { [weak self] _ in
                    guard self?.contentRevision == revision else { return false }
                    self?.onDuplicateCard?(originalIndex)
                    return true
                },
                UIAccessibilityCustomAction(name: "定位到画布") { [weak self] _ in
                    guard self?.contentRevision == revision else { return false }
                    self?.dismissOrCloseThen { self?.onFocusCard?(originalIndex) }
                    return true
                },
                UIAccessibilityCustomAction(name: "删除") { [weak self] _ in
                    guard self?.contentRevision == revision else { return false }
                    self?.onDeleteCard?(originalIndex)
                    return true
                }
            ]
            return cell
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let sections = activeSections()
        guard sections.indices.contains(indexPath.section) else { return }
        let secKind = sections[indexPath.section]
        switch secKind {
        case .imports:
            let action: (() -> Void)?
            switch indexPath.item {
            case 0: action = onImportPDF
            case 1: action = onImportImage
            default: action = onImportGgb
            }
            dismissOrCloseThen { action?() }
        case .pages:
            // Stay inside Reference Shelf while browsing pages (V15 §23.1).
            guard (0..<pageCount).contains(indexPath.item) else { return }
            onJumpToPage?(indexPath.item)
        case .formulaCards, .geoCards, .otherCards:
            let items = indexedCards(for: secKind)
            guard items.indices.contains(indexPath.item) else { return }
            onDuplicateCard?(items[indexPath.item].originalIndex)
        }
    }

    private func dismissOrCloseThen(_ work: @escaping () -> Void) {
        if isEmbedded {
            work()
        } else {
            dismiss(animated: true) { [self] in
                withExtendedLifetime(self) { work() }
            }
        }
    }

    // MARK: - Context Menus (Pages & Cards)

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let revision = contentRevision
        let sections = activeSections()
        guard sections.indices.contains(indexPath.section) else { return nil }
        let secKind = sections[indexPath.section]
        switch secKind {
        case .pages:
            guard viewState == .allPages else { return nil }
            let idx = indexPath.item
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return nil }
                return UIMenu(children: [
                    UIAction(title: "复制页", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                        guard self?.contentRevision == revision else { return }
                        self?.onDuplicatePage?(idx)
                    },
                    UIAction(
                        title: "删除页",
                        image: UIImage(systemName: "trash"),
                        attributes: self.pageCount <= 1 ? [.destructive, .disabled] : [.destructive]
                    ) { [weak self] _ in
                        guard let self, self.contentRevision == revision, let remove = self.onDeletePage else { return }
                        self.dismissOrCloseThen { remove(idx) }
                    }
                ])
            }
        case .formulaCards, .geoCards, .otherCards:
            let items = indexedCards(for: secKind)
            guard items.indices.contains(indexPath.item) else { return nil }
            let idx = items[indexPath.item].originalIndex
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                guard let self else { return nil }
                return UIMenu(children: [
                    UIAction(title: "复制", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                        guard self?.contentRevision == revision else { return }
                        self?.onDuplicateCard?(idx)
                    },
                    UIAction(title: "定位到画布", image: UIImage(systemName: "arrow.up.right")) { [weak self] _ in
                        guard self?.contentRevision == revision else { return }
                        self?.dismissOrCloseThen { self?.onFocusCard?(idx) }
                    },
                    UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: [.destructive]) { [weak self] _ in
                        guard self?.contentRevision == revision else { return }
                        self?.onDeleteCard?(idx)
                    }
                ])
            }
        case .imports:
            return nil
        }
    }

    // MARK: - Local Page Reordering (All Pages mode only, V15 §23.3)

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        let sections = activeSections()
        guard viewState == .allPages, sections.indices.contains(indexPath.section),
              sections[indexPath.section] == .pages, pageCount > 1,
              pageIDs.indices.contains(indexPath.item) else { return [] }
        isDraggingPage = true
        haptic.impactOccurred()
        let item = UIDragItem(itemProvider: NSItemProvider(object: "\(indexPath.item)" as NSString))
        item.localObject = PageDrag(revision: contentRevision, index: indexPath.item)
        return [item]
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: UIDragSession) {
        isDraggingPage = false
        if let pending = pendingCenterPage {
            pendingCenterPage = nil
            currentPageIndex = max(0, min(pageCount - 1, pending))
            scrollCurrentPageIntoView(animated: true)
        }
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        guard viewState == .allPages, session.localDragSession != nil, session.items.count == 1,
              let drag = session.items.first?.localObject as? PageDrag else { return false }
        return drag.revision == contentRevision
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        guard viewState == .allPages, destinationIndexPath != nil else {
            return UICollectionViewDropProposal(operation: .cancel)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let item = coordinator.items.first,
              let drag = item.dragItem.localObject as? PageDrag,
              drag.revision == contentRevision, pageIDs.indices.contains(drag.index),
              let dest = coordinator.destinationIndexPath else { return }
        let fromIdx = drag.index
        let toIdx = max(0, min(pageCount - 1, dest.item))
        if fromIdx != toIdx {
            _ = onMovePage?(fromIdx, toIdx)
        }
    }

    private func makePageAccessibilityActions(for idx: Int) -> [UIAccessibilityCustomAction] {
        let revision = contentRevision
        var actions: [UIAccessibilityCustomAction] = []
        if idx > 0 {
            actions.append(UIAccessibilityCustomAction(name: "前移页面") { [weak self] _ in
                guard self?.contentRevision == revision else { return false }
                return self?.onMovePage?(idx, idx - 1) ?? false
            })
        }
        if idx + 1 < pageCount {
            actions.append(UIAccessibilityCustomAction(name: "后移页面") { [weak self] _ in
                guard self?.contentRevision == revision else { return false }
                return self?.onMovePage?(idx, idx + 1) ?? false
            })
        }
        actions.append(UIAccessibilityCustomAction(name: "复制页") { [weak self] _ in
            guard self?.contentRevision == revision else { return false }
            self?.onDuplicatePage?(idx)
            return true
        })
        if pageCount > 1 {
            actions.append(UIAccessibilityCustomAction(name: "删除页") { [weak self] _ in
                guard let self, self.contentRevision == revision, let remove = self.onDeletePage else { return false }
                self.dismissOrCloseThen { remove(idx) }
                return true
            })
        }
        return actions
    }
}

private final class RefSectionHeaderView: UICollectionReusableView {
    private let titleLabel = UILabel()
    private let primaryBtn = SFDesignTokens.button()
    private let secondaryBtn = SFDesignTokens.button()
    private var primaryHandler: (() -> Void)?
    private var secondaryHandler: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .secondaryLabel
        titleLabel.accessibilityTraits = .header

        primaryBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        primaryBtn.setTitleColor(SFDesignTokens.brandText, for: .normal)
        primaryBtn.addAction(UIAction { [weak self] _ in self?.primaryHandler?() }, for: .touchUpInside)

        secondaryBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        secondaryBtn.addAction(UIAction { [weak self] _ in self?.secondaryHandler?() }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [titleLabel, UIView(), primaryBtn, secondaryBtn])
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            row.topAnchor.constraint(equalTo: topAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(
        title: String,
        primaryTitle: String?,
        primaryAction: (() -> Void)?,
        secondaryTitle: String?,
        secondaryAction: (() -> Void)?,
        secondaryMuted: Bool = false
    ) {
        titleLabel.text = title
        primaryHandler = primaryAction
        secondaryHandler = secondaryAction
        if let primaryTitle {
            primaryBtn.setTitle(primaryTitle, for: .normal)
            primaryBtn.isHidden = false
        } else {
            primaryBtn.isHidden = true
        }
        if let secondaryTitle {
            secondaryBtn.setTitle(secondaryTitle, for: .normal)
            secondaryBtn.setTitleColor(secondaryMuted ? .tertiaryLabel : SFDesignTokens.brandText, for: .normal)
            secondaryBtn.isUserInteractionEnabled = (secondaryAction != nil)
            secondaryBtn.isHidden = false
        } else {
            secondaryBtn.isHidden = true
        }
    }
}

private final class RefImportCell: UICollectionViewCell {
    private let card = UIView()
    private let badge = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.08) : UIColor.white.withAlphaComponent(0.62)
        }
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        badge.layer.cornerRadius = 8
        badge.layer.cornerCurve = .continuous
        badge.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(iconView)

        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [badge, titleLabel])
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
            badge.widthAnchor.constraint(equalToConstant: 28),
            badge.heightAnchor.constraint(equalToConstant: 28),
            iconView.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            stack.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: card.centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(title: String, symbol: String, tint: UIColor) {
        badge.backgroundColor = tint.withAlphaComponent(0.14)
        iconView.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium))
        iconView.tintColor = tint
        titleLabel.text = title
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = title
    }
}

private final class RefPageCell: UICollectionViewCell {
    private let thumbView = UIImageView()
    private let badgeView = UIView()
    private let numberLabel = UILabel()
    private let starIcon = UIImageView(image: UIImage(systemName: "star.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold)))
    private(set) var requestToken: String = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        thumbView.contentMode = .scaleAspectFit
        thumbView.backgroundColor = .secondarySystemGroupedBackground
        thumbView.layer.cornerRadius = 10
        thumbView.layer.cornerCurve = .continuous
        thumbView.clipsToBounds = true
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(thumbView)

        badgeView.layer.cornerRadius = 9
        badgeView.layer.cornerCurve = .continuous
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(badgeView)

        numberLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        numberLabel.textAlignment = .center
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeView.addSubview(numberLabel)

        starIcon.tintColor = .systemOrange
        starIcon.translatesAutoresizingMaskIntoConstraints = false
        starIcon.isHidden = true
        contentView.addSubview(starIcon)

        NSLayoutConstraint.activate([
            thumbView.topAnchor.constraint(equalTo: contentView.topAnchor),
            thumbView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            thumbView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            thumbView.bottomAnchor.constraint(equalTo: badgeView.topAnchor, constant: -4),

            badgeView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            badgeView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            badgeView.heightAnchor.constraint(equalToConstant: 18),
            badgeView.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),

            numberLabel.leadingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: 6),
            numberLabel.trailingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: -6),
            numberLabel.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor),

            starIcon.topAnchor.constraint(equalTo: thumbView.topAnchor, constant: 6),
            starIcon.trailingAnchor.constraint(equalTo: thumbView.trailingAnchor, constant: -6)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func prepareForReuse() {
        super.prepareForReuse()
        requestToken = ""
        thumbView.image = nil
    }

    func configure(pageIndex: Int, isCurrent: Bool, isBookmarked: Bool, token: String) {
        requestToken = token
        thumbView.image = nil
        thumbView.layer.borderWidth = isCurrent ? 2 : 0.5
        SFDesignTokens.setBorder(thumbView, color: (isCurrent ? SFDesignTokens.brandAccent : UIColor.separator.withAlphaComponent(0.4)), width: thumbView.layer.borderWidth)
        badgeView.backgroundColor = isCurrent ? SFDesignTokens.brandAccent : .clear
        numberLabel.text = "\(pageIndex + 1)"
        numberLabel.textColor = isCurrent ? .white : .secondaryLabel
        starIcon.isHidden = !isBookmarked
        isAccessibilityElement = true
        accessibilityTraits = isCurrent ? [.button, .selected] : .button
        accessibilityLabel = "第 \(pageIndex + 1) 页" + (isCurrent ? "，当前页" : "") + (isBookmarked ? "，已添加书签" : "")
    }

    func setThumbnail(_ image: UIImage?) {
        thumbView.image = image
    }
}

private final class RefCardCell: UICollectionViewCell {
    private let card = UIView()
    private let previewContainer = UIView()
    private let previewLabel = UILabel()
    private let previewImage = UIImageView()
    private let typeLabel = UILabel()
    private let dupIcon = UIImageView(image: UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)))

    override init(frame: CGRect) {
        super.init(frame: frame)
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.08) : UIColor.white.withAlphaComponent(0.62)
        }
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)

        previewContainer.backgroundColor = UIColor.label.withAlphaComponent(0.03)
        previewContainer.clipsToBounds = true
        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(previewContainer)

        previewImage.contentMode = .scaleAspectFit
        previewImage.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addSubview(previewImage)

        previewLabel.font = .systemFont(ofSize: 12, weight: .regular)
        previewLabel.textColor = .label
        previewLabel.numberOfLines = 4
        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addSubview(previewLabel)

        typeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        typeLabel.textColor = .secondaryLabel
        typeLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(typeLabel)

        dupIcon.tintColor = .secondaryLabel
        dupIcon.isAccessibilityElement = false
        dupIcon.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(dupIcon)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            previewContainer.topAnchor.constraint(equalTo: card.topAnchor),
            previewContainer.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            previewContainer.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            previewContainer.heightAnchor.constraint(equalTo: card.heightAnchor, multiplier: 0.72),

            previewImage.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 4),
            previewImage.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -4),
            previewImage.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 4),
            previewImage.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -4),

            previewLabel.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 8),
            previewLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 8),
            previewLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -8),
            previewLabel.bottomAnchor.constraint(lessThanOrEqualTo: previewContainer.bottomAnchor, constant: -6),

            typeLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            typeLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),

            dupIcon.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            dupIcon.centerYAnchor.constraint(equalTo: typeLabel.centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    var requestToken: String?
    private var mediaOperation: Operation?

    override func prepareForReuse() {
        super.prepareForReuse()
        mediaOperation?.cancel()
        mediaOperation = nil
        requestToken = nil
        previewImage.image = nil
        previewImage.isHidden = true
        previewLabel.isHidden = false
        previewLabel.text = nil
    }

    func setFormulaThumbnail(_ image: UIImage?) {
        guard let image else { return }
        previewLabel.isHidden = true
        previewImage.isHidden = false
        previewImage.image = image
    }

    private func loadMedia(_ card: OverlayCard, store: SFMediaBlobStore?, fallback: String) {
        previewLabel.text = fallback
        previewLabel.textAlignment = .center
        let token = UUID().uuidString
        requestToken = token
        let operation = BlockOperation { [weak self] in
            let image = ThumbnailMedia.decode(card, store: store, maxPixelSize: 480)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.requestToken == token else { return }
                self.mediaOperation = nil
                if let image {
                    self.previewLabel.isHidden = true
                    self.previewImage.isHidden = false
                    self.previewImage.image = image
                }
            }
        }
        mediaOperation = operation
        ThumbnailMedia.queue.addOperation(operation)
    }

    func configure(with item: OverlayCard, blobStore: SFMediaBlobStore?) {
        mediaOperation?.cancel()
        mediaOperation = nil
        requestToken = nil
        previewImage.image = nil
        previewImage.isHidden = true
        previewLabel.isHidden = false
        switch item {
        case .text(let t):
            typeLabel.text = "文本"
            previewLabel.text = t.text
            previewLabel.textAlignment = .left
        case .formula(let f):
            typeLabel.text = "公式"
            previewLabel.text = f.latex
            previewLabel.textAlignment = .center
        case .graph(let g):
            typeLabel.text = "函数图"
            previewLabel.text = g.expressions.joined(separator: "\n")
            previewLabel.textAlignment = .left
        case .tape(let mask):
            typeLabel.text = mask.revealed ? "胶带（已揭开）" : "答案胶带"
            previewLabel.text = mask.revealed ? "已揭开" : mask.label
            previewLabel.textAlignment = .center
        case .image(let card, _):
            typeLabel.text = "图片"
            loadMedia(item, store: blobStore, fallback: card.caption.isEmpty ? card.fileName : card.caption)
        case .geogebra(let card, _):
            typeLabel.text = card.title.isEmpty ? "GeoGebra" : card.title
            loadMedia(item, store: blobStore, fallback: "GeoGebra")
        }
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "\(typeLabel.text ?? "卡片")，轻点复制"
    }
}

private final class RefEmptyCell: UICollectionViewCell {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.text = "本页暂无卡片"
        label.font = .systemFont(ofSize: 13, weight: .regular)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(text: String) {
        label.text = text
    }
}
