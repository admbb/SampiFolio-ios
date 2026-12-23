import UIKit
import SFUIKitDesign

/// Routes alerts, toasts, modal sheets, and wide-screen non-modal right-edge docked panels.
final class WorkspacePresentationRouter {
    private unowned let host: UIViewController
    private let sidePanel: SideDockedPanelHostView
    var beforePresentSheet: (() -> Void)?

    init(host: UIViewController, sidePanel: SideDockedPanelHostView) {
        self.host = host
        self.sidePanel = sidePanel
    }

    var usesSideDock: Bool {
        host.view.safeAreaLayoutGuide.layoutFrame.width >= 900
    }

    func presentSheet(_ vc: UIViewController) {
        beforePresentSheet?()
        let nav = UINavigationController(rootViewController: vc)
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak nav] _ in nav?.dismiss(animated: true) }
        )
        nav.modalPresentationStyle = .pageSheet
        host.present(nav, animated: true)
    }

    func presentDockedOrSheet(_ vc: UIViewController, title: String) {
        if usesSideDock {
            sidePanel.show(vc, title: title, in: host)
        } else {
            presentSheet(vc)
        }
    }

    func hideSidePanelIfUnpinned() {
        if usesSideDock {
            sidePanel.hideIfUnpinned()
        }
    }

    func report(_ message: String) {
        let alert = UIAlertController(title: "SampiFolio", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        (host.presentedViewController ?? host).present(alert, animated: true)
    }

    func showToast(_ text: String) {
        guard let view = host.view else { return }
        let pill = SFFloatingPillView(axis: .horizontal)
        pill.alpha = 0
        pill.isUserInteractionEnabled = false
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .label
        pill.contentStack.addArrangedSubview(label)
        view.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 62)
        ])
        UIView.animate(withDuration: 0.18) {
            pill.alpha = 1
        } completion: { _ in
            UIView.animate(withDuration: 0.25, delay: 1.4, options: []) {
                pill.alpha = 0
            } completion: { _ in
                pill.removeFromSuperview()
            }
        }
    }
}
