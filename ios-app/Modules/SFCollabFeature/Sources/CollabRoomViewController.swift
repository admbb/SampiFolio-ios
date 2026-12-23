import UIKit
import SFNetwork
import SFUIKitDesign

/// Full LAN / WSS Collaboration controller supporting:
/// - **Join tab**: Bonjour `_sampifolio._tcp` discovery, manual `wss://` or trusted-LAN token-free `ws://`, 6-digit room code, Bearer token, and QR payload paste.
/// - **Host tab**: Embedded native TCP 8787 WebSocket relay (`EmbeddedCollabHostServer`) + crisp `CoreImage` QR code + live member count + edit permission toggle.
public final class CollabRoomViewController: UIViewController, NetServiceDelegate {
    private let discovery = LanDiscoveryService()
    private let client = CollabWebSocketClient()
    private let hostServer = EmbeddedCollabHostServer()
    private var resolvingService: NetService?
    private var pendingServiceName: String?

    private let modeSeg = UISegmentedControl(items: ["加入房间", "创建房间"])
    private let joinContainer = UIStackView()
    private let hostContainer = UIStackView()

    // Join controls
    private let endpointField = UITextField()
    private let allowEdits = UISwitch()
    public private(set) var permitRoomEdits = false
    private let roomCodeField = UITextField()
    private let tokenField = UITextField()
    private let statusLabel = UILabel()
    private let listStack = UIStackView()

    // Host controls
    private let hostStatusLabel = UILabel()
    private let hostRoomCodeLabel = UILabel()
    private let hostAddressLabel = UILabel()
    private let hostMemberLabel = UILabel()
    private let qrImageView = UIImageView()
    private let hostAllowEdits = UISwitch()
    private let hostToggleBtn = UIButton(type: .system)
    private let hostCopyBtn = UIButton(type: .system)

    public var onRemoteEnvelope: ((Data) -> Void)?
    public var onConnected: ((String) -> Void)?
    public var onDisconnected: (() -> Void)?
    public private(set) var roomCode: String = ""

    public func send(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return }
        client.send(text)
    }

    public func disconnect() {
        client.disconnect()
        hostServer.stop()
    }

    public func showStatus(_ text: String) {
        statusLabel.text = text
        hostStatusLabel.text = text
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "局域网协作"
        allowEdits.onTintColor = SFDesignTokens.switchTint
        allowEdits.accessibilityLabel = "允许成员编辑"
        SFDesignTokens.styleForm(view)

        modeSeg.selectedSegmentIndex = 0
        modeSeg.accessibilityLabel = "协作模式"
        modeSeg.addAction(UIAction { [weak self] _ in
            self?.switchMode()
        }, for: .valueChanged)

        buildJoinSection()
        buildHostSection()

        let root = UIStackView(arrangedSubviews: [modeSeg, joinContainer, hostContainer])
        root.axis = .vertical
        root.spacing = 14
        root.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.addSubview(root)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            root.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 18),
            root.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            root.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 18),
            root.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -18),
            root.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36)
        ])

        switchMode()
        wireClientCallbacks()
        wireHostCallbacks()
        discovery.start()
    }

    private func switchMode() {
        let hosting = modeSeg.selectedSegmentIndex == 1
        joinContainer.isHidden = hosting
        hostContainer.isHidden = !hosting
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    private func buildJoinSection() {
        joinContainer.axis = .vertical
        joinContainer.spacing = 12

        let keyboardBar = UIToolbar()
        keyboardBar.sizeToFit()
        keyboardBar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]

        endpointField.placeholder = "wss://teacher.local:8787/ 或 ws://192.168.x.x:8787/"
        endpointField.accessibilityLabel = "协作房间地址"
        endpointField.text = UserDefaults.standard.string(forKey: "sf.collab.endpoint") ?? ""
        SFDesignTokens.styleInput(endpointField)
        endpointField.autocapitalizationType = .none
        endpointField.keyboardType = .URL
        endpointField.inputAccessoryView = keyboardBar

        roomCodeField.placeholder = "6 位房间码；留空创建房间"
        roomCodeField.accessibilityLabel = "6 位房间码"
        SFDesignTokens.styleInput(roomCodeField)
        roomCodeField.keyboardType = .numberPad
        roomCodeField.inputAccessoryView = keyboardBar

        tokenField.placeholder = "房间 Token（仅 WSS 使用，加密存 Keychain）"
        tokenField.accessibilityLabel = "房间 Token"
        tokenField.isSecureTextEntry = true
        SFDesignTokens.styleInput(tokenField)
        tokenField.inputAccessoryView = keyboardBar
        endpointField.addAction(UIAction { [weak self] _ in
            self?.tokenField.text = nil
        }, for: .editingChanged)
        if let address = endpointField.text, !address.isEmpty,
           let saved = KeychainStore.read(key: "collab-token." + address) ??
               (UserDefaults.standard.string(forKey: "sf.collab.endpoint") == address &&
                !UserDefaults.standard.bool(forKey: "sf.collab.endpoint.scoped") ? KeychainStore.read(key: "collab-token") : nil) {
            tokenField.text = saved
        }

        let scanBtn = UIButton(type: .system)
        scanBtn.setTitle("扫码加入", for: .normal)
        SFDesignTokens.styleActionButton(scanBtn)
        scanBtn.backgroundColor = SFDesignTokens.accentIndigo.withAlphaComponent(0.14)
        scanBtn.setTitleColor(SFDesignTokens.accentIndigo, for: .normal)
        scanBtn.layer.cornerRadius = SFDesignTokens.cornerControl
        scanBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        scanBtn.addAction(UIAction { [weak self] _ in self?.presentQRScanner() }, for: .touchUpInside)

        let pasteBtn = UIButton(type: .system)
        pasteBtn.setTitle("粘贴配对信息", for: .normal)
        SFDesignTokens.styleActionButton(pasteBtn)
        pasteBtn.backgroundColor = SFDesignTokens.subtleFill
        pasteBtn.setTitleColor(.label, for: .normal)
        pasteBtn.layer.cornerRadius = SFDesignTokens.cornerControl
        pasteBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        pasteBtn.addAction(UIAction { [weak self] _ in self?.pasteJoinPayload() }, for: .touchUpInside)

        let pairRow = SFAdaptiveActionStack(arrangedSubviews: [scanBtn, pasteBtn])
        pairRow.minimumHorizontalWidth = 280
        pairRow.spacing = 8
        pairRow.distribution = .fillEqually

        let joinBtn = UIButton(type: .system)
        joinBtn.setTitle("加入协作房间", for: .normal)
        SFDesignTokens.styleActionButton(joinBtn)
        joinBtn.backgroundColor = SFDesignTokens.primaryFill
        joinBtn.setTitleColor(.white, for: .normal)
        joinBtn.layer.cornerRadius = SFDesignTokens.cornerCard
        joinBtn.layer.cornerCurve = .continuous
        joinBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        joinBtn.addAction(UIAction { [weak self] _ in self?.connectManual() }, for: .touchUpInside)

        let leaveBtn = UIButton(type: .system)
        leaveBtn.setTitle("断开", for: .normal)
        SFDesignTokens.styleActionButton(leaveBtn)
        leaveBtn.backgroundColor = SFDesignTokens.accentRose.withAlphaComponent(0.14)
        leaveBtn.setTitleColor(SFDesignTokens.accentRose, for: .normal)
        leaveBtn.layer.cornerRadius = SFDesignTokens.cornerCard
        leaveBtn.layer.cornerCurve = .continuous
        leaveBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        leaveBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        leaveBtn.addAction(UIAction { [weak self] _ in
            self?.client.disconnect()
            self?.statusLabel.text = "已断开协作连接"
        }, for: .touchUpInside)

        let btnRow = SFAdaptiveActionStack(arrangedSubviews: [joinBtn, leaveBtn])
        btnRow.minimumHorizontalWidth = 280
        btnRow.spacing = 8

        statusLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = "支持 wss:// 中继或可信局域网内无 Token 的 ws://（TCP 8787）。仅限相同笔记本 ID 的兼容客户端。"

        listStack.axis = .vertical
        listStack.spacing = 8

        let editLabel = UILabel()
        editLabel.text = "创建房间时允许成员修改笔记"
        editLabel.font = .preferredFont(forTextStyle: .body)
        editLabel.adjustsFontForContentSizeCategory = true
        editLabel.numberOfLines = 0
        let editRow = UIStackView(arrangedSubviews: [editLabel, allowEdits])
        editRow.alignment = .center

        [endpointField, roomCodeField, tokenField, pairRow, editRow, btnRow, statusLabel, listStack].forEach {
            joinContainer.addArrangedSubview($0)
        }
    }

    private func buildHostSection() {
        hostContainer.axis = .vertical
        hostContainer.spacing = 14

        // QR & Room Code Card
        let qrCard = UIView()
        SFDesignTokens.styleContentSurface(qrCard)

        let qrBg = UIView()
        qrBg.backgroundColor = .white
        qrBg.layer.cornerRadius = 14
        qrBg.layer.borderWidth = 0.5
        qrBg.layer.borderColor = UIColor.black.withAlphaComponent(0.08).cgColor
        qrBg.translatesAutoresizingMaskIntoConstraints = false

        qrImageView.contentMode = .scaleAspectFit
        qrImageView.layer.magnificationFilter = .nearest
        qrImageView.isAccessibilityElement = true
        qrImageView.accessibilityLabel = "协作房间配对二维码"
        qrImageView.translatesAutoresizingMaskIntoConstraints = false
        qrBg.addSubview(qrImageView)

        hostRoomCodeLabel.text = "------"
        hostRoomCodeLabel.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .monospacedDigitSystemFont(ofSize: 32, weight: .bold))
        hostRoomCodeLabel.adjustsFontForContentSizeCategory = true
        hostRoomCodeLabel.textAlignment = .center
        hostRoomCodeLabel.textColor = SFDesignTokens.brandText
        hostRoomCodeLabel.accessibilityLabel = "房间码"

        hostAddressLabel.text = "点击下方启动本机 TCP 8787 协作主机"
        hostAddressLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 12.5, weight: .medium))
        hostAddressLabel.adjustsFontForContentSizeCategory = true
        hostAddressLabel.textAlignment = .center
        hostAddressLabel.textColor = .secondaryLabel
        hostAddressLabel.numberOfLines = 0

        hostMemberLabel.text = "在线成员：0 人"
        hostMemberLabel.font = .preferredFont(forTextStyle: .subheadline)
        hostMemberLabel.adjustsFontForContentSizeCategory = true
        hostMemberLabel.textAlignment = .center
        hostMemberLabel.textColor = SFDesignTokens.brandText

        let cardStack = UIStackView(arrangedSubviews: [qrBg, hostRoomCodeLabel, hostAddressLabel, hostMemberLabel])
        cardStack.axis = .vertical
        cardStack.alignment = .center
        cardStack.spacing = 10
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        qrCard.addSubview(cardStack)

        NSLayoutConstraint.activate([
            qrBg.widthAnchor.constraint(equalToConstant: 212),
            qrBg.heightAnchor.constraint(equalToConstant: 212),
            qrImageView.topAnchor.constraint(equalTo: qrBg.topAnchor, constant: 12),
            qrImageView.bottomAnchor.constraint(equalTo: qrBg.bottomAnchor, constant: -12),
            qrImageView.leadingAnchor.constraint(equalTo: qrBg.leadingAnchor, constant: 12),
            qrImageView.trailingAnchor.constraint(equalTo: qrBg.trailingAnchor, constant: -12),

            cardStack.topAnchor.constraint(equalTo: qrCard.topAnchor, constant: 20),
            cardStack.bottomAnchor.constraint(equalTo: qrCard.bottomAnchor, constant: -20),
            cardStack.leadingAnchor.constraint(equalTo: qrCard.leadingAnchor, constant: 16),
            cardStack.trailingAnchor.constraint(equalTo: qrCard.trailingAnchor, constant: -16)
        ])

        // Edit policy switch card
        let policyCard = UIView()
        SFDesignTokens.styleContentSurface(policyCard)

        let pLabel = UILabel()
        pLabel.text = "允许其他成员修改笔记"
        pLabel.font = .preferredFont(forTextStyle: .body)
        pLabel.adjustsFontForContentSizeCategory = true
        pLabel.numberOfLines = 0
        hostAllowEdits.onTintColor = SFDesignTokens.switchTint
        hostAllowEdits.accessibilityLabel = "允许成员编辑"
        hostAllowEdits.isOn = false
        hostAllowEdits.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.hostServer.allowEdits = self.hostAllowEdits.isOn
            self.permitRoomEdits = self.hostAllowEdits.isOn
        }, for: .valueChanged)
        let pRow = UIStackView(arrangedSubviews: [pLabel, hostAllowEdits])
        pRow.alignment = .center
        pRow.translatesAutoresizingMaskIntoConstraints = false
        policyCard.addSubview(pRow)
        NSLayoutConstraint.activate([
            pRow.topAnchor.constraint(equalTo: policyCard.topAnchor, constant: 12),
            pRow.bottomAnchor.constraint(equalTo: policyCard.bottomAnchor, constant: -12),
            pRow.leadingAnchor.constraint(equalTo: policyCard.leadingAnchor, constant: 14),
            pRow.trailingAnchor.constraint(equalTo: policyCard.trailingAnchor, constant: -14)
        ])

        hostToggleBtn.setTitle("启动本机协作主机 (8787)", for: .normal)
        SFDesignTokens.styleActionButton(hostToggleBtn)
        hostToggleBtn.backgroundColor = SFDesignTokens.primaryFill
        hostToggleBtn.setTitleColor(.white, for: .normal)
        hostToggleBtn.layer.cornerRadius = SFDesignTokens.cornerCard
        hostToggleBtn.layer.cornerCurve = .continuous
        hostToggleBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        hostToggleBtn.addAction(UIAction { [weak self] _ in self?.toggleHost() }, for: .touchUpInside)

        hostCopyBtn.setTitle("复制房间链接与房间码", for: .normal)
        SFDesignTokens.styleActionButton(hostCopyBtn)
        hostCopyBtn.backgroundColor = SFDesignTokens.subtleFill
        hostCopyBtn.setTitleColor(.label, for: .normal)
        hostCopyBtn.layer.cornerRadius = SFDesignTokens.cornerCard
        hostCopyBtn.layer.cornerCurve = .continuous
        hostCopyBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        hostCopyBtn.isEnabled = false
        hostCopyBtn.addAction(UIAction { [weak self] _ in
            guard let info = self?.hostServer.info else { return }
            UIPasteboard.general.string = info.qrPayloadJSON
            self?.hostStatusLabel.text = "✅ 已复制房间配对信息（可直接粘贴到另一台 iPad 加入）"
        }, for: .touchUpInside)

        hostStatusLabel.numberOfLines = 0
        hostStatusLabel.font = .preferredFont(forTextStyle: .footnote)
        hostStatusLabel.adjustsFontForContentSizeCategory = true
        hostStatusLabel.textColor = .secondaryLabel
        hostStatusLabel.text = "启动后将监听局域网 TCP 8787 并通过 Bonjour (_sampifolio._tcp) 广播；本机自动接入并同步当前笔记。"

        [qrCard, policyCard, hostToggleBtn, hostCopyBtn, hostStatusLabel].forEach {
            hostContainer.addArrangedSubview($0)
        }
    }

    private func wireClientCallbacks() {
        client.onMessage = { [weak self] data in
            self?.onRemoteEnvelope?(Data(data.utf8))
        }
        client.onConnected = { [weak self] in
            guard let self = self else { return }
            self.statusLabel.text = "已建立协作连接"
            self.onConnected?(self.roomCode)
        }
        client.onDisconnected = { [weak self] in self?.onDisconnected?() }
        client.onError = { [weak self] message in
            self?.statusLabel.text = message
            self?.hostStatusLabel.text = message
        }

        discovery.onServersChanged = { [weak self] services in
            guard let self = self else { return }
            self.listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            if services.isEmpty {
                if self.roomCode.isEmpty {
                    self.statusLabel.text = "暂未发现局域网协作房间（可切换「本机开房」或手动输入地址）"
                }
            } else {
                let heading = UILabel()
                heading.text = "已发现 \(services.count) 个协作服务（需手动确认连接）："
                heading.font = .preferredFont(forTextStyle: .footnote)
                heading.adjustsFontForContentSizeCategory = true
                heading.numberOfLines = 0
                heading.textColor = .secondaryLabel
                self.listStack.addArrangedSubview(heading)
                for s in services {
                    let b = UIButton(type: .system)
                    b.setTitle("• \(s.name) (\(s.domain))", for: .normal)
                    b.titleLabel?.font = .preferredFont(forTextStyle: .body)
                    b.titleLabel?.adjustsFontForContentSizeCategory = true
                    b.titleLabel?.numberOfLines = 0
                    b.contentHorizontalAlignment = .leading
                    b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                    b.accessibilityLabel = "解析并填入协作服务 \(s.name)"
                    SFDesignTokens.styleContentSurface(b)
                    b.setTitleColor(SFDesignTokens.brandText, for: .normal)
                    SFDesignTokens.padButton(b, vertical: 10, horizontal: 12)
                    b.configuration?.baseForegroundColor = SFDesignTokens.brandText
                    b.addAction(UIAction { [weak self] _ in
                        self?.resolveAndPopulate(service: s)
                    }, for: .touchUpInside)
                    self.listStack.addArrangedSubview(b)
                }
            }
        }
    }

    private func resolveAndPopulate(service: DiscoveredCollabService) {
        resolvingService?.stop()
        tokenField.text = nil
        pendingServiceName = service.name
        if service.name.hasPrefix("SampiFolio-"), service.name.count == 17 {
            roomCodeField.text = String(service.name.suffix(6))
        }
        statusLabel.text = "正在解析「\(service.name)」地址…"
        let netService = NetService(domain: service.domain, type: service.type, name: service.name)
        netService.delegate = self
        resolvingService = netService
        netService.resolve(withTimeout: 5.0)
    }

    public func netServiceDidResolveAddress(_ sender: NetService) {
        defer {
            sender.stop()
            if resolvingService === sender { resolvingService = nil }
        }
        let port = sender.port > 0 ? sender.port : Int(EmbeddedCollabHostServer.defaultPort)
        var resolvedHost: String?
        if let addresses = sender.addresses {
            for addrData in addresses {
                let ip = addrData.withUnsafeBytes { rawBuf -> String? in
                    guard let base = rawBuf.baseAddress else { return nil }
                    let sa = base.assumingMemoryBound(to: sockaddr.self)
                    guard sa.pointee.sa_family == UInt8(AF_INET) else { return nil }
                    var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    guard getnameinfo(
                        sa,
                        socklen_t(sa.pointee.sa_len),
                        &hostBuffer,
                        socklen_t(hostBuffer.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    ) == 0 else { return nil }
                    return String(cString: hostBuffer)
                }
                if let ip, CollabSecurityPolicy.isTrustedLocalHost(ip) {
                    resolvedHost = ip
                    break
                }
            }
        }
        if resolvedHost == nil, let hn = sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !hn.isEmpty {
            resolvedHost = hn
        }
        guard let host = resolvedHost,
              let url = URL(string: "ws://\(host):\(port)/"),
              CollabSecurityPolicy.isAllowedEndpoint(url) else {
            statusLabel.text = "❌ 未能解析「\(pendingServiceName ?? sender.name)」的有效局域网地址"
            return
        }
        endpointField.text = url.absoluteString
        statusLabel.text = "已解析服务地址：\(url.absoluteString)（请核对房间码后点击「加入协作房间」）"
    }

    public func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        sender.stop()
        if resolvingService === sender { resolvingService = nil }
        statusLabel.text = "❌ 无法解析「\(sender.name)」地址，请手动输入或扫码加入"
    }

    private func wireHostCallbacks() {
        hostServer.onStarted = { [weak self] info in
            guard let self = self else { return }
            self.hostRoomCodeLabel.text = info.roomCode
            self.hostAddressLabel.text = "\(info.urlString)\n同一 Wi-Fi 设备可扫码或搜索加入"
            self.qrImageView.image = CollabQRCodeGenerator.makeImage(from: info.qrPayloadJSON, size: 188)
            self.hostToggleBtn.setTitle("停止本机协作主机", for: .normal)
            self.hostToggleBtn.backgroundColor = SFDesignTokens.accentRose
            self.hostCopyBtn.isEnabled = true

            // Automatically join local host over loopback (token-free LAN ws://).
            self.roomCode = info.roomCode
            self.permitRoomEdits = self.hostAllowEdits.isOn
            if let localURL = URL(string: "ws://127.0.0.1:\(info.port)/") {
                _ = self.client.connect(to: localURL, authToken: nil)
            }
        }
        hostServer.onStopped = { [weak self] in
            guard let self = self else { return }
            self.hostRoomCodeLabel.text = "------"
            self.hostAddressLabel.text = "点击下方启动本机 TCP 8787 协作主机"
            self.qrImageView.image = nil
            self.hostToggleBtn.setTitle("启动本机协作主机 (8787)", for: .normal)
            self.hostToggleBtn.backgroundColor = SFDesignTokens.primaryFill
            self.hostCopyBtn.isEnabled = false
        }
        hostServer.onMemberCountChanged = { [weak self] count in
            self?.hostMemberLabel.text = "在线成员：\(count) 人"
        }
        hostServer.onStatusChanged = { [weak self] text in
            self?.hostStatusLabel.text = text
        }
    }

    private func toggleHost() {
        if hostServer.isRunning {
            client.disconnect()
            hostServer.stop()
        } else {
            hostServer.allowEdits = hostAllowEdits.isOn
            hostServer.start(port: EmbeddedCollabHostServer.defaultPort)
        }
    }

    private func presentQRScanner() {
        let scanner = CollabQRScannerViewController()
        scanner.onCodeScanned = { [weak self] payload in
            self?.applyJoinPayload(payload, autoConnect: true)
        }
        present(SFGlassPanelController(root: scanner, width: 540, keepBackground: true), animated: true)
    }

    private func pasteJoinPayload() {
        let raw = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        applyJoinPayload(raw, autoConnect: false)
    }

    private func applyJoinPayload(_ raw: String, autoConnect: Bool) {
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let url = dict["url"] as? String else {
            statusLabel.text = "未检测到有效的房间配对二维码信息"
            return
        }
        endpointField.text = url
        if let code = dict["room"] as? String, code.count == 6 {
            roomCodeField.text = code
        }
        tokenField.text = nil
        if autoConnect {
            statusLabel.text = "已扫码识别，正在连接…"
            connectManual()
        } else {
            statusLabel.text = "已填入配对信息，点击「加入协作房间」连接"
        }
    }

    private func connectManual() {
        let raw = endpointField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let token = tokenField.text?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let scheme = url.scheme?.lowercased(),
              CollabSecurityPolicy.isAllowedEndpoint(url),
              scheme == "wss" || (token ?? "").isEmpty else {
            statusLabel.text = "请输入有效的 wss:// 地址（或无 Token 的可信局域网 ws:// 地址）"
            return
        }
        let code = roomCodeField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard code.isEmpty || (code.count == 6 && code.allSatisfy({ $0.isASCII && $0.isNumber })) else {
            statusLabel.text = "请输入 6 位房间码，或留空创建房间"
            return
        }
        permitRoomEdits = code.isEmpty && allowEdits.isOn
        roomCode = code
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
        resolvingService?.stop()
        discovery.stop()
        client.disconnect()
        hostServer.stop()
    }
}
