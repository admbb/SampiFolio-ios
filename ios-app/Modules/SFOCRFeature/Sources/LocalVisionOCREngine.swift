import UIKit
import Vision

/// On-device Apple Vision handwriting OCR service (extensible for PaddleOCR-VL CoreML).
public final class LocalVisionOCREngine {
    public init() {}

    public func recognizeText(in cgImage: CGImage, completion: @escaping (Result<String, Error>) -> Void) {
        let request = VNRecognizeTextRequest { req, err in
            if let err = err {
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            let lines = (req.results as? [VNRecognizedTextObservation])?
                .compactMap { $0.topCandidates(1).first?.string } ?? []
            DispatchQueue.main.async { completion(.success(lines.joined(separator: "\n"))) }
        }
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        DispatchQueue.global(qos: .userInitiated).async {
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}
