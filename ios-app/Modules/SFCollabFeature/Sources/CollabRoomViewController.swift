import UIKit
import SFNetwork
import SFUIKitDesign

/// Full LAN / WSS Collaboration controller discovering Android `collab-server` via `_sampifolio._tcp`
/// plus manual URL, 6-digit room code, Bearer token, and encrypted WebSocket join/leave.
public final class CollabRoomViewController: UIViewController {
    private let discovery = LanDiscoveryService()
    private let client = CollabWebSocketClient()
    private let endpointField = UITextField()
    private let allowEdits = UISwitch()
    public private(set) var permitRoomEdits = false
    private let roomCodeField = UITextField()
    private let tokenField = UITextField()
    private let statusLabel = UILabel()
    private let listStack = UIStackView()

    public var onRemoteEnvelope: ((Data) -> Void)?
    public var onConnected: ((String) -> Void)?
    public var onDisconnected: (() -> Void)?
    public private(set) var roomCode: String = ""

    public func send(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return }
        client.send(text)
    }

    public func disconnect() { client.disconnect() }
    public func showStatus(_ text: String) { statusLabel.text = text }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "iPad 协作（WSS 中继）"
        view.backgroundColor = .systemGroupedBackground

        endpointField.placeholder = "wss://teacher.local:8787/"
        endpointField.text = UserDefaults.standard.string(forKey: "sf.collab.endpoint") ?? ""
        endpointField.borderStyle = .roundedRect
        endpointField.autocapitalizationType = .none
        endpointField.keyboardType = .URL

        roomCodeField.placeholder = "6 位房间码；留空创建房间"
        roomCodeField.borderStyle = .roundedRect
        roomCodeField.keyboardType = .numberPad

        tokenField.placeholder = "房间 Token（加密存入 Keychain）"
        tokenField.isSecureTextEntry = true
        tokenField.borderStyle = .roundedRect
        endpointField.addAction(UIAction { [weak self] _ in
            self?.tokenField.text = nil
        }, for: .editingChanged)
        if let address = endpointField.text, !address.isEmpty,
           let saved = KeychainStore.read(key: "collab-token." + address) ??
               (UserDefaults.standard.string(forKey: "sf.collab.endpoint") == address &&
                !UserDefaults.standard.bool(forKey: "sf.collab.endpoint.scoped") ? KeychainStore.read(key: "collab-token") : nil) {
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
        statusLabel.text = "加入后将同步当前整本笔记（含删除标记）。仅限相同笔记本 ID 的兼容 iPad 客户端；服务端须支持 TLS/WSS。房间码留空可创建房间。"

        listStack.axis = .vertical
        listStack.spacing = 8

        let editLabel = UILabel()
        editLabel.text = "创建房间时允许成员修改笔记"
        editLabel.numberOfLines = 0
        let editRow = UIStackView(arrangedSubviews: [editLabel, allowEdits])
        let stack = UIStackView(arrangedSubviews: [endpointField, roomCodeField, tokenField, editRow, btnRow, statusLabel, listStack])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])

        client.onMessage = { [weak self] data in
            self?.onRemoteEnvelope?(Data(data.utf8))
        }
        client.onConnected = { [weak self] in
            guard let self = self else { return }
            self.statusLabel.text = "已建立 WSS 连接"
            self.onConnected?(self.roomCode)
        }
        client.onDisconnected = { [weak self] in self?.onDisconnected?() }
        client.onError = { [weak self] message in self?.statusLabel.text = message }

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
                        self?.tokenField.text = nil
                        self?.endpointField.text = "wss://\(s.name).local:8787/ws"
                    }, for: .touchUpInside)
                    self.listStack.addArrangedSubview(b)
                }
            }
        }
        discovery.start()
    }

    private func connectManual() {
        let raw = endpointField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: raw), url.scheme?.lowercased() == "wss", url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, CollabSecurityPolicy.isAllowedEndpoint(url) else {
            statusLabel.text = "请输入有效的 wss:// 地址"
            return
        }
        let code = roomCodeField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard code.isEmpty || (code.count == 6 && code.allSatisfy({ $0.isASCII && $0.isNumber })) else {
            statusLabel.text = "请输入 6 位房间码，或留空创建房间"
            return
        }
        permitRoomEdits = code.isEmpty && allowEdits.isOn
        roomCode = code
        let token = tokenField.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(true, forKey: "sf.collab.endpoint.scoped")
        UserDefaults.standard.set(raw, forKey: "sf.collab.endpoint")
        if let t = token, !t.isEmpty {
            KeychainStore.save(key: "collab-token." + raw, value: t)
        } else {
            KeychainStore.delete(key: "collab-token." + raw)
        }
        if client.connect(to: url, authToken: token) {
            statusLabel.text = "已发起 WebSocket 连接：\(raw)"
        } else {
            statusLabel.text = "❌ 连接被拒绝，请检查 URL 或 TLS 策略"
        }
    }

    deinit {
        discovery.stop()
        client.disconnect()
    }
}
