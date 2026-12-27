import Foundation
import Metal
import CSampiFolioCore

/// Ring-buffered 16KB page-aligned `storageModeShared` unified memory pool.
/// - Triple-buffered Layer A live vertex buffers (zero-copy active stroke, preview, laser).
/// - Quad-buffered Compute staging sets (`maxBatchTiles = 4`) so up to 4 dirty tiles
///   encode into a single async `MTLCommandBuffer` without CPU/GPU stalls.
public final class UnifiedBufferPool {
    public static let inFlightFrames = 3
    public static let maxBatchTiles = 4
    public static let maxLiveVertices = 16_384
    public static let maxComputeCubics = 8_192
    public static let maxComputeStyles = maxComputeCubics + 2
    public static let maxFlatSegments = 131_072
    static let denseLimit = 131_072

    public struct ComputeStage {
        public let cubicBuffer: MTLBuffer
        public let styleBuffer: MTLBuffer
        public let flatSegmentBuffer: MTLBuffer
        public let flatCountBuffer: MTLBuffer
        public let subtileCountsBuffer: MTLBuffer
        public let subtileIndicesBuffer: MTLBuffer

        func resetCounters(cubics: Int = UnifiedBufferPool.maxComputeCubics) {
            let words = (cubics + 31) / 32
            let bins = Int(SF_SHADER_SUBTILES_TOTAL)
            memset(subtileCountsBuffer.contents(), 0, bins * ((words + 31) / 32) * 4)
            memset(subtileIndicesBuffer.contents(), 0, bins * words * 4)
        }
    }

    public let liveVertexBuffers: [MTLBuffer]
    // Immutable alongside liveVertexBuffers. The display path only needs these
    // two fields and must not expose a compute stage still owned by the GPU.
    private let liveBindings: [SFSharedBuffers]
    public let computeStages: [ComputeStage]

    public var cubicBuffer: MTLBuffer { computeStages[0].cubicBuffer }
    public var styleBuffer: MTLBuffer { computeStages[0].styleBuffer }

    public init?(device: MTLDevice) {
        let liveBytes = Self.align16KB(Self.maxLiveVertices * MemoryLayout<SFLiveStrokeVertex>.stride)
        var live: [MTLBuffer] = []
        for _ in 0..<Self.inFlightFrames {
            guard let buf = device.makeBuffer(length: liveBytes, options: [.storageModeShared]) else {
                return nil
            }
            live.append(buf)
        }

        var stages: [ComputeStage] = []
        for _ in 0..<Self.maxBatchTiles {
            guard let stage = Self.makeStage(device: device, capacity: Self.maxComputeCubics) else { return nil }
            stages.append(stage)
        }

        self.liveVertexBuffers = live
        self.liveBindings = live.map { buffer in
            var binding = SFSharedBuffers()
            binding.live_vertex_ptr = buffer.contents().assumingMemoryBound(to: SFLiveStrokeVertex.self)
            binding.live_vertex_cap = UInt32(Self.maxLiveVertices)
            return binding
        }
        self.computeStages = stages
    }

    static func makeStage(device: MTLDevice, capacity: Int) -> ComputeStage? {
        guard capacity > 0, capacity <= denseLimit else { return nil }
        let bins = Int(SF_SHADER_SUBTILES_TOTAL)
        let words = (capacity + 31) / 32
        func buffer(_ length: Int, _ mode: MTLResourceOptions = .storageModeShared) -> MTLBuffer? {
            device.makeBuffer(length: align16KB(length), options: mode)
        }
        guard let cubics = buffer(capacity * MemoryLayout<SFGpuCubicSegment>.stride),
              let styles = buffer((capacity + 2) * MemoryLayout<SFGpuStyleRecord>.stride),
              let flat = buffer(capacity * 16 * MemoryLayout<SFShaderFlatSegment>.stride, .storageModePrivate),
              let counts = buffer(capacity * 4),
              let groups = buffer(bins * ((words + 31) / 32) * 4),
              let bits = buffer(bins * words * 4) else { return nil }
        return ComputeStage(cubicBuffer: cubics, styleBuffer: styles, flatSegmentBuffer: flat,
                            flatCountBuffer: counts, subtileCountsBuffer: groups, subtileIndicesBuffer: bits)
    }

    func liveBinding(frameIndex: Int) -> SFSharedBuffers {
        liveBindings[frameIndex]
    }

    func computeBinding(stage: ComputeStage) -> SFSharedBuffers {
        var binding = SFSharedBuffers()
        binding.cubic_ptr = stage.cubicBuffer.contents().assumingMemoryBound(to: SFGpuCubicSegment.self)
        binding.cubic_cap = UInt32(min(stage.cubicBuffer.length / MemoryLayout<SFGpuCubicSegment>.stride,
                                      stage.flatSegmentBuffer.length / (16 * MemoryLayout<SFShaderFlatSegment>.stride)))
        binding.style_ptr = stage.styleBuffer.contents().assumingMemoryBound(to: SFGpuStyleRecord.self)
        binding.style_cap = UInt32(stage.styleBuffer.length / MemoryLayout<SFGpuStyleRecord>.stride)
        return binding
    }

    public func makeRustBinding(frameIndex: Int, computeStageIndex: Int = 0, customStage: ComputeStage? = nil) -> SFSharedBuffers {
        let live = liveBinding(frameIndex: max(0, frameIndex) % Self.inFlightFrames)
        let stage = customStage ?? computeStages[max(0, computeStageIndex) % Self.maxBatchTiles]
        var binding = computeBinding(stage: stage)
        binding.live_vertex_ptr = live.live_vertex_ptr
        binding.live_vertex_cap = live.live_vertex_cap
        return binding
    }

    internal func resetComputeCounters(stageIndex: Int = 0) {
        computeStages[stageIndex % Self.maxBatchTiles].resetCounters()
    }

    private static func align16KB(_ n: Int) -> Int {
        let page = 16_384
        return (n + page - 1) & ~(page - 1)
    }
}
