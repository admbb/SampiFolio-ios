import XCTest
import UIKit
import SFModel
import SFUIKitDesign
import SFAIFeature
import SFMediaWindowFeature
import SFCalculatorFeature
@testable import SampiFolioApp

@MainActor
final class UIKitConsistencyTests: XCTestCase {
    private func all(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { all($0) }
    }

    func testBrowserAtMinimumWidthAndAfterGrowing() throws {
        let frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        let shell = SFFloatingToolWindow(
            id: SFFloatingWindowID(workspaceId: "browser-layout", kind: .web),
            title: "网页资料", record: SFFloatingWindowRecord(mode: .expanded, lastExpandedFrame: frame)
        )
        let browser = FloatingBrowserWindowView(initialURL: nil, frame: frame)
        browser.attachHeader(to: shell)
        let header = browser.headerView
        let address = try XCTUnwrap(header.subviews.first { $0.accessibilityIdentifier == "browser.addressPill" })
        let buttons = header.subviews.compactMap { $0 as? UIButton }
        let bookmark = try XCTUnwrap(buttons.first { $0.accessibilityLabel == "收藏夹与更多" })
        for width in [320, 700, 320] {
            shell.frame.size.width = CGFloat(width)
            shell.setNeedsLayout()
            shell.layoutIfNeeded()
            header.layoutIfNeeded()
            XCTAssertEqual(address.bounds.size, CGSize(width: 34, height: 34))
            XCTAssertTrue(buttons.contains { $0.accessibilityIdentifier == "browser.aa" && !$0.isHidden })
            for button in buttons where !button.isHidden {
                XCTAssertFalse(address.frame.intersects(button.frame))
            }
            XCTAssertLessThanOrEqual(bookmark.frame.maxX, header.bounds.width)
            XCTAssertNotNil(bookmark.menu)
        }
    }

    func testSlidevPaletteRemainsReachableAtMinimumWidth() throws {
        let pill = SFSlidevDrawingPillView(frame: CGRect(x: 0, y: 0, width: 296, height: 44))
        let menu = try XCTUnwrap(all(pill).first { $0.accessibilityIdentifier == "slidev.colorMenu" } as? UIButton)
        for width in [296, 310, 280] {
            pill.frame.size.width = CGFloat(width)
            pill.setNeedsLayout()
            pill.layoutIfNeeded()
            XCTAssertEqual(menu.isHidden, width >= 310)
            XCTAssertEqual(menu.menu?.children.count, SFSlidevDrawingPillView.colorChoices.count)
            for button in [pill.undoButtonForTesting, pill.redoButtonForTesting, pill.clearButtonForTesting] {
                let frame = button.convert(button.bounds, to: pill)
                XCTAssertGreaterThanOrEqual(frame.minX, 0)
                XCTAssertLessThanOrEqual(frame.maxX, pill.bounds.width)
            }
        }
    }

    func testTutorWithAnswerAndLongInputAtMinimumHeight() throws {
        let id = UUID().uuidString
        defer { AssistantConversation.removeSession(for: id) }
        AssistantConversation.session(for: id).latestAnswer = "解析结果"
        let tutor = AITutorViewController()
        tutor.workspaceID = id
        tutor.isEmbedded = true
        tutor.view.frame = CGRect(x: 0, y: 0, width: 280, height: 168)
        tutor.appendOrPrefillPrompt(String(repeating: "继续说明\n", count: 8), focus: false)
        tutor.view.layoutIfNeeded()
        let scroll = try XCTUnwrap(all(tutor.view).first { $0.accessibilityIdentifier == "ai.bodyScroll" } as? UIScrollView)
        XCTAssertTrue(tutor.emptyStateViewForTesting.isHidden)
        XCTAssertGreaterThanOrEqual(tutor.emptyStateViewForTesting.bounds.height, 80)
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        let send = try XCTUnwrap(all(scroll).first { $0.accessibilityIdentifier == "ai.sendStop" })
        XCTAssertLessThanOrEqual(send.convert(send.bounds, to: scroll).maxY, scroll.contentSize.height)
    }

    func testHostedHubsHaveOneDismissControlAndNoInnerBackdrop() {
        let children: [UIViewController] = [
            InsertHubViewController(), MoreHubViewController(), MathToolboxHubViewController(),
            ReferenceShelfViewController(), NewNotebookSheetViewController(mode: .create(defaultStyle: .grid))
        ]
        for child in children {
            let panel = WorkspacePresentationRouter.makeGlassPanel(root: child, width: 460)
            panel.view.frame = CGRect(x: 0, y: 0, width: 600, height: 760)
            panel.view.layoutIfNeeded()
            let views = all(panel.view)
            XCTAssertEqual(views.filter { $0.accessibilityIdentifier == "glass.close" }.count, 1)
            XCTAssertFalse(child.view.subviews.contains { $0 is UIVisualEffectView || $0 is SFGlassMaterialView })
            XCTAssertFalse(child.view.subviews.contains { $0 is UIButton && $0.accessibilityLabel?.hasPrefix("关闭") == true })
            XCTAssertFalse(child.title?.isEmpty ?? true)
            if child is MoreHubViewController {
                XCTAssertTrue(views.contains { $0.accessibilityLabel == "应用设置" })
            }
        }
    }

    func testCalculatorDigitAndSelectedBorderRespondWithoutRebuilding() throws {
        let calc = ScientificCalculatorView(frame: CGRect(x: 0, y: 0, width: 360, height: 520))
        let digit = try XCTUnwrap(all(calc).compactMap { $0 as? UIButton }.first { $0.currentTitle == "7" })
        let fill = try XCTUnwrap(digit.backgroundColor)
        let day = UITraitCollection(userInterfaceStyle: .light)
        let night = UITraitCollection(userInterfaceStyle: .dark)
        XCTAssertNotEqual(fill.resolvedColor(with: day), fill.resolvedColor(with: night))
        let window = UIWindow(frame: calc.frame)
        window.isHidden = false
        defer { window.isHidden = true }
        window.addSubview(calc)
        let count = digit.subviews.count
        SFDesignTokens.setBorder(digit, color: SFDesignTokens.brandAccent, width: 1)
        XCTAssertEqual(count, digit.subviews.count)
        for style in [UIUserInterfaceStyle.light, .dark, .light] {
            window.overrideUserInterfaceStyle = style
            if #available(iOS 17.0, *) {
                window.updateTraitsIfNeeded()
                digit.updateTraitsIfNeeded()
                digit.subviews.forEach { $0.updateTraitsIfNeeded() }
            }
            window.layoutIfNeeded()
            let expected = SFDesignTokens.brandAccent.resolvedColor(with: digit.traitCollection)
            XCTAssertTrue(CFEqual(try XCTUnwrap(digit.layer.borderColor), expected.cgColor))
        }
    }

    func testPrimaryActionContrastInBothAppearances() {
        func luminance(_ color: UIColor, _ traits: UITraitCollection) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            XCTAssertTrue(color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a))
            func linear(_ c: CGFloat) -> Double {
                let v = Double(c)
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            for contrast in [UIAccessibilityContrast.normal, .high] {
                let traits = UITraitCollection(traitsFrom: [
                    UITraitCollection(userInterfaceStyle: style), UITraitCollection(accessibilityContrast: contrast)
                ])
                let fg = luminance(SFDesignTokens.onActionFill, traits)
                for color in [SFDesignTokens.actionFill, SFDesignTokens.actionFillPressed] {
                    let bg = luminance(color, traits)
                    XCTAssertGreaterThanOrEqual((max(fg, bg) + 0.05) / (min(fg, bg) + 0.05), 4.5)
                }
            }
        }
    }

    func testDialogKeyboardActionRequiresSingleExplicitSafeOption() {
        let dialog = SFGlassDialog(title: "设置", message: nil, preferredStyle: .alert)
        dialog.addAction(SFDialogAction(title: "取消", style: .cancel))
        dialog.addAction(SFDialogAction(title: "保存", style: .default, allowsCommandReturn: true))
        XCTAssertTrue(dialog.keyCommands?.contains { $0.input == "\r" && $0.modifierFlags == .command } == true)
        dialog.addAction(SFDialogAction(title: "清空", style: .destructive))
        XCTAssertFalse(dialog.keyCommands?.contains { $0.input == "\r" } == true)
        dialog.loadViewIfNeeded()
        let buttons = all(dialog.view).compactMap { $0 as? UIButton }
        XCTAssertTrue(buttons.contains { $0.accessibilityLabel == "清空" })
        for button in buttons where ["取消", "保存", "清空", "关闭"].contains(button.accessibilityLabel ?? "") {
            XCTAssertTrue(button.isPointerInteractionEnabled)
            XCTAssertNotNil(button.pointerStyleProvider)
        }
    }

    func testCalculatorFooterSwitchesAxisWithoutLosingActions() throws {
        let panel = CalculatorPanelViewController(nibName: nil, bundle: nil)
        let footer = panel.footerBarForTesting
        for width in [280, 700, 280] {
            panel.view.frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: 560)
            panel.view.setNeedsLayout()
            panel.view.layoutIfNeeded()
            panel.view.layoutIfNeeded()
            let stack = try XCTUnwrap(footer.subviews.compactMap { $0 as? UIStackView }.first)
            XCTAssertEqual(stack.arrangedSubviews.count, 3)
            XCTAssertEqual(stack.axis, width < 300 || panel.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal)
            for item in stack.arrangedSubviews {
                XCTAssertGreaterThanOrEqual(item.bounds.width + 1, item.intrinsicContentSize.width)
            }
        }
    }

    func testDenseButtonsRespectNeighboursAndSlidersClamp() {
        let row = UIView(frame: CGRect(x: 0, y: 0, width: 80, height: 44))
        let left = SFDesignTokens.compactButton()
        let right = SFDesignTokens.compactButton()
        left.frame = CGRect(x: 8, y: 10, width: 24, height: 24)
        right.frame = CGRect(x: 38, y: 10, width: 24, height: 24)
        row.addSubview(left)
        row.addSubview(right)
        XCTAssertTrue(row.hitTest(CGPoint(x: 33, y: 6), with: nil) === left)
        XCTAssertTrue(row.hitTest(CGPoint(x: 37, y: 6), with: nil) === right)
        let size = BrushTrackSlider(frame: .zero)
        let opacity = OpacityGradientSlider(frame: .zero)
        size.value = size.maximumValue
        size.accessibilityIncrement()
        XCTAssertEqual(size.value, size.maximumValue)
        size.accessibilityDecrement()
        XCTAssertLessThan(size.value, size.maximumValue)
        opacity.value = opacity.minimumValue
        opacity.accessibilityDecrement()
        XCTAssertEqual(opacity.value, opacity.minimumValue)
        XCTAssertTrue(opacity.accessibilityTraits.contains(.adjustable))
    }
}
