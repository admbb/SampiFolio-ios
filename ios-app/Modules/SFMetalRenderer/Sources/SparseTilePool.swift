import Foundation
import Metal
import CSampiFolioCore

/// Standalone caches support concurrent clients. A compositor publishes results
/// only on its engine's owner thread, so reading resident textures needs no mutex.
enum RendererCacheAccess {
    case ownerThread
    case concurrent(NSLock)

    @inline(__always)
    func enter() {
        switch self {
        case .ownerThread: precondition(Thread.isMainThread)
        case .concurrent(let mutex): mutex.lock()
        }
    }

    @inline(__always)
    func leave() {
        if case .concurrent(let mutex) = self { mutex.unlock() }
    }
}

/// 512×512 sparse texture pool for Rust-owned static ink slots.
/// PDF uploads allocate independent textures and never occupy these slots.
///
/// Staging textures use the private heap first. Physical textures change slots
/// when a bake completes, so only the Rust directory decides which slots can go.
public final class SparseTilePool {
    public let capacity: Int
    public let hotHeapSlots: Int
    public let tileSize: Int = Int(SF_SHADER_TILE_SIZE_PX)
    private let device: MTLDevice
    private var heap: MTLHeap?
    private let access: RendererCacheAccess
    private var textures: [MTLTexture?]
    private var stagingFreeList: [MTLTexture] = []
    private let stagingCapacity = 16

    public convenience init(device: MTLDevice, capacity: Int = 256, hotHeapSlots: Int = 64) {
        self.init(device: device, capacity: capacity, hotHeapSlots: hotHeapSlots, access: .concurrent(NSLock()))
    }

    init(device: MTLDevice, capacity: Int, hotHeapSlots: Int = 64, access: RendererCacheAccess) {
        self.access = access
        self.device = device
        self.capacity = max(32, capacity)
        self.hotHeapSlots = max(16, min(hotHeapSlots, self.capacity))
        self.textures = Array(repeating: nil, count: self.capacity)

        stagingFreeList.reserveCapacity(stagingCapacity)
        #if !targetEnvironment(simulator)
        let texDesc = Self.makeTileDescriptor(size: tileSize)
        let sizeAlign = device.heapTextureSizeAndAlign(descriptor: texDesc)
        guard sizeAlign.size > 0, sizeAlign.align > 0,
              sizeAlign.size <= Int.max - sizeAlign.align else { return }
        let stride = ((sizeAlign.size + sizeAlign.align - 1) / sizeAlign.align) * sizeAlign.align
        guard stride <= Int.max / self.hotHeapSlots else { return }

        let heapDesc = MTLHeapDescriptor()
        heapDesc.storageMode = .private
        heapDesc.size = stride * self.hotHeapSlots
        heapDesc.hazardTrackingMode = .tracked

        self.heap = device.makeHeap(descriptor: heapDesc)
        #endif
    }

    public func texture(forSlot slot: Int) -> MTLTexture? {
        guard slot >= 0 && slot < capacity else { return nil }
        access.enter()
        defer { access.leave() }
        return textures[slot]
    }

    func releaseAllSlots() {
        access.enter()
        for i in textures.indices { textures[i] = nil }
        stagingFreeList.removeAll(keepingCapacity: true)
        access.leave()
    }

    func releaseSlot(_ slot: Int) {
        guard slot >= 0 && slot < capacity else { return }
        access.enter()
        textures[slot] = nil
        access.leave()
    }

    public func releaseStagingCache() {
        access.enter()
        stagingFreeList.removeAll(keepingCapacity: true)
        access.leave()
    }

    public func makePDFTexture(descriptor: MTLTextureDescriptor) -> MTLTexture? {
        device.makeTexture(descriptor: descriptor)
    }

    /// Acquires a standalone offscreen staging texture for atomic `bakeEpoch` tile swaps.
    /// Does not modify `textures[0..<capacity]` or `allocatedSlotCount`.
    public func acquireStagingTexture() -> MTLTexture? {
        access.enter()
        if let reused = stagingFreeList.popLast() {
            access.leave()
            return reused
        }
        access.leave()
        let desc = Self.makeTileDescriptor(size: tileSize)
        return heap?.makeTexture(descriptor: desc) ?? device.makeTexture(descriptor: desc)
    }

    /// Returns a staging or displaced tile texture to the staging pool after GPU reads complete.
    public func recycleStagingTexture(_ texture: MTLTexture) {
        access.enter()
        if stagingFreeList.count < stagingCapacity { stagingFreeList.append(texture) }
        access.leave()
    }

    /// Atomically swaps `staged` into the visible slot table and returns the displaced texture
    /// so the caller can retire/recycle it after the next `displayQueue` command buffer completes.
    public func swapTexture(_ staged: MTLTexture, intoSlot slot: Int) -> MTLTexture? {
        guard slot >= 0 && slot < capacity else { return staged }
        access.enter()
        let previous = textures[slot]
        textures[slot] = staged
        access.leave()
        return previous
    }

    /// Current count of allocated 512×512 Metal tile textures (for Performance HUD).
    public var allocatedSlotCount: Int {
        access.enter()
        defer { access.leave() }
        var count = 0
        for tex in textures where tex != nil { count += 1 }
        return count
    }

    /// Truly frees all standalone overflow textures (`hotHeapSlots..<capacity`) plus references past `keepCount`.
    public func releaseMemoryUnderPressure(keepCount: Int) {
        let keep = max(16, min(keepCount, hotHeapSlots))
        var dropped: [MTLTexture] = []
        access.enter()
        for i in keep..<capacity {
            if let tex = textures[i] {
                dropped.append(tex)
                textures[i] = nil
            }
        }
        dropped.append(contentsOf: stagingFreeList)
        stagingFreeList.removeAll(keepingCapacity: false)
        access.leave()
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
