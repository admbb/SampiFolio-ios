import Foundation
import QuartzCore
import Metal
import SFModel
import CSampiFolioCore

/// Single-pass 120Hz ProMotion frame compositor.
/// All visual layers — paper backdrop, PDF tiles, baked GPU Compute static ink tiles,
/// formula high-DPI textures, Layer A live active stroke, and hover reticle — are
/// encoded with ONE `SFGpuCameraUniform` inside ONE `MTLRenderCommandEncoder`.
/// Its caches share the engine's main-thread ownership. Only immutable inputs
/// and completed Metal resources cross to and from worker queues.
public final class FrameCompositor {
    public let context: MetalContext
    public let buffers: UnifiedBufferPool
    public let tilePool: SparseTilePool
    public let bakeScheduler: ComputeBakeScheduler
    public let pdfRasterizer: PDFTileRasterizer
    public let formulaBridge: FormulaAtlasBridge
    public let underInkCardCache: UnderInkCardTextureCache

    private let frameSemaphore = DispatchSemaphore(value: UnifiedBufferPool.inFlightFrames)
    // Live frames and projection share the display queue and the same ring.
    // A submitted slot may be written again only after its GPU reader finishes.
    private var liveSlots = [MTLCommandBuffer?](repeating: nil, count: UnifiedBufferPool.inFlightFrames)
    // Each batch can displace at most one texture per compute stage. Retire
    // them behind the next display-queue command, including projection reads.
    private var retiredTextures = (0..<UnifiedBufferPool.inFlightFrames).map { _ -> [MTLTexture] in
        var retired: [MTLTexture] = []
        retired.reserveCapacity(UnifiedBufferPool.maxBatchTiles)
        return retired
    }
    private var nextSlot = 0
    private var lastBakeNs: UInt64 = 0
    public var isSuspended = false
    private var isTornDown = false
    private var teardownGeneration: UInt64 = 0
    private var pendingOffscreenWorkItems: [UUID: DispatchWorkItem] = [:]
    private var pendingOffscreenCompletions: [UUID: () -> Void] = [:]
    // Matches TileManager.tile_coord_bounds, including repeated coarse fallback slots.
    private var visibleTileScratch = [SFGpuTileDescriptor](repeating: SFGpuTileDescriptor(), count: 4096)
    private let renderPassDescriptor = MTLRenderPassDescriptor()
    private let offscreenRenderPassDescriptor = MTLRenderPassDescriptor()
    public var formulas: [SFFormulaItem] = []
    public var underInkCards: [SFUnderInkCard] = []
    public var hasPDF = false
    public var paperStyle: SFPaperStyle = .grid
    public var paperDensityScale: Float = 1.0
    public var paperOpacity: Float = 1.0
    public var isDarkAppearance: Bool = false
    public var followSystemDark = SFPaperAppearance.followSystemDark()
    public var canvasMode: UInt32 = 0 // 0 = A4_PAGED, 1 = INFINITE
    public var hoverBrush: SFBrushState = SFBrushState()

    public init?(context: MetalContext, tileCapacity: Int = 256) {
        guard let buffers = UnifiedBufferPool(device: context.device) else {
            return nil
        }
        self.context = context
        self.buffers = buffers
        self.tilePool = SparseTilePool(device: context.device, capacity: tileCapacity, access: .ownerThread)
        self.bakeScheduler = ComputeBakeScheduler(context: context, buffers: buffers, tilePool: tilePool)
        self.pdfRasterizer = PDFTileRasterizer(tilePool: tilePool, access: .ownerThread)
        self.formulaBridge = FormulaAtlasBridge(device: context.device, access: .ownerThread)
        self.underInkCardCache = UnderInkCardTextureCache(device: context.device, access: .ownerThread)
    }

    public func resetDocument() {
        teardownGeneration &+= 1
        cancelOffscreenRequests()
        lastBakeNs = 0
        bakeScheduler.invalidatePending()
        for i in retiredTextures.indices { retiredTextures[i].removeAll(keepingCapacity: true) }
        tilePool.releaseAllSlots()
        pdfRasterizer.closePDF()
        formulaBridge.clear()
        underInkCardCache.clear()
        formulas.removeAll()
        underInkCards.removeAll()
        hasPDF = false
    }

    public func trimNonVisibleTiles(engine: OpaquePointer) {
        for i in retiredTextures.indices { retiredTextures[i].removeAll(keepingCapacity: true) }
        tilePool.releaseStagingCache()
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
        guard !isTornDown else { return }
        isTornDown = true
        for i in liveSlots.indices { liveSlots[i] = nil }
        pdfRasterizer.closePDF()
        formulaBridge.clear()
        underInkCardCache.clear()
        for i in retiredTextures.indices { retiredTextures[i].removeAll(keepingCapacity: true) }
        tilePool.releaseAllSlots()
        teardownGeneration &+= 1
        bakeScheduler.invalidate()
        cancelOffscreenRequests()
    }

    private func cancelOffscreenRequests() {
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
        guard Thread.isMainThread, !isTornDown, !isSuspended,
              Self.validCamera(viewportSize, cameraOffset, cameraScale, contentScale) else { return false }
        let slotIdx = nextSlot
        if let previous = liveSlots[slotIdx] {
            switch previous.status {
            case .completed, .error:
                liveSlots[slotIdx] = nil
                for texture in retiredTextures[slotIdx] { tilePool.recycleStagingTexture(texture) }
                retiredTextures[slotIdx].removeAll(keepingCapacity: true)
            default: return true
            }
        }
        if !projection {
            bakeScheduler.commitReadyEpoch(engine: engine, displaced: &retiredTextures[slotIdx])
        }
        // No display fence was issued on early return. Drop these references
        // instead of recycling while previous GPU commands may still read them.
        defer {
            if liveSlots[slotIdx] == nil { retiredTextures[slotIdx].removeAll(keepingCapacity: true) }
        }
        sf_engine_bind_shared_buffers(engine, buffers.liveBinding(frameIndex: slotIdx))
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

        let drawable: CAMetalDrawable?
        let targetTexture: MTLTexture
        if projection {
            drawable = nil
            let size = layer.drawableSize
            guard (1...16384).contains(size.width), (1...16384).contains(size.height),
                  size.width * size.height <= 16_777_216 else { return false }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: layer.pixelFormat, width: Int(size.width), height: Int(size.height), mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = .renderTarget
            guard let texture = context.device.makeTexture(descriptor: descriptor) else { return false }
            targetTexture = texture
        } else {
            guard let surface = layer.nextDrawable() else { return true }
            drawable = surface
            targetTexture = surface.texture
        }
        guard let cmdBuffer = context.displayQueue.makeCommandBuffer() else {
            return true
        }

        let resolvedTheme = theme.resolvedColors(darkMode: isDarkAppearance, followSystemDark: followSystemDark)
        let desk = SFColorUtil.rgbaTuple(argb: resolvedTheme.desk)
        let page = SFColorUtil.rgbaTuple(argb: resolvedTheme.page)
        let rule = SFColorUtil.rgbaTuple(argb: resolvedTheme.rule)
        let invScale = 1 / req.camera_scale

        var cam = SFGpuCameraUniform(
            viewport_size: sf_float2_t(x: req.viewport_w, y: req.viewport_h),
            offset: sf_float2_t(x: req.camera_offset_x, y: req.camera_offset_y),
            scale: req.camera_scale,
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

        // Resolve PDF bounds once for the paper, PDF tiles and card scissor.
        if hasPDF {
            let size = pdfRasterizer.pageSize(at: Int(pageIndex))
            if size.width > 0, size.height > 0, size.height.isFinite, size.width.isFinite {
                cam.page_size.y = Float(min(10_000_000, 1190 * size.height / max(size.width, 1)))
            }
        }

        let pass = renderPassDescriptor
        pass.colorAttachments[0].texture = targetTexture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store

        let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: pass)
        pass.colorAttachments[0].texture = nil
        guard let enc = encoder else { return true }

        // 1. Paper backdrop + soft page shadow
        enc.setRenderPipelineState(context.paperBackdropPipeline)
        enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
        enc.setFragmentBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        // 2. Unified tile quad pipeline: PDF tiles + baked GPU Compute static ink tiles
        enc.setRenderPipelineState(context.tileQuadPipeline)
        enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
        enc.setFragmentSamplerState(context.linearSampler, index: 0)

        let minX = -req.camera_offset_x * invScale
        let minY = -req.camera_offset_y * invScale
        let maxX = minX + req.viewport_w * invScale
        let maxY = minY + req.viewport_h * invScale

        if hasPDF {
            let lod = max(-1, min(4, Int(output.target_lod)))
            let ext = CGFloat(SF_SHADER_TILE_SIZE_PX) / pow(2.0, CGFloat(lod))
            let pageHeight = CGFloat(cam.page_size.y)
            let left = max(0, CGFloat(minX)), top = max(0, CGFloat(minY))
            let right = min(1190, CGFloat(maxX)), bottom = min(pageHeight, CGFloat(maxY))
            if ext.isFinite && ext > 0 && left.isFinite && top.isFinite && right.isFinite && bottom.isFinite && right > left && bottom > top {
                let tx0 = Int(floor(left / ext))
                let ty0 = Int(floor(top / ext))
                let tx1 = Int(ceil(right / ext)) - 1
                let ty1 = min(Int(ceil(bottom / ext)) - 1, ty0 + 255)
                for ty in ty0...ty1 {
                    for tx in tx0...tx1 {
                        if let pdfTile = pdfRasterizer.displayTile(
                            pageIndex: Int(pageIndex), lodLevel: lod, tileX: tx, tileY: ty, onReady: onAsyncTileReady
                        ) {
                            var q = SFGpuDrawQuad(
                                world_rect: sf_float4_t(x: Float(CGFloat(tx) * ext), y: Float(CGFloat(ty) * ext), z: Float(ext), w: Float(ext)),
                                uv_rect: pdfTile.uv,
                                tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                                texture_id: 0,
                                kind: 0,
                                opacity: 1.0,
                                rotation_rad: 0
                            )
                            enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                            enc.setFragmentTexture(pdfTile.texture, index: 0)
                            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                        }
                    }
                }
            }
        }

        // 2b. Under-ink raster cards (.geogebra / .image) — above paper/PDF, below baked ink.
        let cardViewport = CGRect(x: CGFloat(minX), y: CGFloat(minY),
                                  width: CGFloat(maxX - minX), height: CGFloat(maxY - minY))
        if !underInkCards.isEmpty {
            let width = targetTexture.width, height = targetTexture.height
            if cam.canvas_mode != 0 {
                drawUnderInkCards(enc, cards: underInkCards, viewport: cardViewport, onReady: onAsyncTileReady)
            } else if let clip = Self.a4PageScissorRect(camera: cam, textureWidth: width, textureHeight: height) {
                enc.setScissorRect(clip)
                drawUnderInkCards(enc, cards: underInkCards, viewport: cardViewport, onReady: onAsyncTileReady)
                enc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: height))
            }
        }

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
            let full = MTLScissorRect(x: 0, y: 0, width: targetTexture.width, height: targetTexture.height)
            if let draws = sf_engine_live_draws(engine, &drawCount) {
                for i in 0..<Int(drawCount) {
                    let draw = draws[i]
                    guard Self.validLiveDraw(draw, vertexCount: output.live_vertex_count) else { continue }
                    if draw.world_extent > 0 {
                        let x = draw.world_origin.0, y = draw.world_origin.1
                        let left = Self.pixelEdge(x, scale: cam.scale, offset: cam.offset.x, viewport: cam.viewport_size.x, pixels: full.width)
                        let right = Self.pixelEdge(x + draw.world_extent, scale: cam.scale, offset: cam.offset.x, viewport: cam.viewport_size.x, pixels: full.width)
                        let top = Self.pixelEdge(y, scale: cam.scale, offset: cam.offset.y, viewport: cam.viewport_size.y, pixels: full.height)
                        let bottom = Self.pixelEdge(y + draw.world_extent, scale: cam.scale, offset: cam.offset.y, viewport: cam.viewport_size.y, pixels: full.height)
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
                let isDark = resolvedTheme.isDark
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
        let width = targetTexture.width
        let height = targetTexture.height
        let bytesPerRow = ((width * 4 + 255) / 256) * 256
        if asyncSnapshot != nil, projection || !layer.framebufferOnly,
           let buffer = context.device.makeBuffer(length: bytesPerRow * height, options: .storageModeShared),
           let blit = cmdBuffer.makeBlitCommandEncoder() {
            blit.copy(from: targetTexture, sourceSlice: 0, sourceLevel: 0,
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
        liveSlots[slotIdx] = cmdBuffer
        nextSlot = (slotIdx + 1) % liveSlots.count
        onBeforePresent?()
        if let drawable { cmdBuffer.present(drawable) }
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
        maxWaitSec: TimeInterval = 15.0,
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

            guard self.frameSemaphore.wait(timeout: .now()) == .success else {
                finish(nil)
                return
            }

            guard let cmdBuffer = self.context.displayQueue.makeCommandBuffer() else {
                self.frameSemaphore.signal()
                finish(nil)
                return
            }
            _ = self.bakeScheduler.commitReadyEpochIfNeeded(engine: engine)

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
                paper_style: UInt32(style.rawValue),
                paper_density_scale: densityScale,
                paper_opacity: opacity,
                canvas_mode: 0,
                _pad: sf_float2_t(x: 0, y: 0)
            )

            let pass = self.offscreenRenderPassDescriptor
            pass.colorAttachments[0].texture = targetTex
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(page.0), green: Double(page.1), blue: Double(page.2), alpha: 1.0)
            pass.colorAttachments[0].storeAction = .store

            let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: pass)
            pass.colorAttachments[0].texture = nil
            guard let enc = encoder else {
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

            // Assets were prepared asynchronously. Never invoke a blob provider from the encoder.
            guard self.drawUnderInkCards(enc, cards: pageUnderInkCards, viewport: CGRect(origin: .zero, size: pageSize), onReady: nil) else {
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
            cmdBuffer.addCompletedHandler { cb in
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
                if self.formulaBridge.textureEntry(for: item, effectiveScale: renderScale, exporting: true, onReady: {}) == nil {
                    waiting = true
                }
            }
            let pageViewport = CGRect(origin: .zero, size: pageSize)
            for card in pageUnderInkCards where Self.rotatedBounds(card.worldRect, CGFloat(card.rotationRadians)).intersects(pageViewport) {
                if self.underInkCardCache.requestEntry(for: card, onReady: {}) == nil {
                    if self.underInkCardCache.hasFailed(for: card) { finish(nil); return }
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
        // Match the PDF rasterizer's 1190-point page width. Clip empty canvas
        // before choosing a single grid shared by the wait and draw passes.
        var pdfRegion = CGRect.null
        if includePDF && self.hasPDF && self.pdfRasterizer.hasPage(at: Int(pageIndex)) {
            let size = self.pdfRasterizer.pageSize(at: Int(pageIndex))
            let height = 1190 * size.height / max(1, size.width)
            pdfRegion = safeRect.intersection(CGRect(x: 0, y: 0, width: 1190, height: height))
        }
        let pdfLOD = pdfRegion.height > 8 * CGFloat(SF_SHADER_TILE_SIZE_PX) ? -1 : 0
        let tileExtent = CGFloat(SF_SHADER_TILE_SIZE_PX) * (pdfLOD == -1 ? 2 : 1)
        func pdfTiles() -> (ClosedRange<Int>, ClosedRange<Int>)? {
            guard !pdfRegion.isEmpty else { return nil }
            let x = Int(floor(pdfRegion.minX / tileExtent))
            let y = Int(floor(pdfRegion.minY / tileExtent))
            let lastX = max(x, Int(ceil(pdfRegion.maxX / tileExtent)) - 1)
            let lastY = max(y, Int(ceil(pdfRegion.maxY / tileExtent)) - 1)
            return (x...lastX, y...lastY)
        }
        let grid = pdfTiles()
        if let (xs, ys) = grid, xs.count * ys.count > 128 { finish(nil); return }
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
            _ = self.bakeScheduler.commitReadyEpochIfNeeded(engine: engine)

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

            let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: pass)
            pass.colorAttachments[0].texture = nil
            guard let enc = encoder else {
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

            if let (xs, ys) = grid {
                let ext = tileExtent
                for ty in ys {
                    for tx in xs {
                        if let pdfTex = self.pdfRasterizer.requestTile(pageIndex: Int(pageIndex), lodLevel: pdfLOD, tileX: tx, tileY: ty, onReady: {}) {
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
            cmdBuffer.addCompletedHandler { cb in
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
                if let (xs, ys) = grid {
                    for y in ys {
                        for x in xs {
                            if self.pdfRasterizer.requestTile(pageIndex: Int(pageIndex), lodLevel: pdfLOD, tileX: x, tileY: y, onReady: {}) == nil {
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
    @discardableResult
    private func drawUnderInkCards(
        _ enc: MTLRenderCommandEncoder,
        cards: [SFUnderInkCard],
        viewport: CGRect,
        onReady: (() -> Void)?
    ) -> Bool {
        for card in cards where Self.rotatedBounds(card.worldRect, CGFloat(card.rotationRadians)).intersects(viewport) {
            guard let entry = underInkCardCache.requestEntry(for: card, onReady: onReady ?? {}) else {
                if onReady == nil { return false }
                continue
            }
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
        let tileCount = visibleTileScratch.withUnsafeMutableBufferPointer { buf in
            sf_engine_collect_visible_tiles(
                engine, pageIndex, SF_LAYER_STATIC_INK,
                minX, minY, maxX, maxY, targetLod,
                buf.baseAddress, UInt32(buf.count)
            )
        }
        return min(Int(tileCount), visibleTileScratch.count)
    }

    static func validCamera(_ size: CGSize, _ offset: CGPoint, _ zoom: CGFloat, _ density: CGFloat) -> Bool {
        let width = Float(size.width), height = Float(size.height)
        let scale = Float(zoom), content = Float(density)
        return width.isFinite && height.isFinite && width >= 1 && height >= 1
            && Float(offset.x).isFinite && Float(offset.y).isFinite
            && scale > 0.001 && content > 0 && (scale * content).isFinite
    }

    static func validLiveDraw(_ draw: SFGpuTileDescriptor, vertexCount: UInt32) -> Bool {
        let limit = min(vertexCount, UInt32(UnifiedBufferPool.maxLiveVertices))
        return draw.segment_count >= 3 && draw.segment_offset <= limit
            && draw.segment_count <= limit - draw.segment_offset
    }

    public static func a4PageScissorRect(camera cam: SFGpuCameraUniform, textureWidth w: Int, textureHeight h: Int) -> MTLScissorRect? {
        let viewport = cam.viewport_size
        guard cam.canvas_mode == 0, w > 0, h > 0, cam.scale > 0, cam.scale.isFinite,
              viewport.x > 0, viewport.y > 0, cam.offset.x.isFinite, cam.offset.y.isFinite,
              cam.page_size.x > 0, cam.page_size.y > 0 else { return nil }
        let left = pixelEdge(0, scale: cam.scale, offset: cam.offset.x, viewport: viewport.x, pixels: w)
        let right = pixelEdge(cam.page_size.x, scale: cam.scale, offset: cam.offset.x, viewport: viewport.x, pixels: w)
        let top = pixelEdge(0, scale: cam.scale, offset: cam.offset.y, viewport: viewport.y, pixels: h)
        let bottom = pixelEdge(cam.page_size.y, scale: cam.scale, offset: cam.offset.y, viewport: viewport.y, pixels: h)
        guard right > left, bottom > top else { return nil }
        return MTLScissorRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    // Use the same Float camera as tile_quad_vs and the actual drawable dimensions.
    // Both sides of a tile boundary must round to the same exclusive pixel edge.
    static func pixelEdge(_ world: Float, scale: Float, offset: Float, viewport: Float, pixels: Int) -> Int {
        // A sample exactly on the edge belongs to the tile on the right/bottom.
        let value = ceil((world * scale + offset) / viewport * Float(pixels) - 0.5)
        return value.isFinite ? Int(max(0, min(Float(pixels), value))) : 0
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
