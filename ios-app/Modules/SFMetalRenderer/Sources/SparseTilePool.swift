import Metal
import CSampiFolioCore

/// Unified 512×512 sparse tile texture pool backing BOTH `STATIC_INK` (Metal Compute)
/// and `PDF_BG` (`CGPDFPage` async rasterizer).
/// Uses `MTLHeap` on Apple Silicon hardware with graceful standalone texture fallback on Simulator.
public final class SparseTilePool {
    public let capacity: Int
    public let tileSize: Int = Int(SF_SHADER_TILE_SIZE_PX)
    private let device: MTLDevice
    private var heap: MTLHeap?
    private var textures: [MTLTexture?]

    public init(device: MTLDevice, capacity: Int = 256) {
        self.device = device
        self.capacity = max(32, capacity)
        self.textures = Array(repeating: nil, count: self.capacity)

        let texDesc = Self.makeTileDescriptor(size: tileSize)
        let sizeAlign = device.heapTextureSizeAndAlign(descriptor: texDesc)
        let stride = ((sizeAlign.size + sizeAlign.align - 1) / sizeAlign.align) * sizeAlign.align

        let heapDesc = MTLHeapDescriptor()
        heapDesc.storageMode = .private
        heapDesc.size = stride * min(self.capacity, 256)
        heapDesc.hazardTrackingMode = .tracked

        #if !targetEnvironment(simulator)
        self.heap = device.makeHeap(descriptor: heapDesc)
        #else
        self.heap = nil
        #endif
    }

    public func texture(forSlot slot: Int) -> MTLTexture? {
        guard slot >= 0 && slot < capacity else { return nil }
        if let existing = textures[slot] {
            return existing
        }
        let desc = Self.makeTileDescriptor(size: tileSize)
        let created: MTLTexture?
        if let heap = self.heap {
            created = heap.makeTexture(descriptor: desc) ?? device.makeTexture(descriptor: desc)
        } else {
            created = device.makeTexture(descriptor: desc)
        }
        textures[slot] = created
        return created
    }

    /// Creates a shared-storage RGBA8 texture for zero-copy CGPDFPage upload.
    public func sharedUploadTexture(forSlot slot: Int) -> MTLTexture? {
        guard slot >= 0 && slot < capacity else { return nil }
        if let existing = textures[slot], existing.storageMode == .shared {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: tileSize,
            height: tileSize,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        let tex = device.makeTexture(descriptor: desc)
        textures[slot] = tex
        return tex
    }

    public func releaseMemoryUnderPressure(keepCount: Int) {
        let keep = max(16, min(keepCount, capacity))
        for i in keep..<capacity {
            textures[i] = nil
        }
    }

    private static func makeTileDescriptor(size: Int) -> MTLTextureDescriptor {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: size,
            height: size,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        #if targetEnvironment(simulator)
        desc.storageMode = .shared
        #else
        desc.storageMode = .private
        #endif
        return desc
    }
}
