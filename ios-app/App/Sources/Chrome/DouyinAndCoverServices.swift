import UIKit

/// Port of Android `DouyinShare.kt`: extracts Douyin share URLs, parses `【title】`,
/// and follows up to 3 bounded HTTPS redirects strictly on Douyin domains.
enum DouyinShare {
    private static let allowedHosts: Set<String> = [
        "v.douyin.com", "www.douyin.com", "douyin.com",
        "m.douyin.com", "www.iesdouyin.com", "iesdouyin.com"
    ]

    static func isDouyinURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedHosts.contains(host) else { return false }
        return true
    }

    static func extractTitle(from raw: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "【([^】]+)】"),
              let m = re.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let r = Range(m.range(at: 1), in: raw) else {
            return nil
        }
        return String(raw[r].prefix(64))
    }

    static func extractVideoID(from url: URL) -> String? {
        guard isDouyinURL(url) else { return nil }
        let path = url.path
        if let re = try? NSRegularExpression(pattern: "^/(?:share/)?video/(\\d{10,22})/?$"),
           let m = re.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
           let r = Range(m.range(at: 1), in: path) {
            return String(path[r])
        }
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let modal = comps.queryItems?.first(where: { $0.name == "modal_id" })?.value,
           (10...22).contains(modal.count), modal.allSatisfy(\.isNumber) {
            return modal
        }
        return nil
    }

    static func canonicalURL(from url: URL) -> URL? {
        extractVideoID(from: url).flatMap { URL(string: "https://www.douyin.com/video/\($0)") }
    }

    /// Resolves short links like `https://v.douyin.com/xxxx/` with max 3 domain-locked redirects.
    static func resolveShortLink(_ url: URL) async -> URL {
        guard isDouyinURL(url) else { return url }
        if let canon = canonicalURL(from: url) { return canon }
        final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
            func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
                completionHandler(nil)
            }
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3
        let session = URLSession(configuration: cfg, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var current = url
        for _ in 0..<3 {
            var req = URLRequest(url: current)
            req.httpMethod = "HEAD"
            req.setValue("Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            guard let (_, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  let loc = http.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: loc, relativeTo: current)?.absoluteURL,
                  isDouyinURL(next) else {
                break
            }
            if let canon = canonicalURL(from: next) { return canon }
            current = next
        }
        return current
    }
}

/// Safe HTTPS OpenGraph cover image & page title fetcher aligned with Android `VideoCoverResolver.kt`.
enum VideoCoverResolver {
    struct Metadata {
        let title: String?
        let coverImage: UIImage?
    }

    static func resolve(url: URL) async -> Metadata {
        guard url.scheme?.lowercased() == "https", url.host != nil else {
            return Metadata(title: nil, coverImage: nil)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        req.setValue("Mozilla/5.0 (iPad; CPU OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              data.count <= 1_000_000,
              let html = String(data: data, encoding: .utf8) else {
            return Metadata(title: nil, coverImage: nil)
        }

        let title = firstMatch(in: html, pattern: "<meta[^>]+property=[\"']og:title[\"'][^>]+content=[\"']([^\"']+)[\"']")
            ?? firstMatch(in: html, pattern: "<title[^>]*>([^<]+)</title>")
        let imgStr = firstMatch(in: html, pattern: "<meta[^>]+property=[\"']og:image[\"'][^>]+content=[\"']([^\"']+)[\"']")
        var image: UIImage?
        if let rawImg = imgStr, let imgURL = URL(string: rawImg), imgURL.scheme?.lowercased() == "https" {
            var ireq = URLRequest(url: imgURL)
            ireq.timeoutInterval = 5
            if let (idata, iresp) = try? await URLSession.shared.data(for: ireq),
               let ihttp = iresp as? HTTPURLResponse,
               (200...299).contains(ihttp.statusCode),
               idata.count <= 4 * 1024 * 1024 {
                image = UIImage(data: idata)
            }
        }
        return Metadata(title: title?.trimmingCharacters(in: .whitespacesAndNewlines), coverImage: image)
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }
}
