import Foundation

public enum SFBrowserContentMode: String { case desktop, mobile }

@MainActor
public final class SFBrowserSettingsStore {
    public static let shared = SFBrowserSettingsStore()
    public static let stops: [Double] = [0.50, 0.65, 0.75, 0.85, 0.90, 1, 1.15, 1.25, 1.50]
    static let changed = Notification.Name("sf.browser.settings.changed")
    private let defaults: UserDefaults
    private let key = "sf.browser.settings.v1"
    private var zooms: [String: Double] = [:]
    private var modes: [String: String] = [:]
    public private(set) var hosts: [String] = []
    public private(set) var defaultPageZoom = 1.0
    public var copySnapshotToClipboard = false { didSet { save() } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.dictionary(forKey: key) else { return }
        defaultPageZoom = Self.snap(data["zoom"] as? Double ?? 1)
        copySnapshotToClipboard = data["copy"] as? Bool ?? false
        let storedZooms = data["zooms"] as? [String: Double] ?? [:]
        let storedModes = data["modes"] as? [String: String] ?? [:]
        for host in (data["hosts"] as? [String] ?? []).suffix(200) where Self.normalize(host) == host {
            zooms[host] = storedZooms[host].map(Self.snap)
            modes[host] = storedModes[host].flatMap(SFBrowserContentMode.init(rawValue:))?.rawValue
            if !hosts.contains(host) { hosts.append(host) }
        }
    }

    static func normalize(_ host: String?) -> String? {
        guard let host = host?.lowercased(), !host.isEmpty, host.count <= 253,
              !host.contains(where: { $0.isWhitespace || "/?#@\\".contains($0) }) else { return nil }
        return host
    }

    private static func snap(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return stops.min { abs($0 - value) < abs($1 - value) } ?? 1
    }

    public func effectiveZoom(for host: String?) -> Double {
        Self.normalize(host).flatMap { zooms[$0] } ?? defaultPageZoom
    }

    public func effectiveContentMode(for host: String?) -> SFBrowserContentMode {
        guard let name = Self.normalize(host), let raw = modes[name] else { return .desktop }
        return SFBrowserContentMode(rawValue: raw) ?? .desktop
    }

    func visit(_ host: String?) {
        guard let host = Self.normalize(host), hosts.last != host, hosts.contains(host) else { return }
        touch(host)
        save(notify: false)
    }

    private func touch(_ host: String) {
        hosts.removeAll { $0 == host }
        hosts.append(host)
        if hosts.count > 200 {
            let oldest = hosts.removeFirst()
            zooms[oldest] = nil
            modes[oldest] = nil
        }
    }

    public func setZoom(_ value: Double, for host: String?) {
        if let host = Self.normalize(host) {
            zooms[host] = Self.snap(value)
            touch(host)
        } else { defaultPageZoom = Self.snap(value) }
        save()
    }

    public func setContentMode(_ mode: SFBrowserContentMode, for host: String) {
        guard let host = Self.normalize(host) else { return }
        modes[host] = mode.rawValue
        touch(host)
        save()
    }

    public func clear(_ host: String) {
        guard let host = Self.normalize(host) else { return }
        hosts.removeAll { $0 == host }
        modes[host] = nil
        zooms[host] = nil
        save()
    }

    public func resetSites() {
        hosts.removeAll()
        modes.removeAll()
        zooms.removeAll()
        defaultPageZoom = 1
        save()
    }

    private func save(notify: Bool = true) {
        defaults.set(["hosts": hosts, "zooms": zooms, "modes": modes, "zoom": defaultPageZoom,
                      "copy": copySnapshotToClipboard] as [String: Any], forKey: key)
        if notify { NotificationCenter.default.post(name: Self.changed, object: self) }
    }
}
