import UIKit

public extension Notification.Name {
    static let sfBrowserStoreDidChange = Notification.Name("sf.browser.storeDidChange")
}

/// Persistent bookmark record for the built-in browser floating window (V21 §41.1).
/// Backward-compatible with legacy 3-field (`id`, `title`, `urlString`) JSON records.
public struct SFBrowserBookmark: Codable, Equatable, Identifiable {
    public let id: String
    public var title: String
    public var urlString: String
    public var createdAt: Date
    public var badgeColorHex: UInt32

    public static let defaultsKey = "sf.browser.bookmarks"
    public static let historyDefaultsKey = "sf.browser.history.v1"
    public static let lastURLKey = "sf.browser.lastURL"

    private static let badgePalette: [UInt32] = [
        0x2563EB, 0x059669, 0xDC2626, 0x7C3AED, 0xD97706, 0x0891B2, 0x4F46E5, 0xBE123C
    ]

    public init(
        id: String = UUID().uuidString,
        title: String,
        urlString: String,
        createdAt: Date = Date(),
        badgeColorHex: UInt32? = nil
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.createdAt = createdAt
        self.badgeColorHex = badgeColorHex ?? Self.deterministicBadgeColorHex(for: urlString)
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, urlString, createdAt, badgeColorHex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let title = try c.decode(String.self, forKey: .title)
        let urlString = try c.decode(String.self, forKey: .urlString)
        let createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSince1970: 0)
        let colorHex = (try? c.decodeIfPresent(UInt32.self, forKey: .badgeColorHex))
            ?? Self.deterministicBadgeColorHex(for: urlString)
        self.init(id: id, title: title, urlString: urlString, createdAt: createdAt, badgeColorHex: colorHex)
    }

    /// Deterministic FNV-1a hash on lowercased host (never uses process-randomized Swift `hashValue`).
    public static func deterministicBadgeColorHex(for urlString: String) -> UInt32 {
        let host = shortHost(for: urlString).lowercased()
        var hash: UInt64 = 14695981039346656037
        for byte in host.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return badgePalette[Int(hash % UInt64(badgePalette.count))]
    }

    public static func shortHost(for urlString: String) -> String {
        guard let host = URLComponents(string: urlString)?.host, !host.isEmpty else {
            return urlString
        }
        let lowered = host.lowercased()
        return lowered.hasPrefix("www.") ? String(lowered.dropFirst(4)) : lowered
    }

    public static func monogram(title: String, urlString: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first {
            return String(first).uppercased()
        }
        let host = shortHost(for: urlString)
        return host.first.map { String($0).uppercased() } ?? "W"
    }

    public static let defaultBookmarks: [SFBrowserBookmark] = [
        SFBrowserBookmark(id: "chatgpt", title: "ChatGPT", urlString: "https://chatgpt.com"),
        SFBrowserBookmark(id: "desmos", title: "Desmos", urlString: "https://www.desmos.com/calculator"),
        SFBrowserBookmark(id: "wolfram", title: "WolframAlpha", urlString: "https://www.wolframalpha.com"),
        SFBrowserBookmark(id: "smartedu", title: "国家中小学智慧教育平台", urlString: "https://basic.smartedu.cn"),
        SFBrowserBookmark(id: "geogebra", title: "GeoGebra 官网", urlString: "https://www.geogebra.org"),
        SFBrowserBookmark(id: "geogebra-calc", title: "GeoGebra 计算器套件", urlString: "https://www.geogebra.org/calculator")
    ]

    public static func loadAll(from defaults: UserDefaults = .standard) -> [SFBrowserBookmark] {
        // Empty array is a valid user choice (all deleted); write defaults ONLY when key does not exist.
        guard let data = defaults.data(forKey: defaultsKey) else {
            if defaults.object(forKey: defaultsKey) == nil {
                return defaultBookmarks
            }
            return []
        }
        guard let list = try? JSONDecoder().decode([SFBrowserBookmark].self, from: data) else {
            return defaultBookmarks
        }
        return list
    }

    public static func saveAll(_ list: [SFBrowserBookmark], to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}

public struct SFBrowserHistoryItem: Codable, Equatable {
    public var title: String
    public var urlString: String
    public var visitedAt: Date

    public init(title: String, urlString: String, visitedAt: Date = Date()) {
        self.title = title
        self.urlString = urlString
        self.visitedAt = visitedAt
    }
}

/// Shared URL canonicalizer & sensitive-parameter filter (V21 §41.1).
public enum SFBrowserURLPolicy {
    private static let sensitiveQueryKeys: Set<String> = [
        "token", "access_token", "id_token", "refresh_token", "auth", "code", "state", "password", "secret", "apikey", "api_key", "key"
    ]

    /// Returns a canonical comparison key for valid HTTP(S) URLs, or `nil` for invalid/unsupported schemes.
    public static func canonicalKey(for urlString: String) -> String? {
        guard let comps = URLComponents(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = comps.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        let portPart: String
        if let port = comps.port {
            if (scheme == "http" && port == 80) || (scheme == "https" && port == 443) {
                portPart = ""
            } else {
                portPart = ":\(port)"
            }
        } else {
            portPart = ""
        }
        var path = comps.percentEncodedPath
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path == "/" { path = "" }
        let queryPart = comps.percentEncodedQuery.map { $0.isEmpty ? "" : "?\($0)" } ?? ""
        let fragmentPart = comps.percentEncodedFragment.map { $0.isEmpty ? "" : "#\($0)" } ?? ""
        return "\(scheme)://\(host)\(portPart)\(path)\(queryPart)\(fragmentPart)"
    }

    public static func isSensitiveURL(_ urlString: String) -> Bool {
        guard let comps = URLComponents(string: urlString) else { return true }
        if comps.user != nil || comps.password != nil { return true }
        func sensitive(_ name: String) -> Bool {
            let key = name.lowercased()
            return sensitiveQueryKeys.contains(key) || key.hasSuffix("_token")
        }
        if comps.queryItems?.contains(where: { sensitive($0.name) }) == true { return true }
        // OAuth fragments and hash-router queries are also persisted in the absolute URL.
        guard let fragment = comps.percentEncodedFragment else { return false }
        return fragment.split(whereSeparator: { $0 == "?" || $0 == "&" }).contains { field in
            let key = String(field.prefix { $0 != "=" })
            return field.contains("=") && sensitive(key.removingPercentEncoding ?? key)
        }
    }

    public static func isSafeHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }
}

/// Shared address-bar & home-search input parser (V21 §42.1).
public enum SFBrowserInputParser {
    public enum Result: Equatable {
        case empty
        case url(URL)
        case unsupportedScheme(String)
    }

    public static func resolve(_ raw: String) -> Result {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            if let url = URL(string: trimmed), SFBrowserURLPolicy.isSafeHTTPURL(url) {
                return .url(url)
            }
            return .unsupportedScheme("网址格式无效")
        }

        // Reject explicit non-HTTP(S) schemes like javascript:, file:, data:, mailto:
        if let colon = trimmed.firstIndex(of: ":"),
           !trimmed[..<colon].contains(" "),
           !trimmed[..<colon].contains("/"),
           !trimmed[..<colon].contains(".") {
            let scheme = String(trimmed[..<colon]).lowercased()
            if scheme != "http" && scheme != "https" && scheme != "localhost" {
                return .unsupportedScheme("不支持 \(scheme): 协议")
            }
        }

        // Bare domain (e.g. "desmos.com", "localhost:8080/foo")
        if !trimmed.contains(" ") && (trimmed.contains(".") || lower.hasPrefix("localhost")) {
            if let url = URL(string: "https://\(trimmed)"), SFBrowserURLPolicy.isSafeHTTPURL(url) {
                return .url(url)
            }
        }

        // Keyword search via Bing with proper URLQueryItem encoding (+, &, #, Chinese)
        var comps = URLComponents(string: "https://www.bing.com/search")!
        comps.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        if let url = comps.url {
            return .url(url)
        }
        return .unsupportedScheme("无法解析输入内容")
    }
}

/// Thread-safe shared store for browser bookmarks and recent visits (V21 §41.1).
public final class SFBrowserBookmarkStore {
    public static let shared = SFBrowserBookmarkStore()

    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "org.sampifolio.browser.store")
    private var bookmarksCache: [SFBrowserBookmark] = []
    private var historyCache: [SFBrowserHistoryItem] = []

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadInitial()
    }

    private func loadInitial() {
        if defaults.object(forKey: SFBrowserBookmark.defaultsKey) == nil {
            bookmarksCache = SFBrowserBookmark.defaultBookmarks
            if let data = try? JSONEncoder().encode(bookmarksCache) {
                defaults.set(data, forKey: SFBrowserBookmark.defaultsKey)
            }
        } else if let data = defaults.data(forKey: SFBrowserBookmark.defaultsKey),
                  let list = try? JSONDecoder().decode([SFBrowserBookmark].self, from: data) {
            bookmarksCache = list
        } else {
            bookmarksCache = []
        }

        if let hData = defaults.data(forKey: SFBrowserBookmark.historyDefaultsKey),
           let hList = try? JSONDecoder().decode([SFBrowserHistoryItem].self, from: hData) {
            historyCache = Array(hList.lazy.filter {
                SFBrowserURLPolicy.canonicalKey(for: $0.urlString) != nil &&
                !SFBrowserURLPolicy.isSensitiveURL($0.urlString)
            }.prefix(8))
        } else {
            historyCache = []
        }
    }

    public var bookmarks: [SFBrowserBookmark] {
        queue.sync { bookmarksCache }
    }

    public var history: [SFBrowserHistoryItem] {
        queue.sync { historyCache }
    }

    public func isBookmarked(url: String) -> Bool {
        guard let target = SFBrowserURLPolicy.canonicalKey(for: url) else { return false }
        return queue.sync {
            bookmarksCache.contains { SFBrowserURLPolicy.canonicalKey(for: $0.urlString) == target }
        }
    }

    @discardableResult
    public func toggleBookmark(title: String, url: String) -> Bool {
        guard let key = SFBrowserURLPolicy.canonicalKey(for: url),
              !SFBrowserURLPolicy.isSensitiveURL(url) else { return false }
        let outcome: (result: Bool, didChange: Bool) = queue.sync {
            let prev = bookmarksCache
            let added: Bool
            if let idx = bookmarksCache.firstIndex(where: { SFBrowserURLPolicy.canonicalKey(for: $0.urlString) == key }) {
                bookmarksCache.remove(at: idx)
                added = false
            } else {
                let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalTitle = cleanTitle.isEmpty ? SFBrowserBookmark.shortHost(for: url) : cleanTitle
                bookmarksCache.insert(SFBrowserBookmark(title: finalTitle, urlString: url), at: 0)
                added = true
            }
            guard let data = try? JSONEncoder().encode(bookmarksCache) else {
                bookmarksCache = prev
                return (!added, false)
            }
            defaults.set(data, forKey: SFBrowserBookmark.defaultsKey)
            return (added, true)
        }
        if outcome.didChange {
            notifyChanged()
        }
        return outcome.result
    }

    @discardableResult
    public func renameBookmark(id: String, newTitle: String) -> Bool {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let didChange: Bool = queue.sync {
            guard let idx = bookmarksCache.firstIndex(where: { $0.id == id }) else { return false }
            let prev = bookmarksCache
            bookmarksCache[idx].title = trimmed
            guard let data = try? JSONEncoder().encode(bookmarksCache) else {
                bookmarksCache = prev
                return false
            }
            defaults.set(data, forKey: SFBrowserBookmark.defaultsKey)
            return true
        }
        if didChange {
            notifyChanged()
        }
        return didChange
    }

    @discardableResult
    public func removeBookmark(id: String) -> Bool {
        let didChange: Bool = queue.sync {
            guard let idx = bookmarksCache.firstIndex(where: { $0.id == id }) else { return false }
            let prev = bookmarksCache
            bookmarksCache.remove(at: idx)
            guard let data = try? JSONEncoder().encode(bookmarksCache) else {
                bookmarksCache = prev
                return false
            }
            defaults.set(data, forKey: SFBrowserBookmark.defaultsKey)
            return true
        }
        if didChange {
            notifyChanged()
        }
        return didChange
    }

    public func recordVisit(title: String, url: String) {
        guard let key = SFBrowserURLPolicy.canonicalKey(for: url),
              !SFBrowserURLPolicy.isSensitiveURL(url) else { return }
        queue.sync {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalTitle = trimmed.isEmpty ? SFBrowserBookmark.shortHost(for: url) : trimmed
            historyCache.removeAll { SFBrowserURLPolicy.canonicalKey(for: $0.urlString) == key }
            historyCache.insert(SFBrowserHistoryItem(title: finalTitle, urlString: url, visitedAt: Date()), at: 0)
            if historyCache.count > 8 {
                historyCache = Array(historyCache.prefix(8))
            }
            if let data = try? JSONEncoder().encode(historyCache) {
                defaults.set(data, forKey: SFBrowserBookmark.historyDefaultsKey)
            }
        }
        notifyChanged()
    }

    public func clearHistory() {
        queue.sync {
            historyCache.removeAll()
            defaults.removeObject(forKey: SFBrowserBookmark.historyDefaultsKey)
        }
        notifyChanged()
    }

    private func notifyChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NotificationCenter.default.post(name: .sfBrowserStoreDidChange, object: self)
        }
    }
}
