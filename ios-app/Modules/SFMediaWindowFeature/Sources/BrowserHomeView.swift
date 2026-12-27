import UIKit
import SFUIKitDesign

/// Native start page for the built-in browser floating window (V21 §42.2).
/// Displays centered search entry, responsive favorites grid (1–5 columns), and recent visits card (max 4).
public final class BrowserHomeView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UITextFieldDelegate {
    private let scrollView = UIScrollView()
    private let stack = UIStackView()

    private let searchContainer = UIView()
    public let searchField = UITextField()

    private let favHeader = UIStackView()
    private let favCountLabel = UILabel()
    private let favLayout = UICollectionViewFlowLayout()
    private let favCollection: UICollectionView
    private var favHeightConstraint: NSLayoutConstraint!
    private let emptyFavLabel = UILabel()

    private let recentSection = UIStackView()
    private let recentCard = UIView()
    private let recentList = UIStackView()

    private var bookmarks: [SFBrowserBookmark] = []
    private var recentItems: [SFBrowserHistoryItem] = []
    private var lastGridWidth: CGFloat = 0

    public var onSubmitQuery: ((String) -> Void)?
    public var onQueryChanged: ((String) -> Void)?
    public var onSelectURL: ((URL) -> Void)?
    public var onRenameBookmark: ((SFBrowserBookmark) -> Void)?
    public var onCopyBookmark: ((SFBrowserBookmark) -> Void)?
    public var onRemoveBookmark: ((SFBrowserBookmark) -> Void)?
    public var onClearHistory: (() -> Void)?

    public override init(frame: CGRect) {
        self.favLayout.minimumInteritemSpacing = 10
        self.favLayout.minimumLineSpacing = 10
        self.favCollection = UICollectionView(frame: .zero, collectionViewLayout: favLayout)
        super.init(frame: frame)

        backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? .systemGroupedBackground
                : UIColor(red: 0xF7 / 255.0, green: 0xF8 / 255.0, blue: 0xF6 / 255.0, alpha: 1.0)
        }
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        clipsToBounds = true

        buildSearchBar()
        buildFavoritesSection()
        buildRecentSection()

        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(searchContainer)

        let favSection = UIStackView(arrangedSubviews: [favHeader, favCollection, emptyFavLabel])
        favSection.axis = .vertical
        favSection.spacing = 10
        stack.addArrangedSubview(favSection)
        stack.addArrangedSubview(recentSection)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        scrollView.alwaysBounceVertical = true
        scrollView.addSubview(stack)
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),

            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -18),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -36)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func buildSearchBar() {
        searchContainer.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .secondarySystemGroupedBackground : .white }
        searchContainer.layer.cornerRadius = 12
        searchContainer.layer.cornerCurve = .continuous
        searchContainer.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(searchContainer, color: SFDesignTokens.hairlineBorder, width: searchContainer.layer.borderWidth)
        searchContainer.layer.shadowColor = UIColor.black.cgColor
        searchContainer.layer.shadowOpacity = 0.05
        searchContainer.layer.shadowRadius = 10
        searchContainer.layer.shadowOffset = CGSize(width: 0, height: 3)
        searchContainer.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let icon = UIImageView(image: UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)))
        icon.tintColor = .secondaryLabel
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false

        searchField.delegate = self
        searchField.placeholder = "输入网址或关键词开始浏览…"
        searchField.accessibilityLabel = "输入网址或关键词"
        searchField.font = .systemFont(ofSize: 15)
        searchField.textColor = .label
        searchField.borderStyle = .none
        searchField.returnKeyType = .go
        searchField.autocapitalizationType = .none
        searchField.autocorrectionType = .no
        searchField.clearButtonMode = .whileEditing
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.addAction(UIAction { [weak self] _ in
            self?.onQueryChanged?(self?.searchField.text ?? "")
        }, for: .editingChanged)

        searchContainer.addSubview(icon)
        searchContainer.addSubview(searchField)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            searchField.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -10),
            searchField.topAnchor.constraint(equalTo: searchContainer.topAnchor),
            searchField.bottomAnchor.constraint(equalTo: searchContainer.bottomAnchor)
        ])
    }

    private func buildFavoritesSection() {
        let titleLbl = UILabel()
        titleLbl.text = "我的收藏"
        titleLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLbl.textColor = .label

        favCountLabel.font = .systemFont(ofSize: 12)
        favCountLabel.textColor = .secondaryLabel
        favCountLabel.text = "0 个站点"

        favHeader.axis = .horizontal
        favHeader.alignment = .center
        favHeader.addArrangedSubview(titleLbl)
        favHeader.addArrangedSubview(UIView())
        favHeader.addArrangedSubview(favCountLabel)

        favCollection.backgroundColor = .clear
        favCollection.isScrollEnabled = false
        favCollection.dataSource = self
        favCollection.delegate = self
        favCollection.register(BrowserBookmarkCell.self, forCellWithReuseIdentifier: BrowserBookmarkCell.reuseID)
        favHeightConstraint = favCollection.heightAnchor.constraint(equalToConstant: 100)
        favHeightConstraint.isActive = true

        emptyFavLabel.text = "浏览网页时，点星标添加收藏"
        emptyFavLabel.font = .systemFont(ofSize: 13)
        emptyFavLabel.textColor = .secondaryLabel
        emptyFavLabel.textAlignment = .center
        emptyFavLabel.numberOfLines = 0
        emptyFavLabel.isHidden = true
    }

    private func buildRecentSection() {
        recentSection.axis = .vertical
        recentSection.spacing = 8
        recentSection.isHidden = true

        let titleLbl = UILabel()
        titleLbl.text = "最近访问"
        titleLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLbl.textColor = .label

        let clearBtn = SFDesignTokens.button()
        clearBtn.setTitle("清空最近访问", for: .normal)
        clearBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        clearBtn.setTitleColor(.secondaryLabel, for: .normal)
        clearBtn.addAction(UIAction { [weak self] _ in self?.onClearHistory?() }, for: .touchUpInside)

        let hdr = UIStackView(arrangedSubviews: [titleLbl, UIView(), clearBtn])
        hdr.axis = .horizontal
        hdr.alignment = .center
        recentSection.addArrangedSubview(hdr)

        recentCard.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .secondarySystemGroupedBackground : .white }
        recentCard.layer.cornerRadius = 14
        recentCard.layer.cornerCurve = .continuous
        recentCard.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(recentCard, color: SFDesignTokens.hairlineBorder, width: recentCard.layer.borderWidth)
        recentList.axis = .vertical
        recentList.spacing = 0
        recentList.translatesAutoresizingMaskIntoConstraints = false
        recentCard.addSubview(recentList)
        NSLayoutConstraint.activate([
            recentList.topAnchor.constraint(equalTo: recentCard.topAnchor),
            recentList.bottomAnchor.constraint(equalTo: recentCard.bottomAnchor),
            recentList.leadingAnchor.constraint(equalTo: recentCard.leadingAnchor),
            recentList.trailingAnchor.constraint(equalTo: recentCard.trailingAnchor)
        ])
        recentSection.addArrangedSubview(recentCard)
    }

    public func reload(bookmarks: [SFBrowserBookmark], history: [SFBrowserHistoryItem]) {
        self.bookmarks = bookmarks
        self.recentItems = Array(history.prefix(4))
        favCountLabel.text = "\(bookmarks.count) 个站点"
        favCollection.isHidden = bookmarks.isEmpty
        emptyFavLabel.isHidden = !bookmarks.isEmpty
        favCollection.reloadData()
        updateFavGridMetrics(force: true)

        recentList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        recentSection.isHidden = recentItems.isEmpty
        for (idx, item) in recentItems.enumerated() {
            if idx > 0 {
                let div = UIView()
                div.backgroundColor = SFDesignTokens.hairlineBorder
                div.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                recentList.addArrangedSubview(div)
            }
            let row = SFDesignTokens.button()
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            let icon = UIImageView(image: UIImage(systemName: "clock", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)))
            icon.tintColor = .secondaryLabel
            icon.setContentHuggingPriority(.required, for: .horizontal)
            let tLbl = UILabel()
            tLbl.text = item.title
            tLbl.font = .systemFont(ofSize: 14, weight: .medium)
            tLbl.textColor = .label
            tLbl.lineBreakMode = .byTruncatingTail
            let hLbl = UILabel()
            hLbl.text = SFBrowserBookmark.shortHost(for: item.urlString)
            hLbl.font = .systemFont(ofSize: 12)
            hLbl.textColor = .secondaryLabel
            hLbl.setContentHuggingPriority(.required, for: .horizontal)
            let rs = UIStackView(arrangedSubviews: [icon, tLbl, hLbl])
            rs.axis = .horizontal
            rs.alignment = .center
            rs.spacing = 10
            rs.isUserInteractionEnabled = false
            rs.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(rs)
            NSLayoutConstraint.activate([
                rs.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
                rs.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
                rs.centerYAnchor.constraint(equalTo: row.centerYAnchor)
            ])
            row.addAction(UIAction { [weak self] _ in
                if let url = URL(string: item.urlString) {
                    self?.onSelectURL?(url)
                }
            }, for: .touchUpInside)
            recentList.addArrangedSubview(row)
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        updateFavGridMetrics(force: false)
    }

    private func updateFavGridMetrics(force: Bool) {
        let availW = max(1, bounds.width - 36)
        if !force && abs(availW - lastGridWidth) < 1 { return }
        lastGridWidth = availW
        let cols: Int
        if availW < 178 { cols = 1 }
        else if availW < 272 { cols = 2 }
        else if availW < 480 { cols = 3 }
        else if availW < 660 { cols = 4 }
        else { cols = 5 }
        let spacing: CGFloat = 10
        let cellW = floor((availW - spacing * CGFloat(cols - 1)) / CGFloat(cols))
        let cellH: CGFloat = 92
        favLayout.itemSize = CGSize(width: cellW, height: cellH)
        let rows = bookmarks.isEmpty ? 0 : Int(ceil(Double(bookmarks.count) / Double(cols)))
        favHeightConstraint.constant = rows == 0 ? 0 : (CGFloat(rows) * cellH + CGFloat(max(0, rows - 1)) * spacing)
        favLayout.invalidateLayout()
    }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        guard textField.markedTextRange == nil else { return false }
        textField.resignFirstResponder()
        onSubmitQuery?(textField.text ?? "")
        return true
    }

    // MARK: - UICollectionView

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        bookmarks.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: BrowserBookmarkCell.reuseID, for: indexPath) as! BrowserBookmarkCell
        cell.configure(bookmarks[indexPath.item])
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard bookmarks.indices.contains(indexPath.item) else { return }
        let bm = bookmarks[indexPath.item]
        if let url = URL(string: bm.urlString) {
            onSelectURL?(url)
        }
    }

    public func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard bookmarks.indices.contains(indexPath.item) else { return nil }
        let bm = bookmarks[indexPath.item]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(title: bm.title, children: [
                UIAction(title: "重命名", image: UIImage(systemName: "square.and.pencil")) { _ in
                    self?.onRenameBookmark?(bm)
                },
                UIAction(title: "复制链接", image: UIImage(systemName: "doc.on.doc")) { _ in
                    self?.onCopyBookmark?(bm)
                },
                UIAction(title: "移除收藏", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self?.onRemoveBookmark?(bm)
                }
            ])
        }
    }
}

private final class BrowserBookmarkCell: UICollectionViewCell {
    static let reuseID = "BrowserBookmarkCell"
    private let badge = UIView()
    private let monogram = UILabel()
    private let titleLbl = UILabel()
    private let hostLbl = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .secondarySystemGroupedBackground : .white }
        contentView.layer.cornerRadius = 14
        contentView.layer.cornerCurve = .continuous
        contentView.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(contentView, color: SFDesignTokens.hairlineBorder, width: contentView.layer.borderWidth)

        badge.layer.cornerRadius = 9
        badge.layer.cornerCurve = .continuous
        badge.translatesAutoresizingMaskIntoConstraints = false
        monogram.font = .systemFont(ofSize: 15, weight: .bold)
        monogram.textColor = .white
        monogram.textAlignment = .center
        monogram.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(monogram)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 32),
            badge.heightAnchor.constraint(equalToConstant: 32),
            monogram.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            monogram.centerYAnchor.constraint(equalTo: badge.centerYAnchor)
        ])

        titleLbl.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLbl.textColor = .label
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.numberOfLines = 1

        hostLbl.font = .systemFont(ofSize: 11.5)
        hostLbl.textColor = .secondaryLabel
        hostLbl.lineBreakMode = .byTruncatingTail
        hostLbl.numberOfLines = 1

        let s = UIStackView(arrangedSubviews: [badge, titleLbl, hostLbl])
        s.axis = .vertical
        s.alignment = .leading
        s.spacing = 2
        s.setCustomSpacing(8, after: badge)
        s.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            s.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            s.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func configure(_ bm: SFBrowserBookmark) {
        let hex = bm.badgeColorHex
        badge.backgroundColor = UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
        monogram.text = SFBrowserBookmark.monogram(title: bm.title, urlString: bm.urlString)
        titleLbl.text = bm.title
        let host = SFBrowserBookmark.shortHost(for: bm.urlString)
        hostLbl.text = host
        accessibilityLabel = "\(bm.title)，\(host)"
    }
}
