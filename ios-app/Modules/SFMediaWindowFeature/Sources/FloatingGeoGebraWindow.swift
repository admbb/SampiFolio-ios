import UIKit
import WebKit
import AVFoundation
import PDFKit
import SFUIKitDesign

private final class WeakGeoScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// Draggable, resizable pure UIKit floating window container used on the main canvas
/// for Offline GeoGebra, Reference PDF/Images, Slidev Courseware, and AVPlayer video.
public final class FloatingWindowContainerView: UIView {
    public let titleLabel = UILabel()
    public let contentContainer = UIView()
    public let headerBar = UIView()
    public var onClose: (() -> Void)?
    public var onFrameCommitted: ((CGRect) -> Void)?

    private var dragStartCenter: CGPoint = .zero
    private var resizeStartSize: CGSize = .zero
    private var restoredFrame: CGRect?
    private let expandBtn = UIButton(type: .system)
    private let resizeBadge = UIImageView()

    public init(title: String, frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentContainer.backgroundColor = SFDesignTokens.surfaceElevated
        let glass = SFGlassPanelView()
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = title
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.textColor = .label
        titleLabel.setContentHuggingPriority(.defaultLow, for: .vertical)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        expandBtn.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
        expandBtn.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        expandBtn.tintColor = .secondaryLabel
        expandBtn.accessibilityLabel = "最大化窗口"
        expandBtn.translatesAutoresizingMaskIntoConstraints = false
        expandBtn.addAction(UIAction { [weak self] _ in self?.toggleMaximize() }, for: .touchUpInside)

        let closeBtn = UIButton(type: .close)
        closeBtn.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        closeBtn.accessibilityLabel = "关闭窗口"
        closeBtn.tintColor = .secondaryLabel
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.addAction(UIAction { [weak self] _ in
            self?.onClose?()
            self?.removeFromSuperview()
        }, for: .touchUpInside)

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.layer.cornerRadius = SFDesignTokens.cornerPanel
        contentContainer.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        contentContainer.clipsToBounds = true

        let resizeHandle = UIView()
        resizeHandle.isUserInteractionEnabled = true
        resizeHandle.isAccessibilityElement = true
        resizeHandle.accessibilityLabel = "调整窗口大小"
        resizeHandle.accessibilityTraits = .adjustable
        resizeHandle.translatesAutoresizingMaskIntoConstraints = false

        resizeBadge.image = UIImage(systemName: "arrow.up.left.and.arrow.down.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
        resizeBadge.tintColor = SFDesignTokens.accent
        resizeBadge.backgroundColor = SFDesignTokens.surfaceLight
        resizeBadge.contentMode = .center
        resizeBadge.layer.cornerRadius = 11
        resizeBadge.layer.borderWidth = 0.5
        resizeBadge.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        resizeBadge.isUserInteractionEnabled = false
        resizeBadge.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.addSubview(resizeBadge)

        headerBar.addSubview(titleLabel)
        headerBar.addSubview(expandBtn)
        headerBar.addSubview(closeBtn)
        glass.contentView.addSubview(headerBar)
        glass.contentView.addSubview(contentContainer)
        addSubview(resizeHandle)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
            headerBar.heightAnchor.constraint(equalTo: titleLabel.heightAnchor, constant: 14),
            titleLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: expandBtn.leadingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            expandBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -4),
            expandBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            expandBtn.widthAnchor.constraint(equalToConstant: 44),
            expandBtn.heightAnchor.constraint(equalToConstant: 44),
            closeBtn.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -8),
            closeBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 44),
            closeBtn.heightAnchor.constraint(equalToConstant: 44),
            contentContainer.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            resizeHandle.widthAnchor.constraint(equalToConstant: 44),
            resizeHandle.heightAnchor.constraint(equalToConstant: 44),
            resizeHandle.trailingAnchor.constraint(equalTo: trailingAnchor),
            resizeHandle.bottomAnchor.constraint(equalTo: bottomAnchor),
            resizeBadge.widthAnchor.constraint(equalToConstant: 22),
            resizeBadge.heightAnchor.constraint(equalToConstant: 22),
            resizeBadge.trailingAnchor.constraint(equalTo: resizeHandle.trailingAnchor, constant: -4),
            resizeBadge.bottomAnchor.constraint(equalTo: resizeHandle.bottomAnchor, constant: -4)
        ])

        headerBar.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:))))
        resizeHandle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handleResize(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public func fitInsideParent() {
        guard let area = superview?.safeAreaLayoutGuide.layoutFrame, area.width > 0, area.height > 0 else { return }
        if restoredFrame != nil {
            frame = area.insetBy(dx: 8, dy: 8)
            return
        }
        let width = min(frame.width, area.width)
        let height = min(frame.height, area.height)
        frame = CGRect(x: min(max(frame.minX, area.minX), area.maxX - width),
                       y: min(max(frame.minY, area.minY), area.maxY - height),
                       width: width, height: height)
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        resizeBadge.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    private func toggleMaximize() {
        guard let area = superview?.safeAreaLayoutGuide.layoutFrame, area.width > 0, area.height > 0 else { return }
        superview?.bringSubviewToFront(self)
        if let saved = restoredFrame {
            restoredFrame = nil
            expandBtn.accessibilityLabel = "最大化窗口"
            expandBtn.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22, animations: {
                self.frame = saved
                self.fitInsideParent()
            }, completion: { [weak self] _ in
                guard let self = self else { return }
                self.onFrameCommitted?(self.frame)
            })
        } else {
            restoredFrame = frame
            expandBtn.accessibilityLabel = "还原窗口"
            expandBtn.setImage(UIImage(systemName: "arrow.down.right.and.arrow.up.left"), for: .normal)
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.22, animations: {
                self.frame = area.insetBy(dx: 8, dy: 8)
            }, completion: { [weak self] _ in
                guard let self = self else { return }
                self.onFrameCommitted?(self.frame)
            })
        }
    }

    @objc private func handleDrag(_ gr: UIPanGestureRecognizer) {
        guard restoredFrame == nil, let parent = superview else { return }
        if gr.state == .began {
            dragStartCenter = center
            parent.bringSubviewToFront(self)
        } else if gr.state == .changed {
            let t = gr.translation(in: parent)
            center = CGPoint(x: dragStartCenter.x + t.x, y: dragStartCenter.y + t.y)
            fitInsideParent()
        } else if gr.state == .ended || gr.state == .cancelled {
            onFrameCommitted?(frame)
        }
    }

    @objc private func handleResize(_ gr: UIPanGestureRecognizer) {
        guard restoredFrame == nil else { return }
        if gr.state == .began {
            resizeStartSize = bounds.size
        } else if gr.state == .changed {
            let t = gr.translation(in: superview)
            let w = max(280, min(1100, resizeStartSize.width + t.x))
            let h = max(220, min(860, resizeStartSize.height + t.y))
            guard let area = superview?.safeAreaLayoutGuide.layoutFrame else { return }
            frame = CGRect(origin: frame.origin, size: CGSize(width: min(w, max(1, area.maxX - frame.minX)),
                                                             height: min(h, max(1, area.maxY - frame.minY))))
        } else if gr.state == .ended || gr.state == .cancelled {
            onFrameCommitted?(frame)
        }
    }
}

/// Offline GeoGebra host view supporting Graphing / Geometry / 3D / Classic, built-in templates,
/// LaTeX command injection, and PNG snapshot insertion back onto the SampiFolio canvas.
public final class GeoGebraWindowView: UIView, WKScriptMessageHandler, WKNavigationDelegate {
    private let webView: WKWebView
    private let statusLabel = UILabel()
    private let tplBtn = UIButton(type: .system)
    public var onSnapshotExported: ((UIImage) -> Void)?
    public var onRequestPresenter: (() -> UIViewController?)?
    private var pendingTemplateName: String?
    private var isGeoReady = false
    private var pendingCommands: [String] = []

    public override init(frame: CGRect) {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(OfflineGeoGebraSchemeHandler(), forURLScheme: OfflineGeoGebraSchemeHandler.scheme)
        // Shim Android's `SampiFolioGeoBridge.onEvent` to WKScriptMessageHandler transparently.
        let bridgeJS = """
        window.SampiFolioGeoBridge = {
          onEvent: function(type, payload) {
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.sfGeoBridge) {
              window.webkit.messageHandlers.sfGeoBridge.postMessage({ type: String(type || ""), payload: String(payload || "") });
            }
          }
        };
        """
        let script = WKUserScript(source: bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        config.userContentController.addUserScript(script)
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: frame)
        config.userContentController.add(WeakGeoScriptHandler(target: self), name: "sfGeoBridge")
        webView.navigationDelegate = self

        let modeBar = UISegmentedControl(items: ["函数", "几何", "3D", "经典"])
        modeBar.selectedSegmentIndex = 0
        modeBar.addAction(UIAction { [weak self] _ in
            let modes = ["graphing", "geometry", "3d", "classic"]
            self?.setMode(modes[max(0, min(3, modeBar.selectedSegmentIndex))])
        }, for: .valueChanged)

        let snapBtn = UIButton(type: .system)
        snapBtn.setTitle("插图", for: .normal)
        snapBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        snapBtn.addAction(UIAction { [weak self] _ in
            self?.exportSnapshotToCanvas()
        }, for: .touchUpInside)

        let resetBtn = UIButton(type: .system)
        resetBtn.setTitle("重置", for: .normal)
        resetBtn.titleLabel?.font = .systemFont(ofSize: 13)
        resetBtn.addAction(UIAction { [weak self] _ in
            self?.webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.resetBoard();", completionHandler: nil)
        }, for: .touchUpInside)

        tplBtn.setTitle("模板", for: .normal)
        tplBtn.titleLabel?.font = .systemFont(ofSize: 13)
        tplBtn.showsMenuAsPrimaryAction = true
        refreshTemplateMenu()

        let toolbar = UIStackView(arrangedSubviews: [modeBar, tplBtn, snapBtn, resetBtn])
        toolbar.spacing = 8
        toolbar.alignment = .center
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = "离线引擎加载中…"
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toolbar)
        addSubview(webView)
        addSubview(statusLabel)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            toolbar.heightAnchor.constraint(equalToConstant: 32),
            webView.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 4),
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: statusLabel.topAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            statusLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            statusLabel.heightAnchor.constraint(equalToConstant: 18)
        ])

        webView.load(URLRequest(url: OfflineGeoGebraSchemeHandler.hostURL()))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "sfGeoBridge")
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              url.scheme == OfflineGeoGebraSchemeHandler.scheme, url.host == "local" else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    public func setMode(_ mode: String) {
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.setMode('\(mode)');", completionHandler: nil)
    }

    public func evalCommands(_ commands: String) {
        guard isGeoReady else {
            pendingCommands.append(commands)
            return
        }
        runCommands(commands)
    }

    private func runCommands(_ commands: String) {
        let escaped = commands
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.evalCommands(`\(escaped)`);", completionHandler: nil)
    }

    public func loadTemplate(_ key: String, mode: String) {
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.loadBuiltinTemplate('\(key)', '\(mode)');", completionHandler: nil)
    }

    public func loadGgbBase64(_ base64: String) {
        let escaped = base64
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.loadGgbBase64('\(escaped)');", completionHandler: nil)
    }

    public func exportSnapshotToCanvas() {
        webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.exportPngToCanvas();", completionHandler: nil)
    }

    // MARK: - Custom Template Persistence (Application Support)

    private struct CustomTemplate: Codable {
        let id: String
        var name: String
        let createdAt: Date
        let fileName: String
    }

    private static var templatesDirURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = base.appendingPathComponent("SampiFolioGeoTemplates", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var templatesIndexURL: URL {
        templatesDirURL.appendingPathComponent("index.json")
    }

    private func loadCustomTemplates() -> [CustomTemplate] {
        guard let data = try? Data(contentsOf: Self.templatesIndexURL),
              let list = try? JSONDecoder().decode([CustomTemplate].self, from: data) else {
            return []
        }
        return list
    }

    private func saveCustomTemplates(_ list: [CustomTemplate]) {
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: Self.templatesIndexURL, options: .atomic)
        }
    }

    private func refreshTemplateMenu() {
        let builtins: [UIMenuElement] = [
            UIAction(title: "抛物线参数") { [weak self] _ in self?.loadTemplate("parabola", mode: "graphing") },
            UIAction(title: "三角函数振幅/频率") { [weak self] _ in self?.loadTemplate("trig", mode: "graphing") },
            UIAction(title: "动态切线") { [weak self] _ in self?.loadTemplate("tangent", mode: "graphing") },
            UIAction(title: "定积分面积") { [weak self] _ in self?.loadTemplate("area", mode: "graphing") },
            UIAction(title: "单位圆与动点") { [weak self] _ in self?.loadTemplate("circle", mode: "geometry") },
            UIAction(title: "椭圆定义") { [weak self] _ in self?.loadTemplate("ellipse", mode: "geometry") },
            UIAction(title: "3D 正方体") { [weak self] _ in self?.loadTemplate("solid", mode: "3d") },
            UIAction(title: "3D 圆锥") { [weak self] _ in self?.loadTemplate("cone", mode: "3d") }
        ]
        var children: [UIMenuElement] = [
            UIMenu(title: "保存", options: .displayInline, children: [
                UIAction(title: "保存当前构造为模板…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                    self?.promptSaveCustomTemplate()
                }
            ]),
            UIMenu(title: "内置数学模板", children: builtins)
        ]
        let customs = loadCustomTemplates()
        if !customs.isEmpty {
            let loadActions = customs.map { tpl in
                UIAction(title: tpl.name) { [weak self] _ in
                    let url = Self.templatesDirURL.appendingPathComponent(tpl.fileName)
                    if let b64 = try? String(contentsOf: url, encoding: .utf8), !b64.isEmpty {
                        self?.loadGgbBase64(b64)
                        self?.statusLabel.text = "已加载模板：\(tpl.name)"
                    } else {
                        self?.statusLabel.text = "模板文件丢失：\(tpl.name)"
                    }
                }
            }
            let deleteActions = customs.map { tpl in
                UIAction(title: "删除「\(tpl.name)」", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    guard let self = self else { return }
                    let url = Self.templatesDirURL.appendingPathComponent(tpl.fileName)
                    try? FileManager.default.removeItem(at: url)
                    self.saveCustomTemplates(self.loadCustomTemplates().filter { $0.id != tpl.id })
                    self.refreshTemplateMenu()
                    self.statusLabel.text = "已删除模板：\(tpl.name)"
                }
            }
            children.append(UIMenu(title: "我的模板（\(customs.count)）", children: loadActions))
            children.append(UIMenu(title: "管理 / 删除模板", children: deleteActions))
        }
        tplBtn.menu = UIMenu(title: "GeoGebra 模板", children: children)
    }

    private func promptSaveCustomTemplate() {
        guard let presenter = onRequestPresenter?() ?? findViewController() else {
            statusLabel.text = "无法弹出命名对话框"
            return
        }
        let alert = SFGlassDialog(title: "保存为自定义模板", message: "将当前 GeoGebra 构造保存在本机离线模板库", preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "模板名称（如：极值与切线）" }
        alert.addAction(SFDialogAction(title: "取消", style: .cancel))
        alert.addAction(SFDialogAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            guard let self = self else { return }
            let rawName = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = rawName.isEmpty ? "未命名构造" : rawName
            self.pendingTemplateName = name
            self.statusLabel.text = "正在导出模板…"
            self.webView.evaluateJavaScript("window.SampiFolioGeo && window.SampiFolioGeo.exportGgbBase64('save_template');", completionHandler: nil)
        })
        presenter.present(alert, animated: true)
    }

    private func findViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let vc = next as? UIViewController { return vc }
            responder = next
        }
        return nil
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any],
              let type = dict["type"] as? String else { return }
        let payload = dict["payload"] as? String ?? ""
        switch type {
        case "ready":
            isGeoReady = true
            statusLabel.text = "100% 本地离线 GeoGebra 已就绪（\(payload)）"
            if !pendingCommands.isEmpty {
                let queued = pendingCommands
                pendingCommands.removeAll()
                for cmds in queued {
                    runCommands(cmds)
                }
            }
        case "toast":
            statusLabel.text = payload
        case "error":
            statusLabel.text = "错误: \(payload)"
        case "save_template":
            let name = pendingTemplateName ?? "未命名构造"
            pendingTemplateName = nil
            guard !payload.isEmpty else {
                statusLabel.text = "未获取到构造数据，请先在画布中创建图形"
                return
            }
            let id = UUID().uuidString
            let fileName = "\(id).ggb.b64"
            let url = Self.templatesDirURL.appendingPathComponent(fileName)
            do {
                try payload.write(to: url, atomically: true, encoding: .utf8)
                var list = loadCustomTemplates()
                list.insert(CustomTemplate(id: id, name: name, createdAt: Date(), fileName: fileName), at: 0)
                saveCustomTemplates(list)
                refreshTemplateMenu()
                statusLabel.text = "✅ 已保存自定义模板：\(name)"
            } catch {
                statusLabel.text = "保存模板失败：\(error.localizedDescription)"
            }
        case "png":
            if let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
               let img = UIImage(data: data) {
                onSnapshotExported?(img)
                statusLabel.text = "已插入图像到画布"
            }
        default:
            break
        }
    }
}

/// Reference PDF viewer view for side-by-side floating windows.
public final class ReferencePDFWindowView: UIView {
    private let pdfView = PDFView()

    public init(url: URL, frame: CGRect) {
        super.init(frame: frame)
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        if let doc = PDFDocument(url: url) {
            pdfView.document = doc
            pdfView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(pdfView)
            NSLayoutConstraint.activate([
                pdfView.topAnchor.constraint(equalTo: topAnchor),
                pdfView.bottomAnchor.constraint(equalTo: bottomAnchor),
                pdfView.leadingAnchor.constraint(equalTo: leadingAnchor),
                pdfView.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
        } else {
            let emptyLabel = UILabel()
            emptyLabel.text = "无法打开 PDF 文件：\(url.lastPathComponent)\n请确认文件未损坏且具有读取权限。"
            emptyLabel.font = .preferredFont(forTextStyle: .callout)
            emptyLabel.adjustsFontForContentSizeCategory = true
            emptyLabel.textColor = .secondaryLabel
            emptyLabel.textAlignment = .center
            emptyLabel.numberOfLines = 0
            emptyLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(emptyLabel)
            NSLayoutConstraint.activate([
                emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
                emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20)
            ])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
}

/// Hardware-decoded video playback floating window using AVPlayerLayer.
public final class VideoPlayerWindowView: UIView {
    private let player: AVPlayer
    private let playerLayer: AVPlayerLayer
    private let playButton = UIButton(type: .system)
    private let muteButton = UIButton(type: .system)
    private let seekSlider = UISlider()
    private let statusLabel = UILabel()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var itemStatusObservation: NSKeyValueObservation?

    public init(url: URL, frame: CGRect) {
        let item = AVPlayerItem(url: url)
        self.player = AVPlayer(playerItem: item)
        self.playerLayer = AVPlayerLayer(player: player)
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        layer.addSublayer(playerLayer)

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .white
        statusLabel.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.layer.cornerRadius = 10
        statusLabel.clipsToBounds = true
        statusLabel.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(statusLabel)

        playButton.setTitle("暂停", for: .normal)
        playButton.accessibilityLabel = "播放或暂停"
        SFDesignTokens.styleActionButton(playButton)
        playButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        playButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        playButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            if self.player.rate == 0 {
                if let item = self.player.currentItem,
                   item.currentTime() >= item.duration,
                   item.duration.isNumeric {
                    self.player.seek(to: .zero)
                }
                self.player.play()
                self.playButton.setTitle("暂停", for: .normal)
            } else {
                self.player.pause()
                self.playButton.setTitle("播放", for: .normal)
            }
        }, for: .touchUpInside)

        muteButton.setTitle("静音", for: .normal)
        muteButton.accessibilityLabel = "切换静音"
        SFDesignTokens.styleActionButton(muteButton)
        muteButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        muteButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.player.isMuted.toggle()
            self.muteButton.setTitle(self.player.isMuted ? "取消静音" : "静音", for: .normal)
        }, for: .touchUpInside)

        seekSlider.minimumValue = 0
        seekSlider.maximumValue = 1
        seekSlider.accessibilityLabel = "播放进度"
        seekSlider.addAction(UIAction { [weak self] _ in
            guard let self = self, let duration = self.player.currentItem?.duration.seconds, duration.isFinite, duration > 0 else { return }
            self.player.seek(to: CMTime(seconds: duration * Double(self.seekSlider.value), preferredTimescale: 600))
        }, for: .valueChanged)

        let glassControls = SFGlassPanelView()
        let controls = UIStackView(arrangedSubviews: [playButton, seekSlider, muteButton])
        controls.spacing = 8
        controls.alignment = .center
        controls.translatesAutoresizingMaskIntoConstraints = false
        glassControls.contentView.addSubview(controls)
        addSubview(glassControls)

        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),

            glassControls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            glassControls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            glassControls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            glassControls.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            controls.topAnchor.constraint(equalTo: glassControls.contentView.topAnchor, constant: 2),
            controls.bottomAnchor.constraint(equalTo: glassControls.contentView.bottomAnchor, constant: -2),
            controls.leadingAnchor.constraint(equalTo: glassControls.contentView.leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: glassControls.contentView.trailingAnchor, constant: -12)
        ])

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            guard let self = self, !self.seekSlider.isTracking, let duration = self.player.currentItem?.duration.seconds, duration.isFinite, duration > 0 else { return }
            self.seekSlider.value = Float(max(0, min(1, time.seconds / duration)))
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            self?.playButton.setTitle("播放", for: .normal)
            self?.seekSlider.value = 1
        }

        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if observed.status == .failed {
                    self.playButton.setTitle("播放", for: .normal)
                    let desc = observed.error?.localizedDescription ?? "未知错误"
                    self.statusLabel.text = "视频加载失败：\(desc)"
                    self.statusLabel.isHidden = false
                }
            }
        }

        player.play()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }

    deinit {
        if let observer = timeObserver { player.removeTimeObserver(observer) }
        if let endObserver = endObserver { NotificationCenter.default.removeObserver(endObserver) }
        itemStatusObservation?.invalidate()
        player.pause()
    }
}
