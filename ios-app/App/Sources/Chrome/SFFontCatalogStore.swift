import UIKit
import CoreText
import CryptoKit

extension Notification.Name {
    static let sfFontCatalogDidChange = Notification.Name("sf.fontCatalog.didChange")
    static let sfFontAvailabilityChanged = Notification.Name("sf.fontCatalog.availability")
}

enum SFFontDownloadState: Equatable {
    case installed, available, downloading(Double), failed(String)
}

struct SFFontDescriptorItem: Identifiable {
    enum Source { case builtin, appleDownloadable, openSourceURL(URL) }
    let displayName: String
    let postScriptName: String
    let source: Source
    var id: String { postScriptName }
    var sampleText: String { "思考与证明  x² + y²" }
    var removable: Bool {
        if case .openSourceURL = source { return true }
        return false
    }

    init(_ name: String, _ ps: String, _ source: Source = .appleDownloadable) {
        displayName = name
        postScriptName = ps
        self.source = source
    }
}

@MainActor
final class SFFontCatalogStore {
    typealias Item = SFFontDescriptorItem
    static let shared = SFFontCatalogStore()
    static let fallback = "PingFangSC-Regular"
    private static let google = "https://raw.githubusercontent.com/google/fonts/d50d12f162efc7bde4ce60f64b03949c56c9f317/ofl/"
    static let groups: [[Item]] = [
        [Item("苹方", fallback, .builtin), Item("系统等宽", "SFMono-Regular", .builtin)],
        [Item("楷体", "STKaitiSC-Regular"), Item("手札体", "HannotateSC-W5"),
         Item("翩翩体", "HanziPenSC-W3"), Item("宋体", "STSongti-SC-Regular"), Item("圆体", "STYuanti-SC-Regular")],
        [Item("霞鹜文楷 Lite", "LXGWWenKaiLite-Regular", .openSourceURL(URL(string: "https://github.com/lxgw/LxgwWenKai-Lite/releases/download/v1.530/LXGWWenKaiLite-Regular.ttf")!)),
         Item("Patrick Hand", "PatrickHand-Regular", .openSourceURL(URL(string: google + "patrickhand/PatrickHand-Regular.ttf")!)),
         Item("Caveat", "Caveat-Regular", .openSourceURL(URL(string: google + "caveat/Caveat%5Bwght%5D.ttf")!)),
         Item("JetBrains Mono", "JetBrainsMono-Regular", .openSourceURL(URL(string: google + "jetbrainsmono/JetBrainsMono%5Bwght%5D.ttf")!))]
    ]
    private let defaults: UserDefaults
    private let key = "sf.textCard.defaultFontName.v1"
    private let folder: URL
    private let io = DispatchQueue(label: "sf.fonts.io", qos: .utility)
    private var states = [String: SFFontDownloadState]()
    private var sizes = [String: Int]()
    private var jobs = [String: Job]()
    private(set) var removalError: String?
    var bytes: Int { sizes.values.reduce(0, +) }
    var ready: [Item] { Self.groups.flatMap { $0 }.filter { state($0) == .installed } }
    var defaultFontPostScriptName: String {
        get { defaults.string(forKey: key) ?? Self.fallback }
        set { defaults.set(newValue, forKey: key); notify() }
    }

    private final class Job: @unchecked Sendable {
        let progress = Progress(totalUnitCount: 100)
        var task: URLSessionDownloadTask?
        var observation: NSKeyValueObservation?
    }

    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        folder = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SampiFolioFonts", isDirectory: true)
        for item in Self.groups[2] {
            let file = path(item)
            io.async {
                guard FileManager.default.fileExists(atPath: file.path) else { return }
                let count = Self.register(file, item.id)
                DispatchQueue.main.async {
                    self.sizes[item.id] = count
                    if count == nil { self.states[item.id] = .failed("本地字体不可用，请重新下载") }
                    self.notify(true)
                }
            }
        }
    }

    nonisolated static func resolveFont(postScriptName: String?, size: CGFloat) -> UIFont {
        guard let name = postScriptName else { return .systemFont(ofSize: size) }
        if name == "SFMono-Regular" { return .monospacedSystemFont(ofSize: size, weight: .regular) }
        return UIFont(name: name, size: size) ?? UIFont(name: "PingFangSC-Regular", size: size) ?? .systemFont(ofSize: size)
    }

    func state(_ item: Item) -> SFFontDownloadState {
        if let state = states[item.id] { return state }
        if case .builtin = item.source { return .installed }
        if item.removable { return sizes[item.id] == nil ? .available : .installed }
        return UIFont(name: item.id, size: 16) != nil ? .installed : .available
    }

    private func notify(_ availability: Bool = false) {
        NotificationCenter.default.post(name: .sfFontCatalogDidChange, object: self)
        if availability { NotificationCenter.default.post(name: .sfFontAvailabilityChanged, object: self) }
    }

    private func path(_ item: Item) -> URL { folder.appendingPathComponent(item.id + ".ttf") }

    nonisolated static func valid(_ data: Data) -> Bool {
        data.count >= 12 && data.count <= 20 * 1024 * 1024 &&
            ([Data([0, 1, 0, 0]), Data("OTTO".utf8)].contains(Data(data.prefix(4))))
    }

    private nonisolated static func verified(_ data: Data, _ id: String) -> Bool {
        let expected = [
            "LXGWWenKaiLite-Regular": "F799A538A3355877E597A0AE04050E897932C9AE7689EB9227C2953C5DD549EA",
            "PatrickHand-Regular": "0F173B3E6CB6D1AF25BABF7F0057C5AC4EE11F9992B0469BB817E967EF4AD0FC",
            "Caveat-Regular": "0BDB6B660482D31531B3945849FBA5916B3EF8695DA7024A9E6B9EE3C4157988",
            "JetBrainsMono-Regular": "48715A42EC242C21E9F02692891E147D022299A52E48D5E413E1A942193FFEDA"
        ]
        guard valid(data), let hash = expected[id] else { return false }
        return SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined() == hash
    }

    private nonisolated static func register(_ file: URL, _ id: String) -> Int? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), verified(data, id),
              let provider = CGDataProvider(data: data as CFData), let font = CGFont(provider),
              font.postScriptName as String? == id,
              CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) else { return nil }
        return data.count
    }

    func cancel(_ item: Item) {
        guard let job = jobs.removeValue(forKey: item.id) else { return }
        job.progress.cancel()
        job.task?.cancel()
        job.observation = nil
        job.task = nil
        states[item.id] = nil
        notify()
    }

    private func update(_ item: Item, _ job: Job, _ value: Double) {
        guard jobs[item.id] === job else { return }
        let next = SFFontDownloadState.downloading(min(1, max(0, value)))
        if states[item.id] != next { states[item.id] = next; notify() }
    }

    private func finish(_ item: Item, _ job: Job, _ success: Bool) {
        guard jobs[item.id] === job else { return }
        job.observation = nil
        job.task = nil
        jobs[item.id] = nil
        states[item.id] = success ? nil : .failed("下载失败，请检查网络或系统字体支持后重试")
        notify(success)
    }

    func download(_ item: Item) {
        guard state(item) != .installed, jobs[item.id] == nil else { return }
        let job = Job()
        jobs[item.id] = job
        update(item, job, 0)
        switch item.source {
        case .builtin: finish(item, job, true)
        case .appleDownloadable:
            let descriptor = CTFontDescriptorCreateWithNameAndSize(item.id as CFString, 16)
            let started = CTFontDescriptorMatchFontDescriptorsWithProgressHandler([descriptor] as CFArray, nil) { state, info in
                if job.progress.isCancelled { return false }
                let percent = ((info as NSDictionary)[kCTFontDescriptorMatchingPercentage] as? NSNumber)?.doubleValue ?? 0
                DispatchQueue.main.async {
                    switch state {
                    case .downloading: self.update(item, job, percent / 100)
                    case .didFinishDownloading: self.update(item, job, 1)
                    case .didFinish, .didFailWithError:
                        self.finish(item, job, UIFont(name: item.id, size: 16) != nil)
                    default: break
                    }
                }
                return true
            }
            if !started { finish(item, job, false) }
        case .openSourceURL(let url):
            let file = path(item)
            let task: URLSessionDownloadTask = URLSession.shared.downloadTask(with: url) { [io, folder] temp, response, error in
                let count: Int? = io.sync {
                    guard error == nil, let temp, !job.progress.isCancelled,
                          let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https",
                          let size = try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 20 * 1024 * 1024,
                          let data = try? Data(contentsOf: temp), Self.verified(data, item.id) else { return nil }
                    do {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try data.write(to: file, options: .atomic)
                        guard !job.progress.isCancelled, let n = Self.register(file, item.id) else {
                            try? FileManager.default.removeItem(at: file)
                            return nil
                        }
                        return n
                    } catch { return nil }
                }
                DispatchQueue.main.async {
                    if let count { self.sizes[item.id] = count }
                    self.finish(item, job, count != nil)
                }
            }
            job.task = task
            job.observation = task.progress.observe(\.fractionCompleted) { [weak job] progress, _ in
                guard let job else { return }
                if progress.completedUnitCount > 20 * 1024 * 1024 {
                    DispatchQueue.main.async { job.task?.cancel() }
                    return
                }
                let fraction = floor(progress.fractionCompleted * 100) / 100
                DispatchQueue.main.async { self.update(item, job, fraction) }
            }
            task.resume()
        }
    }

    func remove(_ item: Item, completion: (() -> Void)? = nil) {
        guard item.removable, jobs[item.id] == nil else { return }
        let file = path(item)
        let registered = sizes[item.id] != nil
        io.async {
            let fm = FileManager.default
            var removed = !fm.fileExists(atPath: file.path)
            if !removed && (!registered || CTFontManagerUnregisterFontsForURL(file as CFURL, .process, nil)) {
                do { try fm.removeItem(at: file); removed = true }
                catch { _ = Self.register(file, item.id) }
            }
            DispatchQueue.main.async { [removed] in
                self.removalError = removed ? nil : "未能删除" + item.displayName + "，请稍后重试"
                if removed {
                    self.sizes[item.id] = nil
                    self.states[item.id] = nil
                    if self.defaultFontPostScriptName == item.id { self.defaultFontPostScriptName = Self.fallback }
                    self.notify(true)
                } else {
                    self.notify()
                }
                completion?()
            }
        }
    }
}
