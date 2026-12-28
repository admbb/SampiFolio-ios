import UIKit
import SFUIKitDesign

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private static let activeWorkspaces = NSHashTable<WorkspaceViewController>.weakObjects()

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
        let process = ProcessInfo.processInfo
        let testing = process.environment["XCTestConfigurationFilePath"] != nil
            || process.environment["XCTestBundlePath"] != nil
            || process.arguments.contains { argument in
                let flag = argument.lowercased().filter { $0.isLetter }
                return flag.hasPrefix("uitest") || flag.hasPrefix("sfuitest")
            }
        let openingNote = connectionOptions.urlContexts.contains { $0.url.pathExtension.lowercased() == "mathnote" }
        if !testing && !openingNote && SFLaunchAnimationPreferences.isEnabled() {
            SFLaunchSplashView.present(in: window)
        }
        for context in connectionOptions.urlContexts {
            open(context.url)
        }
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        for context in contexts {
            open(context.url)
        }
    }

    private func open(_ url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "mathnote" else { return }
        DispatchQueue.main.async { [weak self] in
            (self?.window?.rootViewController as? WorkspaceViewController)?.importDocument(url)
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        if let workspace = window?.rootViewController as? WorkspaceViewController {
            Self.activeWorkspaces.add(workspace)
            WorkspaceViewController.presentationSource = workspace
            workspace.setNeedsStatusBarAppearanceUpdate()
            workspace.setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        _ = (window?.rootViewController as? WorkspaceViewController)?.flushWAL()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        let workspace = window?.rootViewController as? WorkspaceViewController
        releasePresentationSourceIfNeeded(for: workspace, excluding: scene)
        workspace?.cancelWorkspaceExports()
        flushWorkspaceWithBackgroundTask(workspace, name: "SampiFolioBackgroundFlush")
        workspace?.triggerAutoBackupIfEnabled(reason: "后台自动备份")
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        let workspace = window?.rootViewController as? WorkspaceViewController
        workspace?.cancelWorkspaceExports()
        flushWorkspaceWithBackgroundTask(workspace, name: "SampiFolioDisconnectFlush")
        releasePresentationSourceIfNeeded(for: workspace, excluding: scene)
    }

    @MainActor
    private final class BackgroundTaskToken {
        var id: UIBackgroundTaskIdentifier = .invalid
        func end() {
            if id != .invalid {
                UIApplication.shared.endBackgroundTask(id)
                id = .invalid
            }
        }
    }

    @MainActor
    private func flushWorkspaceWithBackgroundTask(_ workspace: WorkspaceViewController?, name: String) {
        guard let workspace else { return }
        let token = BackgroundTaskToken()
        token.id = UIApplication.shared.beginBackgroundTask(withName: name) {
            token.end()
        }
        defer { token.end() }
        _ = workspace.flushWAL()
    }

    private func releasePresentationSourceIfNeeded(for workspace: WorkspaceViewController?, excluding scene: UIScene) {
        if let workspace = workspace {
            Self.activeWorkspaces.remove(workspace)
        }
        guard WorkspaceViewController.presentationSource === workspace else { return }
        let fallback = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive && $0 !== scene }
            .compactMap { $0.windows.first?.rootViewController as? WorkspaceViewController }
            .first
            ?? Self.activeWorkspaces.allObjects.first(where: { $0 !== workspace })
        WorkspaceViewController.presentationSource = fallback
    }
}
