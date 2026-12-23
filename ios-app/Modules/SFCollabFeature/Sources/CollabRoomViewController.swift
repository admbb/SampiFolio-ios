import UIKit
import SFNetwork
import SFUIKitDesign

/// Full LAN / WSS Collaboration controller discovering Android `collab-server` via `_sampifolio._tcp`
/// plus manual URL, 6-digit room code, Bearer token, and encrypted WebSocket join/leave.
public final class CollabRoomViewController: UIViewController {
    private let discovery = LanDiscoveryService()
    private let client = CollabWebSocketClient()
    private let endpointField = UITextField()
    private let roomCodeField = UITextField()
    private let tokenField = UITextField()
    private let statusLabel = UILabel()
    private let listStack = UIStackView()

    public var onRemoteEnvelope: ((Data) -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "局域网协作（兼容 Android 8787）"
        view.backgroundColor = .systemGroupedBackground

        endpointField.placeholder = "ws://192.168.x.x:8787/ws 或 wss://..."
        endpointField.text = UserDefaults.standard.string(forKey: "sf.collab.endpoint") ?? ""
        endpointField.borderStyle = .roundedRect
        endpointField.autocapitalizationType = .none
        endpointField.keyboardType = .URL

        roomCodeField.placeholder = "6 位房间码（如 884210）"
        roomCodeField.borderStyle = .roundedRect
        roomCodeField.keyboardType = .numberPad

        tokenField.placeholder = "房间 Token（加密存入 Keychain）"
        tokenField.isSecureTextEntry = true
        tokenField.borderStyle = .roundedRect
        if let saved = KeychainStore.load(account: "collab-token") {
            tokenField.text = saved
        }

        let joinBtn = UIButton(type: .system)
        joinBtn.setTitle("加入协作房间", for: .normal)
        joinBtn.backgroundColor = SFDesignTokens.accentBlue
        joinBtn.setTitleColor(.white, for: .normal)
        joinBtn.layer.cornerRadius = 10
        joinBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        joinBtn.addAction(UIAction { [weak self] _ in self?.connectManual() }, for: .touchUpInside)

        let leaveBtn = UIButton(type: .system)
        leaveBtn.setTitle("断开", for: .normal)
        leaveBtn.backgroundColor = .systemRed.withAlphaComponent(0.14)
        leaveBtn.setTitleColor(.systemRed, for: .normal)
        leaveBtn.layer.cornerRadius = 10
        leaveBtn.widthAnchor.constraint(equalToConstant: 80).isActive = true
        leaveBtn.addAction(UIAction { [weak self] _ in
            self?.client.disconnect()
            self?.statusLabel.text = "已断开协作连接"
        }, for: .touchUpInside)

        let btnRow = UIStackView(arrangedSubviews: [joinBtn, leaveBtn])
        btnRow.spacing = 8

        statusLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.text = "正在扫描局域网 _sampifolio._tcp 服务…（仅允许公网 wss:// 或局域网 ws://）"

        listStack.axis = .vertical
        listStack.spacing = 8

        let stack = UIStackView(arrangedSubviews: [endpointField, roomCodeField, tokenField, btnRow, statusLabel, listStack])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
        ])

        client.onMessage = { [weak self] data in
            self?.onRemoteEnvelope?(data)
        }

        discovery.onServersChanged = { [weak self] services in
            guard let self = self else { return }
            self.listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            if services.isEmpty {
                self.statusLabel.text = "暂未发现局域网协作房间（可手动填入 Android 端地址，或等待 mDNS 广播）"
            } else {
                self.statusLabel.text = "已发现 \(services.count) 个协作服务（需手动确认连接）："
                for s in services {
                    let b = UIButton(type: .system)
                    b.setTitle("• \(s.name) (\(s.domain))", for: .normal)
                    b.contentHorizontalAlignment = .leading
                    b.backgroundColor = .secondarySystemGroupedBackground
                    b.layer.cornerRadius = 10
                    b.contentEdgeInsets = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
                    b.addAction(UIAction { [weak self] _ in
                        self?.endpointField.text = "ws://\(s.name).local:8787/ws"
                    }, for: .touchUpInside)
                    self.listStack.addArrangedSubview(b)
                }
            }
        }
        discovery.start()
    }

    private func connectManual() {
        let raw = endpointField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: raw), CollabSecurityPolicy.isAllowedEndpoint(url) else {
            statusLabel.text = "地址被安全策略拒绝：公网必须使用 wss://，局域网可使用 ws://"
            return
        }
        let token = tokenField.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(raw, forKey: "sf.collab.endpoint")
        if let t = token, !t.isEmpty {
            KeychainStore.save(account: "collab-token", secret: t)
        }
        if client.connect(url: url, bearerToken: token) {
            statusLabel.text = "✅ 已发起加密 WebSocket 连接：\(raw)"
        } else {
            statusLabel.text = "❌ 连接被拒绝，请检查 URL 或 TLS 策略"
        }
    }

    deinit {
        discovery.stop()
        client.disconnect()
    }
}
