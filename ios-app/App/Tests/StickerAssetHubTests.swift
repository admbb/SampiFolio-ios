import XCTest
import UIKit
import SFStorage
@testable import SampiFolioApp

@MainActor
final class StickerAssetHubTests: XCTestCase {
    func testAssetColumnsAtRegularAndNarrowWidths() {
        for width: CGFloat in [300, 320, 339, 340, 380, 420] {
            let narrow = width < 340
            for tab in SFAssetHubTab.allCases {
                let expected = tab == .emoji ? (narrow ? 5 : 6) : (narrow ? 4 : 5)
                XCTAssertEqual(StickerAndAssetHubViewController.columnCount(for: tab, width: width),
                               expected, "\(tab) at \(width)")
            }
            XCTAssertEqual(ExcalidrawLibraryViewController.elementColumns(for: width), narrow ? 4 : 5)
            XCTAssertEqual(ExcalidrawLibraryViewController.marketColumns(for: width), narrow ? 1 : 2)
        }
    }

    func testEmbeddedLibraryUsesHubTitleAndSearchStyle() throws {
        let hub = StickerAndAssetHubViewController()
        hub.select(.excalidraw)
        hub.loadViewIfNeeded()
        XCTAssertEqual(hub.title, "素材库")
        let library = try XCTUnwrap(hub.children.first as? ExcalidrawLibraryViewController)
        XCTAssertTrue(library.isEmbedded)
        XCTAssertEqual(library.title, "素材库")
        XCTAssertEqual(library.view.backgroundColor, .clear)
        let search = try XCTUnwrap(library.guideTargets.first as? UISearchTextField)
        XCTAssertTrue(search.constraints.contains {
            $0.isActive && $0.firstAttribute == .height && $0.relation == .equal &&
                $0.secondItem == nil && $0.constant == 34
        })
        XCTAssertEqual(search.clearButtonMode, .whileEditing)
        XCTAssertEqual(search.placeholder, "搜索元件…")
    }

    func testElementSourceChipsPreserveLocalSearchAndImport() throws {
        let library = ExcalidrawLibraryViewController()
        library.isEmbedded = true
        library.loadViewIfNeeded()
        func controls(in view: UIView) -> [UIControl] {
            if let control = view as? UIControl { return [control] }
            return view.subviews.flatMap { controls(in: $0) }
        }
        let all = controls(in: library.view)
        let search = try XCTUnwrap(all.compactMap { $0 as? UISearchTextField }.first)
        let mine = try XCTUnwrap(all.first { $0.accessibilityLabel == "我的元件" })
        let bundled = try XCTUnwrap(all.first { $0.accessibilityLabel == "本地内置" })
        let mirror = try XCTUnwrap(all.first { $0.accessibilityLabel == "使用 jsDelivr 镜像" })
        let importButton = try XCTUnwrap(all.first { $0.accessibilityLabel?.contains(".excalidrawlib") == true })
        XCTAssertTrue(mirror.superview?.isHidden == true)
        XCTAssertFalse(importButton.superview?.isHidden == true)
        search.text = "圆"
        mine.sendActions(for: .touchUpInside)
        XCTAssertTrue(mine.accessibilityTraits.contains(.selected))
        XCTAssertTrue(mirror.superview?.isHidden == true)
        XCTAssertTrue(search.text?.isEmpty == true)
        bundled.sendActions(for: .touchUpInside)
        XCTAssertEqual(search.text, "圆")
    }

    func testOfficialEmptyManifestShowsPlaceholder() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "manifest", withExtension: "json", subdirectory: "stickers/official"))
        XCTAssertTrue(try JSONDecoder().decode(SFStickerManifest.self, from: Data(contentsOf: url)).items.isEmpty)
        XCTAssertTrue(SFStickerManifest.load(.official).isEmpty)
        let hub = StickerAndAssetHubViewController()
        hub.select(.official)
        hub.loadViewIfNeeded()
        let done = expectation(description: "catalogs loaded")
        StickerAssetStore.shared.load { done.fulfill() }
        wait(for: [done], timeout: 15)
        func hasPlaceholder(_ view: UIView) -> Bool {
            if let label = view as? UILabel, label.text?.contains("官方贴纸预留位") == true { return !label.isHidden }
            return view.subviews.contains { hasPlaceholder($0) }
        }
        XCTAssertTrue(hasPlaceholder(hub.view))
        XCTAssertEqual(SFStickerManifest.load(.emoji).count, 168)
    }

    func testPhosphorKeywordSearchBilingual() {
        let icons = SFStickerManifest.load(.icon)
        XCTAssertEqual(Set(icons.map(\.id)).count, 1512)
        XCTAssertEqual(Set(icons.compactMap(\.cp)).count, 1512)
        for (word, id) in [("必考", "fire"), ("数学", "sigma"), ("闹钟", "alarm"), ("FIRE", "fire"), ("sigma", "sigma"), ("clock", "clock")] {
            XCTAssertTrue(icons.contains { $0.id == id && $0.matches(word) }, word)
        }
    }

    func testPhosphorTTFRasterizationPreservesAlpha() throws {
        let fire = try XCTUnwrap(SFStickerManifest.load(.icon).first { $0.id == "fire" })
        for shape in 0...2 {
            for weight in 0...3 {
                let record = SFRecentAssetRecord(tab: .icon, item: fire, style: .init(weight: weight, shape: shape))
                let png = try XCTUnwrap(PhosphorTTFRenderer.image(record)?.pngData())
                XCTAssertLessThan(png.count, SFMediaBlobStore.maxBlobBytes)
                let image = try XCTUnwrap(UIImage(data: png)?.cgImage)
                XCTAssertEqual(image.width, 384)
                XCTAssertEqual(image.height, 384)
                let context = try XCTUnwrap(CGContext(data: nil, width: 384, height: 384, bitsPerComponent: 8,
                    bytesPerRow: 384 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 384, height: 384))
                let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
                for i in [0, 383, 383 * 384, 384 * 384 - 1] { XCTAssertEqual(bytes[i * 4 + 3], 0) }
                XCTAssertTrue((0..<(384 * 384)).contains { bytes[$0 * 4 + 3] > 128 })
            }
        }
    }

    func testRecentAssetsDeduplicationAndOrdering() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = StickerAssetStore(defaults: defaults)
        for i in 0..<36 {
            let record = SFRecentAssetRecord(tab: i.isMultiple(of: 2) ? .icon : .emoji, item: .init(id: String(i), zh: "测试"))
            store.recordRecent(.init(record: record, png: Data()))
        }
        var updated = store.recent[1]
        updated.style.color = 3
        store.recordRecent(.init(record: updated, png: Data()))
        store.toggle("fire")
        let restored = StickerAssetStore(defaults: defaults)
        XCTAssertEqual(restored.recent.count, 32)
        XCTAssertEqual(restored.recent.first, updated)
        XCTAssertEqual(restored.recent[1].item.id, "35")
        XCTAssertEqual(Set(restored.recent.map(\.key)).count, 32)
        XCTAssertTrue(restored.favorites.contains("fire"))
    }
}
