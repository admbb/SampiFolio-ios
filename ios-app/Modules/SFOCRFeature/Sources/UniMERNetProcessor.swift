import Foundation
import CoreGraphics

/// Image preprocessing & UniMERNet/Nougat ByteLevel tokenizer decoding + LaTeX post-processing
/// matched directly to `opendatalab/MinerU` (`mineru/model/mfr/pp_formulanet/processors.py`,
/// `mineru/model/mfr/post_process.py`, and `mineru/model/mfr/utils.py`).
public enum UniMERNetPreprocessor {
    /// Converts an arbitrary `CGImage` into a row-major `[1, 1, 384, 384]` `Float32` tensor
    /// matching `PP-FormulaNet_plus-M` (`crop_margin` -> aspect resize to 384 -> center black pad
    /// -> `(pixel / 255.0 - 0.7931) / 0.1738`).
    /// Returns `nil` when the image is completely blank (no ink).
    public static func makeInputTensor(from cgImage: CGImage) -> [Float]? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else { return nil }

        // Cap working dimensions to keep peak preprocessing memory small even on huge screenshots.
        let maxWorkDim = 1536
        let workScale = min(1.0, Double(maxWorkDim) / Double(max(srcW, srcH)))
        let workW = max(1, Int((Double(srcW) * workScale).rounded()))
        let workH = max(1, Int((Double(srcH) * workScale).rounded()))

        // 1. Render onto white-backed RGBA8 buffer so transparent strokes become dark ink on white paper.
        let bytesPerRow = workW * 4
        var rgba = [UInt8](repeating: 255, count: bytesPerRow * workH)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ok = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: workW,
                height: workH,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: workW, height: workH))
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: workW, height: workH))
            return true
        }
        guard ok else { return nil }

        // 2. Compute grayscale buffer and detect dark-mode blackboard background (auto-invert).
        var gray = [UInt8](repeating: 255, count: workW * workH)
        for i in 0..<(workW * workH) {
            let r = Float(rgba[i * 4])
            let g = Float(rgba[i * 4 + 1])
            let b = Float(rgba[i * 4 + 2])
            let luma = 0.299 * r + 0.587 * g + 0.114 * b
            gray[i] = UInt8(max(0, min(255, Int(luma.rounded()))))
        }

        // Sample border pixels to detect dark-slate / blackboard themes.
        var borderSamples: [UInt8] = []
        borderSamples.reserveCapacity((workW + workH) * 2)
        let stepX = max(1, workW / 32)
        let stepY = max(1, workH / 32)
        for x in stride(from: 0, to: workW, by: stepX) {
            borderSamples.append(gray[x])
            borderSamples.append(gray[(workH - 1) * workW + x])
        }
        for y in stride(from: 0, to: workH, by: stepY) {
            borderSamples.append(gray[y * workW])
            borderSamples.append(gray[y * workW + workW - 1])
        }
        let sortedBorder = borderSamples.sorted()
        let isDarkBackground = !sortedBorder.isEmpty && sortedBorder[sortedBorder.count / 2] < 110
        if isDarkBackground {
            for i in 0..<gray.count {
                gray[i] = 255 - gray[i]
            }
        }

        // 3. Exact `crop_margin`: min-max stretch, threshold < 200, tight bounding box.
        var minVal: UInt8 = 255
        var maxVal: UInt8 = 0
        for v in gray {
            if v < minVal { minVal = v }
            if v > maxVal { maxVal = v }
        }
        guard maxVal > minVal else { return nil } // Uniform blank canvas

        let span = Float(maxVal - minVal)
        var minX = workW
        var minY = workH
        var maxX = -1
        var maxY = -1
        for y in 0..<workH {
            let row = y * workW
            for x in 0..<workW {
                let stretched = (Float(gray[row + x] - minVal) / span) * 255.0
                if stretched < 200.0 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }

        let cropX = minX
        let cropY = minY
        let cropW = maxX - minX + 1
        let cropH = maxY - minY + 1

        // Build grayscale CGImage of the cropped formula region.
        var croppedGray = [UInt8](repeating: 255, count: cropW * cropH)
        for y in 0..<cropH {
            let srcStart = (cropY + y) * workW + cropX
            let dstStart = y * cropW
            croppedGray.replaceSubrange(dstStart..<(dstStart + cropW), with: gray[srcStart..<(srcStart + cropW)])
        }

        let graySpace = CGColorSpaceCreateDeviceGray()
        let croppedData = Data(croppedGray) as CFData
        guard let provider = CGDataProvider(data: croppedData),
              let croppedCG = CGImage(
                width: cropW,
                height: cropH,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: cropW,
                space: graySpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else { return nil }

        // 4. Aspect-preserving resize to fit inside 384x384, centered on black (0) canvas
        //    (matches `UniMERNetImgDecode`: `resize(384) -> thumbnail((384,384)) -> expand(fill=0)`).
        let target = FormulaModelSpec.inputSize
        let longEdge = max(cropW, cropH)
        let fitScale = Double(target) / Double(longEdge)
        let drawW = max(1, min(target, Int((Double(cropW) * fitScale).rounded())))
        let drawH = max(1, min(target, Int((Double(cropH) * fitScale).rounded())))
        let padX = (target - drawW) / 2
        let padY = (target - drawH) / 2

        var canvas = [UInt8](repeating: 0, count: target * target)
        let drawn = canvas.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: target,
                height: target,
                bitsPerComponent: 8,
                bytesPerRow: target,
                space: graySpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: target, height: target))
            ctx.interpolationQuality = .high
            // CGContext origin is bottom-left; drawing flipped vertically is unnecessary for top-left pixel buffer match
            // because CGImage rows are stored top-to-bottom matching the memory layout of `canvas`.
            ctx.draw(croppedCG, in: CGRect(x: padX, y: target - padY - drawH, width: drawW, height: drawH))
            return true
        }
        guard drawn else { return nil }

        // 5. Normalize: (pixel / 255.0 - mean) / std
        let mean = FormulaModelSpec.normalizationMean
        let std = FormulaModelSpec.normalizationStd
        let inv255: Float = 1.0 / 255.0
        let invStd: Float = 1.0 / std
        var tensor = [Float](repeating: 0, count: target * target)
        for i in 0..<tensor.count {
            tensor[i] = (Float(canvas[i]) * inv255 - mean) * invStd
        }
        return tensor
    }
}

/// Pure-Swift tokenizer loader & GPT-2 ByteLevel decoder for `PP-FormulaNet_plus-M_inference.yml`
/// (and fallback Hugging Face `tokenizer.json`). Zero external dependencies.
public final class UniMERNetTokenizer {
    private let idToToken: [String]
    private let specialIDs: Set<Int64>
    private let eosID: Int64
    private static let unicodeToByte: [UnicodeScalar: UInt8] = buildUnicodeToByteMap()

    private init(idToToken: [String], specialIDs: Set<Int64>, eosID: Int64) {
        self.idToToken = idToToken
        self.specialIDs = specialIDs
        self.eosID = eosID
    }

    public static func load(from url: URL) throws -> UniMERNetTokenizer {
        let limit = 32 * 1024 * 1024
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit else {
            throw FormulaModelError.invalidTokenizer("词表文件超过 32 MiB")
        }
        let rawData = try Data(contentsOf: url, options: .mappedIfSafe)
        let data: Data
        if rawData.count >= 3
            && rawData[rawData.startIndex] == 0xEF
            && rawData[rawData.startIndex + 1] == 0xBB
            && rawData[rawData.startIndex + 2] == 0xBF {
            data = Data(rawData.dropFirst(3))
        } else {
            data = rawData
        }

        if let firstIdx = data.firstIndex(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }),
           data[firstIdx] == 0x7B { // '{'
            return try loadFromTokenizerJSON(data: data)
        }

        var normalizedURL = url
        while ["part", "tmp", "download"].contains(normalizedURL.pathExtension.lowercased()) {
            normalizedURL = normalizedURL.deletingPathExtension()
        }
        if normalizedURL.pathExtension.lowercased() == "json" {
            return try loadFromTokenizerJSON(data: data)
        }
        return try loadFromInferenceYAML(data: data)
    }

    private static func tokenID(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let id = Int(exactly: number), (0..<500_000).contains(id) else { return nil }
        return id
    }

    /// Parses `PostProcess.character_dict.fast_tokenizer_file` from `PP-FormulaNet_plus-M_inference.yml`.
    private static func loadFromInferenceYAML(data: Data) throws -> UniMERNetTokenizer {
        guard let content = String(data: data, encoding: .utf8) else {
            throw FormulaModelError.invalidTokenizer("词表文件不是有效的 UTF-8 文本。")
        }
        var inAddedTokens = false
        var addedIndent = -1
        var currentAddedContent: String?
        var currentAddedID: Int?
        var currentAddedSpecial = false
        var specialIDs = Set<Int64>([FormulaModelSpec.bosTokenID, FormulaModelSpec.padTokenID, FormulaModelSpec.eosTokenID, FormulaModelSpec.unkTokenID])
        var addedPairs: [(Int, String)] = []

        var inVocab = false
        var vocabIndent = -1
        var seenAddedTokens = false
        var vocabPairs: [(Int, String)] = []
        vocabPairs.reserveCapacity(50_000)
        var embeddedTokenizerJSON: Data?

        func flushAddedToken() {
            if let id = currentAddedID, let token = currentAddedContent {
                addedPairs.append((id, token))
                if currentAddedSpecial {
                    specialIDs.insert(Int64(id))
                }
            }
            currentAddedContent = nil
            currentAddedID = nil
            currentAddedSpecial = false
        }

        content.enumerateLines { rawLine, stop in
            if rawLine.isEmpty { return }
            let indent = rawLine.prefix(while: { $0 == " " }).count
            let trimmed = rawLine.dropFirst(indent)
            let trimmedStr = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedStr.isEmpty || trimmedStr.hasPrefix("#") { return }

            // Support inline `fast_tokenizer_file: '{...}'` JSON payloads.
            if !inVocab && trimmedStr.hasPrefix("fast_tokenizer_file:") {
                let rest = String(trimmedStr.dropFirst("fast_tokenizer_file:".count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty && !rest.hasPrefix("#") && rest != "null" && rest != "~" {
                    let unquoted = unquoteYAML(rest).trimmingCharacters(in: .whitespaces)
                    if unquoted.utf8.first == 0x7B { // '{'
                        embeddedTokenizerJSON = Data(unquoted.utf8)
                        stop = true
                        return
                    }
                }
            }

            // Detect added_tokens section
            if trimmedStr == "added_tokens:" || trimmedStr.hasPrefix("added_tokens: #") {
                inAddedTokens = true
                seenAddedTokens = true
                addedIndent = indent
                inVocab = false
                return
            }

            if inAddedTokens {
                if indent < addedIndent || (indent == addedIndent && !trimmed.hasPrefix("- ")) {
                    flushAddedToken()
                    inAddedTokens = false
                } else {
                    if trimmed.hasPrefix("- ") {
                        flushAddedToken()
                        let firstField = trimmed.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
                        if firstField.hasPrefix("content:") {
                            let val = firstField.dropFirst("content:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                            currentAddedContent = unquoteYAML(String(val))
                        } else if firstField.hasPrefix("id:") {
                            let val = firstField.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
                            currentAddedID = Int(val)
                        } else if firstField.hasPrefix("special:") {
                            let val = firstField.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            currentAddedSpecial = (val == "true")
                        }
                    } else if trimmed.hasPrefix("content:") {
                        let val = trimmed.dropFirst("content:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                        currentAddedContent = unquoteYAML(String(val))
                    } else if trimmed.hasPrefix("id:") {
                        let val = trimmed.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
                        currentAddedID = Int(val)
                    } else if trimmed.hasPrefix("special:") {
                        let val = trimmed.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        currentAddedSpecial = (val == "true")
                    }
                    return
                }
            }

            // Detect model.vocab section (block style or inline flow JSON)
            if !inVocab && (trimmedStr == "vocab:" || trimmedStr.hasPrefix("vocab: #") || trimmedStr.hasPrefix("vocab:{") || trimmedStr.hasPrefix("vocab: {")) {
                let afterVocab = String(trimmedStr.dropFirst("vocab:".count)).trimmingCharacters(in: .whitespaces)
                if afterVocab.utf8.first == 0x7B { // '{'
                    if let obj = try? JSONSerialization.jsonObject(with: Data(afterVocab.utf8)) as? [String: Any] {
                        for (tok, rawID) in obj {
                            if let id = tokenID(rawID) {
                                vocabPairs.append((id, tok))
                            }
                        }
                        if seenAddedTokens {
                            stop = true
                        }
                        return
                    }
                }
                inVocab = true
                vocabIndent = indent
                return
            }

            if inVocab {
                if indent <= vocabIndent {
                    inVocab = false
                    if seenAddedTokens {
                        stop = true
                        return
                    }
                    // Fall through so sibling keys like `added_tokens:` on this line are parsed.
                } else {
                    if let (key, value) = parseYAMLKeyIntPair(trimmedStr), let id = Int(value), id >= 0 {
                        vocabPairs.append((id, key))
                    }
                    return
                }
            }
        }
        flushAddedToken()

        if let jsonData = embeddedTokenizerJSON {
            return try loadFromTokenizerJSON(data: jsonData)
        }

        guard !vocabPairs.isEmpty else {
            throw FormulaModelError.invalidTokenizer("YAML 中未找到有效的 model.vocab 词表。")
        }

        let maxID = max(
            vocabPairs.reduce(0) { max($0, $1.0) },
            addedPairs.reduce(0) { max($0, $1.0) }
        )
        guard maxID < 500_000 else {
            throw FormulaModelError.invalidTokenizer("词表最大 ID 异常：\(maxID)")
        }

        var table = [String](repeating: "", count: maxID + 1)
        for (id, token) in vocabPairs {
            table[id] = token
        }
        for (id, token) in addedPairs {
            guard table.indices.contains(id) else { throw FormulaModelError.invalidTokenizer("附加词条 ID 无效") }
            table[id] = token
        }
        return UniMERNetTokenizer(idToToken: table, specialIDs: specialIDs, eosID: FormulaModelSpec.eosTokenID)
    }

    private static func loadFromTokenizerJSON(data: Data) throws -> UniMERNetTokenizer {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = root["model"] as? [String: Any],
              let vocab = model["vocab"] as? [String: Any], !vocab.isEmpty else {
            throw FormulaModelError.invalidTokenizer("tokenizer.json 缺少有效的 model.vocab。")
        }
        var maxID = 3
        var vocabPairs: [(Int, String)] = []
        vocabPairs.reserveCapacity(vocab.count)
        for (tok, rawID) in vocab {
            guard let id = tokenID(rawID) else {
                throw FormulaModelError.invalidTokenizer("词条 ID 无效")
            }
            vocabPairs.append((id, tok))
            if id > maxID { maxID = id }
        }
        var specialIDs = Set<Int64>([FormulaModelSpec.bosTokenID, FormulaModelSpec.padTokenID, FormulaModelSpec.eosTokenID, FormulaModelSpec.unkTokenID])
        var addedPairs: [(Int, String)] = []
        if let added = root["added_tokens"] as? [[String: Any]] {
            for item in added {
                guard let id = tokenID(item["id"]), let content = item["content"] as? String else {
                    throw FormulaModelError.invalidTokenizer("附加词条无效")
                }
                addedPairs.append((id, content))
                if id > maxID { maxID = id }
                if (item["special"] as? Bool) == true {
                    specialIDs.insert(Int64(id))
                }
            }
        }
        guard maxID < 500_000 else {
            throw FormulaModelError.invalidTokenizer("tokenizer.json 词表 ID 异常：\(maxID)")
        }
        var table = [String](repeating: "", count: maxID + 1)
        for (id, tok) in vocabPairs { table[id] = tok }
        for (id, tok) in addedPairs { table[id] = tok }
        return UniMERNetTokenizer(idToToken: table, specialIDs: specialIDs, eosID: FormulaModelSpec.eosTokenID)
    }

    /// Decodes a sequence of `INT64` token IDs up to the first EOS token,
    /// applies GPT-2 ByteLevel byte reconstruction, and runs LaTeX post-processing.
    public func decode(tokenIDs: [Int64]) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(min(tokenIDs.count * 4, 16_384))

        for rawID in tokenIDs {
            if rawID == eosID { break }
            if specialIDs.contains(rawID) { continue }
            guard rawID >= 0, Int(rawID) < idToToken.count else { continue }
            let token = idToToken[Int(rawID)]
            if token.isEmpty { continue }
            // A malformed imported vocabulary may repeat a multi-megabyte token.
            guard token.utf8.count <= 65_536 - bytes.count else { return "" }
            for scalar in token.unicodeScalars {
                if let byte = Self.unicodeToByte[scalar] {
                    bytes.append(byte)
                } else {
                    bytes.append(contentsOf: String(scalar).utf8)
                }
            }
        }

        let decoded = String(decoding: bytes, as: UTF8.self)
        return Self.postProcessFormula(decoded)
    }

    // MARK: - Post-Processing (matching MinerU `post_process.py` + `utils.py`)

    public static func postProcessFormula(_ raw: String) -> String {
        var s = removeChineseTextWrapping(raw)
        s = fixLatexLeftRight(s)
        s = fixLatexEnvironments(s)
        s = fixMathringFontArguments(s)
        s = removeUpCommands(s)
        s = removeUnsupportedCommands(s)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func removeChineseTextWrapping(_ formula: String) -> String {
        let unwrapped: String
        if let regex = try? NSRegularExpression(pattern: #"\\text\s*\{\s*([^}]*?[\u4e00-\u9fff]+[^}]*?)\s*\}"#) {
            let range = NSRange(formula.startIndex..., in: formula)
            unwrapped = regex.stringByReplacingMatches(in: formula, range: range, withTemplate: "$1")
        } else {
            unwrapped = formula
        }
        return stripUnescapedQuotes(unwrapped)
    }

    /// Removes bare `"` characters while preserving escaped LaTeX umlaut accents such as `\"o` / `\"{u}`.
    private static func stripUnescapedQuotes(_ input: String) -> String {
        guard input.contains("\"") else { return input }
        var out = ""
        out.reserveCapacity(input.count)
        var backslashes = 0
        for ch in input {
            if ch == "\\" {
                backslashes += 1
                out.append(ch)
            } else if ch == "\"" {
                if backslashes % 2 == 1 {
                    out.append(ch)
                }
                backslashes = 0
            } else {
                backslashes = 0
                out.append(ch)
            }
        }
        return out
    }

    /// Removes unbalanced `\left`/`\right`/`\middle` commands (with null `.` delimiters) while preserving valid nested pairs.
    private static func fixLatexLeftRight(_ s: String) -> String {
        guard let cmdRegex = try? NSRegularExpression(pattern: #"\\(?:left|right|middle)(?![A-Za-z])"#) else {
            return s
        }
        let ns = s as NSString
        let matches = cmdRegex.matches(in: s, range: NSRange(location: 0, length: ns.length))
        var opens: [Int] = []
        var remove = Set<Int>()
        var middles: [Int: [Int]] = [:]
        for (index, match) in matches.enumerated() {
            if isEscaped(ns, at: match.range.location) { continue }
            switch ns.substring(with: match.range) {
            case "\\left": opens.append(index)
            case "\\right":
                if opens.popLast() == nil { remove.insert(index) }
            default:
                if let open = opens.last { middles[open, default: []].append(index) }
                else { remove.insert(index) }
            }
        }
        for open in opens {
            remove.insert(open)
            remove.formUnion(middles[open] ?? [])
        }
        var out = s
        for index in remove.sorted(by: >) {
            guard let range = Range(matches[index].range, in: out) else { continue }
            let after = range.upperBound
            if after < out.endIndex {
                var p = after
                while p < out.endIndex && (out[p] == " " || out[p] == "\t") {
                    p = out.index(after: p)
                }
                if p < out.endIndex && out[p] == "." {
                    let dotEnd = out.index(after: p)
                    out.replaceSubrange(range.lowerBound..<dotEnd, with: "")
                    continue
                }
            }
            out.replaceSubrange(range, with: "")
        }
        return out
    }

    private static let envTypes = [
        "array", "matrix", "pmatrix", "bmatrix", "vmatrix",
        "Bmatrix", "Vmatrix", "cases", "aligned", "gathered", "align", "align*"
    ]

    private static func fixLatexEnvironments(_ input: String) -> String {
        let names = envTypes.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: #"\\(begin|end)\{("# + names + #")\}"#) else { return input }
        let ns = input as NSString
        var opens: [String] = []
        var missing: [String] = []
        for match in regex.matches(in: input, range: NSRange(location: 0, length: ns.length)) {
            if isEscaped(ns, at: match.range.location) { continue }
            let name = ns.substring(with: match.range(at: 2))
            if ns.substring(with: match.range(at: 1)) == "begin" {
                opens.append(name)
            } else if opens.last == name {
                opens.removeLast()
            } else if opens.isEmpty {
                missing.append(name)
            } else {
                // Crossing environments are ambiguous. Do not invent additional wrappers.
                return input
            }
        }
        let prefix = missing.reversed().map { $0 == "array" ? "\\begin{array}{c} " : "\\begin{\($0)} " }.joined()
        return prefix + input + opens.reversed().map { " \\end{\($0)}" }.joined()
    }

    private static func fixMathringFontArguments(_ s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"\\mathring(?!\s*\{)\s*(\\mathrm\s*\{[^{}]*\})"#) else {
            return s
        }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: #"\\mathring{$1}"#)
    }

    private static func removeUpCommands(_ s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"\\up([a-zA-Z]+)"#) else { return s }
        let ns = s as NSString
        var out = s
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let tail = ns.substring(with: m.range(at: 1))
            if ["arrow", "downarrow", "lus", "silon", "uparrows", "harpoonright", "harpoonleft", "bracefill"].contains(tail) { continue }
            if let r = Range(m.range, in: out) {
                out.replaceSubrange(r, with: "\\\(tail)")
            }
        }
        return out
    }

    private static func removeUnsupportedCommands(_ s: String) -> String {
        guard let re = try? NSRegularExpression(
            pattern: #"\\(?:lefteqn|boldmath|ensuremath|centering|textsubscript|sides|textsl|textcent|emph|protect|null)(?![A-Za-z])"#
        ) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
    }

    private static func isEscaped(_ ns: NSString, at loc: Int) -> Bool {
        var count = 0
        var j = loc - 1
        while j >= 0 && ns.character(at: j) == 92 { // '\\'
            count += 1
            j -= 1
        }
        return count % 2 == 1
    }

    // MARK: - YAML Helpers

    private static func parseYAMLKeyIntPair(_ line: String) -> (String, String)? {
        let chars = Array(line)
        guard !chars.isEmpty else { return nil }

        var splitIndex: Int?
        if chars[0] == "'" {
            var i = 1
            while i < chars.count {
                if chars[i] == "'" {
                    if i + 1 < chars.count && chars[i + 1] == "'" {
                        i += 2
                        continue
                    }
                    if i + 1 < chars.count && chars[i + 1] == ":" {
                        splitIndex = i + 1
                    }
                    break
                }
                i += 1
            }
        } else if chars[0] == "\"" {
            var i = 1
            while i < chars.count {
                if chars[i] == "\\" {
                    i += 2
                    continue
                }
                if chars[i] == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == ":" {
                        splitIndex = i + 1
                    }
                    break
                }
                i += 1
            }
        } else {
            // Find the last ": " separator for unquoted keys (handles tokens containing colons).
            var i = chars.count - 2
            while i >= 0 {
                if chars[i] == ":" && chars[i + 1] == " " {
                    splitIndex = i
                    break
                }
                i -= 1
            }
        }

        guard let sep = splitIndex else { return nil }
        let rawKey = String(chars[0..<sep])
        let rawVal = String(chars[(sep + 1)...]).trimmingCharacters(in: .whitespaces)
        return (unquoteYAML(rawKey), rawVal)
    }

    private static func unquoteYAML(_ s: String) -> String {
        if s.count >= 2 && s.hasPrefix("'") && s.hasSuffix("'") {
            let inner = s.dropFirst().dropLast()
            return inner.replacingOccurrences(of: "''", with: "'")
        }
        if s.count >= 2 && s.hasPrefix("\"") && s.hasSuffix("\"") {
            let inner = String(s.dropFirst().dropLast())
            var out = ""
            out.reserveCapacity(inner.count)
            var idx = inner.startIndex
            while idx < inner.endIndex {
                let ch = inner[idx]
                if ch == "\\" {
                    let next = inner.index(after: idx)
                    if next < inner.endIndex {
                        switch inner[next] {
                        case "n": out.append("\n")
                        case "r": out.append("\r")
                        case "t": out.append("\t")
                        case "\\": out.append("\\")
                        case "\"": out.append("\"")
                        case "x":
                            if let (scalar, after) = parseHexEscape(in: inner, from: inner.index(after: next), length: 2) {
                                out.unicodeScalars.append(scalar)
                                idx = after
                                continue
                            }
                            out.append("x")
                        case "u":
                            if let (scalar, after) = parseHexEscape(in: inner, from: inner.index(after: next), length: 4) {
                                out.unicodeScalars.append(scalar)
                                idx = after
                                continue
                            }
                            // Handle UTF-16 surrogate pairs (\uD800..\uDBFF followed by \uDC00..\uDFFF).
                            if let (high, afterHigh) = parseHexUnit(in: inner, from: inner.index(after: next), length: 4),
                               (0xD800...0xDBFF).contains(high),
                               inner.distance(from: afterHigh, to: inner.endIndex) >= 6,
                               inner[afterHigh] == "\\",
                               inner[inner.index(after: afterHigh)] == "u" {
                                let lowStart = inner.index(afterHigh, offsetBy: 2)
                                if let (low, afterLow) = parseHexUnit(in: inner, from: lowStart, length: 4),
                                   (0xDC00...0xDFFF).contains(low) {
                                    let combined = 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00)
                                    if let scalar = UnicodeScalar(combined) {
                                        out.unicodeScalars.append(scalar)
                                        idx = afterLow
                                        continue
                                    }
                                }
                            }
                            out.append("u")
                        default: out.append(inner[next])
                        }
                        idx = inner.index(after: next)
                        continue
                    }
                }
                out.append(ch)
                idx = inner.index(after: idx)
            }
            return out
        }
        return s
    }

    private static func parseHexUnit(in s: String, from start: String.Index, length: Int) -> (UInt32, String.Index)? {
        guard let end = s.index(start, offsetBy: length, limitedBy: s.endIndex),
              let val = UInt32(s[start..<end], radix: 16) else {
            return nil
        }
        return (val, end)
    }

    private static func parseHexEscape(in s: String, from start: String.Index, length: Int) -> (UnicodeScalar, String.Index)? {
        guard let (val, end) = parseHexUnit(in: s, from: start, length: length),
              let scalar = UnicodeScalar(val) else {
            return nil
        }
        return (scalar, end)
    }

    /// Standard GPT-2 / Hugging Face ByteLevel `bytes_to_unicode()` inverse table.
    private static func buildUnicodeToByteMap() -> [UnicodeScalar: UInt8] {
        var bytes: [UInt8] = []
        bytes.append(contentsOf: 33...126)   // '!' .. '~'
        bytes.append(contentsOf: 161...172)  // '¡' .. '¬'
        bytes.append(contentsOf: 174...255)  // '®' .. 'ÿ'
        var codePoints: [UInt32] = bytes.map { UInt32($0) }
        var extra: UInt32 = 0
        for b in 0...255 {
            let byte = UInt8(b)
            if !bytes.contains(byte) {
                bytes.append(byte)
                codePoints.append(256 + extra)
                extra += 1
            }
        }
        var map: [UnicodeScalar: UInt8] = [:]
        map.reserveCapacity(256)
        for i in 0..<bytes.count {
            if let scalar = UnicodeScalar(codePoints[i]) {
                map[scalar] = bytes[i]
            }
        }
        return map
    }
}
