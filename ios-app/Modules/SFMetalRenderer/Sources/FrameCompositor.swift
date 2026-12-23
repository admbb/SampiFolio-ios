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

    private let frameSemaphore = DispatchSemaphore(value: UnifiedBufferPool.inFlightFrames)
    private var frameIndex = 0
    private var visibleTileScratch = [SFGpuTileDescriptor](repeating: SFGpuTileDescriptor(), count: 512)
    public var formulas: [SFFormulaItem] = []
    public var hasPDF = false
    public var paperStyle: SFPaperStyle = .grid
    public var paperDensityScale: Float = 1.0
    public var paperOpacity: Float = 1.0
    public var canvasMode: UInt32 = 0 // 0 = A4_PAGED, 1 = INFINITE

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
    }

    public func resetDocument() {
        bakeScheduler.invalidatePending()
        pdfRasterizer.closePDF()
        formulaBridge.clear()
        formulas.removeAll()
        hasPDF = false
    }

    public func clearCaches() {
        pdfRasterizer.clearCache()
        formulaBridge.clear()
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
        onAsyncTileReady: @escaping () -> Void,
        snapshot: ((MTLBuffer, Int, Int, Int) -> Void)? = nil
    ) -> Bool {
        // M7 fix: honor semaphore timeout instead of encoding past the triple-buffer limit.
        guard frameSemaphore.wait(timeout: .now() + .milliseconds(16)) == .success else {
            return true
        }
        let slotIdx = frameIndex % UnifiedBufferPool.inFlightFrames
        frameIndex &+= 1

        // Rebind active frame's triple-buffered live vertex pointer (zero copy).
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
        let output = sf_engine_step_frame(engine, req)

        if output.has_pending_bake != 0 {
            bakeScheduler.scheduleIfIdle(engine: engine, liveFrameIndex: slotIdx, onTileReady: onAsyncTileReady)
        }

        guard let drawable = layer.nextDrawable(),
              let cmdBuffer = context.displayQueue.makeCommandBuffer() else {
            frameSemaphore.signal()
            return false
        }

        cmdBuffer.addCompletedHandler { [weak self] _ in
            self?.frameSemaphore.signal()
        }

        let desk = SFColorUtil.rgbaTuple(argb: theme.deskARGB)
        let page = SFColorUtil.rgbaTuple(argb: theme.pageARGB)
        let rule = SFColorUtil.rgbaTuple(argb: theme.ruleARGB)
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

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store

        guard let enc = cmdBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            frameSemaphore.signal()
            return false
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
            let lod = max(-1, min(3, Int(output.target_lod)))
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
                                _pad: 0
                            )
                            enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                            enc.setFragmentTexture(pdfTex, index: 0)
                            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                        }
                    }
                }
            }
        }

        var tileCount = visibleTileScratch.withUnsafeMutableBufferPointer { buf in
            sf_engine_collect_visible_tiles(
                engine, pageIndex, SF_LAYER_STATIC_INK,
                minX, minY, maxX, maxY, output.target_lod,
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
                    minX, minY, maxX, maxY, output.target_lod,
                    buf.baseAddress, UInt32(buf.count)
                )
            }
        }
        for i in 0..<Int(tileCount) {
            let td = visibleTileScratch[i]
            guard let tex = tilePool.texture(forSlot: Int(td.slot_index)) else { continue }
            var q = SFGpuDrawQuad(
                world_rect: sf_float4_t(x: td.world_origin.0, y: td.world_origin.1, z: td.world_extent, w: td.world_extent),
                uv_rect: sf_float4_t(x: 0, y: 0, z: 1, w: 1),
                tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                texture_id: td.slot_index,
                kind: 0,
                opacity: 1.0,
                _pad: 0
            )
            enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        // 3. Formula cards rendered in the exact same Metal frame
        let effScale = cameraScale * contentScale
        let viewport = CGRect(x: CGFloat(minX), y: CGFloat(minY),
                              width: CGFloat(maxX - minX), height: CGFloat(maxY - minY))
        for item in formulas where item.worldRect.intersects(viewport) {
            guard let tex = formulaBridge.texture(for: item, effectiveScale: effScale, onReady: onAsyncTileReady) else { continue }
            var q = SFGpuDrawQuad(
                world_rect: sf_float4_t(x: Float(item.worldRect.origin.x), y: Float(item.worldRect.origin.y),
                                        z: Float(item.worldRect.width), w: Float(item.worldRect.height)),
                uv_rect: sf_float4_t(x: 0, y: 0, z: 1, w: 1),
                tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                texture_id: 0,
                kind: 1,
                opacity: 1.0,
                _pad: 0
            )
            enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        // 4. Layer A: real-time active stroke (zero-copy direct triangle strip)
        if output.live_vertex_count >= 3 {
            enc.setRenderPipelineState(context.liveStrokePipeline)
            enc.setVertexBuffer(buffers.liveVertexBuffers[slotIdx], offset: 0, index: 0)
            enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: Int(output.live_vertex_count))
        }

        // 5. Apple Pencil Hover reticle overlay
        if output.hover_visible != 0 {
            enc.setRenderPipelineState(context.hoverReticlePipeline)
            enc.setVertexBytes(&cam, length: MemoryLayout<SFGpuCameraUniform>.stride, index: 0)
            var ov = SFOverlayUniform(
                hover_world_pos: sf_float2_t(x: output.hover_x, y: output.hover_y),
                hover_radius: 10.0 * invScale,
                hover_altitude: output.hover_altitude,
                color: sf_float4_t(x: 0.2, y: 0.45, z: 0.98, w: 0.85)
            )
            enc.setVertexBytes(&ov, length: MemoryLayout<SFOverlayUniform>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        enc.endEncoding()
        var snapshotBuffer: MTLBuffer?
        let width = drawable.texture.width
        let height = drawable.texture.height
        let bytesPerRow = ((width * 4 + 255) / 256) * 256
        if snapshot != nil,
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
        cmdBuffer.present(drawable)
        cmdBuffer.commit()
        if let snapshot = snapshot, let buffer = snapshotBuffer {
            cmdBuffer.waitUntilCompleted()
            if cmdBuffer.status == .completed { snapshot(buffer, width, height, bytesPerRow) }
        }

        return output.active_stroke_in_flight != 0 || output.has_pending_bake != 0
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
        maxWaitSec: TimeInterval = 3.0,
        completion: @escaping (CGImage?) -> Void
    ) {
        assert(Thread.isMainThread, "renderOffscreenPageImageAsync must be called on the main thread")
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

        func finish(_ image: CGImage?) {
            DispatchQueue.main.async {
                completion(image)
            }
        }

        func encodeAndBlit(targetLod: Int32) {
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
            let prevMode = self.canvasMode
            defer {
                self.paperStyle = prevStyle
                self.paperOpacity = prevOpacity
                self.paperDensityScale = prevDensity
                self.formulas = prevFormulas
                self.canvasMode = prevMode
            }
            self.paperStyle = style
            self.paperOpacity = opacity
            self.paperDensityScale = densityScale
            self.formulas = pageFormulas
            self.canvasMode = 0

            guard self.frameSemaphore.wait(timeout: .now() + .milliseconds(250)) == .success else {
                finish(nil)
                return
            }
            let slotIdx = self.frameIndex % UnifiedBufferPool.inFlightFrames
            self.frameIndex &+= 1
            sf_engine_bind_shared_buffers(engine, self.buffers.makeRustBinding(frameIndex: slotIdx))

            guard let cmdBuffer = self.context.displayQueue.makeCommandBuffer() else {
                self.frameSemaphore.signal()
                finish(nil)
                return
            }

            let desk = SFColorUtil.rgbaTuple(argb: theme.deskARGB)
            let page = SFColorUtil.rgbaTuple(argb: theme.pageARGB)
            let rule = SFColorUtil.rgbaTuple(argb: theme.ruleARGB)
            let cameraScale = Float(renderScale)
            let invScale = Float(1.0 / max(renderScale, 0.001))
            var cam = SFGpuCameraUniform(
                viewport_size: sf_float2_t(x: Float(pageSize.width), y: Float(pageSize.height)),
                offset: sf_float2_t(x: 0, y: 0),
                scale: 1.0,
                inv_scale: invScale,
                content_scale: cameraScale,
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

            let pass = MTLRenderPassDescriptor()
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

            if self.hasPDF {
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
                                _pad: 0
                            )
                            enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                            enc.setFragmentTexture(pdfTex, index: 0)
                            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                        }
                    }
                }
            }

            let tileCount = self.visibleTileScratch.withUnsafeMutableBufferPointer { buf in
                sf_engine_collect_visible_tiles(
                    engine, pageIndex, SF_LAYER_STATIC_INK,
                    0, 0, Float(pageSize.width), Float(pageSize.height), targetLod,
                    buf.baseAddress, UInt32(buf.count)
                )
            }
            for i in 0..<Int(tileCount) {
                let td = self.visibleTileScratch[i]
                guard let tex = self.tilePool.texture(forSlot: Int(td.slot_index)) else { continue }
                var q = SFGpuDrawQuad(
                    world_rect: sf_float4_t(x: td.world_origin.0, y: td.world_origin.1, z: td.world_extent, w: td.world_extent),
                    uv_rect: sf_float4_t(x: 0, y: 0, z: 1, w: 1),
                    tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                    texture_id: td.slot_index,
                    kind: 0,
                    opacity: 1.0,
                    _pad: 0
                )
                enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                enc.setFragmentTexture(tex, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }

            // 3. Formulas
            for item in pageFormulas {
                guard let tex = self.formulaBridge.texture(for: item, effectiveScale: renderScale, onReady: nil) else { continue }
                var q = SFGpuDrawQuad(
                    world_rect: sf_float4_t(x: Float(item.worldRect.origin.x), y: Float(item.worldRect.origin.y),
                                            z: Float(item.worldRect.width), w: Float(item.worldRect.height)),
                    uv_rect: sf_float4_t(x: 0, y: 0, z: 1, w: 1),
                    tint: sf_float4_t(x: 1, y: 1, z: 1, w: 1),
                    texture_id: 0,
                    kind: 1,
                    opacity: 1.0,
                    _pad: 0
                )
                enc.setVertexBytes(&q, length: MemoryLayout<SFGpuDrawQuad>.stride, index: 1)
                enc.setFragmentTexture(tex, index: 0)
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

            cmdBuffer.addCompletedHandler { [weak self] cb in
                self?.frameSemaphore.signal()
                guard cb.status == .completed else {
                    finish(nil)
                    return
                }
                let data = Data(bytes: readBuffer.contents(), count: bytesPerRow * pxH) as CFData
                let cg = CGDataProvider(data: data).flatMap { provider in
                    CGImage(
                        width: pxW,
                        height: pxH,
                        bitsPerComponent: 8,
                        bitsPerPixel: 32,
                        bytesPerRow: bytesPerRow,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                        provider: provider,
                        decode: nil,
                        shouldInterpolate: false,
                        intent: .defaultIntent
                    )
                }
                finish(cg)
            }
            cmdBuffer.commit()
        }

        func waitForAssets(targetLod: Int32) {
            if Date() >= deadline {
                encodeAndBlit(targetLod: targetLod)
                return
            }
            var waiting = false
            if self.hasPDF {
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
            if waiting {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    waitForAssets(targetLod: targetLod)
                }
            } else {
                encodeAndBlit(targetLod: targetLod)
            }
        }

        func waitForBake() {
            let output = sf_engine_step_frame(engine, req)
            if output.has_pending_bake != 0 && Date() < deadline {
                var continued = false
                let resume = {
                    guard !continued else { return }
                    continued = true
                    waitForBake()
                }
                self.bakeScheduler.scheduleIfIdle(engine: engine, liveFrameIndex: 0) {
                    DispatchQueue.main.async(execute: resume)
                }
                // Fallback poll in case an earlier GPU batch was still in-flight when scheduleIfIdle was called.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: resume)
            } else {
                waitForAssets(targetLod: output.target_lod)
            }
        }

        waitForBake()
    }
}
