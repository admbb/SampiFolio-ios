import Foundation

extension Notification.Name {
    static let sfDockLayoutDidChange = Notification.Name("sf.dock.layout.didChange")
}

enum SFDockItemID: String, Codable, CaseIterable {
    case undo, redo, pen, pencil, highlighter, eraser, lasso
    case geometry, laser, pointer, hand, text, paperSettings

    var title: String {
        switch self {
        case .undo: return "撤销"
        case .redo: return "重做"
        case .pen: return "钢笔"
        case .pencil: return "铅笔"
        case .highlighter: return "荧光笔"
        case .eraser: return "橡皮"
        case .lasso: return "套索"
        case .geometry: return "几何图形"
        case .laser: return "激光笔"
        case .pointer: return "教鞭"
        case .hand: return "抓手"
        case .text: return "文本"
        case .paperSettings: return "纸张与常用色"
        }
    }
}

struct SFDockLayoutConfig: Codable, Equatable {
    struct SFDockHiddenEntry: Codable, Equatable {
        let id: SFDockItemID
        let originPage: Int
    }

    var primaryItems: [SFDockItemID] = [.undo, .redo, .pen, .pencil, .highlighter, .eraser, .lasso]
    var secondaryItems: [SFDockItemID] = [.geometry, .laser, .pointer, .hand, .text, .paperSettings]
    var hiddenItems: [SFDockHiddenEntry] = []

    func sanitized() -> Self {
        var seen = Set<SFDockItemID>()
        var result = self
        result.primaryItems = primaryItems.filter { seen.insert($0).inserted }
        result.secondaryItems = secondaryItems.filter { seen.insert($0).inserted }
        result.hiddenItems = hiddenItems.filter { (0...1).contains($0.originPage) && seen.insert($0.id).inserted }
        for id in SFDockItemID.allCases where !seen.contains(id) {
            if Self().secondaryItems.contains(id) { result.secondaryItems.append(id) }
            else { result.primaryItems.append(id) }
        }
        if result.primaryItems.isEmpty && result.secondaryItems.isEmpty {
            _ = result.move(.pen, to: 0)
        }
        return result
    }

    func items(_ section: Int) -> [SFDockItemID] {
        switch section {
        case 0: return primaryItems
        case 1: return secondaryItems
        default: return hiddenItems.map(\.id)
        }
    }

    @discardableResult
    mutating func move(_ id: SFDockItemID, to section: Int, at row: Int = .max) -> Bool {
        guard (0...2).contains(section), row >= 0 else { return false }
        let hidden = hiddenItems.first { $0.id == id }
        if section == 2 && hidden == nil && primaryItems.count + secondaryItems.count <= 1 { return false }
        let origin = hidden?.originPage ?? (primaryItems.contains(id) ? 0 : 1)
        primaryItems.removeAll { $0 == id }
        secondaryItems.removeAll { $0 == id }
        hiddenItems.removeAll { $0.id == id }
        switch section {
        case 0: primaryItems.insert(id, at: min(row, primaryItems.count))
        case 1: secondaryItems.insert(id, at: min(row, secondaryItems.count))
        default: hiddenItems.insert(.init(id: id, originPage: origin), at: min(row, hiddenItems.count))
        }
        return true
    }
}

extension SFDockPreferences {
    static let layoutConfigKey = "sf.dock.layoutConfig"

    // All scenes share the same live layout. Serialize persistence off the UI thread.
    private static let layoutQueue = DispatchQueue(label: "sf.dock.layout", qos: .userInitiated)
    @MainActor private static var liveLayout: SFDockLayoutConfig?
    @MainActor private static var loadingLayout = false

    static func readLayout(defaults: UserDefaults) -> SFDockLayoutConfig {
        guard let data = defaults.data(forKey: layoutConfigKey),
              let layout = try? JSONDecoder().decode(SFDockLayoutConfig.self, from: data) else { return .init() }
        return layout.sanitized()
    }

    static func writeLayout(_ layout: SFDockLayoutConfig?, defaults: UserDefaults) {
        guard let layout else {
            defaults.removeObject(forKey: layoutConfigKey)
            return
        }
        guard let data = try? JSONEncoder().encode(layout.sanitized()) else { return }
        defaults.set(data, forKey: layoutConfigKey)
    }

    @MainActor static func layoutConfig() -> SFDockLayoutConfig {
        if let liveLayout { return liveLayout }
        if !loadingLayout {
            loadingLayout = true
            layoutQueue.async {
                let loaded = readLayout(defaults: .standard)
                DispatchQueue.main.async {
                    loadingLayout = false
                    // Never overwrite a customization made while loading.
                    guard liveLayout == nil else { return }
                    liveLayout = loaded
                    if loaded != SFDockLayoutConfig() {
                        NotificationCenter.default.post(name: .sfDockLayoutDidChange, object: nil)
                    }
                }
            }
        }
        return .init()
    }

    @MainActor static func saveLayoutConfig(_ layout: SFDockLayoutConfig?) {
        let next = layout?.sanitized()
        liveLayout = next ?? .init()
        layoutQueue.async { writeLayout(next, defaults: .standard) }
        NotificationCenter.default.post(name: .sfDockLayoutDidChange, object: nil)
    }

    @MainActor static func resetLayoutConfig() { saveLayoutConfig(nil) }
}
