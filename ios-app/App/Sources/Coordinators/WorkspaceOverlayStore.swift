import UIKit
import SFModel
import CSampiFolioCore

/// Reference-counted main-thread interaction lock so overlapping async saves and
/// PDF exports never prematurely re-enable user interaction.
enum WorkspaceInteractionLock {
    private static let counts = NSMapTable<UIView, NSNumber>.weakToStrongObjects()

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
        } else {
            counts.setObject(NSNumber(value: next), forKey: view)
        }
    }
}

/// Serializes `PageOverlay` decode/encode/commit and defers remote CRDT merges
/// while an async local overlay save is in flight.
final class WorkspaceOverlayStore {
    private(set) var current = PageOverlay()
    private(set) var revision = UUID()
    private(set) var isReadable = true
    private var deferredRemote: Data?

    func beginPageSwitch() {
        revision = UUID()
        isReadable = false
    }

    func markReadable(_ overlay: PageOverlay) {
        isReadable = true
        current = overlay
    }

    func applyTransient(_ overlay: PageOverlay) {
        current = overlay
    }

    func clearDeferredRemote() {
        deferredRemote = nil
    }

    func deferRemote(_ data: Data) {
        deferredRemote = data
    }

    func consumeDeferredRemote() -> Data? {
        defer { deferredRemote = nil }
        return deferredRemote
    }

    func read(
        engine: OpaquePointer,
        at index: UInt32,
        onError: @escaping (String) -> Void,
        completion: @escaping (PageOverlay) -> Void
    ) {
        let result = sf_engine_page_overlay(engine, index)
        defer { sf_string_free(result.ptr) }
        guard result.ok, let ptr = result.ptr else {
            isReadable = true
            onError("无法读取此页卡片数据，请稍后重试或切换页面。")
            return
        }
        let raw = String(cString: ptr)
        let expectedRevision = revision
        DispatchQueue.global(qos: .userInitiated).async {
            let page = raw == "{}" ? PageOverlay() : try? JSONDecoder().decode(PageOverlay.self, from: Data(raw.utf8))
            DispatchQueue.main.async { [weak self] in
                guard let self = self, expectedRevision == self.revision else { return }
                guard let page = page, page.valid else {
                    onError("此页卡片格式不受支持，已保留原数据。")
                    return
                }
                completion(page)
            }
        }
    }

    func store(
        _ page: PageOverlay,
        engine: OpaquePointer?,
        targetPageIndex: UInt32,
        activePageIndex: UInt32,
        lockView: UIView,
        onRestoreCurrent: @escaping (PageOverlay) -> Void,
        onAppliedCurrent: @escaping (PageOverlay) -> Void,
        onError: @escaping (String) -> Void,
        onDeferredRemote: @escaping (Data) -> Void,
        onComplete: @escaping (Bool) -> Void = { _ in }
    ) {
        guard isReadable else {
            onError("页面仍在加载中，请稍后再试。")
            onComplete(false)
            return
        }
        let expectedRevision = revision
        WorkspaceInteractionLock.acquire(lockView)
        DispatchQueue.global(qos: .userInitiated).async {
            let encoded = page.valid ? try? JSONEncoder().encode(page) : nil
            DispatchQueue.main.async { [weak self, weak lockView] in
                if let lockView = lockView {
                    WorkspaceInteractionLock.release(lockView)
                }
                guard let self = self else { onComplete(false); return }
                defer {
                    if let remote = self.consumeDeferredRemote() {
                        onDeferredRemote(remote)
                    }
                }
                guard expectedRevision == self.revision, let engine = engine else {
                    onComplete(false)
                    return
                }
                guard let encoded = encoded, encoded.count <= 1_048_576,
                      String(decoding: encoded, as: UTF8.self).withCString({ sf_engine_set_page_overlay(engine, targetPageIndex, $0) }) else {
                    onRestoreCurrent(self.current)
                    onError("无法保存卡片。每页卡片总大小上限为 1 MiB，请缩小图片或减少内容。")
                    onComplete(false)
                    return
                }
                if targetPageIndex == activePageIndex {
                    self.current = page
                    onAppliedCurrent(page)
                }
                onComplete(true)
            }
        }
    }

    static func cloneCard(_ card: OverlayCard, offsetBy delta: CGFloat) -> OverlayCard {
        switch card {
        case .text(let v):
            return .text(SFTextCard(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), text: v.text, colorARGB: v.colorARGB, fontSize: v.fontSize, bgColorARGB: v.bgColorARGB))
        case .image(let v, let data):
            return .image(SFImageCard(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), fileName: v.fileName, caption: v.caption), data)
        case .geogebra(let v, let data):
            return .geogebra(
                SFGeoGebraCard(
                    worldRect: v.worldRect.offsetBy(dx: delta, dy: delta),
                    title: v.title,
                    mode: v.mode,
                    ggbBase64: v.ggbBase64,
                    aspectPreset: v.aspectPreset
                ),
                data
            )
        case .graph(let v):
            return .graph(SFGraphCard(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), title: v.title, expressions: v.expressions))
        case .tape(let v):
            return .tape(SFTapeMask(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), revealed: v.revealed, label: v.label))
        case .formula(let v):
            return .formula(SFFormulaItem(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), latex: v.latex, fontSize: v.fontSize, tintARGB: v.tintARGB, bgColorARGB: v.bgColorARGB))
        }
    }
}
