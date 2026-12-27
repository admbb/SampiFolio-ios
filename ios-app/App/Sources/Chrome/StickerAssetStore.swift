import UIKit
import CryptoKit

enum SFAssetHubTab: Int, CaseIterable, Codable {
    case recent, official, emoji, icon, excalidraw
    var title: String { ["最近", "官方", "表情", "图标", "元件"][rawValue] }
    var directory: String { ["", "official", "fluent_smileys", "phosphor", ""][rawValue] }
}

struct SFPhosphorStyleConfig: Codable, Equatable {
    var weight = 0
    var shape = 0
    var color = 0
}

struct SFStickerManifest: Decodable {
    let items: [Item]
    struct Item: Codable, Equatable {
        let id: String
        let zh: String
        var tags: String?
        var cat: Int?
        var file: String?
        var cp: Int?
        var upper: Int?

        func matches(_ query: String) -> Bool {
            query.isEmpty || zh.contains(query) || id.localizedCaseInsensitiveContains(query)
                || (tags ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    static func load(_ tab: SFAssetHubTab) -> [Item] {
        guard let url = Bundle.main.url(forResource: tab == .icon ? "catalog" : "manifest",
                                        withExtension: "json", subdirectory: "stickers/" + tab.directory),
              let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(Self.self, from: data) else { return [] }
        return manifest.items
    }
}

struct SFRecentAssetRecord: Codable, Equatable {
    let tab: SFAssetHubTab
    let item: SFStickerManifest.Item
    var style = SFPhosphorStyleConfig()
    var size = CGSize(width: 108, height: 108)
    var cacheKey: NSString { "\(key)-\(style.weight)-\(style.shape)-\(style.color)" as NSString }
    var key: String { "\(tab.rawValue)-\(item.id)" }
}

struct SFDraggedAssetPayload {
    let record: SFRecentAssetRecord
    let png: Data

    static func stencil(_ name: String, _ size: CGSize, _ data: Data) -> Self {
        let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return Self(record: .init(tab: .excalidraw, item: .init(id: id, zh: name), size: size), png: data)
    }
}

@MainActor
final class StickerAssetStore: NSObject {
    static let shared = StickerAssetStore()
    private let recentKey = "sf.assetHub.recent.v1"
    private let favoriteKey = "sf.assetHub.phosphorFavs.v1"
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "sf.sticker-assets", qos: .userInitiated)
    private let cache = NSCache<NSString, UIImage>()
    private let directory: URL
    private(set) var recent: [SFRecentAssetRecord] = []
    private(set) var favorites: Set<String>
    private(set) var catalogs: [SFAssetHubTab: [SFStickerManifest.Item]] = [:]
    private var waiting: [() -> Void] = []
    static let changed = Notification.Name("sf.assetHub.changed")

    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RecentStencils", isDirectory: true)
        favorites = Set(defaults.stringArray(forKey: favoriteKey) ?? [])
        if let data = defaults.data(forKey: recentKey),
           let records = try? PropertyListDecoder().decode([SFRecentAssetRecord].self, from: data) {
            recent = Array(records.prefix(32))
        }
        super.init()
        cache.totalCostLimit = 12 * 1024 * 1024
        NotificationCenter.default.addObserver(self, selector: #selector(trim), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    @objc func trim() { cache.removeAllObjects() }

    func load(_ completion: @escaping () -> Void) {
        if !catalogs.isEmpty { completion(); return }
        waiting.append(completion)
        guard waiting.count == 1 else { return }
        queue.async {
            let tabs: [SFAssetHubTab] = [.official, .emoji, .icon]
            let result = Dictionary(uniqueKeysWithValues: tabs.map { ($0, SFStickerManifest.load($0)) })
            DispatchQueue.main.async {
                self.catalogs = result
                let callbacks = self.waiting
                self.waiting.removeAll()
                callbacks.forEach { $0() }
            }
        }
    }

    func toggle(_ id: String) {
        if !favorites.insert(id).inserted { favorites.remove(id) }
        defaults.set(favorites.sorted(), forKey: favoriteKey)
        notify()
    }

    func recordRecent(_ payload: SFDraggedAssetPayload) {
        let record = payload.record
        if record.tab == .excalidraw {
            let url = directory.appendingPathComponent(record.item.id)
            queue.async { [directory] in
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? payload.png.write(to: url, options: .atomic)
            }
        }
        recent.removeAll { $0.key == record.key }
        recent.insert(record, at: 0)
        if recent.count > 32 { discard(recent.removeLast()) }
        save()
    }

    func clear() {
        for record in recent { discard(record) }
        recent.removeAll()
        save()
    }

    private func discard(_ record: SFRecentAssetRecord) {
        guard record.tab == .excalidraw, record.item.id.count == 64, record.item.id.allSatisfy(\.isHexDigit) else { return }
        let url = directory.appendingPathComponent(record.item.id)
        queue.async { try? FileManager.default.removeItem(at: url) }
        cache.removeObject(forKey: record.cacheKey)
    }

    private func save() {
        defaults.set(try? PropertyListEncoder().encode(recent), forKey: recentKey)
        notify()
    }

    private func notify() { NotificationCenter.default.post(name: Self.changed, object: self) }

    func thumbnail(_ record: SFRecentAssetRecord, completion: @escaping (UIImage?) -> Void) {
        let key = record.cacheKey
        if let hit = cache.object(forKey: key) { completion(hit); return }
        let url: URL?
        if record.tab == .excalidraw {
            url = directory.appendingPathComponent(record.item.id)
        } else {
            url = record.item.file.flatMap { Bundle.main.resourceURL?.appendingPathComponent("stickers/" + record.tab.directory + "/" + $0) }
        }
        queue.async {
            let image: UIImage?
            if let url {
                image = UIImage(contentsOfFile: url.path)?.preparingForDisplay()
            } else {
                image = PhosphorTTFRenderer.image(record, pixels: 128)
            }
            DispatchQueue.main.async {
                if let image { self.cache.setObject(image, forKey: record.cacheKey, cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)) }
                completion(image)
            }
        }
    }
}

enum PhosphorTTFRenderer {
    static let colors: [UIColor] = [0x315FEA, 0xE14747, 0xED8526, 0xD9A212, 0x159869, 0x903ACD, 0x202533, 0xFFFFFF].map { (value: Int) in
        UIColor(red: CGFloat(value >> 16)/255, green: CGFloat((value >> 8) & 255)/255, blue: CGFloat(value & 255)/255, alpha: 1)
    }

    static func image(_ record: SFRecentAssetRecord, pixels: CGFloat = 384, source: UIImage? = nil) -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        let rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        let renderer = UIGraphicsImageRenderer(bounds: rect, format: format)
        if let source {
            if record.tab == .excalidraw { return source }
            let scale = pixels / max(1, source.size.width, source.size.height)
            let w = source.size.width * scale, h = source.size.height * scale
            return renderer.image { _ in source.draw(in: CGRect(x: (pixels-w)/2, y: (pixels-h)/2, width: w, height: h)) }
        }
        let style = record.style
        let fonts = ["Phosphor-Duotone", "Phosphor-Fill", "Phosphor-Bold", "Phosphor"]
        guard let cp = record.item.cp, fonts.indices.contains(style.weight), colors.indices.contains(style.color),
              let font = UIFont(name: fonts[style.weight], size: pixels * (style.shape == 0 ? 0.86 : 0.61)) else { return nil }
        let color = colors[style.color]
        return renderer.image { _ in
            let rim = UIBezierPath(ovalIn: rect.insetBy(dx: pixels * 0.045, dy: pixels * 0.045))
            if style.shape == 1 {
                color.withAlphaComponent(0.16).setFill()
                rim.fill()
            } else if style.shape == 2 {
                color.setStroke()
                rim.lineWidth = pixels * 0.035
                rim.stroke()
                let inner = UIBezierPath(ovalIn: rect.insetBy(dx: pixels * 0.095, dy: pixels * 0.095))
                inner.lineWidth = pixels * 0.009
                inner.stroke()
            }
            func layer(_ point: Int, _ alpha: CGFloat) {
                guard let scalar = UnicodeScalar(point) else { return }
                let glyph = NSAttributedString(string: String(scalar), attributes: [.font: font, .foregroundColor: color.withAlphaComponent(alpha)])
                let size = glyph.size()
                glyph.draw(at: CGPoint(x: (pixels-size.width)/2, y: (pixels-size.height)/2))
            }
            if style.weight == 0, let upper = record.item.upper {
                layer(cp, 0.22)
                layer(upper, 1)
            } else { layer(cp, 1) }
        }
    }
}
