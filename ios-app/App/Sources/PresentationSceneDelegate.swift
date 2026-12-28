import UIKit
import WebKit
import Metal
import SFModel

extension Notification.Name {
    static let sfExternalDisplayConnectionChanged = Notification.Name("sf.externalDisplayConnectionChanged")
    static let sfProjectionChanged = Notification.Name("sf.projectionChanged")
}

final class PresentationSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private static var connected = Set<String>()
    static var hasConnectedExternalDisplay: Bool { !connected.isEmpty }

    static func updateConnection(_ id: String, connected active: Bool) {
        if active { connected.insert(id) } else { connected.remove(id) }
        NotificationCenter.default.post(name: .sfExternalDisplayConnectionChanged, object: nil)
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let win = UIWindow(windowScene: windowScene)
        win.rootViewController = ProjectionController()
        win.isHidden = false
        window = win
        Self.updateConnection(session.persistentIdentifier, connected: true)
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
        Self.updateConnection(scene.session.persistentIdentifier, connected: false)
    }

    static func shouldAcceptWebSnapshot(
        capturedID: UInt64,
        currentID: UInt64,
        capturedContentRevision: UInt64,
        currentContentRevision: UInt64,
        capturedSource: PresentationContentSource,
        currentSource: PresentationContentSource,
        isTimerActive: Bool,
        isSameWebView: Bool,
        isSameWorkspace: Bool,
        mode: PresentationOutputMode,
        isWebLoading: Bool
    ) -> Bool {
        guard capturedID == currentID,
              capturedContentRevision == currentContentRevision,
              capturedSource == currentSource,
              isTimerActive,
              isSameWebView,
              isSameWorkspace,
              mode == .live,
              !isWebLoading else {
            return false
        }
        return true
    }
}

enum ProjectionPlan: Equatable {
    case black, frozen, countdown(backdrop: Bool), live(PresentationContentSource)

    static func resolve(mode: PresentationOutputMode, source: PresentationContentSource,
                        backdrop: Bool, slidesAvailable: Bool) -> Self {
        if mode == .black { return .black }
        if source == .countdown { return .countdown(backdrop: backdrop) }
        if mode == .frozen { return .frozen }
        if source == .splitClean && !slidesAvailable { return .live(.canvasOnly) }
        return .live(source)
    }

    static func split(_ bounds: CGRect, ratio: CGFloat) -> (slides: CGRect, canvas: CGRect) {
        let width = (bounds.width * min(0.50, max(0.25, ratio))).rounded()
        let parts = bounds.divided(atDistance: width, from: .minXEdge)
        return (parts.slice, parts.remainder)
    }
}

private final class ProjectionCountdownOverlayView: UIVisualEffectView {
    private let digits = UILabel()
    private var previous: Int?

    init(style: UIBlurEffect.Style) {
        super.init(effect: UIBlurEffect(style: style))
        layer.cornerRadius = 36
        layer.cornerCurve = .continuous
        clipsToBounds = true
        digits.textAlignment = .center
        digits.adjustsFontSizeToFitWidth = true
        digits.minimumScaleFactor = 0.2
        contentView.addSubview(digits)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        digits.frame = bounds.insetBy(dx: 20, dy: 8)
        digits.font = .monospacedDigitSystemFont(ofSize: max(24, bounds.height * 0.65), weight: .semibold)
    }

    func update(_ value: Int) {
        guard previous != value else { return }
        previous = value
        digits.text = String(format: "%02d:%02d", value / 60, value % 60)
        digits.textColor = value == 0 ? .systemOrange : .white
        digits.layer.removeAnimation(forKey: "pulse")
        if value == 0 && !UIAccessibility.isReduceMotionEnabled {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.46
            pulse.autoreverses = true
            pulse.repeatCount = 4
            pulse.duration = 0.7
            digits.layer.add(pulse, forKey: "pulse")
        }
    }
}

private final class ProjectionView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
}

private final class ProjectionController: UIViewController {
    private let canvasHost = UIView()
    private let projection = ProjectionView()
    private let cards = CanvasOverlayLayerView()
    private let mirrorImageView = UIImageView()
    private let frozenSnapshotView = UIImageView()
    private let countdown = ProjectionCountdownOverlayView(style: .systemUltraThinMaterialDark)
    private let waiting = UILabel()
    private var lastSafeFrame: UIImage?
    private var lastSafeCaptureTime: CFTimeInterval = 0
    private var captureID: UInt64 = 0
    private var timer: Timer?
    private weak var source: WorkspaceViewController?
    private weak var currentWeb: WKWebView?
    private var revision: UUID?
    private var plan: ProjectionPlan?
    private var cachedFitMode = 0
    private var lastImageTime: CFTimeInterval = 0
    private var pendingWebCaptureID: UInt64?
    private var lastWebContentRevision: UInt64?
    private var rendering = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        canvasHost.clipsToBounds = true
        canvasHost.addSubview(projection)
        canvasHost.addSubview(cards)
        waiting.textColor = .secondaryLabel
        waiting.overrideUserInterfaceStyle = .dark
        waiting.textAlignment = .center
        waiting.font = .systemFont(ofSize: 32, weight: .medium)
        waiting.adjustsFontSizeToFitWidth = true
        for child in [canvasHost, mirrorImageView, waiting, frozenSnapshotView, countdown] {
            child.isHidden = true
            child.clipsToBounds = true
            view.addSubview(child)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged),
                                               name: .sfProjectionChanged, object: nil)
    }

    @objc private func settingsChanged() {
        cachedFitMode = UserDefaults.standard.integer(forKey: "sf.projection.fitMode")
        if timer != nil { render() }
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
        pause()
        let clock = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.render() }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
        settingsChanged()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        pause()
    }

    func stop() {
        pause()
        source = nil
        lastSafeFrame = nil
        NotificationCenter.default.removeObserver(self)
    }

    deinit { timer?.invalidate() }

    private func hideAll() {
        canvasHost.isHidden = true
        mirrorImageView.isHidden = true
        frozenSnapshotView.isHidden = true
        countdown.isHidden = true
        waiting.isHidden = true
    }

    private func render() {
        guard !rendering, !view.bounds.isEmpty else { return }
        rendering = true
        defer { rendering = false }
        guard let workspace = WorkspaceViewController.presentationSource else {
            hideAll()
            source = nil
            lastSafeFrame = nil
            return
        }
        let bounds = view.bounds
        let next = ProjectionPlan.resolve(mode: workspace.presentationMode, source: workspace.presentationContentSource,
                                          backdrop: workspace.countdownUsesFrozenFrame, slidesAvailable: workspace.projectedSlides != nil)
        if source !== workspace || next != plan {
            hideAll()
            captureID &+= 1
            lastImageTime = 0
            lastSafeCaptureTime = 0
            currentWeb = nil
            lastWebContentRevision = nil
            mirrorImageView.image = nil
            frozenSnapshotView.image = nil
            if source !== workspace {
                source = workspace
                revision = nil
                lastSafeFrame = nil
            }
            if case .live = next { lastSafeFrame = nil }
            plan = next
        }
        let fit: UIView.ContentMode = cachedFitMode == 1 ? .scaleAspectFill : .scaleAspectFit
        switch next {
        case .black:
            hideAll()
        case .frozen, .countdown:
            frozenSnapshotView.frame = bounds
            frozenSnapshotView.contentMode = fit
            frozenSnapshotView.image = lastSafeFrame
            frozenSnapshotView.isHidden = next == .countdown(backdrop: false)
            if case .countdown = next {
                countdown.frame = bounds.insetBy(dx: bounds.width * 0.14, dy: bounds.height * 0.29)
                countdown.update(workspace.projectedSeconds)
                countdown.isHidden = false
            }
        case .live(let content):
            guard content == .browserFullscreen || workspace.presentationCanvas?.isSuspendedForExport != true else { return }
            switch content {
            case .canvasOnly:
                renderCanvas(workspace, in: bounds)
            case .mirrorWorkspace:
                mirrorImageView.frame = bounds
                mirrorImageView.contentMode = fit
                renderMirror(workspace)
            case .splitClean:
                let areas = ProjectionPlan.split(bounds, ratio: workspace.projectionSplitRatio)
                renderWeb(workspace.projectedSlides, in: areas.slides, fit: .scaleAspectFit, placeholder: "等待 Slidev 课件…")
                renderCanvas(workspace, in: areas.canvas)
            case .slidevFullscreen:
                let target = fittedFrame(canvasSize: CGSize(width: 16, height: 9), in: bounds, fitMode: 0)
                renderWeb(workspace.projectedSlides, in: target, fit: .scaleAspectFit, placeholder: "等待 Slidev 课件…")
            case .geogebraFullscreen:
                renderWeb(workspace.projectedGeometry, in: bounds, fit: fit, placeholder: "等待 GeoGebra 视图…")
            case .browserFullscreen:
                renderWeb(workspace.projectedBrowser, in: bounds, fit: fit, placeholder: "等待内置浏览器页面…")
            case .countdown: break
            }
        }
    }

    private func renderMirror(_ workspace: WorkspaceViewController) {
        let now = CACurrentMediaTime()
        guard now - lastImageTime >= 1.0 / 18, pendingWebCaptureID != captureID,
              let screen = workspace.viewIfLoaded, !screen.bounds.isEmpty else { return }
        lastImageTime = now
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(1, 1920 / max(screen.bounds.width, screen.bounds.height))
        format.opaque = true
        var success = false
        let image = UIGraphicsImageRenderer(size: screen.bounds.size, format: format).image { _ in
            success = screen.drawHierarchy(in: screen.bounds, afterScreenUpdates: false)
        }
        guard success, workspace.presentationMode == .live, workspace.presentationContentSource == .mirrorWorkspace else { return }
        mirrorImageView.image = image
        mirrorImageView.isHidden = false
        lastSafeFrame = image
    }

    private func renderWeb(_ web: WKWebView?, in area: CGRect, fit: UIView.ContentMode, placeholder: String) {
        let contentRev = source?.projectedWebContentRevision ?? 0
        if currentWeb !== web || lastWebContentRevision != contentRev || (web == nil && mirrorImageView.image != nil) {
            lastWebContentRevision = contentRev
            captureID &+= 1
            currentWeb = web
            mirrorImageView.image = nil
            lastSafeFrame = nil
        }
        waiting.frame = area
        waiting.text = placeholder
        waiting.isHidden = mirrorImageView.image != nil
        mirrorImageView.frame = area
        mirrorImageView.contentMode = fit
        mirrorImageView.isHidden = mirrorImageView.image == nil
        let now = CACurrentMediaTime()
        guard let web, !web.bounds.isEmpty, pendingWebCaptureID != captureID, now - lastImageTime >= 1.0 / 15 else { return }
        pendingWebCaptureID = captureID
        lastImageTime = now
        let id = captureID
        let capturedSource = source?.presentationContentSource ?? .canvasOnly
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        config.snapshotWidth = NSNumber(value: Double(min(area.width, 1920 / max(web.contentScaleFactor, 1))))
        web.takeSnapshot(with: config) { [weak self, weak web] image, _ in
            guard let self else { return }
            if self.pendingWebCaptureID == id { self.pendingWebCaptureID = nil }
            guard let web, let workspace = self.source,
                  capturedSource != .browserFullscreen || workspace.projectedBrowser === web,
                  PresentationSceneDelegate.shouldAcceptWebSnapshot(
                      capturedID: id,
                      currentID: self.captureID,
                      capturedContentRevision: contentRev,
                      currentContentRevision: workspace.projectedWebContentRevision,
                      capturedSource: capturedSource,
                      currentSource: workspace.presentationContentSource,
                      isTimerActive: self.timer != nil,
                      isSameWebView: self.currentWeb === web,
                      isSameWorkspace: workspace === WorkspaceViewController.presentationSource,
                      mode: workspace.presentationMode,
                      isWebLoading: web.isLoading
                  ),
                  let image else { return }
            self.mirrorImageView.image = image
            self.mirrorImageView.isHidden = false
            self.waiting.isHidden = true
            if workspace.presentationContentSource != .splitClean { self.lastSafeFrame = image }
        }
    }

    private func renderCanvas(_ workspace: WorkspaceViewController, in area: CGRect) {
        guard let canvas = workspace.presentationCanvas, !canvas.bounds.isEmpty,
              let layer = projection.layer as? CAMetalLayer else {
            canvasHost.isHidden = true
            return
        }
        canvasHost.frame = area
        canvasHost.isHidden = false
        let insets = canvas.visibleContentInsets
        let visible = canvas.bounds.inset(by: insets)
        guard !visible.isEmpty else { return }
        let frame = fittedFrame(canvasSize: visible.size, in: canvasHost.bounds, fitMode: cachedFitMode)
        let ratio = frame.width / visible.width
        let size = frame.size
        projection.frame = frame
        cards.frame = frame
        cards.clipsToBounds = true
        if revision == nil {
            layer.framebufferOnly = false
            layer.allowsNextDrawableTimeout = true
            layer.device = canvas.metalLayer.device
            layer.pixelFormat = canvas.metalLayer.pixelFormat
            layer.colorspace = SFColorSpace.sRGB
        }
        if revision != workspace.presentationRevision {
            revision = workspace.presentationRevision
            cards.display(workspace.presentationCards)
        }
        let scale = view.window?.screen.scale ?? 1
        layer.contentsScale = scale
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        if layer.drawableSize != pixels { layer.drawableSize = pixels }
        let offset = CGPoint(x: (canvas.physics.offset.x - visible.minX) * ratio,
                             y: (canvas.physics.offset.y - visible.minY) * ratio)
        let zoom = canvas.physics.scale * ratio
        cards.position(worldToScreen: { CGPoint(x: $0.x * zoom + offset.x, y: $0.y * zoom + offset.y) }, scale: zoom)
        let now = CACurrentMediaTime()
        var capture: ((MTLBuffer?, Int, Int, Int) -> Void)?
        if now - lastSafeCaptureTime >= 0.5 {
            lastSafeCaptureTime = now
            let id = captureID
            let currentRevision = canvas.displayRevision
            let page = canvas.currentPageIndex
            let model = revision
            capture = { [weak self, weak workspace] buffer, width, height, row in
                guard let buffer else { return }
                let data = Data(bytes: buffer.contents(), count: row * height)
                guard let image = SFColorSpace.makeBGRA8Image(data: data, width: width, height: height, bytesPerRow: row) else { return }
                DispatchQueue.main.async {
                    guard let self, let workspace, self.source === workspace, self.captureID == id,
                          self.revision == model, self.lastSafeCaptureTime == now,
                          workspace.presentationCanvas?.displayRevision == currentRevision,
                          workspace.presentationCanvas?.currentPageIndex == page,
                          workspace.presentationMode == .live else { return }
                    self.cacheCanvas(UIImage(cgImage: image, scale: scale, orientation: .up),
                                     split: workspace.presentationContentSource == .splitClean,
                                     hasCards: !workspace.presentationCards.isEmpty)
                }
            }
        }
        _ = canvas.compositor.renderFrame(layer: layer, engine: canvas.engine, viewportSize: size,
            contentScale: scale, cameraOffset: offset, cameraScale: zoom, pageIndex: canvas.currentPageIndex,
            theme: canvas.currentTheme, timestampNs: UInt64(now * 1e9), projection: true, asyncSnapshot: capture,
            onAsyncTileReady: { [weak canvas] in DispatchQueue.main.async { canvas?.wakeDisplayLink() } })
    }

    // Freeze only the student-facing layers, never the teacher's toolbars or private notes.
    private func cacheCanvas(_ image: UIImage, split: Bool, hasCards: Bool) {
        guard split || hasCards else { lastSafeFrame = image; return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let bounds = split ? view.bounds : projection.bounds
        guard !bounds.isEmpty else { return }
        lastSafeFrame = UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
            UIColor.black.setFill()
            context.fill(bounds)
            if split {
                if let slide = mirrorImageView.image {
                    slide.draw(in: fittedFrame(canvasSize: slide.size, in: mirrorImageView.frame, fitMode: 0))
                }
                context.cgContext.clip(to: canvasHost.frame)
                let origin = projection.convert(.zero as CGPoint, to: view)
                context.cgContext.translateBy(x: origin.x, y: origin.y)
            }
            image.draw(in: projection.bounds)
            if hasCards { cards.layer.render(in: context.cgContext) }
        }
    }

    private func fittedFrame(canvasSize: CGSize, in bounds: CGRect, fitMode: Int) -> CGRect {
        let ratio = fitMode == 1
            ? max(bounds.width / canvasSize.width, bounds.height / canvasSize.height)
            : min(bounds.width / canvasSize.width, bounds.height / canvasSize.height)
        let size = CGSize(width: canvasSize.width * ratio, height: canvasSize.height * ratio)
        return CGRect(x: bounds.midX - size.width * 0.5, y: bounds.midY - size.height * 0.5, width: size.width, height: size.height)
    }
}
