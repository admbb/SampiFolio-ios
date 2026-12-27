import UIKit
import SFModel
import SFStorage
import CSampiFolioCore

/// Reference-counted main-thread interaction lock so overlapping async saves and
/// PDF exports never prematurely re-enable user interaction.
enum WorkspaceInteractionLock {
    private static let counts = NSMapTable<UIView, NSNumber>.weakToStrongObjects()
    private final class Waiters {
        var callbacks: [() -> Void] = []
        var viewport: (() -> Void)?
    }
    private static let waiters = NSMapTable<UIView, Waiters>.weakToStrongObjects()

    static func whenUnlocked(_ view: UIView, replacingViewport: Bool = false, perform work: @escaping () -> Void) {
        guard counts.object(forKey: view) != nil else { work(); return }
        let pending = waiters.object(forKey: view) ?? Waiters()
        if replacingViewport { pending.viewport = work }
        else { pending.callbacks.append(work) }
        waiters.setObject(pending, forKey: view)
    }

    static func acquire(_ view: UIView) {
        let next = (counts.object(forKey: view)?.intValue ?? 0) + 1
        counts.setObject(NSNumber(value: next), forKey: view)
        view.isUserInteractionEnabled = false
    }

    static func release(_ view: UIView) {
        let current = counts.object(forKey: view)?.intValue ?? 0
        let next = max(0, current - 1)
        if next == 0 {
            counts.removeObject(forKey: view)
            view.isUserInteractionEnabled = true
            let pending = waiters.object(forKey: view)
            waiters.removeObject(forKey: view)
            pending?.callbacks.forEach { whenUnlocked(view, perform: $0) }
            if let viewport = pending?.viewport { whenUnlocked(view, replacingViewport: true, perform: viewport) }
        } else {
            counts.setObject(NSNumber(value: next), forKey: view)
        }
    }
}

/// Decodes snapshots in the background, serializes encoding and commits on main.
final class WorkspaceOverlayStore {
    private let encoderQueue = DispatchQueue(label: "sf.overlay.encode", qos: .userInitiated)
    var hasPendingWrites: Bool { writeCount > 0 }
    private var writeCount = 0
    private var committed = PageOverlay()
    private var staged: PageOverlay?
    private var generations: [UInt32: UUID] = [:]
    private var batches: [UInt32: UUID] = [:]
    var current: PageOverlay { staged ?? committed }
    private(set) var revision = UUID()
    private var pendingPages: [UInt32: PageOverlay] = [:]
    private enum LoadState { case loading, ready, failed }
    private var state: LoadState = .ready
    var isReadable: Bool { state == .ready }
    private var deferredRemote: [Data] = []

    func beginPageSwitch() {
        revision = UUID()
        state = .loading
        staged = nil
        pendingPages.removeAll()
        generations.removeAll()
        batches.removeAll()
    }

    func markReadable(_ overlay: PageOverlay) {
        state = .ready
        committed = overlay
    }

    func applyTransient(_ overlay: PageOverlay) {
        committed = overlay
    }

    func clearDeferredRemote() {
        deferredRemote.removeAll()
    }

    @discardableResult
    func deferRemote(_ data: Data) -> Bool {
        deferredRemote.append(data)
        return deferredRemote.count == 1
    }

    func consumeDeferredRemote() -> [Data] {
        defer { deferredRemote.removeAll() }
        return deferredRemote
    }

    func read(
        engine: OpaquePointer,
        at index: UInt32,
        loadingCurrent: Bool = false,
        onFailure: @escaping () -> Void = {},
        onError: @escaping (String) -> Void,
        completion: @escaping (PageOverlay) -> Void
    ) {
        if let pending = pendingPages[index], !loadingCurrent {
            completion(pending)
            return
        }
        let result = sf_engine_page_overlay(engine, index)
        defer { sf_string_free(result.ptr) }
        guard result.ok, let ptr = result.ptr else {
            if loadingCurrent { state = .failed }
            onFailure()
            onError("无法读取此页卡片数据，请稍后重试或切换页面。")
            return
        }
        let raw = String(cString: ptr)
        let expectedRevision = revision
        let expectedGeneration = generations[index]
        DispatchQueue.global(qos: .userInitiated).async {
            let page = raw == "{}" ? PageOverlay() : try? JSONDecoder().decode(PageOverlay.self, from: Data(raw.utf8))
            DispatchQueue.main.async { [weak self] in
                guard let self, expectedRevision == self.revision,
                      expectedGeneration == self.generations[index] else { onFailure(); return }
                guard let page = page, page.valid else {
                    if loadingCurrent { self.state = .failed }
                    onFailure()
                    onError("此页卡片格式不受支持，已保留原数据。")
                    return
                }
                completion(page)
            }
        }
    }

    static func externalizeMediaIfNeeded(
        _ page: PageOverlay,
        using blobStore: SFMediaBlobStore
    ) throws -> (page: PageOverlay, newBlobs: [(hash: String, name: String, data: Data)]) {
        var next = page
        var newBlobs: [(hash: String, name: String, data: Data)] = []
        for idx in next.cards.indices {
            switch next.cards[idx] {
            case .image(var card, let data) where !data.isEmpty:
                let hash = try blobStore.put(data)
                card.assetHash = hash
                card.assetByteCount = data.count
                next.cards[idx] = .image(card, Data())
                newBlobs.append((hash: hash, name: card.fileName, data: data))
            case .geogebra(var card, let data):
                let baseName = card.title.isEmpty ? "geogebra" : card.title
                if !data.isEmpty {
                    let hash = try blobStore.put(data)
                    card.assetHash = hash
                    card.assetByteCount = data.count
                    newBlobs.append((hash, "\(baseName).png", data))
                }
                if !card.ggbBase64.isEmpty {
                    let bytes = Data(card.ggbBase64.utf8)
                    let hash = try blobStore.put(bytes)
                    card.ggbAssetHash = hash
                    card.ggbByteCount = bytes.count
                    card.ggbBase64 = ""
                    newBlobs.append((hash, "\(baseName).ggb.b64", bytes))
                }
                next.cards[idx] = .geogebra(card, Data())
            default:
                continue
            }
        }
        return (next, newBlobs)
    }

    /// Estimates the encoded JSON byte size after externalizing inline image/GeoGebra bytes
    /// to 64-char SHA-256 `assetHash` references, preventing oversized saves from writing orphan blobs.
    static func estimatedExternalizedOverlayBytes(_ page: PageOverlay) -> Int? {
        let placeholderHash = String(repeating: "0", count: 64)
        var preview = page
        for idx in preview.cards.indices {
            switch preview.cards[idx] {
            case .image(var card, let data) where !data.isEmpty:
                card.assetHash = placeholderHash
                card.assetByteCount = data.count
                preview.cards[idx] = .image(card, Data())
            case .geogebra(var card, let data):
                if !data.isEmpty {
                    card.assetHash = placeholderHash
                    card.assetByteCount = data.count
                }
                if !card.ggbBase64.isEmpty {
                    card.ggbAssetHash = placeholderHash
                    card.ggbByteCount = card.ggbBase64.utf8.count
                    card.ggbBase64 = ""
                }
                preview.cards[idx] = .geogebra(card, Data())
            default:
                continue
            }
        }
        return try? JSONEncoder().encode(preview).count
    }

    func store(
        _ page: PageOverlay,
        engine: OpaquePointer?,
        targetPageIndex: UInt32,
        activePageIndex: UInt32,
        lockView: UIView,
        blobStore: SFMediaBlobStore? = nil,
        onRestoreCurrent: @escaping (PageOverlay) -> Void,
        onAppliedCurrent: @escaping (PageOverlay) -> Void,
        onError: @escaping (String) -> Void,
        onExternalizedBlobs: (([(hash: String, name: String, data: Data)]) -> Void)? = nil,
        onCommittedPage: ((PageOverlay) -> Void)? = nil,
        onComplete: @escaping (Bool) -> Void = { _ in }
    ) {
        guard let engine else { onComplete(false); return }
        guard isReadable else {
            onError(state == .failed ? "卡片读取失败，请重新打开此页后再编辑。" : "页面仍在加载中，请稍后再试。")
            onComplete(false)
            return
        }
        let expectedRevision = revision
        // Build subsequent same-page edits on the pending snapshot. Reject dependent
        // snapshots if their predecessor fails, even when encoding has finished.
        writeCount += 1
        let token = UUID()
        let batch = batches[targetPageIndex] ?? UUID()
        batches[targetPageIndex] = batch
        generations[targetPageIndex] = token
        if targetPageIndex == activePageIndex { staged = page }
        WorkspaceInteractionLock.acquire(lockView)
        pendingPages[targetPageIndex] = page
        encoderQueue.async {
            let finalPage: PageOverlay
            let newBlobs: [(hash: String, name: String, data: Data)]
            let mediaError: String?
            let preflightBytes = (blobStore != nil)
                ? Self.estimatedExternalizedOverlayBytes(page)
                : (try? JSONEncoder().encode(page).count)
            if !page.valid {
                finalPage = page
                newBlobs = []
                mediaError = "无法保存卡片：卡片参数无效或超过限制。"
            } else if let preflightBytes, preflightBytes > 1_048_576 {
                finalPage = page
                newBlobs = []
                mediaError = "无法保存卡片。每页卡片总大小上限为 1 MiB，请缩小图片或减少内容。"
            } else if let blobStore {
                do {
                    let result = try Self.externalizeMediaIfNeeded(page, using: blobStore)
                    finalPage = result.page
                    newBlobs = result.newBlobs
                    mediaError = nil
                } catch {
                    finalPage = page
                    newBlobs = []
                    mediaError = "无法保存图片到本地存储（单张上限 12 MiB），请检查磁盘空间后重试。"
                }
            } else {
                finalPage = page
                newBlobs = []
                mediaError = nil
            }
            let encoded = (mediaError == nil && finalPage.valid) ? try? JSONEncoder().encode(finalPage) : nil
            DispatchQueue.main.async { [weak self, weak lockView] in
                defer {
                    self?.writeCount -= 1
                    if let lockView { WorkspaceInteractionLock.release(lockView) }
                }
                guard let self, expectedRevision == self.revision,
                      self.batches[targetPageIndex] == batch else {
                    onComplete(false)
                    return
                }
                let sizeValid = (mediaError == nil && finalPage.valid && encoded != nil && encoded!.count <= 1_048_576)
                guard sizeValid, let encoded else {
                    self.batches[targetPageIndex] = nil
                    self.pendingPages[targetPageIndex] = nil
                    self.generations[targetPageIndex] = UUID()
                    if targetPageIndex == activePageIndex {
                        self.staged = nil
                        onRestoreCurrent(self.committed)
                    }
                    onError(mediaError ?? "无法保存卡片。每页卡片总大小上限为 1 MiB，请缩小图片或减少内容。")
                    onComplete(false)
                    return
                }
                let persisted = String(decoding: encoded, as: UTF8.self).withCString {
                    sf_engine_set_page_overlay(engine, targetPageIndex, $0)
                }
                guard persisted else {
                    let walErr = sf_engine_wal_last_error(engine)
                    defer { sf_string_free(walErr.ptr) }
                    let detail = (walErr.ok && walErr.ptr != nil) ? String(cString: walErr.ptr!) : ""
                    self.batches[targetPageIndex] = nil
                    self.pendingPages[targetPageIndex] = nil
                    self.generations[targetPageIndex] = UUID()
                    if targetPageIndex == activePageIndex {
                        self.staged = nil
                        onRestoreCurrent(self.committed)
                    }
                    let msg = detail.isEmpty
                        ? "无法写入持久化日志，本次修改未保存，请检查存储空间后重试。"
                        : "无法写入持久化日志（\(detail)），本次修改未保存。"
                    onError(msg)
                    onComplete(false)
                    return
                }
                if self.generations[targetPageIndex] == token { self.pendingPages[targetPageIndex] = nil }
                if targetPageIndex == activePageIndex {
                    self.committed = finalPage
                    if self.generations[targetPageIndex] == token { self.staged = nil }
                    onAppliedCurrent(finalPage)
                }
                if !newBlobs.isEmpty {
                    onExternalizedBlobs?(newBlobs)
                }
                onCommittedPage?(finalPage)
                onComplete(true)
            }
        }
    }

    static func duplicatedOverlay(_ raw: String) -> String? {
        if raw == "{}" || raw.isEmpty { return raw }
        guard var overlay = try? JSONDecoder().decode(PageOverlay.self, from: Data(raw.utf8)),
              overlay.valid else { return nil }
        if overlay.cards.isEmpty { return raw }
        overlay.cards = overlay.cards.map { cloneCard($0, offsetBy: 0) }
        guard let bytes = try? JSONEncoder().encode(overlay), bytes.count <= 1_048_576 else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func cloneCard(_ card: OverlayCard, offsetBy delta: CGFloat) -> OverlayCard {
        var copy = copyWithNewID(card, offsetBy: delta)
        copy.rotationDegrees = card.rotationDegrees
        return copy
    }

    private static func copyWithNewID(_ card: OverlayCard, offsetBy delta: CGFloat) -> OverlayCard {
        switch card {
        case .text(let v):
            return .text(SFTextCard(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), text: v.text, colorARGB: v.colorARGB, fontSize: v.fontSize, bgColorARGB: v.bgColorARGB))
        case .image(let v, let data):
            let payload = (v.assetHash != nil && data.isEmpty) ? Data() : data
            return .image(
                SFImageCard(
                    worldRect: v.worldRect.offsetBy(dx: delta, dy: delta),
                    fileName: v.fileName,
                    caption: v.caption,
                    assetHash: v.assetHash,
                    assetByteCount: v.assetByteCount,
                    pythonSource: v.pythonSource, pythonSVG: v.pythonSVG
                ),
                payload
            )
        case .geogebra(let v, let data):
            let payload = (v.assetHash != nil && data.isEmpty) ? Data() : data
            return .geogebra(
                SFGeoGebraCard(
                    worldRect: v.worldRect.offsetBy(dx: delta, dy: delta),
                    title: v.title,
                    mode: v.mode,
                    ggbBase64: v.ggbBase64,
                    ggbAssetHash: v.ggbAssetHash,
                    ggbByteCount: v.ggbByteCount,
                    aspectPreset: v.aspectPreset,
                    updatedAt: v.updatedAt,
                    assetHash: v.assetHash,
                    assetByteCount: v.assetByteCount
                ),
                payload
            )
        case .graph(let v):
            return .graph(SFGraphCard(
                worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), title: v.title,
                expressions: v.expressions, curveLabels: v.curveLabels, curveLatexLabels: v.curveLatexLabels,
                dashedCurveIndices: v.dashedCurveIndices, shadedIntegral: v.shadedIntegral, viewport: v.viewport
            ))
        case .tape(let v):
            return .tape(SFTapeMask(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), revealed: v.revealed, label: v.label))
        case .formula(let v):
            return .formula(SFFormulaItem(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), latex: v.latex, fontSize: v.fontSize, tintARGB: v.tintARGB, bgColorARGB: v.bgColorARGB, pythonSource: v.pythonSource))
        }
    }
}
