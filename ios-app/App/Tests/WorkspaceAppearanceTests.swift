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
                    let buttons = descendants(controller.view).compactMap { $0 as? UIButton }
                    XCTAssertFalse(buttons.isEmpty)
                    for button in buttons where !button.isHidden {
                        XCTAssertLessThanOrEqual(button.bounds.width, width + 1)
                    }
                }
            }
        }
    }
}
