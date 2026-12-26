import UIKit
import SFUIKitDesign

/// Dedicated pure-UIKit launcher for video, web reference, and Slidev courseware links.
/// Supports clipboard HTTPS extraction, launch mode routing, local video picking, and persisted history.
final class VideoLauncherViewController: UIViewController {
    enum LaunchMode: Int, Codable {
        case auto = 0
        case webWindow = 1
        case slidev = 2
    }

    struct HistoryItem: Codable, Equatable {
        let urlString: String
        let modeRaw: Int
        let addedAt: Date
    }

    private static let historyKey = "sf.video.history"
    private static let maxHistory = 15

    var onLaunchURL: ((URL, LaunchMode) -> Void)?
    var onPickLocalVideo: (() -> Void)?

    private let urlField = UITextField()
    private let modeSeg = UISegmentedControl(items: ["自动判断", "网页浮窗", "Slidev 批注"])
    private let coverCard = UIView()
    private let coverImageView = UIImageView()
    private let coverTitleLabel = UILabel()
    private let statusLabel = UILabel()
    private let historyStack = UIStackView()
    private var history: [HistoryItem] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "视频与网页浮窗"
        SFDesignTokens.styleForm(view)

        history = Self.loadHistory()

        urlField.placeholder = "https://...（MP4 / M3U8 / 网页 / Slidev）"
        SFDesignTokens.styleInput(urlField)
        urlField.keyboardType = .URL
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.clearButtonMode = .whileEditing
        urlField.accessibilityLabel = "视频或网页 HTTPS 链接"
        urlField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        let pasteBtn = SFDesignTokens.button()
        pasteBtn.setTitle("从剪贴板提取链接", for: .normal)
        pasteBtn.setImage(UIImage(systemName: "doc.on.clipboard"), for: .normal)
        SFDesignTokens.styleActionButton(pasteBtn)
        pasteBtn.backgroundColor = SFDesignTokens.subtleFill
        pasteBtn.setTitleColor(.label, for: .normal)
        pasteBtn.tintColor = SFDesignTokens.brandAccent
        pasteBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        pasteBtn.addAction(UIAction { [weak self] _ in self?.extractFromClipboard() }, for: .touchUpInside)

        let localBtn = SFDesignTokens.button()
        localBtn.setTitle("选择本地视频", for: .normal)
        localBtn.setImage(UIImage(systemName: "folder"), for: .normal)
        SFDesignTokens.styleActionButton(localBtn)
        localBtn.backgroundColor = SFDesignTokens.subtleFill
        localBtn.setTitleColor(.label, for: .normal)
        localBtn.tintColor = SFDesignTokens.brandAccent
        localBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        localBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let cb = self.onPickLocalVideo
            self.dismiss(animated: true) { cb?() }
        }, for: .touchUpInside)

        let quickRow = UIStackView(arrangedSubviews: [pasteBtn, localBtn])
        quickRow.spacing = 8
        quickRow.distribution = .fillEqually

        modeSeg.selectedSegmentIndex = 0
        let modeHint = UILabel()
        modeHint.text = "自动判断：.mp4/.m3u8/.mov/.m4v 使用原生硬件播放器浮窗，其余 HTTPS 地址打开网页浮窗；Slidev 模式下每页自动绑定独立批注层。"
        modeHint.font = .preferredFont(forTextStyle: .footnote)
        modeHint.textColor = .secondaryLabel
        modeHint.numberOfLines = 0

        let openBtn = SFDesignTokens.button()
        var openConfig = UIButton.Configuration.filled()
        openConfig.title = "打开浮窗"
        openConfig.image = UIImage(systemName: "play.fill")
        openConfig.imagePadding = 6
        openConfig.baseBackgroundColor = SFDesignTokens.actionFill
        openConfig.baseForegroundColor = SFDesignTokens.onActionFill
        openConfig.cornerStyle = .fixed
        openConfig.background.cornerRadius = SFDesignTokens.cornerControl
        openConfig.titleLineBreakMode = .byWordWrapping
        openConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var result = incoming
            result.font = .preferredFont(forTextStyle: .subheadline)
            return result
        }
        openBtn.configuration = openConfig
        openBtn.titleLabel?.adjustsFontForContentSizeCategory = true
        openBtn.titleLabel?.numberOfLines = 0
        openBtn.configurationUpdateHandler = { button in
            let targetBg: UIColor
            let targetFg: UIColor
            if !button.isEnabled {
                targetBg = SFDesignTokens.actionFill.withAlphaComponent(0.38)
                targetFg = SFDesignTokens.onActionFill.withAlphaComponent(0.75)
            } else if button.isHighlighted {
                targetBg = SFDesignTokens.actionFillPressed
                targetFg = SFDesignTokens.onActionFill
            } else {
                targetBg = SFDesignTokens.actionFill
                targetFg = SFDesignTokens.onActionFill
            }
            if button.configuration?.baseBackgroundColor != targetBg {
                button.configuration?.baseBackgroundColor = targetBg
            }
            if button.configuration?.baseForegroundColor != targetFg {
                button.configuration?.baseForegroundColor = targetFg
            }
        }
        openBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        openBtn.addAction(UIAction { [weak self] _ in self?.launchCurrentInput() }, for: .touchUpInside)

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.text = "支持粘贴含分享文案的文本，将自动提取其中的 HTTPS 链接。"

        let historyHeader = UIStackView()
        historyHeader.alignment = .center
        let hLabel = SFGlassComponents.section("最近打开")
        let clearBtn = SFDesignTokens.button()
        clearBtn.setTitle("清空历史", for: .normal)
        clearBtn.setImage(UIImage(systemName: "trash"), for: .normal)
        clearBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        clearBtn.tintColor = .systemRed
        clearBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        clearBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.history.removeAll()
            Self.saveHistory(self.history)
            self.reloadHistory()
        }, for: .touchUpInside)
        historyHeader.addArrangedSubview(hLabel)
        historyHeader.addArrangedSubview(UIView())
        historyHeader.addArrangedSubview(clearBtn)

        historyStack.axis = .vertical
        historyStack.spacing = 8

        coverCard.isHidden = true
        coverCard.layer.cornerRadius = SFDesignTokens.cornerCard
        SFDesignTokens.setBorder(coverCard)
        coverCard.layer.cornerCurve = .continuous
        coverCard.clipsToBounds = true
        coverCard.backgroundColor = UIColor { traits in
            let color = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traits)
            return color.withAlphaComponent(traits.accessibilityContrast == .high || UIAccessibility.isReduceTransparencyEnabled ? 1 : 0.83)
        }
        coverImageView.contentMode = .scaleAspectFill
        coverImageView.clipsToBounds = true
        coverImageView.layer.cornerRadius = 8
        coverImageView.layer.cornerCurve = .continuous
        coverImageView.widthAnchor.constraint(equalToConstant: 88).isActive = true
        coverImageView.heightAnchor.constraint(equalToConstant: 56).isActive = true
        coverTitleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        coverTitleLabel.numberOfLines = 2
        let coverRow = UIStackView(arrangedSubviews: [coverImageView, coverTitleLabel])
        coverRow.spacing = 10
        coverRow.alignment = .center
        coverRow.translatesAutoresizingMaskIntoConstraints = false
        coverCard.addSubview(coverRow)
        NSLayoutConstraint.activate([
            coverRow.topAnchor.constraint(equalTo: coverCard.topAnchor, constant: 8),
            coverRow.bottomAnchor.constraint(equalTo: coverCard.bottomAnchor, constant: -8),
            coverRow.leadingAnchor.constraint(equalTo: coverCard.leadingAnchor, constant: 8),
            coverRow.trailingAnchor.constraint(equalTo: coverCard.trailingAnchor, constant: -10)
        ])

        let stack = UIStackView(arrangedSubviews: [
            SFGlassComponents.section("链接地址", icon: "globe", tint: SFDesignTokens.brandAccent),
            urlField,
            quickRow,
            coverCard,
            SFGlassComponents.section("打开方式", icon: "play.circle", tint: SFDesignTokens.brandAccent),
            modeSeg,
            modeHint,
            openBtn,
            statusLabel,
            historyHeader,
            historyStack
        ])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])

        reloadHistory()
    }

    private func extractFromClipboard() {
        let raw = UIPasteboard.general.string ?? ""
        guard let extracted = Self.extractFirstHTTPSURL(from: raw) else {
            statusLabel.text = "剪贴板中未找到有效的 HTTPS 链接。"
            return
        }
        let douyinTitle = DouyinShare.extractTitle(from: raw)
        urlField.text = extracted.absoluteString
        statusLabel.text = "已提取链接：\(douyinTitle ?? extracted.host ?? extracted.absoluteString)"
        if let t = douyinTitle {
            coverTitleLabel.text = t
            coverCard.isHidden = false
        }
        Task { @MainActor [weak self] in
            let resolved = DouyinShare.isDouyinURL(extracted) ? await DouyinShare.resolveShortLink(extracted) : extracted
            guard let self = self else { return }
            self.urlField.text = resolved.absoluteString
            let meta = await VideoCoverResolver.resolve(url: resolved)
            if let img = meta.coverImage {
                self.coverImageView.image = img
                self.coverCard.isHidden = false
            }
            if let t = meta.title, !t.isEmpty {
                self.coverTitleLabel.text = t
                self.coverCard.isHidden = false
            }
        }
    }

    private func launchCurrentInput() {
        let raw = urlField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = Self.validatedHTTPSURL(from: raw) else {
            statusLabel.text = "请输入有效的 HTTPS 链接。"
            return
        }
        let mode = LaunchMode(rawValue: modeSeg.selectedSegmentIndex) ?? .auto
        launch(url: url, mode: mode)
    }

    private func launch(url: URL, mode: LaunchMode) {
        let entry = HistoryItem(urlString: url.absoluteString, modeRaw: mode.rawValue, addedAt: Date())
        history.removeAll { $0.urlString == entry.urlString }
        history.insert(entry, at: 0)
        if history.count > Self.maxHistory {
            history = Array(history.prefix(Self.maxHistory))
        }
        Self.saveHistory(history)
        dismiss(animated: true) { [onLaunchURL] in
            onLaunchURL?(url, mode)
        }
    }

    private func reloadHistory() {
        historyStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if history.isEmpty {
            let empty = UILabel()
            empty.text = "暂无历史记录。"
            empty.font = .preferredFont(forTextStyle: .footnote)
            empty.textColor = .secondaryLabel
            historyStack.addArrangedSubview(empty)
            return
        }

        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        var rows: [UIView] = []
        for (idx, item) in history.enumerated() {
            let mode = LaunchMode(rawValue: item.modeRaw) ?? .auto
            let iconName: String
            let badge: String
            switch mode {
            case .slidev:
                iconName = "rectangle.on.rectangle.angled"
                badge = "Slidev"
            case .webWindow:
                iconName = "globe"
                badge = "网页"
            case .auto:
                let ext = URL(string: item.urlString)?.pathExtension.lowercased() ?? ""
                let isMedia = ["mp4", "m3u8", "mov", "m4v"].contains(ext)
                iconName = isMedia ? "play.circle" : "globe"
                badge = isMedia ? "直链视频" : "自动"
            }

            let host = URL(string: item.urlString)?.host ?? item.urlString
            let ago = formatter.localizedString(for: item.addedAt, relativeTo: Date())
            let row = SFGlassComponents.navigation(
                "\(host) · \(badge) · \(ago)",
                icon: iconName,
                iconTint: SFDesignTokens.brandAccent,
                subtitle: item.urlString
            ) { [weak self] in
                guard let url = Self.validatedHTTPSURL(from: item.urlString) else { return }
                self?.launch(url: url, mode: mode)
            }
            row.menu = UIMenu(children: [
                UIAction(title: "填入输入框", image: UIImage(systemName: "arrow.up.right")) { [weak self] _ in
                    self?.urlField.text = item.urlString
                    self?.modeSeg.selectedSegmentIndex = mode.rawValue
                },
                UIAction(title: "删除此记录", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    guard let self = self, self.history.indices.contains(idx) else { return }
                    self.history.remove(at: idx)
                    Self.saveHistory(self.history)
                    self.reloadHistory()
                }
            ])
            rows.append(row)
        }
        historyStack.addArrangedSubview(SFGlassComponents.card(rows, displayScale: traitCollection.displayScale))
    }

    static func validatedHTTPSURL(from raw: String) -> URL? {
        guard let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              url.host != nil else { return nil }
        return url
    }

    static func extractFirstHTTPSURL(from text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in detector.matches(in: text, options: [], range: range) {
            if let url = match.url, url.scheme?.lowercased() == "https", url.host != nil {
                return url
            }
        }
        return nil
    }

    private static func loadHistory() -> [HistoryItem] {
        guard let data = UserDefaults.standard.data(forKey: historyKey),
              let items = try? JSONDecoder().decode([HistoryItem].self, from: data) else {
            return []
        }
        return items
    }

    private static func saveHistory(_ items: [HistoryItem]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: historyKey)
    }
}
