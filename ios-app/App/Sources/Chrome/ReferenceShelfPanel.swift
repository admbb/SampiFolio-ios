import UIKit
import SFModel
import SFUIKitDesign

/// Non-modal reference material & PDF preview panel aligned with Android `DeskOverlay`.
/// Lets teachers preview PDF pages (live thumbnails), jump directly, and inspect/reuse page cards.
final class ReferenceShelfViewController: UIViewController {
    var isEmbedded = false
    var pageCount: Int = 1
    var currentPageIndex: Int = 0
    var hasPDF: Bool = false
    var bookmarkedPages: Set<Int> = []
    var currentCards: [OverlayCard] = []
    var thumbnailProvider: ((Int, @escaping (UIImage?) -> Void) -> Void)?

    var onJumpToPage: ((Int) -> Void)?
    var onDuplicateCard: ((Int) -> Void)?
    var onImportPDF: (() -> Void)?
    var onImportImage: (() -> Void)?
    var onImportGgb: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "资料预览"
        view.backgroundColor = .systemGroupedBackground

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)

        // Quick import row
        let importRow = SFAdaptiveActionStack(arrangedSubviews: [
            makeActionBtn("导入 PDF", symbol: "doc.richtext") { [weak self] in self?.runAction(self?.onImportPDF) },
            makeActionBtn("导入图片", symbol: "photo") { [weak self] in self?.runAction(self?.onImportImage) },
            makeActionBtn("导入 .ggb", symbol: "cube") { [weak self] in self?.runAction(self?.onImportGgb) }
        ])
        importRow.spacing = 8
        importRow.distribution = .fillEqually
        stack.addArrangedSubview(importRow)

        // PDF / Page quick thumbnail grid
        stack.addArrangedSubview(makeHeader(hasPDF ? "讲义 PDF 页面（点击跳转）" : "笔记页面（共 \(pageCount) 页）"))

        var rowStack: UIStackView?
        let indices = Array(0..<max(1, pageCount))
        for (pos, idx) in indices.enumerated() {
            if pos % 2 == 0 {
                let row = UIStackView()
                row.axis = .horizontal
                row.spacing = 10
                row.distribution = .fillEqually
                stack.addArrangedSubview(row)
                rowStack = row
            }
            rowStack?.addArrangedSubview(makePageCard(pageIndex: idx))
        }
        if indices.count % 2 == 1 {
            rowStack?.addArrangedSubview(UIView())
        }

        // Current page cards quick list
        stack.addArrangedSubview(makeHeader("当前页卡片（\(currentCards.count)）"))
        if currentCards.isEmpty {
            let empty = UILabel()
            empty.text = "当前页暂无文本 / 公式 / 图片 / 函数图 / 胶带卡片。"
            empty.font = .preferredFont(forTextStyle: .footnote)
            empty.textColor = .secondaryLabel
            empty.numberOfLines = 0
            stack.addArrangedSubview(empty)
        } else {
            for (index, card) in currentCards.enumerated() {
                stack.addArrangedSubview(makeCardRow(index: index, card: card))
            }
        }

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -14),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -28)
        ])
    }

    private func makeHeader(_ text: String) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = .preferredFont(forTextStyle: .subheadline)
        l.adjustsFontForContentSizeCategory = true
        l.numberOfLines = 0
        l.textColor = .secondaryLabel
        return l
    }

    private func makeActionBtn(_ title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.backgroundColor = SFDesignTokens.surfaceElevated
        b.layer.cornerRadius = SFDesignTokens.cornerCard
        b.layer.cornerCurve = .continuous
        b.layer.borderWidth = 0.6
        b.layer.borderColor = SFDesignTokens.hairlineBorder.cgColor
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true
        b.accessibilityLabel = title

        let badge = SFDesignTokens.makeIconBadge(symbol: symbol, tint: SFDesignTokens.accentBlue, size: 30)
        badge.isUserInteractionEnabled = false
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .preferredFont(forTextStyle: .footnote)
        lbl.adjustsFontForContentSizeCategory = true
        lbl.numberOfLines = 0
        lbl.textAlignment = .center
        lbl.textColor = .label
        lbl.isUserInteractionEnabled = false
        let v = UIStackView(arrangedSubviews: [badge, lbl])
        v.axis = .vertical
        v.alignment = .center
        v.spacing = 5
        v.isUserInteractionEnabled = false
        v.translatesAutoresizingMaskIntoConstraints = false
        b.addSubview(v)
        NSLayoutConstraint.activate([
            v.centerXAnchor.constraint(equalTo: b.centerXAnchor),
            v.topAnchor.constraint(equalTo: b.topAnchor, constant: 8),
            v.bottomAnchor.constraint(equalTo: b.bottomAnchor, constant: -8),
            v.leadingAnchor.constraint(greaterThanOrEqualTo: b.leadingAnchor, constant: 8),
            v.trailingAnchor.constraint(lessThanOrEqualTo: b.trailingAnchor, constant: -8)
        ])
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    private func makePageCard(pageIndex idx: Int) -> UIView {
        let isCurrent = idx == currentPageIndex
        let isStarred = bookmarkedPages.contains(idx)

        let btn = UIButton(type: .system)
        btn.accessibilityLabel = "第 \(idx + 1) 页" + (isCurrent ? "，当前页" : "") + (isStarred ? "，已添加书签" : "")
        btn.backgroundColor = isCurrent ? SFDesignTokens.accentBlue.withAlphaComponent(0.12) : .secondarySystemGroupedBackground
        btn.layer.cornerRadius = 12
        btn.layer.borderWidth = isCurrent ? 1.8 : 0.5
        btn.layer.borderColor = (isCurrent ? SFDesignTokens.accentBlue : UIColor.separator.withAlphaComponent(0.5)).cgColor
        btn.heightAnchor.constraint(equalToConstant: hasPDF ? 132 : 56).isActive = true

        let label = UILabel()
        label.text = "第 \(idx + 1) 页" + (isStarred ? " ★" : "")
        label.font = .systemFont(ofSize: 12, weight: isCurrent ? .bold : .medium)
        label.textColor = isCurrent ? SFDesignTokens.accentBlue : .label
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false

        if hasPDF, let provider = thumbnailProvider {
            let thumb = UIImageView()
            thumb.contentMode = .scaleAspectFit
            thumb.backgroundColor = .white
            thumb.layer.cornerRadius = 6
            thumb.clipsToBounds = true
            thumb.isUserInteractionEnabled = false
            thumb.translatesAutoresizingMaskIntoConstraints = false
            btn.addSubview(thumb)
            btn.addSubview(label)
            NSLayoutConstraint.activate([
                thumb.topAnchor.constraint(equalTo: btn.topAnchor, constant: 8),
                thumb.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 8),
                thumb.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -8),
                thumb.bottomAnchor.constraint(equalTo: label.topAnchor, constant: -6),
                label.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -6),
                label.bottomAnchor.constraint(equalTo: btn.bottomAnchor, constant: -8)
            ])
            provider(idx) { [weak thumb] img in
                thumb?.image = img
            }
        } else {
            btn.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: btn.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: btn.centerYAnchor)
            ])
        }

        btn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.runAction { self.onJumpToPage?(idx) }
        }, for: .touchUpInside)
        return btn
    }

    private func runAction(_ action: (() -> Void)?) {
        guard let action = action else { return }
        if isEmbedded {
            action()
        } else {
            dismiss(animated: true, completion: action)
        }
    }

    private func makeCardRow(index: Int, card: OverlayCard) -> UIView {
        let (icon, title): (String, String)
        switch card {
        case .text(let v):
            icon = "textformat"
            title = "文本 · \(v.text.prefix(18))"
        case .formula(let v):
            icon = "sum"
            title = "公式 · \(v.latex.prefix(20))"
        case .image(let v, _):
            icon = "photo"
            title = "图片 · \(v.caption.isEmpty ? v.fileName : v.caption)"
        case .graph(let v):
            icon = "chart.xyaxis.line"
            title = "函数图 · \(v.title)"
        case .tape(let v):
            icon = "rectangle.fill"
            title = "胶带 · \(v.revealed ? "已揭开" : "已遮盖")"
        }

        let b = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: icon)
        config.imagePadding = 10
        config.title = title
        config.subtitle = "轻点复制一份到画布"
        config.baseForegroundColor = .label
        config.background.backgroundColor = .secondarySystemGroupedBackground
        config.background.cornerRadius = 10
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 13, weight: .medium)
            return out
        }
        config.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 11)
            out.foregroundColor = UIColor.secondaryLabel
            return out
        }
        b.configuration = config
        b.contentHorizontalAlignment = .leading
        b.addAction(UIAction { [weak self] _ in
            self?.onDuplicateCard?(index)
        }, for: .touchUpInside)
        return b
    }
}
