import UIKit
import SFUIKitDesign

/// Routes alerts, toasts, modal sheets, and wide-screen non-modal right-edge docked panels.
@MainActor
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
        host.present(SFGlassPanelController(root: vc), animated: true)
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
        let alert = SFGlassDialog(title: "SampiFolio", message: message, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "好", style: .default))
        (host.presentedViewController ?? host).present(alert, animated: true)
    }

    func showToast(_ text: String) {
        guard let view = host.view else { return }
        let pill = SFFloatingPillView(axis: .horizontal)
        pill.alpha = 0
        pill.isUserInteractionEnabled = false
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.numberOfLines = 0
        pill.contentStack.isLayoutMarginsRelativeArrangement = true
        pill.contentStack.directionalLayoutMargins = .init(top: 7, leading: 16, bottom: 7, trailing: 16)
        UIAccessibility.post(notification: .announcement, argument: text)
        label.textColor = .label
        pill.contentStack.addArrangedSubview(label)
        view.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -32),
            pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 62)
        ])
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18) {
            pill.alpha = 1
        } completion: { _ in
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25, delay: 2.0, options: []) {
                pill.alpha = 0
            } completion: { _ in
                pill.removeFromSuperview()
            }
        }
    }
}
