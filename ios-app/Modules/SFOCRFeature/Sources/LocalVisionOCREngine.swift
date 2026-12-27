import UIKit
import Vision

/// On-device Apple Vision handwriting OCR service (extensible for PaddleOCR-VL CoreML).
public final class LocalVisionOCREngine {
    public init() {}

    public func recognizeText(in cgImage: CGImage, completion: @escaping (Result<String, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            // perform is synchronous. Report failures through one path only.
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            let result = Result<String, Error> {
                try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
                let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
                return lines.joined(separator: "\n")
            }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
