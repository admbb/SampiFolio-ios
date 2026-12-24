import Foundation
import SFModel
import SFUIKitDesign

/// On-device multimodal descriptor for `PaddleOCR-VL-0.9B` GGUF (`Q4_K_M` ~620 MB / `Q8_0` ~1.1 GB).
/// Zero bundled weights; supports ModelScope / HF-Mirror / Hugging Face download sources.
public enum PaddleVlModelSpec {
    public static let modelID = "PaddleOCR-VL-0.9B"
    public static let repositoryID = "PaddlePaddle/PaddleOCR-VL-0.9B-GGUF"
    public static let displayName = "PaddleOCR-VL-0.9B"
    public static let q8Key = "sf.ocr.paddleVlQ8"
    public static let customURLKey = "sf.ocr.paddleVlMirrorURL"

    public static var useQ8: Bool {
        get { UserDefaults.standard.bool(forKey: q8Key) }
        set { UserDefaults.standard.set(newValue, forKey: q8Key) }
    }

    public static var customMirrorURL: String {
        get { UserDefaults.standard.string(forKey: customURLKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: customURLKey) }
    }

    public static var mainGGUFFile: FormulaModelFileSpec {
        let name = useQ8 ? "PaddleOCR-VL-0.9B-Q8_0.gguf" : "PaddleOCR-VL-0.9B-Q4_K_M.gguf"
        let size: Int64 = useQ8 ? 960_000_000 : 495_000_000
        return FormulaModelFileSpec(
            fileName: name,
            repoRelativePath: name,
            expectedSize: size,
            expectedSHA256: "",
            modelScopeURL: URL(string: "https://modelscope.cn/models/\(repositoryID)/resolve/master/\(name)"),
            huggingFaceURL: URL(string: "https://huggingface.co/\(repositoryID)/resolve/main/\(name)")!,
            isTokenizer: false
        )
    }

    public static var mmprojFile: FormulaModelFileSpec {
        let name = useQ8 ? "mmproj-PaddleOCR-VL-0.9B-Q8_0.gguf" : "mmproj-PaddleOCR-VL-0.9B-Q4_K_M.gguf"
        let size: Int64 = useQ8 ? 140_000_000 : 125_000_000
        return FormulaModelFileSpec(
            fileName: name,
            repoRelativePath: name,
            expectedSize: size,
            expectedSHA256: "",
            modelScopeURL: URL(string: "https://modelscope.cn/models/\(repositoryID)/resolve/master/\(name)"),
            huggingFaceURL: URL(string: "https://huggingface.co/\(repositoryID)/resolve/main/\(name)")!,
            isTokenizer: true
        )
    }

    public static var allFiles: [FormulaModelFileSpec] {
        [mainGGUFFile, mmprojFile]
    }

    public static var tierSizeLabel: String {
        useQ8 ? "约 1.1 GB" : "约 620 MB"
    }

    public static var defaultHuggingFaceURL: String {
        "https://huggingface.co/\(repositoryID)"
    }

    public static var defaultMirrorURL: String {
        "https://hf-mirror.com/\(repositoryID)"
    }

    public static var statusNote: String {
        "PaddleOCR-VL-0.9B 多模态视觉模型（\(useQ8 ? "Q8 约 1.1GB" : "Q4 约 620MB")），支持图文混合与复杂公式识别。"
    }
}
