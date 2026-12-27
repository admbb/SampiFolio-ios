import XCTest
import UIKit
import SFUIKitDesign
@testable import SampiFolioApp

@MainActor
final class FloatingWindowCoordinatorTests: XCTestCase {
    private func makeCoordinator(_ host: UIViewController) -> FloatingWindowCoordinator {
        host.view = UIView(frame: CGRect(x: 0, y: 0, width: 1100, height: 800))
        return FloatingWindowCoordinator(workspaceId: UUID().uuidString, host: host, containerView: host.view)
    }

    private func clearLayout(_ ids: SFFloatingWindowID...) {
        for id in ids { UserDefaults.standard.removeObject(forKey: "sf.floating.v2." + id.storageKey) }
    }

    func testDelayedCloseAndDetachedControlsCannotCloseReplacement() throws {
        let host = UIViewController()
        let coordinator = makeCoordinator(host)
        var replies: [@MainActor (Bool) -> Void] = []
        weak var original: UIViewController?
        var cleanups = 0
        let id = coordinator.openOrRecall(kind: .scratchpad, onBeforeClose: { replies.append($0) },
                                          onCloseCleanup: { controller in
            XCTAssertTrue(controller === original)
            XCTAssertNil(controller.parent)
            cleanups += 1
        }) {
            let vc = UIViewController()
            original = vc
            return vc
        }
        defer { clearLayout(id) }
        let shell = try XCTUnwrap(coordinator.entries[id]?.windowView)
        coordinator.requestClose(id)
        coordinator.requestClose(id)
        XCTAssertEqual(replies.count, 1)
        let first = try XCTUnwrap(replies.first)
        first(false)
        coordinator.requestClose(id)
        first(true)
        XCTAssertTrue(coordinator.isOpen(id))
        XCTAssertEqual(replies.count, 2)
        coordinator.forceClose(id)
        XCTAssertEqual(cleanups, 1)
        XCTAssertTrue(host.children.isEmpty)
        XCTAssertNil(shell.superview)
        let replacement = UIViewController()
        coordinator.openOrRecall(kind: .scratchpad) { replacement }
        replies.last?(true)
        shell.onRequestClose?(id)
        XCTAssertTrue(coordinator.entries[id]?.controller === replacement)
        XCTAssertEqual(host.children.count, 1)
        coordinator.forceClose(id)
        XCTAssertEqual(cleanups, 1)
    }

    func testReentrantCreationFocusAndLayoutRestoration() throws {
        let host = UIViewController()
        let coordinator = makeCoordinator(host)
        var visibility: [Bool] = []
        let id = coordinator.openOrRecall(kind: .calculator, onVisibilityChanged: { visibility.append($0) }) {
            coordinator.openOrRecall(kind: .calculator) { XCTFail("Duplicate controller"); return UIViewController() }
            return UIViewController()
        }
        let second = coordinator.openOrRecall(kind: .graph) { UIViewController() }
        defer { clearLayout(id, second) }
        let shell = try XCTUnwrap(coordinator.entries[id]?.windowView)
        coordinator.openOrRecall(kind: .calculator) { XCTFail("Recreated on recall"); return UIViewController() }
        XCTAssertTrue(host.view.subviews.last === shell)
        coordinator.collapseToTab(id, side: .left)
        let tab = try XCTUnwrap(coordinator.entries[id]?.tabView)
        var expands = 0
        coordinator.setCustomLifecycleHandlers(for: id, onCustomExpand: { _ in expands += 1; return false }, onCustomMinimize: nil)
        coordinator.expand(id)
        XCTAssertEqual(expands, 1)
        coordinator.minimize(id)
        tab.onTapExpand?(id)
        XCTAssertEqual(coordinator.entries[id]?.record.mode, .tab)
        coordinator.resetLayouts()
        XCTAssertEqual(visibility, [true, false, true, false, true])
        XCTAssertEqual(host.children.count, 2)
        coordinator.setExternallyDocked(true, for: id)
        XCTAssertTrue(shell.isHidden)
        host.view.frame.size = CGSize(width: 420, height: 380)
        coordinator.setExternallyDocked(false, for: id)
        XCTAssertFalse(shell.isHidden)
        XCTAssertTrue(host.view.bounds.contains(shell.frame))
        coordinator.closeAll()
        XCTAssertTrue(host.children.isEmpty)
        XCTAssertEqual(coordinator.activeCount, 0)
    }
}
