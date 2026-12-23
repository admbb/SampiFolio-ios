import UIKit
import SFUIKitDesign

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.tintColor = SFDesignTokens.accent
        window.rootViewController = WorkspaceViewController()
        window.makeKeyAndVisible()
        self.window = window
        if let url = connectionOptions.urlContexts.first?.url { open(url) }
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        if let url = contexts.first?.url { open(url) }
    }

    private func open(_ url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "mathnote" else { return }
        DispatchQueue.main.async { [weak self] in
            (self?.window?.rootViewController as? WorkspaceViewController)?.importDocument(url)
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        WorkspaceViewController.presentationSource = window?.rootViewController as? WorkspaceViewController
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        let workspace = window?.rootViewController as? WorkspaceViewController
        if WorkspaceViewController.presentationSource === workspace { WorkspaceViewController.presentationSource = nil }
        workspace?.flushWAL()
        workspace?.triggerAutoBackupIfEnabled(reason: "后台自动备份")
    }
}
