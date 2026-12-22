import Foundation
import CoreText
import CSampiFolioCore

/// Registers the 20 bundled KaTeX Computer Modern TTF fonts once on launch.
public enum KaTeXFontLoader {
    private static var loaded = false

    public static func registerBundledFonts(bundle: Bundle = .main) {
        guard !loaded else { return }
        loaded = true
        let urls = bundle.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts")
            ?? bundle.urls(forResourcesWithExtension: "ttf", subdirectory: nil)
            ?? []
        for url in urls {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

/// Swift wrapper over `sf-math` (symbolic calculus, roots, integral, LaTeX -> GeoGebra).
public enum RustMathBridge {
    public static func calculate(_ expr: String, op: Int32, a: Double = 0, b: Double = 0) -> Result<String, String> {
        let res = expr.withCString { sf_math_calculate($0, op, a, b) }
        defer { sf_string_free(res.ptr) }
        let msg = res.ptr.map { String(cString: $0) } ?? "unknown error"
        return res.ok ? .success(msg) : .failure(msg)
    }

    public static func latexToGeoGebra(_ latex: String) -> Result<String, String> {
        let res = latex.withCString { sf_math_latex_to_geogebra($0) }
        defer { sf_string_free(res.ptr) }
        let msg = res.ptr.map { String(cString: $0) } ?? "unknown error"
        return res.ok ? .success(msg) : .failure(msg)
    }
}
