import UIKit
import Darwin
import Network
import SFNetwork
import SFUIKitDesign

public extension Notification.Name {
    static let sfCollabViewerQualityDidChange = Notification.Name("sf.collab.viewerQuality.didChange")
}

/// 4-tier live browser viewer quality preset (persisted in UserDefaults).
public enum CollabViewerQuality: Int, CaseIterable, Sendable {
    case standard = 0 // 1.25x JPEG 0.82 -> 0.72 (>600 KiB)
    case hd = 1       // 1.50x JPEG 0.88 -> 0.80 (>1.2 MiB)
    case ultra = 2    // 2.00x JPEG 0.92 (no downgrade)
    case lossless = 3 // 2.00x PNG lossless

    public static let defaultsKey = "sf.collab.viewerQuality"

    public var displayName: String {
        switch self {
        case .standard: return "标准"
        case .hd: return "高清"
        case .ultra: return "超清"
        case .lossless: return "无损"
        }
    }

    public var renderScale: CGFloat {
        switch self {
        case .standard: return 1.25
        case .hd: return 1.50
        case .ultra, .lossless: return 2.00
        }
    }

    public static var current: CollabViewerQuality {
        get { CollabViewerQuality(rawValue: UserDefaults.standard.integer(forKey: defaultsKey)) ?? .standard }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            NotificationCenter.default.post(name: .sfCollabViewerQualityDidChange, object: newValue)
        }
    }
}

/// Unified session state driving badge, primary actions, cross-tab lock, and idle timer (V20 §37.2).
public enum CollabSessionState: Equatable {
    case idle
    case connecting
    case creating
    case connectedMember(room: String, memberCount: Int?, webViewers: Int)
    case connectedHost(room: String, memberCount: Int?, webViewers: Int, isEmbedded: Bool)
    case reconnectingHost(room: String, isEmbedded: Bool)
    case disconnecting
    case failed(reason: String)

    public var isActive: Bool {
        switch self {
        case .idle, .failed: return false
        default: return true
        }
    }
}

struct CollabTransferRateMeter {
    private var lastSent: UInt64 = 0
    private var lastReceived: UInt64 = 0
    private var lastTimestamp: TimeInterval?
    private var up: Double = 0
    private var down: Double = 0
    mutating func sample(sent: UInt64, received: UInt64, timestamp: TimeInterval) -> (Double, Double) {
        guard let previous = lastTimestamp else {
            lastTimestamp = timestamp; lastSent = sent; lastReceived = received
            return (0, 0)
        }
        let dt = max(0.1, timestamp - previous)
        let ds = sent >= lastSent ? sent - lastSent : sent
        let dr = received >= lastReceived ? received - lastReceived : received
        up = 0.4 * Double(ds) / dt + 0.6 * up
        down = 0.4 * Double(dr) / dt + 0.6 * down
        if ds == 0 && up < 10 { up = 0 }
        if dr == 0 && down < 10 { down = 0 }
        lastTimestamp = timestamp; lastSent = sent; lastReceived = received
        return (up, down)
    }
    static func formatRate(_ value: Double) -> String {
        if value >= 1_048_576 { return String(format: "%.1f MB/s", value / 1_048_576) }
        if value >= 1024 { return String(format: "%.1f KB/s", value / 1024) }
        return String(format: "%.0f B/s", value)
    }
    static func formatTotal(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .binary)
    }
}

/// Full LAN / WSS Collaboration controller (V20 §37–§38, 100% pure UIKit).
public final class CollabRoomViewController: UIViewController, NetServiceDelegate, SFCustomPanelContentProviding {
    private let discovery = LanDiscoveryService()
    private let client = CollabWebSocketClient()
    private let hostServer = EmbeddedCollabHostServer()
    private var resolvingService: NetService?
    private var ownsEmbeddedRoom = false
    private var replacingSocket = false
    private static let idleTimerOwners = NSHashTable<CollabRoomViewController>.weakObjects()

    // SFCustomPanelContentProviding
    public var usesCustomPanelHeader: Bool { true }
    public private(set) var preferredPanelHeight: CGFloat = 500
    public var onPreferredPanelHeightChanged: ((CGFloat) -> Void)?
    public var onRequestPanelDismiss: (() -> Void)?
    public var onSessionStateChanged: ((CollabSessionState) -> Void)?

    // Unified state
    public private(set) var sessionState: CollabSessionState = .idle {
        didSet {
            if sessionState != oldValue {
                applySessionState()
                if isViewLoaded { applyPendingDefaults() }
                updatePreferredHeight()
                onSessionStateChanged?(sessionState)
            }
        }
    }
    public var connectionBadgeTextForTesting: String { badgeLabel.text ?? "" }
    public var transferRateTextForTesting: String { transferRateBar.text ?? "" }
    private let transferRateBar = UILabel()
    private var transferTimer: Timer?
    private var transferMeter = CollabTransferRateMeter()
    private var isPanelVisible = false

    // Header chrome
    private let titleLabel = UILabel()
    private let badgeView = UIView()
    private let badgeDot = UIView()
    private let badgeLabel = UILabel()
    private let closeBtn = SFDesignTokens.makeGlassCircleHeaderButton(symbol: "xmark", accessibilityLabel: "关闭局域网协作")
    private let modeSeg = UISegmentedControl(items: ["加入房间", "创建房间"])
    private let scrollView = UIScrollView()
    private let activeStack = UIStackView()

    private let joinContainer = UIStackView()
    private let hostContainer = UIStackView()

    // Join controls
    private let preferences = CollabPreferences()
    private var joinEdited = false
    private var hostEdited = false
    private var joinTokenEdited = false
    private var hostTokenEdited = false
    private var pendingDefaults = false
    private let qSeg = UISegmentedControl(items: CollabViewerQuality.allCases.map(\.displayName))
    private let endpointField = UITextField()
    private let roomCodeField = UITextField()
    private let tokenRowBtn = SFDesignTokens.button()
    private let tokenStatusLabel = UILabel()
    private let tokenChevron = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
    private let tokenInputContainer = UIView()
    private let tokenField = UITextField()
    private var isJoinTokenExpanded = false
    private let joinBtn = SFDesignTokens.button()
    private let leaveBtn = SFDesignTokens.button()
    private let statusLabel = UILabel()
    private let discoveryCard = UIView()
    private let listStack = UIStackView()

    // Host controls
    private var useRelayHost = false
    private let hostModeBtn = SFDesignTokens.button()
    private let hostRelayEndpointRow = UIView()
    private let hostRelayEndpointField = UITextField()
    private let hostTokenRowBtn = SFDesignTokens.button()
    private let hostTokenStatusLabel = UILabel()
    private let hostTokenChevron = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
    private let hostTokenInputContainer = UIView()
    private let hostTokenField = UITextField()
    private var isHostTokenExpanded = false

    private let pairingCard = UIView()
    private let qrImageView = UIImageView()
    private let hostRoomCodeLabel = UILabel()
    private let hostAddressLabel = UILabel()
    private let hostCopyBtn = SFDesignTokens.button()
    private let hostRetryHttpBtn = SFDesignTokens.button()
    private let hostAllowEdits = UISwitch()
    private let hostToggleBtn = SFDesignTokens.button()
    private let hostStatusLabel = UILabel()

    private var activePairingURL: String?
    private var lastConnectedEndpoint: URL?
    private var lastSelectedBonjourService: DiscoveredCollabService?
    private var autoReconnectAfterResolve = false
    private var memberPathMonitor: NWPathMonitor?
    private var lastObservedPathSignature: String?
    private var retryWork: DispatchWorkItem?
    private var retryAttempt = 0
    private var reconnectEnabled = false
    private var retryToken: String?
    private var connectionGeneration = UUID()
    private var isExternalRelayHost = false
    private var viewLoadedOnce = false

    public private(set) var permitRoomEdits = false
    public private(set) var roomCode: String = ""
    public var onRemoteEnvelope: ((Data) -> Void)?
    public var onConnected: ((String) -> Void)?
    public var onDisconnected: (() -> Void)?

    public var isEmbeddedHostRunning: Bool { ownsEmbeddedRoom && hostServer.isRunning }
    public var isEmbeddedHTTPViewerReady: Bool { isEmbeddedHostRunning && hostServer.isHTTPViewerReady }
    public var embeddedHostSecret: String? {
        guard ownsEmbeddedRoom, hostServer.isRunning else { return nil }
        let secret = hostServer.hostSecret
        return secret.isEmpty ? nil : secret
    }

    @discardableResult
    public func resetHostNotebookSession(notebookID: String) -> UInt64 {
        hostServer.switchNotebookSession(notebookID: notebookID)
    }
    public var activeRelayHTTPBaseURL: URL? {
        guard let ws = lastConnectedEndpoint,
              var comps = URLComponents(url: ws, resolvingAgainstBaseURL: false) else { return nil }
        comps.scheme = (comps.scheme?.lowercased() == "wss") ? "https" : "http"
        comps.path = ""
        comps.query = nil
        comps.fragment = nil
        return comps.url
    }

    public func updateEmbeddedPageSnapshot(
        pageIndex: Int,
        revision: UInt64,
        worldWidth: Int,
        worldHeight: Int,
        jpegData: Data,
        notebookEpoch: UInt64? = nil
    ) {
        hostServer.updatePageSnapshot(
            pageIndex: pageIndex,
            revision: revision,
            worldWidth: worldWidth,
            worldHeight: worldHeight,
            jpegData: jpegData,
            notebookEpoch: notebookEpoch
        )
    }

    public func setExternalRelayHostActive(_ active: Bool, roomCode: String, viewToken: String = "") {
        isExternalRelayHost = active && !ownsEmbeddedRoom
        if isExternalRelayHost, let base = activeRelayHTTPBaseURL, roomCode.count == 6 {
            let trimmedBase = base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let tokenSuffix = viewToken.isEmpty ? "" : "#t=\(viewToken)"
            let viewerURL = "\(trimmedBase)/r/\(roomCode)\(tokenSuffix)"
            activePairingURL = viewerURL
            hostRoomCodeLabel.text = Self.formattedRoomCode(roomCode)
            hostAddressLabel.text = Self.sanitizedDisplayURL(viewerURL)
            qrImageView.image = CollabQRCodeGenerator.makeImage(from: viewerURL, size: 180)
            hostCopyBtn.isEnabled = true
            pairingCard.isHidden = false
            self.roomCode = roomCode
        } else if !ownsEmbeddedRoom {
            activePairingURL = nil
            qrImageView.image = nil
            hostCopyBtn.isEnabled = false
            pairingCard.isHidden = true
        }
        updateIdleTimer()
        updatePreferredHeight()
    }

    /// Structured session confirmation from `RoomSync` (never parses status strings).
    public func updateSessionConnected(room: String, isHost: Bool, memberCount: Int?, webViewers: Int) {
        cancelResolution()
        retryAttempt = 0
        reconnectEnabled = true
        retryWork?.cancel()
        retryWork = nil
        roomCode = room
        if isHost {
            stopMemberPathMonitor()
            sessionState = .connectedHost(
                room: room,
                memberCount: memberCount,
                webViewers: webViewers,
                isEmbedded: isEmbeddedHostRunning
            )
            modeSeg.selectedSegmentIndex = 1
            switchMode(animated: false)
        } else {
            permitRoomEdits = false
            modeSeg.selectedSegmentIndex = 0
            switchMode(animated: false)
            sessionState = .connectedMember(room: room, memberCount: memberCount, webViewers: webViewers)
            startMemberPathMonitorIfNeeded()
        }
    }

    /// Structured member count update from `RoomSync` `members` frame.
    public func updateMemberCount(_ count: Int, webViewers: Int) {
        switch sessionState {
        case .connectedHost(let room, _, _, let embedded):
            sessionState = .connectedHost(room: room, memberCount: count, webViewers: webViewers, isEmbedded: embedded)
        case .connectedMember(let room, _, _):
            sessionState = .connectedMember(room: room, memberCount: count, webViewers: webViewers)
        default:
            break
        }
    }

    public func send(_ data: Data, completion: ((Bool) -> Void)? = nil) {
        guard let text = String(data: data, encoding: .utf8) else { completion?(false); return }
        client.send(text, completion: completion)
    }

    private func cancelRetries() {
        connectionGeneration = UUID()
        retryWork?.cancel()
        retryWork = nil
        reconnectEnabled = false
        retryAttempt = 0
        retryToken = nil
    }

    private func startMemberPathMonitorIfNeeded() {
        guard memberPathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            let sig = "\(path.status)|\(path.availableInterfaces.map(\.name).sorted().joined(separator: ","))|\(EmbeddedCollabHostServer.localIPv4Address() ?? "")"
            DispatchQueue.main.async { [weak self, weak monitor] in
                guard let self, let monitor, self.memberPathMonitor === monitor else { return }
                let prev = self.lastObservedPathSignature
                self.lastObservedPathSignature = sig
                guard let prev, prev != sig, path.status == .satisfied else { return }
                // Wi-Fi / DHCP transition (`P2-01`): re-resolve selected Bonjour room before reconnecting to stale IP.
                if !self.hostServer.isRunning,
                   self.reconnectEnabled,
                   let service = self.lastSelectedBonjourService,
                   !self.roomCode.isEmpty {
                    self.retryAttempt = 0
                    self.reResolveBonjourServiceForReconnect(service)
                }
            }
        }
        memberPathMonitor = monitor
        monitor.start(queue: .global(qos: .utility))
    }

    private func stopMemberPathMonitor() {
        memberPathMonitor?.cancel()
        memberPathMonitor = nil
        lastObservedPathSignature = nil
    }

    private func reResolveBonjourServiceForReconnect(_ service: DiscoveredCollabService) {
        retryWork?.cancel()
        retryWork = nil
        cancelResolution()
        autoReconnectAfterResolve = true
        let netService = NetService(domain: service.domain, type: service.type, name: service.name)
        netService.delegate = self
        resolvingService = netService
        netService.resolve(withTimeout: 4.0)
    }

    private func cancelResolution() {
        autoReconnectAfterResolve = false
        resolvingService?.delegate = nil
        resolvingService?.stop()
        resolvingService = nil
    }

    private func reconnect(to endpoint: URL) {
        guard reconnectEnabled else { return }
        // connect closes the old socket synchronously. RoomSync must reset,
        // but that close must not schedule another connection to the old IP.
        replacingSocket = true
        defer { replacingSocket = false }
        lastConnectedEndpoint = endpoint
        if case .connectedMember = sessionState { sessionState = .connecting }
        if !client.connect(to: endpoint, authToken: retryToken) {
            disconnect()
            sessionState = .failed(reason: "无法重新连接房间")
        }
    }

    private func retryLostConnection() {
        guard reconnectEnabled, retryWork == nil, !autoReconnectAfterResolve,
              let endpoint = lastConnectedEndpoint, !roomCode.isEmpty else { return }
        if retryAttempt >= 6 {
            if ownsEmbeddedRoom {
                // Peers are still connected. Keep the End Room control available.
                retryAttempt = 5
            } else {
                disconnect()
                sessionState = .failed(reason: "重连失败，请检查网络后重新加入")
                return
            }
        }
        let generation = connectionGeneration
        let delay = min(16, 1 << retryAttempt)
        retryAttempt += 1
        switch sessionState {
        case .connectedHost, .reconnectingHost:
            sessionState = .reconnectingHost(room: roomCode, isEmbedded: ownsEmbeddedRoom)
        default:
            sessionState = ownsEmbeddedRoom ? .reconnectingHost(room: roomCode, isEmbedded: true) : .connecting
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.connectionGeneration == generation, self.reconnectEnabled else { return }
            self.retryWork = nil
            if !self.hostServer.isRunning, let service = self.lastSelectedBonjourService {
                self.reResolveBonjourServiceForReconnect(service)
                return
            }
            self.reconnect(to: endpoint)
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay), execute: work)
    }

    public func joinFailed(_ reason: String) {
        // Keep the embedded host server & connected peers alive if only the local loopback control socket timed out (`P2-02`).
        if ownsEmbeddedRoom, hostServer.isRunning, !roomCode.isEmpty, let port = hostServer.info?.port {
            replacingSocket = true
            client.disconnect()
            replacingSocket = false
            reconnectEnabled = true
            lastConnectedEndpoint = URL(string: "ws://127.0.0.1:\(port)/")
            sessionState = .reconnectingHost(room: roomCode, isEmbedded: true)
            showStatus("本机控制连接异常（\(reason)），已保留房间并正在重连…")
            retryLostConnection()
            return
        }
        disconnect()
        sessionState = .failed(reason: reason)
        showStatus(reason)
    }

    public func disconnect() {
        cancelRetries()
        stopMemberPathMonitor()
        cancelResolution()
        lastSelectedBonjourService = nil
        ownsEmbeddedRoom = false
        permitRoomEdits = false
        hostAllowEdits.isOn = false
        sessionState = .disconnecting
        client.disconnect()
        hostServer.stop()
        lastConnectedEndpoint = nil
        roomCode = ""
        hostRetryHttpBtn.isHidden = true
        hostRoomCodeLabel.text = "------"
        hostAddressLabel.text = "准备中…"
        hostStatusLabel.text = "协作已断开"
        setExternalRelayHostActive(false, roomCode: "")
        sessionState = .idle
        updateIdleTimer()
    }

    public func showStatus(_ text: String) {
        statusLabel.text = text
        hostStatusLabel.text = text
    }

    private func updateIdleTimer() {
        if (ownsEmbeddedRoom && hostServer.isRunning) || isExternalRelayHost {
            Self.idleTimerOwners.add(self)
        } else {
            Self.idleTimerOwners.remove(self)
        }
        UIApplication.shared.isIdleTimerDisabled = !Self.idleTimerOwners.allObjects.isEmpty
    }

    private static func formattedRoomCode(_ code: String) -> String {
        guard code.count == 6 else { return code.isEmpty ? "------" : code }
        let idx = code.index(code.startIndex, offsetBy: 3)
        return "\(code[..<idx]) \(code[idx...])"
    }

    private static func sanitizedDisplayURL(_ raw: String) -> String {
        guard var comps = URLComponents(string: raw) else { return raw }
        comps.query = nil
        comps.fragment = nil
        return comps.url?.absoluteString ?? raw
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        viewLoadedOnce = true
        NotificationCenter.default.addObserver(self, selector: #selector(refreshQuality), name: .sfCollabViewerQualityDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged(_:)), name: .sfCollabPreferencesChanged, object: nil)
        title = "局域网协作"
        let isInNavSheet = navigationController != nil
        SFDesignTokens.styleForm(view)

        // Fixed Header
        titleLabel.text = "局域网协作"
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.textColor = .label
        titleLabel.accessibilityTraits = .header
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        badgeView.layer.cornerRadius = 12
        badgeView.layer.cornerCurve = .continuous
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeDot.layer.cornerRadius = 3
        badgeDot.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = .systemFont(ofSize: 12, weight: .medium)
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeView.addSubview(badgeDot)
        badgeView.addSubview(badgeLabel)
        NSLayoutConstraint.activate([
            badgeDot.leadingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: 8),
            badgeDot.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor),
            badgeDot.widthAnchor.constraint(equalToConstant: 6),
            badgeDot.heightAnchor.constraint(equalToConstant: 6),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeDot.trailingAnchor, constant: 5),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: -8),
            badgeLabel.topAnchor.constraint(equalTo: badgeView.topAnchor, constant: 4),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeView.bottomAnchor, constant: -4)
        ])

        closeBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if let onDismiss = self.onRequestPanelDismiss {
                onDismiss()
            } else {
                self.dismiss(animated: true)
            }
        }, for: .touchUpInside)

        let titleGroup = UIStackView(arrangedSubviews: [titleLabel, badgeView, UIView()])
        titleGroup.axis = .horizontal
        titleGroup.alignment = .center
        titleGroup.spacing = 10
        titleGroup.translatesAutoresizingMaskIntoConstraints = false

        let headerRow = UIStackView(arrangedSubviews: [titleGroup, closeBtn])
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 8
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        if isInNavSheet {
            badgeView.removeFromSuperview()
            navigationItem.leftBarButtonItem = UIBarButtonItem(customView: badgeView)
            navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)), style: .plain, target: self, action: #selector(closeCollabModal))
            navigationItem.rightBarButtonItem?.accessibilityLabel = "关闭局域网协作"
            headerRow.isHidden = true
        }

        modeSeg.selectedSegmentIndex = 0
        modeSeg.accessibilityLabel = "协作模式"
        modeSeg.translatesAutoresizingMaskIntoConstraints = false
        modeSeg.heightAnchor.constraint(equalToConstant: 36).isActive = true
        modeSeg.addAction(UIAction { [weak self] _ in
            self?.switchMode(animated: false)
        }, for: .valueChanged)
        transferRateBar.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        transferRateBar.textColor = .secondaryLabel
        transferRateBar.translatesAutoresizingMaskIntoConstraints = false
        transferRateBar.isHidden = true

        buildJoinSection()
        buildHostSection()

        activeStack.axis = .vertical
        activeStack.spacing = 14
        activeStack.translatesAutoresizingMaskIntoConstraints = false
        activeStack.addArrangedSubview(joinContainer)
        activeStack.addArrangedSubview(hostContainer)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        scrollView.alwaysBounceVertical = false
        scrollView.addSubview(activeStack)

        view.addSubview(headerRow)
        view.addSubview(modeSeg)
        view.addSubview(transferRateBar)
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            headerRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            headerRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),

            isInNavSheet ? modeSeg.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12) : modeSeg.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 10),
            modeSeg.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            modeSeg.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            transferRateBar.topAnchor.constraint(equalTo: modeSeg.bottomAnchor, constant: 6),
            transferRateBar.leadingAnchor.constraint(equalTo: modeSeg.leadingAnchor),
            transferRateBar.trailingAnchor.constraint(equalTo: modeSeg.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: transferRateBar.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            activeStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            activeStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -18),
            activeStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 20),
            activeStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -20),
            activeStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -40)
        ])

        switchMode(animated: false)
        applySessionState()
        refreshTokenStatus()
        wireClientCallbacks()
        wireHostCallbacks()
        discovery.start()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredHeight()
    }

    @objc private func closeCollabModal() {
        if let onRequestPanelDismiss { onRequestPanelDismiss() } else { dismiss(animated: true) }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isPanelVisible = true
        refreshQuality()
        applyPendingDefaults()
        updateTransferTimer()
        // Restore active role tab when reopening while connected
        if case .connectedHost = sessionState {
            modeSeg.selectedSegmentIndex = 1
            switchMode(animated: false)
        } else if case .reconnectingHost = sessionState {
            modeSeg.selectedSegmentIndex = 1
            switchMode(animated: false)
        }
        updatePreferredHeight()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isPanelVisible = false
        updateTransferTimer()
    }

    private func updateTransferTimer() {
        transferRateBar.isHidden = !sessionState.isActive
        guard isPanelVisible && sessionState.isActive else {
            transferTimer?.invalidate(); transferTimer = nil
            transferMeter = CollabTransferRateMeter()
            return
        }
        guard transferTimer == nil else { return }
        updateTransferRate()
        transferTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updateTransferRate() }
    }

    private func updateTransferRate() {
        let snapshot = hostServer.isRunning ? hostServer.trafficSnapshot() : client.trafficSnapshot()
        let rates = transferMeter.sample(sent: snapshot.sent, received: snapshot.received, timestamp: ProcessInfo.processInfo.systemUptime)
        transferRateBar.text = "↑ \(CollabTransferRateMeter.formatRate(rates.0)) · ↓ \(CollabTransferRateMeter.formatRate(rates.1)) · 累计 \(CollabTransferRateMeter.formatTotal(snapshot.sent &+ snapshot.received))"
    }

    private func switchMode(animated: Bool) {
        let hosting = modeSeg.selectedSegmentIndex == 1
        joinContainer.isHidden = hosting
        hostContainer.isHidden = !hosting
        updatePreferredHeight()
    }

    private func updatePreferredHeight() {
        guard viewLoadedOnce, view.bounds.width > 120 else { return }
        let contentW = max(240, view.bounds.width - 40)
        let active = modeSeg.selectedSegmentIndex == 1 ? hostContainer : joinContainer
        let measured = active.systemLayoutSizeFitting(
            CGSize(width: contentW, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        // header (56) + modeSeg (36+10) + spacing (14) + content + bottom pad (20)
        let total = min(740, max(360, ceil(measured + 136)))
        if abs(preferredPanelHeight - total) > 0.5 {
            preferredPanelHeight = total
            onPreferredPanelHeightChanged?(total)
        }
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    // MARK: - Join Tab (§38.1)

    private func buildJoinSection() {
        joinContainer.axis = .vertical
        joinContainer.spacing = 14

        let keyboardBar = makeKeyboardToolbar()

        // 1. Two equal-width quick action cards
        let scanCard = makeQuickCard(
            symbol: "qrcode.viewfinder",
            badgeBg: UIColor { $0.userInterfaceStyle == .dark ? SFDesignTokens.brandAccent.withAlphaComponent(0.24) : UIColor(red: 0xE8 / 255.0, green: 0xEF / 255.0, blue: 0xFA / 255.0, alpha: 1.0) },
            badgeTint: UIColor { $0.userInterfaceStyle == .dark ? SFDesignTokens.brandAccent : UIColor(red: 0x25 / 255.0, green: 0x63 / 255.0, blue: 0xEB / 255.0, alpha: 1.0) },
            title: "扫码加入",
            subtitle: "扫描老师端二维码"
        ) { [weak self] in self?.presentQRScanner() }

        let pasteCard = makeQuickCard(
            symbol: "doc.on.clipboard",
            badgeBg: SFDesignTokens.subtleFill,
            badgeTint: .label,
            title: "粘贴配对信息",
            subtitle: "自动填入地址与房间码"
        ) { [weak self] in self?.pasteJoinPayload() }

        let quickRow = UIStackView(arrangedSubviews: [scanCard, pasteCard])
        quickRow.axis = .horizontal
        quickRow.spacing = 10
        quickRow.distribution = .fillEqually
        joinContainer.addArrangedSubview(quickRow)

        // 2. Dynamic Bonjour discovery card (hidden completely when empty)
        configureCard(discoveryCard)
        discoveryCard.isHidden = true
        let discHeader = UILabel()
        discHeader.text = "附近的房间"
        discHeader.font = .systemFont(ofSize: 13, weight: .semibold)
        discHeader.textColor = .secondaryLabel
        listStack.axis = .vertical
        listStack.spacing = 6
        let discWrap = UIStackView(arrangedSubviews: [discHeader, listStack])
        discWrap.axis = .vertical
        discWrap.spacing = 8
        discWrap.translatesAutoresizingMaskIntoConstraints = false
        discoveryCard.addSubview(discWrap)
        NSLayoutConstraint.activate([
            discWrap.topAnchor.constraint(equalTo: discoveryCard.topAnchor, constant: 12),
            discWrap.bottomAnchor.constraint(equalTo: discoveryCard.bottomAnchor, constant: -12),
            discWrap.leadingAnchor.constraint(equalTo: discoveryCard.leadingAnchor, constant: 14),
            discWrap.trailingAnchor.constraint(equalTo: discoveryCard.trailingAnchor, constant: -14)
        ])
        joinContainer.addArrangedSubview(discoveryCard)

        // 3. Manual connection grouped 3-row card
        let manualHeading = UILabel()
        manualHeading.text = "手动连接"
        manualHeading.font = .systemFont(ofSize: 13, weight: .regular)
        manualHeading.textColor = .secondaryLabel
        let manualGroup = UIStackView()
        manualGroup.axis = .vertical
        manualGroup.spacing = 6
        manualGroup.addArrangedSubview(manualHeading)

        let manualCard = UIView()
        configureCard(manualCard)
        endpointField.placeholder = "wss://teacher.local:8787/"
        endpointField.accessibilityLabel = "服务器地址"
        endpointField.text = preferences.address
        endpointField.borderStyle = .none
        endpointField.autocapitalizationType = .none
        endpointField.autocorrectionType = .no
        endpointField.keyboardType = .URL
        endpointField.font = .systemFont(ofSize: 15)
        endpointField.textAlignment = .right
        endpointField.inputAccessoryView = keyboardBar
        endpointField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.cancelResolution()
            self.lastSelectedBonjourService = nil
            self.joinEdited = true
            self.tokenField.text = nil
            self.loadScopedToken(for: self.endpointField.text ?? "", into: self.tokenField)
            self.refreshTokenStatus()
        }, for: .editingChanged)

        roomCodeField.placeholder = "6 位数字房间码"
        roomCodeField.accessibilityLabel = "6 位房间码"
        roomCodeField.borderStyle = .none
        roomCodeField.keyboardType = .numberPad
        roomCodeField.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        roomCodeField.textAlignment = .right
        roomCodeField.inputAccessoryView = keyboardBar

        let addrRow = makeFormRow(label: "服务器地址", control: endpointField)
        let codeRow = makeFormRow(label: "房间码", control: roomCodeField)

        // Collapsible Token row
        tokenStatusLabel.font = .systemFont(ofSize: 14)
        tokenStatusLabel.textColor = .secondaryLabel
        tokenChevron.tintColor = .tertiaryLabel
        tokenChevron.contentMode = .scaleAspectFit
        let tokLeft = UILabel()
        tokLeft.text = "房间 Token（仅 WSS）"
        tokLeft.font = .systemFont(ofSize: 15)
        tokLeft.textColor = .label
        let tokStack = UIStackView(arrangedSubviews: [tokLeft, UIView(), tokenStatusLabel, tokenChevron])
        tokStack.axis = .horizontal
        tokStack.alignment = .center
        tokStack.spacing = 6
        tokStack.isUserInteractionEnabled = false
        tokStack.translatesAutoresizingMaskIntoConstraints = false
        tokenRowBtn.addSubview(tokStack)
        tokenRowBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        tokenRowBtn.accessibilityLabel = "房间 Token（仅 WSS）"
        tokenRowBtn.accessibilityValue = "已折叠"
        NSLayoutConstraint.activate([
            tokStack.leadingAnchor.constraint(equalTo: tokenRowBtn.leadingAnchor, constant: 14),
            tokStack.trailingAnchor.constraint(equalTo: tokenRowBtn.trailingAnchor, constant: -14),
            tokStack.topAnchor.constraint(equalTo: tokenRowBtn.topAnchor, constant: 8),
            tokStack.bottomAnchor.constraint(equalTo: tokenRowBtn.bottomAnchor, constant: -8)
        ])
        tokenRowBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.isJoinTokenExpanded.toggle()
            self.tokenInputContainer.isHidden = !self.isJoinTokenExpanded
            self.tokenChevron.transform = self.isJoinTokenExpanded ? CGAffineTransform(rotationAngle: .pi * 0.5) : .identity
            self.tokenRowBtn.accessibilityValue = self.isJoinTokenExpanded ? "已展开" : "已折叠"
            self.updatePreferredHeight()
        }, for: .touchUpInside)

        tokenField.placeholder = "输入 WSS 房间 Token"
        tokenField.accessibilityLabel = "房间 Token"
        tokenField.isSecureTextEntry = true
        tokenField.borderStyle = .none
        tokenField.font = .systemFont(ofSize: 14)
        tokenField.autocapitalizationType = .none
        tokenField.autocorrectionType = .no
        tokenField.inputAccessoryView = keyboardBar
        tokenField.addAction(UIAction { [weak self] _ in self?.joinEdited = true; self?.joinTokenEdited = true; self?.refreshTokenStatus() }, for: .editingChanged)
        tokenField.translatesAutoresizingMaskIntoConstraints = false
        tokenInputContainer.isHidden = true
        tokenInputContainer.addSubview(tokenField)
        NSLayoutConstraint.activate([
            tokenField.leadingAnchor.constraint(equalTo: tokenInputContainer.leadingAnchor, constant: 14),
            tokenField.trailingAnchor.constraint(equalTo: tokenInputContainer.trailingAnchor, constant: -14),
            tokenField.topAnchor.constraint(equalTo: tokenInputContainer.topAnchor, constant: 6),
            tokenField.bottomAnchor.constraint(equalTo: tokenInputContainer.bottomAnchor, constant: -10),
            tokenField.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
        ])

        let rowsStack = UIStackView(arrangedSubviews: [
            addrRow, makeInsetDivider(),
            codeRow, makeInsetDivider(),
            tokenRowBtn,
            tokenInputContainer
        ])
        rowsStack.axis = .vertical
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        manualCard.addSubview(rowsStack)
        NSLayoutConstraint.activate([
            rowsStack.topAnchor.constraint(equalTo: manualCard.topAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: manualCard.bottomAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: manualCard.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: manualCard.trailingAnchor)
        ])
        manualGroup.addArrangedSubview(manualCard)
        joinContainer.addArrangedSubview(manualGroup)

        loadScopedToken(for: endpointField.text ?? "", into: tokenField)

        // 4. Primary Join / Leave buttons (mutually exclusive)
        stylePrimaryCTA(joinBtn, title: "加入协作房间")
        joinBtn.heightAnchor.constraint(equalToConstant: 46).isActive = true
        joinBtn.addAction(UIAction { [weak self] _ in self?.connectManual() }, for: .touchUpInside)

        styleDestructiveCTA(leaveBtn, title: "断开协作连接")
        leaveBtn.isHidden = true
        leaveBtn.heightAnchor.constraint(equalToConstant: 46).isActive = true
        leaveBtn.addAction(UIAction { [weak self] _ in
            self?.disconnect()
            self?.statusLabel.text = "已断开协作连接"
        }, for: .touchUpInside)

        joinContainer.addArrangedSubview(joinBtn)
        joinContainer.addArrangedSubview(leaveBtn)

        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = "支持 WSS 中继或局域网 WS（端口 8787）· 仅同步同一笔记本 ID"
        joinContainer.addArrangedSubview(statusLabel)
    }

    // MARK: - Host Tab (§38.2)

    private func buildHostSection() {
        hostContainer.axis = .vertical
        hostContainer.spacing = 14

        // Unique pairing card (hidden until hosting succeeds)
        configureCard(pairingCard)
        pairingCard.isHidden = true

        let qrBg = UIView()
        qrBg.backgroundColor = .white
        qrBg.layer.cornerRadius = 10
        qrBg.layer.cornerCurve = .continuous
        qrBg.layer.borderWidth = 0.5
        qrBg.layer.borderColor = UIColor.black.withAlphaComponent(0.08).cgColor
        qrBg.translatesAutoresizingMaskIntoConstraints = false
        qrImageView.contentMode = .scaleAspectFit
        qrImageView.layer.magnificationFilter = .nearest
        qrImageView.isAccessibilityElement = true
        qrImageView.accessibilityLabel = "协作房间配对二维码"
        qrImageView.translatesAutoresizingMaskIntoConstraints = false
        qrBg.addSubview(qrImageView)
        NSLayoutConstraint.activate([
            qrBg.widthAnchor.constraint(equalToConstant: 120),
            qrBg.heightAnchor.constraint(equalToConstant: 120),
            qrImageView.topAnchor.constraint(equalTo: qrBg.topAnchor, constant: 6),
            qrImageView.bottomAnchor.constraint(equalTo: qrBg.bottomAnchor, constant: -6),
            qrImageView.leadingAnchor.constraint(equalTo: qrBg.leadingAnchor, constant: 6),
            qrImageView.trailingAnchor.constraint(equalTo: qrBg.trailingAnchor, constant: -6)
        ])

        let codeHeading = UILabel()
        codeHeading.text = "房间码"
        codeHeading.font = .systemFont(ofSize: 12, weight: .medium)
        codeHeading.textColor = .secondaryLabel
        hostRoomCodeLabel.text = "------"
        hostRoomCodeLabel.font = .monospacedDigitSystemFont(ofSize: 26, weight: .bold)
        hostRoomCodeLabel.textColor = .label
        hostAddressLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        hostAddressLabel.textColor = .secondaryLabel
        hostAddressLabel.numberOfLines = 2
        hostAddressLabel.text = "准备中…"

        var copyCfg = UIButton.Configuration.filled()
        copyCfg.title = "复制配对信息"
        copyCfg.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        copyCfg.imagePadding = 5
        copyCfg.cornerStyle = .capsule
        copyCfg.baseBackgroundColor = SFDesignTokens.subtleFill
        copyCfg.baseForegroundColor = .label
        copyCfg.contentInsets = .init(top: 6, leading: 10, bottom: 6, trailing: 10)
        copyCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { inc in
            var out = inc; out.font = .systemFont(ofSize: 12, weight: .semibold); return out
        }
        hostCopyBtn.configuration = copyCfg
        hostCopyBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true
        hostCopyBtn.isEnabled = false
        hostCopyBtn.addAction(UIAction { [weak self] _ in
            guard let self, let url = self.activePairingURL, !url.isEmpty else { return }
            UIPasteboard.general.string = url
            self.hostStatusLabel.text = "已复制配对链接"
        }, for: .touchUpInside)

        var retryHttpCfg = UIButton.Configuration.filled()
        retryHttpCfg.title = "重试网页观看服务"
        retryHttpCfg.image = UIImage(systemName: "arrow.counterclockwise", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        retryHttpCfg.imagePadding = 5
        retryHttpCfg.cornerStyle = .capsule
        retryHttpCfg.baseBackgroundColor = SFDesignTokens.accentAmber.withAlphaComponent(0.16)
        retryHttpCfg.baseForegroundColor = SFDesignTokens.accentAmber
        retryHttpCfg.contentInsets = .init(top: 6, leading: 10, bottom: 6, trailing: 10)
        retryHttpCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { inc in
            var out = inc; out.font = .systemFont(ofSize: 12, weight: .semibold); return out
        }
        hostRetryHttpBtn.configuration = retryHttpCfg
        hostRetryHttpBtn.heightAnchor.constraint(equalToConstant: 32).isActive = true
        hostRetryHttpBtn.isHidden = true
        hostRetryHttpBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.hostRetryHttpBtn.isHidden = true
            self.hostAddressLabel.text = "正在重启网页观看服务…"
            self.hostServer.retryHTTPViewerServer()
        }, for: .touchUpInside)

        let infoStack = UIStackView(arrangedSubviews: [codeHeading, hostRoomCodeLabel, hostAddressLabel, hostCopyBtn, hostRetryHttpBtn])
        infoStack.axis = .vertical
        infoStack.alignment = .leading
        infoStack.spacing = 6
        let pairStack = SFAdaptiveActionStack(arrangedSubviews: [qrBg, infoStack])
        pairStack.minimumHorizontalWidth = 300
        pairStack.alignment = .center
        pairStack.spacing = 14
        pairStack.translatesAutoresizingMaskIntoConstraints = false
        pairingCard.addSubview(pairStack)
        NSLayoutConstraint.activate([
            pairStack.topAnchor.constraint(equalTo: pairingCard.topAnchor, constant: 14),
            pairStack.bottomAnchor.constraint(equalTo: pairingCard.bottomAnchor, constant: -14),
            pairStack.leadingAnchor.constraint(equalTo: pairingCard.leadingAnchor, constant: 14),
            pairStack.trailingAnchor.constraint(equalTo: pairingCard.trailingAnchor, constant: -14)
        ])
        hostContainer.addArrangedSubview(pairingCard)

        // Settings card
        let settingsCard = UIView()
        configureCard(settingsCard)

        // Host mode picker
        hostModeBtn.showsMenuAsPrimaryAction = true
        refreshHostModeMenu()
        let modeRow = makeFormRow(label: "开房方式", control: hostModeBtn)

        hostRelayEndpointField.placeholder = "wss://relay.example.com:8787/"
        hostRelayEndpointField.text = preferences.address
        hostRelayEndpointField.borderStyle = .none
        hostRelayEndpointField.textAlignment = .right
        hostRelayEndpointField.font = .systemFont(ofSize: 14)
        hostRelayEndpointField.autocapitalizationType = .none
        hostRelayEndpointField.autocorrectionType = .no
        hostRelayEndpointField.inputAccessoryView = makeKeyboardToolbar()
        hostRelayEndpointField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.hostEdited = true
            self.hostTokenField.text = nil
            self.loadScopedToken(for: self.hostRelayEndpointField.text ?? "", into: self.hostTokenField)
            self.refreshTokenStatus()
        }, for: .editingChanged)
        let relayRowInner = makeFormRow(label: "中继地址", control: hostRelayEndpointField)
        relayRowInner.translatesAutoresizingMaskIntoConstraints = false
        hostRelayEndpointRow.addSubview(relayRowInner)
        hostRelayEndpointRow.isHidden = true
        NSLayoutConstraint.activate([
            relayRowInner.topAnchor.constraint(equalTo: hostRelayEndpointRow.topAnchor),
            relayRowInner.bottomAnchor.constraint(equalTo: hostRelayEndpointRow.bottomAnchor),
            relayRowInner.leadingAnchor.constraint(equalTo: hostRelayEndpointRow.leadingAnchor),
            relayRowInner.trailingAnchor.constraint(equalTo: hostRelayEndpointRow.trailingAnchor)
        ])

        // Collapsible WSS Token row (shown only when external relay mode is selected)
        hostTokenStatusLabel.font = .systemFont(ofSize: 14)
        hostTokenStatusLabel.textColor = .secondaryLabel
        hostTokenChevron.tintColor = .tertiaryLabel
        hostTokenChevron.contentMode = .scaleAspectFit
        let hostTokLeft = UILabel()
        hostTokLeft.text = "房间 Token（仅 WSS）"
        hostTokLeft.font = .systemFont(ofSize: 15)
        hostTokLeft.textColor = .label
        let hostTokStack = UIStackView(arrangedSubviews: [hostTokLeft, UIView(), hostTokenStatusLabel, hostTokenChevron])
        hostTokStack.axis = .horizontal
        hostTokStack.alignment = .center
        hostTokStack.spacing = 6
        hostTokStack.isUserInteractionEnabled = false
        hostTokStack.translatesAutoresizingMaskIntoConstraints = false
        hostTokenRowBtn.addSubview(hostTokStack)
        hostTokenRowBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        hostTokenRowBtn.accessibilityLabel = "房间 Token（仅 WSS）"
        hostTokenRowBtn.accessibilityValue = "已折叠"
        hostTokenRowBtn.isHidden = true
        NSLayoutConstraint.activate([
            hostTokStack.leadingAnchor.constraint(equalTo: hostTokenRowBtn.leadingAnchor, constant: 14),
            hostTokStack.trailingAnchor.constraint(equalTo: hostTokenRowBtn.trailingAnchor, constant: -14),
            hostTokStack.topAnchor.constraint(equalTo: hostTokenRowBtn.topAnchor, constant: 8),
            hostTokStack.bottomAnchor.constraint(equalTo: hostTokenRowBtn.bottomAnchor, constant: -8)
        ])
        hostTokenRowBtn.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.isHostTokenExpanded.toggle()
            self.hostTokenInputContainer.isHidden = !self.isHostTokenExpanded
            self.hostTokenChevron.transform = self.isHostTokenExpanded ? CGAffineTransform(rotationAngle: .pi * 0.5) : .identity
            self.hostTokenRowBtn.accessibilityValue = self.isHostTokenExpanded ? "已展开" : "已折叠"
            self.updatePreferredHeight()
        }, for: .touchUpInside)

        hostTokenField.placeholder = "输入 WSS 房间 Token"
        hostTokenField.accessibilityLabel = "中继房间 Token"
        hostTokenField.isSecureTextEntry = true
        hostTokenField.borderStyle = .none
        hostTokenField.font = .systemFont(ofSize: 14)
        hostTokenField.autocapitalizationType = .none
        hostTokenField.autocorrectionType = .no
        hostTokenField.inputAccessoryView = makeKeyboardToolbar()
        hostTokenField.addAction(UIAction { [weak self] _ in self?.hostEdited = true; self?.hostTokenEdited = true; self?.refreshTokenStatus() }, for: .editingChanged)
        hostTokenField.translatesAutoresizingMaskIntoConstraints = false
        hostTokenInputContainer.isHidden = true
        hostTokenInputContainer.addSubview(hostTokenField)
        NSLayoutConstraint.activate([
            hostTokenField.leadingAnchor.constraint(equalTo: hostTokenInputContainer.leadingAnchor, constant: 14),
            hostTokenField.trailingAnchor.constraint(equalTo: hostTokenInputContainer.trailingAnchor, constant: -14),
            hostTokenField.topAnchor.constraint(equalTo: hostTokenInputContainer.topAnchor, constant: 6),
            hostTokenField.bottomAnchor.constraint(equalTo: hostTokenInputContainer.bottomAnchor, constant: -10),
            hostTokenField.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
        ])
        loadScopedToken(for: hostRelayEndpointField.text ?? "", into: hostTokenField)

        // Edit permission switch
        hostAllowEdits.onTintColor = SFDesignTokens.switchTint
        hostAllowEdits.accessibilityLabel = "允许成员编辑"
        hostAllowEdits.isOn = false
        hostAllowEdits.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let allowed = self.hostAllowEdits.isOn
            self.permitRoomEdits = allowed
            if self.ownsEmbeddedRoom {
                self.hostServer.allowEdits = allowed
            } else if self.isExternalRelayHost {
                self.client.send(allowed ? #"{"type":"policy","edit":true}"# : #"{"type":"policy","edit":false}"#)
            }
        }, for: .valueChanged)
        let editRow = makeFormRow(label: "允许其他成员修改笔记", control: hostAllowEdits)

        // Quality selector
        qSeg.selectedSegmentIndex = CollabViewerQuality.current.rawValue
        qSeg.heightAnchor.constraint(equalToConstant: 32).isActive = true
        qSeg.addAction(UIAction { [weak qSeg = self.qSeg] _ in
            guard let qSeg, let quality = CollabViewerQuality(rawValue: qSeg.selectedSegmentIndex) else { return }
            if quality != CollabViewerQuality.current { CollabViewerQuality.current = quality }
        }, for: .valueChanged)
        let qTitle = UILabel()
        qTitle.text = "浏览器观看画质"
        qTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        qTitle.textColor = .secondaryLabel
        let qWrap = UIStackView(arrangedSubviews: [qTitle, qSeg])
        qWrap.axis = .vertical
        qWrap.spacing = 8
        let qHolder = UIView()
        qWrap.translatesAutoresizingMaskIntoConstraints = false
        qHolder.addSubview(qWrap)
        NSLayoutConstraint.activate([
            qWrap.topAnchor.constraint(equalTo: qHolder.topAnchor, constant: 10),
            qWrap.bottomAnchor.constraint(equalTo: qHolder.bottomAnchor, constant: -12),
            qWrap.leadingAnchor.constraint(equalTo: qHolder.leadingAnchor, constant: 14),
            qWrap.trailingAnchor.constraint(equalTo: qHolder.trailingAnchor, constant: -14)
        ])

        let sStack = UIStackView(arrangedSubviews: [
            modeRow, makeInsetDivider(),
            hostRelayEndpointRow,
            hostTokenRowBtn,
            hostTokenInputContainer,
            editRow, makeInsetDivider(),
            qHolder
        ])
        sStack.axis = .vertical
        sStack.spacing = 0
        sStack.translatesAutoresizingMaskIntoConstraints = false
        settingsCard.addSubview(sStack)
        NSLayoutConstraint.activate([
            sStack.topAnchor.constraint(equalTo: settingsCard.topAnchor),
            sStack.bottomAnchor.constraint(equalTo: settingsCard.bottomAnchor),
            sStack.leadingAnchor.constraint(equalTo: settingsCard.leadingAnchor),
            sStack.trailingAnchor.constraint(equalTo: settingsCard.trailingAnchor)
        ])
        hostContainer.addArrangedSubview(settingsCard)

        stylePrimaryCTA(hostToggleBtn, title: "创建协作房间")
        hostToggleBtn.heightAnchor.constraint(equalToConstant: 46).isActive = true
        hostToggleBtn.addAction(UIAction { [weak self] _ in self?.toggleHost() }, for: .touchUpInside)
        hostContainer.addArrangedSubview(hostToggleBtn)

        hostStatusLabel.numberOfLines = 0
        hostStatusLabel.textAlignment = .center
        hostStatusLabel.font = .systemFont(ofSize: 12)
        hostStatusLabel.textColor = .secondaryLabel
        hostStatusLabel.text = "默认启动本机 TCP 8787 主机并通过 Bonjour 广播"
        hostContainer.addArrangedSubview(hostStatusLabel)
    }

    private func refreshHostModeMenu() {
        var cfg = UIButton.Configuration.plain()
        cfg.title = useRelayHost ? "外部中继" : "本机主机 (8787)"
        cfg.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        cfg.imagePlacement = .trailing
        cfg.imagePadding = 4
        cfg.baseForegroundColor = SFDesignTokens.brandAccent
        cfg.contentInsets = .zero
        hostModeBtn.configuration = cfg
        hostModeBtn.menu = UIMenu(children: [
            UIAction(title: "本机主机 (8787)", state: !useRelayHost ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.useRelayHost = false
                self.hostRelayEndpointRow.isHidden = true
                self.hostTokenRowBtn.isHidden = true
                self.hostTokenInputContainer.isHidden = true
                self.refreshHostModeMenu()
                self.updatePreferredHeight()
            },
            UIAction(title: "外部中继 (WSS/WS)", state: useRelayHost ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.useRelayHost = true
                self.hostRelayEndpointRow.isHidden = false
                self.hostTokenRowBtn.isHidden = false
                self.hostTokenInputContainer.isHidden = !self.isHostTokenExpanded
                self.refreshTokenStatus()
                self.refreshHostModeMenu()
                self.updatePreferredHeight()
            }
        ])
    }

    // MARK: - Unified Session State Presentation (§37.2)

    private func applySessionState() {
        updateTransferTimer()
        hostModeBtn.isEnabled = !sessionState.isActive
        hostRelayEndpointField.isEnabled = !sessionState.isActive
        hostTokenField.isEnabled = !sessionState.isActive
        endpointField.isEnabled = !sessionState.isActive
        roomCodeField.isEnabled = !sessionState.isActive
        tokenField.isEnabled = !sessionState.isActive
        if case .connectedHost = sessionState {
            hostAllowEdits.isEnabled = true
        } else {
            hostAllowEdits.isEnabled = !sessionState.isActive
        }
        let isDark = traitCollection.userInterfaceStyle == .dark
        let successBg = isDark
            ? UIColor(red: 0x16 / 255.0, green: 0xA3 / 255.0, blue: 0x4A / 255.0, alpha: 0.22)
            : UIColor(red: 0xE8 / 255.0, green: 0xF8 / 255.0, blue: 0xEE / 255.0, alpha: 1.0)
        let successDot = UIColor(red: 0x16 / 255.0, green: 0xA3 / 255.0, blue: 0x4A / 255.0, alpha: 1.0)

        switch sessionState {
        case .idle:
            badgeView.backgroundColor = SFDesignTokens.subtleFill
            badgeDot.backgroundColor = .tertiaryLabel
            badgeLabel.textColor = .secondaryLabel
            badgeLabel.text = "未连接"
            joinBtn.isHidden = false; joinBtn.isEnabled = true; joinBtn.setTitle("加入协作房间", for: .normal)
            leaveBtn.isHidden = true
            stylePrimaryCTA(hostToggleBtn, title: "创建协作房间"); hostToggleBtn.isEnabled = true
            modeSeg.isEnabled = true

        case .connecting:
            badgeView.backgroundColor = SFDesignTokens.subtleFill
            badgeDot.backgroundColor = SFDesignTokens.brandAccent
            badgeLabel.textColor = .label
            badgeLabel.text = "连接中…"
            joinBtn.isHidden = false; joinBtn.isEnabled = false; joinBtn.setTitle("连接中…", for: .normal)
            leaveBtn.isHidden = false; leaveBtn.isEnabled = true
            hostToggleBtn.isEnabled = false
            modeSeg.isEnabled = false

        case .creating:
            badgeView.backgroundColor = SFDesignTokens.subtleFill
            badgeDot.backgroundColor = SFDesignTokens.brandAccent
            badgeLabel.textColor = .label
            badgeLabel.text = "创建中…"
            joinBtn.isEnabled = false
            styleDestructiveCTA(hostToggleBtn, title: "取消创建"); hostToggleBtn.isEnabled = true
            modeSeg.isEnabled = false

        case .connectedMember(_, let count, _):
            badgeView.backgroundColor = successBg
            badgeDot.backgroundColor = successDot
            badgeLabel.textColor = isDark ? UIColor(red: 0x86 / 255.0, green: 0xEF / 255.0, blue: 0xAC / 255.0, alpha: 1.0) : UIColor(red: 0x15 / 255.0, green: 0x80 / 255.0, blue: 0x3D / 255.0, alpha: 1.0)
            badgeLabel.text = count.map { "已连接 · \($0) 人" } ?? "已连接"
            joinBtn.isHidden = true
            leaveBtn.isHidden = false; leaveBtn.isEnabled = true
            hostToggleBtn.isEnabled = false
            modeSeg.isEnabled = false

        case .connectedHost(_, let count, _, _):
            badgeView.backgroundColor = successBg
            badgeDot.backgroundColor = successDot
            badgeLabel.textColor = isDark ? UIColor(red: 0x86 / 255.0, green: 0xEF / 255.0, blue: 0xAC / 255.0, alpha: 1.0) : UIColor(red: 0x15 / 255.0, green: 0x80 / 255.0, blue: 0x3D / 255.0, alpha: 1.0)
            badgeLabel.text = count.map { "已连接 · \($0) 人" } ?? "已连接"
            joinBtn.isEnabled = false
            leaveBtn.isHidden = true
            styleDestructiveCTA(hostToggleBtn, title: "结束并断开协作"); hostToggleBtn.isEnabled = true
            modeSeg.isEnabled = false

        case .reconnectingHost:
            badgeView.backgroundColor = SFDesignTokens.accentAmber.withAlphaComponent(0.18)
            badgeDot.backgroundColor = SFDesignTokens.accentAmber
            badgeLabel.textColor = SFDesignTokens.accentAmber
            badgeLabel.text = "房间运行中 · 正在重连"
            joinBtn.isEnabled = false
            styleDestructiveCTA(hostToggleBtn, title: "结束并断开协作"); hostToggleBtn.isEnabled = true
            modeSeg.isEnabled = false

        case .disconnecting:
            badgeView.backgroundColor = SFDesignTokens.subtleFill
            badgeDot.backgroundColor = .tertiaryLabel
            badgeLabel.textColor = .secondaryLabel
            badgeLabel.text = "断开中…"
            joinBtn.isEnabled = false
            leaveBtn.isEnabled = false
            hostToggleBtn.isEnabled = false
            modeSeg.isEnabled = false

        case .failed(let reason):
            badgeView.backgroundColor = SFDesignTokens.accentRose.withAlphaComponent(0.14)
            badgeDot.backgroundColor = SFDesignTokens.accentRose
            badgeLabel.textColor = SFDesignTokens.accentRose
            badgeLabel.text = "未连接"
            statusLabel.text = reason
            hostStatusLabel.text = reason
            joinBtn.isHidden = false; joinBtn.isEnabled = true; joinBtn.setTitle("加入协作房间", for: .normal)
            leaveBtn.isHidden = true
            stylePrimaryCTA(hostToggleBtn, title: "创建协作房间"); hostToggleBtn.isEnabled = true
            modeSeg.isEnabled = true
        }
        updateIdleTimer()
    }

    // MARK: - Keychain Token Status (§38.1 item 4)

    @objc private func refreshQuality() { qSeg.selectedSegmentIndex = CollabViewerQuality.current.rawValue }

    @objc private func defaultsChanged(_ note: Notification) {
        pendingDefaults = true
        applyPendingDefaults()
    }

    private func applyPendingDefaults() {
        guard pendingDefaults, !sessionState.isActive else { return }
        pendingDefaults = false
        if !joinEdited {
            endpointField.text = preferences.address
            loadScopedToken(for: preferences.address, into: tokenField)
        }
        if !hostEdited {
            hostRelayEndpointField.text = preferences.address
            loadScopedToken(for: preferences.address, into: hostTokenField)
        }
        refreshTokenStatus()
    }

    private func loadScopedToken(for address: String, into field: UITextField) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if field === hostTokenField { hostTokenEdited = false } else { joinTokenEdited = false }
        field.text = try? preferences.token(for: trimmed)
    }

    private func refreshTokenStatus() {
        let addr = endpointField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let entered = tokenField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if entered.isEmpty {
            tokenStatusLabel.text = "选填"
        } else if !addr.isEmpty, KeychainStore.read(key: "collab-token." + addr) == entered {
            tokenStatusLabel.text = "已存 Keychain"
        } else {
            tokenStatusLabel.text = "已填写"
        }
        let hostAddr = hostRelayEndpointField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hostEntered = hostTokenField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if hostEntered.isEmpty {
            hostTokenStatusLabel.text = "选填"
        } else if !hostAddr.isEmpty, KeychainStore.read(key: "collab-token." + hostAddr) == hostEntered {
            hostTokenStatusLabel.text = "已存 Keychain"
        } else {
            hostTokenStatusLabel.text = "已填写"
        }
    }

    // MARK: - Helpers

    private func makeKeyboardToolbar() -> UIToolbar {
        let bar = UIToolbar()
        bar.sizeToFit()
        bar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        return bar
    }

    private func configureCard(_ view: UIView) {
        view.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .secondarySystemGroupedBackground : .white }
        view.layer.cornerRadius = 14
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 0.5
        SFDesignTokens.setBorder(view, color: SFDesignTokens.hairlineBorder, width: view.layer.borderWidth)
    }

    private func makeInsetDivider() -> UIView {
        let wrap = UIView()
        let line = UIView()
        line.backgroundColor = SFDesignTokens.hairlineBorder
        line.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(line)
        NSLayoutConstraint.activate([
            wrap.heightAnchor.constraint(equalToConstant: 0.5),
            line.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 14),
            line.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            line.topAnchor.constraint(equalTo: wrap.topAnchor),
            line.bottomAnchor.constraint(equalTo: wrap.bottomAnchor)
        ])
        return wrap
    }

    private func makeFormRow(label: String, control: UIView) -> UIView {
        let title = UILabel()
        title.text = label
        title.font = .systemFont(ofSize: 15)
        title.textColor = .label
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [title, control])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        let holder = UIView()
        holder.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        holder.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: holder.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -6)
        ])
        return holder
    }

    private func makeQuickCard(symbol: String, badgeBg: UIColor, badgeTint: UIColor, title: String, subtitle: String, action: @escaping () -> Void) -> UIControl {
        let card = UIControl()
        configureCard(card)
        let badge = UIView()
        badge.backgroundColor = badgeBg
        badge.layer.cornerRadius = 10
        badge.layer.cornerCurve = .continuous
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)))
        icon.tintColor = badgeTint
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 34),
            badge.heightAnchor.constraint(equalToConstant: 34),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor)
        ])

        let tLbl = UILabel()
        tLbl.text = title
        tLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        tLbl.textColor = .label
        tLbl.isUserInteractionEnabled = false
        let sLbl = UILabel()
        sLbl.text = subtitle
        sLbl.font = .systemFont(ofSize: 12)
        sLbl.textColor = .secondaryLabel
        sLbl.numberOfLines = 2
        sLbl.isUserInteractionEnabled = false

        let stack = UIStackView(arrangedSubviews: [badge, tLbl, sLbl])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.setCustomSpacing(10, after: badge)
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14)
        ])
        card.isAccessibilityElement = true
        card.accessibilityTraits = .button
        card.accessibilityLabel = "\(title)，\(subtitle)"
        card.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return card
    }

    private func stylePrimaryCTA(_ b: UIButton, title: String) {
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        b.backgroundColor = SFDesignTokens.actionFill
        b.setTitleColor(SFDesignTokens.onActionFill, for: .normal)
        b.layer.cornerRadius = 23
        b.layer.cornerCurve = .continuous
    }

    private func styleDestructiveCTA(_ b: UIButton, title: String) {
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        b.backgroundColor = SFDesignTokens.accentRose.withAlphaComponent(0.12)
        b.setTitleColor(SFDesignTokens.accentRose, for: .normal)
        b.layer.cornerRadius = 23
        b.layer.cornerCurve = .continuous
    }

    // MARK: - Networking & Discovery

    private func wireClientCallbacks() {
        client.onMessage = { [weak self] data in
            self?.onRemoteEnvelope?(Data(data.utf8))
        }
        client.onConnected = { [weak self] in
            guard let self else { return }
            self.onConnected?(self.roomCode)
        }
        client.onDisconnected = { [weak self] in
            guard let self else { return }
            self.onDisconnected?()
            guard !self.replacingSocket, self.sessionState != .disconnecting else { return }
            if self.reconnectEnabled {
                self.retryLostConnection()
            } else if self.sessionState.isActive {
                self.sessionState = .failed(reason: "房间连接已断开")
            }
        }
        client.onWarning = { [weak self] message in self?.showStatus(message) }
        client.onError = { [weak self] message in
            guard let self else { return }
            if self.reconnectEnabled {
                self.showStatus(message)
            } else {
                self.sessionState = .failed(reason: message)
            }
        }

        discovery.onServersChanged = { [weak self] services in
            guard let self else { return }
            self.listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            self.discoveryCard.isHidden = services.isEmpty
            for s in services {
                let b = SFDesignTokens.button()
                b.setTitle("• \(s.name) (\(s.domain))", for: .normal)
                b.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
                b.contentHorizontalAlignment = .leading
                b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                b.setTitleColor(SFDesignTokens.brandText, for: .normal)
                b.addAction(UIAction { [weak self] _ in
                    self?.resolveAndPopulate(service: s)
                }, for: .touchUpInside)
                self.listStack.addArrangedSubview(b)
            }
            self.updatePreferredHeight()
        }
    }

    private func resolveAndPopulate(service: DiscoveredCollabService) {
        guard !sessionState.isActive else { return }
        cancelResolution()
        lastSelectedBonjourService = service
        joinEdited = true
        joinTokenEdited = false
        endpointField.text = nil
        tokenField.text = nil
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
        guard resolvingService === sender else { sender.stop(); return }
        let shouldAutoReconnect = autoReconnectAfterResolve
        autoReconnectAfterResolve = false
        defer {
            sender.stop()
            if resolvingService === sender { resolvingService = nil }
        }
        let port = sender.port > 0 ? sender.port : Int(EmbeddedCollabHostServer.defaultPort)
        var resolvedHost: String?
        if let addresses = sender.addresses {
            for addrData in addresses {
                let ip = addrData.withUnsafeBytes { rawBuf -> String? in
                    guard rawBuf.count >= MemoryLayout<sockaddr_in>.size else { return nil }
                    var address = rawBuf.loadUnaligned(as: sockaddr_in.self)
                    guard address.sin_family == UInt8(AF_INET), Int(address.sin_len) == MemoryLayout<sockaddr_in>.size else { return nil }
                    var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    guard inet_ntop(AF_INET, &address.sin_addr, &hostBuffer, socklen_t(hostBuffer.count)) != nil else { return nil }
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
            if shouldAutoReconnect, let fallback = lastConnectedEndpoint, reconnectEnabled {
                reconnect(to: fallback)
            } else {
                statusLabel.text = "未能解析有效局域网地址"
            }
            return
        }
        endpointField.text = url.absoluteString
        refreshTokenStatus()
        if shouldAutoReconnect && !roomCode.isEmpty {
            statusLabel.text = "网络切换后已更新主机地址，正在重新加入房间…"
            reconnect(to: url)
            return
        }
        statusLabel.text = "已解析服务地址，核对房间码后点击加入"
    }

    public func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard resolvingService === sender else { sender.stop(); return }
        let shouldAutoReconnect = autoReconnectAfterResolve
        autoReconnectAfterResolve = false
        sender.stop()
        if resolvingService === sender { resolvingService = nil }
        if shouldAutoReconnect, let fallback = lastConnectedEndpoint, reconnectEnabled {
            reconnect(to: fallback)
            return
        }
        statusLabel.text = "无法解析「\(sender.name)」地址，请手动输入或扫码加入"
    }

    private func applyEmbeddedHostPairingUI(info: EmbeddedCollabHostServer.HostInfo, httpReady: Bool, httpError: String?) {
        hostRoomCodeLabel.text = Self.formattedRoomCode(info.roomCode)
        pairingCard.isHidden = false
        if httpReady {
            activePairingURL = info.webViewerURLString
            hostAddressLabel.text = Self.sanitizedDisplayURL(info.webViewerURLString)
            qrImageView.image = CollabQRCodeGenerator.makeImage(from: info.webViewerURLString, size: 180)
            hostCopyBtn.isEnabled = true
            hostRetryHttpBtn.isHidden = true
        } else {
            // Do not display a broken web-viewer QR code when HTTP 8788 failed or is not ready (`P2-03`).
            activePairingURL = nil
            qrImageView.image = nil
            hostCopyBtn.isEnabled = false
            hostAddressLabel.text = httpError.map { "网页观看服务未就绪：\($0)" } ?? "正在准备网页观看服务…"
            hostRetryHttpBtn.isHidden = (httpError == nil)
        }
        updatePreferredHeight()
    }

    private func wireHostCallbacks() {
        hostServer.onStartFailed = { [weak self] reason in
            guard let self, self.ownsEmbeddedRoom else { return }
            self.disconnect()
            self.sessionState = .failed(reason: reason)
        }
        hostServer.onStarted = { [weak self] info in
            guard let self, self.ownsEmbeddedRoom, self.hostServer.isRunning else { return }
            self.roomCode = info.roomCode
            self.permitRoomEdits = self.hostAllowEdits.isOn
            self.cancelRetries()
            self.reconnectEnabled = true
            self.sessionState = .creating

            if let localURL = URL(string: "ws://127.0.0.1:\(info.port)/") {
                self.lastConnectedEndpoint = localURL
                if !self.client.connect(to: localURL, authToken: nil) {
                    self.joinFailed("无法连接本机房间")
                }
            }
        }
        hostServer.onHTTPViewerStateChanged = { [weak self] ready, info, errMsg in
            guard let self, self.ownsEmbeddedRoom, self.hostServer.isRunning, let info = info ?? self.hostServer.info else { return }
            self.applyEmbeddedHostPairingUI(info: info, httpReady: ready, httpError: errMsg)
        }
        hostServer.onHostAddressChanged = { [weak self] updatedInfo in
            guard let self, self.ownsEmbeddedRoom, self.hostServer.isRunning else { return }
            self.applyEmbeddedHostPairingUI(info: updatedInfo, httpReady: self.hostServer.isHTTPViewerReady, httpError: nil)
        }
        hostServer.onMemberCountChanged = { [weak self] count in
            guard let self, self.ownsEmbeddedRoom else { return }
            if case .connectedHost(let room, _, let viewers, let embedded) = self.sessionState {
                self.sessionState = .connectedHost(room: room, memberCount: count, webViewers: viewers, isEmbedded: embedded)
            }
        }
        hostServer.onStatusChanged = { [weak self] text in
            guard let self, self.ownsEmbeddedRoom else { return }
            self.hostStatusLabel.text = text
        }
    }

    private func toggleHost() {
        if sessionState.isActive {
            disconnect()
            return
        }
        if useRelayHost {
            let raw = hostRelayEndpointField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            connectManual(overrideEndpoint: raw, overrideCode: "", allowCreate: true)
        } else {
            cancelResolution()
            lastSelectedBonjourService = nil
            ownsEmbeddedRoom = true
            sessionState = .creating
            hostServer.allowEdits = hostAllowEdits.isOn
            hostServer.start(port: EmbeddedCollabHostServer.defaultPort)
        }
    }

    private func presentQRScanner() {
        guard !sessionState.isActive else { return }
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

    /// Parses all three pairing formats:
    /// 1. External relay URL: `http(s)://<host>[:port]/r/<6-digit>`
    /// 2. Embedded iPad direct URL: `http://<host>:8788/r/<6-digit>?ws=8787`
    /// 3. Legacy JSON: `{"url":"ws://...","room":"123456"}`
    public static func parseJoinPayload(_ raw: String) -> (wsURL: String, room: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Format 3: legacy JSON
        if trimmed.first == "{",
           let data = trimmed.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let urlStr = dict["url"] as? String,
           let url = URL(string: urlStr), url.query == nil,
           CollabSecurityPolicy.isAllowedEndpoint(url) {
            let room = (dict["room"] as? String) ?? ""
            guard room.isEmpty || (room.count == 6 && room.allSatisfy({ $0.isASCII && $0.isNumber })) else { return nil }
            return (url.absoluteString, room)
        }

        // Format 1 & 2: HTTP(S) viewer URL
        guard let parsed = URLComponents(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              parsed.user == nil, parsed.password == nil,
              let host = parsed.host, !host.isEmpty else {
            return nil
        }
        let pathParts = parsed.path.split(separator: "/").map(String.init)
        guard pathParts.count == 2, pathParts[0] == "r",
              pathParts[1].count == 6,
              pathParts[1].allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        let wsScheme = scheme == "https" ? "wss" : "ws"
        let ports = parsed.queryItems?.filter { $0.name == "ws" } ?? []
        var wsPort = parsed.port
        if let item = ports.first {
            guard ports.count == 1, let value = item.value, value.utf8.allSatisfy({ (48...57).contains($0) }),
                  let port = UInt16(value), port > 0 else { return nil }
            wsPort = Int(port)
        }
        if let wsPort, !(1...65535).contains(wsPort) { return nil }
        var wsComps = URLComponents()
        wsComps.scheme = wsScheme
        wsComps.host = host
        wsComps.port = wsPort
        wsComps.path = "/"
        guard let wsURL = wsComps.url, CollabSecurityPolicy.isAllowedEndpoint(wsURL) else {
            return nil
        }
        return (wsURL.absoluteString, pathParts[1])
    }

    func applyJoinPayloadForTesting(_ raw: String) {
        applyJoinPayload(raw, autoConnect: true)
    }

    private func applyJoinPayload(_ raw: String, autoConnect: Bool) {
        guard !sessionState.isActive else { return }
        guard let parsed = Self.parseJoinPayload(raw) else {
            statusLabel.text = "未检测到有效的房间配对链接或二维码信息"
            return
        }
        cancelResolution()
        lastSelectedBonjourService = nil
        joinEdited = true
        endpointField.text = parsed.wsURL
        roomCodeField.text = parsed.room
        tokenField.text = nil
        loadScopedToken(for: parsed.wsURL, into: tokenField)
        refreshTokenStatus()
        if parsed.room.isEmpty {
            statusLabel.text = "已填入地址，请补充 6 位房间码"
            return
        }
        if autoConnect {
            statusLabel.text = "已扫码识别，正在连接…"
            connectManual()
        } else {
            statusLabel.text = "已填入配对信息，点击「加入协作房间」连接"
        }
    }

    private func connectManual(overrideEndpoint: String? = nil, overrideCode: String? = nil, allowCreate: Bool = false) {
        guard !sessionState.isActive else { return }
        let raw = (overrideEndpoint ?? endpointField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let token = (allowCreate ? hostTokenField.text : tokenField.text)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = CollabPreferences.validated(raw), let scheme = url.scheme?.lowercased(),
              scheme == "wss" || (token ?? "").isEmpty else {
            statusLabel.text = "请输入有效的 wss:// 地址（或无 Token 的可信局域网 ws:// 地址）"
            hostStatusLabel.text = statusLabel.text
            return
        }
        let code = (overrideCode ?? roomCodeField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if allowCreate {
            guard code.isEmpty else { return }
        } else {
            guard code.count == 6 && code.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                statusLabel.text = "请输入 6 位数字房间码"
                return
            }
        }
        do {
            let value = token ?? ""
            let edited = allowCreate ? hostTokenEdited : joinTokenEdited
            // An unavailable or stale prefill must never implicitly delete the original token.
            if !edited, scheme == "wss", (try preferences.token(for: raw) ?? "") != value {
                loadScopedToken(for: raw, into: allowCreate ? hostTokenField : tokenField)
                refreshTokenStatus()
                showStatus("服务器凭据已更改，请重新确认后连接。")
                return
            }
            let edit: CollabPreferences.TokenEdit = edited ? (value.isEmpty ? .clear : .replace(value)) : .keep
            try preferences.save(address: raw, edit: edit)
        } catch {
            showStatus(error.localizedDescription)
            return
        }
        if allowCreate { lastSelectedBonjourService = nil }
        if let service = lastSelectedBonjourService,
           service.name.hasPrefix("SampiFolio-"),
           service.name.suffix(6) != Substring(code) {
            lastSelectedBonjourService = nil
        }
        cancelRetries()
        cancelResolution()
        retryToken = scheme == "wss" ? token : nil
        permitRoomEdits = allowCreate && hostAllowEdits.isOn
        roomCode = code
        if allowCreate {
            hostEdited = false
            hostTokenEdited = false
        } else {
            joinEdited = false
            joinTokenEdited = false
        }
        refreshTokenStatus()
        sessionState = allowCreate ? .creating : .connecting
        NotificationCenter.default.post(name: .sfCollabPreferencesChanged, object: self)
        if client.connect(to: url, authToken: scheme == "wss" ? token : nil) {
            lastConnectedEndpoint = url
        } else {
            sessionState = .failed(reason: "连接被拒绝，请检查 URL 或 TLS 策略")
        }
    }

    deinit {
        memberPathMonitor?.cancel()
        retryWork?.cancel()
        transferTimer?.invalidate()
        resolvingService?.stop()
        // Discovery and WebSocket owners cancel their own transports on release.
        hostServer.stop()
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = !CollabRoomViewController.idleTimerOwners.allObjects.isEmpty
        }
    }
}
