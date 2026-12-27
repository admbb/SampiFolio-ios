import Foundation
import CoreText
import CSampiFolioCore

public struct SFMathError: Error, LocalizedError, CustomStringConvertible, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
    public var description: String { message }
}

/// Registers the 20 bundled KaTeX Computer Modern TTF fonts once on launch.
public enum KaTeXFontLoader {
    private static let lock = NSLock()
    private static var registeredBundles = Set<URL>()

    private static let registerOnce: Void = {
        registerFonts(in: .main)
    }()

    public static func registerBundledFonts(bundle: Bundle = .main) {
        if bundle == .main {
            _ = registerOnce
            return
        }
        lock.lock()
        let shouldRegister = registeredBundles.insert(bundle.bundleURL).inserted
        lock.unlock()
        if shouldRegister {
            registerFonts(in: bundle)
        }
    }

    private static func registerFonts(in bundle: Bundle) {
        let nested = bundle.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? []
        let urls = nested.isEmpty ? (bundle.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []) : nested
        for url in urls {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

/// Swift wrapper over `sf-math` (symbolic calculus, roots, integral, LaTeX -> GeoGebra).
public enum RustMathBridge {
    public static func calculate(_ expr: String, op: Int32, a: Double = 0, b: Double = 0) -> Result<String, SFMathError> {
        invoke(expr) { sf_math_calculate($0, op, a, b) }
    }

    public static func latexToGeoGebra(_ latex: String) -> Result<String, SFMathError> {
        invoke(latex) { sf_math_latex_to_geogebra($0) }
    }

    private static func invoke(
        _ input: String, _ operation: (UnsafePointer<CChar>) -> SFStringResult
    ) -> Result<String, SFMathError> {
        guard !input.utf8.contains(0) else {
            return .failure(SFMathError("表达式包含空字符"))
        }
        let res = input.withCString(operation)
        guard let ptr = res.ptr else { return .failure(SFMathError("数学引擎未返回结果")) }
        defer { sf_string_free(ptr) }
        guard let msg = String(validatingUTF8: ptr) else {
            return .failure(SFMathError("数学引擎返回了无效的 UTF-8 文本"))
        }
        return res.ok ? .success(msg) : .failure(SFMathError(msg))
    }
}
