import UIKit
import Metal
import SFModel

/// External HDMI / AirPlay classroom projection scene delegate.
final class PresentationSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    /// True when at least one external HDMI/AirPlay display scene is currently connected (V15 §25).
    static var hasConnectedExternalDisplay: Bool {
        UIApplication.shared.connectedScenes.contains { scene in
            guard let ws = scene as? UIWindowScene else { return false }
            if #available(iOS 16.0, *) {
                return ws.session.role == .windowExternalDisplayNonInteractive
                    || ws.session.role == .windowExternalDisplay
            }
            return ws.session.role == .windowExternalDisplay
        }
    }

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

    func sceneWillResignActive(_ scene: UIScene) {
        (window?.rootViewController as? ProjectionController)?.pause()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        (window?.rootViewController as? ProjectionController)?.resume()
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
    private let frozenSnapshotView = UIImageView()
    private var lastSafeFrame: UIImage?
    private var lastSafeCanvasSize: CGSize = .zero
    private var lastSafeCaptureTime: CFTimeInterval = 0
    private var snapshotRevision: UInt64 = 0
    private var captureID: UInt64 = 0
    private var timer: Timer?
    private weak var source: WorkspaceViewController?
    private var revision: UUID?
    private var cachedFitMode: Int = UserDefaults.standard.integer(forKey: "sf.projection.fitMode")
    private var defaultsObserver: NSObjectProtocol?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        frozenSnapshotView.contentMode = .scaleToFill
        frozenSnapshotView.isHidden = true
        view.addSubview(projection)
        view.addSubview(cards)
        view.addSubview(frozenSnapshotView)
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
        resume()
    }

    func pause() {
        timer?.invalidate()
        timer = nil
        captureID &+= 1
    }

    func resume() {
        guard viewIfLoaded?.window != nil else { return }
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
            frozenSnapshotView.isHidden = true
            return
        }
        let currentRevision = workspace.presentationCanvas?.displayRevision ?? 0
        if source !== workspace || snapshotRevision != currentRevision {
            snapshotRevision = currentRevision
            captureID &+= 1
            lastSafeFrame = nil
            frozenSnapshotView.image = nil
            lastSafeCaptureTime = 0
        }
        switch workspace.presentationMode {
        case .black:
            projection.isHidden = true
            cards.isHidden = true
            frozenSnapshotView.isHidden = true
            return
        case .frozen:
            // Show ONLY the last safe cached frame (never leak strokes written during `.black`)
            // and re-layout strictly by `cachedFitMode` without pulling live canvas content (V15 §25).
            projection.isHidden = true
            cards.isHidden = true
            if let safeImg = lastSafeFrame, lastSafeCanvasSize.width > 0, lastSafeCanvasSize.height > 0,
               view.bounds.width > 0, view.bounds.height > 0 {
                let frame = fittedFrame(canvasSize: lastSafeCanvasSize, in: view.bounds, fitMode: cachedFitMode)
                frozenSnapshotView.image = safeImg
                frozenSnapshotView.frame = frame
                frozenSnapshotView.isHidden = false
            } else {
                frozenSnapshotView.isHidden = true
            }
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
                frozenSnapshotView.isHidden = true
            }
            return
        }
        frozenSnapshotView.isHidden = true
        projection.isHidden = false
        cards.isHidden = false
        let frame = fittedFrame(canvasSize: canvas.bounds.size, in: view.bounds, fitMode: cachedFitMode)
        let ratio = frame.width / canvas.bounds.width
        let size = frame.size
        projection.bounds = CGRect(origin: .zero, size: size)
        projection.center = CGPoint(x: frame.midX, y: frame.midY)
        cards.frame = projection.frame
        cards.clipsToBounds = true
        if source !== workspace {
            source = workspace
            layer.framebufferOnly = false
            layer.allowsNextDrawableTimeout = true
            layer.device = canvas.metalLayer.device
            layer.pixelFormat = canvas.metalLayer.pixelFormat
            layer.colorspace = SFColorSpace.sRGB
            revision = nil
            lastSafeFrame = nil
            lastSafeCanvasSize = .zero
        }
        if revision != workspace.presentationRevision {
            revision = workspace.presentationRevision
            cards.display(workspace.presentationCards)
        }
        let scale = view.window?.screen.scale ?? 1
        layer.contentsScale = scale
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        if layer.drawableSize != pixels { layer.drawableSize = pixels }
        let offset = CGPoint(x: canvas.physics.offset.x * ratio, y: canvas.physics.offset.y * ratio)
        let zoom = canvas.physics.scale * ratio
        cards.position(worldToScreen: { CGPoint(x: $0.x * zoom + offset.x, y: $0.y * zoom + offset.y) }, scale: zoom)
        let now = CACurrentMediaTime()
        var capture: ((MTLBuffer?, Int, Int, Int) -> Void)?
        if now - lastSafeCaptureTime >= 0.5 {
            lastSafeCaptureTime = now
            captureID &+= 1
            let id = captureID
            let canvasSize = canvas.bounds.size
            capture = { [weak self, weak workspace] buffer, width, height, row in
                guard let buffer else { return }
                let data = Data(bytes: buffer.contents(), count: row * height)
                guard let image = SFColorSpace.makeBGRA8Image(data: data, width: width, height: height, bytesPerRow: row) else { return }
                DispatchQueue.main.async {
                    guard let self, let workspace, self.source === workspace, self.captureID == id,
                          workspace.presentationCanvas?.displayRevision == currentRevision,
                          case .live = workspace.presentationMode else { return }
                    self.lastSafeFrame = UIImage(cgImage: image, scale: scale, orientation: .up)
                    self.lastSafeCanvasSize = canvasSize
                }
            }
        }
        _ = canvas.compositor.renderFrame(layer: layer, engine: canvas.engine, viewportSize: size,
            contentScale: scale, cameraOffset: offset, cameraScale: zoom, pageIndex: canvas.currentPageIndex,
            theme: canvas.currentTheme, timestampNs: UInt64(now * 1e9), projection: true, asyncSnapshot: capture,
            onAsyncTileReady: { [weak canvas] in DispatchQueue.main.async { canvas?.wakeDisplayLink() } })
    }

    private func fittedFrame(canvasSize: CGSize, in bounds: CGRect, fitMode: Int) -> CGRect {
        let ratio = fitMode == 1
            ? max(bounds.width / canvasSize.width, bounds.height / canvasSize.height)
            : min(bounds.width / canvasSize.width, bounds.height / canvasSize.height)
        let size = CGSize(width: canvasSize.width * ratio, height: canvasSize.height * ratio)
        return CGRect(x: bounds.midX - size.width * 0.5, y: bounds.midY - size.height * 0.5, width: size.width, height: size.height)
    }
}
