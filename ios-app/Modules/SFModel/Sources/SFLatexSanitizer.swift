import Foundation

/// Normalizes common LaTeX inputs from editors, clipboard, AI tutors, and OCR models
/// before passing them to KaTeX so outer math delimiters and invisible characters
/// do not trigger spurious parse errors.
public enum SFLatexSanitizer {
    private static let labelRegex = try? NSRegularExpression(pattern: #"\\label\{[^{}]*\}"#)
    private static let eqBeginRegex = try? NSRegularExpression(pattern: #"\\begin\{equation\*?\}"#)
    private static let eqEndRegex = try? NSRegularExpression(pattern: #"\\end\{equation\*?\}"#)

    public static func sanitize(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Repeatedly strip matched outer display/inline math delimiters: $$...$$, \[...\], \(...\), $...$
        var changed = true
        while changed && s.count >= 2 {
            changed = false
            if isWrappedByMatchingDelimiters(s, open: "$$", close: "$$") {
                s = String(s.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            } else if isWrappedByMatchingDelimiters(s, open: "\\[", close: "\\]") {
                s = String(s.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            } else if isWrappedByMatchingDelimiters(s, open: "\\(", close: "\\)") {
                s = String(s.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            } else if !s.hasPrefix("$$") && isWrappedByMatchingDelimiters(s, open: "$", close: "$") {
                s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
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
        if let re = Self.labelRegex {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }

        // Convert `\begin{equation}` / `\begin{equation*}` to display-friendly content.
        if let eqBegin = Self.eqBeginRegex,
           let eqEnd = Self.eqEndRegex {
            s = eqBegin.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
            s = eqEnd.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }

        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ensures the opening and closing delimiters match each other rather than belonging to
    /// separate spans such as `\(a\) + \(b\)` or `$a$ + $b$`.
    private static func isWrappedByMatchingDelimiters(_ s: String, open: String, close: String) -> Bool {
        guard s.count >= open.count + close.count, s.hasPrefix(open), s.hasSuffix(close) else {
            return false
        }
        let closeStart = s.index(s.endIndex, offsetBy: -close.count)
        guard !isEscaped(s, at: closeStart) else { return false }

        let innerStart = s.index(s.startIndex, offsetBy: open.count)
        var i = innerStart
        if open == close {
            while i < closeStart {
                if s[i] == "\\" {
                    let next = s.index(after: i)
                    i = next < closeStart ? s.index(after: next) : closeStart
                    continue
                }
                if s[i..<closeStart].hasPrefix(open) {
                    return false
                }
                i = s.index(after: i)
            }
            return true
        }

        var depth = 1
        while i < closeStart {
            if s[i..<closeStart].hasPrefix("\\\\") {
                i = s.index(i, offsetBy: 2)
                continue
            }
            if s[i..<closeStart].hasPrefix(open) {
                depth += 1
                i = s.index(i, offsetBy: open.count)
                continue
            }
            if s[i..<closeStart].hasPrefix(close) {
                depth -= 1
                if depth == 0 {
                    return false
                }
                i = s.index(i, offsetBy: close.count)
                continue
            }
            i = s.index(after: i)
        }
        return depth == 1
    }

    private static func isEscaped(_ s: String, at index: String.Index) -> Bool {
        var backslashes = 0
        var cursor = index
        while cursor > s.startIndex {
            cursor = s.index(before: cursor)
            if s[cursor] == "\\" {
                backslashes += 1
            } else {
                break
            }
        }
        return backslashes % 2 == 1
    }

    /// Detects whether a formula contains constructs that benefit from KaTeX display mode.
    public static func prefersDisplayMode(_ sanitized: String) -> Bool {
        let cues = ["\\frac", "\\dfrac", "\\int", "\\sum", "\\prod", "\\lim", "\\begin{", "\\sqrt", "\\binom"]
        return cues.contains { sanitized.contains($0) }
    }
}
