import Foundation
import SFModel
import SFUIKitDesign

/// On-device multimodal descriptor for `PaddleOCR-VL-1.8-0.9B` GGUF
/// (`Q4_K_M` + `mmproj-q8_0` ~856 MiB / `Q8_0` + `mmproj-bf16` ~1.29 GiB).
/// Files, byte sizes, and SHA-256 digests are verified directly against
/// `prithivMLmods/PaddleOCR-VL-1.8-GGUF` on ModelScope, HF-Mirror, and Hugging Face.
/// Zero bundled weights.
public enum PaddleVlModelSpec {
    public static let modelID = "PaddleOCR-VL-0.9B"
    public static let repositoryID = "prithivMLmods/PaddleOCR-VL-1.8-GGUF"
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

    public static var mainGGUFFile: FormulaModelFileSpec { mainFile(useQ8) }

    private static func mainFile(_ useQ8: Bool) -> FormulaModelFileSpec {
        let name = useQ8 ? "PaddleOCR-VL-1.8.Q8_0.gguf" : "PaddleOCR-VL-1.8.Q4_K_M.gguf"
        let size: Int64 = useQ8 ? 498_315_616 : 300_218_720
        let sha256 = useQ8
            ? "6447c7cf0dfa0d250f686c6ac2e0d70757991bf7939c25b08e91ec09167515c9"
            : "a4ee94ca69cdaaad1017cf3b7a5b69b72af25c91bf741d6f01dd95c759ffa0fd"
        return FormulaModelFileSpec(
            fileName: name,
            repoRelativePath: name,
            expectedSize: size,
            expectedSHA256: sha256,
            modelScopeURL: URL(string: "https://modelscope.cn/models/\(repositoryID)/resolve/master/\(name)"),
            huggingFaceURL: URL(string: "https://huggingface.co/\(repositoryID)/resolve/main/\(name)")!,
            isTokenizer: false
        )
    }

    public static var mmprojFile: FormulaModelFileSpec { projectionFile(useQ8) }

    private static func projectionFile(_ useQ8: Bool) -> FormulaModelFileSpec {
        let name = useQ8 ? "PaddleOCR-VL-1.8.mmproj-bf16.gguf" : "PaddleOCR-VL-1.8.mmproj-q8_0.gguf"
        let size: Int64 = useQ8 ? 881_770_240 : 597_566_080
        let sha256 = useQ8
            ? "b62b683ca32b30512b354ab16ef4cfa64974548eb1e6fe41fd41d0e39ba4f53f"
            : "17f1c8b426921d7dfe88e9c58385d4767d444ba934ec18cb73e0ded53f128c5f"
        return FormulaModelFileSpec(
            fileName: name,
            repoRelativePath: name,
            expectedSize: size,
            expectedSHA256: sha256,
            modelScopeURL: URL(string: "https://modelscope.cn/models/\(repositoryID)/resolve/master/\(name)"),
            huggingFaceURL: URL(string: "https://huggingface.co/\(repositoryID)/resolve/main/\(name)")!,
            isTokenizer: true
        )
    }

    public static var allFiles: [FormulaModelFileSpec] {
        let tier = useQ8
        return [mainFile(tier), projectionFile(tier)]
    }

    public static var tierSizeLabel: String {
        useQ8 ? "约 1.29 GB" : "约 856 MB"
    }

    public static var defaultHuggingFaceURL: String {
        "https://huggingface.co/\(repositoryID)"
    }

    public static var defaultMirrorURL: String {
        "https://hf-mirror.com/\(repositoryID)"
    }

    public static var statusNote: String {
        let base = "PaddleOCR-VL-1.8（0.9B 多模态，\(useQ8 ? "Q8 约 1.29 GB" : "Q4 约 856 MB")），支持图文混合与复杂公式识别。"
        return PaddleVlOcrEngine.isRuntimeLinked ? base : "\(base)\n仅预下载权重 · 需启用 llama.cpp 运行时。"
    }
}
