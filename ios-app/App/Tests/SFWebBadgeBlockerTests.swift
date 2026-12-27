import XCTest
import WebKit
import SFUIKitDesign

@MainActor
final class SFWebBadgeBlockerTests: XCTestCase {
    func testInstallInjectsBlockerScriptIdempotently() {
        let controller = WKUserContentController()
        XCTAssertTrue(controller.userScripts.isEmpty)

        SFWebBadgeBlocker.install(on: controller)
        XCTAssertEqual(controller.userScripts.count, 1)

        // Calling install again (e.g. popup sharing the parent controller) must not duplicate scripts.
        SFWebBadgeBlocker.install(on: controller)
        XCTAssertEqual(controller.userScripts.count, 1)

        let script = controller.userScripts[0]
        XCTAssertEqual(script.injectionTime, .atDocumentEnd)
        XCTAssertFalse(script.isForMainFrameOnly)
        XCTAssertTrue(script.source.contains("iframe[title=\"Powered by Netlify\"]"))
        XCTAssertTrue(script.source.contains("nl-badge"))
        XCTAssertTrue(script.source.contains("/.netlify/scripts/hud"))
        XCTAssertTrue(script.source.contains("netlify\\.com"))
        // A lesson can embed another Netlify-hosted lesson or use Netlify Identity.
        XCTAssertFalse(script.source.contains("iframe[src*=\"netlify\""))
        XCTAssertFalse(script.source.contains("src.indexOf('netlify')"))
        XCTAssertFalse(script.source.contains("a[href*=\"netlify.com\"]"))
        XCTAssertFalse(script.source.contains("#netlify-identity-widget"))
    }

    func testContentRuleJSONIsValidAndTargetsHudScript() throws {
        let data = try XCTUnwrap(SFWebBadgeBlocker.contentRuleJSON.data(using: .utf8))
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(rules.count, 1)

        let trigger = try XCTUnwrap(rules[0]["trigger"] as? [String: Any])
        let action = try XCTUnwrap(rules[0]["action"] as? [String: Any])
        let filter = try XCTUnwrap(trigger["url-filter"] as? String)
        XCTAssertEqual(action["type"] as? String, "block")

        let regex = try NSRegularExpression(pattern: filter)
        let sample = "https://csnad-math-slides.netlify.app/.netlify/scripts/hud?variant=public"
        let match = regex.firstMatch(in: sample, range: NSRange(sample.startIndex..., in: sample))
        XCTAssertNotNil(match)

        let safe = "https://csnad-math-slides.netlify.app/decks/number-fill/1"
        let noMatch = regex.firstMatch(in: safe, range: NSRange(safe.startIndex..., in: safe))
        XCTAssertNil(noMatch)
    }
}
