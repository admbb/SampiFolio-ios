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

    private var dragStartCenter: CGPoint = .zero
    private var resizeStartSize: CGSize = .zero
    private var restoredFrame: CGRect?
    private let expandBtn = UIButton(type: .system)

    public init(title: String, frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.75
        layer.borderColor = UIColor.separator.cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 20
        layer.shadowOffset = CGSize(width: 0, height: 10)
        clipsToBounds = false

        headerBar.backgroundColor = UIColor.tertiarySystemBackground.withAlphaComponent(0.95)
        headerBar.layer.cornerRadius = 16
        headerBar.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        headerBar.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        expandBtn.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
        expandBtn.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        expandBtn.tintColor = .secondaryLabel
        expandBtn.accessibilityLabel = "切换全屏窗口"
        expandBtn.translatesAutoresizingMaskIntoConstraints = false
        expandBtn.addAction(UIAction { [weak self] _ in self?.toggleMaximize() }, for: .touchUpInside)

        let closeBtn = UIButton(type: .system)
        closeBtn.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeBtn.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        closeBtn.accessibilityLabel = "关闭窗口"
        closeBtn.tintColor = .secondaryLabel
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.addAction(UIAction { [weak self] _ in
            self?.onClose?()
            self?.removeFromSuperview()
        }, for: .touchUpInside)

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.layer.cornerRadius = 16
        contentContainer.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        contentContainer.clipsToBounds = true

        let resizeHandle = UIImageView(image: UIImage(systemName: "arrow.up.left.and.arrow.down.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)))
        resizeHandle.tintColor = SFDesignTokens.accentBlue
        resizeHandle.backgroundColor = SFDesignTokens.surfaceLight
        resizeHandle.contentMode = .center
        resizeHandle.layer.cornerRadius = 11
        resizeHandle.layer.borderWidth = 0.5
        resizeHandle.layer.borderColor = UIColor.separator.cgColor
        resizeHandle.isUserInteractionEnabled = true
        resizeHandle.translatesAutoresizingMaskIntoConstraints = false

        headerBar.addSubview(titleLabel)
        headerBar.addSubview(expandBtn)
        headerBar.addSubview(closeBtn)
        addSubview(headerBar)
        addSubview(contentContainer)
        addSubview(resizeHandle)

        NSLayoutConstraint.activate([
            headerBar.topAnchor.constraint(equalTo: topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 36),
            titleLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: expandBtn.leadingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            expandBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -4),
            expandBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            expandBtn.widthAnchor.constraint(equalToConstant: 28),
            expandBtn.heightAnchor.constraint(equalToConstant: 28),
            closeBtn.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -8),
            closeBtn.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 28),
            closeBtn.heightAnchor.constraint(equalToConstant: 28),
            contentContainer.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            resizeHandle.widthAnchor.constraint(equalToConstant: 22),
            resizeHandle.heightAnchor.constraint(equalToConstant: 22),
            resizeHandle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            resizeHandle.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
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

    private func toggleMaximize() {
        guard let area = superview?.safeAreaLayoutGuide.layoutFrame, area.width > 0, area.height > 0 else { return }
        superview?.bringSubviewToFront(self)
        if let saved = restoredFrame {
            restoredFrame = nil
            expandBtn.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
            UIView.animate(withDuration: 0.22) {
                self.frame = saved
                self.fitInsideParent()
            }
        } else {
            restoredFrame = frame
            expandBtn.setImage(UIImage(systemName: "arrow.down.right.and.arrow.up.left"), for: .normal)
            UIView.animate(withDuration: 0.22) {
                self.frame = area.insetBy(dx: 8, dy: 8)
            }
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
        }
    }
}

/// Offline GeoGebra host view supporting Graphing / Geometry / 3D / Classic, built-in templates,
/// LaTeX command injection, and PNG snapshot insertion back onto the SampiFolio canvas.
public final class GeoGebraWindowView: UIView, WKScriptMessageHandler, WKNavigationDelegate {
    private let webView: WKWebView
    private let statusLabel = UILabel()
    public var onSnapshotExported: ((UIImage) -> Void)?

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

        let tplBtn = UIButton(type: .system)
        tplBtn.setTitle("模板", for: .normal)
        tplBtn.titleLabel?.font = .systemFont(ofSize: 13)
        tplBtn.showsMenuAsPrimaryAction = true
        tplBtn.menu = UIMenu(title: "内置数学模板", children: [
            UIAction(title: "抛物线参数") { [weak self] _ in self?.loadTemplate("parabola", mode: "graphing") },
            UIAction(title: "三角函数振幅/频率") { [weak self] _ in self?.loadTemplate("trig", mode: "graphing") },
            UIAction(title: "动态切线") { [weak self] _ in self?.loadTemplate("tangent", mode: "graphing") },
            UIAction(title: "定积分面积") { [weak self] _ in self?.loadTemplate("area", mode: "graphing") },
            UIAction(title: "单位圆与动点") { [weak self] _ in self?.loadTemplate("circle", mode: "geometry") },
            UIAction(title: "椭圆定义") { [weak self] _ in self?.loadTemplate("ellipse", mode: "geometry") },
            UIAction(title: "3D 正方体") { [weak self] _ in self?.loadTemplate("solid", mode: "3d") },
            UIAction(title: "3D 圆锥") { [weak self] _ in self?.loadTemplate("cone", mode: "3d") }
        ])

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

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any],
              let type = dict["type"] as? String else { return }
        let payload = dict["payload"] as? String ?? ""
        switch type {
        case "ready":
            statusLabel.text = "100% 本地离线 GeoGebra 已就绪（\(payload)）"
        case "toast":
            statusLabel.text = payload
        case "error":
            statusLabel.text = "错误: \(payload)"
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
        pdfView.document = PDFDocument(url: url)
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pdfView)
        NSLayoutConstraint.activate([
            pdfView.topAnchor.constraint(equalTo: topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: bottomAnchor),
            pdfView.leadingAnchor.constraint(equalTo: leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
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
    private var timeObserver: Any?

    public init(url: URL, frame: CGRect) {
        self.player = AVPlayer(url: url)
        self.playerLayer = AVPlayerLayer(player: player)
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspect
        layer.addSublayer(playerLayer)
        playButton.setTitle("暂停", for: .normal)
        playButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            if self.player.rate == 0 { self.player.play(); self.playButton.setTitle("暂停", for: .normal) }
            else { self.player.pause(); self.playButton.setTitle("播放", for: .normal) }
        }, for: .touchUpInside)
        muteButton.setTitle("静音", for: .normal)
        muteButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.player.isMuted.toggle()
            self.muteButton.setTitle(self.player.isMuted ? "取消静音" : "静音", for: .normal)
        }, for: .touchUpInside)
        seekSlider.minimumValue = 0
        seekSlider.maximumValue = 1
        seekSlider.addAction(UIAction { [weak self] _ in
            guard let self = self, let duration = self.player.currentItem?.duration.seconds, duration.isFinite, duration > 0 else { return }
            self.player.seek(to: CMTime(seconds: duration * Double(self.seekSlider.value), preferredTimescale: 600))
        }, for: .valueChanged)
        let controls = UIStackView(arrangedSubviews: [playButton, seekSlider, muteButton])
        controls.spacing = 8
        controls.alignment = .center
        controls.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.85)
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            controls.heightAnchor.constraint(equalToConstant: 44)
        ])
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            guard let self = self, !self.seekSlider.isTracking, let duration = self.player.currentItem?.duration.seconds, duration.isFinite, duration > 0 else { return }
            self.seekSlider.value = Float(max(0, min(1, time.seconds / duration)))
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
        player.pause()
    }
}
