import Foundation
import Metal
import CSampiFolioCore

/// Dispatches the Vello-inspired 3-stage Metal 3 Compute vector pipeline
/// (`path_flatten_cs` -> `tile_binning_cs` -> `fine_raster_aa_cs`) on the
/// dedicated async compute queue, batching up to `UnifiedBufferPool.maxBatchTiles` (4)
/// dirty tiles into ONE `MTLCommandBuffer`.
///
/// Concurrency guarantee (C2 fix):
/// - GPU compute work executes asynchronously on `computeBakeQueue`.
/// - `sf_engine_mark_tile_ready` is ALWAYS marshaled back to `DispatchQueue.main.async`
///   so `SFEngine::tile_manager` is accessed exclusively on the Main Thread alongside
///   `sf_engine_step_frame`, eliminating cross-thread HashMap data races and teardown UAF.
public final class ComputeBakeScheduler {
    private let context: MetalContext
    private let buffers: UnifiedBufferPool
    private let tilePool: SparseTilePool
    private var inFlight = false
    private var isInvalidated = false
    private var generation: UInt64 = 0
    private let lock = NSLock()

    private struct QueuedTile {
        let pageIndex: UInt32
        let lod: Int32
        let tx: Int32
        let ty: Int32
    }

    public init(context: MetalContext, buffers: UnifiedBufferPool, tilePool: SparseTilePool) {
        self.context = context
        self.buffers = buffers
        self.tilePool = tilePool
    }

    /// Marks the scheduler torn down so late GPU completion handlers never touch a destroyed engine.
    public func invalidate() {
        lock.lock()
        isInvalidated = true
        lock.unlock()
    }

    public func invalidatePending() {
        lock.lock()
        generation &+= 1
        lock.unlock()
    }

    /// Attempts to batch up to `maxTiles` dirty tiles (capped at `UnifiedBufferPool.maxBatchTiles`)
    /// into a single async Metal Compute command buffer, with a 2.0 ms CPU encoding budget.
    public func scheduleIfIdle(
        engine: OpaquePointer,
        liveFrameIndex: Int,
        maxTiles: Int = UnifiedBufferPool.maxBatchTiles,
        onTileReady: @escaping () -> Void
    ) {
        lock.lock()
        guard !inFlight, !isInvalidated else {
            lock.unlock()
            return
        }
        inFlight = true
        let batchGeneration = generation
        lock.unlock()

        var encodedTiles: [QueuedTile] = []
        guard let cmdBuffer = context.computeBakeQueue.makeCommandBuffer(),
              let encoder = cmdBuffer.makeComputeCommandEncoder() else {
            lock.lock()
            inFlight = false
            lock.unlock()
            return
        }

        let tileLimit = max(1, min(maxTiles, UnifiedBufferPool.maxBatchTiles))
        let encodeStart = CFAbsoluteTimeGetCurrent()
        for stageIdx in 0..<tileLimit {
            if stageIdx > 0 && (CFAbsoluteTimeGetCurrent() - encodeStart) > 0.002 {
                break
            }
            sf_engine_bind_shared_buffers(
                engine,
                buffers.makeRustBinding(frameIndex: liveFrameIndex, computeStageIndex: stageIdx)
            )
            let batch = sf_engine_prepare_next_bake(engine)
            guard batch.has_work != 0 else {
                break
            }
            guard let targetTexture = tilePool.texture(forSlot: Int(batch.slot_index)) else {
                #if DEBUG
                print("[ComputeBakeScheduler] WARNING: tilePool.texture(forSlot: \(batch.slot_index)) returned nil; requeueing tile and trimming pool.")
                #endif
                sf_engine_requeue_bake(engine, batch.page_index, batch.lod_level, batch.tile_x, batch.tile_y)
                tilePool.trim()
                break
            }

            let stage = buffers.computeStages[stageIdx]
            stage.resetCounters()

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

            if batch.cubic_count > 0 {
                encoder.setComputePipelineState(context.pathFlattenPipeline)
                encoder.setBuffer(stage.cubicBuffer, offset: 0, index: 0)
                encoder.setBuffer(stage.flatSegmentBuffer, offset: 0, index: 1)
                encoder.setBuffer(stage.flatCountBuffer, offset: 0, index: 2)
                encoder.setBytes(&cfg, length: MemoryLayout<SFGpuComputeConfig>.stride, index: 3)
                let tg = MTLSize(width: 64, height: 1, depth: 1)
                let grid = MTLSize(width: Int(batch.cubic_count), height: 1, depth: 1)
                encoder.dispatchThreads(grid, threadsPerThreadgroup: tg)
            }

            encoder.memoryBarrier(scope: .buffers)
            encoder.setComputePipelineState(context.tileBinningPipeline)
            encoder.setBuffer(stage.flatSegmentBuffer, offset: 0, index: 0)
            encoder.setBuffer(stage.flatCountBuffer, offset: 0, index: 1)
            encoder.setBuffer(stage.subtileCountsBuffer, offset: 0, index: 2)
            encoder.setBuffer(stage.subtileIndicesBuffer, offset: 0, index: 3)
            encoder.setBytes(&cfg, length: MemoryLayout<SFGpuComputeConfig>.stride, index: 4)
            let binGrid = MTLSize(
                width: min(UnifiedBufferPool.maxFlatSegments, max(1, Int(batch.cubic_count) * 16)),
                height: 1,
                depth: 1
            )
            encoder.dispatchThreads(binGrid, threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))

            encoder.memoryBarrier(scope: .buffers)
            encoder.setComputePipelineState(context.fineRasterAAPipeline)
            encoder.setBuffer(stage.flatSegmentBuffer, offset: 0, index: 0)
            encoder.setBuffer(stage.styleBuffer, offset: 0, index: 1)
            encoder.setBuffer(stage.subtileCountsBuffer, offset: 0, index: 2)
            encoder.setBuffer(stage.subtileIndicesBuffer, offset: 0, index: 3)
            encoder.setBytes(&cfg, length: MemoryLayout<SFGpuComputeConfig>.stride, index: 4)
            encoder.setBuffer(stage.flatCountBuffer, offset: 0, index: 5)
            encoder.setTexture(targetTexture, index: 0)

            let tgFine = MTLSize(width: Int(SF_SHADER_SUBTILE_SIZE_PX), height: Int(SF_SHADER_SUBTILE_SIZE_PX), depth: 1)
            let gridFine = MTLSize(width: Int(SF_SHADER_TILE_SIZE_PX), height: Int(SF_SHADER_TILE_SIZE_PX), depth: 1)
            encoder.dispatchThreads(gridFine, threadsPerThreadgroup: tgFine)

            encodedTiles.append(QueuedTile(
                pageIndex: batch.page_index,
                lod: batch.lod_level,
                tx: batch.tile_x,
                ty: batch.tile_y
            ))
        }

        encoder.endEncoding()
        // Restore live frame binding on stage 0.
        sf_engine_bind_shared_buffers(engine, buffers.makeRustBinding(frameIndex: liveFrameIndex, computeStageIndex: 0))

        guard !encodedTiles.isEmpty else {
            lock.lock()
            inFlight = false
            lock.unlock()
            return
        }

        cmdBuffer.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.lock.lock()
                let invalidated = self.isInvalidated
                let generationChanged = self.generation != batchGeneration
                self.inFlight = false
                self.lock.unlock()
                // Never touch engine or invoke callbacks after teardown invalidation.
                guard !invalidated else { return }
                guard !generationChanged else { onTileReady(); return }
                for t in encodedTiles {
                    sf_engine_mark_tile_ready(engine, t.pageIndex, SF_LAYER_STATIC_INK, t.lod, t.tx, t.ty)
                }
                onTileReady()
            }
        }
        cmdBuffer.commit()
    }
}
