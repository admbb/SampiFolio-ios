import UIKit
import SFUIKitDesign

/// Floating address-bar suggestion dropdown shown exclusively in `.editingAddress` mode (V21 §42.3).
public final class BrowserAddressDropdownView: UIView {
    private let chipScroll = UIScrollView()
    private let chipStack = UIStackView()
    private let chipDivider = UIView()
    private let listScroll = UIScrollView()
    private let listStack = UIStackView()

    public var onSelectURL: ((URL) -> Void)?
    public var onSubmitQuery: ((String) -> Void)?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .secondarySystemGroupedBackground : .white }
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: 6)

        chipScroll.showsHorizontalScrollIndicator = false
        chipScroll.translatesAutoresizingMaskIntoConstraints = false
        chipStack.axis = .horizontal
        chipStack.spacing = 6
        chipStack.alignment = .center
        chipStack.translatesAutoresizingMaskIntoConstraints = false
        chipScroll.addSubview(chipStack)
        NSLayoutConstraint.activate([
            chipScroll.heightAnchor.constraint(equalToConstant: 40),
            chipStack.topAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.topAnchor, constant: 6),
            chipStack.bottomAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.bottomAnchor, constant: -6),
            chipStack.leadingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.leadingAnchor, constant: 10),
            chipStack.trailingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.trailingAnchor, constant: -10)
        ])

        chipDivider.backgroundColor = SFDesignTokens.hairlineBorder
        chipDivider.translatesAutoresizingMaskIntoConstraints = false
        chipDivider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listStack.axis = .vertical
        listStack.spacing = 0
        listStack.translatesAutoresizingMaskIntoConstraints = false
        listScroll.addSubview(listStack)
        NSLayoutConstraint.activate([
            listStack.topAnchor.constraint(equalTo: listScroll.contentLayoutGuide.topAnchor),
            listStack.bottomAnchor.constraint(equalTo: listScroll.contentLayoutGuide.bottomAnchor),
            listStack.leadingAnchor.constraint(equalTo: listScroll.contentLayoutGuide.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: listScroll.contentLayoutGuide.trailingAnchor),
            listStack.widthAnchor.constraint(equalTo: listScroll.frameLayoutGuide.widthAnchor)
        ])

        let root = UIStackView(arrangedSubviews: [chipScroll, chipDivider, listScroll])
        root.axis = .vertical
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public func preferredHeight(maxAllowed: CGFloat) -> CGFloat {
        let chipH: CGFloat = chipScroll.isHidden ? 0 : 41
        let rowCount = CGFloat(listStack.arrangedSubviews.count)
        let listH = min(220, max(44, rowCount * 44))
        return min(max(44, maxAllowed), min(260, chipH + listH))
    }

    public func update(query: String, currentURL: String?, bookmarks: [SFBrowserBookmark], history: [SFBrowserHistoryItem]) {
        layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor

        // Horizontal bookmarks chip strip (hidden if empty)
        chipStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let hasFavs = !bookmarks.isEmpty
        chipScroll.isHidden = !hasFavs
        chipDivider.isHidden = !hasFavs
        let curKey = currentURL.flatMap(SFBrowserURLPolicy.canonicalKey(for:))
        for bm in bookmarks {
            let isCurrent = curKey != nil && SFBrowserURLPolicy.canonicalKey(for: bm.urlString) == curKey
            let chip = UIButton(type: .system)
            var cfg = UIButton.Configuration.filled()
            cfg.title = bm.title
            cfg.cornerStyle = .capsule
            cfg.baseBackgroundColor = isCurrent
                ? UIColor { $0.userInterfaceStyle == .dark ? SFDesignTokens.brandAccent.withAlphaComponent(0.24) : UIColor(red: 0xE8 / 255.0, green: 0xEF / 255.0, blue: 0xFA / 255.0, alpha: 1.0) }
                : SFDesignTokens.subtleFill
            cfg.baseForegroundColor = isCurrent ? SFDesignTokens.brandAccent : .label
            cfg.contentInsets = .init(top: 4, leading: 10, bottom: 4, trailing: 10)
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { inc in
                var out = inc; out.font = .systemFont(ofSize: 12, weight: .semibold); return out
            }
            chip.configuration = cfg
            chip.addAction(UIAction { [weak self] _ in
                if let url = URL(string: bm.urlString) {
                    self?.onSelectURL?(url)
                }
            }, for: .touchUpInside)
            chipStack.addArrangedSubview(chip)
        }

        // Filtered suggestions (bookmarks take priority over history)
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seen = Set<String>()
        var results: [(title: String, host: String, url: String, isStar: Bool)] = []

        for bm in bookmarks {
            let key = SFBrowserURLPolicy.canonicalKey(for: bm.urlString) ?? bm.urlString
            let host = SFBrowserBookmark.shortHost(for: bm.urlString)
            if needle.isEmpty || bm.title.lowercased().contains(needle) || host.lowercased().contains(needle) || bm.urlString.lowercased().contains(needle) {
                if seen.insert(key).inserted {
                    results.append((bm.title, host, bm.urlString, true))
                }
            }
        }
        for item in history {
            let key = SFBrowserURLPolicy.canonicalKey(for: item.urlString) ?? item.urlString
            let host = SFBrowserBookmark.shortHost(for: item.urlString)
            if needle.isEmpty || item.title.lowercased().contains(needle) || host.lowercased().contains(needle) || item.urlString.lowercased().contains(needle) {
                if seen.insert(key).inserted {
                    results.append((item.title, host, item.urlString, false))
                }
            }
        }

        let limited = Array(results.prefix(needle.isEmpty ? 4 : 6))
        if limited.isEmpty && !needle.isEmpty {
            let row = makeRow(symbol: "magnifyingglass", title: "搜索「\(query)」", subtitle: "回车使用 Bing 搜索") { [weak self] in
                self?.onSubmitQuery?(query)
            }
            listStack.addArrangedSubview(row)
        } else {
            for r in limited {
                let row = makeRow(symbol: r.isStar ? "star.fill" : "clock", tint: r.isStar ? UIColor(red: 0xF5 / 255.0, green: 0x9E / 255.0, blue: 0x0B / 255.0, alpha: 1.0) : .secondaryLabel, title: r.title, subtitle: r.host) { [weak self] in
                    if let url = URL(string: r.url) {
                        self?.onSelectURL?(url)
                    }
                }
                listStack.addArrangedSubview(row)
            }
        }
    }

    private func makeRow(symbol: String, tint: UIColor = .secondaryLabel, title: String, subtitle: String, action: @escaping () -> Void) -> UIButton {
        let btn = UIButton(type: .system)
        btn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        icon.tintColor = tint
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let tLbl = UILabel()
        tLbl.text = title
        tLbl.font = .systemFont(ofSize: 13.5, weight: .medium)
        tLbl.textColor = .label
        tLbl.lineBreakMode = .byTruncatingTail
        let sLbl = UILabel()
        sLbl.text = subtitle
        sLbl.font = .systemFont(ofSize: 12)
        sLbl.textColor = .secondaryLabel
        sLbl.setContentHuggingPriority(.required, for: .horizontal)
        let st = UIStackView(arrangedSubviews: [icon, tLbl, sLbl])
        st.axis = .horizontal
        st.alignment = .center
        st.spacing = 8
        st.isUserInteractionEnabled = false
        st.translatesAutoresizingMaskIntoConstraints = false
        btn.addSubview(st)
        NSLayoutConstraint.activate([
            st.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 12),
            st.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -12),
            st.centerYAnchor.constraint(equalTo: btn.centerYAnchor)
        ])
        btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return btn
    }
}
