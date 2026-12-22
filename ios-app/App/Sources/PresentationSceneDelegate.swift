import UIKit

/// External HDMI / AirPlay classroom projection scene delegate.
final class PresentationSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let win = UIWindow(windowScene: windowScene)
        let vc = UIViewController()
        vc.view.backgroundColor = UIColor(red: 0.08, green: 0.10, blue: 0.13, alpha: 1.0)
        let label = UILabel()
        label.text = "SampiFolio 课堂投影视图"
        label.textColor = .white
        label.font = .systemFont(ofSize: 32, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        vc.view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: vc.view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: vc.view.centerYAnchor)
        ])
        win.rootViewController = vc
        win.makeKeyAndVisible()
        self.window = win
    }
}
