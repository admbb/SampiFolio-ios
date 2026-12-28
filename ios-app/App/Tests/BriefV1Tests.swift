import XCTest
import UIKit
import SFUIKitDesign
import SFModel
@testable import SFStorage
import SFNotebookFeature
@testable import SampiFolioApp

@MainActor
final class BriefV1Tests: XCTestCase {
    // MARK: - AC-02: Brand Blue Tokens & Ink Palette Unchanged
    func testBrandBlueTokensAndPreservedInkPalette() {
        let light = UITraitCollection(userInterfaceStyle: .light)
        let dark = UITraitCollection(userInterfaceStyle: .dark)

        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        SFDesignTokens.brandAccent.resolvedColor(with: light).getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, 0x00 / 255.0, accuracy: 0.01)
        XCTAssertEqual(g, 0x7A / 255.0, accuracy: 0.01)
        XCTAssertEqual(b, 0xFF / 255.0, accuracy: 0.01)

        SFDesignTokens.brandAccent.resolvedColor(with: dark).getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, 0x40 / 255.0, accuracy: 0.01)
        XCTAssertEqual(g, 0x9C / 255.0, accuracy: 0.01)
        XCTAssertEqual(b, 0xFF / 255.0, accuracy: 0.01)

        SFDesignTokens.primaryFill.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, 0x00 / 255.0, accuracy: 0.01)
        XCTAssertEqual(g, 0x5F / 255.0, accuracy: 0.01)
        XCTAssertEqual(b, 0xCC / 255.0, accuracy: 0.01)

        // Writing ink colors remain unchanged.
        XCTAssertEqual(SFDesignTokens.inkPalette.count, 6)
        XCTAssertEqual(SFDesignTokens.inkPalette.first, 0xFF0F172A)
    }

    // MARK: - AC-05: Legal & Illegal State Machine Transitions + Collapse Memory
    func testStateMachineTransitions() {
        let safe = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let rec = SFFloatingWindowRecord(mode: .expanded, lastExpandedFrame: CGRect(x: 200, y: 120, width: 360, height: 420))

        // First open with no collapse history defaults to free bubble near the window (no auto-dock).
        let firstMin = SFFloatingStateMachine.apply(.minimize(available: safe), to: rec).record
        XCTAssertEqual(firstMin.mode, .bubble)
        XCTAssertEqual(firstMin.lastCollapsedMode, .bubble)
        let firstBubbleCenter = SFFloatingStateMachine.denormalizePoint(firstMin.normalizedBubbleCenter, within: safe)
        XCTAssertEqual(firstBubbleCenter.x, rec.lastExpandedFrame.midX, accuracy: 2.0)
        XCTAssertEqual(firstBubbleCenter.y, rec.lastExpandedFrame.midY, accuracy: 2.0)

        // Bubble A -> expand -> move/resize -> minimize -> returns to Bubble A with resized frame kept.
        let bubbleCenterA = CGPoint(x: 0.14, y: 0.78)
        var bubbleA = SFFloatingWindowRecord(
            mode: .bubble,
            lastCollapsedMode: .bubble,
            normalizedBubbleCenter: bubbleCenterA,
            hasCustomBubbleCenter: true,
            lastExpandedFrame: rec.lastExpandedFrame
        )
        bubbleA = SFFloatingStateMachine.apply(.expand, to: bubbleA).record
        let movedRect = CGRect(x: 520, y: 180, width: 420, height: 460)
        bubbleA = SFFloatingStateMachine.apply(.commitExpandedFrame(movedRect, within: safe, tabBand: nil), to: bubbleA).record
        XCTAssertEqual(bubbleA.lastExpandedFrame, movedRect)
        let backToA = SFFloatingStateMachine.apply(.minimize(available: safe), to: bubbleA).record
        XCTAssertEqual(backToA.mode, .bubble)
        XCTAssertEqual(backToA.normalizedBubbleCenter.x, bubbleCenterA.x, accuracy: 0.001)
        XCTAssertEqual(backToA.normalizedBubbleCenter.y, bubbleCenterA.y, accuracy: 0.001)
        XCTAssertEqual(backToA.lastExpandedFrame, movedRect)

        // Left Tab B -> expand -> move to right half -> minimize -> returns to Left Tab B at same height.
        let tabBand = safe.inset(by: UIEdgeInsets(top: 68, left: 0, bottom: 72, right: 0))
        var tabB = SFFloatingWindowRecord(
            mode: .tab,
            dockSide: .left,
            lastCollapsedMode: .tab,
            lastExpandedFrame: rec.lastExpandedFrame,
            tabEdgeRatio: 0.2
        )
        tabB = SFFloatingStateMachine.apply(.expand, to: tabB).record
        let rightRect = CGRect(x: 580, y: 200, width: 320, height: 380)
        tabB = SFFloatingStateMachine.apply(.commitExpandedFrame(rightRect, within: safe, tabBand: nil), to: tabB).record
        let backToB = SFFloatingStateMachine.apply(.minimize(available: safe), to: tabB).record
        XCTAssertEqual(backToB.mode, .tab)
        XCTAssertEqual(backToB.dockSide, .left)
        XCTAssertEqual(backToB.tabEdgeRatio, 0.2, accuracy: 0.001)

        // Normal -> Maximize -> Minimize -> Expand -> Restore exact preMaximizeFrame.
        let maxed = SFFloatingStateMachine.apply(.toggleMaximize(available: safe), to: backToB).record
        let expMax = SFFloatingStateMachine.apply(.expand, to: maxed).record
        XCTAssertFalse(expMax.isMaximized, "Illegal maximize while tabbed is a no-op")

        let normalMax = SFFloatingStateMachine.apply(.toggleMaximize(available: safe), to: tabB).record
        XCTAssertTrue(normalMax.isMaximized)
        XCTAssertEqual(normalMax.preMaximizeFrame, rightRect)
        // Normal drag/resize while maximized is ignored.
        let ignoredMove = SFFloatingStateMachine.apply(.commitExpandedFrame(CGRect(x: 100, y: 100, width: 300, height: 300), within: safe, tabBand: nil), to: normalMax).record
        XCTAssertTrue(ignoredMove.isMaximized)
        XCTAssertEqual(ignoredMove.preMaximizeFrame, rightRect)

        let minWhileMax = SFFloatingStateMachine.apply(.minimize(available: safe), to: normalMax).record
        XCTAssertEqual(minWhileMax.mode, .tab)
        XCTAssertEqual(minWhileMax.dockSide, .left)
        XCTAssertEqual(minWhileMax.tabEdgeRatio, 0.2, accuracy: 0.001)
        XCTAssertTrue(minWhileMax.isMaximized)
        XCTAssertEqual(minWhileMax.preMaximizeFrame, rightRect)

        // Cancel gesture leaves record untouched.
        let cancelled = SFFloatingStateMachine.apply(.cancelGesture, to: minWhileMax)
        XCTAssertFalse(cancelled.changedMode)
        XCTAssertEqual(cancelled.record, minWhileMax)

        // Expand then restore recovers exact preMaximizeFrame.
        let reExpanded = SFFloatingStateMachine.apply(.expand, to: minWhileMax).record
        XCTAssertEqual(reExpanded.mode, .expanded)
        XCTAssertTrue(reExpanded.isMaximized)
        let restored = SFFloatingStateMachine.apply(.toggleMaximize(available: safe), to: reExpanded).record
        XCTAssertFalse(restored.isMaximized)
        XCTAssertEqual(restored.lastExpandedFrame, rightRect)

        // Pull out to Bubble C or drag Bubble to Right Tab D updates collapse target.
        let pulledToC = SFFloatingStateMachine.apply(
            .tabPanEnded(lockedAxis: .horizontalPullOut, inwardTranslation: 60, inwardVelocity: 100, verticalVelocity: 0, verticalCenter: tabBand.midY, within: safe, tabBand: tabBand),
            to: minWhileMax
        ).record
        XCTAssertEqual(pulledToC.mode, .bubble)
        XCTAssertEqual(pulledToC.lastCollapsedMode, .bubble)
        let dockedD = SFFloatingStateMachine.apply(
            .commitBubbleRelease(center: CGPoint(x: safe.maxX - 20, y: 240), within: safe, tabBand: tabBand),
            to: pulledToC
        ).record
        XCTAssertEqual(dockedD.mode, .tab)
        XCTAssertEqual(dockedD.dockSide, .right)
        XCTAssertEqual(dockedD.lastCollapsedMode, .tab)
    }

    // MARK: - Single PiP Tab Stays at 20%, 50%, 80% Without Auto-Centering
    func testSingleTabPreservesDesiredHeightOnBothSides() {
        let safe = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let tabBand = safe.inset(by: UIEdgeInsets(top: 68, left: 0, bottom: 72, right: 0))
        for side in [SFDockSide.left, .right] {
            for ratio: CGFloat in [0.2, 0.5, 0.8] {
                let expectedCenterY = SFFloatingStateMachine.tabCenterY(forEdgeRatio: ratio, within: tabBand)
                let res = SFFloatingTabLayout.layout(
                    tabs: [SFFloatingTabLayout.TabInput(desiredRatio: ratio, orderIndex: 0)],
                    side: side,
                    within: tabBand
                )
                XCTAssertEqual(res.slots.count, 1)
                let frame = res.slots[0].frame
                XCTAssertEqual(frame.midY, expectedCenterY, accuracy: 1.0, "\(side) ratio \(ratio) must not auto-center")
                XCTAssertEqual(frame.height, SFFloatingThresholds.tabHeight, accuracy: 0.1)
                XCTAssertGreaterThanOrEqual(frame.width, SFFloatingThresholds.minTouchTarget)
                let roundTrip = SFFloatingStateMachine.tabEdgeRatio(forCenterY: frame.midY, within: tabBand)
                XCTAssertEqual(roundTrip, ratio, accuracy: 0.005)
            }
        }
    }

    // MARK: - Multi-Tab Collision Push Only Moves Colliding Neighbors & Reorders Cleanly
    func testMultiTabCollisionPushAndReorder() {
        let tabBand = CGRect(x: 0, y: 68, width: 1024, height: 628)
        // Far-apart tabs stay at exact desired positions without moving each other.
        let spread = SFFloatingTabLayout.layout(
            tabs: [
                .init(desiredRatio: 0.15, orderIndex: 0),
                .init(desiredRatio: 0.5, orderIndex: 1),
                .init(desiredRatio: 0.85, orderIndex: 2)
            ],
            side: .right,
            within: tabBand
        )
        XCTAssertEqual(spread.slots.count, 3)
        for (i, r) in [CGFloat(0.15), 0.5, 0.85].enumerated() {
            let slot = spread.slots.first { $0.index == i }!
            XCTAssertEqual(slot.frame.midY, SFFloatingStateMachine.tabCenterY(forEdgeRatio: r, within: tabBand), accuracy: 1.0)
        }

        // Dragging tab 2 up to collide with tab 1 keeps tab 2 anchored and pushes tab 1 away by >= 8pt gap.
        let draggedY = SFFloatingStateMachine.tabCenterY(forEdgeRatio: 0.48, within: tabBand)
        let pushed = SFFloatingTabLayout.layout(
            tabs: [
                .init(desiredRatio: 0.15, orderIndex: 0),
                .init(desiredRatio: 0.50, orderIndex: 1),
                .init(desiredRatio: 0.48, orderIndex: 2)
            ],
            side: .right,
            within: tabBand,
            preferredIndex: 2
        )
        let s0 = pushed.slots.first { $0.index == 0 }!
        let s1 = pushed.slots.first { $0.index == 1 }!
        let s2 = pushed.slots.first { $0.index == 2 }!
        XCTAssertEqual(s0.frame.midY, SFFloatingStateMachine.tabCenterY(forEdgeRatio: 0.15, within: tabBand), accuracy: 1.0)
        XCTAssertEqual(s2.frame.midY, draggedY, accuracy: 1.0)
        XCTAssertGreaterThanOrEqual(s1.frame.minY - s2.frame.maxY, SFFloatingThresholds.tabSpacing - 0.1)

        // When space returns after overflow, original desired ratio maps right back.
        let compactBand = CGRect(x: 0, y: 68, width: 320, height: 140)
        let overflowed = SFFloatingTabLayout.layout(
            tabs: [.init(desiredRatio: 0.2), .init(desiredRatio: 0.5), .init(desiredRatio: 0.8), .init(desiredRatio: 0.9)],
            side: .left,
            within: compactBand
        )
        XCTAssertFalse(overflowed.overflowIndices.isEmpty)
        let restored = SFFloatingTabLayout.layout(
            tabs: [.init(desiredRatio: 0.2), .init(desiredRatio: 0.5), .init(desiredRatio: 0.8), .init(desiredRatio: 0.9)],
            side: .left,
            within: tabBand
        )
        XCTAssertTrue(restored.overflowIndices.isEmpty)
        XCTAssertEqual(restored.slots.first { $0.index == 2 }!.frame.midY,
                       SFFloatingStateMachine.tabCenterY(forEdgeRatio: 0.8, within: tabBand), accuracy: 1.0)
    }

    // MARK: - AC-06: Exact 27/28/29pt Snap & 39/40/41pt Pull-Out Boundaries
    func testExactThresholdBoundaries() {
        let safe = CGRect(x: 0, y: 0, width: 1000, height: 700)
        XCTAssertEqual(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 27, y: 100, width: 200, height: 200), within: safe), .left)
        XCTAssertNil(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 28, y: 100, width: 200, height: 200), within: safe))
        XCTAssertNil(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 29, y: 100, width: 200, height: 200), within: safe))

        XCTAssertEqual(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 773, y: 100, width: 200, height: 200), within: safe), .right)
        XCTAssertNil(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 772, y: 100, width: 200, height: 200), within: safe))
        XCTAssertNil(SFFloatingStateMachine.snapSideIfWithinThreshold(frame: CGRect(x: 771, y: 100, width: 200, height: 200), within: safe))

        XCTAssertFalse(SFFloatingStateMachine.shouldPullTabToBubble(inwardDelta: 39))
        XCTAssertFalse(SFFloatingStateMachine.shouldPullTabToBubble(inwardDelta: 40))
        XCTAssertTrue(SFFloatingStateMachine.shouldPullTabToBubble(inwardDelta: 41))
    }

    // MARK: - Three-Stage Expanded Window Edge Park vs Overhang Hide
    func testExpandedWindowThreeStageEdgeSnapAndHide() {
        let safe = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let padX = min(8, safe.width * 0.04)
        let initial = SFFloatingWindowRecord(
            mode: .expanded,
            dockSide: .left,
            lastCollapsedMode: .tab,
            lastExpandedFrame: CGRect(x: 300, y: 120, width: 260, height: 300)
        )

        // 1. Free zone (>= 28pt from both edges): stays expanded, no edge snap.
        let freeRect = CGRect(x: 300, y: 120, width: 260, height: 300)
        let freeOut = SFFloatingStateMachine.apply(.commitExpandedFrame(freeRect, within: safe, tabBand: nil), to: initial)
        XCTAssertEqual(freeOut.record.mode, .expanded)
        XCTAssertFalse(freeOut.snappedToEdge)
        XCTAssertFalse(freeOut.changedMode)

        // 2. Right park zone: 10pt from right edge -> stays expanded and magnet-parks cleanly.
        let nearRight = CGRect(x: safe.maxX - 260 - 10, y: 120, width: 260, height: 300)
        let nearRightOut = SFFloatingStateMachine.apply(.commitExpandedFrame(nearRight, within: safe, tabBand: nil), to: initial)
        XCTAssertEqual(nearRightOut.record.mode, .expanded)
        XCTAssertFalse(nearRightOut.changedMode)
        XCTAssertTrue(nearRightOut.snappedToEdge)
        XCTAssertEqual(nearRightOut.record.lastExpandedFrame.maxX, safe.maxX - padX, accuracy: 0.01)

        // 3. Right overhang <= 24pt (20pt overhang) -> still parks expanded, does NOT hide.
        let mildRightOver = CGRect(x: safe.maxX - 260 + 20, y: 120, width: 260, height: 300)
        let mildRightOut = SFFloatingStateMachine.apply(.commitExpandedFrame(mildRightOver, within: safe, tabBand: nil), to: initial)
        XCTAssertEqual(mildRightOut.record.mode, .expanded)
        XCTAssertFalse(mildRightOut.changedMode)
        XCTAssertTrue(mildRightOut.snappedToEdge)
        XCTAssertEqual(mildRightOut.record.lastExpandedFrame.maxX, safe.maxX - padX, accuracy: 0.01)

        // 4. Right overhang == 24pt boundary -> still parks expanded.
        let exactRightOver = CGRect(x: safe.maxX - 260 + 24, y: 120, width: 260, height: 300)
        let exactRightOut = SFFloatingStateMachine.apply(.commitExpandedFrame(exactRightOver, within: safe, tabBand: nil), to: initial)
        XCTAssertEqual(exactRightOut.record.mode, .expanded)
        XCTAssertFalse(exactRightOut.changedMode)

        // 5. Right overhang > 24pt (25pt overhang) -> collapses to right edge tab.
        let hideRight = CGRect(x: safe.maxX - 260 + 25, y: 120, width: 260, height: 300)
        let hideRightOut = SFFloatingStateMachine.apply(.commitExpandedFrame(hideRight, within: safe, tabBand: nil), to: initial)
        XCTAssertEqual(hideRightOut.record.mode, .tab)
        XCTAssertEqual(hideRightOut.record.dockSide, .right)
        XCTAssertTrue(hideRightOut.snappedToEdge)
        XCTAssertTrue(hideRightOut.changedMode)

        // 6. Left symmetric park (20pt overhang) & hide (25pt overhang).
        let mildLeftOver = CGRect(x: safe.minX - 20, y: 120, width: 260, height: 300)
        let mildLeftOut = SFFloatingStateMachine.apply(.commitExpandedFrame(mildLeftOver, within: safe, tabBand: nil), to: initial)
        XCTAssertEqual(mildLeftOut.record.mode, .expanded)
        XCTAssertFalse(mildLeftOut.changedMode)
        XCTAssertTrue(mildLeftOut.snappedToEdge)
        XCTAssertEqual(mildLeftOut.record.lastExpandedFrame.minX, safe.minX + padX, accuracy: 0.01)

        let hideLeft = CGRect(x: safe.minX - 25, y: 120, width: 260, height: 300)
        let hideLeftOut = SFFloatingStateMachine.apply(.commitExpandedFrame(hideLeft, within: safe, tabBand: nil), to: initial)
        XCTAssertEqual(hideLeftOut.record.mode, .tab)
        XCTAssertEqual(hideLeftOut.record.dockSide, .left)
        XCTAssertTrue(hideLeftOut.snappedToEdge)
        XCTAssertTrue(hideLeftOut.changedMode)

        // 7. Bubble release < 28pt still docks cleanly to edge tab.
        let bubbleRec = SFFloatingWindowRecord(mode: .bubble, lastCollapsedMode: .bubble)
        let bubbleDocked = SFFloatingStateMachine.apply(
            .commitBubbleRelease(center: CGPoint(x: safe.maxX - 30, y: 240), within: safe, tabBand: nil),
            to: bubbleRec
        )
        XCTAssertEqual(bubbleDocked.record.mode, .tab)
        XCTAssertEqual(bubbleDocked.record.dockSide, .right)
        XCTAssertTrue(bubbleDocked.changedMode)
    }

    // MARK: - AC-07: Flick vs Slow Pull-Out Mutual Exclusion & Diagonal Guard
    func testFlickAndPullOutNeverCollide() {
        let safe = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let tab = SFFloatingWindowRecord(mode: .tab, dockSide: .right, lastCollapsedMode: .tab)

        // Vertical dominant movement >= 8pt locks to reorder, never expands.
        XCTAssertEqual(SFFloatingStateMachine.resolveTabPanAxis(current: .undecided, inwardDelta: 3, verticalDelta: 10), .verticalReorder)
        let reorder = SFFloatingStateMachine.apply(.tabPanEnded(lockedAxis: .verticalReorder, inwardTranslation: 0, inwardVelocity: 900, verticalVelocity: 200, verticalCenter: 200, within: safe, tabBand: nil), to: tab)
        XCTAssertEqual(reorder.record.mode, .tab)

        // Once dragged past >40pt, even high velocity goes to bubble, NEVER expand.
        let pulled = SFFloatingStateMachine.apply(.tabPanEnded(lockedAxis: .horizontalPullOut, inwardTranslation: 45, inwardVelocity: 900, verticalVelocity: 0, verticalCenter: 200, within: safe, tabBand: nil), to: tab)
        XCTAssertEqual(pulled.record.mode, .bubble)
        XCTAssertEqual(pulled.record.lastCollapsedMode, .bubble)

        // Fast short inward flick (<=40pt, even after horizontal lock!) expands cleanly and keeps tab collapse target.
        let flicked = SFFloatingStateMachine.apply(.tabPanEnded(lockedAxis: .horizontalPullOut, inwardTranslation: 22, inwardVelocity: 700, verticalVelocity: 120, verticalCenter: 200, within: safe, tabBand: nil), to: tab)
        XCTAssertEqual(flicked.record.mode, .expanded)
        XCTAssertEqual(flicked.record.lastCollapsedMode, .tab)

        // Diagonal drag dominated by vertical velocity does NOT flick-expand.
        let diagonal = SFFloatingStateMachine.apply(.tabPanEnded(lockedAxis: .horizontalPullOut, inwardTranslation: 22, inwardVelocity: 700, verticalVelocity: 900, verticalCenter: 200, within: safe, tabBand: nil), to: tab)
        XCTAssertEqual(diagonal.record.mode, .tab)
    }

    // MARK: - AC-08: 100x Minimize / Restore Stability
    func testHundredMinimizeRestoreCycles() {
        let orig = CGRect(x: 160, y: 120, width: 380, height: 440)
        var rec = SFFloatingWindowRecord(mode: .expanded, dockSide: .right, lastCollapsedMode: .tab, lastExpandedFrame: orig, tabEdgeRatio: 0.72)
        for _ in 0..<100 {
            rec = SFFloatingStateMachine.apply(.minimize(available: CGRect(x: 0, y: 0, width: 1024, height: 768)), to: rec).record
            XCTAssertEqual(rec.mode, .tab)
            XCTAssertEqual(rec.tabEdgeRatio, 0.72, accuracy: 0.001)
            rec = SFFloatingStateMachine.apply(.expand, to: rec).record
            XCTAssertEqual(rec.mode, .expanded)
            XCTAssertEqual(rec.lastExpandedFrame, orig)
        }
    }

    // MARK: - AC-09: Legacy Layout Migration & Extreme Coordinate Recovery
    func testLegacyMigrationAndNaNRecovery() throws {
        let safe = CGRect(x: 0, y: 0, width: 375, height: 320)
        let bad = SFFloatingWindowRecord.migratingLegacy(frame: CGRect(x: .nan, y: -.infinity, width: 9999, height: -50))
        let clamped = SFFloatingStateMachine.clampExpanded(bad.lastExpandedFrame, within: safe)
        XCTAssertTrue(SFFloatingWindowRecord.isValidFiniteRect(clamped))
        XCTAssertTrue(safe.contains(clamped))

        // Legacy JSON missing lastCollapsedMode infers from existing mode.
        let legacyBubble = Data(#"{"schemaVersion":2,"mode":"bubble","dockSide":"left","normalizedBubbleCenter":[0.2,0.7],"lastExpandedFrame":[[10,20],[300,300]]}"#.utf8)
        let decBubble = try JSONDecoder().decode(SFFloatingWindowRecord.self, from: legacyBubble)
        XCTAssertEqual(decBubble.lastCollapsedMode, .bubble)
        XCTAssertEqual(decBubble.normalizedBubbleCenter.x, 0.2, accuracy: 0.001)

        let legacyTab = Data(#"{"schemaVersion":2,"mode":"tab","dockSide":"left","tabEdgeRatio":0.3,"lastExpandedFrame":[[10,20],[300,300]]}"#.utf8)
        let decTab = try JSONDecoder().decode(SFFloatingWindowRecord.self, from: legacyTab)
        XCTAssertEqual(decTab.lastCollapsedMode, .tab)
        XCTAssertEqual(decTab.dockSide, .left)
        XCTAssertEqual(decTab.tabEdgeRatio, 0.3, accuracy: 0.001)
    }

    // MARK: - AC-10 / AC-12 / AC-15: Tab Metrics, Overflow Grouping & Scene Isolation
    func testTabLayoutOverflowAndSceneIsolation() {
        XCTAssertEqual(SFFloatingThresholds.bubbleSize, 44)
        XCTAssertEqual(SFFloatingThresholds.tabProtrusion, 36)
        XCTAssertEqual(SFFloatingThresholds.tabHeight, 56)
        XCTAssertEqual(SFFloatingThresholds.tabIconSize, 19)
        XCTAssertEqual(SFFloatingThresholds.tabSpacing, 8)

        let compactBand = CGRect(x: 0, y: 68, width: 320, height: 150)
        let res = SFFloatingTabLayout.layout(count: 6, side: .right, within: compactBand)
        XCTAssertNotNil(res.overflowGroupFrame)
        XCTAssertFalse(res.overflowIndices.isEmpty)
        XCTAssertEqual(res.slots.count + res.overflowIndices.count, 6)

        let ws1 = SFFloatingWindowID(workspaceId: "scene-A", kind: .calculator)
        let ws2 = SFFloatingWindowID(workspaceId: "scene-B", kind: .calculator)
        XCTAssertNotEqual(ws1.storageKey, ws2.storageKey)
        let multi1 = SFFloatingWindowID(workspaceId: "scene-A", kind: .refPDF, instanceKey: "a.pdf")
        let multi2 = SFFloatingWindowID(workspaceId: "scene-A", kind: .refPDF, instanceKey: "b.pdf")
        XCTAssertNotEqual(multi1.storageKey, multi2.storageKey)
    }

    // MARK: - Shared 11 Templates Render Distinctly & Legacy .txt Is Never Modified
    func testAllElevenPaperTemplatesDistinctAndLegacyTxtPreserved() throws {
        XCTAssertEqual(SFPaperStyle.allCases.count, 11)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        var hashes: [Data] = []
        for style in SFPaperStyle.allCases {
            let preview = SFPaperPatternView(frame: CGRect(x: 0, y: 0, width: 96, height: 72))
            preview.style = style
            preview.theme = .pureWhite
            let img = UIGraphicsImageRenderer(bounds: preview.bounds, format: format).image { _ in
                preview.layer.render(in: UIGraphicsGetCurrentContext()!)
            }
            let data = try XCTUnwrap(img.pngData())
            hashes.append(data)
        }
        XCTAssertEqual(Set(hashes).count, 11, "All 11 paper styles must render visually distinct patterns")

        // Verify pure handwriting scratchpad never deletes or modifies historical .txt file.
        let ws = "test-preserve-txt-\(UUID().uuidString)"
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("SampiFolioScratchpad", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacyTxt = dir.appendingPathComponent("\(ws).txt")
        let expected = Data("KEEP_HISTORICAL_TEXT_12345".utf8)
        try expected.write(to: legacyTxt)
        defer {
            try? FileManager.default.removeItem(at: legacyTxt)
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(ws).drawing"))
        }

        let vc = HandwritingScratchpadViewController(workspaceKey: ws, initialPaperStyle: .polar)
        vc.loadViewIfNeeded()
        vc.persistNow()
        XCTAssertEqual(try Data(contentsOf: legacyTxt), expected)
    }

    // MARK: - Brief v2: 224pt 4-Layer Brush Wheel Geometry & Polar Hit Arbitration
    func testBrushWheelLockedGeometryAndHitArbitration() {
        XCTAssertEqual(SFBrushWheelGeometry.discRadius, 224, accuracy: 0.1)
        XCTAssertEqual(SFBrushWheelGeometry.outerRadius, 192, accuracy: 0.1)
        XCTAssertEqual(SFBrushWheelGeometry.arcRadius, 160, accuracy: 0.1)
        XCTAssertEqual(SFBrushWheelGeometry.innerRadius, 127, accuracy: 0.1)
        XCTAssertEqual(SFBrushWheelGeometry.outerDiameter, 30, accuracy: 0.1)
        XCTAssertEqual(SFBrushWheelGeometry.innerDiameter, 32, accuracy: 0.1)
        XCTAssertEqual(SFBrushWheelGeometry.outerAnglesDeg.count, 8)
        XCTAssertEqual(SFBrushWheelGeometry.arcSegments.count, 5)

        let expectedWidths: [CGFloat] = [2.0, 3.2, 4.6, 6.2, 8.0]
        let expectedStarts: [CGFloat] = [8.0, 23.7, 39.4, 55.1, 70.8]
        let expectedEnds: [CGFloat] = [19.2, 34.9, 50.6, 66.3, 82.0]
        let expectedClearances: [CGFloat] = [16.0, 15.4, 14.7, 13.9, 13.0]
        for (i, seg) in SFBrushWheelGeometry.arcSegments.enumerated() {
            XCTAssertEqual(seg.strokeWidth, expectedWidths[i], accuracy: 0.1)
            XCTAssertEqual(seg.startDeg, expectedStarts[i], accuracy: 0.1)
            XCTAssertEqual(seg.endDeg, expectedEnds[i], accuracy: 0.1)
            XCTAssertEqual(seg.radialClearance, expectedClearances[i], accuracy: 0.1)
        }

        // Exact switching midpoints + hysteresis anti-jitter.
        XCTAssertEqual(SFBrushWheelGeometry.arcStepIndex(forAngleDeg: 21.44, currentStep: nil, hysteresisDeg: 0), 0)
        XCTAssertEqual(SFBrushWheelGeometry.arcStepIndex(forAngleDeg: 21.46, currentStep: nil, hysteresisDeg: 0), 1)
        XCTAssertEqual(SFBrushWheelGeometry.arcStepIndex(forAngleDeg: 22.0, currentStep: 0, hysteresisDeg: 1.0), 0)
        XCTAssertEqual(SFBrushWheelGeometry.arcStepIndex(forAngleDeg: 22.6, currentStep: 0, hysteresisDeg: 1.0), 1)

        let h: CGFloat = 224
        // Band 145..175 wins thickness arc; outside transparent corner returns nil.
        XCTAssertEqual(SFBrushWheelGeometry.hitTarget(at: SFBrushWheelGeometry.polarPoint(radius: 160, angleDeg: 45, height: h), height: h, isEraser: false, eraserMode: 0), .thicknessArc)
        XCTAssertNil(SFBrushWheelGeometry.hitTarget(at: SFBrushWheelGeometry.polarPoint(radius: 230, angleDeg: 45, height: h), height: h, isEraser: false, eraserMode: 0))
        // Stroke eraser disables thickness arc completely.
        XCTAssertNil(SFBrushWheelGeometry.hitTarget(at: SFBrushWheelGeometry.polarPoint(radius: 160, angleDeg: 45, height: h), height: h, isEraser: true, eraserMode: 0))
        XCTAssertEqual(SFBrushWheelGeometry.hitTarget(at: SFBrushWheelGeometry.polarPoint(radius: 160, angleDeg: 45, height: h), height: h, isEraser: true, eraserMode: 1), .thicknessArc)
        // Precision endpoints.
        XCTAssertEqual(SFBrushWheelGeometry.hitTarget(at: SFBrushWheelGeometry.polarPoint(radius: 192, angleDeg: SFBrushWheelGeometry.outerAnglesDeg[0], height: h), height: h, isEraser: false, eraserMode: 0), .pin)
        XCTAssertEqual(SFBrushWheelGeometry.hitTarget(at: SFBrushWheelGeometry.polarPoint(radius: 192, angleDeg: SFBrushWheelGeometry.outerAnglesDeg[7], height: h), height: h, isEraser: false, eraserMode: 0), .settings)
        XCTAssertEqual(SFBrushWheelGeometry.hitTarget(at: SFBrushWheelGeometry.polarPoint(radius: 127, angleDeg: 12, height: h), height: h, isEraser: false, eraserMode: 0), .quickAction(0))
        XCTAssertEqual(SFBrushWheelGeometry.hitTarget(at: SFBrushWheelGeometry.polarPoint(radius: 127, angleDeg: 78, height: h), height: h, isEraser: false, eraserMode: 0), .quickAction(3))
    }

    // MARK: - Brief v2: Shared 4-Slot Swap, Repair & Non-Quantizing Continuous Width
    func testQuickSlotSwapRepairAndContinuousWidthPreservation() {
        let suiteName = "sf-brush-v2-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(SFBrushQuickAction.aiTutor.shortLabel, "AI")
        XCTAssertEqual(SFBrushQuickAction.allCases.count, 6)
        let repaired = SFBrushControlPreferences.sanitizeQuickSlots(["geogebra", "geogebra", "unknown_id"])
        XCTAssertEqual(repaired.count, 4)
        XCTAssertEqual(Set(repaired).count, 4)
        XCTAssertEqual(repaired[0], .geogebra)

        SFBrushControlPreferences.resetQuickSlots(defaults: defaults)
        XCTAssertEqual(SFBrushControlPreferences.quickSlots(defaults: defaults), SFBrushQuickAction.defaultSlots)

        // Setting slot 0 to slot 2's action swaps them cleanly.
        let swapped = SFBrushControlPreferences.setQuickSlot(0, to: .calculator, defaults: defaults)
        XCTAssertEqual(swapped[0], .calculator)
        XCTAssertEqual(swapped[2], .formulaLibrary)

        // Continuous width 3.2px stays 3.2px across sync & color changes.
        let wheel = BrushQuickWheelView(frame: CGRect(x: 0, y: 0, width: 224, height: 224))
        var b = SFBrushState()
        b.tool = .pen
        b.width = 3.2
        wheel.syncBrush(b)
        XCTAssertEqual(SFBrushWidthScale.nearestStepIndex(for: 3.2, tool: .pen), 2)
        b.colorARGB = 0xFFDC2626
        wheel.syncBrush(b)
        XCTAssertEqual(b.width, 3.2, accuracy: 0.001)
    }

    // MARK: - Brief v2: Movable Capsule Bar Widths, Separators, Border Grab & Normalized Center
    func testFloatingGlassBarGeometryAndNormalization() {
        XCTAssertEqual(SFBrushBarGeometry.naturalWidth(showQuick: true, showPinSettings: true), 748, accuracy: 0.1)
        XCTAssertEqual(SFBrushBarGeometry.separatorCount(showQuick: true, showPinSettings: true), 3)
        XCTAssertEqual(SFBrushBarGeometry.naturalWidth(showQuick: true, showPinSettings: false), 644, accuracy: 0.1)
        XCTAssertEqual(SFBrushBarGeometry.separatorCount(showQuick: true, showPinSettings: false), 2)
        XCTAssertEqual(SFBrushBarGeometry.naturalWidth(showQuick: false, showPinSettings: true), 556, accuracy: 0.1)
        XCTAssertEqual(SFBrushBarGeometry.separatorCount(showQuick: false, showPinSettings: true), 2)
        XCTAssertEqual(SFBrushBarGeometry.naturalWidth(showQuick: false, showPinSettings: false), 452, accuracy: 0.1)
        XCTAssertEqual(SFBrushBarGeometry.separatorCount(showQuick: false, showPinSettings: false), 1)

        let size = CGSize(width: 748, height: 52)
        // Outer 6pt border triggers drag; interior buttons do not.
        XCTAssertTrue(SFBrushBarGeometry.isPointOnCapsuleBorder(CGPoint(x: 374, y: 2), size: size))
        XCTAssertTrue(SFBrushBarGeometry.isPointOnCapsuleBorder(CGPoint(x: 374, y: 50), size: size))
        XCTAssertTrue(SFBrushBarGeometry.isPointOnCapsuleBorder(CGPoint(x: 3, y: 26), size: size))
        XCTAssertTrue(SFBrushBarGeometry.isPointOnCapsuleBorder(CGPoint(x: 745, y: 26), size: size))
        XCTAssertFalse(SFBrushBarGeometry.isPointOnCapsuleBorder(CGPoint(x: 374, y: 26), size: size))

        // Normalized round-trip stays within <= 1pt.
        let safe = CGRect(x: 0, y: 24, width: 1024, height: 744)
        let arbitrary = CGPoint(x: 420, y: 280)
        let norm = SFBrushBarGeometry.normalizeCenter(arbitrary, barSize: size, within: safe)
        let back = SFBrushBarGeometry.denormalizeCenter(norm, barSize: size, within: safe)
        XCTAssertEqual(back.x, arbitrary.x, accuracy: 1.0)
        XCTAssertEqual(back.y, arbitrary.y, accuracy: 1.0)

        let upright = SFBrushBarGeometry.naturalSize(vertical: true, isEraser: false, showQuick: true, showPinSettings: true)
        for point in [CGPoint(x: 512, y: 396), CGPoint(x: 782, y: 396)] {
            let stored = SFBrushBarGeometry.normalizeCenter(point, barSize: upright, within: safe)
            let restored = SFBrushBarGeometry.denormalizeCenter(stored, barSize: upright, within: safe)
            XCTAssertEqual(restored.x, point.x, accuracy: 0.01)
            XCTAssertEqual(restored.y, point.y, accuracy: 0.01)
        }

        // Zero-span fallback centers safely without NaN.
        let tiny = CGRect(x: 0, y: 0, width: 400, height: 50)
        let zNorm = SFBrushBarGeometry.normalizeCenter(CGPoint(x: CGFloat.nan, y: CGFloat.infinity), barSize: size, within: tiny)
        XCTAssertEqual(zNorm, CGPoint(x: 0.5, y: 0.5))
    }

    // MARK: - AC-24: Async Task Provenance Guard
    func testAsyncTaskContextRejectsStaleTarget() {
        let rev = UUID()
        let ctx = SFAsyncTaskContext(workspaceId: "w1", notebookId: "nb1", pageId: "p1", requestId: UUID(), revision: rev)
        XCTAssertTrue(ctx.matches(workspaceId: "w1", notebookId: "nb1", pageId: "p1", revision: rev))
        XCTAssertFalse(ctx.matches(workspaceId: "w1", notebookId: "nb2", pageId: "p1"))
        XCTAssertFalse(ctx.matches(workspaceId: "w1", notebookId: "nb1", pageId: "p2"))
        XCTAssertFalse(ctx.matches(workspaceId: "w1", notebookId: "nb1", pageId: "p1", revision: UUID()))
    }

    // MARK: - AC-33: Safe Legacy Problem Migration & Backup
    func testLegacyProblemMigrationCreatesBackup() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sf-prob-mig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = NotebookLibraryStore(rootURL: tmp)
        let nbId = "legacy-book"
        let legacyURL = tmp.appendingPathComponent("problems-\(nbId).json")
        let legacyJSON = """
        [{"id":"p1","title":"求导","knowledgeTag":"导数","difficulty":4,"isMistake":true,"stage":"高中","pageIndex":2,"answerHint":"SECRET_HINT_999"}]
        """
        try Data(legacyJSON.utf8).write(to: legacyURL)

        let loaded = store.loadProblems(notebookId: nbId)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].answerHint, "SECRET_HINT_999")
        XCTAssertEqual(loaded[0].effectiveTags, ["导数"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyURL.path + ".v1.bak"))
    }

    // MARK: - AC-36 / AC-37: Handout PDF Pagination & Student Edition Answer Isolation
    func testHandoutPDFPaginationAndStudentEditionHidesAnswers() {
        let probs = (1...3).map { i in
            SFProblemMeta(
                id: "q\(i)",
                title: "测试题目 \(i)",
                knowledgeTag: "函数",
                difficulty: i,
                isMistake: i == 1,
                stage: .example,
                pageIndex: 0,
                answerHint: "HINT_SECRET_\(i)",
                answer: "ANSWER_SECRET_\(i)",
                solution: "SOLUTION_SECRET_\(i)"
            )
        }
        let studentData = HandoutPDFGenerator.generatePDF(
            problems: probs,
            imageLoader: { _ in nil },
            options: HandoutPDFGenerator.HandoutOptions(problemsPerPage: 2, isTeacherEdition: false, title: "随堂练习", includeSolutions: false)
        )
        XCTAssertGreaterThan(studentData.count, 500)
        guard let studentProvider = CGDataProvider(data: studentData as CFData),
              let studentDoc = CGPDFDocument(studentProvider) else {
            return XCTFail("Invalid student PDF")
        }
        XCTAssertEqual(studentDoc.numberOfPages, 2)
        let rawStudent = String(decoding: studentData, as: UTF8.self)
        for i in 1...3 {
            XCTAssertFalse(rawStudent.contains("ANSWER_SECRET_\(i)"))
            XCTAssertFalse(rawStudent.contains("SOLUTION_SECRET_\(i)"))
            XCTAssertFalse(rawStudent.contains("HINT_SECRET_\(i)"))
        }

        let teacherData = HandoutPDFGenerator.generatePDF(
            problems: probs,
            imageLoader: { _ in nil },
            options: HandoutPDFGenerator.HandoutOptions(problemsPerPage: 2, isTeacherEdition: true, title: "教师讲义", includeSolutions: true)
        )
        guard let teacherProvider = CGDataProvider(data: teacherData as CFData),
              let teacherDoc = CGPDFDocument(teacherProvider) else {
            return XCTFail("Invalid teacher PDF")
        }
        XCTAssertEqual(teacherDoc.numberOfPages, 2)
    }
}
