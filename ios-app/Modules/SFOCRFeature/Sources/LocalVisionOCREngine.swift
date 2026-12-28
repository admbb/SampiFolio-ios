import UIKit
import Vision

/// On-device Apple Vision handwriting OCR service (extensible for PaddleOCR-VL CoreML).
public final class LocalVisionOCREngine {
    public static let mixedLanguagesKey = "sf.ocr.mixedLanguages"
    public static let smartPunctuationKey = "sf.ocr.smartPunctuation"

    public static func recognitionLanguages(defaults: UserDefaults = .standard) -> [String] {
        let mixed = defaults.object(forKey: mixedLanguagesKey) as? Bool ?? true
        return mixed ? ["zh-Hans", "en-US"] : ["zh-Hans"]
    }

    public static func usesLanguageCorrection(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: smartPunctuationKey) as? Bool ?? true
    }

    public init() {}

    public func recognizeText(in cgImage: CGImage, completion: @escaping (Result<String, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            // perform is synchronous. Report failures through one path only.
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = Self.recognitionLanguages()
            request.usesLanguageCorrection = Self.usesLanguageCorrection()
            let result = Result<String, Error> {
                try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
                let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
                return lines.joined(separator: "\n")
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
