import XCTest
import UIKit
import SFModel

/// Run on iPadOS 16 and the current target to verify UIKit resolves the inventory.
final class SFSymbolInventoryTests: XCTestCase {
    private let iOS16Symbols = [
        "airplayvideo",
        "arrow.counterclockwise",
        "arrow.down.circle",
        "arrow.down.right.and.arrow.up.left",
        "arrow.up.left.and.arrow.down.right",
        "arrow.up.right",
        "arrow.uturn.backward",
        "arrow.uturn.forward",
        "bookmark",
        "bookmark.fill",
        "books.vertical",
        "chart.xyaxis.line",
        "checklist",
        "chevron.down",
        "chevron.left",
        "chevron.right",
        "cpu",
        "cube",
        "cursorarrow",
        "doc.badge.arrow.up",
        "doc.on.clipboard",
        "doc.on.doc",
        "doc.richtext",
        "doc.text",
        "ellipsis",
        "ellipsis.circle",
        "eraser",
        "eraser.fill",
        "exclamationmark.triangle",
        "eyedropper",
        "flashlight.on.fill",
        "folder",
        "function",
        "gearshape.fill",
        "globe",
        "hand.raised",
        "hand.draw",
        "highlighter",
        "icloud",
        "lasso",
        "line.3.horizontal",
        "line.diagonal",
        "minus",
        "minus.magnifyingglass",
        "note.text",
        "oval",
        "pause.fill",
        "pencil",
        "pencil.tip",
        "pencil.tip.crop.circle",
        "person.2",
        "photo",
        "photo.on.rectangle",
        "pin",
        "pin.fill",
        "play.circle",
        "play.fill",
        "plus",
        "plus.magnifyingglass",
        "plus.slash.minus",
        "plus.square.on.square",
        "point.3.connected.trianglepath.dotted",
        "rectangle",
        "rectangle.fill",
        "rectangle.on.rectangle.angled",
        "rectangle.split.2x1",
        "rectangle.stack",
        "scope",
        "slider.horizontal.3",
        "sparkles",
        "square.and.arrow.down",
        "square.and.arrow.up",
        "square.and.pencil",
        "square.grid.2x2",
        "square.on.circle",
        "star",
        "star.fill",
        "sum",
        "tag",
        "text.viewfinder",
        "textformat",
        "timer",
        "trash",
        "triangle",
        "xmark",
        "xmark.circle.fill",
    ]

    func testSymbolsResolveOnCurrentSystem() {
        for name in iOS16Symbols {
            XCTAssertNotNil(UIImage(systemName: name), "Missing SF Symbol: \(name)")
        }
        for tool in SFToolType.allCases {
            XCTAssertNotNil(UIImage(systemName: tool.sfSymbolName), "Missing symbol for \(tool.displayName): \(tool.sfSymbolName)")
        }
        if #available(iOS 17.0, *) {
            XCTAssertNotNil(UIImage(systemName: "laser.burst"))
        }
    }
}
