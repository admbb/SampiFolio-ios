import Foundation
import Metal
import CSampiFolioCore

/// Compute writes only to staging textures. At the next owner-thread frame,
/// publish completed tiles whose slot and content version are still current.
public final class ComputeBakeScheduler {
    private let context: MetalContext
    private let buffers: UnifiedBufferPool
    private let tilePool: SparseTilePool
    private var retryAfter: CFTimeInterval = 0
    private var inFlight = false
    private var isInvalidated = false
    private var generation: UInt64 = 0
    private var readyToCommitTiles: [StagedTile] = []
    private var retryTiles: [StagedTile] = []
    private let lock = NSLock()

    private struct StagedTile {
        let pageIndex: UInt32
        let lod: Int32
        let tx: Int32
        let ty: Int32
        let slotIndex: UInt32
        let expectedGeneration: UInt64
        let stagingTexture: MTLTexture
    }

    public init(context: MetalContext, buffers: UnifiedBufferPool, tilePool: SparseTilePool) {
        self.context = context
        self.buffers = buffers
        self.tilePool = tilePool
    }

    public var hasPendingAtomicCommit: Bool {
        lock.lock()
        let hasReady = !readyToCommitTiles.isEmpty || !retryTiles.isEmpty || inFlight
        lock.unlock()
        return hasReady
    }

    /// Marks the scheduler torn down so late GPU completion handlers never touch a destroyed engine.
    public func invalidate() {
        lock.lock()
        isInvalidated = true
        retryTiles.removeAll()
        readyToCommitTiles.removeAll()
        lock.unlock()
    }

    public func invalidatePending() {
        lock.lock()
        generation &+= 1
        retryTiles.append(contentsOf: readyToCommitTiles)
        readyToCommitTiles.removeAll()
        lock.unlock()
    }

    /// Atomically commits a completed `bakeEpoch` on the Main Thread BEFORE `sf_engine_step_frame`.
    /// Returns displaced previous textures so the caller recycles them after the next `displayQueue`
    /// command buffer completes (zero GPU read/write race).
    @discardableResult
    public func commitReadyEpochIfNeeded(engine: OpaquePointer) -> [MTLTexture] {
        lock.lock()
        guard !isInvalidated else { lock.unlock(); return [] }
        let tiles = readyToCommitTiles
        let retries = retryTiles
        readyToCommitTiles.removeAll()
        retryTiles.removeAll()
        lock.unlock()

        func current(_ tile: StagedTile) -> Bool {
            var slot: UInt32 = 0
            let version = sf_engine_tile_generation(engine, tile.pageIndex, SF_LAYER_STATIC_INK, tile.lod, tile.tx, tile.ty, &slot)
            return version != 0 && version == tile.expectedGeneration && slot == tile.slotIndex
        }
        for t in retries {
            if current(t) { sf_engine_requeue_bake(engine, t.pageIndex, t.lod, t.tx, t.ty) }
            tilePool.recycleStagingTexture(t.stagingTexture)
        }
        var displaced: [MTLTexture] = []
        for t in tiles {
            let complete = current(t)
            guard Int(t.slotIndex) < tilePool.capacity else {
                tilePool.recycleStagingTexture(t.stagingTexture)
                sf_engine_requeue_bake(engine, t.pageIndex, t.lod, t.tx, t.ty)
                continue
            }
            guard complete || sf_engine_commit_tile_partial(engine, t.pageIndex, t.lod, t.tx, t.ty, t.slotIndex, t.expectedGeneration) else {
                tilePool.recycleStagingTexture(t.stagingTexture)
                continue
            }
            if let old = tilePool.swapTexture(t.stagingTexture, intoSlot: Int(t.slotIndex)) {
                displaced.append(old)
            }
            if complete { sf_engine_mark_tile_ready(engine, t.pageIndex, SF_LAYER_STATIC_INK, t.lod, t.tx, t.ty) }
        }
        return displaced
    }

    /// Attempts to batch up to `maxTiles` dirty tiles (capped at `UnifiedBufferPool.maxBatchTiles`)
    /// into a single async Metal Compute command buffer writing exclusively to offscreen Staging Slots.
    public func scheduleIfIdle(
        engine: OpaquePointer,
        liveFrameIndex: Int,
        maxTiles: Int = UnifiedBufferPool.maxBatchTiles,
        onTileReady: @escaping () -> Void
    ) {
        lock.lock()
        guard !inFlight, !isInvalidated, CFAbsoluteTimeGetCurrent() >= retryAfter else {
            lock.unlock()
            return
        }
        // Hold off starting a new epoch while a completed one awaits pre-render atomic commit.
        if !readyToCommitTiles.isEmpty {
            lock.unlock()
            onTileReady()
            return
        }
        inFlight = true
        let batchGeneration = generation
        lock.unlock()

        var encodedTiles: [StagedTile] = []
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
            var stage = buffers.computeStages[stageIdx]
            var capacity = UnifiedBufferPool.maxComputeCubics
            func prepare() -> SFBakeBatchOutput {
                sf_engine_bind_shared_buffers(engine, buffers.makeRustBinding(frameIndex: liveFrameIndex, customStage: stage))
                defer { sf_engine_bind_shared_buffers(engine, SFSharedBuffers()) }
                return sf_engine_prepare_next_bake(engine)
            }
            var batch = prepare()
            guard batch.has_work != 0 else { break }
            while batch.truncated_cubics > 0 && capacity < UnifiedBufferPool.denseLimit {
                capacity *= 2
                guard let larger = UnifiedBufferPool.makeStage(device: context.device, capacity: capacity) else { break }
                stage = larger
                batch = prepare()
            }
            guard batch.truncated_cubics == 0 else {
                sf_engine_requeue_bake(engine, batch.page_index, batch.lod_level, batch.tile_x, batch.tile_y)
                retryAfter = CFAbsoluteTimeGetCurrent() + 0.5
                break
            }
            guard let stagingTexture = tilePool.acquireStagingTexture() else {
                #if DEBUG
                print("[ComputeBakeScheduler] WARNING: acquireStagingTexture() returned nil; requeueing tile and trimming pool.")
                #endif
                sf_engine_requeue_bake(engine, batch.page_index, batch.lod_level, batch.tile_x, batch.tile_y)
                tilePool.releaseStagingCache()
                break
            }
            var slotCheck: UInt32 = batch.slot_index
            let expectedGen = sf_engine_tile_generation(
                engine,
                batch.page_index,
                SF_LAYER_STATIC_INK,
                batch.lod_level,
                batch.tile_x,
                batch.tile_y,
                &slotCheck
            )

            stage.resetCounters(cubics: Int(batch.cubic_count))

            var cfg = SFGpuComputeConfig(
                tile_world_origin: sf_float2_t(x: batch.tile_world_origin.0, y: batch.tile_world_origin.1),
                tile_world_extent: batch.tile_world_extent,
                lod_scale: batch.lod_scale,
                cubic_count: batch.cubic_count,
                max_flat_segments: UInt32(capacity * 16),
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
                width: max(1, Int(batch.cubic_count) * 16),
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
            encoder.setTexture(stagingTexture, index: 0)

            let tgFine = MTLSize(width: Int(SF_SHADER_SUBTILE_SIZE_PX), height: Int(SF_SHADER_SUBTILE_SIZE_PX), depth: 1)
            let gridFine = MTLSize(width: Int(SF_SHADER_TILE_SIZE_PX), height: Int(SF_SHADER_TILE_SIZE_PX), depth: 1)
            encoder.dispatchThreads(gridFine, threadsPerThreadgroup: tgFine)

            encodedTiles.append(StagedTile(
                pageIndex: batch.page_index,
                lod: batch.lod_level,
                tx: batch.tile_x,
                ty: batch.tile_y,
                slotIndex: slotCheck,
                expectedGeneration: expectedGen,
                stagingTexture: stagingTexture
            ))
            if capacity > UnifiedBufferPool.maxComputeCubics { break }
        }

        encoder.endEncoding()
        // Restore live frame binding on stage 0.


        guard !encodedTiles.isEmpty else {
            lock.lock()
            inFlight = false
            lock.unlock()
            return
        }

        // Never capture an engine pointer across a GPU callback. The next owner-thread
        // render validates each content token before applying completion or retry.
        let submitted = encodedTiles
        cmdBuffer.addCompletedHandler { [weak self] command in
            let success = command.status == .completed
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.inFlight = false
                let invalid = self.isInvalidated
                if !invalid {
                    if success && self.generation == batchGeneration {
                        self.readyToCommitTiles.append(contentsOf: submitted)
                    } else {
                        self.retryTiles.append(contentsOf: submitted)
                    }
                }
                self.lock.unlock()
                if !invalid { onTileReady() }
            }
        }
        cmdBuffer.commit()
    }
}
