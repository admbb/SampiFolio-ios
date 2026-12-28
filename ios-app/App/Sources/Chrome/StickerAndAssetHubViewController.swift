import UIKit
import SFUIKitDesign

final class StickerAndAssetHubViewController: UIViewController {
    private static let hubTitle = "素材库"
    var onInsertAsset: ((SFDraggedAssetPayload) -> Void)?
    private let tabs = UISegmentedControl(items: SFAssetHubTab.allCases.map(\.title))
    private let host = UIView()
    private let badge = UILabel()
    private var pages: [SFAssetHubTab: UIViewController] = [:]
    private var current: SFAssetHubTab = .recent
    private weak var shell: SFFloatingToolWindow?
    private weak var session: UIDragSession?
    private var timer: Timer?
    var guideTargets: [UIView] {
        if let library = pages[current] as? ExcalidrawLibraryViewController { return library.guideTargets }
        return [tabs, host]
    }

    static func columnCount(for tab: SFAssetHubTab, width: CGFloat) -> Int {
        (tab == .emoji ? 6 : 5) - (width < 340 ? 1 : 0)
    }

    func attach(_ window: SFFloatingToolWindow) {
        shell = window
        let title = UILabel()
        title.text = Self.hubTitle
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.adjustsFontSizeToFitWidth = true
        badge.textAlignment = .center
        badge.text = current.title
        badge.font = .systemFont(ofSize: 12, weight: .medium)
        badge.textColor = SFDesignTokens.brandAccent
        badge.backgroundColor = SFDesignTokens.brandAccent.withAlphaComponent(0.13)
        badge.layer.cornerRadius = 11
        badge.clipsToBounds = true
        badge.widthAnchor.constraint(equalToConstant: 42).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let header = UIStackView(arrangedSubviews: [title, badge, UIView()])
        header.alignment = .center
        header.spacing = 6
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins.leading = 12
        window.installCustomHeader(header, cornerMaskDisabled: false)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = Self.hubTitle
        tabs.addAction(UIAction { [weak self] _ in
            guard let self, let tab = SFAssetHubTab(rawValue: self.tabs.selectedSegmentIndex) else { return }
            self.select(tab)
        }, for: .valueChanged)
        let stack = UIStackView(arrangedSubviews: [tabs, host])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8)
        ])
        select(current)
    }

    func select(_ tab: SFAssetHubTab) {
        current = tab
        guard isViewLoaded else { return }
        view.endEditing(true)
        tabs.selectedSegmentIndex = tab.rawValue
        badge.text = tab.title
        for (key, page) in pages { page.view.isHidden = key != tab }
        guard pages[tab] == nil else { return }
        let child: UIViewController
        if tab == .excalidraw {
            let library = ExcalidrawLibraryViewController()
            library.isEmbedded = true
            library.onInsertStencil = { [weak self] in self?.onInsertAsset?(.stencil($0, $1, $2)) }
            child = library
        } else {
            child = AssetGridController(tab)
        }
        pages[tab] = child
        addChild(child)
        child.view.frame = host.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(child.view)
        child.didMove(toParent: self)
    }

    func track(_ drag: UIDragSession?) {
        timer?.invalidate()
        session = drag
        shell?.alpha = 1
        guard drag != nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let session = self.session, let shell = self.shell else {
                    self?.shell?.alpha = 1
                    timer.invalidate()
                    return
                }
                shell.alpha = shell.bounds.contains(session.location(in: shell)) ? 1 : 0.32
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

/// Shared by the emoji/icon filters and the element source picker.
final class AssetChipStrip: UIScrollView {
    private let row = UIStackView()
    var onSelect: ((Int) -> Void)?

    init(_ titles: [String]) {
        super.init(frame: .zero)
        showsHorizontalScrollIndicator = false
        row.spacing = 5
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),
            row.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
            row.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor)
        ])
        for (index, title) in titles.enumerated() {
            let button = SFDesignTokens.button()
            button.accessibilityLabel = title
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.addAction(UIAction { [weak self] _ in
                self?.select(index)
                self?.onSelect?(index)
            }, for: .touchUpInside)
            row.addArrangedSubview(button)
        }
        select(0)
    }

    required init?(coder: NSCoder) { nil }

    static func configuration(_ title: String, selected: Bool) -> UIButton.Configuration {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.cornerStyle = .capsule
        config.contentInsets = .init(top: 0, leading: 9, bottom: 0, trailing: 9)
        config.background.backgroundInsets = .init(top: 7, leading: 0, bottom: 7, trailing: 0)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var result = attributes
            result.font = .systemFont(ofSize: 12, weight: .semibold)
            return result
        }
        config.baseBackgroundColor = selected ? SFDesignTokens.selectionFill : .secondarySystemFill
        config.baseForegroundColor = selected ? SFDesignTokens.brandText : .label
        config.background.strokeColor = selected ? SFDesignTokens.brandAccent : SFDesignTokens.hairlineBorder
        config.background.strokeWidth = 0.75
        return config
    }

    func select(_ index: Int) {
        for (i, view) in row.arrangedSubviews.enumerated() {
            guard let button = view as? UIButton, let title = button.accessibilityLabel else { continue }
            button.configuration = Self.configuration(title, selected: i == index)
            button.accessibilityTraits = i == index ? [.button, .selected] : .button
            if i == index, !button.bounds.isEmpty {
                scrollRectToVisible(button.frame, animated: false)
            }
        }
    }
}

private final class AssetCell: UICollectionViewCell {
    let art = UIImageView()
    let name = UILabel()
    let star = SFDesignTokens.button()
    var record: SFRecentAssetRecord?
    var favorite: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        art.contentMode = .scaleAspectFit
        name.font = .systemFont(ofSize: 11)
        name.textAlignment = .center
        name.adjustsFontSizeToFitWidth = true
        name.minimumScaleFactor = 0.75
        star.addAction(UIAction { [weak self] _ in self?.favorite?() }, for: .touchUpInside)
        contentView.layer.cornerCurve = .continuous
        contentView.layer.cornerRadius = 10
        contentView.backgroundColor = .secondarySystemFill
        [art, name, star].forEach { contentView.addSubview($0) }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        var rect = contentView.bounds.insetBy(dx: 5, dy: 4)
        if !name.isHidden {
            name.frame = CGRect(x: 2, y: bounds.height - 20, width: bounds.width - 4, height: 17)
            rect.size.height -= 18
        }
        if !star.isHidden { rect = rect.insetBy(dx: 6, dy: 5) }
        art.frame = rect
        star.frame = CGRect(x: bounds.width - 28, y: 0, width: 28, height: 28)
    }

    func payload() -> SFDraggedAssetPayload? {
        guard let record, let source = art.image,
              let png = PhosphorTTFRenderer.image(record, source: record.tab == .icon ? nil : source)?.pngData() else { return nil }
        return .init(record: record, png: png)
    }
}

private final class AssetGridController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UICollectionViewDragDelegate {
    private let assetTab: SFAssetHubTab
    private let store = StickerAssetStore.shared
    private let search = UISearchTextField()
    private let grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
    private var style = SFPhosphorStyleConfig()
    private var lastWidth: CGFloat = 0
    private var filter = 0
    private var records = [SFRecentAssetRecord]()
    private var dots: [(button: UIButton, ring: UIView)] = []
    private var hub: StickerAndAssetHubViewController? { parent as? StickerAndAssetHubViewController }
    private let empty = UILabel()

    init(_ assetTab: SFAssetHubTab) {
        self.assetTab = assetTab
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        search.placeholder = ["搜索最近使用", "搜索官方贴纸", "搜索情绪或英文名", "搜索图标，如必考、数学、clock"][assetTab.rawValue]
        search.clearButtonMode = .whileEditing
        search.autocorrectionType = .no
        search.addAction(UIAction { [weak self] _ in self?.refresh() }, for: .editingChanged)
        search.addAction(UIAction { [weak self] _ in self?.search.resignFirstResponder() }, for: .editingDidEndOnExit)
        search.heightAnchor.constraint(equalToConstant: 34).isActive = true
        search.isHidden = assetTab == .official
        let stack = UIStackView(arrangedSubviews: [search])
        stack.axis = .vertical
        stack.spacing = 5
        if assetTab == .recent {
            let label = UILabel()
            label.text = "按使用时间倒序"
            label.font = .preferredFont(forTextStyle: .caption1)
            label.textColor = .secondaryLabel
            let clear = SFDesignTokens.button()
            clear.setTitle("清空记录", for: .normal)
            clear.addAction(UIAction { [weak self] _ in self?.store.clear() }, for: .touchUpInside)
            stack.addArrangedSubview(UIStackView(arrangedSubviews: [label, clear]))
        }
        if assetTab == .icon {
            let weight = segments(["双色", "实心", "粗线", "常规"]) { [weak self] in self?.style.weight = $0 }
            let shape = segments(["纯图", "徽章", "印章"]) { [weak self] in self?.style.shape = $0 }
            let row = UIStackView(arrangedSubviews: [weight, shape])
            row.spacing = 4
            row.distribution = .fillProportionally
            let colors = UIStackView()
            colors.distribution = .fillEqually
            colors.heightAnchor.constraint(equalToConstant: 44).isActive = true
            for (i, color) in PhosphorTTFRenderer.colors.enumerated() {
                let dot = SFDesignTokens.button()
                dot.accessibilityLabel = ["蓝", "红", "橙", "黄", "绿", "紫", "黑", "白"][i]
                let ring = UIView()
                ring.isUserInteractionEnabled = false
                ring.translatesAutoresizingMaskIntoConstraints = false
                ring.layer.cornerRadius = 15
                SFDesignTokens.setBorder(ring, color: SFDesignTokens.brandAccent, width: i == style.color ? 2 : 0)
                let core = UIView(frame: CGRect(x: 5, y: 5, width: 20, height: 20))
                core.backgroundColor = color
                core.layer.cornerRadius = 10
                SFDesignTokens.setBorder(core, color: SFDesignTokens.hairlineBorder, width: 0.5)
                ring.addSubview(core)
                dot.addSubview(ring)
                NSLayoutConstraint.activate([
                    ring.widthAnchor.constraint(equalToConstant: 30),
                    ring.heightAnchor.constraint(equalToConstant: 30),
                    ring.centerXAnchor.constraint(equalTo: dot.centerXAnchor),
                    ring.centerYAnchor.constraint(equalTo: dot.centerYAnchor)
                ])
                dot.addAction(UIAction { [weak self] _ in self?.style.color = i; self?.refresh() }, for: .touchUpInside)
                colors.addArrangedSubview(dot)
                dots.append((dot, ring))
            }
            let card = UIStackView(arrangedSubviews: [row, colors])
            card.axis = .vertical
            card.spacing = 10
            card.isLayoutMarginsRelativeArrangement = true
            card.directionalLayoutMargins = .init(top: 10, leading: 10, bottom: 10, trailing: 10)
            card.backgroundColor = .secondarySystemFill
            card.layer.cornerRadius = 12
            card.layer.cornerCurve = .continuous
            stack.addArrangedSubview(card)
        }
        if assetTab == .icon || assetTab == .emoji {
            let labels = assetTab == .icon ? ["全部", "高频学业", "理科符号", "批注箭头", "时间打卡", "收藏"] :
                ["全部", "开心鼓励", "思考困惑", "疲惫崩溃", "爱心点赞"]
            let filters = AssetChipStrip(labels)
            filters.onSelect = { [weak self] in
                self?.filter = $0
                self?.refresh()
            }
            stack.addArrangedSubview(filters)
        }
        if let layout = grid.collectionViewLayout as? UICollectionViewFlowLayout {
            layout.minimumInteritemSpacing = 6
            layout.minimumLineSpacing = 6
        }
        grid.backgroundColor = .clear
        grid.keyboardDismissMode = .onDrag
        grid.register(AssetCell.self, forCellWithReuseIdentifier: "asset")
        grid.dataSource = self
        grid.delegate = self
        grid.dragDelegate = self
        grid.dragInteractionEnabled = true
        grid.alwaysBounceVertical = true
        empty.textAlignment = .center
        empty.numberOfLines = 0
        empty.font = .preferredFont(forTextStyle: .footnote)
        empty.textColor = .secondaryLabel
        grid.backgroundView = empty
        stack.addArrangedSubview(grid)
        view.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: StickerAssetStore.changed, object: nil)
        store.load { [weak self] in self?.refresh() }
    }

    private func segments(_ labels: [String], change: @escaping (Int) -> Void) -> UISegmentedControl {
        let control = UISegmentedControl(items: labels)
        control.selectedSegmentIndex = 0
        control.apportionsSegmentWidthsByContent = true
        control.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 11)], for: .normal)
        control.addAction(UIAction { [weak self, weak control] _ in
            change(control?.selectedSegmentIndex ?? 0)
            self?.refresh()
        }, for: .valueChanged)
        return control
    }

    @objc private func refresh() {
        let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let items = store.catalogs[assetTab] ?? []
        search.isHidden = assetTab == .official && items.isEmpty
        if assetTab == .recent {
            records = store.recent.filter { $0.item.matches(query) }
        } else {
            records = items.filter { item in
                (filter == 0 || (filter == 5 ? store.favorites.contains(item.id) : item.cat == filter)) && item.matches(query)
            }.map { SFRecentAssetRecord(tab: assetTab, item: $0, style: style) }
        }
        for (index, dot) in dots.enumerated() {
            dot.ring.layer.borderWidth = index == style.color ? 2 : 0
            dot.button.accessibilityTraits = index == style.color ? [.button, .selected] : .button
        }
        empty.isHidden = !records.isEmpty
        empty.layer.sublayers?.filter { $0.name == "placeholder" }.forEach { $0.removeFromSuperlayer() }
        empty.text = search.isHidden ? "\n\n\nSampiFolio 官方贴纸预留位" :
            (assetTab == .recent && query.isEmpty ? "插入的素材会出现在这里" : "没有匹配的素材")
        grid.reloadData()
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if lastWidth != grid.bounds.width {
            lastWidth = grid.bounds.width
            grid.collectionViewLayout.invalidateLayout()
        }
        guard search.isHidden else { return }
        empty.layer.sublayers?.filter { $0.name == "placeholder" }.forEach { $0.removeFromSuperlayer() }
        for i in -1...1 {
            let stamp = CAShapeLayer()
            stamp.name = "placeholder"
            stamp.path = UIBezierPath(ovalIn: CGRect(x: grid.bounds.midX + CGFloat(i)*60 - 22, y: grid.bounds.height/2 - 45, width: 44, height: 44)).cgPath
            stamp.lineDashPattern = [4, 3]
            stamp.strokeColor = UIColor.systemGray.cgColor
            stamp.fillColor = nil
            empty.layer.addSublayer(stamp)
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { records.count }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let count = CGFloat(StickerAndAssetHubViewController.columnCount(for: assetTab, width: grid.bounds.width))
        let w = max(1, floor((grid.bounds.width - (count - 1) * 6) / count))
        return CGSize(width: w, height: w + (assetTab == .icon || assetTab == .recent ? 18 : 0))
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "asset", for: indexPath) as! AssetCell
        let record = records[indexPath.item]
        cell.record = record
        cell.art.image = nil
        cell.contentView.backgroundColor = record.tab == .icon && record.style.color == 7 ? .darkGray : .secondarySystemFill
        cell.name.text = record.item.zh
        cell.name.isHidden = assetTab != .icon && assetTab != .recent
        cell.accessibilityLabel = record.item.zh
        cell.star.isHidden = assetTab != .icon
        cell.star.setTitle(store.favorites.contains(record.item.id) ? "★" : "☆", for: .normal)
        cell.star.accessibilityLabel = "收藏" + record.item.zh
        cell.favorite = { [weak self] in self?.store.toggle(record.item.id) }
        store.thumbnail(record) { [weak cell] image in
            if cell?.record == record { cell?.art.image = image }
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let payload = (grid.cellForItem(at: indexPath) as? AssetCell)?.payload() else { return }
        hub?.onInsertAsset?(payload)
    }

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession,
                        at indexPath: IndexPath) -> [UIDragItem] {
        guard let payload = (grid.cellForItem(at: indexPath) as? AssetCell)?.payload(),
              let image = UIImage(data: payload.png) else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider(object: image))
        item.localObject = payload
        return [item]
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionWillBegin session: UIDragSession) { hub?.track(session) }
    func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: UIDragSession) { hub?.track(nil) }
}
