import Foundation
import Metal
import CSampiFolioCore

/// Ring-buffered 16KB page-aligned `storageModeShared` unified memory pool.
/// - Double-buffered Layer A live vertex buffers (zero-copy active stroke, preview, laser).
/// - Quad-buffered Compute staging sets (`maxBatchTiles = 4`) so up to 4 dirty tiles
///   encode into a single async `MTLCommandBuffer` without CPU/GPU stalls.
public final class UnifiedBufferPool {
    public static let inFlightFrames = 2
    public static let maxBatchTiles = 4
    public static let maxLiveVertices = 16_384
    public static let maxComputeCubics = 32_768
    public static let maxComputeStyles = 4_096
    public static let maxFlatSegments = 131_072
    public static let maxSegsPerSubtile = 64

    public struct ComputeStage {
        public let cubicBuffer: MTLBuffer
        public let styleBuffer: MTLBuffer
        public let flatSegmentBuffer: MTLBuffer
        public let flatCountBuffer: MTLBuffer
        public let subtileCountsBuffer: MTLBuffer
        public let subtileIndicesBuffer: MTLBuffer

        public func resetCounters() {
            memset(flatCountBuffer.contents(), 0, 16)
            memset(subtileCountsBuffer.contents(), 0, subtileCountsBuffer.length)
        }
    }

    public let liveVertexBuffers: [MTLBuffer]
    public let computeStages: [ComputeStage]

    public var cubicBuffer: MTLBuffer { computeStages[0].cubicBuffer }
    public var styleBuffer: MTLBuffer { computeStages[0].styleBuffer }

    public init?(device: MTLDevice) {
        let liveBytes = Self.align16KB(Self.maxLiveVertices * MemoryLayout<SFLiveStrokeVertex>.stride)
        let cubicBytes = Self.align16KB(Self.maxComputeCubics * MemoryLayout<SFGpuCubicSegment>.stride)
        let styleBytes = Self.align16KB(Self.maxComputeStyles * MemoryLayout<SFGpuStyleRecord>.stride)
        let flatBytes = Self.align16KB(Self.maxFlatSegments * MemoryLayout<SFShaderFlatSegment>.stride)
        let subCountBytes = Self.align16KB(Int(SF_SHADER_SUBTILES_TOTAL) * MemoryLayout<UInt32>.stride)
        let subIdxBytes = Self.align16KB(Int(SF_SHADER_SUBTILES_TOTAL) * Self.maxSegsPerSubtile * MemoryLayout<UInt32>.stride)

        var live: [MTLBuffer] = []
        for _ in 0..<Self.inFlightFrames {
            guard let buf = device.makeBuffer(length: liveBytes, options: [.storageModeShared]) else {
                return nil
            }
            live.append(buf)
        }

        var stages: [ComputeStage] = []
        for _ in 0..<Self.maxBatchTiles {
            guard let cubic = device.makeBuffer(length: cubicBytes, options: [.storageModeShared]),
                  let style = device.makeBuffer(length: styleBytes, options: [.storageModeShared]),
                  let flat = device.makeBuffer(length: flatBytes, options: [.storageModePrivate]),
                  let flatCount = device.makeBuffer(length: 16, options: [.storageModeShared]),
                  let subCounts = device.makeBuffer(length: subCountBytes, options: [.storageModeShared]),
                  let subIdx = device.makeBuffer(length: subIdxBytes, options: [.storageModePrivate]) else {
                return nil
            }
            stages.append(ComputeStage(
                cubicBuffer: cubic,
                styleBuffer: style,
                flatSegmentBuffer: flat,
                flatCountBuffer: flatCount,
                subtileCountsBuffer: subCounts,
                subtileIndicesBuffer: subIdx
            ))
        }

        self.liveVertexBuffers = live
        self.computeStages = stages
    }

    public func makeRustBinding(frameIndex: Int, computeStageIndex: Int = 0) -> SFSharedBuffers {
        let liveBuf = liveVertexBuffers[frameIndex % Self.inFlightFrames]
        let stage = computeStages[computeStageIndex % Self.maxBatchTiles]
        return SFSharedBuffers(
            live_vertex_ptr: liveBuf.contents().assumingMemoryBound(to: SFLiveStrokeVertex.self),
            live_vertex_cap: UInt32(Self.maxLiveVertices),
            _pad0: 0,
            cubic_ptr: stage.cubicBuffer.contents().assumingMemoryBound(to: SFGpuCubicSegment.self),
            cubic_cap: UInt32(Self.maxComputeCubics),
            _pad1: 0,
            style_ptr: stage.styleBuffer.contents().assumingMemoryBound(to: SFGpuStyleRecord.self),
            style_cap: UInt32(Self.maxComputeStyles),
            _pad2: 0
        )
    }

    internal func resetComputeCounters(stageIndex: Int = 0) {
        computeStages[stageIndex % Self.maxBatchTiles].resetCounters()
    }

    private static func align16KB(_ n: Int) -> Int {
        let page = 16_384
        return (n + page - 1) & ~(page - 1)
    }
}
