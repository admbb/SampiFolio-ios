import Foundation

/// Normalizes common LaTeX inputs from editors, clipboard, AI tutors, and OCR models
/// before passing them to KaTeX so outer math delimiters and invisible characters
/// do not trigger spurious parse errors.
public enum SFLatexSanitizer {
    public static func sanitize(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Repeatedly strip outer display/inline math delimiters: $$...$$, \[...\], \(...\), $...$
        var changed = true
        while changed && s.count >= 2 {
            changed = false
            if s.hasPrefix("$$") && s.hasSuffix("$$") && s.count >= 4 {
                s = String(s.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            } else if s.hasPrefix("\\[") && s.hasSuffix("\\]") && s.count >= 4 {
                s = String(s.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            } else if s.hasPrefix("\\(") && s.hasSuffix("\\)") && s.count >= 4 {
                s = String(s.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            } else if s.hasPrefix("$") && s.hasSuffix("$") && !s.hasPrefix("$$") && s.count >= 2 {
                let inner = s.dropFirst().dropLast()
                // Only unwrap when there are no unescaped interior `$` delimiters (i.e. a single math span).
                if !inner.contains("$") {
                    s = String(inner).trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                }
            }
        }

        // Normalize common full-width operators mistakenly typed or returned by OCR.
        s = s
            .replacingOccurrences(of: "＝", with: "=")
            .replacingOccurrences(of: "＋", with: "+")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: "×", with: "\\times ")
            .replacingOccurrences(of: "÷", with: "\\div ")

        // Strip `\label{...}` which KaTeX does not support in standalone snippets.
        if let re = try? NSRegularExpression(pattern: #"\\label\{[^{}]*\}"#) {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }

        // Convert `\begin{equation}` / `\begin{equation*}` to display-friendly content.
        if let eqBegin = try? NSRegularExpression(pattern: #"\\begin\{equation\*?\}"#),
           let eqEnd = try? NSRegularExpression(pattern: #"\\end\{equation\*?\}"#) {
            s = eqBegin.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            s = eqEnd.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }

        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Detects whether a formula contains constructs that benefit from KaTeX display mode.
    public static func prefersDisplayMode(_ sanitized: String) -> Bool {
        let cues = ["\\frac", "\\dfrac", "\\int", "\\sum", "\\prod", "\\lim", "\\begin{", "\\sqrt", "\\binom"]
        return cues.contains { sanitized.contains($0) }
    }
}
