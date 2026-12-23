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
        win.rootViewController = ProjectionController()
        win.isHidden = false
        self.window = win
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        (window?.rootViewController as? ProjectionController)?.stop()
        window?.isHidden = true
        window = nil
    }
}

private final class ProjectionView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
}

/// Reuse the workspace compositor and texture pool. Keep the teacher's controls private.
private final class ProjectionController: UIViewController {
    private let projection = ProjectionView()
    private let cards = CanvasOverlayLayerView()
    private var timer: Timer?
    private weak var source: WorkspaceViewController?
    private var revision: UUID?
    private var cachedFitMode: Int = UserDefaults.standard.integer(forKey: "sf.projection.fitMode")
    private var defaultsObserver: NSObjectProtocol?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.addSubview(projection)
        view.addSubview(cards)
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            self?.cachedFitMode = UserDefaults.standard.integer(forKey: "sf.projection.fitMode")
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        cachedFitMode = UserDefaults.standard.integer(forKey: "sf.projection.fitMode")
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            self?.render()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let observer = defaultsObserver {
            NotificationCenter.default.removeObserver(observer)
            defaultsObserver = nil
        }
        source = nil
        revision = nil
    }

    deinit { stop() }

    private func render() {
        guard let workspace = WorkspaceViewController.presentationSource else {
            projection.isHidden = true
            cards.isHidden = true
            return
        }
        switch workspace.presentationMode {
        case .black:
            projection.isHidden = true
            cards.isHidden = true
            return
        case .frozen:
            return
        case .live:
            break
        }
        guard let canvas = workspace.presentationCanvas,
              !canvas.isSuspendedForExport,
              let layer = projection.layer as? CAMetalLayer,
              canvas.bounds.width > 0, canvas.bounds.height > 0,
              view.bounds.width > 0, view.bounds.height > 0 else {
            if workspace.presentationCanvas?.isSuspendedForExport != true {
                projection.isHidden = true
                cards.isHidden = true
            }
            return
        }
        projection.isHidden = false
        cards.isHidden = false
        let ratio: CGFloat
        switch cachedFitMode {
        case 1:
            ratio = max(view.bounds.width / canvas.bounds.width, view.bounds.height / canvas.bounds.height)
        default:
            ratio = min(view.bounds.width / canvas.bounds.width, view.bounds.height / canvas.bounds.height)
        }
        let size = CGSize(width: canvas.bounds.width * ratio, height: canvas.bounds.height * ratio)
        projection.bounds = CGRect(origin: .zero, size: size)
        projection.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        cards.frame = projection.frame
        cards.clipsToBounds = true
        if source !== workspace {
            source = workspace
            layer.device = canvas.metalLayer.device
            layer.pixelFormat = canvas.metalLayer.pixelFormat
            revision = nil
        }
        if revision != workspace.presentationRevision {
            revision = workspace.presentationRevision
            cards.display(workspace.presentationCards)
        }
        let scale = view.window?.screen.scale ?? 1
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        if layer.drawableSize != pixels { layer.drawableSize = pixels }
        let offset = CGPoint(x: canvas.physics.offset.x * ratio, y: canvas.physics.offset.y * ratio)
        let zoom = canvas.physics.scale * ratio
        cards.position(worldToScreen: { CGPoint(x: $0.x * zoom + offset.x, y: $0.y * zoom + offset.y) }, scale: zoom)
        _ = canvas.compositor.renderFrame(layer: layer, engine: canvas.engine, viewportSize: size,
            contentScale: scale, cameraOffset: offset, cameraScale: zoom, pageIndex: canvas.currentPageIndex,
            theme: canvas.currentTheme, timestampNs: UInt64(CACurrentMediaTime() * 1e9),
            onAsyncTileReady: { [weak canvas] in DispatchQueue.main.async { canvas?.wakeDisplayLink() } })
    }
}
