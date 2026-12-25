import Metal
import CSampiFolioCore

/// 512×512 sparse texture pool for Rust-owned static ink slots.
/// PDF uploads allocate independent textures and never occupy these slots.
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
    private let lock = NSLock()
    private var textures: [MTLTexture?]
    private var stagingFreeList: [MTLTexture] = []
    private let stagingCapacity = 16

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
        lock.lock()
        if let existing = textures[slot] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let desc = Self.makeTileDescriptor(size: tileSize)
        let created: MTLTexture?
        if slot < hotHeapSlots, let heap = self.heap {
            created = heap.makeTexture(descriptor: desc) ?? device.makeTexture(descriptor: desc)
        } else {
            // Overflow slots use standalone textures so iOS can truly reclaim them under pressure.
            created = device.makeTexture(descriptor: desc)
        }

        lock.lock()
        if let existing = textures[slot] {
            lock.unlock()
            return existing
        }
        textures[slot] = created
        lock.unlock()
        return created
    }

    /// PDF textures are separate from the Rust-owned static ink slots.
    public func makePDFTexture(descriptor: MTLTextureDescriptor) -> MTLTexture? {
        device.makeTexture(descriptor: descriptor)
    }

    /// Acquires a standalone offscreen staging texture for atomic `bakeEpoch` tile swaps.
    /// Does not modify `textures[0..<capacity]` or `allocatedSlotCount`.
    public func acquireStagingTexture() -> MTLTexture? {
        lock.lock()
        if let reused = stagingFreeList.popLast() {
            lock.unlock()
            return reused
        }
        lock.unlock()
        return device.makeTexture(descriptor: Self.makeTileDescriptor(size: tileSize))
    }

    /// Returns a staging or displaced tile texture to the staging pool after GPU reads complete.
    public func recycleStagingTexture(_ texture: MTLTexture) {
        var drop: MTLTexture?
        lock.lock()
        if texture.heap == nil && stagingFreeList.count < stagingCapacity {
            stagingFreeList.append(texture)
        } else {
            drop = texture
        }
        lock.unlock()
        _ = drop
    }

    /// Atomically swaps `staged` into the visible slot table and returns the displaced texture
    /// so the caller can retire/recycle it after the next `displayQueue` command buffer completes.
    public func swapTexture(_ staged: MTLTexture, intoSlot slot: Int) -> MTLTexture? {
        guard slot >= 0 && slot < capacity else { return staged }
        lock.lock()
        let previous = textures[slot]
        textures[slot] = staged
        lock.unlock()
        return previous
    }

    /// Current count of allocated 512×512 Metal tile textures (for Performance HUD).
    public var allocatedSlotCount: Int {
        lock.lock()
        defer { lock.unlock() }
        var count = 0
        for tex in textures where tex != nil { count += 1 }
        return count
    }

    /// Truly frees all standalone overflow textures (`hotHeapSlots..<capacity`) plus references past `keepCount`.
    public func releaseMemoryUnderPressure(keepCount: Int) {
        let keep = max(16, min(keepCount, hotHeapSlots))
        var dropped: [MTLTexture] = []
        lock.lock()
        for i in keep..<capacity {
            if let tex = textures[i] {
                dropped.append(tex)
                textures[i] = nil
            }
        }
        dropped.append(contentsOf: stagingFreeList)
        stagingFreeList.removeAll(keepingCapacity: false)
        lock.unlock()
        // Release Metal texture references outside the lock.
        dropped.removeAll()
    }

    public func trim() {
        releaseMemoryUnderPressure(keepCount: hotHeapSlots)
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
