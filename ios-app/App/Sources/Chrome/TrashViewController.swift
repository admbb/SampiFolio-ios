import UIKit
import ImageIO
import SFModel
import SFStorage
import SFUIKitDesign

/// Pure UIKit 30-day Trash manager (V30 §2, iPadOS 16+, zero SwiftUI).
final class TrashViewController: UIViewController {
    private let trashStore: TrashStore
    private let library: NotebookLibraryStore
    private let walStore: WALNotebookStore

    var onRestoreNotebook: ((SFTrashItem) -> Void)?
    var onRestorePage: ((SFTrashItem) -> Void)?
    var onSavePageAsNewNotebook: ((SFTrashItem) -> Void)?
    var onPermanentDeleteItem: ((SFTrashItem) -> Result<Void, Error>)?
    var onEmptyTrash: (([SFTrashItem]) -> (succeeded: Int, failed: Int))?
    var onDidPurgeItems: (() -> Void)?

    private let titleLabel = UILabel()
    private let selectBtn = SFDesignTokens.button()
    private let closeBtn = SFDesignTokens.button()
    private let filterSeg = UISegmentedControl(items: ["全部", "笔记本", "页面"])
    private let searchField = UISearchTextField()
    private let clockBanner = UIView()
    private let clockBannerLabel = UILabel()
    private let scrollView = UIScrollView()
    private let listStack = UIStackView()
    private let emptyLabel = UILabel()
    private let footerBar = UIView()
    private let emptyTrashBtn = SFDesignTokens.button()
    private let batchRestoreBtn = SFDesignTokens.button()
    private let batchPurgeBtn = SFDesignTokens.button()

    private static let thumbCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 80
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    private var isSelecting = false
    private var selectedIDs = Set<String>()
    private var visibleItems: [SFTrashItem] = []
    private var trashObserver: NSObjectProtocol?
    private var searchDebounce: DispatchWorkItem?
    private var selectBarItem: UIBarButtonItem?

    init(trashStore: TrashStore, library: NotebookLibraryStore, walStore: WALNotebookStore) {
        self.trashStore = trashStore
        self.library = library
        self.walStore = walStore
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        searchDebounce?.cancel()
        if let trashObserver { NotificationCenter.default.removeObserver(trashObserver) }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        Self.thumbCache.removeAllObjects()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "回收站"
        SFDesignTokens.styleForm(view)
        let isInNavSheet = (navigationController != nil)

        titleLabel.text = "回收站"
        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel.textColor = .label
        titleLabel.accessibilityTraits = .header

        selectBtn.setTitle("选择", for: .normal)
        selectBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        selectBtn.setTitleColor(SFDesignTokens.brandAccent, for: .normal)
        selectBtn.addAction(UIAction { [weak self] _ in
            self?.toggleSelectionMode()
        }, for: .touchUpInside)

        closeBtn.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        closeBtn.tintColor = .secondaryLabel
        closeBtn.accessibilityLabel = "关闭回收站"
        closeBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        closeBtn.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), selectBtn, closeBtn])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false

        filterSeg.selectedSegmentIndex = 0
        filterSeg.accessibilityLabel = "回收站筛选"
        filterSeg.heightAnchor.constraint(equalToConstant: 34).isActive = true
        filterSeg.addAction(UIAction { [weak self] _ in self?.reloadItems() }, for: .valueChanged)

        searchField.placeholder = "搜索已删除的笔记或页面"
        searchField.accessibilityLabel = "搜索回收站"
        searchField.autocorrectionType = .no
        searchField.heightAnchor.constraint(equalToConstant: 36).isActive = true
        searchField.addAction(UIAction { [weak self] _ in
            guard let self, self.searchField.markedTextRange == nil else { return }
            self.searchDebounce?.cancel()
            if (self.searchField.text ?? "").isEmpty {
                self.reloadItems()
                return
            }
            let work = DispatchWorkItem { [weak self] in
                self?.reloadItems()
            }
            self.searchDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
        }, for: .editingChanged)
        searchField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.searchDebounce?.cancel()
            self.reloadItems()
            self.searchField.resignFirstResponder()
        }, for: .editingDidEndOnExit)

        clockBanner.backgroundColor = SFDesignTokens.accentAmber.withAlphaComponent(0.16)
        clockBanner.layer.cornerRadius = 12
        clockBanner.layer.cornerCurve = .continuous
        clockBannerLabel.font = .systemFont(ofSize: 13, weight: .medium)
        clockBannerLabel.textColor = .label
        clockBannerLabel.numberOfLines = 0
        clockBannerLabel.text = "检测到系统时间异常回退，已暂停不可逆到期清理，请先校准设备时间。"
        clockBannerLabel.translatesAutoresizingMaskIntoConstraints = false
        clockBanner.addSubview(clockBannerLabel)
        NSLayoutConstraint.activate([
            clockBannerLabel.topAnchor.constraint(equalTo: clockBanner.topAnchor, constant: 10),
            clockBannerLabel.bottomAnchor.constraint(equalTo: clockBanner.bottomAnchor, constant: -10),
            clockBannerLabel.leadingAnchor.constraint(equalTo: clockBanner.leadingAnchor, constant: 12),
            clockBannerLabel.trailingAnchor.constraint(equalTo: clockBanner.trailingAnchor, constant: -12)
        ])

        let controls = UIStackView(arrangedSubviews: [filterSeg, searchField, clockBanner])
        controls.axis = .vertical
        controls.spacing = 10
        controls.translatesAutoresizingMaskIntoConstraints = false

        listStack.axis = .vertical
        listStack.spacing = 10
        listStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        scrollView.addSubview(listStack)

        emptyLabel.text = "回收站是空的\n删除的笔记和页面会在此保留 30 天"
        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyLabel.adjustsFontForContentSizeCategory = true
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        footerBar.backgroundColor = SFDesignTokens.formBackground
        footerBar.translatesAutoresizingMaskIntoConstraints = false
        let footerLine = UIView()
        footerLine.backgroundColor = SFDesignTokens.hairlineBorder
        footerLine.translatesAutoresizingMaskIntoConstraints = false
        footerBar.addSubview(footerLine)

        styleFooterBtn(emptyTrashBtn, title: "清空回收站", color: SFDesignTokens.accentRose.withAlphaComponent(0.14), fg: SFDesignTokens.accentRose)
        emptyTrashBtn.addAction(UIAction { [weak self] _ in self?.confirmEmptyTrash() }, for: .touchUpInside)

        styleFooterBtn(batchRestoreBtn, title: "恢复所选", color: SFDesignTokens.brandAccent, fg: .white)
        batchRestoreBtn.addAction(UIAction { [weak self] _ in self?.restoreSelected() }, for: .touchUpInside)

        styleFooterBtn(batchPurgeBtn, title: "彻底删除", color: SFDesignTokens.accentRose, fg: .white)
        batchPurgeBtn.addAction(UIAction { [weak self] _ in self?.confirmBatchPurge() }, for: .touchUpInside)

        let footerStack = UIStackView(arrangedSubviews: [emptyTrashBtn, batchRestoreBtn, batchPurgeBtn])
        footerStack.axis = .horizontal
        footerStack.spacing = 10
        footerStack.distribution = .fillEqually
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footerBar.addSubview(footerStack)

        if isInNavSheet {
            // 导航栏分支：标题 + 右侧关闭 × + 左侧"选择/完成"，隐藏自绘 header。
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)),
                style: .plain,
                target: self,
                action: #selector(closeTrashModal)
            )
            selectBarItem = UIBarButtonItem(title: "选择", style: .plain, target: self, action: #selector(selectTapped))
            navigationItem.leftBarButtonItem = selectBarItem
            scrollView.contentInsetAdjustmentBehavior = .automatic
        } else {
            // 独立分支（无 UINavigationController，如单测直接实例化）：保留自绘 header。
            view.addSubview(header)
        }
        view.addSubview(controls)
        view.addSubview(scrollView)
        view.addSubview(emptyLabel)
        view.addSubview(footerBar)

        var constraints: [NSLayoutConstraint] = []
        if isInNavSheet {
            constraints.append(controls.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12))
        } else {
            constraints.append(contentsOf: [
                header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
                header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
                header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
                controls.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10)
            ])
        }
        constraints.append(contentsOf: [
            controls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            controls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            scrollView.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 12),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerBar.topAnchor),

            listStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 2),
            listStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16),
            listStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 20),
            listStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -20),
            listStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -40),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),

            footerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            footerLine.topAnchor.constraint(equalTo: footerBar.topAnchor),
            footerLine.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor),
            footerLine.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor),
            footerLine.heightAnchor.constraint(equalToConstant: 0.5),
            footerStack.topAnchor.constraint(equalTo: footerBar.topAnchor, constant: 10),
            footerStack.bottomAnchor.constraint(equalTo: footerBar.safeAreaLayoutGuide.bottomAnchor, constant: -10),
            footerStack.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor, constant: 20),
            footerStack.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -20)
        ])
        NSLayoutConstraint.activate(constraints)

        trashObserver = NotificationCenter.default.addObserver(forName: .sfTrashDidChange, object: trashStore, queue: .main) { [weak self] _ in
            self?.reloadItems()
        }
        _ = trashStore.checkClockHealth()
        reloadItems()
    }

    private func styleFooterBtn(_ b: UIButton, title: String, color: UIColor, fg: UIColor) {
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        b.backgroundColor = color
        b.setTitleColor(fg, for: .normal)
        b.layer.cornerRadius = 12
        b.layer.cornerCurve = .continuous
        b.heightAnchor.constraint(equalToConstant: 42).isActive = true
    }

    private func toggleSelectionMode() {
        isSelecting.toggle()
        if !isSelecting { selectedIDs.removeAll() }
        updateSelectTitle()
        reloadItems()
    }

    @objc private func selectTapped() {
        toggleSelectionMode()
    }

    @objc private func closeTrashModal() {
        dismiss(animated: true)
    }

    private func updateSelectTitle() {
        let title = isSelecting ? "完成" : "选择"
        selectBtn.setTitle(title, for: .normal)
        selectBarItem?.title = title
    }

    func reloadItems() {
        let filter = SFTrashFilter(rawValue: filterSeg.selectedSegmentIndex) ?? .all
        let query = searchField.text ?? ""
        visibleItems = trashStore.activeTrashItems(filter: filter, searchQuery: query)
        clockBanner.isHidden = !trashStore.clockAnomalyDetected

        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        emptyLabel.isHidden = !visibleItems.isEmpty

        let now = trashStore.nowProvider()
        for item in visibleItems {
            listStack.addArrangedSubview(makeCard(for: item, now: now))
        }

        let hasSelection = !selectedIDs.isEmpty
        emptyTrashBtn.isHidden = isSelecting
        emptyTrashBtn.isEnabled = !visibleItems.isEmpty
        emptyTrashBtn.alpha = visibleItems.isEmpty ? 0.45 : 1.0
        batchRestoreBtn.isHidden = !isSelecting
        batchPurgeBtn.isHidden = !isSelecting
        batchRestoreBtn.isEnabled = hasSelection
        batchPurgeBtn.isEnabled = hasSelection
        batchRestoreBtn.alpha = hasSelection ? 1.0 : 0.45
        batchPurgeBtn.alpha = hasSelection ? 1.0 : 0.45
    }

    private nonisolated static func downsampleThumbnail(at url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else {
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

    private func makeCard(for item: SFTrashItem, now: Date) -> UIView {
        let card = UIView()
        card.backgroundColor = SFDesignTokens.surfaceElevated
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.5
        card.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor

        let thumbView = UIImageView()
        thumbView.contentMode = .scaleAspectFit
        thumbView.backgroundColor = SFDesignTokens.surfaceSecondary
        thumbView.layer.cornerRadius = 8
        thumbView.clipsToBounds = true
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        thumbView.widthAnchor.constraint(equalToConstant: 42).isActive = true
        thumbView.heightAnchor.constraint(equalToConstant: 52).isActive = true
        thumbView.accessibilityIdentifier = item.deleteID
        let sym = item.kind == .notebook ? "doc.richtext" : "doc.text"
        thumbView.image = UIImage(systemName: sym, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
        thumbView.tintColor = .secondaryLabel
        if let thumbURL = trashStore.thumbnailURL(for: item) {
            let cacheKey = thumbURL.path as NSString
            if let cached = Self.thumbCache.object(forKey: cacheKey) {
                thumbView.image = cached
            } else {
                let deleteID = item.deleteID
                DispatchQueue.global(qos: .utility).async { [weak thumbView] in
                    guard let img = Self.downsampleThumbnail(at: thumbURL, maxPixelSize: 156) else { return }
                    let cost = img.cgImage.map { $0.bytesPerRow * $0.height }
                        ?? Int(img.size.width * img.scale * img.size.height * img.scale * 4)
                    DispatchQueue.main.async {
                        Self.thumbCache.setObject(img, forKey: cacheKey, cost: cost)
                        guard let thumbView, thumbView.accessibilityIdentifier == deleteID else { return }
                        thumbView.image = img
                    }
                }
            }
        }

        let nameLbl = UILabel()
        nameLbl.text = item.title
        nameLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        nameLbl.textColor = .label
        nameLbl.numberOfLines = 1

        let days = item.remainingDays(now: now)
        let isProtectedHold = item.isProtectedRecoveryHold
        let expiringSoon = !isProtectedHold && item.isExpiringWithin24Hours(now: now)
        let expired = !isProtectedHold && item.isExpired(now: now)
        let daysText = isProtectedHold ? "保护保留（待确认）" : (expired ? "已到期" : (expiringSoon ? "即将到期 · 不足 1 天" : "剩余 \(days) 天"))
        let syncText: String = {
            switch item.syncState {
            case .localOnly: return "仅本机"
            case .pendingSync: return "待同步"
            case .synced: return "已同步"
            case .pendingPurge: return "待清除确认"
            case .restorePendingConfirm: return "恢复待确认"
            }
        }()
        let sourceText = item.kind == .notebook ? (item.subject.isEmpty ? "笔记本" : item.subject) : "来自「\(item.subject)」"
        let subLbl = UILabel()
        subLbl.text = "\(sourceText) · \(daysText) · \(syncText)"
        subLbl.font = .systemFont(ofSize: 12, weight: .regular)
        subLbl.textColor = (expired || expiringSoon) ? SFDesignTokens.accentAmber : .secondaryLabel
        subLbl.numberOfLines = 2

        let textStack = UIStackView(arrangedSubviews: [nameLbl, subLbl])
        textStack.axis = .vertical
        textStack.spacing = 3

        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false

        if isSelecting {
            let check = SFDesignTokens.compactButton()
            let isSelected = selectedIDs.contains(item.deleteID)
            check.setImage(
                UIImage(systemName: isSelected ? "checkmark.circle.fill" : "circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)),
                for: .normal
            )
            check.tintColor = isSelected ? SFDesignTokens.brandAccent : .tertiaryLabel
            check.widthAnchor.constraint(equalToConstant: 36).isActive = true
            check.heightAnchor.constraint(equalToConstant: 44).isActive = true
            check.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                if self.selectedIDs.contains(item.deleteID) {
                    self.selectedIDs.remove(item.deleteID)
                } else {
                    self.selectedIDs.insert(item.deleteID)
                }
                self.reloadItems()
            }, for: .touchUpInside)
            row.addArrangedSubview(check)
        }

        row.addArrangedSubview(thumbView)
        row.addArrangedSubview(textStack)

        if !isSelecting {
            let restoreBtn = SFDesignTokens.button()
            restoreBtn.setTitle("恢复", for: .normal)
            restoreBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
            restoreBtn.setTitleColor(SFDesignTokens.brandAccent, for: .normal)
            restoreBtn.isEnabled = !expired
            restoreBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
            restoreBtn.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                if item.kind == .notebook { self.onRestoreNotebook?(item) } else { self.onRestorePage?(item) }
                self.reloadItems()
            }, for: .touchUpInside)

            let infoBtn = SFDesignTokens.compactButton()
            infoBtn.setImage(UIImage(systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)), for: .normal)
            infoBtn.tintColor = .secondaryLabel
            infoBtn.showsMenuAsPrimaryAction = true
            var menuActions: [UIMenuElement] = [
                UIAction(title: "查看详情", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                    self?.showDetails(for: item)
                },
                UIAction(title: "恢复", image: UIImage(systemName: "arrow.counterclockwise"), attributes: expired ? .disabled : []) { [weak self] _ in
                    guard let self else { return }
                    if item.kind == .notebook { self.onRestoreNotebook?(item) } else { self.onRestorePage?(item) }
                    self.reloadItems()
                }
            ]
            if item.kind == .page && isProtectedHold {
                menuActions.append(UIAction(title: "另存为新笔记", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                    guard let self else { return }
                    if let handler = self.onSavePageAsNewNotebook {
                        handler(item)
                    } else {
                        self.onRestorePage?(item)
                    }
                    self.reloadItems()
                })
            }
            menuActions.append(UIAction(title: "彻底删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirmPermanentDelete(item)
            })
            infoBtn.menu = UIMenu(children: menuActions)
            infoBtn.widthAnchor.constraint(equalToConstant: 34).isActive = true
            infoBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true

            row.addArrangedSubview(restoreBtn)
            row.addArrangedSubview(infoBtn)
        }

        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10)
        ])
        return card
    }

    private func showDetails(for item: SFTrashItem) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let delStr = fmt.string(from: Date(timeIntervalSince1970: item.deletedAtUTC))
        let expStr = fmt.string(from: Date(timeIntervalSince1970: item.expiresAtUTC))
        let msg = "删除时间：\(delStr)\n到期时间：\(expStr)\n删除代次：\(item.deleteID.prefix(8))\n" + (item.purgeHoldReason.map { "保留原因：\($0)" } ?? "状态：可恢复或彻底删除")
        let alert = SFGlassDialog(title: item.title, message: msg, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    private func confirmPermanentDelete(_ item: SFTrashItem) {
        let alert = SFGlassDialog(
            title: "彻底删除“\(item.title)”？",
            message: "彻底删除后无法再从回收站恢复。同步设备将在确认清除标记后同步移除。",
            preferredStyle: .alert
        )
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "彻底删除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            let res: Result<Void, Error>
            if let handler = self.onPermanentDeleteItem {
                res = handler(item)
            } else {
                res = self.trashStore.permanentlyDelete(deleteID: item.deleteID, library: self.library)
            }
            if case .failure(let err) = res {
                let errAlert = SFGlassDialog(title: "操作失败", message: err.localizedDescription, preferredStyle: .alert)
                errAlert.addAction(SFDialogAction(title: "好", style: .default))
                self.present(errAlert, animated: true)
            }
            self.reloadItems()
        })
        present(alert, animated: true)
    }

    private func restoreSelected() {
        let targets = visibleItems.filter { selectedIDs.contains($0.deleteID) }
        for item in targets {
            if item.kind == .notebook { onRestoreNotebook?(item) } else { onRestorePage?(item) }
        }
        selectedIDs.removeAll()
        isSelecting = false
        updateSelectTitle()
        reloadItems()
    }

    private func confirmBatchPurge() {
        let targets = visibleItems.filter { selectedIDs.contains($0.deleteID) }
        guard !targets.isEmpty else { return }
        let alert = SFGlassDialog(
            title: "彻底删除所选 \(targets.count) 项？",
            message: "此操作不可撤销。",
            preferredStyle: .alert
        )
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "彻底删除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            var failed = 0
            for item in targets {
                let r = self.onPermanentDeleteItem?(item) ?? self.trashStore.permanentlyDelete(deleteID: item.deleteID, library: self.library)
                if case .failure = r { failed += 1 }
            }
            self.selectedIDs.removeAll()
            self.isSelecting = false
            self.updateSelectTitle()
            self.reloadItems()
            if failed > 0 {
                let warn = SFGlassDialog(title: "部分项目删除失败", message: "有 \(failed) 项未能删除，已保留在回收站供重试。", preferredStyle: .alert)
                warn.addAction(SFDialogAction(title: "好", style: .default))
                self.present(warn, animated: true)
            }
            if targets.count > failed {
                self.onDidPurgeItems?()
            }
        })
        present(alert, animated: true)
    }

    private func confirmEmptyTrash() {
        let targets = visibleItems
        guard !targets.isEmpty else { return }
        let scopeDesc = filterSeg.selectedSegmentIndex == 0 ? "全部回收站项目" : (filterSeg.selectedSegmentIndex == 1 ? "当前筛选的笔记本" : "当前筛选的页面")
        let alert = SFGlassDialog(
            title: "清空\(scopeDesc)（共 \(targets.count) 项）？",
            message: "彻底删除后无法恢复。",
            preferredStyle: .alert
        )
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "清空", style: .destructive) { [weak self] _ in
            guard let self else { return }
            let failed: Int
            if let handler = self.onEmptyTrash {
                failed = handler(targets).failed
            } else {
                var f = 0
                for item in targets {
                    if case .failure = self.trashStore.permanentlyDelete(deleteID: item.deleteID, library: self.library) {
                        f += 1
                    }
                }
                failed = f
            }
            self.reloadItems()
            if failed > 0 {
                let warn = SFGlassDialog(title: "部分项目未能清空", message: "有 \(failed) 项已保留，可稍后重试。", preferredStyle: .alert)
                warn.addAction(SFDialogAction(title: "好", style: .default))
                self.present(warn, animated: true)
            }
            if targets.count > failed {
                self.onDidPurgeItems?()
            }
        })
        present(alert, animated: true)
    }
}
