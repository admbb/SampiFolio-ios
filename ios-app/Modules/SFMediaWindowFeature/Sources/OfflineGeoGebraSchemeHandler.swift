import Foundation
import WebKit

/// Serves the 100% offline bundled GeoGebra assets (`geogebra_host.html` + `runtime/*`)
/// via the custom `sampifolio-ggb://local/...` scheme with full MIME types and zero network calls.
public final class OfflineGeoGebraSchemeHandler: NSObject, WKURLSchemeHandler {
    public static let scheme = "sampifolio-ggb"
    private let rootDirectory: URL?

    public init(bundle: Bundle = .main) {
        if let dir = bundle.url(forResource: "geogebra", withExtension: nil) {
            self.rootDirectory = dir.standardizedFileURL
        } else {
            self.rootDirectory = bundle.resourceURL?.appendingPathComponent("geogebra", isDirectory: true).standardizedFileURL
        }
        super.init()
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let root = rootDirectory,
              let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let rawPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let relative = rawPath.isEmpty ? "geogebra_host.html" : rawPath
        let target = root.appendingPathComponent(relative).standardizedFileURL
        guard target.path.hasPrefix(root.path + "/") || target.path == root.path else {
            urlSchemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        guard let data = try? Data(contentsOf: target) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let mime = Self.mimeType(for: target.pathExtension.lowercased())
        let response = URLResponse(
            url: url,
            mimeType: mime,
            expectedContentLength: data.count,
            textEncodingName: mime.hasPrefix("text/") || mime.contains("javascript") || mime.contains("json") ? "utf-8" : nil
        )
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    public static func hostURL() -> URL {
        URL(string: "\(scheme)://local/geogebra_host.html")!
    }

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html"
        case "js", "mjs": return "application/javascript"
        case "css": return "text/css"
        case "json": return "application/json"
        case "wasm": return "application/wasm"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "svg": return "image/svg+xml"
        case "gif": return "image/gif"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "xml": return "application/xml"
        default: return "application/octet-stream"
        }
    }
}
