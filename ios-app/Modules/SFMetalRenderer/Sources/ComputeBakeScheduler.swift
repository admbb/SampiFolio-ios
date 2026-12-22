import Metal
import CSampiFolioCore

/// Dispatches the Vello-inspired 3-stage Metal 3 Compute vector pipeline
/// (`path_flatten_cs` -> `tile_binning_cs` -> `fine_raster_aa_cs`) on the
/// dedicated async compute queue, never stalling the 120Hz display queue.
public final class ComputeBakeScheduler {
    private let context: MetalContext
    private let buffers: UnifiedBufferPool
    private let tilePool: SparseTilePool
    private var inFlight = false
    private let lock = NSLock()

    public init(context: MetalContext, buffers: UnifiedBufferPool, tilePool: SparseTilePool) {
        self.context = context
        self.buffers = buffers
        self.tilePool = tilePool
    }

    /// Attempts to kick off one dirty tile bake if the compute queue is idle.
    public func scheduleIfIdle(
        engine: OpaquePointer,
        onTileReady: @escaping () -> Void
    ) {
        lock.lock()
        guard !inFlight else {
            lock.unlock()
            return
        }
        let batch = sf_engine_prepare_next_bake(engine)
        guard batch.has_work != 0,
              let targetTexture = tilePool.texture(forSlot: Int(batch.slot_index)),
              let cmdBuffer = context.computeBakeQueue.makeCommandBuffer(),
              let encoder = cmdBuffer.makeComputeCommandEncoder() else {
            lock.unlock()
            return
        }
        inFlight = true
        lock.unlock()

        buffers.resetComputeCounters()

        var cfg = SFGpuComputeConfig(
            tile_world_origin: sf_float2_t(x: batch.tile_world_origin.0, y: batch.tile_world_origin.1),
            tile_world_extent: batch.tile_world_extent,
            lod_scale: batch.lod_scale,
            cubic_count: batch.cubic_count,
            max_flat_segments: UInt32(UnifiedBufferPool.maxFlatSegments),
            tile_size_px: UInt32(SF_SHADER_TILE_SIZE_PX),
            flatten_tolerance_px: 0.25,
            paper_color: sf_float4_t(x: batch.page_color.0, y: batch.page_color.1, z: batch.page_color.2, w: batch.page_color.3),
            rule_color: sf_float4_t(x: batch.rule_color.0, y: batch.rule_color.1, z: batch.rule_color.2, w: batch.rule_color.3)
        )

        // Stage 1: Adaptive cubic Bézier flattening into local tile-pixel space.
        if batch.cubic_count > 0 {
            encoder.setComputePipelineState(context.pathFlattenPipeline)
            encoder.setBuffer(buffers.cubicBuffer, offset: 0, index: 0)
            encoder.setBuffer(buffers.flatSegmentBuffer, offset: 0, index: 1)
            encoder.setBuffer(buffers.flatCountBuffer, offset: 0, index: 2)
            encoder.setBytes(&cfg, length: MemoryLayout<SFGpuComputeConfig>.stride, index: 3)

            let tg = MTLSize(width: 64, height: 1, depth: 1)
            let grid = MTLSize(width: Int(batch.cubic_count), height: 1, depth: 1)
            encoder.dispatchThreads(grid, threadsPerThreadgroup: tg)
        }

        // Stage 2: Sub-tile binning (32x32 grid of 16x16 pixel subtiles).
        encoder.memoryBarrier(scope: .buffers)
        encoder.setComputePipelineState(context.tileBinningPipeline)
        encoder.setBuffer(buffers.flatSegmentBuffer, offset: 0, index: 0)
        encoder.setBuffer(buffers.flatCountBuffer, offset: 0, index: 1)
        encoder.setBuffer(buffers.subtileCountsBuffer, offset: 0, index: 2)
        encoder.setBuffer(buffers.subtileIndicesBuffer, offset: 0, index: 3)
        encoder.setBytes(&cfg, length: MemoryLayout<SFGpuComputeConfig>.stride, index: 4)
        let binGrid = MTLSize(width: max(1, Int(batch.cubic_count) * 4), height: 1, depth: 1)
        encoder.dispatchThreads(binGrid, threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))

        // Stage 3: Fine analytical coverage AA rasterization into the 512x512 tile texture.
        encoder.memoryBarrier(scope: .buffers)
        encoder.setComputePipelineState(context.fineRasterAAPipeline)
        encoder.setBuffer(buffers.flatSegmentBuffer, offset: 0, index: 0)
        encoder.setBuffer(buffers.styleBuffer, offset: 0, index: 1)
        encoder.setBuffer(buffers.subtileCountsBuffer, offset: 0, index: 2)
        encoder.setBuffer(buffers.subtileIndicesBuffer, offset: 0, index: 3)
        encoder.setBytes(&cfg, length: MemoryLayout<SFGpuComputeConfig>.stride, index: 4)
        encoder.setTexture(targetTexture, index: 0)

        let tgFine = MTLSize(width: Int(SF_SHADER_SUBTILE_SIZE_PX), height: Int(SF_SHADER_SUBTILE_SIZE_PX), depth: 1)
        let gridFine = MTLSize(width: Int(SF_SHADER_TILE_SIZE_PX), height: Int(SF_SHADER_TILE_SIZE_PX), depth: 1)
        encoder.dispatchThreads(gridFine, threadsPerThreadgroup: tgFine)
        encoder.endEncoding()

        let pageIdx = batch.page_index
        let lod = batch.lod_level
        let tx = batch.tile_x
        let ty = batch.tile_y

        cmdBuffer.addCompletedHandler { [weak self] _ in
            sf_engine_mark_tile_ready(engine, pageIdx, SF_LAYER_STATIC_INK, lod, tx, ty)
            if let self = self {
                self.lock.lock()
                self.inFlight = false
                self.lock.unlock()
            }
            onTileReady()
        }
        cmdBuffer.commit()
    }
}
