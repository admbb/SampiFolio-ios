import UIKit
import SFMath

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Register the 20 bundled KaTeX Computer Modern TTF fonts before any formula rendering.
        KaTeXFontLoader.registerBundledFonts()
        _ = SFFontCatalogStore.shared
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if connectingSceneSession.role == .windowExternalDisplayNonInteractive {
            let cfg = UISceneConfiguration(name: "Presentation Configuration", sessionRole: connectingSceneSession.role)
            cfg.delegateClass = PresentationSceneDelegate.self
            return cfg
        }
        let cfg = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        cfg.delegateClass = SceneDelegate.self
        return cfg
    }
}
