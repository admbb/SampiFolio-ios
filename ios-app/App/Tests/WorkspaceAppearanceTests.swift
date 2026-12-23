import UIKit
import XCTest
@testable import SampiFolioApp

@MainActor
final class WorkspaceAppearanceTests: XCTestCase {
    private func descendants(_ root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap { descendants($0) }
    }

    func testNativeMaterialsAndWheelInteraction() throws {
        let quick = QuickActionWheelView(frame: CGRect(x: 0, y: 0, width: 196, height: 392))
        let brush = BrushQuickWheelView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        quick.setExpanded(true)
        brush.setExpanded(true)
        let hosts: [UIView] = [
            quick, brush, WorkspaceTopLeftPill(), WorkspaceTopRightPill(), WorkspacePagePill(),
            PerformanceHUDView(), ScratchpadDrawerView(), MovableToolDockView(), SideDockedPanelHostView()
        ]
        for host in hosts {
            let material = try XCTUnwrap(descendants(host).compactMap { $0 as? UIVisualEffectView }.first,
                                         "Missing material on \(type(of: host))")
            #if compiler(>=6.2)
            if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
                XCTAssertTrue(material.effect is UIGlassEffect, "\(type(of: host))")
            }
            #endif
        }
        quick.layoutIfNeeded()
        XCTAssertNil(quick.hitTest(CGPoint(x: 2, y: 2), with: nil))
        let actions = descendants(quick).compactMap { $0 as? UIButton }
        for title in ["图片", "公式", "绘图", "几何", "视频", "转式", "转字", "AI", "计算"] {
            let button = try XCTUnwrap(actions.first { $0.accessibilityLabel == title })
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: quick)
            XCTAssertTrue(quick.hitTest(point, with: nil) === button, title)
        }
        quick.setExpanded(false)
        XCTAssertNil(quick.hitTest(CGPoint(x: 40, y: 196), with: nil))
    }

    func testHubLayoutsAcrossWindowSizes() {
        for controller in [InsertHubViewController() as UIViewController, MoreHubViewController()] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                controller.overrideUserInterfaceStyle = style
                for width: CGFloat in [360, 540, 810] {
                    controller.view.frame = CGRect(x: 0, y: 0, width: width, height: 740)
                    controller.view.layoutIfNeeded()
                    controller.view.layoutIfNeeded()
                    let columns = descendants(controller.view).first { $0.accessibilityIdentifier == "hub.columns" } as? UIStackView
                    XCTAssertEqual(columns?.axis, width == 810 ? .horizontal : .vertical)
                    if width == 360 || width == 810 {
                        let name = controller is InsertHubViewController ? "Insert" : "More"
                        let mode = style == .light ? "light" : "dark"
                        attachPreview(controller.view, name: "\(name)-\(mode)-\(Int(width))")
                    }
                    let buttons = descendants(controller.view).compactMap { $0 as? UIButton }
                    XCTAssertFalse(buttons.isEmpty)
                    for button in buttons where !button.isHidden {
                        XCTAssertLessThanOrEqual(button.bounds.width, width + 1)
                    }
                }
            }
        }
    }

    func testDockReflowsWithoutChangingPreferredEdge() {
        let key = "sf.dock.edge"
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }
        for edge in [SFDockEdge.left, .right, .top, .bottom] {
            defaults.set(edge.rawValue, forKey: key)
            let dock = MovableToolDockView()
            for width: CGFloat in [320, 375, 744, 1024, 1366] {
                for height: CGFloat in [360, 768] {
                    let safe = CGRect(x: 0, y: 24, width: width, height: height)
                    for open in [false, true, false] {
                        dock.fit(in: safe, avoidTopLeft: 68, avoidTopRight: 114,
                                 avoidBottomLeft: 280, avoidBottomRight: 210, topOffset: 68,
                                 rightClearance: 42, rightPanelOpen: open)
                        XCTAssertTrue(safe.contains(dock.frame))
                        XCTAssertEqual(dock.edge, edge)
                        if edge == .right {
                            if open || height == 360 { XCTAssertEqual(dock.stack.axis, .horizontal) }
                            else { XCTAssertLessThanOrEqual(dock.frame.maxX, safe.maxX - 44) }
                        }
                    }
                }
            }
        }
    }

    func testMetricsAvoidSecondToolbarRow() {
        let hud = PerformanceHUDView(frame: CGRect(x: 12, y: 68, width: 270, height: 48))
        let safe = CGRect(x: 0, y: 0, width: 320, height: 640)
        let dock = CGRect(x: 10, y: 78, width: 300, height: 50)
        let anchor = hud.frame.origin
        hud.position(from: anchor, within: safe, avoiding: dock)
        XCTAssertFalse(hud.frame.intersects(dock))
        XCTAssertTrue(safe.contains(hud.frame))
        hud.position(from: anchor, within: safe, avoiding: .null)
        XCTAssertEqual(hud.frame.origin, anchor)
    }

    func testBrushTargetsAndCollapsedShortcut() throws {
        let brush = BrushQuickWheelView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        brush.setExpanded(true)
        brush.layoutIfNeeded()
        let swatch = try XCTUnwrap(descendants(brush).first { $0.accessibilityLabel == "蓝色" })
        let point = swatch.convert(CGPoint(x: swatch.bounds.midX, y: swatch.bounds.midY + 15), to: brush)
        XCTAssertTrue(brush.hitTest(point, with: nil) === swatch)
        let wheel = QuickActionWheelView(frame: CGRect(x: 0, y: 0, width: 196, height: 392))
        wheel.setExpanded(false)
        wheel.layoutIfNeeded()
        XCTAssertEqual(wheel.hitTest(CGPoint(x: 155, y: 196), with: nil)?.accessibilityLabel, "展开快捷转盘")
    }

    private func attachPreview(_ view: UIView, name: String) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
