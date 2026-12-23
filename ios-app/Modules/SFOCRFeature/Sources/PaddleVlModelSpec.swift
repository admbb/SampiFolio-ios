import Foundation
import SFModel
import SFUIKitDesign

/// Optional third on-device model descriptor (`PaddleOCR-VL-0.9B` GGUF spec, zero bundled weights).
/// Mirrors Android `PaddleVlOcrEngine.kt` preference contract (`q8` quality toggle, download/mirror URL).
public enum PaddleVlModelSpec {
    public static let modelID = "paddleocr-vl-0.9b"
    public static let displayName = "PaddleOCR-VL-0.9B（实验）"
    public static let q8Key = "sf.ocr.paddleVlQ8"
    public static let customURLKey = "sf.ocr.paddleVlMirrorURL"

    public static var useQ8: Bool {
        get { UserDefaults.standard.bool(forKey: q8Key) }
        set { UserDefaults.standard.set(newValue, forKey: q8Key) }
    }

    public static var defaultHuggingFaceURL: String {
        useQ8
            ? "https://huggingface.co/PaddlePaddle/PaddleOCR-VL-0.9B-GGUF"
            : "https://huggingface.co/PaddlePaddle/PaddleOCR-VL-0.9B"
    }

    public static var defaultMirrorURL: String {
        useQ8
            ? "https://hf-mirror.com/PaddlePaddle/PaddleOCR-VL-0.9B-GGUF"
            : "https://hf-mirror.com/PaddlePaddle/PaddleOCR-VL-0.9B"
    }

    public static var customMirrorURL: String {
        get { UserDefaults.standard.string(forKey: customURLKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: customURLKey) }
    }

    public static var statusNote: String {
        "PaddleOCR-VL-0.9B 为多模态 VLM 视觉模型（\(useQ8 ? "Q8 量化档" : "Q4/默认档")），约 0.9B 参数；未内置权重，推荐在 iPad 侧载包优先使用「Pix2Text 1.5 (~114 MB)」「PP-FormulaNet (~566 MB)」或「在线 OCR 回退」。"
    }
}
