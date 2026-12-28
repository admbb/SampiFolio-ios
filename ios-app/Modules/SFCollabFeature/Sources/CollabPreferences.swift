import UIKit
import SFNetwork
import SFUIKitDesign

extension Notification.Name {
    static let sfCollabPreferencesChanged = Notification.Name("sf.collab.preferences.changed")
}

struct CollabPreferences {
    enum TokenEdit { case keep, replace(String), clear }
    var defaults: UserDefaults = .standard
    var credentials: SFSettingsCredentials = .live
    private let addressKey = "sf.collab.endpoint"
    private let scopedKey = "sf.collab.endpoint.scoped"
    var address: String { defaults.string(forKey: addressKey) ?? "" }

    static func validated(_ raw: String) -> URL? {
        guard !raw.contains("\\"), raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let url = URL(string: raw), url.query == nil, CollabSecurityPolicy.isAllowedEndpoint(url) else { return nil }
        return url
    }

    func token(for raw: String) throws -> String? {
        guard Self.validated(raw)?.scheme?.lowercased() == "wss" else { return nil }
        if let saved = try credentials.read("collab-token." + raw) { return saved }
        guard address == raw, !defaults.bool(forKey: scopedKey) else { return nil }
        return try credentials.read("collab-token")
    }

    func save(address raw: String, edit: TokenEdit) throws {
        guard let url = Self.validated(raw) else { throw invalidAddress }
        let secure = url.scheme?.lowercased() == "wss"
        if !secure, case .replace = edit { throw invalidAddress }
        let previous = address
        // Preserve the legacy credential only under its original, validated endpoint.
        if !defaults.bool(forKey: scopedKey), Self.validated(previous)?.scheme?.lowercased() == "wss",
           try credentials.read("collab-token." + previous) == nil,
           let legacy = try credentials.read("collab-token"), !legacy.isEmpty {
            try credentials.replace("collab-token." + previous, with: legacy)
        }
        if secure {
            let account = "collab-token." + raw
            switch edit {
            case .keep: _ = try credentials.read(account)
            case .replace(let token): try credentials.replace(account, with: token)
            case .clear: try credentials.replace(account, with: nil)
            }
        }
        defaults.set(true, forKey: scopedKey)
        defaults.set(raw, forKey: addressKey)
    }

    private var invalidAddress: NSError {
        NSError(domain: "CollabPreferences", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "请输入 WSS 地址，或不带 Token 的可信局域网 WS 地址。地址不能含账户、查询或片段。"])
    }
}

public final class CollabPreferencesView: UIStackView {
    private let quality = UISegmentedControl(items: CollabViewerQuality.allCases.map(\.displayName))
    private let endpoint = UITextField()
    private let token = UITextField()
    private let status = SFGlassComponents.label("", .footnote, color: .secondaryLabel)
    private let tokenStatus = SFGlassComponents.label("", .footnote, color: .secondaryLabel)
    private let store = CollabPreferences()
    private var dirty = false
    private var conflict = false
    private var generation = 0
    private lazy var clear: UIButton = SFGlassComponents.action("清除该地址的 Token") { [weak self] in
        self?.confirm.isHidden = false
    }
    private lazy var confirm: UIStackView = SFGlassComponents.vertical([
        SFGlassComponents.action("确认清除") { [weak self] in self?.save(clear: true) },
        SFGlassComponents.action("取消") { [weak self] in self?.confirm.isHidden = true }
    ], gap: 6)
    private lazy var reloadButton: UIButton = SFGlassComponents.action("放弃草稿并重新载入") { [weak self] in self?.reload() }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .vertical
        spacing = 10
        quality.accessibilityIdentifier = "settings.collaboration.quality"
        quality.accessibilityLabel = "浏览器观摩画质"
        quality.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        quality.addAction(UIAction { [weak self] _ in
            guard let self, let value = CollabViewerQuality(rawValue: self.quality.selectedSegmentIndex),
                  value != CollabViewerQuality.current else { return }
            CollabViewerQuality.current = value
        }, for: .valueChanged)
        addArrangedSubview(SFGlassComponents.label("浏览器观摩画质 · 即时生效", .headline))
        addArrangedSubview(quality)
        addArrangedSubview(SFGlassComponents.label("默认协作服务器", .headline))
        addArrangedSubview(SFGlassComponents.label("用于下次加入或中继主持，不影响当前连接。可信局域网 WS 无需 Token。", .footnote, color: .secondaryLabel))
        endpoint.accessibilityIdentifier = "settings.collaboration.endpoint"
        endpoint.accessibilityLabel = "默认协作服务器地址"
        endpoint.placeholder = "wss://teacher.local:8787/"
        endpoint.keyboardType = .URL
        token.accessibilityIdentifier = "settings.collaboration.token"
        token.accessibilityLabel = "新房间 Token"
        token.placeholder = "WSS Token（留空保留）"
        token.isSecureTextEntry = true
        for input in [endpoint, token] {
            SFDesignTokens.styleInput(input)
            input.autocapitalizationType = .none
            input.autocorrectionType = .no
            input.addAction(UIAction { [weak self, weak input] _ in
                guard let self else { return }
                self.dirty = true
                self.reloadButton.isHidden = false
                self.confirm.isHidden = true
                if !self.conflict { self.status.text = "尚未保存" }
                if input === self.endpoint { self.token.text = nil; self.refreshStatus() }
            }, for: .editingChanged)
            addArrangedSubview(input)
        }
        let save = SFGlassComponents.action("保存服务器设置") { [weak self] in self?.save(clear: false) }
        save.accessibilityIdentifier = "settings.collaboration.save"
        status.accessibilityIdentifier = "settings.collaboration.status"
        [tokenStatus, clear, confirm, save, status, reloadButton].forEach { addArrangedSubview($0) }
        NotificationCenter.default.addObserver(self, selector: #selector(updateQuality), name: .sfCollabViewerQualityDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(externalEdit(_:)), name: .sfCollabPreferencesChanged, object: nil)
        updateQuality()
        reload()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { token.text = nil; confirm.isHidden = true }
    }

    @objc private func updateQuality() { quality.selectedSegmentIndex = CollabViewerQuality.current.rawValue }

    @objc private func externalEdit(_ note: Notification) {
        guard note.object as? CollabPreferencesView !== self else { return }
        if !dirty { reload(); return }
        conflict = true
        token.text = nil
        confirm.isHidden = true
        status.text = SFSettingsCredentials.Failure.stale.localizedDescription
    }

    private var address: String { (endpoint.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private func reload() {
        dirty = false
        conflict = false
        endpoint.text = store.address
        token.text = nil
        status.text = nil
        reloadButton.isHidden = true
        refreshStatus()
    }

    private func refreshStatus() {
        generation += 1
        let ticket = generation
        let raw = address
        let storage = store
        confirm.isHidden = true
        clear.isHidden = true
        token.isEnabled = CollabPreferences.validated(raw)?.scheme?.lowercased() == "wss"
        guard token.isEnabled else { tokenStatus.text = "仅 WSS 支持房间 Token"; return }
        tokenStatus.text = "正在检查 Token…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try storage.token(for: raw) != nil }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == ticket else { return }
                switch result {
                case .success(let exists):
                    self.tokenStatus.text = exists ? "该地址已存 Token" : "该地址未配置 Token"
                    self.clear.isHidden = !exists
                case .failure(let error):
                    self.tokenStatus.text = error.localizedDescription
                    self.reloadButton.isHidden = false
                }
            }
        }
    }

    private func save(clear: Bool) {
        guard !conflict else { return }
        endEditing(true)
        do {
            let value = token.text ?? ""
            let edit: CollabPreferences.TokenEdit = clear ? .clear : (value.isEmpty ? .keep : .replace(value))
            try store.save(address: address, edit: edit)
            reload()
            status.text = clear ? "已保存地址并清除 Token" : "已保存，下次连接生效"
            NotificationCenter.default.post(name: .sfCollabPreferencesChanged, object: self)
        } catch {
            status.text = error.localizedDescription
        }
        UIAccessibility.post(notification: .announcement, argument: status.text)
    }
}
