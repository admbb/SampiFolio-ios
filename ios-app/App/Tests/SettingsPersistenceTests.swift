import XCTest
import SFNetwork
import SFAIFeature
@testable import SFCollabFeature
@testable import SFOCRFeature

final class SettingsPersistenceTests: XCTestCase {
    private final class Vault {
        var keys: [String: String] = [:]
        var allowed = true
        var credentials: SFSettingsCredentials {
            SFSettingsCredentials(read: { self.keys[$0] }, write: { key, value in
                guard self.allowed else { return false }
                self.keys[key] = value
                return true
            })
        }
    }

    func testOCRSaveMigratesOnlyOldProviderAndProtectsCredentials() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = Vault()
        let store = OnlineOcrClient.Preferences(defaults: defaults, credentials: vault.credentials)
        defaults.set("https://old.example/v1", forKey: "sf.ocr.online.baseURL")
        defaults.set("legacy", forKey: "sf.ocr.online.model")
        let old = store.load(.gemini)
        let custom = store.load(.custom)
        XCTAssertEqual(custom.url, SFOnlineOCRProvider.custom.defaultBaseURL)
        try store.save(custom, url: custom.url, model: "new", key: "test-only")
        XCTAssertEqual(store.current, .custom)
        XCTAssertEqual(store.load(.gemini), old)
        let active = store.load(.custom)
        try store.save(active, url: active.url + "/", model: active.model, key: "")
        XCTAssertTrue(try store.hasKey(.custom))
        XCTAssertFalse(try store.hasKey(.gemini))
        XCTAssertThrowsError(try store.save(active, url: "https://changed.example", model: "x", key: ""))
        XCTAssertThrowsError(try store.save(active, url: "http://localhost", model: "x", key: ""))
        XCTAssertThrowsError(try store.save(active, url: active.url, model: " ", key: ""))
        XCTAssertThrowsError(try store.save(active, url: active.url, model: "x", key: "a\nb"))
        vault.allowed = false
        XCTAssertThrowsError(try store.clear(active))
        XCTAssertThrowsError(try store.save(old, url: old.url, model: "lost", key: "test"))
        XCTAssertEqual(store.current, .custom)
        XCTAssertEqual(store.load(.gemini), old)
        XCTAssertEqual(store.load(.custom), active)
        vault.allowed = true
        try store.clear(active)
        XCTAssertFalse(try store.hasKey(.custom))
        for provider in SFOnlineOCRProvider.allCases {
            let config = store.load(provider)
            try store.save(config, url: config.url, model: provider.rawValue, key: "")
            XCTAssertEqual(store.current, provider)
            XCTAssertEqual(store.load(provider).model, provider.rawValue)
        }
    }

    func testRoomTokenLegacyScopeAndFailure() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vault = Vault()
        let store = CollabPreferences(defaults: defaults, credentials: vault.credentials)
        let a = "wss://a.example/"
        let b = "wss://b.example/"
        defaults.set(a, forKey: "sf.collab.endpoint")
        vault.keys["collab-token"] = "legacy"
        try store.save(address: b, edit: .keep)
        XCTAssertNil(try store.token(for: b))
        XCTAssertEqual(try store.token(for: a), "legacy")
        try store.save(address: a, edit: .clear)
        XCTAssertNil(try store.token(for: a))
        vault.allowed = false
        XCTAssertThrowsError(try store.save(address: b, edit: .replace("new")))
        XCTAssertEqual(store.address, a)
        XCTAssertThrowsError(try store.save(address: "wss://a.example/?q=1", edit: .keep))
        XCTAssertThrowsError(try store.save(address: "ws://example.org", edit: .keep))
        XCTAssertThrowsError(try store.save(address: "ws://teacher.local", edit: .replace("test")))
        try store.save(address: "ws://teacher.local", edit: .keep)
        XCTAssertEqual(store.address, "ws://teacher.local")
    }

    func testReapplyingPresetAfterEditingKeepsIDsUnique() {
        let preset = SFAIModelCatalogStore.openAIPreset()
        var profiles = [preset]
        profiles[0].models[0].modelID = "custom"
        let updated = SFAIModelCatalogStore.upsertPreset(preset, into: &profiles)
        XCTAssertEqual(updated.models.map(\.modelID), ["custom"])
        XCTAssertEqual(updated.models[0].id, preset.models[0].id)
    }
}
