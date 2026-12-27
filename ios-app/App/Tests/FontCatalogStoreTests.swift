import XCTest
import UIKit
import SFModel
@testable import SampiFolioApp

@MainActor
final class FontCatalogStoreTests: XCTestCase {
    func testSFTextCardBackwardCompatibilityDecoding() throws {
        let card = SFTextCard(worldRect: CGRect(x: 1, y: 2, width: 320, height: 100), text: "平方 x²")
        let data = try JSONEncoder().encode(card)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("fontName"))
        var decoded = try JSONDecoder().decode(SFTextCard.self, from: data)
        XCTAssertNil(decoded.fontName)
        decoded.fontName = "HannotateSC-W5"
        XCTAssertEqual(try JSONDecoder().decode(SFTextCard.self, from: JSONEncoder().encode(decoded)), decoded)
    }

    func testResolveFontFallsBackGracefullyWhenMissing() {
        let font = SFFontCatalogStore.resolveFont(postScriptName: "SF-DefinitelyMissing", size: 21)
        XCTAssertEqual(font.fontName, (UIFont(name: "PingFangSC-Regular", size: 21) ?? UIFont.systemFont(ofSize: 21)).fontName)
        XCTAssertEqual(font.pointSize, 21)
        XCTAssertEqual(SFFontCatalogStore.resolveFont(postScriptName: nil, size: 18), UIFont.systemFont(ofSize: 18))
    }

    func testDefaultFontPersistenceAndDeletionFallback() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let item = SFFontCatalogStore.groups[2][1]
        SFFontCatalogStore(defaults: defaults, directory: directory).defaultFontPostScriptName = item.id
        let store = SFFontCatalogStore(defaults: defaults, directory: directory)
        XCTAssertEqual(store.defaultFontPostScriptName, item.id)
        let done = expectation(description: "removed missing local file")
        store.remove(item) { done.fulfill() }
        wait(for: [done], timeout: 3)
        XCTAssertEqual(store.defaultFontPostScriptName, "PingFangSC-Regular")
    }

    func testOpenSourceFontMagicByteValidation() {
        XCTAssertFalse(SFFontCatalogStore.valid(Data("not a font file".utf8)))
        XCTAssertFalse(SFFontCatalogStore.valid(Data([0, 1, 0, 0])))
        XCTAssertFalse(SFFontCatalogStore.valid(Data("OTTO".utf8) + Data(count: 20 * 1024 * 1024)))
        XCTAssertTrue(SFFontCatalogStore.valid(Data([0, 1, 0, 0]) + Data(count: 8)))
    }
}
