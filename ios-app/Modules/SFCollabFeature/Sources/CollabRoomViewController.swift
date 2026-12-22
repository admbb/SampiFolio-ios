import UIKit
import SFNetwork
import SFUIKitDesign

/// LAN Collaboration controller discovering Android `collab-server` via `_sampifolio._tcp`.
public final class CollabRoomViewController: UIViewController {
    private let discovery = LanDiscoveryService()
    private let statusLabel = UILabel()

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "局域网协作（兼容 Android 8787）"
        view.backgroundColor = .systemGroupedBackground

        statusLabel.numberOfLines = 0
        statusLabel.text = "正在扫描局域网 _sampifolio._tcp 服务…"
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
        ])

        discovery.onServersChanged = { [weak self] names in
            if names.isEmpty {
                self?.statusLabel.text = "暂未发现局域网协作房间（请确认 Android 端或 collab-server 已启动）"
            } else {
                self?.statusLabel.text = "已发现协作服务：\n" + names.joined(separator: "\n")
            }
        }
        discovery.start()
    }

    deinit {
        discovery.stop()
    }
}
