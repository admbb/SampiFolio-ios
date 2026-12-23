import UIKit
import WebKit
import SFModel
import SFMath
import SFUIKitDesign

/// Pure UIKit LaTeX formula editor with live offline KaTeX WebKit preview,
/// syntax error reporting, symbol bar, and HS/University presets.
public final class FormulaEditorViewController: UIViewController, WKNavigationDelegate {
    public var isEmbedded: Bool = false
    public var onInsertFormula: ((SFFormulaItem) -> Void)?
    public var onSendToGeoGebra: ((String) -> Void)?

    private let latexView = UITextView()
    private let previewContainer = UIView()
    private let previewWebView: WKWebView
    private let previewErrorLabel = UILabel()
    private let sizeSlider = UISlider()
    private let sizeLabel = UILabel()

    private var previewReady = false
    private var previewDebounce: DispatchWorkItem?
    private var lastMeasuredSize = CGSize(width: 440, height: 84)

    public override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        self.previewWebView = WKWebView(frame: .zero, configuration: config)
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "公式编辑器"
        view.backgroundColor = .systemGroupedBackground

        latexView.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .regular))
        latexView.adjustsFontForContentSizeCategory = true
        latexView.accessibilityLabel = "LaTeX 公式"
        latexView.text = "\\int_a^b f(x)\\,dx = F(b) - F(a)"
        latexView.layer.cornerRadius = SFDesignTokens.cornerCard
        latexView.layer.cornerCurve = .continuous
        latexView.layer.borderWidth = 0.6
        latexView.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        latexView.backgroundColor = SFDesignTokens.surfaceElevated
        latexView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        latexView.autocapitalizationType = .none
        latexView.autocorrectionType = .no
        let keyboardBar = UIToolbar()
        keyboardBar.sizeToFit()
        keyboardBar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: "收起键盘", style: .done, target: self, action: #selector(dismissKeyboard))
        ]
        latexView.inputAccessoryView = keyboardBar
        latexView.heightAnchor.constraint(greaterThanOrEqualToConstant: 88).isActive = true

        // Live offline KaTeX preview container
        previewContainer.backgroundColor = SFDesignTokens.surfaceElevated
        previewContainer.layer.cornerRadius = SFDesignTokens.cornerCard
        previewContainer.layer.cornerCurve = .continuous
        previewContainer.layer.borderWidth = 0.6
        previewContainer.layer.borderColor = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        previewContainer.clipsToBounds = true
        previewContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 112).isActive = true

        previewWebView.translatesAutoresizingMaskIntoConstraints = false
        previewWebView.isOpaque = false
        previewWebView.backgroundColor = .clear
        previewWebView.scrollView.backgroundColor = .clear
        previewWebView.scrollView.showsVerticalScrollIndicator = false
        previewWebView.navigationDelegate = self
        previewContainer.addSubview(previewWebView)
        NSLayoutConstraint.activate([
            previewWebView.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 4),
            previewWebView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -4),
            previewWebView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 6),
            previewWebView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -6)
        ])

        previewErrorLabel.font = .preferredFont(forTextStyle: .footnote)
        previewErrorLabel.adjustsFontForContentSizeCategory = true
        previewErrorLabel.textColor = .systemRed
        previewErrorLabel.numberOfLines = 0
        previewErrorLabel.isHidden = true

        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") {
            previewWebView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            previewErrorLabel.text = "未找到内置 KaTeX 渲染资源（katex/index.html）。"
            previewErrorLabel.isHidden = false
        }

        let symScroll = UIScrollView()
        symScroll.showsHorizontalScrollIndicator = false
        let symStack = UIStackView()
        symStack.spacing = 6
        symStack.translatesAutoresizingMaskIntoConstraints = false
        symScroll.addSubview(symStack)
        for sym in SFFormulaPresets.symbols {
            let b = UIButton(type: .system)
            b.setTitle(sym, for: .normal)
            b.titleLabel?.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .medium))
            b.titleLabel?.adjustsFontForContentSizeCategory = true
            b.backgroundColor = .tertiarySystemGroupedBackground
            b.layer.cornerRadius = 8
            b.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            b.addAction(UIAction { [weak self] _ in
                self?.latexView.insertText(sym)
                self?.schedulePreviewUpdate()
            }, for: .touchUpInside)
            symStack.addArrangedSubview(b)
        }
        symScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        let presetScroll = UIScrollView()
        let presetStack = UIStackView()
        presetStack.axis = .vertical
        presetStack.spacing = 6
        presetStack.translatesAutoresizingMaskIntoConstraints = false
        presetScroll.addSubview(presetStack)
        presetScroll.heightAnchor.constraint(equalToConstant: 200).isActive = true

        for p in SFFormulaPresets.all {
            let btn = UIButton(type: .system)
            btn.setTitle("[\(p.category)] \(p.title)   \(p.latex)", for: .normal)
            btn.contentHorizontalAlignment = .leading
            btn.titleLabel?.font = .preferredFont(forTextStyle: .body)
            btn.titleLabel?.adjustsFontForContentSizeCategory = true
            btn.titleLabel?.numberOfLines = 0
            btn.backgroundColor = .secondarySystemGroupedBackground
            btn.layer.cornerRadius = 10
            btn.contentEdgeInsets = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            btn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            btn.addAction(UIAction { [weak self] _ in
                self?.latexView.text = p.latex
                self?.schedulePreviewUpdate(immediate: true)
            }, for: .touchUpInside)
            presetStack.addArrangedSubview(btn)
        }

        sizeSlider.minimumValue = 22
        sizeSlider.maximumValue = 64
        sizeSlider.value = 34
        sizeLabel.font = .preferredFont(forTextStyle: .subheadline)
        sizeLabel.adjustsFontForContentSizeCategory = true
        sizeLabel.numberOfLines = 0
        sizeLabel.textColor = .secondaryLabel
        sizeLabel.text = "字号：34pt"
        sizeSlider.accessibilityLabel = "插入公式的字号"
        sizeSlider.accessibilityValue = "34 磅"
        sizeSlider.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let pt = Int(self.sizeSlider.value.rounded())
            self.sizeLabel.text = "字号：\(pt)pt"
            self.sizeSlider.accessibilityValue = "\(pt) 磅"
            self.schedulePreviewUpdate()
        }, for: .valueChanged)
        let sizeRow = SFAdaptiveActionStack(arrangedSubviews: [sizeLabel, sizeSlider])
        sizeRow.minimumHorizontalWidth = 300
        sizeRow.spacing = 10

        let clearBtn = UIButton(type: .system)
        clearBtn.setTitle("清空", for: .normal)
        SFDesignTokens.styleActionButton(clearBtn)
        clearBtn.backgroundColor = SFDesignTokens.subtleFill
        clearBtn.setTitleColor(.label, for: .normal)
        clearBtn.layer.cornerRadius = SFDesignTokens.cornerCard
        clearBtn.layer.cornerCurve = .continuous
        clearBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        clearBtn.addAction(UIAction { [weak self] _ in
            self?.latexView.text = ""
            self?.schedulePreviewUpdate(immediate: true)
        }, for: .touchUpInside)

        let ggbBtn = UIButton(type: .system)
        ggbBtn.setTitle("发 GGB", for: .normal)
        SFDesignTokens.styleActionButton(ggbBtn)
        ggbBtn.backgroundColor = SFDesignTokens.accentViolet.withAlphaComponent(0.14)
        ggbBtn.setTitleColor(SFDesignTokens.accentViolet, for: .normal)
        ggbBtn.layer.cornerRadius = SFDesignTokens.cornerCard
        ggbBtn.layer.cornerCurve = .continuous
        ggbBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        ggbBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let raw = SFLatexSanitizer.sanitize(self.latexView.text ?? "")
            guard !raw.isEmpty else { return }
            let cmd: String
            switch RustMathBridge.latexToGeoGebra(raw) {
            case .success(let c) where !c.isEmpty: cmd = c
            default: cmd = raw
            }
            let callback = self.onSendToGeoGebra
            if self.isEmbedded {
                callback?(cmd)
            } else {
                self.dismiss(animated: true) { callback?(cmd) }
            }
        }, for: .touchUpInside)

        let insertBtn = UIButton(type: .system)
        insertBtn.setTitle("插入公式", for: .normal)
        SFDesignTokens.styleActionButton(insertBtn)
        insertBtn.backgroundColor = SFDesignTokens.accentBlue
        insertBtn.setTitleColor(.white, for: .normal)
        insertBtn.layer.cornerRadius = SFDesignTokens.cornerCard
        insertBtn.layer.cornerCurve = .continuous
        insertBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        insertBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let sanitized = SFLatexSanitizer.sanitize(self.latexView.text ?? "")
            guard !sanitized.isEmpty else { return }
            let boxW = max(120, min(960, self.lastMeasuredSize.width))
            let boxH = max(52, min(520, self.lastMeasuredSize.height))
            let item = SFFormulaItem(
                worldRect: CGRect(x: 120, y: 180, width: boxW, height: boxH),
                latex: sanitized,
                fontSize: CGFloat(self.sizeSlider.value),
                tintARGB: 0xFF0F172A
            )
            self.onInsertFormula?(item)
            if !self.isEmbedded {
                self.dismiss(animated: true)
            }
        }, for: .touchUpInside)

        let btnRow = SFAdaptiveActionStack(arrangedSubviews: [clearBtn, ggbBtn, insertBtn])
        btnRow.spacing = 8
        btnRow.distribution = .fillEqually

        let stack = UIStackView(arrangedSubviews: [previewContainer, previewErrorLabel, latexView, symScroll, sizeRow, presetScroll, btnRow])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -14),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
            symStack.topAnchor.constraint(equalTo: symScroll.contentLayoutGuide.topAnchor),
            symStack.bottomAnchor.constraint(equalTo: symScroll.contentLayoutGuide.bottomAnchor),
            symStack.leadingAnchor.constraint(equalTo: symScroll.contentLayoutGuide.leadingAnchor),
            symStack.trailingAnchor.constraint(equalTo: symScroll.contentLayoutGuide.trailingAnchor),
            symStack.heightAnchor.constraint(equalTo: symScroll.frameLayoutGuide.heightAnchor),
            presetStack.topAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.topAnchor),
            presetStack.bottomAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.bottomAnchor),
            presetStack.leadingAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.leadingAnchor),
            presetStack.trailingAnchor.constraint(equalTo: presetScroll.contentLayoutGuide.trailingAnchor),
            presetStack.widthAnchor.constraint(equalTo: presetScroll.frameLayoutGuide.widthAnchor)
        ])

        NotificationCenter.default.addObserver(
            self, selector: #selector(handleTextChange), name: UITextView.textDidChangeNotification, object: latexView
        )
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        let border = SFDesignTokens.hairlineBorder.resolvedColor(with: traitCollection).cgColor
        latexView.layer.borderColor = border
        previewContainer.layer.borderColor = border
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            schedulePreviewUpdate(immediate: true)
        }
    }

    deinit {
        previewDebounce?.cancel()
        previewWebView.navigationDelegate = nil
        NotificationCenter.default.removeObserver(self)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        previewReady = true
        webView.evaluateJavaScript("document.body.classList.add('preview');", completionHandler: nil)
        updatePreview()
    }

    @objc private func dismissKeyboard() { view.endEditing(true) }

    @objc private func handleTextChange() { schedulePreviewUpdate() }

    private func schedulePreviewUpdate(immediate: Bool = false) {
        previewDebounce?.cancel()
        if immediate {
            updatePreview()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.updatePreview()
        }
        previewDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func updatePreview() {
        guard previewReady else { return }
        let sanitized = SFLatexSanitizer.sanitize(latexView.text ?? "")
        if sanitized.isEmpty {
            previewErrorLabel.isHidden = true
            lastMeasuredSize = CGSize(width: 240, height: 68)
            previewWebView.callAsyncJavaScript(
                "if (typeof window.__sfRenderKaTeX === 'function') { return await window.__sfRenderKaTeX('', 26, color, true, false); } return null;",
                arguments: ["color": "#0f172a"],
                in: nil,
                in: .page,
                completionHandler: nil
            )
            return
        }

        let isDark = traitCollection.userInterfaceStyle == .dark
        let previewColor = isDark ? "#f1f5f9" : "#0f172a"
        let targetFontSize = Double(max(20, min(64, sizeSlider.value)))
        let script = """
        if (typeof window.__sfRenderKaTeX === 'function') {
          return await window.__sfRenderKaTeX(latex, previewSize, color, true, false);
        }
        return { ok: false, width: 0, height: 0, error: 'KaTeX 预览脚本未就绪' };
        """
        let args: [String: Any] = [
            "latex": sanitized,
            "previewSize": min(32.0, targetFontSize),
            "color": previewColor
        ]
        previewWebView.callAsyncJavaScript(script, arguments: args, in: nil, in: .page) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let raw):
                if let dict = raw as? [String: Any] {
                    let errMsg = (dict["error"] as? String) ?? ""
                    self.previewErrorLabel.text = errMsg.isEmpty ? nil : "LaTeX 语法错误：\(errMsg)"
                    self.previewErrorLabel.isHidden = errMsg.isEmpty

                    let w = (dict["width"] as? NSNumber)?.doubleValue ?? 440
                    let h = (dict["height"] as? NSNumber)?.doubleValue ?? 84
                    // Scale preview metrics proportionally if user chose a larger/smaller canvas font size.
                    let previewUsed = min(32.0, targetFontSize)
                    let ratio = targetFontSize / max(1.0, previewUsed)
                    self.lastMeasuredSize = CGSize(
                        width: max(120, min(960, w * ratio)),
                        height: max(52, min(520, h * ratio))
                    )
                }
            case .failure(let err):
                self.previewErrorLabel.text = "预览渲染失败：\(err.localizedDescription)"
                self.previewErrorLabel.isHidden = false
            }
        }
    }
}
