import UIKit
import XCTest
@testable import SampiFolioApp

final class SFLaunchAnimationTests: XCTestCase {
    private typealias Prefs = SFLaunchAnimationPreferences

    private func isolatedDefaults() throws -> UserDefaults {
        let suite = "SFLaunchTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    @MainActor func testCatalogAndLaunchAssets() {
        let icons = SFAppIconOption.allCases
        XCTAssertEqual(icons, [.primary, .gold, .archival])
        XCTAssertNil(SFAppIconOption.primary.alternateIconName)
        XCTAssertEqual(icons.compactMap(\.alternateIconName), ["AppIconGold", "AppIconArchival"])
        XCTAssertEqual(icons.map(\.displayName), ["黑曜靛蓝", "黑金典藏", "浅色档案纸"])
        for icon in icons { XCTAssertNotNil(icon.preview()) }
        XCTAssertEqual(UIImage(named: "LaunchDiamondAnchor")?.size, CGSize(width: 16, height: 22))
        XCTAssertNotNil(UIColor(named: "LaunchBackground"))
        XCTAssertNotNil(UIColor(named: "LaunchAnchor"))
    }

    func testPreferencesAndIsolation() throws {
        let defaults = try isolatedDefaults()
        XCTAssertTrue(Prefs.isEnabled(defaults: defaults))
        XCTAssertEqual(Prefs.theme(defaults: defaults), .followIcon)
        XCTAssertEqual(Prefs.symbolVariant(defaults: defaults), .sampi900)
        XCTAssertTrue(Prefs.showGuides(defaults: defaults))
        XCTAssertFalse(Prefs.soundEnabled(defaults: defaults))
        Prefs.setEnabled(false, defaults: defaults)
        Prefs.setTheme(.gold, defaults: defaults)
        Prefs.setSymbolVariant(.archaic, defaults: defaults)
        Prefs.setShowGuides(false, defaults: defaults)
        Prefs.setSoundEnabled(true, defaults: defaults)
        XCTAssertFalse(Prefs.isEnabled(defaults: defaults))
        XCTAssertEqual(Prefs.theme(defaults: defaults), .gold)
        XCTAssertEqual(Prefs.symbolVariant(defaults: defaults), .archaic)
        XCTAssertFalse(Prefs.showGuides(defaults: defaults))
        XCTAssertTrue(Prefs.soundEnabled(defaults: defaults))
        XCTAssertEqual(Prefs.theme(defaults: try isolatedDefaults()), .followIcon)
        defaults.set("unknown", forKey: "sf.launch.theme")
        XCTAssertEqual(Prefs.theme(defaults: defaults), .followIcon)
    }

    func testIconAndExplicitPalette() throws {
        let defaults = try isolatedDefaults()
        func palette(_ name: String?, _ style: UIUserInterfaceStyle) -> Prefs.Palette {
            Prefs.resolvePalette(alternateIconName: name, userInterfaceStyle: style, defaults: defaults)
        }
        XCTAssertEqual(palette(nil, .light), .archival)
        XCTAssertEqual(palette(nil, .dark), .obsidian)
        XCTAssertEqual(palette("AppIconGold", .light), .gold)
        XCTAssertEqual(palette("AppIconArchival", .dark), .archival)
        Prefs.setTheme(.obsidian, defaults: defaults)
        XCTAssertEqual(palette("AppIconGold", .light), .obsidian)
        Prefs.setTheme(.gold, defaults: defaults)
        XCTAssertEqual(palette(nil, .dark), .gold)
        Prefs.setTheme(.archival, defaults: defaults)
        XCTAssertEqual(palette("AppIconGold", .dark), .archival)
    }

    @MainActor func testInteractionAndCompletionBoundaries() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 768, height: 1024))
        for reduced in [false, true] {
            var completed = 0
            let splash = SFLaunchSplashView.present(in: window, reduceMotion: reduced,
                                                   defaults: try isolatedDefaults()) { completed += 1 }
            splash.render(at: reduced ? 179 : 699)
            XCTAssertTrue(splash.isUserInteractionEnabled)
            splash.render(at: reduced ? 180 : 700)
            XCTAssertFalse(splash.isUserInteractionEnabled)
            XCTAssertTrue(splash.displayLinkIsActive)
            XCTAssertTrue(splash.superview === window)
            XCTAssertEqual(completed, 0)
            splash.render(at: reduced ? 250 : 850)
            XCTAssertNil(splash.superview)
            XCTAssertFalse(splash.displayLinkIsActive)
            splash.render(at: 900)
            XCTAssertEqual(completed, 1)
        }
    }

    @MainActor func testDrawingBothVariantsAndEarlyRemoval() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 512))
        let defaults = try isolatedDefaults()
        for variant in SFLaunchSymbolVariant.allCases {
            Prefs.setSymbolVariant(variant, defaults: defaults)
            let splash = SFLaunchSplashView.present(in: window, reduceMotion: false, defaults: defaults)
            window.layoutIfNeeded()
            XCTAssertEqual(splash.frame, window.bounds)
            let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
            for t: Double in [0, 100, 220, 340, 440, 535, 700, 820] {
                splash.render(at: t)
                let image = renderer.image { splash.layer.render(in: $0.cgContext) }
                XCTAssertNotNil(image.cgImage)
            }
            splash.removeFromSuperview()
            XCTAssertFalse(splash.displayLinkIsActive)
        }
    }

    @MainActor func testLaunchControlsPersistDisableAndPreview() throws {
        let defaults = try isolatedDefaults()
        let controller = AppSettingsViewController(state: .init(
            brushWheelPinned: true, quickWheelPinned: true, quickWheelLabels: true,
            pencilOnlyMode: false, showPerfHUD: false
        ), launchDefaults: defaults)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 768))
        let root = try XCTUnwrap(controller.view)
        window.addSubview(root)
        defer { root.removeFromSuperview() }
        controller.selectPage(.launch)
        func find(_ id: String, in view: UIView) -> UIView? {
            if view.accessibilityIdentifier == "settings.launch." + id { return view }
            for child in view.subviews {
                if let found = find(id, in: child) { return found }
            }
            return nil
        }
        let enabled = try XCTUnwrap(find("enabled", in: root) as? UISwitch)
        let theme = try XCTUnwrap(find("theme", in: root) as? UIControl)
        let variant = try XCTUnwrap(find("variant", in: root) as? UISegmentedControl)
        let guides = try XCTUnwrap(find("guides", in: root) as? UISwitch)
        let sound = try XCTUnwrap(find("sound", in: root) as? UISwitch)
        let preview = try XCTUnwrap(find("preview", in: root) as? UIButton)
        try XCTUnwrap(find("theme.gold", in: root) as? UIButton).sendActions(for: .touchUpInside)
        variant.selectedSegmentIndex = 1
        variant.sendActions(for: .valueChanged)
        guides.isOn = false
        guides.sendActions(for: .valueChanged)
        sound.isOn = true
        sound.sendActions(for: .valueChanged)
        enabled.isOn = false
        enabled.sendActions(for: .valueChanged)
        for control in [theme, variant, guides, sound] {
            XCTAssertFalse(control.isEnabled)
            XCTAssertEqual(control.alpha, 0.5)
        }
        XCTAssertFalse(Prefs.isEnabled(defaults: defaults))
        XCTAssertEqual(Prefs.theme(defaults: defaults), .gold)
        XCTAssertEqual(Prefs.symbolVariant(defaults: defaults), .archaic)
        XCTAssertFalse(Prefs.showGuides(defaults: defaults))
        XCTAssertTrue(Prefs.soundEnabled(defaults: defaults))
        enabled.isOn = true
        enabled.sendActions(for: .valueChanged)
        XCTAssertTrue(theme.isEnabled)
        XCTAssertEqual(variant.selectedSegmentIndex, 1)
        sound.isOn = false
        sound.sendActions(for: .valueChanged)
        preview.sendActions(for: .touchUpInside)
        let splash = try XCTUnwrap(window.subviews.compactMap { $0 as? SFLaunchSplashView }.first)
        XCTAssertEqual(splash.accessibilityIdentifier, "launch.preview")
        splash.render(at: 850)
        XCTAssertTrue(root.superview === window)
        root.removeFromSuperview()
        preview.sendActions(for: .touchUpInside)
        XCTAssertNil(controller.presentedViewController)
    }
}
