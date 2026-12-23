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
        didSet { wakeDisplayLink() }
    }
    public var currentPageIndex: UInt32 = 0 {
        didSet { wakeDisplayLink() }
    }
    public var onZoomChanged: ((CGFloat) -> Void)?
    public var onPencilDoubleTap: ((UIPencilPreferredAction) -> Void)?
    public var onUndoRedoTriggered: ((Bool) -> Void)?

    private var displayLink: CADisplayLink?
    private var lastFrameTime: CFTimeInterval = 0
    private var idleSinceTime: CFTimeInterval = 0
    private var strokeSeq: UInt32 = 0
    private var activePencilTouch: UITouch?
    private var needsRedraw = true
    private var hasInitializedCamera = false
    public var onSelectionChanged: ((CGRect?) -> Void)?
    public var onTextTapRequested: ((CGPoint) -> Void)?
    public var activeTool: SFToolType = .pen
    public var pencilOnlyMode: Bool = false

    public init?(frame: CGRect, engine: OpaquePointer, context: MetalContext) {
        guard let compositor = FrameCompositor(context: context, tileCapacity: 256) else {
            return nil
        }
        self.engine = engine
        self.compositor = compositor
        super.init(frame: frame)

        isMultipleTouchEnabled = true
        isExclusiveTouch = true
        backgroundColor = .clear

        metalLayer.device = context.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.presentsWithTransaction = false
        metalLayer.allowsNextDrawableTimeout = false
        metalLayer.isOpaque = true

        setupInteractions()
        setupDisplayLink()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        tearDown()
    }

    /// Deterministically invalidates CADisplayLink and async bake callbacks before engine destruction.
    public func tearDown() {
        displayLink?.invalidate()
        displayLink = nil
        compositor.bakeScheduler.invalidate()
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
        if !hasInitializedCamera && bounds.width > 0 {
            hasInitializedCamera = true
            physics.fitPageWidth(viewportSize: bounds.size)
            onZoomChanged?(physics.scale)
        }
        wakeDisplayLink()
    }

    public func wakeDisplayLink() {
        needsRedraw = true
        idleSinceTime = 0
        displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        displayLink?.isPaused = false
    }

    public func applyBrush(_ brush: SFBrushState) {
        activeTool = brush.tool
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
        wakeDisplayLink()
    }

    public func applyPaper(style: SFPaperStyle, theme: SFPaperTheme, opacity: UInt8 = 100, densityScale: Float = 1.0) {
        currentTheme = theme
        compositor.paperStyle = style
        compositor.paperOpacity = Float(min(opacity, 100)) / 100.0
        compositor.paperDensityScale = densityScale
        sf_engine_set_paper(engine, style.rawValue, theme.rawValue, opacity)
        wakeDisplayLink()
    }

    public func applyCanvasMode(_ modeRaw: UInt8) {
        compositor.canvasMode = UInt32(modeRaw)
        sf_engine_set_canvas_mode(engine, modeRaw)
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

    public func captureSnapshotImage() -> UIImage? {
        let renderer = UIGraphicsImageRenderer(bounds: bounds)
        return renderer.image { ctx in
            drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
    }

    public func handleMemoryWarning() {
        _ = sf_engine_trim_tile_pool(engine, 64)
        compositor.tilePool.releaseMemoryUnderPressure(keepCount: 64)
        compositor.formulaBridge.clear()
        wakeDisplayLink()
    }

    private func setupInteractions() {
        pencilBridge.onDoubleTap = { [weak self] action in
            self?.onPencilDoubleTap?(action)
        }
        pencilBridge.onHover = { [weak self] screenPt, altitude, visible in
            guard let self = self else { return }
            if visible {
                let w = self.physics.screenToWorld(screenPt)
                let sample = SFRawInputSample(
                    x: Float(w.x),
                    y: Float(w.y),
                    force: 0,
                    altitude: Float(altitude),
                    azimuth_x: 1,
                    azimuth_y: 0,
                    timestamp_ns: UInt64(CACurrentMediaTime() * 1e9),
                    estimation_index: 0,
                    stroke_seq: self.strokeSeq,
                    phase: UInt8(SF_SAMPLE_PHASE_HOVER),
                    flags: UInt8(SF_SAMPLE_FLAG_IS_PENCIL),
                    _pad: 0
                )
                _ = sf_input_push_sample(self.engine, sample)
                self.wakeDisplayLink()
            }
        }
        pencilBridge.attach(to: self)

        gestureRouter.onPan = { [weak self] delta in
            self?.physics.pan(delta: delta)
            self?.wakeDisplayLink()
        }
        gestureRouter.onPinch = { [weak self] factor, anchor in
            guard let self = self else { return }
            self.physics.zoom(factor: factor, anchorScreen: anchor)
            self.onZoomChanged?(self.physics.scale)
            self.wakeDisplayLink()
        }
        gestureRouter.onInertia = { [weak self] vel in
            self?.physics.beginInertia(velocityPerSec: vel)
            self?.wakeDisplayLink()
        }
        gestureRouter.onTwoFingerTapUndo = { [weak self] in
            guard let self = self else { return }
            if sf_engine_undo(self.engine) {
                self.onUndoRedoTriggered?(true)
                self.wakeDisplayLink()
            }
        }
        gestureRouter.onThreeFingerTapRedo = { [weak self] in
            guard let self = self else { return }
            if sf_engine_redo(self.engine) {
                self.onUndoRedoTriggered?(false)
                self.wakeDisplayLink()
            }
        }
        gestureRouter.attach(to: self)
    }

    private func setupDisplayLink() {
        displayLink?.invalidate()
        let proxy = DisplayLinkProxy(target: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    fileprivate func handleDisplayLinkTick(_ link: CADisplayLink) {
        guard bounds.width > 0 && bounds.height > 0 else { return }
        let now = link.timestamp
        let dt = lastFrameTime == 0 ? (1.0 / 120.0) : min(0.05, now - lastFrameTime)
        lastFrameTime = now

        let inertiaActive = physics.step(dt: dt)
        guard needsRedraw || inertiaActive || activePencilTouch != nil else {
            // Keep 60..120Hz between rapid strokes, then pause cleanly after 1.8s idle (zero ramp-up stutter).
            if idleSinceTime == 0 {
                idleSinceTime = now
            } else if now - idleSinceTime >= 1.8 {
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
            onAsyncTileReady: { [weak self] in
                DispatchQueue.main.async {
                    self?.wakeDisplayLink()
                }
            }
        )
        needsRedraw = keepAwake || inertiaActive || activePencilTouch != nil
    }

    // MARK: - Zero-Allocation Direct Touch -> Lock-Free SPSC Ring Buffer

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Prioritize Apple Pencil; reject palm touches when Pencil is active.
        let target = touches.first(where: { $0.type == .pencil }) ?? (activePencilTouch == nil && !pencilOnlyMode ? touches.first : nil)
        guard let touch = target, touch.type == .pencil || touches.count == 1 else { return }
        if activeTool == .text {
            onTextTapRequested?(physics.screenToWorld(touch.preciseLocation(in: self)))
            return
        }
        if activeTool == .hand {
            return
        }
        if touch.type == .pencil {
            activePencilTouch = touch
        }
        strokeSeq &+= 1
        pushTouchSample(touch, phase: UInt8(SF_SAMPLE_PHASE_BEGAN), extraFlags: 0)
        wakeDisplayLink()
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activePencilTouch ?? touches.first, touches.contains(touch) else { return }
        if let coalesced = event?.coalescedTouches(for: touch) {
            for c in coalesced {
                pushTouchSample(c, phase: UInt8(SF_SAMPLE_PHASE_MOVED), extraFlags: UInt8(SF_SAMPLE_FLAG_IS_COALESCED))
            }
        } else {
            pushTouchSample(touch, phase: UInt8(SF_SAMPLE_PHASE_MOVED), extraFlags: 0)
        }
        if let predicted = event?.predictedTouches(for: touch) {
            for p in predicted {
                pushTouchSample(p, phase: UInt8(SF_SAMPLE_PHASE_MOVED), extraFlags: UInt8(SF_SAMPLE_FLAG_IS_PREDICTED))
            }
        }
        wakeDisplayLink()
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activePencilTouch ?? touches.first, touches.contains(touch) else { return }
        pushTouchSample(touch, phase: UInt8(SF_SAMPLE_PHASE_ENDED), extraFlags: 0)
        if touch === activePencilTouch { activePencilTouch = nil }
        wakeDisplayLink()
        if activeTool == .lasso {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                guard let self = self else { return }
                self.onSelectionChanged?(self.querySelectionScreenRect())
            }
        }
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activePencilTouch ?? touches.first, touches.contains(touch) else { return }
        pushTouchSample(touch, phase: UInt8(SF_SAMPLE_PHASE_CANCELLED), extraFlags: 0)
        if touch === activePencilTouch { activePencilTouch = nil }
        wakeDisplayLink()
    }

    public override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        for touch in touches {
            pushTouchSample(touch, phase: UInt8(SF_SAMPLE_PHASE_MOVED), extraFlags: UInt8(SF_SAMPLE_FLAG_ESTIMATED_PATCH))
        }
    }

    @inline(__always)
    private func pushTouchSample(_ touch: UITouch, phase: UInt8, extraFlags: UInt8) {
        let loc = touch.preciseLocation(in: self)
        let w = physics.screenToWorld(loc)
        let maxF = touch.maximumPossibleForce
        let force: Float = maxF > 0 ? Float(touch.force / maxF) : 0.5
        let az = touch.azimuthUnitVector(in: self)
        let estIdx = UInt64(truncatingIfNeeded: touch.estimationUpdateIndex?.uint64Value ?? 0)
        let pencilFlag: UInt8 = touch.type == .pencil ? UInt8(SF_SAMPLE_FLAG_IS_PENCIL) : 0

        let sample = SFRawInputSample(
            x: Float(w.x),
            y: Float(w.y),
            force: force,
            altitude: Float(touch.altitudeAngle),
            azimuth_x: Float(az.dx),
            azimuth_y: Float(az.dy),
            timestamp_ns: UInt64(touch.timestamp * 1e9),
            estimation_index: estIdx,
            stroke_seq: strokeSeq,
            phase: phase,
            flags: pencilFlag | extraFlags,
            _pad: 0
        )
        _ = sf_input_push_sample(engine, sample)
    }
}
