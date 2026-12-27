import UIKit
import SFUIKitDesign

/// Routes alerts, toasts, modal sheets, and wide-screen non-modal right-edge docked panels.
@MainActor
final class WorkspacePresentationRouter {
    private weak var host: UIViewController?
    private let sidePanel: SideDockedPanelHostView
    var beforePresentSheet: (() -> Void)?
    var beforePresentSheetAsync: ((@escaping () -> Void) -> Void)?

    init(host: UIViewController, sidePanel: SideDockedPanelHostView) {
        self.host = host
        self.sidePanel = sidePanel
    }

    var usesSideDock: Bool {
        guard let host = host else { return false }
        return host.view.safeAreaLayoutGuide.layoutFrame.width >= 900
    }

    static func makeGlassPanel(root: UIViewController, width: CGFloat = 808) -> UIViewController {
        SFGlassPanelController(root: root, width: width)
    }

    func presentSheet(_ vc: UIViewController) {
        guard host != nil else { return }
        beforePresentSheet?()
        let doPresent = { [weak self] in
            guard let host = self?.host, !host.isBeingDismissed else { return }
            host.present(Self.makeGlassPanel(root: vc), animated: true)
        }
        if let beforeAsync = beforePresentSheetAsync {
            beforeAsync(doPresent)
        } else {
            doPresent()
        }
    }

    func presentDockedOrSheet(_ vc: UIViewController, title: String) {
        guard let host = host else { return }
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
        presentReport(message, retriesRemaining: 2)
    }

    private func presentReport(_ message: String, retriesRemaining: Int) {
        guard let host = host, !host.isBeingDismissed else { return }
        var presenter: UIViewController = host
        while let next = presenter.presentedViewController, !next.isBeingDismissed {
            presenter = next
        }
        if let dismissing = presenter.presentedViewController, dismissing.isBeingDismissed {
            guard retriesRemaining > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.presentReport(message, retriesRemaining: retriesRemaining - 1)
            }
            return
        }
        guard !presenter.isBeingDismissed else { return }
        let alert = SFGlassDialog(title: "SampiFolio", message: message, preferredStyle: .alert)
        alert.addAction(SFDialogAction(title: "好", style: .default, allowsCommandReturn: true))
        presenter.present(alert, animated: true)
    }

    func showToast(_ text: String) {
        guard let view = host?.view else { return }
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
