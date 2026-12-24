import UIKit
import WebKit
import CryptoKit
import SFUIKitDesign

/// Full-screen pure UIKit Slidev courseware presenter with independent per-slide vector ink annotation layers.
/// Each Slidev slide index keeps its own persistent ink strokes saved in Application Support.
final class SlidevCoursewareViewController: UIViewController {
    struct SlideStroke: Codable {
        struct Pt: Codable {
            let x: CGFloat
            let y: CGFloat
        }
        let colorHex: String
        let width: CGFloat
        var points: [Pt]
    }

    private let courseURL: URL
    private let webView: WKWebView
    private let inkLayer = SlidevInkOverlayView()
    private let slideLabel = UILabel()
    private let drawToggleBtn = UIButton(type: .system)
    private let barScroll = UIScrollView()
    private var urlObserver: NSKeyValueObservation?
    private var pencilRecognizer: SlidevPencilDrawingGestureRecognizer?
    private var currentSlide: Int = 1
    private var strokesBySlide: [Int: [SlideStroke]] = [:]
    var onCaptureToCanvas: ((UIImage) -> Void)?
    /// Default `false`: Apple Pencil draws automatically via `pencilRecognizer`, while finger touches
    /// pass straight through to the underlying `WKWebView` for scrolling/tapping/slide clicks.
    private var fingerDrawingEnabled = false

    init(url: URL) {
        self.courseURL = url
        let config = WKWebViewConfiguration()
        // Block floating Netlify badge/deploy widgets cleanly inside Slidev presentations.
        let hideNetlifyJS = """
        (function() {
          var css = document.createElement('style');
          css.textContent = 'a[href*="netlify.com"], .netlify-badge, [class*="netlify-badge"], #netlify-identity-widget, iframe[src*="netlify"] { display: none !important; visibility: hidden !important; pointer-events: none !important; }';
          (document.head || document.documentElement).appendChild(css);
          function purge() {
            document.querySelectorAll('a[href*="netlify.com"], .netlify-badge, [class*="netlify-badge"], #netlify-identity-widget').forEach(function(el){ el.remove(); });
          }
          purge();
          var obs = new MutationObserver(purge);
          obs.observe(document.documentElement, { childList: true, subtree: true });
        })();
        """
        config.userContentController.addUserScript(WKUserScript(source: hideNetlifyJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        title = "Slidev 课件批注"

        loadAnnotations()

        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.allowsBackForwardNavigationGestures = false
        webView.load(URLRequest(url: courseURL))
        view.addSubview(webView)

        inkLayer.translatesAutoresizingMaskIntoConstraints = false
        inkLayer.isUserInteractionEnabled = false
        inkLayer.onStrokesChanged = { [weak self] updated in
            guard let self = self else { return }
            self.strokesBySlide[self.currentSlide] = updated
            self.saveAnnotationsAsync()
        }
        view.addSubview(inkLayer)

        // Automatically capture Apple Pencil strokes while passing all finger touches directly to WKWebView.
        let pencilGR = SlidevPencilDrawingGestureRecognizer(targetInkLayer: inkLayer, ignoredView: barScroll)
        pencilGR.cancelsTouchesInView = true
        pencilGR.delaysTouchesBegan = false
        pencilGR.delaysTouchesEnded = false
        view.addGestureRecognizer(pencilGR)
        self.pencilRecognizer = pencilGR

        // Floating frosted control bar at bottom center
        let bar = SFFloatingPillView(axis: .horizontal)
        bar.contentStack.spacing = 6

        let prevBtn = makeIconBtn("chevron.left", label: "上一页") { [weak self] in self?.stepSlide(-1) }
        slideLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        slideLabel.textColor = .label
        slideLabel.text = "第 1 页"
        slideLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        slideLabel.textAlignment = .center
        let nextBtn = makeIconBtn("chevron.right", label: "下一页") { [weak self] in self?.stepSlide(1) }

        let sep = makeDivider()

        drawToggleBtn.setImage(UIImage(systemName: "pencil.tip.crop.circle"), for: .normal)
        drawToggleBtn.tintColor = SFDesignTokens.brandAccent
        drawToggleBtn.accessibilityLabel = "切换自动笔写 / 手指批注"
        drawToggleBtn.widthAnchor.constraint(equalToConstant: 44).isActive = true
        drawToggleBtn.heightAnchor.constraint(equalToConstant: 44).isActive = true
        drawToggleBtn.accessibilityValue = "自动模式：笔批注，指操作"
        drawToggleBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.fingerDrawingEnabled.toggle()
            self.inkLayer.isUserInteractionEnabled = self.fingerDrawingEnabled
            self.pencilRecognizer?.isEnabled = !self.fingerDrawingEnabled
            self.drawToggleBtn.accessibilityValue = self.fingerDrawingEnabled ? "手指也可批注" : "自动模式：笔批注，指操作"
            self.drawToggleBtn.tintColor = self.fingerDrawingEnabled ? SFDesignTokens.accentAmber : SFDesignTokens.brandAccent
            self.drawToggleBtn.setImage(
                UIImage(systemName: self.fingerDrawingEnabled ? "hand.draw" : "pencil.tip.crop.circle"),
                for: .normal
            )
        }, for: .touchUpInside)

        let undoBtn = makeIconBtn("arrow.uturn.backward", label: "撤销批注") { [weak self] in
            self?.inkLayer.undoLastStroke()
        }
        let clearBtn = makeIconBtn("trash", label: "清空当前页批注", tint: SFDesignTokens.accentRose) { [weak self] in
            self?.inkLayer.clearAll()
        }

        let redDot = makeColorBtn("#DC2626") { [weak self] in self?.inkLayer.strokeColorHex = "#DC2626" }
        let blueDot = makeColorBtn("#2563EB") { [weak self] in self?.inkLayer.strokeColorHex = "#2563EB" }
        let amberDot = makeColorBtn("#D97706") { [weak self] in self?.inkLayer.strokeColorHex = "#D97706" }
        let whiteDot = makeColorBtn("#FFFFFF") { [weak self] in self?.inkLayer.strokeColorHex = "#FFFFFF" }

        let captureBtn = makeIconBtn("photo", label: "截图插入画布", tint: SFDesignTokens.brandAccent) { [weak self] in
            self?.captureSlideToCanvas()
        }
        let sep2 = makeDivider()
        let closeBtn = makeIconBtn("xmark", label: "关闭课件") { [weak self] in
            self?.dismiss(animated: true)
        }

        [prevBtn, slideLabel, nextBtn, sep, drawToggleBtn, undoBtn, clearBtn, redDot, blueDot, amberDot, whiteDot, captureBtn, sep2, closeBtn].forEach {
            bar.contentStack.addArrangedSubview($0)
        }
        barScroll.translatesAutoresizingMaskIntoConstraints = false
        barScroll.showsHorizontalScrollIndicator = false
        view.addSubview(barScroll)
        barScroll.addSubview(bar)

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            inkLayer.topAnchor.constraint(equalTo: view.topAnchor),
            inkLayer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            inkLayer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            inkLayer.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            barScroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            barScroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            barScroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
            bar.topAnchor.constraint(equalTo: barScroll.contentLayoutGuide.topAnchor),
            bar.bottomAnchor.constraint(equalTo: barScroll.contentLayoutGuide.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: barScroll.contentLayoutGuide.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: barScroll.contentLayoutGuide.trailingAnchor),
            bar.heightAnchor.constraint(equalTo: barScroll.frameLayoutGuide.heightAnchor)
        ])

        // Observe Slidev URL changes (e.g. /1, /2, /3) to keep per-slide annotations isolated automatically.
        urlObserver = webView.observe(\.url, options: [.new]) { [weak self] _, change in
            guard let self = self, let newURL = change.newValue ?? nil else { return }
            let idx = Self.extractSlideIndex(from: newURL)
            if idx != self.currentSlide {
                DispatchQueue.main.async {
                    self.switchToSlide(idx)
                }
            }
        }
        switchToSlide(Self.extractSlideIndex(from: courseURL))
    }

    deinit {
        urlObserver?.invalidate()
    }

    private func captureSlideToCanvas() {
        barScroll.isHidden = true
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        webView.takeSnapshot(with: config) { [weak self] snapshot, _ in
            guard let self = self else { return }
            defer { self.barScroll.isHidden = false }
            guard let bg = snapshot else { return }
            guard let merged = SFDesignTokens.renderSRGBImage(size: self.view.bounds.size, scale: UIScreen.main.scale, opaque: true, draw: { ctx in
                bg.draw(in: self.webView.frame)
                self.inkLayer.layer.render(in: ctx)
            }) else { return }
            let cb = self.onCaptureToCanvas
            self.dismiss(animated: true) { cb?(merged) }
        }
    }

    private func stepSlide(_ delta: Int) {
        let next = max(1, currentSlide + delta)
        let keyCode = delta > 0 ? "ArrowRight" : "ArrowLeft"
        let js = "document.dispatchEvent(new KeyboardEvent('keydown', { key: '\(keyCode)', bubbles: true }));"
        webView.evaluateJavaScript(js, completionHandler: nil)
        switchToSlide(next)
    }

    private func switchToSlide(_ index: Int) {
        currentSlide = max(1, index)
        slideLabel.text = "第 \(currentSlide) 页"
        inkLayer.strokes = strokesBySlide[currentSlide] ?? []
    }

    private static func extractSlideIndex(from url: URL) -> Int {
        if let last = Int(url.lastPathComponent), last > 0 { return last }
        if let frag = url.fragment?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), let n = Int(frag), n > 0 {
            return n
        }
        return 1
    }

    private func storageURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("SampiFolioSlidev", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let hash = SHA256.hash(data: Data(courseURL.absoluteString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(hash).json")
    }

    private func loadAnnotations() {
        guard let url = storageURL(),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: [SlideStroke]].self, from: data) else { return }
        strokesBySlide = Dictionary(uniqueKeysWithValues: decoded.compactMap { k, v in
            Int(k).map { ($0, v) }
        })
    }

    private func saveAnnotationsAsync() {
        guard let url = storageURL() else { return }
        let payload = Dictionary(uniqueKeysWithValues: strokesBySlide.map { (String($0.key), $0.value) })
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(payload) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func makeIconBtn(_ symbol: String, label: String, tint: UIColor = .label, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: symbol), for: .normal)
        b.setPreferredSymbolConfiguration(SFDesignTokens.actionSymbolConfiguration, forImageIn: .normal)
        b.tintColor = tint
        b.accessibilityLabel = label
        b.widthAnchor.constraint(equalToConstant: 44).isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    private func makeColorBtn(_ hex: String, action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.accessibilityLabel = ["#DC2626": "红色", "#2563EB": "蓝色", "#D97706": "橙色", "#FFFFFF": "白色"][hex] ?? "画笔颜色"
        b.widthAnchor.constraint(equalToConstant: 44).isActive = true
        b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let swatch = UIView()
        swatch.isUserInteractionEnabled = false
        swatch.backgroundColor = SlidevInkOverlayView.color(hex: hex)
        swatch.layer.cornerRadius = 11
        swatch.layer.borderWidth = 1
        swatch.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        swatch.translatesAutoresizingMaskIntoConstraints = false
        b.addSubview(swatch)
        NSLayoutConstraint.activate([
            swatch.centerXAnchor.constraint(equalTo: b.centerXAnchor),
            swatch.centerYAnchor.constraint(equalTo: b.centerYAnchor),
            swatch.widthAnchor.constraint(equalToConstant: 22),
            swatch.heightAnchor.constraint(equalToConstant: 22)
        ])
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    @objc private func handleEscapeKey() {
        dismiss(animated: true)
    }

    override var keyCommands: [UIKeyCommand]? {
        [SFGlassComponents.escapeKeyCommand(action: #selector(handleEscapeKey))]
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: true)
        return true
    }

    private func makeDivider() -> UIView {
        let v = UIView()
        v.backgroundColor = UIColor.separator.withAlphaComponent(0.5)
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 1),
            v.heightAnchor.constraint(equalToConstant: 18)
        ])
        return v
    }
}

private final class SlidevInkOverlayView: UIView {
    var strokes: [SlidevCoursewareViewController.SlideStroke] = [] {
        didSet { setNeedsDisplay() }
    }
    var strokeColorHex: String = "#DC2626"
    var onStrokesChanged: (([SlidevCoursewareViewController.SlideStroke]) -> Void)?
    private var activeStroke: SlidevCoursewareViewController.SlideStroke?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func undoLastStroke() {
        guard !strokes.isEmpty else { return }
        strokes.removeLast()
        onStrokesChanged?(strokes)
    }

    func clearAll() {
        guard !strokes.isEmpty else { return }
        strokes.removeAll()
        onStrokesChanged?(strokes)
    }

    func beginStroke(at p: CGPoint) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        activeStroke = .init(
            colorHex: strokeColorHex,
            width: 3.5,
            points: [.init(x: p.x / bounds.width, y: p.y / bounds.height)]
        )
        setNeedsDisplay()
    }

    func appendPoint(_ p: CGPoint) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        activeStroke?.points.append(.init(x: p.x / bounds.width, y: p.y / bounds.height))
        setNeedsDisplay()
    }

    func endStroke() {
        if let done = activeStroke, done.points.count >= 2 {
            strokes.append(done)
            onStrokesChanged?(strokes)
        }
        activeStroke = nil
        setNeedsDisplay()
    }

    func cancelStroke() {
        activeStroke = nil
        setNeedsDisplay()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        beginStroke(at: t.location(in: self))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        appendPoint(t.location(in: self))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        endStroke()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelStroke()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let list = activeStroke.map { strokes + [$0] } ?? strokes
        for s in list where s.points.count >= 2 {
            ctx.setStrokeColor(Self.color(hex: s.colorHex).cgColor)
            ctx.setLineWidth(s.width)
            ctx.beginPath()
            let p0 = s.points[0]
            ctx.move(to: CGPoint(x: p0.x * rect.width, y: p0.y * rect.height))
            for pt in s.points.dropFirst() {
                ctx.addLine(to: CGPoint(x: pt.x * rect.width, y: pt.y * rect.height))
            }
            ctx.strokePath()
        }
    }

    static func color(hex: String) -> UIColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let v = UInt32(cleaned, radix: 16) else { return .systemRed }
        return UIColor(
            red: CGFloat((v >> 16) & 0xFF) / 255.0,
            green: CGFloat((v >> 8) & 0xFF) / 255.0,
            blue: CGFloat(v & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}

/// Captures ONLY Apple Pencil touches for drawing on `SlidevInkOverlayView` while letting
/// all finger touches pass straight through to `WKWebView` (zero mode-switching friction).
private final class SlidevPencilDrawingGestureRecognizer: UIGestureRecognizer {
    private weak var inkLayer: SlidevInkOverlayView?
    private weak var ignoredView: UIView?
    private var activeTouch: UITouch?

    init(targetInkLayer: SlidevInkOverlayView, ignoredView: UIView) {
        self.inkLayer = targetInkLayer
        self.ignoredView = ignoredView
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard activeTouch == nil,
              let touch = touches.first(where: { $0.type == .pencil }),
              let inkLayer = inkLayer else {
            state = .failed
            return
        }
        if let ignored = ignoredView, !ignored.isHidden {
            let ptInIgnored = touch.location(in: ignored)
            if ignored.bounds.contains(ptInIgnored) {
                state = .failed
                return
            }
        }
        activeTouch = touch
        inkLayer.beginStroke(at: touch.location(in: inkLayer))
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let active = activeTouch, touches.contains(active), let inkLayer = inkLayer else { return }
        inkLayer.appendPoint(active.location(in: inkLayer))
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let active = activeTouch, touches.contains(active), let inkLayer = inkLayer else { return }
        inkLayer.endStroke()
        activeTouch = nil
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let active = activeTouch, touches.contains(active) {
            inkLayer?.cancelStroke()
            activeTouch = nil
            state = .cancelled
        }
    }

    override func reset() {
        super.reset()
        activeTouch = nil
    }
}
