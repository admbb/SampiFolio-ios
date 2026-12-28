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
        XCTAssertTrue(Prefs.showGuides(defaults: defaults))
        XCTAssertFalse(Prefs.soundEnabled(defaults: defaults))
        Prefs.setEnabled(false, defaults: defaults)
        Prefs.setTheme(.gold, defaults: defaults)
        Prefs.setShowGuides(false, defaults: defaults)
        Prefs.setSoundEnabled(true, defaults: defaults)
        XCTAssertFalse(Prefs.isEnabled(defaults: defaults))
        XCTAssertEqual(Prefs.theme(defaults: defaults), .gold)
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

    @MainActor func testPersistentLayersAndEarlyRemoval() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 512))
        let splash = SFLaunchSplashView.present(in: window, reduceMotion: false, defaults: try isolatedDefaults())
        window.layoutIfNeeded()
        XCTAssertEqual(splash.frame, window.bounds)
        func tree(_ root: CALayer) -> [CALayer] {
            [root] + (root.sublayers ?? []).flatMap { tree($0) }
        }

        splash.render(at: 0)
        let layers = tree(splash.layer)
        let page = try XCTUnwrap(layers.first { $0.name == "launch.front" } as? CAGradientLayer)
        let tip = try XCTUnwrap(layers.first { $0.name == "launch.keraia" })
        let dots = try XCTUnwrap(layers.first { $0.name == "launch.dots" })
        let ribbons = layers.filter { ($0.mask as? CAShapeLayer)?.strokeColor != nil }
        let masks = ribbons.compactMap { $0.mask as? CAShapeLayer }
        XCTAssertEqual(masks.count, 3)
        XCTAssertTrue(ribbons.allSatisfy { $0.contents != nil })
        XCTAssertTrue(masks.allSatisfy { $0.path != nil && $0.strokeEnd == 0 })
        for (ribbon, mask) in zip(ribbons, masks) {
            // Hosts are centered on the mark. Mask positions are in the host's local coordinates.
            XCTAssertEqual(ribbon.position, .zero)
            XCTAssertEqual(mask.frame, ribbon.bounds)
            XCTAssertEqual(mask.bounds, ribbon.bounds)
            XCTAssertEqual(mask.position, CGPoint(x: ribbon.bounds.midX, y: ribbon.bounds.midY))
            XCTAssertTrue(CATransform3DIsIdentity(mask.transform))
            let path = try XCTUnwrap(mask.path)
            XCTAssertTrue(mask.bounds.contains(path.boundingBoxOfPath.insetBy(dx: -mask.lineWidth / 2,
                                                                             dy: -mask.lineWidth / 2)))
        }
        XCTAssertEqual(layers.filter { $0.shadowPath != nil }.count, 3)
        XCTAssertEqual(page.opacity, 0)
        let initial = page.transform

        splash.render(at: 320)
        XCTAssertGreaterThan(page.opacity, 0)
        XCTAssertFalse(CATransform3DEqualToTransform(initial, page.transform))
        let midway = page.transform
        XCTAssertTrue(masks.allSatisfy { $0.strokeEnd > 0 && $0.strokeEnd < 1 })
        XCTAssertEqual(tip.opacity, 0)
        let smallTip = tip.transform

        splash.render(at: 540)
        XCTAssertFalse(CATransform3DEqualToTransform(midway, page.transform))
        XCTAssertTrue(masks.allSatisfy { $0.strokeEnd == 1 })
        XCTAssertEqual(tip.opacity, 1)
        XCTAssertFalse(CATransform3DEqualToTransform(smallTip, tip.transform))
        XCTAssertEqual(dots.opacity, 0)
        splash.render(at: 750)
        XCTAssertGreaterThan(dots.opacity, 0)
        XCTAssertNotNil(dots.contents)
        XCTAssertEqual(tree(splash.layer).map(ObjectIdentifier.init), layers.map(ObjectIdentifier.init))
        for (ribbon, mask) in zip(ribbons, masks) {
            XCTAssertTrue(ribbon.mask === mask)
            XCTAssertTrue(mask.animationKeys()?.isEmpty ?? true)
        }
        splash.removeFromSuperview()
        XCTAssertFalse(splash.displayLinkIsActive)
    }

    @MainActor func testVisibleInkGrowthAndFinishedWordmark() throws {
        // At 570 pt wide, one design point is one pixel in our bitmap. The settled mark
        // is 12 pt above the window center. Keep the crop fixed across all four frames.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 570, height: 640))
        window.overrideUserInterfaceStyle = .dark
        let defaults = try isolatedDefaults()
        Prefs.setTheme(.obsidian, defaults: defaults)
        Prefs.setShowGuides(false, defaults: defaults)
        let splash = SFLaunchSplashView.present(in: window, reduceMotion: false, defaults: defaults)
        defer { splash.removeFromSuperview() }
        window.layoutIfNeeded()

        let side = 240
        func displayTree(_ layer: CALayer) {
            layer.displayIfNeeded()
            layer.mask?.displayIfNeeded()
            for child in layer.sublayers ?? [] { displayTree(child) }
        }
        func frame(_ time: Double) throws -> [UInt8] {
            splash.render(at: time)
            splash.layoutIfNeeded()
            displayTree(splash.layer)
            let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                                 bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: format))
            let half = CGFloat(side) / 2
            context.translateBy(x: half - splash.bounds.midX, y: half + splash.bounds.midY - 12)
            context.scaleBy(x: 1, y: -1)
            splash.layer.render(in: context)
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            return withExtendedLifetime(context) {
                Array(UnsafeBufferPointer(start: bytes, count: side * side * 4))
            }
        }

        // Regions below are relative to the settled mark, independent of the layer paths.
        func count(_ pixels: [UInt8], _ xs: Range<Int>, _ ys: Range<Int>,
                   matching predicate: (Int, Int, Int) -> Bool) -> Int {
            var hits = 0
            for y in ys {
                for x in xs {
                    let i = ((y + side / 2) * side + x + side / 2) * 4
                    if pixels[i + 3] > 220 && predicate(Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2])) {
                        hits += 1
                    }
                }
            }
            return hits
        }
        func ink(_ pixels: [UInt8], _ xs: Range<Int>, _ ys: Range<Int>) -> Int {
            count(pixels, xs, ys) { r, g, b in min(r, g, b) > 150 }
        }
        func changed(_ a: [UInt8], _ b: [UInt8]) -> Int {
            stride(from: 0, to: a.count, by: 4).filter { abs(Int(a[$0]) - Int(b[$0])) > 80 }.count
        }

        let anchor = try frame(0)
        let early = try frame(280)
        let middle = try frame(320)
        let finished = try frame(540)
        XCTAssertGreaterThan(ink(anchor, -10..<10, 0..<24), 25)
        for pixels in [anchor, early, middle, finished] {
            XCTAssertGreaterThan(count(pixels, -110..<110, -110..<110) { r, g, b in max(r, g, b) < 80 }, 10000)
        }
        XCTAssertGreaterThan(changed(anchor, early), 500)
        XCTAssertGreaterThan(changed(early, middle), 100)
        XCTAssertGreaterThan(changed(middle, finished), 150)

        // The right stem starts at 305 ms. Its far end must still be hidden at 320 ms.
        XCTAssertGreaterThan(ink(early, -35..<35, -65 ..< -34), 200)
        XCTAssertEqual(ink(early, 4..<22, -18..<8), 0)
        XCTAssertGreaterThan(ink(middle, 4..<22, -18..<8), 40)
        XCTAssertEqual(ink(middle, -13..<3, 36..<58), 0)
        XCTAssertGreaterThan(ink(finished, -35..<35, -65 ..< -34), 200, "main arch")
        XCTAssertGreaterThan(ink(finished, -46 ..< -23, 12..<55), 100, "left stem")
        XCTAssertGreaterThan(ink(finished, -13..<3, 36..<58), 55, "right stem")
        let keraia = count(finished, 64..<78, -63 ..< -41) { r, _, b in b > 175 && b - r > 60 }
        XCTAssertGreaterThan(keraia, 20, "blue Keraia")
        let wordmark = count(finished, -76..<76, 78..<106) { r, g, b in min(r, g, b) > 95 }
        XCTAssertGreaterThan(wordmark, 60, "SampiFolio wordmark")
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
        XCTAssertNil(find("variant", in: root))
        let guides = try XCTUnwrap(find("guides", in: root) as? UISwitch)
        let sound = try XCTUnwrap(find("sound", in: root) as? UISwitch)
        let preview = try XCTUnwrap(find("preview", in: root) as? UIButton)
        let themes = SFLaunchAnimationTheme.allCases
        let buttons = try themes.map { try XCTUnwrap(find("theme." + $0.rawValue, in: root) as? UIButton) }
        XCTAssertEqual(buttons.count, 4)
        for (choice, tapped) in zip(themes, buttons) {
            tapped.sendActions(for: .touchUpInside)
            XCTAssertEqual(Prefs.theme(defaults: defaults), choice)
            for (option, button) in zip(themes, buttons) {
                XCTAssertFalse(button.isSelected)
                XCTAssertEqual(button.accessibilityTraits.contains(.selected), option == choice)
                let config = try XCTUnwrap(button.configuration)
                XCTAssertEqual(config.title, option.title)
                XCTAssertFalse(option.title.isEmpty)
                XCTAssertNotNil(config.image)
                let foreground = try XCTUnwrap(config.baseForegroundColor)
                let background = try XCTUnwrap(config.background.backgroundColor)
                for style in [UIUserInterfaceStyle.light, .dark] {
                    let traits = UITraitCollection(userInterfaceStyle: style)
                    let fill = background.resolvedColor(with: traits)
                    let text = foreground.resolvedColor(with: traits)
                    XCTAssertEqual(text, UIColor.label.resolvedColor(with: traits))
                    XCTAssertNotEqual(text, fill)
                    XCTAssertEqual(fill.cgColor.alpha, option == choice ? 0.14 : 0, accuracy: 0.01)
                }
            }
        }
        guides.isOn = false
        guides.sendActions(for: .valueChanged)
        sound.isOn = true
        sound.sendActions(for: .valueChanged)
        enabled.isOn = false
        enabled.sendActions(for: .valueChanged)
        let dependents: [UIControl] = [theme, guides, sound, preview]
        for control in dependents {
            XCTAssertFalse(control.isEnabled)
            XCTAssertEqual(control.alpha, control === theme ? 1 : 0.5)
        }
        for (option, button) in zip(themes, buttons) {
            XCTAssertFalse(button.isEnabled)
            XCTAssertEqual(button.configuration?.title, option.title)
        }
        XCTAssertFalse(Prefs.isEnabled(defaults: defaults))
        XCTAssertEqual(Prefs.theme(defaults: defaults), .archival)
        XCTAssertFalse(Prefs.showGuides(defaults: defaults))
        XCTAssertTrue(Prefs.soundEnabled(defaults: defaults))
        enabled.isOn = true
        enabled.sendActions(for: .valueChanged)
        for control in dependents {
            XCTAssertTrue(control.isEnabled)
            XCTAssertEqual(control.alpha, 1)
        }
        XCTAssertTrue(buttons.allSatisfy { $0.isEnabled && !$0.isSelected })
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
