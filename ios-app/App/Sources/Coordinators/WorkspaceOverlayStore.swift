import UIKit
import SFModel
import CSampiFolioCore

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
        guard result.ok, let ptr = result.ptr else { return }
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
        onDeferredRemote: @escaping (Data) -> Void
    ) {
        guard isReadable else {
            onError("页面仍在加载中，请稍后再试。")
            return
        }
        let expectedRevision = revision
        lockView.isUserInteractionEnabled = false
        DispatchQueue.global(qos: .userInitiated).async {
            let encoded = page.valid ? try? JSONEncoder().encode(page) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                lockView.isUserInteractionEnabled = true
                defer {
                    if let remote = self.consumeDeferredRemote() {
                        onDeferredRemote(remote)
                    }
                }
                guard expectedRevision == self.revision, let engine = engine else { return }
                guard let encoded = encoded, encoded.count <= 1_048_576,
                      String(decoding: encoded, as: UTF8.self).withCString({ sf_engine_set_page_overlay(engine, targetPageIndex, $0) }) else {
                    onRestoreCurrent(self.current)
                    onError("无法保存卡片。每页卡片总大小上限为 1 MiB，请缩小图片或减少内容。")
                    return
                }
                if targetPageIndex == activePageIndex {
                    self.current = page
                    onAppliedCurrent(page)
                }
            }
        }
    }

    static func cloneCard(_ card: OverlayCard, offsetBy delta: CGFloat) -> OverlayCard {
        switch card {
        case .text(let v):
            return .text(SFTextCard(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), text: v.text, colorARGB: v.colorARGB, fontSize: v.fontSize, bgColorARGB: v.bgColorARGB))
        case .image(let v, let data):
            return .image(SFImageCard(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), fileName: v.fileName, caption: v.caption), data)
        case .graph(let v):
            return .graph(SFGraphCard(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), title: v.title, expressions: v.expressions))
        case .tape(let v):
            return .tape(SFTapeMask(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), revealed: v.revealed, label: v.label))
        case .formula(let v):
            return .formula(SFFormulaItem(worldRect: v.worldRect.offsetBy(dx: delta, dy: delta), latex: v.latex, fontSize: v.fontSize, tintARGB: v.tintARGB))
        }
    }
}
