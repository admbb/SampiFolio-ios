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
    public static func calculate(_ expr: String, op: Int32, a: Double = 0, b: Double = 0) -> Result<String, SFMathError> {
        let res = expr.withCString { sf_math_calculate($0, op, a, b) }
        defer { sf_string_free(res.ptr) }
        let msg = res.ptr.map { String(cString: $0) } ?? "unknown error"
        return res.ok ? .success(msg) : .failure(SFMathError(msg))
    }

    public static func latexToGeoGebra(_ latex: String) -> Result<String, SFMathError> {
        let res = latex.withCString { sf_math_latex_to_geogebra($0) }
        defer { sf_string_free(res.ptr) }
        let msg = res.ptr.map { String(cString: $0) } ?? "unknown error"
        return res.ok ? .success(msg) : .failure(SFMathError(msg))
    }
}
