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
        window.overrideUserInterfaceStyle = .dark
        let defaults = try isolatedDefaults()
        Prefs.setTheme(.obsidian, defaults: defaults)
        Prefs.setShowGuides(false, defaults: defaults)

        // Sample the central mark at 1 px/pt, independent of display scale and gamut.
        let side = 128
        func pixels(_ splash: SFLaunchSplashView, at time: Double) throws -> [UInt8] {
            splash.render(at: time)
            splash.layoutIfNeeded()
            splash.layer.sublayers?.forEach { $0.displayIfNeeded() }
            let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                                 bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: format))
            context.translateBy(x: CGFloat(side) / 2 - splash.bounds.midX,
                                y: CGFloat(side) / 2 + splash.bounds.midY)
            context.scaleBy(x: 1, y: -1)
            splash.layer.render(in: context)
            let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            // The opaque obsidian palette separates bright ink from dark paper in red alone.
            return (0..<(side * side)).map { data[$0 * 4] }
        }

        func changed(_ a: [UInt8], _ b: [UInt8]) -> Int {
            zip(a, b).filter { abs(Int($0.0) - Int($0.1)) > 64 }.count
        }

        var marks: [SFLaunchSymbolVariant: [UInt8]] = [:]
        for variant in SFLaunchSymbolVariant.allCases {
            Prefs.setSymbolVariant(variant, defaults: defaults)
            let splash = SFLaunchSplashView.present(in: window, reduceMotion: false, defaults: defaults)
            defer { splash.removeFromSuperview() }
            window.layoutIfNeeded()
            XCTAssertEqual(splash.frame, window.bounds)
            let anchor = try pixels(splash, at: 0)
            for t: Double in [100, 220] { _ = try pixels(splash, at: t) }
            let partial = try pixels(splash, at: 320)
            for t: Double in [340, 440] { _ = try pixels(splash, at: t) }
            marks[variant] = try pixels(splash, at: 480)
            let complete = try pixels(splash, at: 540)
            for frame in [anchor, partial, complete] {
                XCTAssertGreaterThan(frame.filter { $0 > 150 }.count, 30, "\(variant) missing ink")
                XCTAssertGreaterThan(frame.filter { $0 < 80 }.count, 1000, "\(variant) missing paper")
            }
            XCTAssertGreaterThan(changed(anchor, partial), 150)
            XCTAssertGreaterThan(changed(partial, complete), 40)
            XCTAssertGreaterThan(changed(anchor, complete), 200)
            for t: Double in [700, 820] { _ = try pixels(splash, at: t) }
            splash.removeFromSuperview()
            XCTAssertFalse(splash.displayLinkIsActive)
        }
        let math = try XCTUnwrap(marks[.sampi900])
        let archaic = try XCTUnwrap(marks[.archaic])
        XCTAssertGreaterThan(changed(math, archaic), 300)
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
        let dependents: [UIControl] = [theme, variant, guides, sound, preview]
        for control in dependents {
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
        for control in dependents {
            XCTAssertTrue(control.isEnabled)
            XCTAssertEqual(control.alpha, 1)
        }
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
