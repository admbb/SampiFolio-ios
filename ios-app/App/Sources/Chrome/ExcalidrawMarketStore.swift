import CryptoKit
import UIKit

/// Excalidraw official library catalog, safe `.excalidrawlib` v1/v2 parser,
/// atomic local installation store, and cancellable memory/disk image cache.
final class ExcalidrawMarketStore {
    // MARK: - Limits

    static let maxFileBytes = 15 * 1024 * 1024
    static let maxLibraryItems = 1000
    static let maxElementsPerItem = 2000
    static let maxCatalogBytes = 8 * 1024 * 1024
    static let maxPreviewBytes = 6 * 1024 * 1024

    // MARK: - Errors

    enum LibraryError: LocalizedError {
        case fileTooLarge(maxMB: Int)
        case invalidJSON
        case unsupportedFormat
        case tooManyItems(max: Int)
        case tooManyElements(itemName: String, max: Int)
        case emptyLibrary
        case fileUnreadable
        case badResponse
        case badURL
        case cancelled

        var errorDescription: String? {
            switch self {
            case .fileTooLarge(let maxMB):
                return "文件过大（超过 \(maxMB) MB 上限）。"
            case .invalidJSON:
                return "文件内容不是有效的 JSON 格式。"
            case .unsupportedFormat:
                return "不支持的元件库格式（需要 Excalidraw libraryItems 或 legacy library）。"
            case .tooManyItems(let max):
                return "元件数量超过上限（最多 \(max) 项）。"
            case .tooManyElements(let itemName, let max):
                return "元件「\(itemName)」的图形元素超过上限（最多 \(max) 个）。"
            case .emptyLibrary:
                return "元件库中没有可用的非空元件。"
            case .fileUnreadable:
                return "无法读取所选文件，请确认文件已下载到本地。"
            case .badResponse:
                return "服务器返回异常或文件超过大小限制。"
            case .badURL:
                return "无效的元件库地址。"
            case .cancelled:
                return "已取消安装。"
            }
        }
    }

    // MARK: - Catalog & Installed Models

    struct OfficialLibrary: Codable, Equatable, Hashable {
        let name: String
        let description: String
        let source: String
        let preview: String
        let updated: String?

        var stableID: String {
            ExcalidrawMarketStore.officialID(forSource: source, fallbackName: name)
        }

        init(name: String, description: String, source: String, preview: String, updated: String? = nil) {
            self.name = name
            self.description = description
            self.source = source
            self.preview = preview
            self.updated = updated
        }

        enum CodingKeys: String, CodingKey {
            case name, description, source, preview, updated
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = (try? c.decode(String.self, forKey: .name)) ?? ""
            description = (try? c.decode(String.self, forKey: .description)) ?? ""
            source = (try? c.decode(String.self, forKey: .source)) ?? ""
            preview = (try? c.decode(String.self, forKey: .preview)) ?? ""
            updated = try? c.decodeIfPresent(String.self, forKey: .updated)
        }
    }

    struct InstalledLibrary: Codable, Equatable, Hashable {
        let id: String
        let name: String
        let fileName: String
        let installedAt: Date
        let source: String?
        let origin: String?
        let itemCount: Int?

        init(
            id: String,
            name: String,
            fileName: String,
            installedAt: Date,
            source: String? = nil,
            origin: String? = nil,
            itemCount: Int? = nil
        ) {
            self.id = id
            self.name = name
            self.fileName = fileName
            self.installedAt = installedAt
            self.source = source
            self.origin = origin
            self.itemCount = itemCount
        }
    }

    // MARK: - Parsed Library Models (v1 & v2)

    struct ParsedElement: Codable, Equatable, Hashable {
        struct Roundness: Codable, Equatable, Hashable {
            let type: Int?
            let value: CGFloat?
        }

        let type: String
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat
        let points: [[CGFloat]]?
        let strokeColor: String?
        let backgroundColor: String?
        let strokeWidth: CGFloat?
        let strokeStyle: String?
        let opacity: CGFloat?
        let angle: CGFloat?
        let text: String?
        let fontSize: CGFloat?
        let roundness: Roundness?
        let isDeleted: Bool?

        init?(dictionary dict: [String: Any]) {
            guard let rawType = dict["type"] as? String else { return nil }
            let trimmedType = rawType.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedType.isEmpty else { return nil }
            if let deleted = dict["isDeleted"] as? Bool, deleted {
                return nil
            }
            self.type = trimmedType
            self.x = Self.finiteCGFloat(dict["x"]) ?? 0
            self.y = Self.finiteCGFloat(dict["y"]) ?? 0
            self.width = Self.finiteCGFloat(dict["width"]) ?? 0
            self.height = Self.finiteCGFloat(dict["height"]) ?? 0
            self.points = Self.parsePoints(dict["points"])
            self.strokeColor = dict["strokeColor"] as? String
            self.backgroundColor = dict["backgroundColor"] as? String
            self.strokeWidth = Self.finiteCGFloat(dict["strokeWidth"])
            self.strokeStyle = dict["strokeStyle"] as? String
            self.opacity = Self.finiteCGFloat(dict["opacity"])
            self.angle = Self.finiteCGFloat(dict["angle"])
            self.text = dict["text"] as? String
            self.fontSize = Self.finiteCGFloat(dict["fontSize"])
            if let rDict = dict["roundness"] as? [String: Any] {
                let rType = (rDict["type"] as? NSNumber)?.intValue
                let rVal = Self.finiteCGFloat(rDict["value"])
                self.roundness = Roundness(type: rType, value: rVal)
            } else {
                self.roundness = nil
            }
            self.isDeleted = false
        }

        private static func finiteCGFloat(_ value: Any?) -> CGFloat? {
            if let number = value as? NSNumber {
                let d = number.doubleValue
                return d.isFinite ? CGFloat(d) : nil
            }
            if let str = value as? String, let d = Double(str), d.isFinite {
                return CGFloat(d)
            }
            return nil
        }

        private static func parsePoints(_ value: Any?) -> [[CGFloat]]? {
            guard let rawArray = value as? [Any] else { return nil }
            var result: [[CGFloat]] = []
            result.reserveCapacity(rawArray.count)
            for entry in rawArray {
                guard let pair = entry as? [Any], pair.count >= 2,
                      let px = finiteCGFloat(pair[0]),
                      let py = finiteCGFloat(pair[1]) else {
                    continue
                }
                result.append([px, py])
            }
            return result.isEmpty ? nil : result
        }
    }

    struct ParsedLibraryItem: Equatable, Hashable {
        let id: String
        let name: String
        let elements: [ParsedElement]
        /// Canonical single-item v2 Excalidraw JSON payload preserving original vector metadata.
        let rawJSONData: Data

        static func == (lhs: ParsedLibraryItem, rhs: ParsedLibraryItem) -> Bool {
            lhs.id == rhs.id && lhs.name == rhs.name && lhs.elements == rhs.elements
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
            hasher.combine(name)
            hasher.combine(elements.count)
        }
    }

    struct ParsedLibrary {
        let version: Int
        let items: [ParsedLibraryItem]
        let normalizedData: Data
    }

    // MARK: - Paths & Caches

    private static let catalogFile = "catalog.json"
    private static let installedFile = "installed.json"
    private static let stateQueue = DispatchQueue(label: "com.sampifolio.excalidraw.store", attributes: .concurrent)

    private static let imageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 180
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    static var baseDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("SampiFolioExcalidrawLibs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var previewCacheDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("SampiFolioExcalidrawPreviews", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - URLs & Stable IDs

    static func sha256Hex(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func officialID(forSource source: String, fallbackName: String) -> String {
        let seed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = seed.isEmpty ? fallbackName.lowercased() : seed
        return "official-\(sha256Hex(key).prefix(20))"
    }

    private static func importedID(forName name: String) -> String {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = normalized.isEmpty ? UUID().uuidString : normalized
        return "local-\(sha256Hex(key).prefix(20))"
    }

    static func catalogURL(useMirror: Bool) -> URL {
        if useMirror {
            return URL(string: "https://cdn.jsdelivr.net/gh/excalidraw/excalidraw-libraries@main/libraries.json")!
        }
        return URL(string: "https://libraries.excalidraw.com/libraries.json")!
    }

    static func downloadURL(for source: String, useMirror: Bool) -> URL? {
        guard !source.isEmpty, !source.contains(".."), !source.hasPrefix("/") else { return nil }
        let base = useMirror
            ? "https://cdn.jsdelivr.net/gh/excalidraw/excalidraw-libraries@main/libraries/"
            : "https://libraries.excalidraw.com/libraries/"
        if let direct = URL(string: base + source) { return direct }
        guard let encoded = source.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: base + encoded)
    }

    static func previewURL(for preview: String, useMirror: Bool) -> URL? {
        guard !preview.contains(".."), !preview.isEmpty else { return nil }
        if preview.hasPrefix("https://") {
            return URL(string: preview) ?? preview.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URL.init(string:))
        }
        let base = useMirror
            ? "https://cdn.jsdelivr.net/gh/excalidraw/excalidraw-libraries@main/libraries/"
            : "https://libraries.excalidraw.com/libraries/"
        if let direct = URL(string: base + preview) { return direct }
        guard let encoded = preview.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: base + encoded)
    }

    // MARK: - Safe Library Parsing (v2 `libraryItems` & legacy v1 `library`)

    static func parseLibrary(data: Data, defaultName: String? = nil) throws -> ParsedLibrary {
        guard !data.isEmpty else { throw LibraryError.emptyLibrary }
        guard data.count <= maxFileBytes else {
            throw LibraryError.fileTooLarge(maxMB: maxFileBytes / (1024 * 1024))
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LibraryError.invalidJSON
        }

        let fallbackPrefix = (defaultName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "导入元件"
        var parsedItems: [ParsedLibraryItem] = []
        var canonicalRawItems: [[String: Any]] = []
        var seenIDs = Set<String>()
        let version: Int

        if let rawItems = root["libraryItems"] as? [Any] {
            version = 2
            guard rawItems.count <= maxLibraryItems else {
                throw LibraryError.tooManyItems(max: maxLibraryItems)
            }
            for (idx, entry) in rawItems.enumerated() {
                guard let itemDict = entry as? [String: Any] else { continue }
                guard let rawElements = itemDict["elements"] as? [Any] else { continue }
                let rawName = (itemDict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let name = rawName.isEmpty ? "\(fallbackPrefix) \(idx + 1)" : rawName
                guard rawElements.count <= maxElementsPerItem else {
                    throw LibraryError.tooManyElements(itemName: name, max: maxElementsPerItem)
                }

                let elementDicts = rawElements.compactMap { $0 as? [String: Any] }
                let elements = elementDicts.compactMap(ParsedElement.init(dictionary:))
                guard !elements.isEmpty else { continue }

                var rawItemID = (itemDict["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if rawItemID.isEmpty {
                    let seedData = (try? JSONSerialization.data(withJSONObject: elementDicts, options: [.sortedKeys])) ?? Data(name.utf8)
                    rawItemID = "item-\(sha256Hex(data: seedData).prefix(16))"
                }
                guard seenIDs.insert(rawItemID).inserted else { continue }

                var normalizedItemDict = itemDict
                normalizedItemDict["id"] = rawItemID
                normalizedItemDict["name"] = name
                if normalizedItemDict["status"] == nil {
                    normalizedItemDict["status"] = "published"
                }

                let payload: [String: Any] = [
                    "type": "excalidrawlib",
                    "version": 2,
                    "libraryItems": [normalizedItemDict]
                ]
                let rawJSON = (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data()
                parsedItems.append(ParsedLibraryItem(id: rawItemID, name: name, elements: elements, rawJSONData: rawJSON))
                canonicalRawItems.append(normalizedItemDict)
            }
        } else if let legacyItems = root["library"] as? [Any] {
            version = 1
            guard legacyItems.count <= maxLibraryItems else {
                throw LibraryError.tooManyItems(max: maxLibraryItems)
            }
            for (idx, entry) in legacyItems.enumerated() {
                guard let rawElements = entry as? [Any] else { continue }
                let name = "\(fallbackPrefix) \(idx + 1)"
                guard rawElements.count <= maxElementsPerItem else {
                    throw LibraryError.tooManyElements(itemName: name, max: maxElementsPerItem)
                }

                let elementDicts = rawElements.compactMap { $0 as? [String: Any] }
                let elements = elementDicts.compactMap(ParsedElement.init(dictionary:))
                guard !elements.isEmpty else { continue }

                let seedData = (try? JSONSerialization.data(withJSONObject: elementDicts, options: [.sortedKeys])) ?? Data(name.utf8)
                let itemID = "legacy-\(sha256Hex(data: seedData).prefix(16))"
                guard seenIDs.insert(itemID).inserted else { continue }

                let normalizedItemDict: [String: Any] = [
                    "id": itemID,
                    "status": "published",
                    "name": name,
                    "elements": elementDicts
                ]
                let payload: [String: Any] = [
                    "type": "excalidrawlib",
                    "version": 2,
                    "libraryItems": [normalizedItemDict]
                ]
                let rawJSON = (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data()
                parsedItems.append(ParsedLibraryItem(id: itemID, name: name, elements: elements, rawJSONData: rawJSON))
                canonicalRawItems.append(normalizedItemDict)
            }
        } else {
            throw LibraryError.unsupportedFormat
        }

        guard !parsedItems.isEmpty else {
            throw LibraryError.emptyLibrary
        }

        let canonicalRoot: [String: Any] = [
            "type": "excalidrawlib",
            "version": 2,
            "libraryItems": canonicalRawItems
        ]
        let normalizedData = (try? JSONSerialization.data(withJSONObject: canonicalRoot, options: [])) ?? data
        return ParsedLibrary(version: version, items: parsedItems, normalizedData: normalizedData)
    }

    static func loadBundledMathLibrary() -> [ParsedLibraryItem] {
        let url = Bundle.main.url(forResource: "math", withExtension: "excalidrawlib", subdirectory: "excalidraw_libs")
            ?? Bundle.main.url(forResource: "math", withExtension: "excalidrawlib")
        guard let fileURL = url,
              let data = try? Data(contentsOf: fileURL),
              let parsed = try? parseLibrary(data: data, defaultName: "数学元件") else {
            return []
        }
        return parsed.items
    }

    static func loadItems(for installed: InstalledLibrary) throws -> [ParsedLibraryItem] {
        guard let data = data(for: installed) else {
            throw LibraryError.fileUnreadable
        }
        return try parseLibrary(data: data, defaultName: installed.name).items
    }

    // MARK: - Catalog Caching & Fetch

    static func cachedCatalogInfo() -> (items: [OfficialLibrary], updatedAt: Date?) {
        let url = baseDir.appendingPathComponent(catalogFile)
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([OfficialLibrary].self, from: data) else {
            return ([], nil)
        }
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return (items, date)
    }

    static func cachedCatalog() -> [OfficialLibrary] {
        cachedCatalogInfo().items
    }

    static func fetchCatalog(useMirror: Bool) async throws -> [OfficialLibrary] {
        var req = URLRequest(url: catalogURL(useMirror: useMirror))
        req.timeoutInterval = 20
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              data.count <= maxCatalogBytes else {
            throw LibraryError.badResponse
        }
        let items = try JSONDecoder().decode([OfficialLibrary].self, from: data)
        try data.write(to: baseDir.appendingPathComponent(catalogFile), options: .atomic)
        return items
    }

    // MARK: - Installed Persistence (Atomic + Upsert)

    static func loadInstalled() -> [InstalledLibrary] {
        stateQueue.sync {
            let url = baseDir.appendingPathComponent(installedFile)
            guard let data = try? Data(contentsOf: url),
                  let list = try? JSONDecoder().decode([InstalledLibrary].self, from: data) else {
                return []
            }
            return list
        }
    }

    private static func saveInstalledLocked(_ list: [InstalledLibrary]) throws {
        let data = try JSONEncoder().encode(list)
        try data.write(to: baseDir.appendingPathComponent(installedFile), options: .atomic)
    }

    static func matchedInstalled(for official: OfficialLibrary, in list: [InstalledLibrary]) -> InstalledLibrary? {
        let stable = official.stableID
        if let exact = list.first(where: { $0.id == stable }) {
            return exact
        }
        if !official.source.isEmpty, let bySource = list.first(where: { $0.source == official.source }) {
            return bySource
        }
        return list.first(where: { $0.name == official.name && $0.origin != "imported" })
    }

    private static func upsertInstalled(
        id: String,
        name: String,
        normalizedData: Data,
        source: String?,
        origin: String,
        itemCount: Int
    ) throws -> InstalledLibrary {
        let fileName = "\(id).excalidrawlib"
        let destination = baseDir.appendingPathComponent(fileName)
        try normalizedData.write(to: destination, options: .atomic)

        return try stateQueue.sync(flags: .barrier) {
            let url = baseDir.appendingPathComponent(installedFile)
            var list: [InstalledLibrary] = []
            if let existingData = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([InstalledLibrary].self, from: existingData) {
                list = decoded
            }

            let oldEntries = list.filter {
                $0.id == id
                    || (source != nil && !$0.source.isNilOrEmpty && $0.source == source)
                    || ($0.name == name && $0.origin == origin)
                    || (origin == "official" && $0.origin == nil && $0.name == name)
            }
            for old in oldEntries where old.fileName != fileName {
                try? FileManager.default.removeItem(at: baseDir.appendingPathComponent(old.fileName))
            }
            let removeIDs = Set(oldEntries.map(\.id))
            list.removeAll { removeIDs.contains($0.id) }

            let entry = InstalledLibrary(
                id: id,
                name: name,
                fileName: fileName,
                installedAt: Date(),
                source: source,
                origin: origin,
                itemCount: itemCount
            )
            list.insert(entry, at: 0)
            try saveInstalledLocked(list)
            return entry
        }
    }

    // MARK: - Local Import

    static func importLocalFile(from url: URL) throws -> InstalledLibrary {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size > maxFileBytes {
            throw LibraryError.fileTooLarge(maxMB: maxFileBytes / (1024 * 1024))
        }

        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw LibraryError.fileUnreadable
        }

        let rawName = url.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = rawName.isEmpty ? "导入元件库" : rawName
        let parsed = try parseLibrary(data: data, defaultName: displayName)
        let id = importedID(forName: displayName)

        return try upsertInstalled(
            id: id,
            name: displayName,
            normalizedData: parsed.normalizedData,
            source: nil,
            origin: "imported",
            itemCount: parsed.items.count
        )
    }

    // MARK: - Official Install (Backwards-compatible + Cancellable Progress)

    static func install(_ lib: OfficialLibrary, useMirror: Bool) async throws -> InstalledLibrary {
        try await install(lib, useMirror: useMirror, onProgress: nil)
    }

    static func install(
        _ lib: OfficialLibrary,
        useMirror: Bool,
        onProgress: (@Sendable (Double?) -> Void)?
    ) async throws -> InstalledLibrary {
        guard let url = downloadURL(for: lib.source, useMirror: useMirror) else {
            throw LibraryError.badURL
        }
        try Task.checkCancellation()

        let data = try await downloadData(from: url, maxBytes: maxFileBytes, onProgress: onProgress)
        try Task.checkCancellation()

        let parsed = try parseLibrary(data: data, defaultName: lib.name)
        return try upsertInstalled(
            id: lib.stableID,
            name: lib.name,
            normalizedData: parsed.normalizedData,
            source: lib.source,
            origin: "official",
            itemCount: parsed.items.count
        )
    }

    private final class ProgressDownloadBox: NSObject, URLSessionDownloadDelegate {
        private let maxBytes: Int
        private let onProgress: (@Sendable (Double?) -> Void)?
        private var continuation: CheckedContinuation<Data, Error>?
        private var session: URLSession?
        private var task: URLSessionDownloadTask?
        private var didFinish = false
        private let lock = NSLock()

        init(maxBytes: Int, onProgress: (@Sendable (Double?) -> Void)?) {
            self.maxBytes = maxBytes
            self.onProgress = onProgress
        }

        func start(url: URL) async throws -> Data {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    lock.lock()
                    guard !didFinish else {
                        lock.unlock()
                        cont.resume(throwing: LibraryError.cancelled)
                        return
                    }
                    self.continuation = cont
                    let config = URLSessionConfiguration.ephemeral
                    config.timeoutIntervalForRequest = 30
                    config.timeoutIntervalForResource = 60
                    let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 30
                    let task = session.downloadTask(with: req)
                    self.session = session
                    self.task = task
                    lock.unlock()
                    onProgress?(nil)
                    task.resume()
                }
            } onCancel: {
                self.cancel()
            }
        }

        func cancel() {
            lock.lock()
            let taskToCancel = task
            let sessionToFinish = session
            lock.unlock()
            taskToCancel?.cancel()
            sessionToFinish?.invalidateAndCancel()
            complete(with: .failure(LibraryError.cancelled))
        }

        private func complete(with result: Result<Data, Error>) {
            lock.lock()
            guard !didFinish else {
                lock.unlock()
                return
            }
            didFinish = true
            let cont = continuation
            let sess = session
            continuation = nil
            session = nil
            task = nil
            lock.unlock()
            sess?.finishTasksAndInvalidate()
            cont?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            if totalBytesWritten > Int64(maxBytes) {
                downloadTask.cancel()
                complete(with: .failure(LibraryError.fileTooLarge(maxMB: maxBytes / (1024 * 1024))))
                return
            }
            if totalBytesExpectedToWrite > 0 {
                if totalBytesExpectedToWrite > Int64(maxBytes) {
                    downloadTask.cancel()
                    complete(with: .failure(LibraryError.fileTooLarge(maxMB: maxBytes / (1024 * 1024))))
                    return
                }
                let ratio = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
                onProgress?(ratio)
            } else {
                onProgress?(nil)
            }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            guard let http = downloadTask.response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                complete(with: .failure(LibraryError.badResponse))
                return
            }
            do {
                if let size = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   size > maxBytes {
                    complete(with: .failure(LibraryError.fileTooLarge(maxMB: maxBytes / (1024 * 1024))))
                    return
                }
                let data = try Data(contentsOf: location)
                guard !data.isEmpty else {
                    complete(with: .failure(LibraryError.emptyLibrary))
                    return
                }
                guard data.count <= maxBytes else {
                    complete(with: .failure(LibraryError.fileTooLarge(maxMB: maxBytes / (1024 * 1024))))
                    return
                }
                onProgress?(1.0)
                complete(with: .success(data))
            } catch {
                complete(with: .failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error else { return }
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
                complete(with: .failure(LibraryError.cancelled))
            } else {
                complete(with: .failure(error))
            }
        }
    }

    private static func downloadData(
        from url: URL,
        maxBytes: Int,
        onProgress: (@Sendable (Double?) -> Void)?
    ) async throws -> Data {
        let box = ProgressDownloadBox(maxBytes: maxBytes, onProgress: onProgress)
        return try await box.start(url: url)
    }

    // MARK: - Uninstall & Data Read

    static func uninstall(id: String) {
        stateQueue.sync(flags: .barrier) {
            let url = baseDir.appendingPathComponent(installedFile)
            guard let data = try? Data(contentsOf: url),
                  var list = try? JSONDecoder().decode([InstalledLibrary].self, from: data),
                  let idx = list.firstIndex(where: { $0.id == id }) else {
                return
            }
            let fileURL = baseDir.appendingPathComponent(list[idx].fileName)
            try? FileManager.default.removeItem(at: fileURL)
            list.remove(at: idx)
            try? saveInstalledLocked(list)
        }
    }

    static func data(for installed: InstalledLibrary) -> Data? {
        try? Data(contentsOf: baseDir.appendingPathComponent(installed.fileName))
    }

    // MARK: - Async Cancellable Thumbnail Loader (Memory NSCache + Disk Cache)

    static func cachedImage(for url: URL) -> UIImage? {
        let key = sha256Hex(url.absoluteString) as NSString
        return imageCache.object(forKey: key)
    }

    static func loadImage(from url: URL) async -> UIImage? {
        let keyString = sha256Hex(url.absoluteString)
        let cacheKey = keyString as NSString

        if let mem = imageCache.object(forKey: cacheKey) {
            return mem
        }
        guard !Task.isCancelled else { return nil }

        let diskURL = previewCacheDir.appendingPathComponent(keyString)
        if let diskImage = await decodeImageFromDisk(url: diskURL) {
            guard !Task.isCancelled else { return nil }
            imageCache.setObject(diskImage, forKey: cacheKey, cost: estimatedCost(of: diskImage))
            return diskImage
        }
        guard !Task.isCancelled else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.cachePolicy = .returnCacheDataElseLoad
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              !Task.isCancelled,
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              !data.isEmpty, data.count <= maxPreviewBytes else {
            return nil
        }

        guard let decoded = await decodeImage(data: data) else { return nil }
        guard !Task.isCancelled else { return nil }

        imageCache.setObject(decoded, forKey: cacheKey, cost: estimatedCost(of: decoded))
        Task.detached(priority: .utility) {
            try? data.write(to: diskURL, options: .atomic)
        }
        return decoded
    }

    private static func decodeImageFromDisk(url: URL) async -> UIImage? {
        await Task.detached(priority: .utility) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
            guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
            return image.preparingForDisplay() ?? image
        }.value
    }

    private static func decodeImage(data: Data) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
            return image.preparingForDisplay() ?? image
        }.value
    }

    private static func estimatedCost(of image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        return cg.bytesPerRow * cg.height
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool {
        guard let value = self else { return true }
        return value.isEmpty
    }
}
