import UIKit
import SFModel
import SFStorage

/// Keep the editable representation only while our system pasteboard write is current.
@MainActor
final class SFCanvasClipboard {
    static let shared = SFCanvasClipboard()
    private let board: UIPasteboard
    private(set) var copiedCard: OverlayCard?
    private(set) var systemPasteboardChangeCountAtCopy = -1

    init(board: UIPasteboard = .general) { self.board = board }

    var canPaste: Bool { currentCard != nil || board.hasImages || board.hasStrings }

    private var currentCard: OverlayCard? {
        guard board.changeCount == systemPasteboardChangeCountAtCopy else {
            copiedCard = nil
            return nil
        }
        return copiedCard
    }

    @discardableResult
    func copy(_ card: OverlayCard, blobStore: SFMediaBlobStore? = nil) -> Bool {
        let previous = board.changeCount
        switch card {
        case .image(let item, let data):
            guard let resolved = blobStore?.resolve(assetHash: item.assetHash, fallbackInline: data) ?? (data.isEmpty ? nil : data),
                  let image = UIImage(data: resolved) else { return false }
            board.image = image
        case .geogebra(let item, let data):
            guard let resolved = blobStore?.resolve(assetHash: item.assetHash, fallbackInline: data) ?? (data.isEmpty ? nil : data),
                  let image = UIImage(data: resolved) else { return false }
            board.image = image
        case .formula, .text, .graph:
            board.string = card.content
        case .tape:
            return false
        }
        guard board.changeCount != previous else { return false }
        copiedCard = WorkspaceOverlayStore.cloneCard(card, offsetBy: 0)
        systemPasteboardChangeCountAtCopy = board.changeCount
        return true
    }

    @discardableResult
    func copyImage(_ image: UIImage) -> Bool {
        guard image.size.width > 0, image.size.height > 0 else { return false }
        let previous = board.changeCount
        board.image = image
        guard board.changeCount != previous else { return false }
        copiedCard = nil
        systemPasteboardChangeCountAtCopy = -1
        return true
    }

    enum Payload {
        case card(OverlayCard)
        case image(UIImage)
        case string(String)
    }

    func read() -> Payload? {
        if let card = currentCard { return .card(WorkspaceOverlayStore.cloneCard(card, offsetBy: 0)) }
        if board.hasImages, let image = board.image { return .image(image) }
        guard let text = board.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return .string(text)
    }

    static func placedRect(size: CGSize, center: CGPoint, page: CGSize?) -> CGRect {
        var size = size
        if let page, page.width > 0, page.height > 0 {
            let scale = min(1, page.width / max(1, size.width), page.height / max(1, size.height))
            size = CGSize(width: size.width * scale, height: size.height * scale)
            return CGRect(x: min(max(0, center.x - size.width / 2), page.width - size.width),
                          y: min(max(0, center.y - size.height / 2), page.height - size.height),
                          width: size.width, height: size.height)
        }
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }
}

enum CanvasMenuTarget: Equatable {
    case card(Int, editable: Bool)
    case selection
    case blank
}

enum CanvasMenuCommand: String {
    case copy = "拷贝", cut = "剪切", duplicate = "创建副本", edit = "编辑", delete = "删除"
    case formulaOCR = "转公式", textOCR = "转文字"
    case paste = "粘贴", text = "插入文本", formula = "插入公式", image = "插入图片"

    @MainActor
    static func menu(for target: CanvasMenuTarget, canPaste: Bool, perform: @escaping (CanvasMenuCommand) -> Void) -> UIMenu {
        let commands: [CanvasMenuCommand]
        switch target {
        case .card(_, let editable):
            commands = editable ? [.copy, .cut, .duplicate, .edit, .delete] : [.copy, .cut, .duplicate, .delete]
        case .selection:
            commands = [.copy, .duplicate, .formulaOCR, .textOCR, .delete]
        case .blank:
            commands = canPaste ? [.paste, .text, .formula, .image] : [.text, .formula, .image]
        }
        return UIMenu(children: commands.map { command in
            UIAction(title: command.rawValue, attributes: command == .delete ? .destructive : []) { _ in perform(command) }
        })
    }
}
