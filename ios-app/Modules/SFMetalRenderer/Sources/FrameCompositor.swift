import Foundation
import QuartzCore
import Metal
import SFModel
import CSampiFolioCore

/// Single-pass 120Hz ProMotion frame compositor.
/// All visual layers — paper backdrop, PDF tiles, baked GPU Compute static ink tiles,
/// formula high-DPI textures, Layer A live active stroke, and hover reticle — are
/// encoded with ONE `SFGpuCameraUniform` inside ONE `MTLRenderCommandEncoder`.
public final class FrameCompositor {
    public let context: MetalContext
    public let buffers: UnifiedBufferPool
    public let tilePool: SparseTilePool
    public let bakeScheduler: ComputeBakeScheduler
    public let pdfRasterizer: PDFTileRasterizer
    public let formulaBridge: FormulaAtlasBridge
    public let underInkCardCache: UnderInkCardTextureCache

    private let frameSemaphore = DispatchSemaphore(value: UnifiedBufferPool.inFlightFrames)
    private let liveSlots = (0..<UnifiedBufferPool.inFlightFrames).map { _ in DispatchSemaphore(value: 1) }
    private var nextSlot = 0
    private var lastBakeNs: UInt64 = 0
    public var isSuspended = false
    private var isTornDown = false
    private var teardownGeneration: UInt64 = 0
    private var pendingOffscreenWorkItems: [UUID: DispatchWorkItem] = [:]
    private var pendingOffscreenCompletions: [UUID: () -> Void] = [:]
    private var visibleTileScratch = [SFGpuTileDescriptor](repeating: SFGpuTileDescriptor(), count: 512)
    private let renderPassDescriptor = MTLRenderPassDescriptor()
    private let offscreenRenderPassDescriptor = MTLRenderPassDescriptor()
    public var formulas: [SFFormulaItem] = []
    public var underInkCards: [SFUnderInkCard] = []
    public var hasPDF = false
    public var paperStyle: SFPaperStyle = .grid
    public var paperDensityScale: Float = 1.0
    public var paperOpacity: Float = 1.0
    public var isDarkAppearance: Bool = false
    public var canvasMode: UInt32 = 0 // 0 = A4_PAGED, 1 = INFINITE
    public var hoverBrush: SFBrushState = SFBrushState()

    public init?(context: MetalContext, tileCapacity: Int = 256) {
        guard let buffers = UnifiedBufferPool(device: context.device) else {
            return nil
        }
        self.context = context
        self.buffers = buffers
        self.tilePool = SparseTilePool(device: context.device, capacity: tileCapacity)
        self.bakeScheduler = ComputeBakeScheduler(context: context, buffers: buffers, tilePool: tilePool)
        self.pdfRasterizer = PDFTileRasterizer(tilePool: tilePool)
        self.formulaBridge = FormulaAtlasBridge(device: context.device)
        self.underInkCardCache = UnderInkCardTextureCache(device: context.device)
    }

    public func resetDocument() {
        teardownGeneration &+= 1
        lastBakeNs = 0
        bakeScheduler.invalidatePending()
        pdfRasterizer.closePDF()
        formulaBridge.clear()
        underInkCardCache.clear()
        formulas.removeAll()
        underInkCards.removeAll()
        hasPDF = false
    }

    public func trimNonVisibleTiles(engine: OpaquePointer) {
        sf_engine_trim_outside_view(engine)
        for slot in 0..<tilePool.capacity where !sf_engine_contains_slot(engine, UInt32(slot)) {
            tilePool.releaseSlot(slot)
        }
    }

    public func clearCaches() {
        pdfRasterizer.clearCache()
        formulaBridge.clear()
        underInkCardCache.clear()
    }

    /// Cancels all in-flight offscreen work items and invalidates compute baking before engine teardown.
    public func tearDown() {
        isTornDown = true
        teardownGeneration &+= 1
        bakeScheduler.invalidate()
        let items = Array(pendingOffscreenWorkItems.values)
        pendingOffscreenWorkItems.removeAll()
        for item in items {
            item.cancel()
        }
        let completions = Array(pendingOffscreenCompletions.values)
        pendingOffscreenCompletions.removeAll()
        for cancelCompletion in completions {
            cancelCompletion()
        }
    }

    public func renderFrame(
        layer: CAMetalLayer,
        engine: OpaquePointer,
        viewportSize: CGSize,
        contentScale: CGFloat,
        cameraOffset: CGPoint,
        cameraScale: CGFloat,
        pageIndex: UInt32,
        theme: SFPaperTheme,
        timestampNs: UInt64,
        isStrokeActive: Bool = false,
        isErasing: Bool = false,
        projection: Bool = false,
        asyncSnapshot: ((MTLBuffer?, Int, Int, Int) -> Void)? = nil,
        onAsyncTileReady: @escaping () -> Void,
        onBeforePresent: (() -> Void)? = nil
    ) -> Bool {
        var snapshotSubmitted = false
        defer {
            if !snapshotSubmitted { asyncSnapshot?(nil, 0, 0, 0) }
        }
        guard Thread.isMainThread, !isTornDown, !isSuspended, cameraScale.isFinite, cameraScale > 0,
              contentScale.isFinite, contentScale > 0, cameraOffset.x.isFinite, cameraOffset.y.isFinite else { return false }
        let slotIdx = nextSlot
        let sem = liveSlots[slotIdx]
        guard sem.wait(timeout: .now()) == .success else { return true }
        nextSlot = (slotIdx + 1) % liveSlots.count
        let displacedTextures: [MTLTexture] = projection ? [] : bakeScheduler.commitReadyEpochIfNeeded(engine: engine)
        sf_engine_bind_shared_buffers(engine, buffers.makeRustBinding(frameIndex: slotIdx))
        let req = SFFrameRequest(
            viewport_w: Float(viewportSize.width),
            viewport_h: Float(viewportSize.height),
            camera_offset_x: Float(cameraOffset.x),
            camera_offset_y: Float(cameraOffset.y),
            camera_scale: Float(cameraScale),
            content_scale: Float(contentScale),
            page_index: pageIndex,
            timestamp_ns: timestampNs
        )
        let output = projection ? sf_engine_project_frame(engine, req) : sf_engine_step_frame(engine, req)
        sf_engine_bind_shared_buffers(engine, SFSharedBuffers())

        // Budget one tile per 32 ms during a stroke. Erasing and pen-up drain immediately.
        if !projection && output.has_pending_bake != 0 &&
            (!isStrokeActive || isErasing || timestampNs &- lastBakeNs >= 32_000_000) {
            lastBakeNs = timestampNs
            bakeScheduler.scheduleIfIdle(engine: engine, liveFrameIndex: slotIdx,
                maxTiles: isErasing ? min(4, UnifiedBufferPool.maxBatchTiles) : (isStrokeActive ? 1 : UnifiedBufferPool.maxBatchTiles),
                onTileReady: onAsyncTileReady)
        }

        guard let drawable = layer.nextDrawable(),
              let cmdBuffer = context.displayQueue.makeCommandBuffer() else {
            sem.signal()
            return true
        }

        let pool = self.tilePool
        cmdBuffer.addCompletedHandler { _ in
            for tex in displacedTextures {
                pool.recycleStagingTexture(tex)
            }
            sem.signal()
        }

        let resolvedTheme = theme.resolvedColors(darkMode: isDarkAppearance)
        let desk = SFColorUtil.rgbaTuple(argb: resolvedTheme.desk)
        let page = SFColorUtil.rgbaTuple(argb: resolvedTheme.page)
        let rule = SFColorUtil.rgbaTuple(argb: resolvedTheme.rule)
        let invScale = Float(1.0 / max(cameraScale, 0.001))

        var cam = SFGpuCameraUniform(
            viewport_size: sf_float2_t(x: Float(viewportSize.width), y: Float(viewportSize.height)),
            offset: sf_float2_t(x: Float(cameraOffset.x), y: Float(cameraOffset.y)),
            scale: Float(cameraScale),
            inv_scale: invScale,
            content_scale: Float(contentScale),
            time_sec: Float(Double(timestampNs) * 1e-9),
            page_size: sf_float2_t(x: 1190.0, y: 1684.0),
            desk_color: sf_float4_t(x: desk.0, y: desk.1, z: desk.2, w: desk.3),
            page_color: sf_float4_t(x: page.0, y: page.1, z: page.2, w: page.3),
            rule_color: sf_float4_t(x: rule.0, y: rule.1, z: rule.2, w: rule.3),
            paper_style: UInt32(paperStyle.rawValue),
            paper_density_scale: paperDensityScale,
            paper_opacity: paperOpacity,
            canvas_mode: canvasMode,
            _pad: sf_float2_t(x: 0.0, y: 0.0)
        )

        let pass = renderPassDescriptor
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store

        guard let enc = cmdBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            sem.signal()
            return true
        }

        // 1. Paper backdrop + soft page shadow
        enc.setRenderPipelineState(context.paperBackdropPipeline)
        enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
        enc.setFragmentBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        // 2. Unified tile quad pipeline: PDF tiles + baked GPU Compute static ink tiles
        enc.setRenderPipelineState(context.tileQuadPipeline)
        enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
        enc.setFragmentSamplerState(context.linearSampler, index: 0)

        let minX = Float(-cameraOffset.x) * invScale
        let minY = Float(-cameraOffset.y) * invScale
        let maxX = minX + Float(viewportSize.width) * invScale
        let maxY = minY + Float(viewportSize.height) * invScale

        if hasPDF {
            let lod = max(-1, min(4, Int(output.target_lod)))
            let ext = CGFloat(SF_SHADER_TILE_SIZE_PX) / pow(2.0, CGFloat(lod))
            let pageSize = pdfRasterizer.pageSize(at: Int(pageIndex))
            let pageHeight = min(10_000_000, 1190.0 * pageSize.height / max(pageSize.width, 1))
            let left = max(0, CGFloat(minX)), top = max(0, CGFloat(minY))
            let right = min(1190, CGFloat(maxX)), bottom = min(pageHeight, CGFloat(maxY))
            if ext.isFinite && ext > 0 && left.isFinite && top.isFinite && right.isFinite && bottom.isFinite && right > left && bottom > top {
                let tx0 = Int(floor(left / ext))
                let ty0 = Int(floor(top / ext))
                let tx1 = Int(ceil(right / ext)) - 1
                let ty1 = min(Int(ceil(bottom / ext)) - 1, ty0 + 255)
                for ty in ty0...ty1 {
                    for tx in tx0...tx1 {
                        if let pdfTex = pdfRasterizer.requestTile(
                            pageIndex: Int(pageIndex), lodLevel: lod, tileX: tx, tileY: ty, onReady: onAsyncTileReady
                        ) {
                            var q = SFGpuDrawQuad(
                                world_rect: sf_float4_t(x: Float(CGFloat(tx) * ext), y: Float(CGFloat(ty) * ext), z: Float(ext), w: Float(ext)),
                                uv_rect: sf_float4_t(x: 0, y: 0, z: 1, w: 1),
                                tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                                texture_id: 0,
                                kind: 0,
                                opacity: 1.0,
                                rotation_rad: 0
                            )
                            enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                            enc.setFragmentTexture(pdfTex, index: 0)
                            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                        }
                    }
                }
            }
        }

        // 2b. Under-ink raster cards (.geogebra / .image) — above paper/PDF, below baked ink.
        let cardViewport = CGRect(x: CGFloat(minX), y: CGFloat(minY),
                                  width: CGFloat(maxX - minX), height: CGFloat(maxY - minY))
        drawUnderInkCards(enc, viewport: cardViewport, onReady: onAsyncTileReady, sync: false)

        let tileCount = collectVisibleTiles(
            engine: engine,
            pageIndex: pageIndex,
            minX: minX,
            minY: minY,
            maxX: maxX,
            maxY: maxY,
            targetLod: output.target_lod
        )
        for i in 0..<Int(tileCount) {
            let td = visibleTileScratch[i]
            guard let tex = tilePool.texture(forSlot: Int(td.slot_index)) else { continue }
            var q = SFGpuDrawQuad(
                world_rect: sf_float4_t(x: td.world_origin.0, y: td.world_origin.1, z: td.world_extent, w: td.world_extent),
                uv_rect: Self.tileUV(td),
                tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                texture_id: td.slot_index,
                kind: 0,
                opacity: 1.0,
                rotation_rad: 0
            )
            enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        // 3. Formula cards rendered in the exact same Metal frame (aspect-fit to avoid stretching/clipping)
        let effScale = cameraScale * contentScale
        let viewport = CGRect(x: CGFloat(minX), y: CGFloat(minY),
                              width: CGFloat(maxX - minX), height: CGFloat(maxY - minY))
        for item in formulas where Self.rotatedBounds(item.worldRect, CGFloat(item.rotationDegrees) * .pi / 180).intersects(viewport) {
            guard let entry = formulaBridge.textureEntry(for: item, effectiveScale: effScale, onReady: onAsyncTileReady) else { continue }
            let drawRect = Self.aspectFitRect(naturalSize: entry.naturalSize, inside: item.worldRect)
            var q = SFGpuDrawQuad(
                world_rect: sf_float4_t(x: Float(drawRect.origin.x), y: Float(drawRect.origin.y),
                                        z: Float(drawRect.width), w: Float(drawRect.height)),
                uv_rect: sf_float4_t(x: 0, y: 0, z: 1, w: 1),
                tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                texture_id: 0,
                kind: 1,
                opacity: 1.0,
                rotation_rad: Float(item.rotationDegrees * .pi / 180)
            )
            enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
            enc.setFragmentTexture(entry.texture, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        // 4. Layer A: real-time active stroke (zero-copy direct triangle strip)
        if output.live_vertex_count >= 3 {
            enc.setRenderPipelineState(context.liveStrokePipeline)
            enc.setVertexBuffer(buffers.liveVertexBuffers[slotIdx], offset: 0, index: 0)
            enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 1)
            var drawCount: UInt32 = 0
            let full = MTLScissorRect(x: 0, y: 0, width: drawable.texture.width, height: drawable.texture.height)
            func edge(_ value: CGFloat, _ limit: Int) -> Int {
                let pixel = (value * contentScale).rounded()
                return pixel.isFinite ? Int(max(0, min(CGFloat(limit), pixel))) : 0
            }
            if let draws = sf_engine_live_draws(engine, &drawCount) {
                for i in 0..<Int(drawCount) {
                    let draw = draws[i]
                    guard draw.segment_count >= 3 else { continue }
                    if draw.world_extent > 0 {
                        let x = CGFloat(draw.world_origin.0) * cameraScale + cameraOffset.x
                        let y = CGFloat(draw.world_origin.1) * cameraScale + cameraOffset.y
                        let side = CGFloat(draw.world_extent) * cameraScale
                        let left = edge(x, full.width), top = edge(y, full.height)
                        let right = edge(x + side, full.width), bottom = edge(y + side, full.height)
                        guard right > left, bottom > top else { continue }
                        enc.setScissorRect(MTLScissorRect(x: left, y: top, width: right-left, height: bottom-top))
                    } else {
                        enc.setScissorRect(full)
                    }
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: Int(draw.segment_offset), vertexCount: Int(draw.segment_count))
                }
                enc.setScissorRect(full)
            }
        }

        // 5. Apple Pencil Hover preview (Apple Notes style: subtle ink-colored micro-dot, faint ring for eraser)
        if !projection && (output.hover_visible != 0 || output.eraser_active != 0) {
            let down = output.eraser_active != 0
            let tool = down ? .eraser : hoverBrush.tool
            switch tool {
            case .lasso, .text, .pointer, .hand:
                break
            case .eraser:
                let radius = max(3, min(48, hoverBrush.width * 0.5))
                let isDark = theme.isDark
                let ringColor = isDark
                    ? sf_float4_t(x: 0.92, y: 0.93, z: 0.96, w: down ? 0.68 : 0.44)
                    : sf_float4_t(x: 0.18, y: 0.20, z: 0.24, w: down ? 0.62 : 0.38)
                enc.setRenderPipelineState(context.hoverReticlePipeline)
                enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
                var ov = SFOverlayUniform(
                    hover_world_pos: sf_float2_t(x: output.hover_x, y: output.hover_y),
                    hover_radius: radius,
                    hover_altitude: -1.0,
                    color: ringColor
                )
                enc.setVertexBytes(&ov, length: MemoryLayout<SFOverlayUniform>.stride, index: 1)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            default:
                let radiusPt = max(2.2, min(12.0, CGFloat(hoverBrush.width) * 0.5 * cameraScale))
                let rgb = SFColorUtil.rgbaTuple(argb: hoverBrush.colorARGB)
                let hoverAlpha: Float = {
                    switch tool {
                    case .highlighter: return 0.32
                    case .laser: return 0.52
                    default: return 0.45
                    }
                }()
                enc.setRenderPipelineState(context.hoverReticlePipeline)
                enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
                var ov = SFOverlayUniform(
                    hover_world_pos: sf_float2_t(x: output.hover_x, y: output.hover_y),
                    hover_radius: Float(radiusPt) * invScale,
                    hover_altitude: max(0.0, output.hover_altitude),
                    color: sf_float4_t(x: rgb.0, y: rgb.1, z: rgb.2, w: hoverAlpha)
                )
                enc.setVertexBytes(&ov, length: MemoryLayout<SFOverlayUniform>.stride, index: 1)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }

        enc.endEncoding()
        var snapshotBuffer: MTLBuffer?
        let width = drawable.texture.width
        let height = drawable.texture.height
        let bytesPerRow = ((width * 4 + 255) / 256) * 256
        if asyncSnapshot != nil,
           let buffer = context.device.makeBuffer(length: bytesPerRow * height, options: .storageModeShared),
           let blit = cmdBuffer.makeBlitCommandEncoder() {
            blit.copy(from: drawable.texture, sourceSlice: 0, sourceLevel: 0,
                      sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: width, height: height, depth: 1),
                      to: buffer, destinationOffset: 0, destinationBytesPerRow: bytesPerRow,
                      destinationBytesPerImage: bytesPerRow * height)
            blit.endEncoding()
            snapshotBuffer = buffer
        }
        if let asyncSnapshot, let buffer = snapshotBuffer {
            snapshotSubmitted = true
            cmdBuffer.addCompletedHandler { cb in
                asyncSnapshot(cb.status == .completed ? buffer : nil, width, height, bytesPerRow)
            }
        }
        onBeforePresent?()
        cmdBuffer.present(drawable)
        cmdBuffer.commit()
        return output.active_stroke_in_flight != 0 || output.has_pending_bake != 0 || bakeScheduler.hasPendingAtomicCommit
    }

    /// Asynchronously renders a single world-space A4 page into an offscreen `MTLTexture` (independent of any `CAMetalLayer`).
    /// Runs all `SFEngine` calls strictly on `DispatchQueue.main` while yielding to the runloop between async Compute bake
    /// and PDF/KaTeX asset callbacks — eliminating deadlocks and cross-thread data races.
    public func renderOffscreenPageImageAsync(
        engine: OpaquePointer,
        pageIndex: UInt32,
        pageSize: CGSize = CGSize(width: 1190, height: 1684),
        renderScale: CGFloat = 1.0,
        style: SFPaperStyle,
        opacity: Float,
        densityScale: Float,
        theme: SFPaperTheme,
        pageFormulas: [SFFormulaItem],
        pageUnderInkCards: [SFUnderInkCard] = [],
        maxWaitSec: TimeInterval = 3.0,
        darkMode: Bool? = nil,
        followSystemDark: Bool? = nil,
        completion: @escaping (CGImage?) -> Void
    ) {
        assert(Thread.isMainThread, "renderOffscreenPageImageAsync must be called on the main thread")
        let width = pageSize.width * renderScale
        let height = pageSize.height * renderScale
        guard Thread.isMainThread, renderScale.isFinite, renderScale > 0,
              width.isFinite, height.isFinite, (1...16384).contains(width), (1...16384).contains(height),
              pageSize.width <= 10_000_000, pageSize.height <= 10_000_000,
              width * height <= 64 * 1024 * 1024, maxWaitSec.isFinite else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        if isTornDown {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        let requestID = UUID()
        let expectedGen = self.teardownGeneration
        let documentToken = sf_engine_document_token(engine)
        guard documentToken != 0, pageIndex < sf_engine_page_count(engine) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        var finished = false
        let finish: (CGImage?) -> Void = { [weak self] image in
            DispatchQueue.main.async {
                guard !finished else { return }
                finished = true
                self?.pendingOffscreenCompletions.removeValue(forKey: requestID)
                completion(self?.teardownGeneration == expectedGen && sf_engine_document_token(engine) == documentToken ? image : nil)
            }
        }
        pendingOffscreenCompletions[requestID] = { finish(nil) }

        func scheduleTracked(after delay: TimeInterval, _ work: @escaping () -> Void) {
            guard !self.isTornDown, !self.isSuspended, self.teardownGeneration == expectedGen, sf_engine_document_token(engine) == documentToken else {
                finish(nil)
                return
            }
            let itemID = UUID()
            let item = DispatchWorkItem { [weak self] in
                guard let self else {
                    finish(nil)
                    return
                }
                self.pendingOffscreenWorkItems.removeValue(forKey: itemID)
                guard !self.isTornDown, !self.isSuspended, self.teardownGeneration == expectedGen, sf_engine_document_token(engine) == documentToken else {
                    finish(nil)
                    return
                }
                work()
            }
            self.pendingOffscreenWorkItems[itemID] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }

        let effectiveDark = darkMode ?? self.isDarkAppearance
        let effectiveFollow = followSystemDark ?? SFPaperAppearance.followSystemDark()
        let frozenThemeColors = theme.resolvedColors(darkMode: effectiveDark, followSystemDark: effectiveFollow)
        let deadline = Date().addingTimeInterval(maxWaitSec)
        let req = SFFrameRequest(
            viewport_w: Float(pageSize.width),
            viewport_h: Float(pageSize.height),
            camera_offset_x: 0,
            camera_offset_y: 0,
            camera_scale: 1.0,
            content_scale: Float(renderScale),
            page_index: pageIndex,
            timestamp_ns: UInt64(CACurrentMediaTime() * 1e9)
        )

        func encodeAndBlit(targetLod: Int32) {
            guard !self.isTornDown, !self.isSuspended, self.teardownGeneration == expectedGen, sf_engine_document_token(engine) == documentToken else {
                finish(nil)
                return
            }
            let pxW = max(64, Int((pageSize.width * renderScale).rounded()))
            let pxH = max(64, Int((pageSize.height * renderScale).rounded()))
            let texDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: pxW,
                height: pxH,
                mipmapped: false
            )
            texDesc.usage = [.renderTarget, .shaderRead]
            texDesc.storageMode = .shared
            guard let targetTex = self.context.device.makeTexture(descriptor: texDesc) else {
                finish(nil)
                return
            }

            let prevStyle = self.paperStyle
            let prevOpacity = self.paperOpacity
            let prevDensity = self.paperDensityScale
            let prevFormulas = self.formulas
            let prevUnderInk = self.underInkCards
            let prevMode = self.canvasMode
            defer {
                self.paperStyle = prevStyle
                self.paperOpacity = prevOpacity
                self.paperDensityScale = prevDensity
                self.formulas = prevFormulas
                self.underInkCards = prevUnderInk
                self.canvasMode = prevMode
            }
            self.paperStyle = style
            self.paperOpacity = opacity
            self.paperDensityScale = densityScale
            self.formulas = pageFormulas
            self.underInkCards = pageUnderInkCards
            self.canvasMode = 0

            guard self.frameSemaphore.wait(timeout: .now()) == .success else {
                finish(nil)
                return
            }

            guard let cmdBuffer = self.context.displayQueue.makeCommandBuffer() else {
                self.frameSemaphore.signal()
                finish(nil)
                return
            }
            let displacedTextures = self.bakeScheduler.commitReadyEpochIfNeeded(engine: engine)

            let desk = SFColorUtil.rgbaTuple(argb: frozenThemeColors.desk)
            let page = SFColorUtil.rgbaTuple(argb: frozenThemeColors.page)
            let rule = SFColorUtil.rgbaTuple(argb: frozenThemeColors.rule)
            let cameraScale = Float(renderScale)
            let invScale = Float(1.0 / max(renderScale, 0.001))
            var cam = SFGpuCameraUniform(
                viewport_size: sf_float2_t(x: Float(pxW), y: Float(pxH)),
                offset: sf_float2_t(x: 0, y: 0),
                scale: cameraScale,
                inv_scale: invScale,
                content_scale: 1.0,
                time_sec: Float(Double(CACurrentMediaTime())),
                page_size: sf_float2_t(x: Float(pageSize.width), y: Float(pageSize.height)),
                desk_color: sf_float4_t(x: desk.0, y: desk.1, z: desk.2, w: desk.3),
                page_color: sf_float4_t(x: page.0, y: page.1, z: page.2, w: page.3),
                rule_color: sf_float4_t(x: rule.0, y: rule.1, z: rule.2, w: rule.3),
                paper_style: UInt32(self.paperStyle.rawValue),
                paper_density_scale: self.paperDensityScale,
                paper_opacity: self.paperOpacity,
                canvas_mode: 0,
                _pad: sf_float2_t(x: 0, y: 0)
            )

            let pass = self.offscreenRenderPassDescriptor
            pass.colorAttachments[0].texture = targetTex
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(page.0), green: Double(page.1), blue: Double(page.2), alpha: 1.0)
            pass.colorAttachments[0].storeAction = .store

            guard let enc = cmdBuffer.makeRenderCommandEncoder(descriptor: pass) else {
                self.frameSemaphore.signal()
                finish(nil)
                return
            }

            // 1. Paper backdrop
            enc.setRenderPipelineState(self.context.paperBackdropPipeline)
            enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
            enc.setFragmentBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // 2. PDF + baked static ink tiles
            enc.setRenderPipelineState(self.context.tileQuadPipeline)
            enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
            enc.setFragmentSamplerState(self.context.linearSampler, index: 0)

            if self.hasPDF && self.pdfRasterizer.hasPage(at: Int(pageIndex)) {
                let ext = CGFloat(SF_SHADER_TILE_SIZE_PX)
                let pdfPageSize = self.pdfRasterizer.pageSize(at: Int(pageIndex))
                let pdfH = min(10_000_000, pageSize.width * pdfPageSize.height / max(pdfPageSize.width, 1))
                let tx1 = max(0, Int(ceil(pageSize.width / ext)) - 1)
                let ty1 = max(0, min(Int(ceil(pdfH / ext)) - 1, 16))
                for ty in 0...ty1 {
                    for tx in 0...tx1 {
                        if let pdfTex = self.pdfRasterizer.requestTile(pageIndex: Int(pageIndex), lodLevel: 0, tileX: tx, tileY: ty, onReady: {}) {
                            var q = SFGpuDrawQuad(
                                world_rect: sf_float4_t(x: Float(CGFloat(tx) * ext), y: Float(CGFloat(ty) * ext), z: Float(ext), w: Float(ext)),
                                uv_rect: sf_float4_t(x: 0, y: 0, z: 1, w: 1),
                                tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                                texture_id: 0,
                                kind: 0,
                                opacity: 1.0,
                                rotation_rad: 0
                            )
                            enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                            enc.setFragmentTexture(pdfTex, index: 0)
                            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                        }
                    }
                }
            }

            // 2b. Under-ink raster cards — synchronous decode so exported pages never show blank cards.
            guard self.drawUnderInkCards(enc, viewport: CGRect(origin: .zero, size: pageSize), onReady: nil, sync: true) else {
                enc.endEncoding()
                self.frameSemaphore.signal()
                finish(nil)
                return
            }

            let tileCount = self.collectVisibleTiles(
                engine: engine,
                pageIndex: pageIndex,
                minX: 0,
                minY: 0,
                maxX: Float(pageSize.width),
                maxY: Float(pageSize.height),
                targetLod: targetLod
            )
            for i in 0..<Int(tileCount) {
                let td = self.visibleTileScratch[i]
                guard let tex = self.tilePool.texture(forSlot: Int(td.slot_index)) else {
                    enc.endEncoding()
                    self.frameSemaphore.signal()
                    finish(nil)
                    return
                }
                var q = SFGpuDrawQuad(
                    world_rect: sf_float4_t(x: td.world_origin.0, y: td.world_origin.1, z: td.world_extent, w: td.world_extent),
                    uv_rect: Self.tileUV(td),
                    tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                    texture_id: td.slot_index,
                    kind: 0,
                    opacity: 1.0,
                    rotation_rad: 0
                )
                enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                enc.setFragmentTexture(tex, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }

            // 3. Formulas (aspect-fit to preserve exact KaTeX proportions)
            let onFormulaReady: () -> Void = {
                // Keep request active if a formula missed the wait deadline so later exports hit cache.
            }
            for item in pageFormulas {
                guard let entry = self.formulaBridge.textureEntry(for: item, effectiveScale: renderScale, onReady: onFormulaReady) else {
                    enc.endEncoding()
                    self.frameSemaphore.signal()
                    finish(nil)
                    return
                }
                let drawRect = Self.aspectFitRect(naturalSize: entry.naturalSize, inside: item.worldRect)
                var q = SFGpuDrawQuad(
                    world_rect: sf_float4_t(x: Float(drawRect.origin.x), y: Float(drawRect.origin.y),
                                            z: Float(drawRect.width), w: Float(drawRect.height)),
                    uv_rect: sf_float4_t(x: 0, y: 0, z: 1, w: 1),
                    tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                    texture_id: 0,
                    kind: 1,
                    opacity: 1.0,
                    rotation_rad: Float(item.rotationDegrees * .pi / 180)
                )
                enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                enc.setFragmentTexture(entry.texture, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }

            enc.endEncoding()

            let bytesPerRow = ((pxW * 4 + 255) / 256) * 256
            guard let readBuffer = self.context.device.makeBuffer(length: bytesPerRow * pxH, options: .storageModeShared),
                  let blit = cmdBuffer.makeBlitCommandEncoder() else {
                self.frameSemaphore.signal()
                finish(nil)
                return
            }
            blit.copy(from: targetTex, sourceSlice: 0, sourceLevel: 0,
                      sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: pxW, height: pxH, depth: 1),
                      to: readBuffer, destinationOffset: 0, destinationBytesPerRow: bytesPerRow,
                      destinationBytesPerImage: bytesPerRow * pxH)
            blit.endEncoding()

            let sem = self.frameSemaphore
            let pool = self.tilePool
            cmdBuffer.addCompletedHandler { cb in
                for tex in displacedTextures {
                    pool.recycleStagingTexture(tex)
                }
                sem.signal()
                guard cb.status == .completed else {
                    finish(nil)
                    return
                }
                let data = Data(bytes: readBuffer.contents(), count: bytesPerRow * pxH)
                let cg = SFColorSpace.makeBGRA8Image(
                    data: data,
                    width: pxW,
                    height: pxH,
                    bytesPerRow: bytesPerRow
                )
                finish(cg)
            }
            cmdBuffer.commit()
        }

        func waitForAssets(targetLod: Int32) {
            if Date() >= deadline {
                finish(nil)
                return
            }
            var waiting = false
            if self.hasPDF && self.pdfRasterizer.hasPage(at: Int(pageIndex)) {
                let ext = CGFloat(SF_SHADER_TILE_SIZE_PX)
                let pdfPageSize = self.pdfRasterizer.pageSize(at: Int(pageIndex))
                let pdfH = min(10_000_000, pageSize.width * pdfPageSize.height / max(pdfPageSize.width, 1))
                let tx1 = max(0, Int(ceil(pageSize.width / ext)) - 1)
                let ty1 = max(0, min(Int(ceil(pdfH / ext)) - 1, 16))
                for ty in 0...ty1 {
                    for tx in 0...tx1 {
                        if self.pdfRasterizer.requestTile(pageIndex: Int(pageIndex), lodLevel: 0, tileX: tx, tileY: ty, onReady: {}) == nil {
                            waiting = true
                        }
                    }
                }
            }
            for item in pageFormulas {
                if self.formulaBridge.texture(for: item, effectiveScale: renderScale, onReady: {}) == nil {
                    waiting = true
                }
            }
            let pageViewport = CGRect(origin: .zero, size: pageSize)
            for card in pageUnderInkCards where Self.rotatedBounds(card.worldRect, CGFloat(card.rotationRadians)).intersects(pageViewport) {
                if self.underInkCardCache.requestEntry(for: card, onReady: {}) == nil
                    && !self.underInkCardCache.hasFailed(for: card) {
                    waiting = true
                }
            }
            if waiting {
                scheduleTracked(after: 0.05) {
                    waitForAssets(targetLod: targetLod)
                }
            } else {
                encodeAndBlit(targetLod: targetLod)
            }
        }

        func waitForBake() {
            guard !self.isTornDown, !self.isSuspended, self.teardownGeneration == expectedGen, sf_engine_document_token(engine) == documentToken else {
                finish(nil)
                return
            }
            guard self.frameSemaphore.wait(timeout: .now()) == .success else {
                if Date() < deadline {
                    scheduleTracked(after: 0.05) { waitForBake() }
                } else {
                    finish(nil)
                }
                return
            }
            let output: SFFrameOutput
            let needsBake: Bool
            do {
                defer { self.frameSemaphore.signal() }
                // Dropping displaced textures lets Metal retain them until every previous read completes.
                _ = self.bakeScheduler.commitReadyEpochIfNeeded(engine: engine)
                output = sf_engine_prepare_view(engine, req)
                needsBake = output.has_pending_bake != 0
                if needsBake && Date() >= deadline { finish(nil); return }
                if needsBake {
                    var continued = false
                    let resume = { [weak self] in
                        guard !continued else { return }
                        continued = true
                        guard let self, !self.isTornDown, self.teardownGeneration == expectedGen, sf_engine_document_token(engine) == documentToken else {
                            finish(nil)
                            return
                        }
                        waitForBake()
                    }
                    self.bakeScheduler.scheduleIfIdle(engine: engine, liveFrameIndex: 0) {
                        DispatchQueue.main.async(execute: resume)
                    }
                    // Fallback poll in case an earlier GPU batch was still in-flight when scheduleIfIdle was called.
                    scheduleTracked(after: 0.06, resume)
                }
            }
            if !needsBake {
                waitForAssets(targetLod: output.target_lod)
            }
        }

        waitForBake()
    }

    /// Renders an arbitrary world-space region cleanly onto a flat background (`.blank`, `paper_opacity = 0`)
    /// with NO grid/ruled/dots lines, NO desk shadow, NO hover reticle, and NO UI selection chrome.
    /// Ideal for math formula / handwriting OCR where paper grids and lasso borders destroy recognition accuracy.
    public func renderOffscreenCleanRegionAsync(
        engine: OpaquePointer,
        pageIndex: UInt32,
        worldRect: CGRect,
        isDarkInkTheme: Bool = false,
        pageFormulas: [SFFormulaItem] = [],
        includePDF: Bool = true,
        maxOutputDim: CGFloat = 1536,
        maxWaitSec: TimeInterval = 2.0,
        completion: @escaping (CGImage?) -> Void
    ) {
        assert(Thread.isMainThread, "renderOffscreenCleanRegionAsync must be called on the main thread")
        if isTornDown {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        let safeRect = worldRect.standardized
        guard Thread.isMainThread, maxWaitSec.isFinite, maxOutputDim.isFinite, maxOutputDim > 0,
              abs(safeRect.minX) <= 10_000_000, abs(safeRect.minY) <= 10_000_000,
              (4...10_000_000).contains(safeRect.width), (4...10_000_000).contains(safeRect.height) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }

        let requestID = UUID()
        let expectedGen = self.teardownGeneration
        let documentToken = sf_engine_document_token(engine)
        guard documentToken != 0, pageIndex < sf_engine_page_count(engine) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        var finished = false
        let finish: (CGImage?) -> Void = { [weak self] image in
            DispatchQueue.main.async {
                guard !finished else { return }
                finished = true
                self?.pendingOffscreenCompletions.removeValue(forKey: requestID)
                completion(self?.teardownGeneration == expectedGen && sf_engine_document_token(engine) == documentToken ? image : nil)
            }
        }
        pendingOffscreenCompletions[requestID] = { finish(nil) }

        func scheduleTracked(after delay: TimeInterval, _ work: @escaping () -> Void) {
            guard !self.isTornDown, !self.isSuspended, self.teardownGeneration == expectedGen, sf_engine_document_token(engine) == documentToken else {
                finish(nil)
                return
            }
            let itemID = UUID()
            let item = DispatchWorkItem { [weak self] in
                guard let self else {
                    finish(nil)
                    return
                }
                self.pendingOffscreenWorkItems.removeValue(forKey: itemID)
                guard !self.isTornDown, !self.isSuspended, self.teardownGeneration == expectedGen, sf_engine_document_token(engine) == documentToken else {
                    finish(nil)
                    return
                }
                work()
            }
            self.pendingOffscreenWorkItems[itemID] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }

        let longEdge = max(safeRect.width, safeRect.height)
        let renderScale = max(0.5, min(2.5, maxOutputDim / longEdge))
        let pxW = max(32, min(2048, Int((safeRect.width * renderScale).rounded())))
        let pxH = max(32, min(2048, Int((safeRect.height * renderScale).rounded())))
        let scaleX = Float(pxW) / Float(safeRect.width)
        let scaleY = Float(pxH) / Float(safeRect.height)
        let effectiveScale = min(scaleX, scaleY)
        let deadline = Date().addingTimeInterval(maxWaitSec)

        let req = SFFrameRequest(
            viewport_w: Float(pxW),
            viewport_h: Float(pxH),
            camera_offset_x: Float(-safeRect.minX) * effectiveScale,
            camera_offset_y: Float(-safeRect.minY) * effectiveScale,
            camera_scale: effectiveScale,
            content_scale: 1.0,
            page_index: pageIndex,
            timestamp_ns: UInt64(CACurrentMediaTime() * 1e9)
        )

        func encodeAndBlit(targetLod: Int32) {
            guard !self.isTornDown, !self.isSuspended, self.teardownGeneration == expectedGen, sf_engine_document_token(engine) == documentToken else {
                finish(nil)
                return
            }
            let texDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: pxW,
                height: pxH,
                mipmapped: false
            )
            texDesc.usage = [.renderTarget, .shaderRead]
            texDesc.storageMode = .shared
            guard let targetTex = self.context.device.makeTexture(descriptor: texDesc) else {
                finish(nil)
                return
            }

            guard self.frameSemaphore.wait(timeout: .now()) == .success else {
                finish(nil)
                return
            }

            guard let cmdBuffer = self.context.displayQueue.makeCommandBuffer() else {
                self.frameSemaphore.signal()
                finish(nil)
                return
            }
            let displacedTextures = self.bakeScheduler.commitReadyEpochIfNeeded(engine: engine)

            // Pure flat white (or pure black for chalk-on-dark themes, which OCR preprocessors auto-invert).
            let bgVal: Float = isDarkInkTheme ? 0.0 : 1.0
            let bgVec = sf_float4_t(x: bgVal, y: bgVal, z: bgVal, w: 1.0)
            var cam = SFGpuCameraUniform(
                viewport_size: sf_float2_t(x: Float(pxW), y: Float(pxH)),
                offset: sf_float2_t(x: Float(-safeRect.minX) * effectiveScale, y: Float(-safeRect.minY) * effectiveScale),
                scale: effectiveScale,
                inv_scale: 1.0 / max(effectiveScale, 0.001),
                content_scale: 1.0,
                time_sec: Float(Double(CACurrentMediaTime())),
                page_size: sf_float2_t(x: max(1190, Float(safeRect.maxX)), y: max(1684, Float(safeRect.maxY))),
                desk_color: bgVec,
                page_color: bgVec,
                rule_color: bgVec,
                paper_style: 0,      // BLANK — zero grid/ruled/dot lines
                paper_density_scale: 1.0,
                paper_opacity: 0.0,  // Zero pattern opacity
                canvas_mode: 1,      // Infinite flat sheet — zero A4 border or drop shadow
                _pad: sf_float2_t(x: 0, y: 0)
            )

            let pass = self.offscreenRenderPassDescriptor
            pass.colorAttachments[0].texture = targetTex
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(bgVal), green: Double(bgVal), blue: Double(bgVal), alpha: 1.0)
            pass.colorAttachments[0].storeAction = .store

            guard let enc = cmdBuffer.makeRenderCommandEncoder(descriptor: pass) else {
                self.frameSemaphore.signal()
                finish(nil)
                return
            }

            // 1. Pure flat backdrop (no grid, no shadow, no tint)
            enc.setRenderPipelineState(self.context.paperBackdropPipeline)
            enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
            enc.setFragmentBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // 2. Optional PDF background tiles intersecting safeRect
            enc.setRenderPipelineState(self.context.tileQuadPipeline)
            enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
            enc.setFragmentSamplerState(self.context.linearSampler, index: 0)

            if includePDF && self.hasPDF && self.pdfRasterizer.hasPage(at: Int(pageIndex)) {
                let ext = CGFloat(SF_SHADER_TILE_SIZE_PX)
                let tx0 = max(0, Int(floor(safeRect.minX / ext)))
                let ty0 = max(0, Int(floor(safeRect.minY / ext)))
                let tx1 = max(tx0, Int(floor(safeRect.maxX / ext)))
                let ty1 = max(ty0, min(Int(floor(safeRect.maxY / ext)), ty0 + 8))
                for ty in ty0...ty1 {
                    for tx in tx0...min(tx1, tx0 + 8) {
                        if let pdfTex = self.pdfRasterizer.requestTile(pageIndex: Int(pageIndex), lodLevel: 0, tileX: tx, tileY: ty, onReady: {}) {
                            var q = SFGpuDrawQuad(
                                world_rect: sf_float4_t(x: Float(CGFloat(tx) * ext), y: Float(CGFloat(ty) * ext), z: Float(ext), w: Float(ext)),
                                uv_rect: sf_float4_t(x: 0, y: 0, z: 1, w: 1),
                                tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                                texture_id: 0,
                                kind: 0,
                                opacity: 1.0,
                                rotation_rad: 0
                            )
                            enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                            enc.setFragmentTexture(pdfTex, index: 0)
                            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                        }
                    }
                }
            }

            // 3. Baked static ink tiles intersecting safeRect
            let tileCount = self.collectVisibleTiles(
                engine: engine,
                pageIndex: pageIndex,
                minX: Float(safeRect.minX),
                minY: Float(safeRect.minY),
                maxX: Float(safeRect.maxX),
                maxY: Float(safeRect.maxY),
                targetLod: targetLod
            )
            for i in 0..<Int(tileCount) {
                let td = self.visibleTileScratch[i]
                guard let tex = self.tilePool.texture(forSlot: Int(td.slot_index)) else {
                    enc.endEncoding()
                    self.frameSemaphore.signal()
                    finish(nil)
                    return
                }
                var q = SFGpuDrawQuad(
                    world_rect: sf_float4_t(x: td.world_origin.0, y: td.world_origin.1, z: td.world_extent, w: td.world_extent),
                    uv_rect: Self.tileUV(td),
                    tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                    texture_id: td.slot_index,
                    kind: 0,
                    opacity: 1.0,
                    rotation_rad: 0
                )
                enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                enc.setFragmentTexture(tex, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }

            // 4. Formula textures overlapping safeRect (aspect-fit)
            let onFormulaReady: () -> Void = {
                // Ensure uncached formulas begin rendering even on offscreen OCR captures.
            }
            for item in pageFormulas where Self.rotatedBounds(item.worldRect, CGFloat(item.rotationDegrees) * .pi / 180).intersects(safeRect) {
                guard let entry = self.formulaBridge.textureEntry(for: item, effectiveScale: CGFloat(effectiveScale), onReady: onFormulaReady) else {
                    enc.endEncoding()
                    self.frameSemaphore.signal()
                    finish(nil)
                    return
                }
                let drawRect = Self.aspectFitRect(naturalSize: entry.naturalSize, inside: item.worldRect)
                var q = SFGpuDrawQuad(
                    world_rect: sf_float4_t(x: Float(drawRect.origin.x), y: Float(drawRect.origin.y),
                                            z: Float(drawRect.width), w: Float(drawRect.height)),
                    uv_rect: sf_float4_t(x: 0, y: 0, z: 1, w: 1),
                    tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                    texture_id: 0,
                    kind: 1,
                    opacity: 1.0,
                    rotation_rad: Float(item.rotationDegrees * .pi / 180)
                )
                enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                enc.setFragmentTexture(entry.texture, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }

            enc.endEncoding()

            let bytesPerRow = ((pxW * 4 + 255) / 256) * 256
            guard let readBuffer = self.context.device.makeBuffer(length: bytesPerRow * pxH, options: .storageModeShared),
                  let blit = cmdBuffer.makeBlitCommandEncoder() else {
                self.frameSemaphore.signal()
                finish(nil)
                return
            }
            blit.copy(from: targetTex, sourceSlice: 0, sourceLevel: 0,
                      sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: pxW, height: pxH, depth: 1),
                      to: readBuffer, destinationOffset: 0, destinationBytesPerRow: bytesPerRow,
                      destinationBytesPerImage: bytesPerRow * pxH)
            blit.endEncoding()

            let sem = self.frameSemaphore
            let pool = self.tilePool
            cmdBuffer.addCompletedHandler { cb in
                for tex in displacedTextures {
                    pool.recycleStagingTexture(tex)
                }
                sem.signal()
                guard cb.status == .completed else {
                    finish(nil)
                    return
                }
                let data = Data(bytes: readBuffer.contents(), count: bytesPerRow * pxH)
                let cg = SFColorSpace.makeBGRA8Image(
                    data: data,
                    width: pxW,
                    height: pxH,
                    bytesPerRow: bytesPerRow
                )
                finish(cg)
            }
            cmdBuffer.commit()
        }

        func waitForBake() {
            guard !self.isTornDown, !self.isSuspended, self.teardownGeneration == expectedGen, sf_engine_document_token(engine) == documentToken else {
                finish(nil)
                return
            }
            guard self.frameSemaphore.wait(timeout: .now()) == .success else {
                if Date() < deadline {
                    scheduleTracked(after: 0.05) { waitForBake() }
                } else {
                    finish(nil)
                }
                return
            }
            let output: SFFrameOutput
            let needsBake: Bool
            do {
                defer { self.frameSemaphore.signal() }
                // Dropping displaced textures lets Metal retain them until every previous read completes.
                _ = self.bakeScheduler.commitReadyEpochIfNeeded(engine: engine)
                output = sf_engine_prepare_view(engine, req)
                needsBake = output.has_pending_bake != 0
                if needsBake && Date() >= deadline { finish(nil); return }
                if needsBake {
                    var continued = false
                    let resume = { [weak self] in
                        guard !continued else { return }
                        continued = true
                        guard let self, !self.isTornDown, self.teardownGeneration == expectedGen, sf_engine_document_token(engine) == documentToken else {
                            finish(nil)
                            return
                        }
                        waitForBake()
                    }
                    self.bakeScheduler.scheduleIfIdle(engine: engine, liveFrameIndex: 0) {
                        DispatchQueue.main.async(execute: resume)
                    }
                    scheduleTracked(after: 0.05, resume)
                }
            }
            if !needsBake {
                var waiting = false
                if includePDF && self.hasPDF && self.pdfRasterizer.hasPage(at: Int(pageIndex)) {
                    let ext = CGFloat(SF_SHADER_TILE_SIZE_PX)
                    let x0 = max(0, Int(floor(safeRect.minX / ext)))
                    let y0 = max(0, Int(floor(safeRect.minY / ext)))
                    let x1 = max(x0, Int(floor(safeRect.maxX / ext)))
                    let y1 = max(y0, Int(floor(safeRect.maxY / ext)))
                    guard x1 - x0 <= 8, y1 - y0 <= 8 else { finish(nil); return }
                    for y in y0...y1 {
                        for x in x0...x1 {
                            if self.pdfRasterizer.requestTile(pageIndex: Int(pageIndex), lodLevel: 0, tileX: x, tileY: y, onReady: {}) == nil {
                                waiting = true
                            }
                        }
                    }
                }
                for item in pageFormulas where Self.rotatedBounds(item.worldRect, CGFloat(item.rotationDegrees) * .pi / 180).intersects(safeRect) {
                    if self.formulaBridge.textureEntry(for: item, effectiveScale: CGFloat(effectiveScale), onReady: {}) == nil {
                        waiting = true
                    }
                }
                if waiting {
                    if Date() >= deadline { finish(nil) } else { scheduleTracked(after: 0.04) { waitForBake() } }
                    return
                }
                encodeAndBlit(targetLod: output.target_lod)
            }
        }

        waitForBake()
    }

    /// Draws under-ink raster cards (`.geogebra` / `.image`) with the active `tileQuadPipeline`.
    /// `sync == true` (export / thumbnail path) decodes on the calling thread; `sync == false`
    /// (live path) requests async decode and skips the card until `onReady` fires.
    @discardableResult
    private func drawUnderInkCards(
        _ enc: MTLRenderCommandEncoder,
        viewport: CGRect,
        onReady: (() -> Void)?,
        sync: Bool
    ) -> Bool {
        for card in underInkCards where Self.rotatedBounds(card.worldRect, CGFloat(card.rotationRadians)).intersects(viewport) {
            let entry: UnderInkCardTextureCache.Entry?
            if sync {
                entry = underInkCardCache.entrySync(for: card)
            } else {
                entry = underInkCardCache.requestEntry(for: card, onReady: onReady ?? {})
            }
            guard let entry = entry else { if sync { return false }; continue }
            let drawRect = Self.aspectFitRect(naturalSize: entry.naturalSize, inside: card.worldRect)
            var q = SFGpuDrawQuad(
                world_rect: sf_float4_t(x: Float(drawRect.origin.x), y: Float(drawRect.origin.y),
                                        z: Float(drawRect.width), w: Float(drawRect.height)),
                uv_rect: sf_float4_t(x: 0, y: 0, z: 1, w: 1),
                tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                texture_id: 0,
                kind: 3,
                opacity: 1.0,
                rotation_rad: card.rotationRadians
            )
            enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
            enc.setFragmentTexture(entry.texture, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        return true
    }

    static func rotatedBounds(_ rect: CGRect, _ angle: CGFloat) -> CGRect {
        guard angle != 0 else { return rect }
        return rect.applying(CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .rotated(by: angle).translatedBy(x: -rect.midX, y: -rect.midY))
    }

    private static func tileUV(_ tile: SFGpuTileDescriptor) -> sf_float4_t {
        let n = max(1, tile.segment_count)
        let size = 1 / Float(n)
        return sf_float4_t(x: Float(tile.segment_offset % n) * size,
                           y: Float(tile.segment_offset / n) * size,
                           z: Float(tile.segment_offset % n + 1) * size,
                           w: Float(tile.segment_offset / n + 1) * size)
    }

    private func collectVisibleTiles(
        engine: OpaquePointer,
        pageIndex: UInt32,
        minX: Float,
        minY: Float,
        maxX: Float,
        maxY: Float,
        targetLod: Int32
    ) -> Int {
        var tileCount = visibleTileScratch.withUnsafeMutableBufferPointer { buf in
            sf_engine_collect_visible_tiles(
                engine, pageIndex, SF_LAYER_STATIC_INK,
                minX, minY, maxX, maxY, targetLod,
                buf.baseAddress, UInt32(buf.count)
            )
        }
        // M8 fix: dynamically grow scratch buffer if a huge low-LOD viewport fills it.
        if Int(tileCount) >= visibleTileScratch.count && visibleTileScratch.count < 2048 {
            let newCap = min(2048, visibleTileScratch.count * 2)
            visibleTileScratch = [SFGpuTileDescriptor](repeating: SFGpuTileDescriptor(), count: newCap)
            tileCount = visibleTileScratch.withUnsafeMutableBufferPointer { buf in
                sf_engine_collect_visible_tiles(
                    engine, pageIndex, SF_LAYER_STATIC_INK,
                    minX, minY, maxX, maxY, targetLod,
                    buf.baseAddress, UInt32(buf.count)
                )
            }
        }
        return Int(tileCount)
    }

    private static func aspectFitRect(naturalSize: CGSize, inside box: CGRect) -> CGRect {
        guard naturalSize.width > 0, naturalSize.height > 0, box.width > 0, box.height > 0 else {
            return box
        }
        let scale = min(box.width / naturalSize.width, box.height / naturalSize.height)
        let w = naturalSize.width * scale
        let h = naturalSize.height * scale
        return CGRect(
            x: box.midX - w * 0.5,
            y: box.midY - h * 0.5,
            width: w,
            height: h
        )
    }
}
