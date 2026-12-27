import Foundation
import WebKit

/// Serves the 100% offline bundled GeoGebra assets (`geogebra_host.html` + `runtime/*`)
/// via the custom `sampifolio-ggb://local/...` scheme with full MIME types and zero network calls.
public final class OfflineGeoGebraSchemeHandler: NSObject, WKURLSchemeHandler {
    public static let scheme = "sampifolio-ggb"
    private let rootDirectory: URL?
    @MainActor private var jobs: [ObjectIdentifier: Task<Void, Never>] = [:]

    public init(bundle: Bundle = .main) {
        if let dir = bundle.url(forResource: "geogebra", withExtension: nil) {
            self.rootDirectory = dir.standardizedFileURL
        } else {
            self.rootDirectory = bundle.resourceURL?.appendingPathComponent("geogebra", isDirectory: true).standardizedFileURL
        }
        super.init()
    }

    @MainActor public func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let root = rootDirectory,
              let url = urlSchemeTask.request.url, url.scheme == Self.scheme, url.host == "local" else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let id = ObjectIdentifier(urlSchemeTask as AnyObject)
        jobs[id]?.cancel()
        jobs[id] = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let result = await Self.readAsset(root: root, url: url)
            guard !Task.isCancelled, let self else { return }
            defer { self.jobs[id] = nil }
            switch result {
            case .failure(let error):
                urlSchemeTask.didFailWithError(error)
            case .success(let data):
                Self.deliver(data, url: url, to: urlSchemeTask)
            }
        }
    }

    // Only immutable URLs and data cross the actor boundary. WebKit callbacks stay on main.
    private nonisolated static func readAsset(root: URL, url: URL) async -> Result<Data, URLError> {
        let root = root.resolvingSymlinksInPath()
        let rawPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let relative = rawPath.isEmpty ? "geogebra_host.html" : rawPath
        let target = root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        guard target.path.hasPrefix(root.path + "/") else {
            return .failure(URLError(.noPermissionsToReadFile))
        }
        guard !Task.isCancelled, var data = try? Data(contentsOf: target, options: .mappedIfSafe) else {
            return .failure(URLError(.fileDoesNotExist))
        }
        if target.lastPathComponent == "geogebra_host.html", let html = String(data: data, encoding: .utf8) {
            // The bundled runtime needs inline scripts/styles, WASM and blob workers; remote origins remain blocked.
            let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src sampifolio-ggb: 'unsafe-inline' 'unsafe-eval' blob:; style-src sampifolio-ggb: 'unsafe-inline'; img-src sampifolio-ggb: data: blob:; font-src sampifolio-ggb: data:; connect-src sampifolio-ggb:; worker-src blob: sampifolio-ggb:; frame-src sampifolio-ggb: blob:; object-src 'none'; base-uri 'none'\">"
            if let headRange = html.range(of: "<head>", options: .caseInsensitive) {
                var injected = html
                injected.replaceSubrange(headRange, with: String(html[headRange]) + "\n" + csp)
                data = Data(injected.utf8)
            } else {
                data = Data((csp + "\n" + html).utf8)
            }
        }
        return .success(data)
    }

    @MainActor private static func deliver(_ data: Data, url: URL, to urlSchemeTask: WKURLSchemeTask) {
        let mime = mimeType(for: url.path.isEmpty || url.path == "/" ? "html" : url.pathExtension.lowercased())
        let textual = mime.hasPrefix("text/") || mime.contains("javascript") || mime.contains("json")
        let headers = ["Content-Type": textual ? mime + "; charset=utf-8" : mime,
                       "Content-Length": String(data.count)]
        guard let response = HTTPURLResponse(url: url, statusCode: 200,
                                             httpVersion: "HTTP/1.1", headerFields: headers) else {
            urlSchemeTask.didFailWithError(URLError(.badServerResponse))
            return
        }
        urlSchemeTask.didReceive(response)
        guard !Task.isCancelled else { return }
        urlSchemeTask.didReceive(data)
        guard !Task.isCancelled else { return }
        urlSchemeTask.didFinish()
    }

    @MainActor public func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        jobs.removeValue(forKey: ObjectIdentifier(urlSchemeTask as AnyObject))?.cancel()
    }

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
