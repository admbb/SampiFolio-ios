import UIKit
import QuartzCore
import Metal
import SFModel
import SFMetalRenderer
import CSampiFolioCore

/// Weak proxy preventing `CADisplayLink` from creating a retain cycle with `CanvasMetalView` (H4 fix).
private final class DisplayLinkProxy: NSObject {
    weak var target: CanvasMetalView?

    init(target: CanvasMetalView) {
        self.target = target
    }

    @objc func tick(_ link: CADisplayLink) {
        target?.handleDisplayLinkTick(link)
    }
}

/// Pure UIKit + `CAMetalLayer` main stage host (ZERO SwiftUI, ZERO `MTKView`, ZERO `UIScrollView`).
/// - Captures 240Hz coalesced, predicted, and estimated-update Apple Pencil samples
///   directly into the Rust lock-free SPSC ring buffer (`sf_input_push_sample`).
/// - Drives 120Hz ProMotion frame-locked rendering via `CADisplayLink`.
public final class CanvasMetalView: UIView {
    public override class var layerClass: AnyClass { CAMetalLayer.self }
    public var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    public let engine: OpaquePointer
    public let compositor: FrameCompositor
    public let physics = ViewportPhysicsController()
    public let pencilBridge = PencilInteractionBridge()
    public let gestureRouter = CanvasGestureRouter()

    public var currentTheme: SFPaperTheme = .warmIvory {
        didSet {
            syncAppearance()
        }
    }
    public var currentPageIndex: UInt32 = 0 {
        didSet {
            if oldValue != currentPageIndex {
                cancelCanvasInteraction()
                sf_engine_activate_page(engine, currentPageIndex)
                compositor.pdfRasterizer.trimCache(keepingPage: Int(currentPageIndex))
            }
            equalsGuide.reset()
            wakeDisplayLink()
        }
    }
    public var onZoomChanged: ((CGFloat) -> Void)?
    public var onCameraChanged: (() -> Void)?
    public var onPencilDoubleTap: ((UIPencilPreferredAction) -> Void)?
    public var onRequestUndoRedo: ((Bool) -> Void)?
    /// Fired once in `touchesBegan` after touch filtering, tool routing, and pushing `SF_SAMPLE_PHASE_BEGAN` (V13 §18.6).
    public var onStrokeBegan: ((UITouch.TouchType, SFToolType) -> Void)?
    public var onStrokeCommitted: (() -> Void)?
    /// Optional low-overhead live stroke callback for browser classroom viewing (skips predicted touches).
    public var onLiveStrokeEvent: ((_ phase: UInt8, _ tool: SFToolType, _ worldPoint: CGPoint, _ strokeSeq: UInt64) -> Void)?
    public var isPencilContactActive: Bool {
        activePencilTouch?.type == .pencil || activeHandTouch?.type == .pencil
    }
    public var isStrokeActive: Bool { activePencilTouch != nil }
    /// Lightweight callback fired once per presented frame for the optional Performance HUD.
    public var onFrameRendered: (() -> Void)?

    private var displayLink: CADisplayLink?
    private var lastFrameTime: CFTimeInterval = 0
    private var idleSinceTime: CFTimeInterval = 0
    private var lastAppliedFrameRateRange: CAFrameRateRange?
    private var cachedMaxFps: Float = 0
    private var latestTouchTimestamp: TimeInterval = 0
    private var lastLatencyRecordTime: CFTimeInterval = 0
    private var latencyRing = [Double](repeating: 0, count: 60)
    private var latencySortScratch = [Double](repeating: 0, count: 60)
    private var latencyWriteIndex = 0
    private var latencyCount = 0
    private var strokeSeq: UInt32 = 0
    private var activePencilTouch: UITouch?
    private var activeHandTouch: UITouch?
    private var handLastPoint: CGPoint = .zero
    private var lastRealScreenPoint: CGPoint = .zero
    private var lastRealTouchTimestamp: TimeInterval = 0
    private var hasLastRealSample: Bool = false
    private var lastScreenSpeedPtPerSec: CGFloat = 0
    private var lastRealDirX: CGFloat = 0
    private var lastRealDirY: CGFloat = 0
    private var hasLastRealDir: Bool = false
    private var lastTurnCos: CGFloat = 1.0
    private var cachedInkFeel: SFInkFeelConfig
    private var holdSnapWork: DispatchWorkItem?
    private var holdSnapAnchor: CGPoint = .zero
    private var holdSnapDeadline: CFTimeInterval = 0
    private var holdSnapFired = false
    private let snapFeedback = UIImpactFeedbackGenerator(style: .light)
    public var holdToSnapEnabled: Bool = true
    public var onSmartShapeSnapped: ((UInt8) -> Void)?
    public let equalsGuide = EqualsAlignGuideView(frame: .zero)
    private var strokeStartWorld: CGPoint = .zero
    private var strokeEndWorld: CGPoint = .zero
    private var strokeMinY: CGFloat = 0
    private var strokeMaxY: CGFloat = 0
    private var needsRedraw = true
    private var lastViewport = CGSize.zero
    private var selectionPending = false
    private var hoverEnded = false
    /// Zero-allocation latest Apple Pencil screen coordinates (read per display frame by Spotlight).
    public private(set) var latestPencilScreenPoint: CGPoint = .zero
    public private(set) var hasActivePencilPoint: Bool = false
    public var onSelectionChanged: ((CGRect?) -> Void)?
    public var onTextTapRequested: ((CGPoint) -> Void)?
    public var activeTool: SFToolType = .pen
    public var pencilOnlyMode: Bool = false {
        didSet {
            gestureRouter.singleFingerPanEnabled = pencilOnlyMode
            if pencilOnlyMode {
                // Cancel any active non-pencil stroke cleanly so no dangling stroke remains (V14 §20.1).
                if let active = activePencilTouch, active.type != .pencil {
                    cancelHoldSnap()
                    let wasSnapped = holdSnapFired
                    holdSnapFired = false
                    if !wasSnapped {
                        pushTouchSample(active, phase: UInt8(SF_SAMPLE_PHASE_CANCELLED), extraFlags: 0)
                    }
                    activePencilTouch = nil
                    wakeDisplayLink()
                }
                if let hand = activeHandTouch, hand.type != .pencil {
                    activeHandTouch = nil
                }
            } else {
                gestureRouter.cancelSingleFingerPan()
            }
        }
    }
    /// Returns true if a page swipe in direction `-1` (prev) / `+1` (next) is allowed right now.
    public var canSwipePage: ((Int) -> Bool)?
    /// Returns true when the current page is the last page so right-edge pull shows "松手新建一页".
    public var isOnLastPageForSwipeNew: (() -> Bool)?
    /// Fired when a qualifying A4 page-edge horizontal swipe ends.
    public var onPageSwipeRequested: ((Int) -> Void)?
    public var newPageAccent: UIColor = .systemIndigo {
        didSet { refreshNewPageColors() }
    }
    private var isNewPageReady = false
    private let swipeNewPagePill = UIView()
    private let swipeNewPageIcon = UIImageView()
    private let swipeNewPageLabel = UILabel()
    private var preSwipeOffset: CGPoint = .zero
    private var leftPageEdgeVisibleAtSwipeStart = false
    private var rightPageEdgeVisibleAtSwipeStart = false
    private let pageSwipeHaptic = UIImpactFeedbackGenerator(style: .light)
    /// When true, `CADisplayLink` ticks skip rendering so async offscreen PDF export has exclusive access to `engine`.
    public private(set) var displayRevision: UInt64 = 0
    private var lastValidWorld: CGPoint?
    public var isSuspendedForExport: Bool = false {
        didSet {
            if isSuspendedForExport { cancelCanvasInteraction(); sf_engine_flush_input(engine) }
            else { wakeDisplayLink() }
        }
    }

    private func cancelCanvasInteraction() {
        if let touch = activePencilTouch {
            pushTouchSample(touch, phase: UInt8(SF_SAMPLE_PHASE_CANCELLED), extraFlags: 0)
        }
        activePencilTouch = nil
        activeHandTouch = nil
        hasActivePencilPoint = false
        cancelHoldSnap()
        holdSnapFired = false
        resetRealSampleVelocity()
        lastValidWorld = nil
    }

    public func prepareForClear() {
        cancelCanvasInteraction()
        displayRevision &+= 1
        equalsGuide.reset()
        selectionPending = false
        hoverEnded = false
        wakeDisplayLink()
    }

    @objc private func suspendScene(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene, scene === window?.windowScene else { return }
        cancelCanvasInteraction()
        sf_engine_flush_input(engine)
        compositor.isSuspended = true
        displayLink?.isPaused = true
    }

    @objc private func resumeScene(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene, scene === window?.windowScene else { return }
        compositor.isSuspended = false
        wakeDisplayLink()
    }

    public init?(frame: CGRect, engine: OpaquePointer, context: MetalContext) {
        guard let compositor = FrameCompositor(context: context, tileCapacity: 256) else {
            return nil
        }
        self.engine = engine
        self.compositor = compositor
        self.cachedInkFeel = sf_engine_get_feel_config(engine, UInt8(SFPenNibStyle.fountain.rawValue))
        super.init(frame: frame)

        isMultipleTouchEnabled = true
        isExclusiveTouch = true
        backgroundColor = .clear

        metalLayer.device = context.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.colorspace = SFColorSpace.sRGB
        metalLayer.framebufferOnly = false
        metalLayer.maximumDrawableCount = 3
        metalLayer.presentsWithTransaction = false
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.isOpaque = true

        equalsGuide.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        equalsGuide.frame = bounds
        syncAppearance()
        addSubview(equalsGuide)

        swipeNewPagePill.isUserInteractionEnabled = false
        swipeNewPagePill.layer.cornerRadius = 18
        swipeNewPagePill.layer.cornerCurve = .continuous
        swipeNewPagePill.layer.borderWidth = 0.5
        swipeNewPagePill.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x23 / 255.0, green: 0x26 / 255.0, blue: 0x2C / 255.0, alpha: 0.92)
                : UIColor(white: 1.0, alpha: 0.92)
        }
        swipeNewPagePill.alpha = 0
        swipeNewPagePill.isHidden = true
        swipeNewPageIcon.image = UIImage(
            systemName: "plus.circle",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        swipeNewPageIcon.tintColor = .secondaryLabel
        swipeNewPageIcon.contentMode = .scaleAspectFit
        swipeNewPageLabel.text = "松手新建一页"
        swipeNewPageLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        swipeNewPageLabel.textColor = .secondaryLabel
        let pillStack = UIStackView(arrangedSubviews: [swipeNewPageIcon, swipeNewPageLabel])
        pillStack.axis = .horizontal
        pillStack.alignment = .center
        pillStack.spacing = 6
        pillStack.translatesAutoresizingMaskIntoConstraints = false
        swipeNewPagePill.addSubview(pillStack)
        NSLayoutConstraint.activate([
            pillStack.leadingAnchor.constraint(equalTo: swipeNewPagePill.leadingAnchor, constant: 12),
            pillStack.trailingAnchor.constraint(equalTo: swipeNewPagePill.trailingAnchor, constant: -12),
            pillStack.centerYAnchor.constraint(equalTo: swipeNewPagePill.centerYAnchor)
        ])
        addSubview(swipeNewPagePill)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePaperAppearanceNotification),
            name: .sfPaperFollowSystemDarkDidChange,
            object: nil
        )
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: CanvasMetalView, _) in
                view.syncAppearance()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(suspendScene(_:)), name: UIScene.willDeactivateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(resumeScene(_:)), name: UIScene.didActivateNotification, object: nil)
        setupInteractions()
        setupDisplayLink()
    }

    @objc private func handlePaperAppearanceNotification() {
        syncAppearance()
    }

    public func syncAppearance() {
        refreshNewPageColors()
        let isDark = traitCollection.userInterfaceStyle == .dark
        compositor.isDarkAppearance = isDark
        equalsGuide.isDarkTheme = currentTheme.resolvedColors(darkMode: isDark).isDark
        wakeDisplayLink()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            refreshFrameRateRange()
            syncAppearance()
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            syncAppearance()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        tearDown()
    }

    /// Deterministically invalidates CADisplayLink and async bake callbacks before engine destruction.
    public func tearDown() {
        cancelHoldSnap()
        displayLink?.invalidate()
        displayLink = nil
        NotificationCenter.default.removeObserver(self)
        compositor.tearDown()
    }

    public override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            displayLink?.isPaused = true
        } else {
            if displayLink == nil {
                setupDisplayLink()
            }
            wakeDisplayLink()
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(
            width: max(1, bounds.width * scale),
            height: max(1, bounds.height * scale)
        )
        let pillW: CGFloat = 136
        let pillH: CGFloat = 36
        swipeNewPagePill.frame = CGRect(x: max(12, bounds.width - pillW - 14), y: bounds.midY - pillH * 0.5, width: pillW, height: pillH)
        if bounds.width > 0 && bounds.height > 0 && bounds.size != lastViewport {
            if lastViewport == .zero {
                physics.viewportSize = bounds.size
                physics.fitPageWidth(viewportSize: bounds.size, pageSize: physics.pageSize)
            } else {
                let oldCenter = physics.visibleCenterScreen
                physics.viewportSize = bounds.size
                let newCenter = physics.visibleCenterScreen
                physics.zoom(factor: bounds.width / lastViewport.width, anchorScreen: oldCenter)
                physics.pan(delta: CGPoint(x: newCenter.x - oldCenter.x, y: newCenter.y - oldCenter.y))
                physics.clampOffsetToBounds()
            }
            lastViewport = bounds.size
            equalsGuide.updateViewport(worldToScreen: physics.worldToScreen, scale: physics.scale)
            onZoomChanged?(physics.scale)
            onCameraChanged?()
        }
        wakeDisplayLink()
    }

    /// Logical occlusion insets (e.g. Split-Dock panel) applied without resizing `CanvasMetalView.frame`
    /// or recreating `CAMetalLayer.drawableSize`.
    public var visibleContentInsets: UIEdgeInsets {
        physics.visibleContentInsets
    }

    public func setVisibleContentInsets(_ insets: UIEdgeInsets) {
        guard physics.updateVisibleContentInsets(insets) else { return }
        equalsGuide.updateViewport(worldToScreen: physics.worldToScreen, scale: physics.scale)
        onCameraChanged?()
        wakeDisplayLink()
    }

    private static func frameRateRangesEqual(_ a: CAFrameRateRange, _ b: CAFrameRateRange) -> Bool {
        a.minimum == b.minimum && a.maximum == b.maximum && a.preferred == b.preferred
    }

    private func refreshFrameRateRange(force: Bool = false) {
        let maxFps = Float(window?.screen.maximumFramesPerSecond ?? UIScreen.main.maximumFramesPerSecond)
        let safeMax = max(60, maxFps)
        cachedMaxFps = safeMax
        let range = CAFrameRateRange(minimum: min(80, safeMax), maximum: safeMax, preferred: safeMax)
        guard force || lastAppliedFrameRateRange == nil || !Self.frameRateRangesEqual(lastAppliedFrameRateRange!, range) else {
            return
        }
        displayLink?.preferredFrameRateRange = range
        lastAppliedFrameRateRange = range
    }

    public func wakeDisplayLink() {
        needsRedraw = true
        idleSinceTime = 0
        if lastAppliedFrameRateRange == nil {
            refreshFrameRateRange()
        }
        if !compositor.isSuspended { displayLink?.isPaused = false }
    }

    /// Zero-allocation P50/P95 touch-to-present latency stats (ms) over the last 60 active frames.
    /// Returns `(0, 0)` when no active writing samples were recorded recently.
    public func currentLatencyStats() -> (p50Ms: Double, p95Ms: Double) {
        let n = latencyCount
        guard n > 0 else { return (0, 0) }
        if activePencilTouch == nil && (CACurrentMediaTime() - lastLatencyRecordTime) > 8.0 {
            return (0, 0)
        }
        for i in 0..<n {
            latencySortScratch[i] = latencyRing[i]
        }
        // In-place insertion sort on N <= 60 (zero heap allocation).
        if n > 1 {
            for i in 1..<n {
                let key = latencySortScratch[i]
                var j = i - 1
                while j >= 0 && latencySortScratch[j] > key {
                    latencySortScratch[j + 1] = latencySortScratch[j]
                    j -= 1
                }
                latencySortScratch[j + 1] = key
            }
        }
        let p50 = latencySortScratch[(n - 1) / 2]
        let p95Idx = min(n - 1, Int((Double(n - 1) * 0.95).rounded()))
        let p95 = latencySortScratch[p95Idx]
        return (p50, p95)
    }

    @inline(__always)
    private func recordPresentLatencyIfActive() {
        guard activePencilTouch != nil, latestTouchTimestamp > 0 else { return }
        let now = CACurrentMediaTime()
        let latencyMs = (now - latestTouchTimestamp) * 1000.0
        guard latencyMs.isFinite, latencyMs >= 0, latencyMs < 500 else { return }
        latencyRing[latencyWriteIndex] = latencyMs
        latencyWriteIndex = (latencyWriteIndex + 1) % latencyRing.count
        if latencyCount < latencyRing.count {
            latencyCount += 1
        }
        lastLatencyRecordTime = now
    }

    /// Resets the physical canvas viewport to exact `1.0` (100%) anchored at the visible center,
    /// stopping inertia and keeping the centered world point fixed (V12 §17.6).
    @discardableResult
    public func resetToActualSize() -> Bool {
        guard bounds.width > 0, bounds.height > 0 else { return false }
        let anchor = physics.visibleCenterScreen
        let changed = physics.setScale(1.0, anchorScreen: anchor)
        equalsGuide.updateViewport(worldToScreen: physics.worldToScreen, scale: physics.scale)
        if changed {
            onZoomChanged?(physics.scale)
            onCameraChanged?()
        }
        wakeDisplayLink()
        return changed
    }

    public func applyBrush(_ brush: SFBrushState) {
        if brush.tool != activeTool {
            cancelHoldSnap()
            if let active = activePencilTouch {
                let wasSnapped = holdSnapFired
                holdSnapFired = false
                if !wasSnapped {
                    pushTouchSample(active, phase: UInt8(SF_SAMPLE_PHASE_CANCELLED), extraFlags: 0)
                }
                activePencilTouch = nil
            }
            activeHandTouch = nil
        }
        activeTool = brush.tool
        compositor.hoverBrush = brush
        sf_engine_set_brush_ex(
            engine,
            brush.tool.rawValue,
            brush.nibStyle.rawValue,
            brush.pencilGrade,
            brush.eraserMode,
            brush.colorARGB,
            brush.width,
            brush.alpha,
            brush.dashed,
            brush.filled,
            brush.doubleArrow
        )
        reloadInkFeelConfig(nibStyle: brush.nibStyle)
        wakeDisplayLink()
    }

    public func reloadInkFeelConfig(nibStyle: SFPenNibStyle) {
        cachedInkFeel = sf_engine_get_feel_config(engine, nibStyle.rawValue)
    }

    public func applyPaper(style: SFPaperStyle, theme: SFPaperTheme, opacity: UInt8 = 100, densityScale: Float = 1.0) {
        currentTheme = theme
        compositor.paperStyle = style
        compositor.paperOpacity = Float(min(opacity, 100)) / 100.0
        compositor.paperDensityScale = densityScale
        compositor.isDarkAppearance = (traitCollection.userInterfaceStyle == .dark)
        sf_engine_set_paper(engine, style.rawValue, theme.rawValue, opacity)
        syncAppearance()
    }

    public func applyCanvasMode(_ modeRaw: UInt8) {
        compositor.canvasMode = UInt32(modeRaw)
        physics.isPagedA4 = (modeRaw == 0)
        if bounds.width > 0 && bounds.height > 0 {
            physics.viewportSize = bounds.size
        }
        if physics.isPagedA4 {
            physics.clampOffsetToBounds()
        }
        sf_engine_set_canvas_mode(engine, modeRaw)
        wakeDisplayLink()
    }

    /// Forwards `.geogebra` / `.image` card raster inputs to the compositor's Pass 2b and
    /// wakes the display link so any newly decoded card texture draws on the next frame.
    public func applyUnderInkCards(_ cards: [SFUnderInkCard]) {
        compositor.underInkCards = cards
        wakeDisplayLink()
    }

    /// Pure A4 in-paper writing helpers (V16 §VI.2) exposed for unit testing.
    public static func allowsStartOutsidePage(tool: SFToolType) -> Bool {
        if tool == .pen || tool == .pencil || tool == .highlighter || tool == .text || tool.isGeometry {
            return false
        }
        return true
    }

    public static func clampWorldPointToPage(
        _ worldPoint: CGPoint,
        pageSize: CGSize,
        isPagedA4: Bool,
        inset: CGFloat = 0.5
    ) -> CGPoint {
        guard isPagedA4, pageSize.width > inset * 2, pageSize.height > inset * 2 else {
            return worldPoint
        }
        let rect = CGRect(origin: .zero, size: pageSize).insetBy(dx: inset, dy: inset)
        return CGPoint(
            x: max(rect.minX, min(rect.maxX, worldPoint.x)),
            y: max(rect.minY, min(rect.maxY, worldPoint.y))
        )
    }

    /// Re-centers the active page in the viewport after switching pages in A4 paged mode.
    public func recenterPagedViewport() {
        guard physics.isPagedA4, bounds.width > 0, bounds.height > 0 else { return }
        physics.viewportSize = bounds.size
        physics.clampOffsetToBounds()
        equalsGuide.updateViewport(worldToScreen: physics.worldToScreen, scale: physics.scale)
        onCameraChanged?()
        wakeDisplayLink()
    }

    public func querySelectionScreenRect() -> CGRect? {
        var b: [Float] = [0, 0, 0, 0]
        let count = sf_engine_selection_bounds(engine, &b)
        guard count > 0 else { return nil }
        let p0 = physics.worldToScreen(CGPoint(x: CGFloat(b[0]), y: CGFloat(b[1])))
        let p1 = physics.worldToScreen(CGPoint(x: CGFloat(b[2]), y: CGFloat(b[3])))
        return CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y), width: abs(p1.x - p0.x), height: abs(p1.y - p0.y))
    }

    /// Returns the world-space bounding rect of the current lasso selection, or `nil` if empty.
    public func querySelectionWorldRect() -> CGRect? {
        var b: [Float] = [0, 0, 0, 0]
        guard sf_engine_selection_bounds(engine, &b) > 0 else { return nil }
        let x0 = CGFloat(min(b[0], b[2]))
        let y0 = CGFloat(min(b[1], b[3]))
        let w = CGFloat(abs(b[2] - b[0]))
        let h = CGFloat(abs(b[3] - b[1]))
        guard w >= 1, h >= 1 else { return nil }
        return CGRect(x: x0, y: y0, width: w, height: h)
    }

    public func captureSnapshotImage(completion: @escaping (UIImage?) -> Void) {
        guard bounds.width > 0, bounds.height > 0 else { completion(nil); return }
        let scale = metalLayer.contentsScale
        let revision = displayRevision
        let page = currentPageIndex
        _ = compositor.renderFrame(layer: metalLayer, engine: engine, viewportSize: bounds.size,
            contentScale: scale, cameraOffset: physics.offset, cameraScale: physics.scale,
            pageIndex: page, theme: currentTheme, timestampNs: UInt64(CACurrentMediaTime() * 1e9),
            projection: true,
            asyncSnapshot: { [weak self] buffer, width, height, row in
                let cg = buffer.flatMap {
                    SFColorSpace.makeBGRA8Image(data: Data(bytes: $0.contents(), count: row * height),
                                               width: width, height: height, bytesPerRow: row)
                }
                DispatchQueue.main.async {
                    guard self?.displayRevision == revision, self?.currentPageIndex == page else {
                        completion(nil)
                        return
                    }
                    completion(cg.map { UIImage(cgImage: $0, scale: scale, orientation: .up) })
                }
            },
            onAsyncTileReady: { [weak self] in DispatchQueue.main.async { self?.wakeDisplayLink() } })
    }

    public func handleMemoryWarning() {
        compositor.tilePool.releaseStagingCache()
        compositor.pdfRasterizer.trimCache(keepingPage: Int(currentPageIndex))
        compositor.underInkCardCache.clear()
        compositor.formulaBridge.clear()
        compositor.trimNonVisibleTiles(engine: engine)
        wakeDisplayLink()
    }

    private func setupInteractions() {
        pencilBridge.onDoubleTap = { [weak self] action in
            self?.onPencilDoubleTap?(action)
        }
        pencilBridge.onHoverWithAzimuth = { [weak self] screenPt, altitude, azimuth, visible in
            guard let self = self else { return }
            guard !self.isSuspendedForExport, !self.compositor.isSuspended,
                  screenPt.x.isFinite, screenPt.y.isFinite, altitude.isFinite,
                  azimuth.dx.isFinite, azimuth.dy.isFinite else { return }
            self.hoverEnded = !visible
            self.hasActivePencilPoint = visible
            if visible {
                self.latestPencilScreenPoint = screenPt
                let w = self.physics.screenToWorld(screenPt)
                let sample = SFRawInputSample(
                    x: Float(w.x),
                    y: Float(w.y),
                    force: 0,
                    altitude: Float(altitude),
                    azimuth_x: Float(azimuth.dx),
                    azimuth_y: Float(azimuth.dy),
                    timestamp_ns: UInt64(CACurrentMediaTime() * 1e9),
                    estimation_index: 0,
                    stroke_seq: self.strokeSeq,
                    phase: UInt8(SF_SAMPLE_PHASE_HOVER),
                    flags: UInt8(SF_SAMPLE_FLAG_IS_PENCIL),
                    _pad: 0
                )
                guard sf_input_push_sample(self.engine, sample) else { return }
                self.equalsGuide.updateViewport(worldToScreen: self.physics.worldToScreen, scale: self.physics.scale)
                self.equalsGuide.updateHover(worldPoint: w, visible: true)
                self.wakeDisplayLink()
            } else {
                sf_engine_hide_hover(self.engine)
                self.equalsGuide.updateHover(worldPoint: .zero, visible: false)
                self.wakeDisplayLink()
            }
        }
        pencilBridge.attach(to: self)

        gestureRouter.singleFingerPanEnabled = pencilOnlyMode
        gestureRouter.onSinglePanBegan = { [weak self] _ in
            guard let self else { return }
            self.physics.stopInertia()
            self.preSwipeOffset = self.physics.offset
            let pageLeft = self.physics.worldToScreen(CGPoint(x: 0, y: 0)).x
            let pageRight = self.physics.worldToScreen(CGPoint(x: 1190, y: 0)).x
            let tol = A4SwipeDecision.edgeTolerance
            self.leftPageEdgeVisibleAtSwipeStart = pageLeft >= self.bounds.minX - tol && pageLeft <= self.bounds.maxX + tol
            self.rightPageEdgeVisibleAtSwipeStart = pageRight >= self.bounds.minX - tol && pageRight <= self.bounds.maxX + tol
        }
        gestureRouter.onSinglePanChanged = { [weak self] translation in
            guard let self else { return }
            guard self.rightPageEdgeVisibleAtSwipeStart,
                  self.isOnLastPageForSwipeNew?() == true,
                  self.canSwipePage?(1) == true,
                  translation.x < 0,
                  abs(translation.x) >= abs(translation.y) * 1.2 else {
                self.setSwipeNewPageHint(visible: false, ready: false)
                return
            }
            let threshold = max(
                A4SwipeDecision.dragMinDistance,
                min(A4SwipeDecision.dragMaxDistance, self.bounds.width * A4SwipeDecision.dragWidthFraction)
            )
            let pull = -translation.x
            if pull >= threshold * 0.5 {
                self.setSwipeNewPageHint(visible: true, ready: pull >= threshold)
            } else {
                self.setSwipeNewPageHint(visible: false, ready: false)
            }
        }
        gestureRouter.onSinglePanCancelled = { [weak self] in
            self?.setSwipeNewPageHint(visible: false, ready: false)
        }
        gestureRouter.onSinglePanEnded = { [weak self] translation, velocity, duration in
            guard let self else { return false }
            self.setSwipeNewPageHint(visible: false, ready: false)
            let dir = A4SwipeDecision.evaluate(
                translation: translation,
                velocity: velocity,
                duration: duration,
                viewportWidth: self.bounds.width,
                leftPageEdgeVisibleAtStart: self.leftPageEdgeVisibleAtSwipeStart,
                rightPageEdgeVisibleAtStart: self.rightPageEdgeVisibleAtSwipeStart,
                canGoPrev: self.canSwipePage?(-1) ?? false,
                canGoNext: self.canSwipePage?(1) ?? false
            )
            guard dir != 0 else { return false }
            self.physics.stopInertia()
            self.physics.offset = self.preSwipeOffset
            self.equalsGuide.updateViewport(worldToScreen: self.physics.worldToScreen, scale: self.physics.scale)
            self.onCameraChanged?()
            self.wakeDisplayLink()
            self.pageSwipeHaptic.impactOccurred()
            self.onPageSwipeRequested?(dir)
            return true
        }
        gestureRouter.onPan = { [weak self] delta in
            guard let self = self else { return }
            self.physics.pan(delta: delta)
            self.equalsGuide.updateViewport(worldToScreen: self.physics.worldToScreen, scale: self.physics.scale)
            self.onCameraChanged?()
            self.wakeDisplayLink()
        }
        gestureRouter.onPinch = { [weak self] factor, anchor in
            guard let self = self else { return }
            self.physics.zoom(factor: factor, anchorScreen: anchor)
            self.equalsGuide.updateViewport(worldToScreen: self.physics.worldToScreen, scale: self.physics.scale)
            self.onZoomChanged?(self.physics.scale)
            self.onCameraChanged?()
            self.wakeDisplayLink()
        }
        gestureRouter.onInertia = { [weak self] vel in
            self?.physics.beginInertia(velocityPerSec: vel)
            self?.wakeDisplayLink()
        }
        gestureRouter.onTwoFingerTapUndo = { [weak self] in
            self?.onRequestUndoRedo?(true)
        }
        gestureRouter.onThreeFingerTapRedo = { [weak self] in
            self?.onRequestUndoRedo?(false)
        }
        gestureRouter.attach(to: self)
    }

    private func refreshNewPageColors() {
        let accent: UIColor = isNewPageReady ? newPageAccent : .secondaryLabel
        swipeNewPageIcon.tintColor = accent
        swipeNewPageLabel.textColor = accent
        swipeNewPagePill.layer.borderColor = (isNewPageReady ? newPageAccent.withAlphaComponent(0.55) : UIColor.separator)
            .resolvedColor(with: traitCollection).cgColor
    }

    private func setSwipeNewPageHint(visible: Bool, ready: Bool) {
        isNewPageReady = ready
        refreshNewPageColors()
        if visible {
            if swipeNewPagePill.isHidden {
                swipeNewPagePill.isHidden = false
                bringSubviewToFront(swipeNewPagePill)
            }
            swipeNewPagePill.alpha = ready ? 1.0 : 0.78
        } else if !swipeNewPagePill.isHidden {
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.18, delay: 0, options: [.beginFromCurrentState]) {
                self.swipeNewPagePill.alpha = 0
            } completion: { finished in
                if finished && self.swipeNewPagePill.alpha <= 0.01 {
                    self.swipeNewPagePill.isHidden = true
                }
            }
        }
    }

    private func setupDisplayLink() {
        displayLink?.invalidate()
        let proxy = DisplayLinkProxy(target: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        self.displayLink = link
        refreshFrameRateRange(force: true)
        link.add(to: .main, forMode: .common)
    }

    fileprivate func handleDisplayLinkTick(_ link: CADisplayLink) {
        guard !isSuspendedForExport, bounds.width > 0 && bounds.height > 0 else { return }
        let now = link.timestamp
        let dt = lastFrameTime == 0 ? (1.0 / 120.0) : min(0.05, now - lastFrameTime)
        lastFrameTime = now

        let inertiaActive = physics.step(dt: dt)
        if inertiaActive { onCameraChanged?() }
        guard needsRedraw || inertiaActive || activePencilTouch != nil else {
            // Keep display link warm across brief thinking pauses, then idle cleanly after 4.5s.
            if idleSinceTime == 0 {
                idleSinceTime = now
            } else if now - idleSinceTime >= 4.5 {
                link.isPaused = true
                idleSinceTime = 0
            }
            return
        }
        idleSinceTime = 0

        let contentScale = metalLayer.contentsScale
        let keepAwake = compositor.renderFrame(
            layer: metalLayer,
            engine: engine,
            viewportSize: bounds.size,
            contentScale: contentScale,
            cameraOffset: physics.offset,
            cameraScale: physics.scale,
            pageIndex: currentPageIndex,
            theme: currentTheme,
            timestampNs: UInt64(now * 1e9),
            isStrokeActive: activePencilTouch != nil,
            isErasing: activeTool == .eraser,
            onAsyncTileReady: { [weak self] in
                DispatchQueue.main.async {
                    self?.wakeDisplayLink()
                }
            },
            onBeforePresent: { [weak self] in
                self?.recordPresentLatencyIfActive()
            }
        )
        let clearReticle = hoverEnded
        if clearReticle {
            hoverEnded = false
            sf_engine_hide_hover(engine)
        }
        if selectionPending {
            selectionPending = false
            onSelectionChanged?(querySelectionScreenRect())
        }
        onFrameRendered?()
        needsRedraw = clearReticle || keepAwake || inertiaActive || activePencilTouch != nil
    }

    // MARK: - Zero-Allocation Direct Touch -> Lock-Free SPSC Ring Buffer

    /// Adaptive Apple Pencil lookahead limit based on instantaneous screen speed (pt/s)
    /// and direction turn cosine. Eliminates slow-corner and sharp-turn overshoot while
    /// keeping fast smooth strokes responsive.
    public static func predictedTouchLimit(
        forScreenSpeedPtPerSec speed: CGFloat,
        turnCos: CGFloat = 1.0,
        config: SFInkFeelConfig? = nil
    ) -> Int {
        guard speed.isFinite, speed >= 0 else { return 0 }
        let minSpeed = CGFloat(config?.pred_min_speed_pt_s ?? 180.0)
        let sharpTurnCos = CGFloat(config?.pred_sharp_turn_cos_threshold ?? 0.82)
        let maxCount = Int(config?.pred_max_count ?? 2)
        guard maxCount > 0 else { return 0 }
        if turnCos.isFinite && turnCos < sharpTurnCos { return 0 }
        if speed < minSpeed { return 0 }
        let fullSpeedThreshold = max(minSpeed * 2.5, 550.0)
        if speed < fullSpeedThreshold { return min(1, maxCount) }
        return maxCount
    }

    private func resetRealSampleVelocity() {
        lastRealScreenPoint = .zero
        lastRealTouchTimestamp = 0
        hasLastRealSample = false
        lastScreenSpeedPtPerSec = 0
        lastRealDirX = 0
        lastRealDirY = 0
        hasLastRealDir = false
        lastTurnCos = 1.0
    }

    private func updateRealSampleVelocity(screenPoint: CGPoint, rawTimestamp: TimeInterval) {
        let ts = (rawTimestamp.isFinite && rawTimestamp > 0) ? rawTimestamp : CACurrentMediaTime()
        if hasLastRealSample {
            let dt = ts - lastRealTouchTimestamp
            let dx = screenPoint.x - lastRealScreenPoint.x
            let dy = screenPoint.y - lastRealScreenPoint.y
            let dist = hypot(dx, dy)
            if dt > 1e-4 {
                let speed = dist / CGFloat(dt)
                if speed.isFinite {
                    lastScreenSpeedPtPerSec = speed
                }
                if dist > 1.5 {
                    let nx = dx / dist
                    let ny = dy / dist
                    if hasLastRealDir {
                        let dot = nx * lastRealDirX + ny * lastRealDirY
                        if dot.isFinite {
                            lastTurnCos = min(1.0, max(-1.0, dot))
                        }
                    } else {
                        lastTurnCos = 1.0
                        hasLastRealDir = true
                    }
                    lastRealDirX = nx
                    lastRealDirY = ny
                }
                lastRealScreenPoint = screenPoint
                lastRealTouchTimestamp = ts
            }
        } else {
            lastRealScreenPoint = screenPoint
            lastRealTouchTimestamp = ts
            hasLastRealSample = true
            lastScreenSpeedPtPerSec = 0
            lastRealDirX = 0
            lastRealDirY = 0
            hasLastRealDir = false
            lastTurnCos = 1.0
        }
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isSuspendedForExport, !compositor.isSuspended else { return }
        let incomingPencil = touches.first(where: { $0.type == .pencil })
        if incomingPencil != nil {
            gestureRouter.cancelSingleFingerPan()
        }
        if let hand = activeHandTouch {
            if incomingPencil != nil, hand.type != .pencil {
                activeHandTouch = nil
            } else {
                if hand.type != .pencil && touches.contains(where: { $0 !== hand && $0.type == .direct }) {
                    activeHandTouch = nil
                }
                return
            }
        }
        if let active = activePencilTouch {
            if incomingPencil != nil, active.type != .pencil {
                // Allow Apple Pencil to preempt an active non-pencil finger stroke.
                cancelHoldSnap()
                let wasSnapped = holdSnapFired
                holdSnapFired = false
                if !wasSnapped {
                    pushTouchSample(active, phase: UInt8(SF_SAMPLE_PHASE_CANCELLED), extraFlags: 0)
                }
                activePencilTouch = nil
                resetRealSampleVelocity()
                wakeDisplayLink()
            } else {
                if active.type != .pencil && touches.contains(where: { $0 !== active && $0.type == .direct }) {
                    cancelHoldSnap()
                    pushTouchSample(active, phase: UInt8(SF_SAMPLE_PHASE_CANCELLED), extraFlags: 0)
                    activePencilTouch = nil
                    resetRealSampleVelocity()
                    wakeDisplayLink()
                }
                return
            }
        }
        guard activeHandTouch == nil,
              let touch = incomingPencil ?? (!pencilOnlyMode && touches.count == 1 ? touches.first : nil) else { return }
        let rawStartW = physics.screenToWorld(touch.preciseLocation(in: self))
        guard Float(rawStartW.x).isFinite, Float(rawStartW.y).isFinite else { return }
        if physics.isPagedA4 && !Self.allowsStartOutsidePage(tool: activeTool) {
            let pageRect = CGRect(origin: .zero, size: physics.pageSize)
            if !pageRect.contains(rawStartW) {
                return
            }
        }
        if activeTool == .text {
            onTextTapRequested?(rawStartW)
            return
        }
        if activeTool == .hand {
            activeHandTouch = touch
            handLastPoint = touch.location(in: self)
            return
        }
        activePencilTouch = touch
        holdSnapFired = false
        let startScreenPt = touch.preciseLocation(in: self)
        holdSnapAnchor = startScreenPt
        resetRealSampleVelocity()
        updateRealSampleVelocity(screenPoint: startScreenPt, rawTimestamp: touch.timestamp)
        if touch.type == .pencil {
            latestPencilScreenPoint = startScreenPt
            hasActivePencilPoint = true
        }
        let startW = rawStartW
        strokeStartWorld = startW
        strokeEndWorld = startW
        strokeMinY = startW.y
        strokeMaxY = startW.y
        cancelHoldSnap()
        strokeSeq &+= 1
        lastValidWorld = nil
        let beganType = touch.type
        let beganTool = activeTool
        guard pushTouchSample(touch, phase: UInt8(SF_SAMPLE_PHASE_BEGAN), extraFlags: 0) else {
            activePencilTouch = nil
            hasActivePencilPoint = false
            return
        }
        onStrokeBegan?(beganType, beganTool)
        wakeDisplayLink()
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let hand = activeHandTouch, touches.contains(hand) {
            let point = hand.location(in: self)
            physics.pan(delta: CGPoint(x: point.x - handLastPoint.x, y: point.y - handLastPoint.y))
            handLastPoint = point
            equalsGuide.updateViewport(worldToScreen: physics.worldToScreen, scale: physics.scale)
            onCameraChanged?()
            wakeDisplayLink()
            return
        }
        guard let touch = activePencilTouch, touches.contains(touch) else { return }
        if holdSnapFired { return }
        let curPt = touch.preciseLocation(in: self)
        if touch.type == .pencil {
            latestPencilScreenPoint = curPt
            hasActivePencilPoint = true
        }
        let rawCurW = physics.screenToWorld(curPt)
        let curW = (physics.isPagedA4 && !Self.allowsStartOutsidePage(tool: activeTool))
            ? Self.clampWorldPointToPage(rawCurW, pageSize: physics.pageSize, isPagedA4: true)
            : rawCurW
        strokeEndWorld = curW
        strokeMinY = min(strokeMinY, curW.y)
        strokeMaxY = max(strokeMaxY, curW.y)
        if hypot(curPt.x - holdSnapAnchor.x, curPt.y - holdSnapAnchor.y) > 7.0 {
            holdSnapAnchor = curPt
            scheduleHoldSnap()
        }
        if let coalesced = event?.coalescedTouches(for: touch), !coalesced.isEmpty {
            for c in coalesced {
                let cPt = c.preciseLocation(in: self)
                updateRealSampleVelocity(screenPoint: cPt, rawTimestamp: c.timestamp)
                let rawCW = physics.screenToWorld(cPt)
                let cW = (physics.isPagedA4 && !Self.allowsStartOutsidePage(tool: activeTool))
                    ? Self.clampWorldPointToPage(rawCW, pageSize: physics.pageSize, isPagedA4: true)
                    : rawCW
                strokeEndWorld = cW
                strokeMinY = min(strokeMinY, cW.y)
                strokeMaxY = max(strokeMaxY, cW.y)
                pushTouchSample(c, phase: UInt8(SF_SAMPLE_PHASE_MOVED), extraFlags: UInt8(SF_SAMPLE_FLAG_IS_COALESCED))
            }
        } else {
            updateRealSampleVelocity(screenPoint: curPt, rawTimestamp: touch.timestamp)
            pushTouchSample(touch, phase: UInt8(SF_SAMPLE_PHASE_MOVED), extraFlags: 0)
        }
        let predictedLimit = Self.predictedTouchLimit(
            forScreenSpeedPtPerSec: lastScreenSpeedPtPerSec,
            turnCos: lastTurnCos,
            config: cachedInkFeel
        )
        if activeTool != .eraser, predictedLimit > 0, let predicted = event?.predictedTouches(for: touch) {
            for p in predicted.prefix(predictedLimit) {
                pushTouchSample(p, phase: UInt8(SF_SAMPLE_PHASE_MOVED), extraFlags: UInt8(SF_SAMPLE_FLAG_IS_PREDICTED))
            }
        }
        wakeDisplayLink()
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let hand = activeHandTouch, touches.contains(hand) { activeHandTouch = nil; return }
        guard let touch = activePencilTouch, touches.contains(touch) else { return }
        cancelHoldSnap()
        if holdSnapFired {
            holdSnapFired = false
            activePencilTouch = nil
            resetRealSampleVelocity()
            wakeDisplayLink()
            return
        }
        if let coalesced = event?.coalescedTouches(for: touch), !coalesced.isEmpty {
            let count = coalesced.count
            for (idx, c) in coalesced.enumerated() {
                let rawW = physics.screenToWorld(c.preciseLocation(in: self))
                let ptW = (physics.isPagedA4 && !Self.allowsStartOutsidePage(tool: activeTool))
                    ? Self.clampWorldPointToPage(rawW, pageSize: physics.pageSize, isPagedA4: true)
                    : rawW
                strokeEndWorld = ptW
                strokeMinY = min(strokeMinY, ptW.y)
                strokeMaxY = max(strokeMaxY, ptW.y)
                let p = Self.coalescedEndPhase(at: idx, count: count)
                pushTouchSample(c, phase: p.phase, extraFlags: p.extraFlags)
            }
        } else {
            let rawEndW = physics.screenToWorld(touch.preciseLocation(in: self))
            let endW = (physics.isPagedA4 && !Self.allowsStartOutsidePage(tool: activeTool))
                ? Self.clampWorldPointToPage(rawEndW, pageSize: physics.pageSize, isPagedA4: true)
                : rawEndW
            strokeEndWorld = endW
            strokeMinY = min(strokeMinY, endW.y)
            strokeMaxY = max(strokeMaxY, endW.y)
            pushTouchSample(touch, phase: UInt8(SF_SAMPLE_PHASE_ENDED), extraFlags: 0)
        }
        if touch === activePencilTouch {
            activePencilTouch = nil
            latestTouchTimestamp = 0
            resetRealSampleVelocity()
        }
        equalsGuide.updateViewport(worldToScreen: physics.worldToScreen, scale: physics.scale)
        equalsGuide.observeCommittedStroke(tool: activeTool, start: strokeStartWorld, end: strokeEndWorld, minY: strokeMinY, maxY: strokeMaxY)
        wakeDisplayLink()
        selectionPending = activeTool == .lasso || activeTool == .pointer
        onStrokeCommitted?()
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let hand = activeHandTouch, touches.contains(hand) { activeHandTouch = nil; return }
        guard let touch = activePencilTouch, touches.contains(touch) else { return }
        cancelHoldSnap()
        let wasSnapped = holdSnapFired
        holdSnapFired = false
        if !wasSnapped {
            pushTouchSample(touch, phase: UInt8(SF_SAMPLE_PHASE_CANCELLED), extraFlags: 0)
        }
        if touch === activePencilTouch {
            activePencilTouch = nil
            latestTouchTimestamp = 0
            resetRealSampleVelocity()
        }
        wakeDisplayLink()
    }

    private func cancelHoldSnap() {
        holdSnapDeadline = 0
        holdSnapWork?.cancel()
        holdSnapWork = nil
    }

    private func scheduleHoldSnap() {
        guard holdToSnapEnabled, [.pen, .pencil, .highlighter].contains(activeTool) else {
            cancelHoldSnap()
            return
        }
        let delay: CFTimeInterval = 0.48
        holdSnapDeadline = CACurrentMediaTime() + delay
        // Reuse the pending check item while the pen keeps moving instead of allocating per touchesMoved.
        if holdSnapWork != nil {
            return
        }
        enqueueHoldSnapCheck(after: delay)
    }

    private func enqueueHoldSnapCheck(after delay: CFTimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.holdSnapWork = nil
            guard self.activePencilTouch != nil, !self.holdSnapFired else { return }
            let remaining = self.holdSnapDeadline - CACurrentMediaTime()
            if remaining > 0.015 {
                self.enqueueHoldSnapCheck(after: remaining)
                return
            }
            let ts = UInt64(CACurrentMediaTime() * 1e9)
            let code = sf_engine_snap_active_stroke(self.engine, ts)
            if code > 0 {
                self.holdSnapFired = true
                self.snapFeedback.impactOccurred()
                self.wakeDisplayLink()
                self.onStrokeCommitted?()
                self.onSmartShapeSnapped?(code)
            }
        }
        holdSnapWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    public override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        for touch in touches where touch === activePencilTouch {
            pushTouchSample(touch, phase: UInt8(SF_SAMPLE_PHASE_MOVED), extraFlags: UInt8(SF_SAMPLE_FLAG_ESTIMATED_PATCH))
        }
    }

    /// Computes the `(phase, extraFlags)` for sample `index` in a coalesced `touchesEnded` sequence
    /// without allocating an intermediate array on the hot path.
    @inline(__always)
    public static func coalescedEndPhase(at index: Int, count: Int) -> (phase: UInt8, extraFlags: UInt8) {
        let isLast = (index == count - 1)
        return (
            phase: isLast ? UInt8(SF_SAMPLE_PHASE_ENDED) : UInt8(SF_SAMPLE_PHASE_MOVED),
            extraFlags: isLast ? 0 : UInt8(SF_SAMPLE_FLAG_IS_COALESCED)
        )
    }

    /// Maps a coalesced `touchesEnded` sequence so earlier samples are `MOVED | IS_COALESCED`
    /// and only the final sample is `ENDED`.
    public static func coalescedEndPhases(count: Int) -> [(phase: UInt8, extraFlags: UInt8)] {
        guard count > 0 else { return [] }
        return (0..<count).map { Self.coalescedEndPhase(at: $0, count: count) }
    }

    /// Sanitizes raw touch telemetry so non-finite / out-of-range values never trap or poison Rust Core.
    public static func makeSanitizedInputSample(
        x: Float,
        y: Float,
        force: CGFloat,
        maxForce: CGFloat,
        altitude: CGFloat,
        azimuth: CGVector,
        timestamp: TimeInterval,
        fallbackTimestamp: TimeInterval,
        estimationIndex: UInt64,
        strokeSeq: UInt32,
        phase: UInt8,
        flags: UInt8
    ) -> SFRawInputSample {
        let rawForce: Float = maxForce > 0 ? Float(force / maxForce) : 0.5
        let safeForce: Float = rawForce.isFinite ? min(max(rawForce, 0.0), 1.0) : 0.5

        let rawAlt = Float(altitude)
        let safeAlt: Float = rawAlt.isFinite ? min(max(rawAlt, 0.0), Float.pi * 0.5) : (Float.pi * 0.5)

        let rawAzX = Float(azimuth.dx)
        let rawAzY = Float(azimuth.dy)
        let safeAzX: Float = rawAzX.isFinite ? rawAzX : 0.0
        let safeAzY: Float = rawAzY.isFinite ? rawAzY : 0.0

        let safeTs: TimeInterval = (timestamp.isFinite && timestamp > 0)
            ? timestamp
            : ((fallbackTimestamp.isFinite && fallbackTimestamp > 0) ? fallbackTimestamp : 0)
        let scaledNs = safeTs * 1e9
        let timestampNs: UInt64 = (scaledNs.isFinite && scaledNs >= 0 && scaledNs < Double(UInt64.max))
            ? UInt64(scaledNs)
            : 0

        return SFRawInputSample(
            x: x.isFinite ? x : 0.0,
            y: y.isFinite ? y : 0.0,
            force: safeForce,
            altitude: safeAlt,
            azimuth_x: safeAzX,
            azimuth_y: safeAzY,
            timestamp_ns: timestampNs,
            estimation_index: estimationIndex,
            stroke_seq: strokeSeq,
            phase: phase,
            flags: flags,
            _pad: 0
        )
    }

    @inline(__always)
    @discardableResult
    private func pushTouchSample(_ touch: UITouch, phase: UInt8, extraFlags: UInt8) -> Bool {
        let loc = touch.preciseLocation(in: self)
        var w = physics.screenToWorld(loc)
        if physics.isPagedA4 && !Self.allowsStartOutsidePage(tool: activeTool) {
            w = Self.clampWorldPointToPage(w, pageSize: physics.pageSize, isPagedA4: true)
        }
        let terminal = phase == UInt8(SF_SAMPLE_PHASE_CANCELLED) || phase == UInt8(SF_SAMPLE_PHASE_ENDED)
        if !Float(w.x).isFinite || !Float(w.y).isFinite {
            guard terminal, let lastValidWorld else { return false }
            w = lastValidWorld
        } else if (extraFlags & UInt8(SF_SAMPLE_FLAG_IS_PREDICTED)) == 0 {
            lastValidWorld = w
        }
        let estIdx = UInt64(truncatingIfNeeded: touch.estimationUpdateIndex?.uint64Value ?? 0)
        let pencilFlag: UInt8 = touch.type == .pencil ? UInt8(SF_SAMPLE_FLAG_IS_PENCIL) : 0
        let now = CACurrentMediaTime()
        let safeTs = (touch.timestamp.isFinite && touch.timestamp > 0) ? touch.timestamp : now

        let sample = Self.makeSanitizedInputSample(
            x: Float(w.x),
            y: Float(w.y),
            force: touch.force,
            maxForce: touch.maximumPossibleForce,
            altitude: touch.altitudeAngle,
            azimuth: touch.azimuthUnitVector(in: self),
            timestamp: touch.timestamp,
            fallbackTimestamp: now,
            estimationIndex: estIdx,
            strokeSeq: strokeSeq,
            phase: phase,
            flags: pencilFlag | extraFlags
        )
        if (extraFlags & UInt8(SF_SAMPLE_FLAG_IS_PREDICTED)) == 0 {
            latestTouchTimestamp = safeTs
        }
        var pushed = sf_input_push_sample(engine, sample)
        if !pushed && terminal && activeTool == .eraser {
            // Reserved ring capacity can still be exhausted by control samples.
            sf_engine_flush_input(engine)
            pushed = sf_input_push_sample(engine, sample)
        }
        if !pushed && (phase == UInt8(SF_SAMPLE_PHASE_BEGAN)
            || phase == UInt8(SF_SAMPLE_PHASE_ENDED)
            || phase == UInt8(SF_SAMPLE_PHASE_CANCELLED)) {
            NSLog("CanvasMetalView: ring buffer full while pushing critical phase=%u seq=%u", phase, strokeSeq)
            wakeDisplayLink()
        }
        if pushed, (extraFlags & UInt8(SF_SAMPLE_FLAG_IS_PREDICTED)) == 0,
           let liveCB = onLiveStrokeEvent,
           activeTool == .pen || activeTool == .pencil || activeTool == .highlighter || activeTool == .eraser || activeTool == .laser {
            liveCB(phase, activeTool, w, UInt64(strokeSeq))
        }
        return pushed
    }
}
