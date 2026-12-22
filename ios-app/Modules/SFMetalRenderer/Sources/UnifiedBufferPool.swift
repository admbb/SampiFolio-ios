import Foundation
import Metal
import CSampiFolioCore

/// Triple-buffered 16KB page-aligned `storageModeShared` unified memory pool.
/// Rust writes `SFLiveStrokeVertex`, `SFGpuCubicSegment`, and `SFGpuStyleRecord`
/// directly into `buffer.contents()` with ZERO memcpy and ZERO ARC overhead.
public final class UnifiedBufferPool {
    public static let inFlightFrames = 3
    public static let maxLiveVertices = 16_384
    public static let maxComputeCubics = 32_768
    public static let maxComputeStyles = 4_096
    public static let maxFlatSegments = 131_072
    public static let maxSegsPerSubtile = 64

    public let liveVertexBuffers: [MTLBuffer]
    public let cubicBuffer: MTLBuffer
    public let styleBuffer: MTLBuffer
    public let flatSegmentBuffer: MTLBuffer
    public let flatCountBuffer: MTLBuffer
    public let subtileCountsBuffer: MTLBuffer
    public let subtileIndicesBuffer: MTLBuffer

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
        guard let cubic = device.makeBuffer(length: cubicBytes, options: [.storageModeShared]),
              let style = device.makeBuffer(length: styleBytes, options: [.storageModeShared]),
              let flat = device.makeBuffer(length: flatBytes, options: [.storageModePrivate]),
              let flatCount = device.makeBuffer(length: 16, options: [.storageModeShared]),
              let subCounts = device.makeBuffer(length: subCountBytes, options: [.storageModeShared]),
              let subIdx = device.makeBuffer(length: subIdxBytes, options: [.storageModePrivate]) else {
            return nil
        }

        self.liveVertexBuffers = live
        self.cubicBuffer = cubic
        self.styleBuffer = style
        self.flatSegmentBuffer = flat
        self.flatCountBuffer = flatCount
        self.subtileCountsBuffer = subCounts
        self.subtileIndicesBuffer = subIdx
    }

    public func makeRustBinding(frameIndex: Int) -> SFSharedBuffers {
        let liveBuf = liveVertexBuffers[frameIndex % Self.inFlightFrames]
        return SFSharedBuffers(
            live_vertex_ptr: liveBuf.contents().assumingMemoryBound(to: SFLiveStrokeVertex.self),
            live_vertex_cap: UInt32(Self.maxLiveVertices),
            _pad0: 0,
            cubic_ptr: cubicBuffer.contents().assumingMemoryBound(to: SFGpuCubicSegment.self),
            cubic_cap: UInt32(Self.maxComputeCubics),
            _pad1: 0,
            style_ptr: styleBuffer.contents().assumingMemoryBound(to: SFGpuStyleRecord.self),
            style_cap: UInt32(Self.maxComputeStyles),
            _pad2: 0
        )
    }

    public func resetComputeCounters() {
        memset(flatCountBuffer.contents(), 0, 16)
        memset(subtileCountsBuffer.contents(), 0, subtileCountsBuffer.length)
    }

    private static func align16KB(_ n: Int) -> Int {
        let page = 16_384
        return (n + page - 1) & ~(page - 1)
    }
}
