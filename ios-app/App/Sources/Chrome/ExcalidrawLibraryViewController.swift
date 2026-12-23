import UIKit
import SFModel
import SFUIKitDesign

/// Bundled Excalidraw math stencil library parsed from `excalidraw_libs/math.excalidrawlib`.
/// Renders crisp transparent vector PNG cards inserted straight into the existing `OverlayCard.image` pipeline.
final class ExcalidrawLibraryViewController: UIViewController {
    private struct LibraryFile: Decodable {
        let libraryItems: [LibraryItem]
    }

    private struct LibraryItem: Decodable {
        let id: String
        let name: String
        let elements: [Element]
    }

    private struct Element: Decodable {
        let type: String
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat
        let points: [[CGFloat]]?
        let strokeColor: String?
        let strokeWidth: CGFloat?
        let strokeStyle: String?
    }

    var onInsertStencil: ((String, CGSize, Data) -> Void)?

    private let tabSeg = UISegmentedControl(items: ["本地内置", "我的元件", "官方市场"])
    private let searchField = UITextField()
    private let mirrorSwitch = UISwitch()
    private let statusLabel = UILabel()
    private let contentStack = UIStackView()

    private var items: [LibraryItem] = []
    private var installedLibs: [ExcalidrawMarketStore.InstalledLibrary] = []
    private var officialLibs: [ExcalidrawMarketStore.OfficialLibrary] = []
    private var loadedCatalog = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Excalidraw 数学元件库"
        SFDesignTokens.styleForm(view)
        loadBundledLibrary()
        installedLibs = ExcalidrawMarketStore.loadInstalled()
        officialLibs = ExcalidrawMarketStore.cachedCatalog()

        tabSeg.selectedSegmentIndex = 0
        tabSeg.addAction(UIAction { [weak self] _ in self?.reloadTab() }, for: .valueChanged)

        searchField.placeholder = "搜索元件 / 官方库名称…"
        SFDesignTokens.styleInput(searchField)
        searchField.clearButtonMode = .whileEditing
        searchField.autocapitalizationType = .none
        searchField.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        searchField.addAction(UIAction { [weak self] _ in self?.reloadTab() }, for: .editingChanged)

        mirrorSwitch.onTintColor = SFDesignTokens.switchTint
        mirrorSwitch.accessibilityLabel = "使用镜像"
        mirrorSwitch.isOn = UserDefaults.standard.bool(forKey: "sf.excalidraw.useMirror")
        mirrorSwitch.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            UserDefaults.standard.set(self.mirrorSwitch.isOn, forKey: "sf.excalidraw.useMirror")
            self.loadedCatalog = false
            if self.tabSeg.selectedSegmentIndex == 2 {
                self.fetchOfficialCatalog()
            }
        }, for: .valueChanged)

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(contentStack)

        let outer = UIStackView(arrangedSubviews: [tabSeg, searchField, statusLabel, scroll])
        outer.axis = .vertical
        outer.spacing = 10
        outer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(outer)

        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            outer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            outer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            outer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            contentStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 6),
            contentStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            contentStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            contentStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])

        reloadTab()
    }

    private func reloadTab() {
        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let query = searchField.text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        switch tabSeg.selectedSegmentIndex {
        case 0:
            let filtered = items.filter { query.isEmpty || $0.name.lowercased().contains(query) }
            statusLabel.text = "本地内置数学元件（\(filtered.count) 项），轻点即可插入画布。"
            renderItemGrid(filtered)

        case 1:
            installedLibs = ExcalidrawMarketStore.loadInstalled()
            statusLabel.text = "已安装官方元件库（\(installedLibs.count) 个），离线可用。"
            if installedLibs.isEmpty {
                let empty = UILabel()
                empty.text = "还没有安装元件库。切到「官方市场」浏览并一键安装。"
                empty.textColor = .secondaryLabel
                empty.numberOfLines = 0
                contentStack.addArrangedSubview(empty)
                return
            }
            for lib in installedLibs {
                let row = UIView()
                SFDesignTokens.styleContentSurface(row)
                let title = UILabel()
                title.text = lib.name
                title.font = .systemFont(ofSize: 15, weight: .semibold)
                let openBtn = UIButton(type: .system)
                openBtn.setTitle("浏览", for: .normal)
                openBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                openBtn.addAction(UIAction { [weak self] _ in
                    guard let self = self,
                          let data = ExcalidrawMarketStore.data(for: lib),
                          let decoded = try? JSONDecoder().decode(LibraryFile.self, from: data) else {
                        self?.statusLabel.text = "读取元件库失败。"
                        return
                    }
                    self.statusLabel.text = "正在查看「\(lib.name)」"
                    self.contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
                    self.renderItemGrid(decoded.libraryItems.filter { !$0.elements.isEmpty })
                }, for: .touchUpInside)
                let delBtn = UIButton(type: .system)
                delBtn.setImage(UIImage(systemName: "trash"), for: .normal)
                delBtn.tintColor = .systemRed
                delBtn.accessibilityLabel = "卸载元件库 \(lib.name)"
                delBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
                delBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
                delBtn.addAction(UIAction { [weak self] _ in
                    ExcalidrawMarketStore.uninstall(id: lib.id)
                    self?.reloadTab()
                }, for: .touchUpInside)
                let h = UIStackView(arrangedSubviews: [title, UIView(), openBtn, delBtn])
                h.spacing = 10
                h.alignment = .center
                h.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(h)
                NSLayoutConstraint.activate([
                    h.topAnchor.constraint(equalTo: row.topAnchor, constant: 12),
                    h.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -12),
                    h.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
                    h.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -12)
                ])
                contentStack.addArrangedSubview(row)
            }

        default:
            let bar = UIStackView()
            bar.alignment = .center
            bar.spacing = 8
            let mLabel = UILabel()
            mLabel.text = "使用 jsDelivr 镜像"
            mLabel.font = .systemFont(ofSize: 13)
            let refreshBtn = UIButton(type: .system)
            refreshBtn.setTitle("刷新目录", for: .normal)
            refreshBtn.setImage(UIImage(systemName: "arrow.counterclockwise"), for: .normal)
            refreshBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            refreshBtn.addAction(UIAction { [weak self] _ in self?.fetchOfficialCatalog() }, for: .touchUpInside)
            bar.addArrangedSubview(mLabel)
            bar.addArrangedSubview(mirrorSwitch)
            bar.addArrangedSubview(UIView())
            bar.addArrangedSubview(refreshBtn)
            contentStack.addArrangedSubview(bar)

            if !loadedCatalog {
                fetchOfficialCatalog()
            }
            let filtered = officialLibs.filter {
                query.isEmpty || $0.name.lowercased().contains(query) || $0.description.lowercased().contains(query)
            }
            statusLabel.text = "官方市场（\(filtered.count) 个元件库\(officialLibs.isEmpty ? " · 离线或未加载" : "")）。"
            for lib in filtered.prefix(60) {
                contentStack.addArrangedSubview(makeOfficialCard(lib))
            }
        }
    }

    private func renderItemGrid(_ list: [LibraryItem]) {
        if list.isEmpty {
            let empty = UILabel()
            empty.text = "没有匹配的元件。"
            empty.textColor = .secondaryLabel
            empty.numberOfLines = 0
            empty.textAlignment = .center
            contentStack.addArrangedSubview(empty)
            return
        }
        var rowStack: UIStackView?
        for (idx, item) in list.enumerated() {
            if idx % 2 == 0 {
                let row = UIStackView()
                row.axis = .horizontal
                row.spacing = 12
                row.distribution = .fillEqually
                contentStack.addArrangedSubview(row)
                rowStack = row
            }
            rowStack?.addArrangedSubview(makeCard(for: item))
        }
        if list.count % 2 == 1 {
            rowStack?.addArrangedSubview(UIView())
        }
    }

    private func fetchOfficialCatalog() {
        loadedCatalog = true
        statusLabel.text = "正在拉取 Excalidraw 官方目录…"
        let mirror = mirrorSwitch.isOn
        Task { @MainActor [weak self] in
            do {
                let fetched = try await ExcalidrawMarketStore.fetchCatalog(useMirror: mirror)
                guard let self = self else { return }
                self.officialLibs = fetched
                if self.tabSeg.selectedSegmentIndex == 2 { self.reloadTab() }
            } catch {
                guard let self = self else { return }
                self.statusLabel.text = "离线模式 · 缓存 \(self.officialLibs.count) 个库（可切换镜像后刷新）"
            }
        }
    }

    private func makeOfficialCard(_ lib: ExcalidrawMarketStore.OfficialLibrary) -> UIView {
        let card = UIView()
        SFDesignTokens.styleContentSurface(card)
        let title = UILabel()
        title.text = lib.name
        title.font = .preferredFont(forTextStyle: .headline)
        title.numberOfLines = 1
        let desc = UILabel()
        desc.text = lib.description
        desc.font = .preferredFont(forTextStyle: .footnote)
        desc.textColor = .secondaryLabel
        desc.numberOfLines = 2
        let previewBtn = UIButton(type: .system)
        previewBtn.setTitle("预览大图", for: .normal)
        previewBtn.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        previewBtn.addAction(UIAction { [weak self] _ in self?.previewOfficialLibrary(lib) }, for: .touchUpInside)
        let installBtn = UIButton(type: .system)
        installBtn.setTitle("安装到本地", for: .normal)
        installBtn.setImage(UIImage(systemName: "square.and.arrow.down"), for: .normal)
        installBtn.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        installBtn.tintColor = SFDesignTokens.accent
        installBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.statusLabel.text = "正在下载安装「\(lib.name)」…"
            let mirror = self.mirrorSwitch.isOn
            Task { @MainActor [weak self] in
                do {
                    _ = try await ExcalidrawMarketStore.install(lib, useMirror: mirror)
                    self?.statusLabel.text = "✅ 已安装「\(lib.name)」，可在「我的元件」中浏览。"
                } catch {
                    self?.statusLabel.text = "❌ 安装失败：\(error.localizedDescription)"
                }
            }
        }, for: .touchUpInside)
        let actions = UIStackView(arrangedSubviews: [UIView(), previewBtn, installBtn])
        actions.spacing = 12
        let v = UIStackView(arrangedSubviews: [title, desc, actions])
        v.axis = .vertical
        v.spacing = 6
        v.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            v.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
            v.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            v.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12)
        ])
        return card
    }

    private func previewOfficialLibrary(_ lib: ExcalidrawMarketStore.OfficialLibrary) {
        guard let url = ExcalidrawMarketStore.previewURL(for: lib.preview, useMirror: mirrorSwitch.isOn) else {
            statusLabel.text = "此元件库无预览图。"
            return
        }
        statusLabel.text = "正在加载「\(lib.name)」预览…"
        Task { @MainActor [weak self] in
            guard let (data, resp) = try? await URLSession.shared.data(from: url),
                  let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let img = UIImage(data: data),
                  let self = self else {
                self?.statusLabel.text = "预览图加载失败。"
                return
            }
            let vc = UIViewController()
            vc.title = lib.name
            vc.view.backgroundColor = .clear
            let iv = UIImageView(image: img)
            iv.contentMode = .scaleAspectFit
            iv.translatesAutoresizingMaskIntoConstraints = false
            vc.view.addSubview(iv)
            NSLayoutConstraint.activate([
                iv.topAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.topAnchor, constant: 16),
                iv.bottomAnchor.constraint(equalTo: vc.view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
                iv.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor, constant: 16),
                iv.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor, constant: -16)
            ])
            self.present(SFGlassPanelController(root: vc), animated: true)
        }
    }

    private func loadBundledLibrary() {
        let url = Bundle.main.url(forResource: "math", withExtension: "excalidrawlib", subdirectory: "excalidraw_libs")
            ?? Bundle.main.url(forResource: "math", withExtension: "excalidrawlib")
        guard let fileURL = url,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(LibraryFile.self, from: data) else {
            return
        }
        items = decoded.libraryItems.filter { !$0.elements.isEmpty }
    }

    private func makeCard(for item: LibraryItem) -> UIView {
        let card = UIButton(type: .system)
        card.accessibilityLabel = item.name
        card.accessibilityHint = "插入图形到画布"
        SFDesignTokens.styleContentSurface(card)
        card.heightAnchor.constraint(greaterThanOrEqualToConstant: 148).isActive = true

        let preview = UIImageView(image: render(item: item, targetMax: 160, scale: 2.0))
        preview.contentMode = .scaleAspectFit
        preview.isUserInteractionEnabled = false
        preview.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = UILabel()
        nameLabel.text = item.name
        nameLabel.font = .preferredFont(forTextStyle: .subheadline)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.numberOfLines = 0
        nameLabel.textColor = .label
        nameLabel.textAlignment = .center
        nameLabel.isUserInteractionEnabled = false
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(preview)
        card.addSubview(nameLabel)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            preview.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            preview.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            preview.bottomAnchor.constraint(equalTo: nameLabel.topAnchor, constant: -8),

            nameLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            nameLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])

        card.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let rendered = self.render(item: item, targetMax: 340, scale: 2.0)
            guard let png = rendered.pngData() else { return }
            let size = CGSize(width: max(80, rendered.size.width), height: max(80, rendered.size.height))
            let callback = self.onInsertStencil
            self.dismiss(animated: true) {
                callback?(item.name, size, png)
            }
        }, for: .touchUpInside)

        return card
    }

    private func computeBounds(for elements: [Element]) -> CGRect {
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude

        func include(_ x: CGFloat, _ y: CGFloat) {
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
        }

        for el in elements {
            if let pts = el.points, !pts.isEmpty {
                for p in pts where p.count >= 2 {
                    include(el.x + p[0], el.y + p[1])
                }
            } else {
                include(el.x, el.y)
                include(el.x + el.width, el.y + el.height)
            }
        }
        guard minX.isFinite, minY.isFinite, maxX > minX, maxY > minY else {
            return CGRect(x: 0, y: 0, width: 200, height: 160)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func render(item: LibraryItem, targetMax: CGFloat, scale: CGFloat) -> UIImage {
        let raw = computeBounds(for: item.elements)
        let pad: CGFloat = 14
        let contentW = max(1, raw.width)
        let contentH = max(1, raw.height)
        let fit = min((targetMax - pad * 2) / contentW, (targetMax - pad * 2) / contentH)
        let size = CGSize(width: max(40, contentW * fit + pad * 2), height: max(40, contentH * fit + pad * 2))

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = scale
        fmt.opaque = false
        return UIGraphicsImageRenderer(size: size, format: fmt).image { rendererCtx in
            let ctx = rendererCtx.cgContext
            ctx.translateBy(x: pad - raw.minX * fit, y: pad - raw.minY * fit)
            ctx.scaleBy(x: fit, y: fit)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            for el in item.elements {
                let stroke = Self.color(hex: el.strokeColor) ?? UIColor(red: 0.145, green: 0.220, blue: 0.361, alpha: 1.0)
                let lw = max(1.6, el.strokeWidth ?? 2.0) / max(0.35, min(1.8, fit))
                ctx.setStrokeColor(stroke.cgColor)
                ctx.setLineWidth(lw)
                if el.strokeStyle == "dashed" {
                    ctx.setLineDash(phase: 0, lengths: [6 / fit, 4 / fit])
                } else if el.strokeStyle == "dotted" {
                    ctx.setLineDash(phase: 0, lengths: [2 / fit, 4 / fit])
                } else {
                    ctx.setLineDash(phase: 0, lengths: [])
                }

                switch el.type {
                case "rectangle":
                    ctx.stroke(CGRect(x: el.x, y: el.y, width: el.width, height: el.height))
                case "ellipse":
                    ctx.strokeEllipse(in: CGRect(x: el.x, y: el.y, width: el.width, height: el.height))
                case "diamond":
                    let cx = el.x + el.width * 0.5
                    let cy = el.y + el.height * 0.5
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: cx, y: el.y))
                    ctx.addLine(to: CGPoint(x: el.x + el.width, y: cy))
                    ctx.addLine(to: CGPoint(x: cx, y: el.y + el.height))
                    ctx.addLine(to: CGPoint(x: el.x, y: cy))
                    ctx.closePath()
                    ctx.strokePath()
                case "line", "arrow":
                    guard let pts = el.points, pts.count >= 2, pts[0].count >= 2 else { continue }
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: el.x + pts[0][0], y: el.y + pts[0][1]))
                    for p in pts.dropFirst() where p.count >= 2 {
                        ctx.addLine(to: CGPoint(x: el.x + p[0], y: el.y + p[1]))
                    }
                    ctx.strokePath()
                    if el.type == "arrow",
                       let last = pts.last, last.count >= 2,
                       pts[pts.count - 2].count >= 2 {
                        let prev = pts[pts.count - 2]
                        let end = CGPoint(x: el.x + last[0], y: el.y + last[1])
                        let start = CGPoint(x: el.x + prev[0], y: el.y + prev[1])
                        let angle = atan2(end.y - start.y, end.x - start.x)
                        let headLen = max(8, lw * 4.2)
                        let spread: CGFloat = 0.45
                        ctx.setLineDash(phase: 0, lengths: [])
                        ctx.beginPath()
                        ctx.move(to: end)
                        ctx.addLine(to: CGPoint(x: end.x - headLen * cos(angle - spread), y: end.y - headLen * sin(angle - spread)))
                        ctx.move(to: end)
                        ctx.addLine(to: CGPoint(x: end.x - headLen * cos(angle + spread), y: end.y - headLen * sin(angle + spread)))
                        ctx.strokePath()
                    }
                default:
                    continue
                }
            }
        }
    }

    private static func color(hex: String?) -> UIColor? {
        guard let raw = hex?.trimmingCharacters(in: CharacterSet(charactersIn: "#")), raw.count == 6,
              let value = UInt32(raw, radix: 16) else { return nil }
        return UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255.0,
            green: CGFloat((value >> 8) & 0xFF) / 255.0,
            blue: CGFloat(value & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}
