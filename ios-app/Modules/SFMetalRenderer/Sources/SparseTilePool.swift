import Metal
import CSampiFolioCore

/// Unified 512×512 sparse tile texture pool backing BOTH `STATIC_INK` (Metal Compute)
/// and `PDF_BG` (`CGPDFPage` async rasterizer).
///
/// Tiered allocation strategy (P3 fix):
/// - Hot slots `0..<hotHeapSlots` (~64MB) live inside a fixed private `MTLHeap` for fast
///   zero-churn allocation on Apple Silicon.
/// - Overflow slots `hotHeapSlots..<capacity` are standalone `MTLTexture`s so setting
///   them to `nil` on `didReceiveMemoryWarning` genuinely returns physical memory to iOS
///   Jetsam without corrupting live hot tiles (unlike `heap.setPurgeableState(.empty)`).
public final class SparseTilePool {
    public let capacity: Int
    public let hotHeapSlots: Int
    public let tileSize: Int = Int(SF_SHADER_TILE_SIZE_PX)
    private let device: MTLDevice
    private var heap: MTLHeap?
    private var textures: [MTLTexture?]

    public init(device: MTLDevice, capacity: Int = 256, hotHeapSlots: Int = 64) {
        self.device = device
        self.capacity = max(32, capacity)
        self.hotHeapSlots = max(16, min(hotHeapSlots, self.capacity))
        self.textures = Array(repeating: nil, count: self.capacity)

        let texDesc = Self.makeTileDescriptor(size: tileSize)
        let sizeAlign = device.heapTextureSizeAndAlign(descriptor: texDesc)
        let stride = ((sizeAlign.size + sizeAlign.align - 1) / sizeAlign.align) * sizeAlign.align

        let heapDesc = MTLHeapDescriptor()
        heapDesc.storageMode = .private
        heapDesc.size = stride * self.hotHeapSlots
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
        if slot < hotHeapSlots, let heap = self.heap {
            created = heap.makeTexture(descriptor: desc) ?? device.makeTexture(descriptor: desc)
        } else {
            // Overflow slots use standalone textures so iOS can truly reclaim them under pressure.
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

    /// Truly frees all standalone overflow textures (`hotHeapSlots..<capacity`) plus references past `keepCount`.
    public func releaseMemoryUnderPressure(keepCount: Int) {
        let keep = max(16, min(keepCount, hotHeapSlots))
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
