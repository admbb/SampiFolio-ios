import UIKit
import WebKit
import SFUIKitDesign

/// Structured Markdown block produced by `SFMarkdownParser`.
public enum SFMarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bulletItem(marker: String, text: String)
    case codeBlock(language: String, code: String)
    case quote(String)
    case displayMath(String)
    case divider
}

/// Lightweight inline segment distinguishing prose, bold, inline code, and inline LaTeX math.
public enum SFMarkdownInlineSegment: Equatable {
    case text(String)
    case bold(String)
    case code(String)
    case inlineMath(String)
}

/// Zero-dependency Markdown + LaTeX block/inline parser tuned for LLM math tutor output.
public enum SFMarkdownParser {
    public static func parseBlocks(_ raw: String) -> [SFMarkdownBlock] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [SFMarkdownBlock] = []
        var paragraphBuffer: [String] = []
        var i = 0

        func flushParagraph() {
            let joined = paragraphBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.paragraph(joined))
            }
            paragraphBuffer.removeAll(keepingCapacity: true)
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // Fenced code block ```lang
            if trimmed.hasPrefix("```") {
                flushParagraph()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                blocks.append(.codeBlock(language: lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // Display math $$...$$ or \[...\]
            if trimmed.hasPrefix("$$") {
                flushParagraph()
                let afterOpen = String(trimmed.dropFirst(2))
                if afterOpen.hasSuffix("$$") && afterOpen.count >= 2 {
                    let latex = String(afterOpen.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                    blocks.append(.displayMath(latex))
                    i += 1
                } else {
                    var mathLines: [String] = []
                    if !afterOpen.trimmingCharacters(in: .whitespaces).isEmpty {
                        mathLines.append(afterOpen)
                    }
                    i += 1
                    while i < lines.count {
                        let cur = lines[i]
                        if let closeRange = cur.range(of: "$$") {
                            let before = String(cur[..<closeRange.lowerBound])
                            if !before.trimmingCharacters(in: .whitespaces).isEmpty {
                                mathLines.append(before)
                            }
                            i += 1
                            break
                        }
                        mathLines.append(cur)
                        i += 1
                    }
                    blocks.append(.displayMath(mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
                }
                continue
            }

            if trimmed.hasPrefix("\\[") {
                flushParagraph()
                let afterOpen = String(trimmed.dropFirst(2))
                if afterOpen.hasSuffix("\\]") && afterOpen.count >= 2 {
                    let latex = String(afterOpen.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                    blocks.append(.displayMath(latex))
                    i += 1
                } else {
                    var mathLines: [String] = []
                    if !afterOpen.trimmingCharacters(in: .whitespaces).isEmpty {
                        mathLines.append(afterOpen)
                    }
                    i += 1
                    while i < lines.count {
                        let cur = lines[i]
                        if let closeRange = cur.range(of: "\\]") {
                            let before = String(cur[..<closeRange.lowerBound])
                            if !before.trimmingCharacters(in: .whitespaces).isEmpty {
                                mathLines.append(before)
                            }
                            i += 1
                            break
                        }
                        mathLines.append(cur)
                        i += 1
                    }
                    blocks.append(.displayMath(mathLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
                }
                continue
            }

            // Horizontal rule --- or ***
            if (trimmed.count >= 3 && trimmed.allSatisfy({ $0 == "-" || $0 == " " }) && trimmed.filter({ $0 == "-" }).count >= 3)
                || (trimmed.count >= 3 && trimmed.allSatisfy({ $0 == "*" || $0 == " " }) && trimmed.filter({ $0 == "*" }).count >= 3) {
                flushParagraph()
                blocks.append(.divider)
                i += 1
                continue
            }

            // Heading #, ##, ###...
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" }).count
                if hashes >= 1 && hashes <= 6 && trimmed.dropFirst(hashes).first == " " {
                    flushParagraph()
                    let text = trimmed.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces)
                    blocks.append(.heading(level: hashes, text: text))
                    i += 1
                    continue
                }
            }

            // Blockquote > ...
            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoteLines: [String] = []
                while i < lines.count {
                    let qTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    guard qTrim.hasPrefix(">") else { break }
                    var content = String(qTrim.dropFirst(1))
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoteLines.append(content)
                    i += 1
                }
                blocks.append(.quote(quoteLines.joined(separator: "\n")))
                continue
            }

            // Bullet list (- / * / •)
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                flushParagraph()
                blocks.append(.bulletItem(marker: "•", text: String(trimmed.dropFirst(2))))
                i += 1
                continue
            }

            // Numbered list (1. / 2. / ...)
            if let dotIdx = trimmed.firstIndex(of: "."),
               dotIdx > trimmed.startIndex,
               trimmed[..<dotIdx].allSatisfy(\.isNumber),
               trimmed.index(after: dotIdx) < trimmed.endIndex,
               trimmed[trimmed.index(after: dotIdx)] == " " {
                flushParagraph()
                let num = String(trimmed[..<dotIdx])
                let restStart = trimmed.index(dotIdx, offsetBy: 2)
                blocks.append(.bulletItem(marker: "\(num).", text: String(trimmed[restStart...])))
                i += 1
                continue
            }

            paragraphBuffer.append(line)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    public static func parseInline(_ input: String) -> [SFMarkdownInlineSegment] {
        var result: [SFMarkdownInlineSegment] = []
        var buffer = ""
        var idx = input.startIndex

        func flushText() {
            if !buffer.isEmpty {
                result.append(.text(buffer))
                buffer = ""
            }
        }

        while idx < input.endIndex {
            // Inline code `...`
            if input[idx] == "`" {
                let next = input.index(after: idx)
                if let end = input[next...].firstIndex(of: "`") {
                    flushText()
                    result.append(.code(String(input[next..<end])))
                    idx = input.index(after: end)
                    continue
                }
            }

            // Inline math \(...\)
            if input[idx] == "\\", input.index(after: idx) < input.endIndex, input[input.index(after: idx)] == "(" {
                let start = input.index(idx, offsetBy: 2)
                if let endRange = input[start...].range(of: "\\)") {
                    flushText()
                    result.append(.inlineMath(String(input[start..<endRange.lowerBound])))
                    idx = endRange.upperBound
                    continue
                }
            }

            // Inline math $...$ (skip $$ and unclosed $)
            if input[idx] == "$" {
                let next = input.index(after: idx)
                if next < input.endIndex, input[next] != "$",
                   let end = input[next...].firstIndex(of: "$"),
                   end > next {
                    let candidate = String(input[next..<end])
                    if !candidate.hasPrefix(" ") && !candidate.hasSuffix(" ") {
                        flushText()
                        result.append(.inlineMath(candidate))
                        idx = input.index(after: end)
                        continue
                    }
                }
            }

            // Bold **...**
            if input[idx] == "*",
               let second = input.index(idx, offsetBy: 1, limitedBy: input.endIndex),
               second < input.endIndex, input[second] == "*" {
                let start = input.index(idx, offsetBy: 2)
                if let endRange = input[start...].range(of: "**"), endRange.lowerBound > start {
                    flushText()
                    result.append(.bold(String(input[start..<endRange.lowerBound])))
                    idx = endRange.upperBound
                    continue
                }
            }

            buffer.append(input[idx])
            idx = input.index(after: idx)
        }
        flushText()
        return result
    }

    static func toAttributedString(_ raw: String, baseSize: CGFloat, textColor: UIColor = .label) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let regularFont = UIFont.systemFont(ofSize: baseSize, weight: .regular)
        let boldFont = UIFont.systemFont(ofSize: baseSize, weight: .semibold)
        let monoFont = UIFont.monospacedSystemFont(ofSize: max(12, baseSize - 1), weight: .regular)
        let mathFont = UIFont.monospacedSystemFont(ofSize: max(12, baseSize - 0.5), weight: .medium)

        for seg in parseInline(raw) {
            switch seg {
            case .text(let s):
                out.append(NSAttributedString(string: s, attributes: [.font: regularFont, .foregroundColor: textColor]))
            case .bold(let s):
                out.append(NSAttributedString(string: s, attributes: [.font: boldFont, .foregroundColor: textColor]))
            case .code(let s):
                out.append(NSAttributedString(string: " \(s) ", attributes: [
                    .font: monoFont,
                    .foregroundColor: SFDesignTokens.accentIndigo,
                    .backgroundColor: UIColor.tertiarySystemFill
                ]))
            case .inlineMath(let latex):
                out.append(NSAttributedString(string: " \(latex) ", attributes: [
                    .font: mathFont,
                    .foregroundColor: SFDesignTokens.accent,
                    .backgroundColor: SFDesignTokens.accent.withAlphaComponent(0.08)
                ]))
            }
        }
        return out
    }
}

/// Native pure-UIKit Markdown block stack with offline display-math cards (zero WebKit overhead).
public final class MarkdownBlockStackView: UIView {
    public var onCopyLatex: ((String) -> Void)?
    public var onInsertFormula: ((String) -> Void)?

    private let stack = UIStackView()
    private var separatorBorderViews: [UIView] = []
    private var accentBorderViews: [UIView] = []

    public override init(frame: CGRect) {
        super.init(frame: frame)
        SFDesignTokens.styleContentSurface(self)
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        let sep = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        let acc = SFDesignTokens.accent.resolvedColor(with: traitCollection).withAlphaComponent(0.25).cgColor
        for v in separatorBorderViews { v.layer.borderColor = sep }
        for v in accentBorderViews { v.layer.borderColor = acc }
    }

    public func render(markdown: String) {
        separatorBorderViews.removeAll()
        accentBorderViews.removeAll()
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let blocks = SFMarkdownParser.parseBlocks(markdown)
        if blocks.isEmpty {
            let empty = UILabel()
            empty.text = "暂无排版内容。"
            empty.font = .preferredFont(forTextStyle: .footnote)
            empty.textColor = .secondaryLabel
            stack.addArrangedSubview(empty)
            return
        }
        for block in blocks {
            stack.addArrangedSubview(makeView(for: block))
        }
    }

    private func makeView(for block: SFMarkdownBlock) -> UIView {
        switch block {
        case .heading(let level, let text):
            let lbl = UILabel()
            lbl.numberOfLines = 0
            let size: CGFloat = level == 1 ? 19 : (level == 2 ? 17 : 15.5)
            lbl.font = .systemFont(ofSize: size, weight: .bold)
            lbl.textColor = .label
            lbl.text = text
            return lbl

        case .paragraph(let text):
            let lbl = UILabel()
            lbl.numberOfLines = 0
            lbl.attributedText = SFMarkdownParser.toAttributedString(text, baseSize: 15)
            return lbl

        case .bulletItem(let marker, let text):
            let row = UIStackView()
            row.spacing = 6
            row.alignment = .firstBaseline
            let m = UILabel()
            m.text = marker
            m.font = .systemFont(ofSize: 15, weight: .semibold)
            m.textColor = SFDesignTokens.accent
            m.setContentHuggingPriority(.required, for: .horizontal)
            let body = UILabel()
            body.numberOfLines = 0
            body.attributedText = SFMarkdownParser.toAttributedString(text, baseSize: 15)
            row.addArrangedSubview(m)
            row.addArrangedSubview(body)
            return row

        case .quote(let text):
            let box = UIView()
            box.backgroundColor = SFDesignTokens.accent.withAlphaComponent(0.06)
            box.layer.cornerRadius = 8
        box.layer.cornerCurve = .continuous
            let bar = UIView()
            bar.backgroundColor = SFDesignTokens.accent.withAlphaComponent(0.75)
            bar.layer.cornerRadius = 1.5
            bar.translatesAutoresizingMaskIntoConstraints = false
            let lbl = UILabel()
            lbl.numberOfLines = 0
            lbl.attributedText = SFMarkdownParser.toAttributedString(text, baseSize: 14, textColor: .secondaryLabel)
            lbl.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(bar)
            box.addSubview(lbl)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
                bar.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
                bar.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
                bar.widthAnchor.constraint(equalToConstant: 3),
                lbl.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 8),
                lbl.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
                lbl.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
                lbl.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8)
            ])
            return box

        case .codeBlock(let language, let code):
            let box = UIView()
            box.backgroundColor = .tertiarySystemBackground
            box.layer.cornerRadius = 10
        box.layer.cornerCurve = .continuous
            box.layer.borderWidth = 0.5
            SFDesignTokens.setBorder(box, color: .separator)
            separatorBorderViews.append(box)
            let header = UILabel()
            header.text = language.isEmpty ? "代码" : language
            header.font = .systemFont(ofSize: 11, weight: .semibold)
            header.textColor = .secondaryLabel
            let body = UILabel()
            body.text = code
            body.numberOfLines = 0
            body.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
            body.textColor = .label
            let v = UIStackView(arrangedSubviews: [header, body])
            v.axis = .vertical
            v.spacing = 4
            v.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(v)
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
                v.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
                v.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
                v.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10)
            ])
            return box

        case .displayMath(let latex):
            let box = UIView()
            box.backgroundColor = SFDesignTokens.accent.withAlphaComponent(0.07)
            box.layer.cornerRadius = 10
        box.layer.cornerCurve = .continuous
            box.layer.borderWidth = 0.5
            SFDesignTokens.setBorder(box, color: SFDesignTokens.accent.withAlphaComponent(0.25))
            accentBorderViews.append(box)

            let formula = UILabel()
            formula.text = latex
            formula.numberOfLines = 0
            formula.textAlignment = .center
            formula.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13.5, weight: .medium))
            formula.adjustsFontForContentSizeCategory = true
            formula.textColor = .label

            let copyBtn = SFDesignTokens.button()
            copyBtn.setTitle("复制 LaTeX", for: .normal)
            SFDesignTokens.styleActionButton(copyBtn)
            copyBtn.accessibilityLabel = "复制公式 LaTeX"
            copyBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            copyBtn.addAction(UIAction { [weak self] _ in
                UIPasteboard.general.string = latex
                self?.onCopyLatex?(latex)
            }, for: .touchUpInside)

            var actionViews: [UIView] = [UIView(), copyBtn]
            if onInsertFormula != nil {
                let insertBtn = SFDesignTokens.button()
                insertBtn.setTitle("插入公式", for: .normal)
                SFDesignTokens.styleActionButton(insertBtn)
                insertBtn.accessibilityLabel = "插入公式到画布"
                insertBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                insertBtn.addAction(UIAction { [weak self] _ in
                    self?.onInsertFormula?(latex)
                }, for: .touchUpInside)
                actionViews.append(insertBtn)
            }
            let actions = UIStackView(arrangedSubviews: actionViews)
            actions.spacing = 10

            let v = UIStackView(arrangedSubviews: [formula, actions])
            v.axis = .vertical
            v.spacing = 6
            v.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(v)
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
                v.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
                v.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
                v.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10)
            ])
            return box

        case .divider:
            let line = UIView()
            line.backgroundColor = .separator
            line.heightAnchor.constraint(equalToConstant: 1).isActive = true
            return line
        }
    }
}

private final class WeakMarkdownScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: MarkdownKaTeXPreviewView?
    init(target: MarkdownKaTeXPreviewView) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "sfInsertFormula", let latex = message.body as? String, !latex.isEmpty {
            DispatchQueue.main.async { [weak target = self.target] in
                target?.onInsertFormula?(latex)
            }
        }
    }
}

/// Single shared offline KaTeX WebView previewing parsed Markdown blocks + inline/display LaTeX.
/// Reuses bundled `katex/index.html` via `loadFileURL` so relative fonts load reliably with zero CDN access.
public final class MarkdownKaTeXPreviewView: UIView, WKNavigationDelegate {
    private let webView: WKWebView
    private var ready = false
    private var pendingMarkdown: String?
    private var heightConstraint: NSLayoutConstraint?

    public var onFallbackNeeded: (() -> Void)?
    public var onInsertFormula: ((String) -> Void)?

    public override init(frame: CGRect) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init(frame: frame)
        config.userContentController.add(WeakMarkdownScriptHandler(target: self), name: "sfInsertFormula")
        SFDesignTokens.styleContentSurface(self)
        clipsToBounds = true

        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = true
        webView.navigationDelegate = self
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        let h = heightAnchor.constraint(equalToConstant: 240)
        h.priority = .defaultLow
        h.isActive = true
        heightConstraint = h

    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "sfInsertFormula")
        webView.navigationDelegate = nil
    }

    public func render(markdown: String) {
        pendingMarkdown = markdown
        if ready {
            pushBlocks(markdown)
        } else if !webView.isLoading {
            if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") {
                webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            } else {
                onFallbackNeeded?()
            }
        }
    }

    public func releaseWebContent() {
        guard isHidden || window == nil else { return }
        ready = false
        pendingMarkdown = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    private var lastRecovery = -Double.infinity

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        guard pendingMarkdown != nil, !isHidden else { return }
        let now = CACurrentMediaTime()
        guard now - lastRecovery > 10,
              let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "katex") else {
            onFallbackNeeded?()
            return
        }
        lastRecovery = now
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView.url?.isFileURL == true else {
            if let md = pendingMarkdown, !isHidden { render(markdown: md) }
            return
        }
        ready = true
        if let md = pendingMarkdown {
            pushBlocks(md)
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onFallbackNeeded?()
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        onFallbackNeeded?()
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle,
           ready, let md = pendingMarkdown {
            pushBlocks(md)
        }
    }

    private func resolvedHex(_ color: UIColor) -> String {
        guard let argb = SFDesignTokens.argb(from: color, traitCollection: traitCollection) else {
            return traitCollection.userInterfaceStyle == .dark ? "#61dbda" : "#046e78"
        }
        return String(format: "#%06x", argb & 0x00FFFFFF)
    }

    private func pushBlocks(_ markdown: String) {
        let blocks = SFMarkdownParser.parseBlocks(markdown)
        let isDark = traitCollection.userInterfaceStyle == .dark
        let accentHex = resolvedHex(SFDesignTokens.accent)
        let payloadBlocks: [[String: Any]] = blocks.map { block in
            switch block {
            case .heading(let level, let text):
                return ["t": "h", "level": level, "segs": encodeInline(text)]
            case .paragraph(let text):
                return ["t": "p", "segs": encodeInline(text)]
            case .bulletItem(let marker, let text):
                return ["t": "li", "marker": marker, "segs": encodeInline(text)]
            case .codeBlock(let lang, let code):
                return ["t": "code", "lang": lang, "code": code]
            case .quote(let text):
                return ["t": "q", "segs": encodeInline(text)]
            case .displayMath(let latex):
                return ["t": "math", "latex": latex]
            case .divider:
                return ["t": "hr"]
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: ["dark": isDark, "accent": accentHex, "blocks": payloadBlocks]),
              let json = String(data: data, encoding: .utf8) else {
            onFallbackNeeded?()
            return
        }
        let js = """
        (function(payload) {
          if (typeof katex === 'undefined') { return -1; }
          var dark = !!payload.dark;
          var fg = dark ? '#f8fafc' : '#0f172a';
          var sub = dark ? '#cbd5e1' : '#475569';
          var card = dark ? 'rgba(148,163,184,0.16)' : 'rgba(15,23,42,0.045)';
          var border = dark ? 'rgba(148,163,184,0.28)' : 'rgba(15,23,42,0.10)';
          var accent = payload.accent || (dark ? '#61dbda' : '#046e78');
          document.documentElement.style.cssText = 'margin:0;padding:0;background:transparent;';
          document.body.style.cssText = 'margin:0;padding:12px;background:transparent;color:' + fg + ';font-family:-apple-system,BlinkMacSystemFont,sans-serif;font-size:15px;line-height:1.58;overflow:auto;';
          document.body.innerHTML = '';
          var root = document.createElement('div');
          root.style.display = 'flex';
          root.style.flexDirection = 'column';
          root.style.gap = '8px';
          function appendInline(parent, segs) {
            (segs || []).forEach(function(s) {
              if (s.t === 'text') {
                parent.appendChild(document.createTextNode(s.v));
              } else if (s.t === 'bold') {
                var st = document.createElement('strong');
                st.textContent = s.v;
                parent.appendChild(st);
              } else if (s.t === 'code') {
                var cd = document.createElement('code');
                cd.textContent = s.v;
                cd.style.cssText = 'font-family:ui-monospace,monospace;font-size:0.9em;padding:1px 5px;border-radius:4px;background:' + card + ';color:' + accent + ';';
                parent.appendChild(cd);
              } else if (s.t === 'math') {
                var sp = document.createElement('span');
                try { katex.render(s.v, sp, {displayMode:false,throwOnError:false,strict:'ignore',trust:false}); }
                catch (e) { sp.textContent = s.v; }
                parent.appendChild(sp);
              }
            });
          }
          (payload.blocks || []).forEach(function(b) {
            if (b.t === 'h') {
              var h = document.createElement('div');
              var sz = b.level === 1 ? '19px' : (b.level === 2 ? '17px' : '15.5px');
              h.style.cssText = 'font-size:' + sz + ';font-weight:700;margin-top:4px;';
              appendInline(h, b.segs);
              root.appendChild(h);
            } else if (b.t === 'p') {
              var p = document.createElement('div');
              p.style.whiteSpace = 'pre-wrap';
              appendInline(p, b.segs);
              root.appendChild(p);
            } else if (b.t === 'li') {
              var row = document.createElement('div');
              row.style.cssText = 'display:flex;gap:6px;align-items:baseline;';
              var mk = document.createElement('span');
              mk.textContent = b.marker;
              mk.style.cssText = 'font-weight:600;color:' + accent + ';flex-shrink:0;';
              var body = document.createElement('span');
              body.style.whiteSpace = 'pre-wrap';
              appendInline(body, b.segs);
              row.appendChild(mk);
              row.appendChild(body);
              root.appendChild(row);
            } else if (b.t === 'q') {
              var q = document.createElement('div');
              q.style.cssText = 'padding:8px 10px;border-left:3px solid ' + accent + ';border-radius:6px;background:' + card + ';color:' + sub + ';white-space:pre-wrap;';
              appendInline(q, b.segs);
              root.appendChild(q);
            } else if (b.t === 'code') {
              var pre = document.createElement('pre');
              pre.style.cssText = 'margin:0;padding:8px 10px;border-radius:8px;border:0.5px solid ' + border + ';background:' + card + ';font-family:ui-monospace,monospace;font-size:12.5px;overflow-x:auto;';
              pre.textContent = b.code || '';
              root.appendChild(pre);
            } else if (b.t === 'math') {
              var wrap = document.createElement('div');
              wrap.style.cssText = 'position:relative;padding:10px 10px 30px 10px;border-radius:10px;border:0.5px solid ' + border + ';background:' + card + ';overflow-x:auto;';
              var m = document.createElement('div');
              m.style.cssText = 'text-align:center;';
              try { katex.render(b.latex || '', m, {displayMode:true,throwOnError:false,strict:'ignore',trust:false}); }
              catch (e) { m.textContent = b.latex || ''; }
              wrap.appendChild(m);
              var ins = document.createElement('button');
              ins.textContent = '+ 插公式';
              var pillBg = dark ? 'rgba(64,156,255,0.22)' : '#e8effa';
              var pillFg = dark ? '#80beff' : '#0059c7';
              ins.style.cssText = 'position:absolute;right:8px;bottom:6px;border:none;border-radius:999px;padding:3px 9px;font-size:11px;font-weight:600;background:' + pillBg + ';color:' + pillFg + ';cursor:pointer;';
              ins.onclick = function() {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.sfInsertFormula) {
                  window.webkit.messageHandlers.sfInsertFormula.postMessage(b.latex || '');
                }
              };
              wrap.appendChild(ins);
              root.appendChild(wrap);
            } else if (b.t === 'hr') {
              var hr = document.createElement('hr');
              hr.style.cssText = 'border:none;border-top:1px solid ' + border + ';margin:4px 0;';
              root.appendChild(hr);
            }
          });
          document.body.appendChild(root);
          return Math.ceil(document.body.scrollHeight);
        })(\(json));
        """
        webView.evaluateJavaScript(js) { [weak self] result, error in
            guard let self = self else { return }
            if error != nil {
                self.onFallbackNeeded?()
                return
            }
            if let height = result as? CGFloat, height < 0 {
                self.onFallbackNeeded?()
                return
            }
            if let h = result as? NSNumber {
                let target = max(180, min(520, CGFloat(truncating: h) + 8))
                self.heightConstraint?.constant = target
                self.superview?.layoutIfNeeded()
            }
        }
    }

    private func encodeInline(_ text: String) -> [[String: String]] {
        SFMarkdownParser.parseInline(text).map { seg in
            switch seg {
            case .text(let s): return ["t": "text", "v": s]
            case .bold(let s): return ["t": "bold", "v": s]
            case .code(let s): return ["t": "code", "v": s]
            case .inlineMath(let s): return ["t": "math", "v": s]
            }
        }
    }
}
