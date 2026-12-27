import Foundation
import CryptoKit

/// Manages on-demand download, resumable Range transfer, streaming SHA-256 verification,
/// atomic installation, local folder import, backup exclusion, and deletion of local ONNX
/// formula recognition models (`PP-FormulaNet_plus-M` / `Pix2Text-MFR-1.5-Cache`) in `Application Support`.
///
/// Strictly zero bundled weights: nothing under this store is packaged in `.ipa`.
public final class FormulaModelStore: NSObject {
    public static let shared = FormulaModelStore(modelID: .ppFormulaNetPlusM)
    public static let pix2textShared = FormulaModelStore(modelID: .pix2textMFR15)
    public static let paddleVlShared = FormulaModelStore(modelID: .paddleOCRVL09B)

    public static func shared(for modelID: FormulaModelID) -> FormulaModelStore {
        switch modelID {
        case .ppFormulaNetPlusM: return .shared
        case .pix2textMFR15: return .pix2textShared
        case .paddleOCRVL09B: return .paddleVlShared
        }
    }

    public let modelID: FormulaModelID

    /// Posted or invoked before deleting/replacing files so any live `ORTSession` is torn down first.
    public var onWillModifyInstalledModel: (() -> Void)?

    private let fileManager = FileManager.default
    private let workQueue: DispatchQueue
    private let workQueueKey = DispatchSpecificKey<Void>()
    private let stateLock = NSLock()

    private var activeDownloader: ResumableFileDownloader?
    private var isOperationActive = false
    private var downloadCancelled = false
    private var downloadPaused = false

    public var isDownloading: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isOperationActive || activeDownloader != nil
    }

    // MARK: - Paths (Application Support, Excluded from iCloud Backup)

    public var modelsRootURL: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("SampiFolioModels", isDirectory: true)
    }

    public var modelDirectoryURL: URL {
        modelsRootURL.appendingPathComponent(modelID.rawValue, isDirectory: true)
    }

    public var activeDirectoryURL: URL {
        modelDirectoryURL.appendingPathComponent("active", isDirectory: true)
    }

    private var stagingRootURL: URL {
        modelDirectoryURL.appendingPathComponent("staging", isDirectory: true)
    }

    private var downloadsDirectoryURL: URL {
        modelDirectoryURL.appendingPathComponent("downloads", isDirectory: true)
    }

    private var metadataURL: URL {
        activeDirectoryURL.appendingPathComponent("metadata.json")
    }

    public var installedONNXURL: URL? {
        guard let meta = readMetadata() else { return nil }
        let url = activeDirectoryURL.appendingPathComponent(meta.onnxFileName)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    public var installedDecoderURL: URL? {
        guard let meta = readMetadata(), let name = meta.decoderFileName else { return nil }
        let url = activeDirectoryURL.appendingPathComponent(name)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    public var installedTokenizerURL: URL? {
        guard let meta = readMetadata() else { return nil }
        let url = activeDirectoryURL.appendingPathComponent(meta.tokenizerFileName)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    public var hasInstalledFiles: Bool {
        let needsDecoder = modelID.decoderFile != nil
        return installedONNXURL != nil
            && installedTokenizerURL != nil
            && (!needsDecoder || installedDecoderURL != nil)
    }

    public init(modelID: FormulaModelID = .ppFormulaNetPlusM) {
        self.modelID = modelID
        self.workQueue = DispatchQueue(label: "com.sampifolio.ocr.modelstore.\(modelID.rawValue)", qos: .utility)
        self.workQueue.setSpecific(key: workQueueKey, value: ())
        super.init()
        ensureBaseDirectories()
        recoverInterruptedInstall()
    }

    // Only restore a complete, previously committed model. Never promote an unfinished staging directory.
    private func recoverInterruptedInstall() {
        guard let entries = try? fileManager.contentsOfDirectory(at: stagingRootURL,
            includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let backups = entries.filter { $0.lastPathComponent.hasPrefix("backup-") }
        if !fileManager.fileExists(atPath: activeDirectoryURL.path) {
            let recent = backups.sorted {
                ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >
                ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }
            for url in recent {
                guard let data = try? Data(contentsOf: url.appendingPathComponent("metadata.json")),
                      let meta = try? JSONDecoder().decode(FormulaModelMetadata.self, from: data),
                      meta.modelID == modelID.rawValue,
                      Self.fileSize(at: url.appendingPathComponent(meta.onnxFileName)) == meta.onnxSizeBytes,
                      Self.fileSize(at: url.appendingPathComponent(meta.tokenizerFileName)) == meta.tokenizerSizeBytes else { continue }
                if let name = meta.decoderFileName {
                    guard let size = meta.decoderSizeBytes, Self.fileSize(at: url.appendingPathComponent(name)) == size else { continue }
                } else if modelID.decoderFile != nil { continue }
                do {
                    try fileManager.moveItem(at: url, to: activeDirectoryURL)
                    break
                } catch { continue }
            }
        }
        for url in entries where UUID(uuidString: url.lastPathComponent) != nil {
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date.timeIntervalSinceNow < -86400 else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    public func readMetadata() -> FormulaModelMetadata? {
        guard let data = try? Data(contentsOf: metadataURL),
              let meta = try? JSONDecoder().decode(FormulaModelMetadata.self, from: data),
              meta.modelID == modelID.rawValue else { return nil }
        let names = [meta.onnxFileName, meta.tokenizerFileName] + (meta.decoderFileName.map { [$0] } ?? [])
        guard names.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }),
              Set(names).count == names.count else { return nil }
        let sizes = [meta.onnxSizeBytes, meta.tokenizerSizeBytes] + (meta.decoderSizeBytes.map { [$0] } ?? [])
        guard sizes.allSatisfy({ $0 > 0 && $0 <= Int64.max / 3 }) else { return nil }
        return meta
    }

    static func matchesContentRange(_ value: String?, offset: Int64, size: Int64) -> Bool {
        guard let raw = value?.trimmingCharacters(in: .whitespaces), raw.lowercased().hasPrefix("bytes "),
              offset >= 0, size > offset else { return false }
        let parts = raw.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == "*" || parts[1] == String(size) else { return false }
        return parts[0] == "\(offset)-\(size - 1)"
    }

    /// Bytes currently cached for resumable transfer.
    public func partialDownloadedBytes() -> Int64 {
        let urls = modelID.allFiles.map { downloadsDirectoryURL.appendingPathComponent("\($0.fileName).part") }
        return urls.reduce(0) { sum, url in
            sum + (Self.fileSize(at: url) ?? 0)
        }
    }

    /// Ensures directories exist and strictly marks them excluded from iCloud / iTunes backup.
    @discardableResult
    public func ensureBaseDirectories() -> Bool {
        let dirs = [modelsRootURL, modelDirectoryURL, stagingRootURL, downloadsDirectoryURL]
        for dir in dirs {
            do {
                try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
                Self.excludeFromBackup(dir)
            } catch {
                return false
            }
        }
        return true
    }

    public static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    // MARK: - Streaming SHA-256

    public static func computeStreamingSHA256(
        fileURL: URL,
        chunkSize: Int = 1024 * 1024,
        checkCancel: (() throws -> Void)? = nil,
        onProgress: ((Int64, Int64) -> Void)? = nil
    ) throws -> (sha256Hex: String, byteCount: Int64) {
        guard chunkSize > 0 else { throw FormulaModelError.installFailed("校验分块大小必须大于零") }
        let total = fileSize(at: fileURL) ?? 0
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        var processed: Int64 = 0
        var lastReportTime = CFAbsoluteTimeGetCurrent()

        while true {
            try checkCancel?()
            let chunk = try autoreleasepool { () -> Data? in
                try handle.read(upToCount: min(chunkSize, 8 * 1024 * 1024))
            }
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
            processed += Int64(data.count)
            let now = CFAbsoluteTimeGetCurrent()
            if let onProgress = onProgress, now - lastReportTime >= 0.1 {
                onProgress(processed, total)
                lastReportTime = now
            }
        }
        onProgress?(processed, total)
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (digest, processed)
    }

    /// Streams a copy from `sourceURL` to `destinationURL` while computing SHA-256 in a single pass.
    private static func copyWithStreamingSHA256(
        from sourceURL: URL,
        to destinationURL: URL,
        chunkSize: Int = 1024 * 1024,
        checkCancel: (() throws -> Void)? = nil,
        onProgress: ((Int64, Int64) -> Void)? = nil
    ) throws -> (sha256Hex: String, byteCount: Int64) {
        let total = fileSize(at: sourceURL) ?? 0
        let reader = try FileHandle(forReadingFrom: sourceURL)
        defer { try? reader.close() }

        FileManager.default.createFile(atPath: destinationURL.path, contents: nil)
        let writer = try FileHandle(forWritingTo: destinationURL)
        defer { try? writer.close() }

        var hasher = SHA256()
        var copied: Int64 = 0
        var lastReportTime = CFAbsoluteTimeGetCurrent()

        while true {
            try checkCancel?()
            let chunk = try autoreleasepool { () -> Data? in
                try reader.read(upToCount: chunkSize)
            }
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
            try writer.write(contentsOf: data)
            copied += Int64(data.count)
            let now = CFAbsoluteTimeGetCurrent()
            if let onProgress = onProgress, now - lastReportTime >= 0.1 {
                onProgress(copied, total)
                lastReportTime = now
            }
        }
        try writer.synchronize()
        onProgress?(copied, total)
        excludeFromBackup(destinationURL)
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (digest, copied)
    }

    // MARK: - Verification

    public func verifyInstalledModel(
        progress: ((FormulaDownloadProgress) -> Void)? = nil,
        completion: @escaping (Result<FormulaModelMetadata, Error>) -> Void
    ) {
        stateLock.lock()
        guard !isOperationActive else {
            stateLock.unlock()
            DispatchQueue.main.async { completion(.failure(FormulaModelError.installFailed("模型任务进行中"))) }
            return
        }
        isOperationActive = true
        downloadCancelled = false
        downloadPaused = false
        stateLock.unlock()
        workQueue.async { [self] in
            defer {
                stateLock.lock()
                isOperationActive = false
                stateLock.unlock()
            }
            guard let meta = self.readMetadata(),
                  let onnxURL = self.installedONNXURL,
                  let tokURL = self.installedTokenizerURL else {
                DispatchQueue.main.async {
                    completion(.failure(FormulaModelError.missingFilesInFolder("尚未安装模型")))
                }
                return
            }
            do {
                let onnxRes = try Self.computeStreamingSHA256(fileURL: onnxURL, checkCancel: self.checkInterrupt) { done, total in
                    DispatchQueue.main.async {
                        progress?(FormulaDownloadProgress(
                            phase: .verifying,
                            fileName: meta.onnxFileName,
                            bytesCompleted: done,
                            bytesTotal: total,
                            bytesPerSecond: 0,
                            sourceHost: nil
                        ))
                    }
                }
                if !meta.onnxSHA256.isEmpty {
                    guard onnxRes.sha256Hex == meta.onnxSHA256 else {
                        throw FormulaModelError.checksumMismatch(
                            fileName: meta.onnxFileName,
                            expected: meta.onnxSHA256,
                            actual: onnxRes.sha256Hex
                        )
                    }
                }
                if let decName = meta.decoderFileName, let expectedDecSHA = meta.decoderSHA256, !expectedDecSHA.isEmpty {
                    guard let decURL = self.installedDecoderURL else {
                        throw FormulaModelError.missingFilesInFolder("缺少解码器文件 \(decName)")
                    }
                    let decRes = try Self.computeStreamingSHA256(fileURL: decURL, checkCancel: self.checkInterrupt) { done, total in
                        DispatchQueue.main.async {
                            progress?(FormulaDownloadProgress(
                                phase: .verifying,
                                fileName: decName,
                                bytesCompleted: done,
                                bytesTotal: total,
                                bytesPerSecond: 0,
                                sourceHost: nil
                            ))
                        }
                    }
                    guard decRes.sha256Hex == expectedDecSHA else {
                        throw FormulaModelError.checksumMismatch(
                            fileName: decName,
                            expected: expectedDecSHA,
                            actual: decRes.sha256Hex
                        )
                    }
                }
                if !meta.tokenizerSHA256.isEmpty {
                    let tokRes = try Self.computeStreamingSHA256(fileURL: tokURL, checkCancel: self.checkInterrupt)
                    guard tokRes.sha256Hex == meta.tokenizerSHA256 else {
                        throw FormulaModelError.checksumMismatch(
                            fileName: meta.tokenizerFileName,
                            expected: meta.tokenizerSHA256,
                            actual: tokRes.sha256Hex
                        )
                    }
                }
                // Verify UniMERNet tokenizer only for ONNX formula models (GGUF uses mmproj).
                if self.modelID != .paddleOCRVL09B {
                    _ = try UniMERNetTokenizer.load(from: tokURL)
                }
                try self.checkInterrupt()
                DispatchQueue.main.async {
                    completion(.success(meta))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    // MARK: - Resumable Download + Fallback Source Chain

    public func startDownload(
        source: FormulaModelSource,
        progress: @escaping (FormulaDownloadProgress) -> Void,
        completion: @escaping (Result<FormulaModelMetadata, Error>) -> Void
    ) {
        if case .customMirror(let url) = source, !FormulaModelSpec.isAllowedDownloadURL(url) {
            completion(.failure(FormulaModelError.invalidMirrorURL(
                "仅支持 HTTPS 公网镜像或局域网 HTTP 地址（localhost / *.local / 10.* / 172.16-31.* / 192.168.*）。"
            )))
            return
        }
        stateLock.lock()
        guard !isOperationActive, activeDownloader == nil else {
            stateLock.unlock()
            DispatchQueue.main.async { completion(.failure(FormulaModelError.installFailed("模型任务进行中，请稍后重试"))) }
            return
        }
        isOperationActive = true
        downloadCancelled = false
        downloadPaused = false
        stateLock.unlock()

        let files = modelID.allFiles
        workQueue.async { [self] in
            defer {
                self.stateLock.lock()
                self.activeDownloader = nil
                self.isOperationActive = false
                self.stateLock.unlock()
            }
            guard self.ensureBaseDirectories() else {
                DispatchQueue.main.async {
                    completion(.failure(FormulaModelError.installFailed("无法创建 Application Support 模型目录。")))
                }
                return
            }

            let totalBytes = files.reduce(Int64(0)) { $0 + $1.expectedSize }
            let existingPartial = files.reduce(Int64(0)) { sum, spec in
                sum + min(spec.expectedSize, Self.fileSize(at: self.downloadsDirectoryURL.appendingPathComponent(spec.fileName + ".part")) ?? 0)
            }
            let needed = max(0, totalBytes - existingPartial) + 128 * 1024 * 1024
            if let avail = self.availableDiskBytes(), avail < needed {
                DispatchQueue.main.async {
                    completion(.failure(FormulaModelError.insufficientDiskSpace(requiredBytes: needed, availableBytes: avail)))
                }
                return
            }

            var verifiedDigests: [String: (sha: String, size: Int64)] = [:]
            var usedSourceHost = source.displayName
            var stagingDir: URL?

            do {
                for spec in files {
                    try self.checkInterrupt()
                    let candidates = FormulaModelSpec.candidateURLs(for: spec, source: source)
                    let partURL = self.downloadsDirectoryURL.appendingPathComponent("\(spec.fileName).part")
                    let metaURL = self.downloadsDirectoryURL.appendingPathComponent("\(spec.fileName).meta.json")

                    // Reuse an already-complete, SHA-256-verified `.part` file even after a mirror switch or retry.
                    if Self.fileSize(at: partURL) == spec.expectedSize,
                       let existingHash = try? Self.computeStreamingSHA256(fileURL: partURL, checkCancel: self.checkInterrupt),
                       existingHash.sha256Hex == spec.expectedSHA256 {
                        if spec.isTokenizer && self.modelID != .paddleOCRVL09B {
                            _ = try UniMERNetTokenizer.load(from: partURL)
                        }
                        verifiedDigests[spec.fileName] = (existingHash.sha256Hex, existingHash.byteCount)
                        continue
                    }

                    var lastError: Error = FormulaModelError.downloadFailed("无可用下载源")
                    var succeeded = false

                    for url in candidates {
                        try self.checkInterrupt()
                        let host = url.host ?? source.displayName
                        usedSourceHost = host
                        let phase: FormulaDownloadProgress.Phase = spec.isTokenizer
                            ? .downloadingTokenizer
                            : (spec.isDecoder ? .downloadingDecoder : .downloadingModel)
                        DispatchQueue.main.async {
                            progress(FormulaDownloadProgress(
                                phase: phase,
                                fileName: spec.fileName,
                                bytesCompleted: Self.fileSize(at: partURL) ?? 0,
                                bytesTotal: spec.expectedSize,
                                bytesPerSecond: 0,
                                sourceHost: host
                            ))
                        }

                        do {
                            let downloader = ResumableFileDownloader(
                                remoteURL: url,
                                partFileURL: partURL,
                                sidecarMetaURL: metaURL,
                                expectedSize: spec.expectedSize,
                                expectedSHA256: spec.expectedSHA256,
                                fileName: spec.fileName,
                                phase: phase,
                                onProgress: { p in
                                    DispatchQueue.main.async { progress(p) }
                                }
                            )
                            self.stateLock.lock()
                            if self.downloadCancelled || self.downloadPaused {
                                let err: FormulaModelError = self.downloadCancelled ? .cancelled : .paused
                                self.stateLock.unlock()
                                throw err
                            }
                            self.activeDownloader = downloader
                            self.stateLock.unlock()

                            let dlResult = downloader.downloadSync()
                            self.stateLock.lock()
                            self.activeDownloader = nil
                            let interruptedErr: FormulaModelError? = self.downloadCancelled ? .cancelled : (self.downloadPaused ? .paused : nil)
                            self.stateLock.unlock()
                            if let interruptedErr = interruptedErr {
                                throw interruptedErr
                            }
                            try dlResult.get()

                            // Streaming SHA-256 verification before keeping in downloads/
                            let hashRes = try Self.computeStreamingSHA256(fileURL: partURL, checkCancel: self.checkInterrupt) { done, total in
                                DispatchQueue.main.async {
                                    progress(FormulaDownloadProgress(
                                        phase: .verifying,
                                        fileName: spec.fileName,
                                        bytesCompleted: done,
                                        bytesTotal: total,
                                        bytesPerSecond: 0,
                                        sourceHost: host
                                    ))
                                }
                            }

                            try self.checkInterrupt()
                            if hashRes.sha256Hex != spec.expectedSHA256 {
                                // Corrupted partial cache — remove so fallback source downloads fresh.
                                try? self.fileManager.removeItem(at: partURL)
                                try? self.fileManager.removeItem(at: metaURL)
                                throw FormulaModelError.checksumMismatch(
                                    fileName: spec.fileName,
                                    expected: spec.expectedSHA256,
                                    actual: hashRes.sha256Hex
                                )
                            }

                            if spec.isTokenizer && self.modelID != .paddleOCRVL09B {
                                _ = try UniMERNetTokenizer.load(from: partURL)
                            }

                            verifiedDigests[spec.fileName] = (hashRes.sha256Hex, hashRes.byteCount)
                            succeeded = true
                            break
                        } catch let err as FormulaModelError {
                            switch err {
                            case .cancelled, .paused, .invalidTokenizer:
                                throw err
                            default:
                                lastError = err
                            }
                        } catch {
                            lastError = error
                        }
                    }

                    if !succeeded {
                        throw lastError
                    }
                }

                try self.checkInterrupt()
                // Stage all verified `.part` files only after every required file has passed verification.
                let newStagingDir = self.stagingRootURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try self.fileManager.createDirectory(at: newStagingDir, withIntermediateDirectories: true)
                Self.excludeFromBackup(newStagingDir)
                stagingDir = newStagingDir

                for spec in files {
                    try self.checkInterrupt()
                    let partURL = self.downloadsDirectoryURL.appendingPathComponent("\(spec.fileName).part")
                    let metaURL = self.downloadsDirectoryURL.appendingPathComponent("\(spec.fileName).meta.json")
                    let stagedURL = newStagingDir.appendingPathComponent(spec.fileName)
                    if self.fileManager.fileExists(atPath: stagedURL.path) {
                        try self.fileManager.removeItem(at: stagedURL)
                    }
                    try self.fileManager.moveItem(at: partURL, to: stagedURL)
                    try? self.fileManager.removeItem(at: metaURL)
                    Self.excludeFromBackup(stagedURL)
                }

                // Atomic installation
                DispatchQueue.main.async { [usedSourceHost] in
                    progress(FormulaDownloadProgress(
                        phase: .installing,
                        fileName: self.modelID.rawValue,
                        bytesCompleted: totalBytes,
                        bytesTotal: totalBytes,
                        bytesPerSecond: 0,
                        sourceHost: usedSourceHost
                    ))
                }

                guard let onnxSpec = files.first(where: { !$0.isDecoder && !$0.isTokenizer }),
                      let tokSpec = files.first(where: { $0.isTokenizer }),
                      let onnxInfo = verifiedDigests[onnxSpec.fileName],
                      let tokInfo = verifiedDigests[tokSpec.fileName] else {
                    throw FormulaModelError.installFailed("模型文件校验记录不完整")
                }
                let decSpec = files.first(where: { $0.isDecoder })
                let decInfo = decSpec.flatMap { verifiedDigests[$0.fileName] }
                let metadata = FormulaModelMetadata(
                    modelID: self.modelID.rawValue,
                    onnxFileName: onnxSpec.fileName,
                    onnxSizeBytes: onnxInfo.size,
                    onnxSHA256: onnxInfo.sha,
                    decoderFileName: decSpec?.fileName,
                    decoderSizeBytes: decInfo?.size,
                    decoderSHA256: decInfo?.sha,
                    tokenizerFileName: tokSpec.fileName,
                    tokenizerSizeBytes: tokInfo.size,
                    tokenizerSHA256: tokInfo.sha,
                    sourceLabel: usedSourceHost,
                    isOfficialDigestVerified: true,
                    installedAt: Date()
                )
                try self.installAtomically(from: newStagingDir, metadata: metadata)
                DispatchQueue.main.async {
                    completion(.success(metadata))
                }
            } catch {
                if let dir = stagingDir {
                    // A pause or failed swap must not discard already verified downloads.
                    for file in files {
                        let staged = dir.appendingPathComponent(file.fileName)
                        let partial = self.downloadsDirectoryURL.appendingPathComponent(file.fileName + ".part")
                        if self.fileManager.fileExists(atPath: staged.path) {
                            try? self.fileManager.moveItem(at: staged, to: partial)
                        }
                    }
                    try? self.fileManager.removeItem(at: dir)
                }
                self.stateLock.lock()
                self.activeDownloader = nil
                self.stateLock.unlock()
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    public func pauseDownload() {
        stateLock.lock()
        downloadPaused = true
        let dl = activeDownloader
        stateLock.unlock()
        dl?.cancel()
    }

    public func cancelDownload(deletePartial: Bool = true) {
        stateLock.lock()
        downloadCancelled = true
        let dl = activeDownloader
        stateLock.unlock()
        dl?.cancel()
        if deletePartial {
            workQueue.async { [self] in
                try? self.fileManager.removeItem(at: self.downloadsDirectoryURL)
                self.ensureBaseDirectories()
            }
        }
    }

    // MARK: - Local Folder Import

    /// Imports `PP-FormulaNet_plus-M.onnx` and its companion `PP-FormulaNet_plus-M_inference.yml`
    /// (or `inference.yml` / `tokenizer.json`) from a user-selected folder.
    /// Computes streaming SHA-256 in a single pass during copy into staging before atomic swap.
    public func importFromFolder(
        url folderURL: URL,
        progress: @escaping (FormulaDownloadProgress) -> Void,
        completion: @escaping (Result<FormulaModelMetadata, Error>) -> Void
    ) {
        stateLock.lock()
        guard !isOperationActive, activeDownloader == nil else {
            stateLock.unlock()
            completion(.failure(FormulaModelError.installFailed("请先等待或暂停当前下载任务。")))
            return
        }
        isOperationActive = true
        downloadCancelled = false
        downloadPaused = false
        stateLock.unlock()

        let files = modelID.allFiles
        workQueue.async { [self] in
            defer {
                self.stateLock.lock()
                self.isOperationActive = false
                self.stateLock.unlock()
            }
            let scoped = folderURL.startAccessingSecurityScopedResource()
            defer {
                if scoped { folderURL.stopAccessingSecurityScopedResource() }
            }

            guard self.ensureBaseDirectories() else {
                DispatchQueue.main.async {
                    completion(.failure(FormulaModelError.installFailed("无法创建模型目录。")))
                }
                return
            }

            guard let onnxSpec = files.first(where: { !$0.isDecoder && !$0.isTokenizer }),
                  let tokSpec = files.first(where: { $0.isTokenizer }) else {
                DispatchQueue.main.async { completion(.failure(FormulaModelError.installFailed("模型配置不完整"))) }
                return
            }
            let decSpec = files.first(where: { $0.isDecoder })

            guard let onnxSource = Self.locateFile(
                in: folderURL,
                candidates: [
                    onnxSpec.fileName,
                    onnxSpec.repoRelativePath
                ]
            ) else {
                DispatchQueue.main.async {
                    completion(.failure(FormulaModelError.missingFilesInFolder("未找到 \(onnxSpec.fileName)")))
                }
                return
            }

            let decSource: URL?
            if let decSpec = decSpec {
                guard let foundDec = Self.locateFile(
                    in: folderURL,
                    candidates: [decSpec.fileName, decSpec.repoRelativePath]
                ) else {
                    DispatchQueue.main.async {
                        completion(.failure(FormulaModelError.missingFilesInFolder("未找到 \(decSpec.fileName)")))
                    }
                    return
                }
                decSource = foundDec
            } else {
                decSource = nil
            }

            var tokCandidates = [tokSpec.fileName, tokSpec.repoRelativePath]
            if self.modelID == .ppFormulaNetPlusM {
                tokCandidates.append(contentsOf: [
                    "tokenizer.json",
                    "PP-FormulaNet_plus-M_inference.yaml",
                    "inference.yml",
                    "inference.yaml",
                    "MFR/pp_formulanet_plus_m/inference.yml",
                    "MFR/pp_formulanet_plus_m/inference.yaml",
                    "MFR/pp_formulanet_plus_m/tokenizer.json"
                ])
            }
            guard let tokSource = Self.locateFile(in: folderURL, candidates: tokCandidates) else {
                DispatchQueue.main.async {
                    completion(.failure(FormulaModelError.missingFilesInFolder(
                        "未找到 \(tokSpec.fileName)（或 tokenizer.json）"
                    )))
                }
                return
            }

            let onnxSize = Self.fileSize(at: onnxSource) ?? 0
            let decSize = decSource.flatMap { Self.fileSize(at: $0) } ?? 0
            let tokSize = Self.fileSize(at: tokSource) ?? 0
            guard self.modelID == .paddleOCRVL09B || tokSize <= 32 * 1024 * 1024 else {
                DispatchQueue.main.async { completion(.failure(FormulaModelError.invalidTokenizer("词表超过 32 MiB"))) }
                return
            }
            guard onnxSize > 1024 * 1024, (decSpec == nil || decSize > 1024 * 1024), tokSize > 1024 else {
                DispatchQueue.main.async {
                    completion(.failure(FormulaModelError.missingFilesInFolder("所选文件过小，可能不完整。")))
                }
                return
            }

            let needed = onnxSize + decSize + tokSize + 64 * 1024 * 1024
            if let avail = self.availableDiskBytes(), avail < needed {
                DispatchQueue.main.async {
                    completion(.failure(FormulaModelError.insufficientDiskSpace(requiredBytes: needed, availableBytes: avail)))
                }
                return
            }

            let stagingDir = self.stagingRootURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try self.fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                Self.excludeFromBackup(stagingDir)

                let stagedONNX = stagingDir.appendingPathComponent(onnxSpec.fileName)
                let stagedTokName = tokSource.pathExtension.lowercased() == "json"
                    ? "tokenizer.json"
                    : tokSpec.fileName
                let stagedTok = stagingDir.appendingPathComponent(stagedTokName)

                let onnxCopy = try Self.copyWithStreamingSHA256(
                    from: onnxSource,
                    to: stagedONNX,
                    checkCancel: { [weak self] in try self?.checkInterrupt() }
                ) { done, total in
                    DispatchQueue.main.async {
                        progress(FormulaDownloadProgress(
                            phase: .importing,
                            fileName: onnxSpec.fileName,
                            bytesCompleted: done,
                            bytesTotal: total,
                            bytesPerSecond: 0,
                            sourceHost: folderURL.lastPathComponent
                        ))
                    }
                }
                try self.checkInterrupt()
                var decCopyResult: (sha256Hex: String, byteCount: Int64)?
                if let decSpec = decSpec, let decSource = decSource {
                    let stagedDec = stagingDir.appendingPathComponent(decSpec.fileName)
                    decCopyResult = try Self.copyWithStreamingSHA256(
                        from: decSource,
                        to: stagedDec,
                        checkCancel: { [weak self] in try self?.checkInterrupt() }
                    ) { done, total in
                        DispatchQueue.main.async {
                            progress(FormulaDownloadProgress(
                                phase: .importing,
                                fileName: decSpec.fileName,
                                bytesCompleted: done,
                                bytesTotal: total,
                                bytesPerSecond: 0,
                                sourceHost: folderURL.lastPathComponent
                            ))
                        }
                    }
                    try self.checkInterrupt()
                }
                let tokCopy = try Self.copyWithStreamingSHA256(
                    from: tokSource,
                    to: stagedTok,
                    checkCancel: { [weak self] in try self?.checkInterrupt() }
                ) { done, total in
                    DispatchQueue.main.async {
                        progress(FormulaDownloadProgress(
                            phase: .verifying,
                            fileName: stagedTokName,
                            bytesCompleted: done,
                            bytesTotal: total,
                            bytesPerSecond: 0,
                            sourceHost: folderURL.lastPathComponent
                        ))
                    }
                }
                try self.checkInterrupt()

                // Validate tokenizer parses cleanly only for ONNX formula models (GGUF uses mmproj).
                if self.modelID != .paddleOCRVL09B {
                    _ = try UniMERNetTokenizer.load(from: stagedTok)
                }

                let decOK: Bool
                if let decSpec = decSpec {
                    decOK = (decCopyResult?.sha256Hex == decSpec.expectedSHA256)
                } else {
                    decOK = true
                }
                let officialVerified = (onnxCopy.sha256Hex == onnxSpec.expectedSHA256)
                    && decOK
                    && (tokCopy.sha256Hex == tokSpec.expectedSHA256)

                let metadata = FormulaModelMetadata(
                    modelID: self.modelID.rawValue,
                    onnxFileName: onnxSpec.fileName,
                    onnxSizeBytes: onnxCopy.byteCount,
                    onnxSHA256: onnxCopy.sha256Hex,
                    decoderFileName: decSpec?.fileName,
                    decoderSizeBytes: decCopyResult?.byteCount,
                    decoderSHA256: decCopyResult?.sha256Hex,
                    tokenizerFileName: stagedTokName,
                    tokenizerSizeBytes: tokCopy.byteCount,
                    tokenizerSHA256: tokCopy.sha256Hex,
                    sourceLabel: "本地导入（\(folderURL.lastPathComponent)）",
                    isOfficialDigestVerified: officialVerified,
                    installedAt: Date()
                )
                try self.installAtomically(from: stagingDir, metadata: metadata)
                DispatchQueue.main.async {
                    completion(.success(metadata))
                }
            } catch {
                try? self.fileManager.removeItem(at: stagingDir)
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    // MARK: - Delete

    public func deleteModel() throws {
        cancelDownload(deletePartial: false)
        var deletionError: Error?
        let performDelete = { [self] in
            self.onWillModifyInstalledModel?()
            do {
                if self.fileManager.fileExists(atPath: self.modelDirectoryURL.path) {
                    try self.fileManager.removeItem(at: self.modelDirectoryURL)
                }
            } catch {
                deletionError = error
            }
            self.ensureBaseDirectories()
        }
        if DispatchQueue.getSpecific(key: workQueueKey) != nil {
            performDelete()
        } else {
            workQueue.sync(execute: performDelete)
        }
        if let err = deletionError {
            throw err
        }
    }

    public func deleteModel(completion: @escaping (Result<Void, Error>) -> Void) {
        cancelDownload(deletePartial: false)
        workQueue.async { [self] in
            var deletionError: Error?
            self.onWillModifyInstalledModel?()
            do {
                if self.fileManager.fileExists(atPath: self.modelDirectoryURL.path) {
                    try self.fileManager.removeItem(at: self.modelDirectoryURL)
                }
            } catch {
                deletionError = error
            }
            self.ensureBaseDirectories()
            DispatchQueue.main.async {
                if let err = deletionError {
                    completion(.failure(err))
                } else {
                    completion(.success(()))
                }
            }
        }
    }

    // MARK: - Helpers

    private func installAtomically(from stagingDir: URL, metadata: FormulaModelMetadata) throws {
        let metaData = try JSONEncoder().encode(metadata)
        let stagedMeta = stagingDir.appendingPathComponent("metadata.json")
        try metaData.write(to: stagedMeta, options: .atomic)
        Self.excludeFromBackup(stagedMeta)

        // Ensure no inference session holds open file handles during swap.
        // Engines synchronize their own teardown internally; avoid main-thread sync (ABBA deadlock fix).
        onWillModifyInstalledModel?()

        // Cancellation is accepted up to the directory swap.
        try checkInterrupt()
        let backupDir = stagingRootURL.appendingPathComponent("backup-\(UUID().uuidString)", isDirectory: true)
        var movedOldToBackup = false
        do {
            if fileManager.fileExists(atPath: activeDirectoryURL.path) {
                try fileManager.moveItem(at: activeDirectoryURL, to: backupDir)
                movedOldToBackup = true
            }
            try fileManager.moveItem(at: stagingDir, to: activeDirectoryURL)
            Self.excludeFromBackup(activeDirectoryURL)
            Self.excludeFromBackup(modelDirectoryURL)
            Self.excludeFromBackup(modelsRootURL)
            if movedOldToBackup {
                try? fileManager.removeItem(at: backupDir)
            }
            // Also clean stale partial downloads after successful install.
            try? fileManager.removeItem(at: downloadsDirectoryURL)
            try? fileManager.createDirectory(at: downloadsDirectoryURL, withIntermediateDirectories: true)
            Self.excludeFromBackup(downloadsDirectoryURL)
        } catch {
            // Roll back previous installation if swap fails.
            if movedOldToBackup && !fileManager.fileExists(atPath: activeDirectoryURL.path) {
                try? fileManager.moveItem(at: backupDir, to: activeDirectoryURL)
            }
            throw FormulaModelError.installFailed(error.localizedDescription)
        }
    }

    private func checkInterrupt() throws {
        stateLock.lock()
        let cancelled = downloadCancelled
        let paused = downloadPaused
        stateLock.unlock()
        if cancelled { throw FormulaModelError.cancelled }
        if paused { throw FormulaModelError.paused }
    }

    private static func locateFile(in root: URL, candidates: [String]) -> URL? {
        let fm = FileManager.default
        for rel in candidates {
            let url = root.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) { return url }
        }
        // Fallback: shallow recursive search matching exact leaf filename.
        let targets = Set(candidates.map { URL(fileURLWithPath: $0).lastPathComponent.lowercased() })
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for case let fileURL as URL in enumerator {
            if targets.contains(fileURL.lastPathComponent.lowercased()) {
                return fileURL
            }
        }
        return nil
    }

    private func availableDiskBytes() -> Int64? {
        let values = try? modelsRootURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let basic = values?.volumeAvailableCapacity {
            return Int64(basic)
        }
        return nil
    }

    private static func fileSize(at url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let num = attrs[.size] as? NSNumber else {
            return nil
        }
        return num.int64Value
    }
}

// MARK: - Streaming Range Resumable Downloader

private struct DownloadSidecarMeta: Codable {
    let url: String
    let etag: String?
    let lastModified: String?
    let totalBytes: Int64?
    let expectedSHA256: String?
}

private final class ResumableFileDownloader: NSObject, URLSessionDataDelegate {
    private let remoteURL: URL
    private let partFileURL: URL
    private let sidecarMetaURL: URL
    private let expectedSize: Int64
    private let expectedSHA256: String
    private let fileName: String
    private let phase: FormulaDownloadProgress.Phase
    private let onProgress: (FormulaDownloadProgress) -> Void

    private let doneSemaphore = DispatchSemaphore(value: 0)
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var fileHandle: FileHandle?
    private var bytesReceived: Int64 = 0
    private var totalBytes: Int64
    private var startOffset: Int64 = 0
    private var result: Result<Void, Error> = .failure(FormulaModelError.downloadFailed("未启动"))
    private var cancelRequested = false
    private var didFinish = false
    private var speedWindowStart = CFAbsoluteTimeGetCurrent()
    private var speedWindowBytes: Int64 = 0
    private var lastReportedTime: CFAbsoluteTime = 0
    private var lastSpeed: Double = 0
    private var retriedFromZero = false
    private var previousSidecar: DownloadSidecarMeta?
    private var sameSourceURL = true
    private let lock = NSLock()

    init(
        remoteURL: URL,
        partFileURL: URL,
        sidecarMetaURL: URL,
        expectedSize: Int64,
        expectedSHA256: String,
        fileName: String,
        phase: FormulaDownloadProgress.Phase,
        onProgress: @escaping (FormulaDownloadProgress) -> Void
    ) {
        self.remoteURL = remoteURL
        self.partFileURL = partFileURL
        self.sidecarMetaURL = sidecarMetaURL
        self.expectedSize = expectedSize
        self.expectedSHA256 = expectedSHA256
        self.totalBytes = expectedSize
        self.fileName = fileName
        self.phase = phase
        self.onProgress = onProgress
        super.init()
    }

    func downloadSync() -> Result<Void, Error> {
        startAttempt()
        doneSemaphore.wait()
        cleanup()
        return result
    }

    func cancel() {
        lock.lock()
        cancelRequested = true
        let activeTask = task
        lock.unlock()
        activeTask?.cancel()
    }

    private func startAttempt() {
        let fm = FileManager.default
        let loadedMeta: DownloadSidecarMeta? = (try? Data(contentsOf: sidecarMetaURL))
            .flatMap { try? JSONDecoder().decode(DownloadSidecarMeta.self, from: $0) }
        previousSidecar = loadedMeta
        sameSourceURL = (loadedMeta == nil || loadedMeta?.url == remoteURL.absoluteString)

        if let meta = loadedMeta, meta.url != remoteURL.absoluteString {
            // Preserve partial cache across mirror switches when expected SHA-256 and size match.
            let shaMatches = (meta.expectedSHA256 == nil || meta.expectedSHA256 == expectedSHA256)
            let sizeMatches = (meta.totalBytes == nil || meta.totalBytes == expectedSize)
            if !(shaMatches && sizeMatches) {
                try? fm.removeItem(at: partFileURL)
                try? fm.removeItem(at: sidecarMetaURL)
                previousSidecar = nil
            }
        }

        var existingSize: Int64 = 0
        if let attrs = try? fm.attributesOfItem(atPath: partFileURL.path),
           let n = attrs[.size] as? NSNumber {
            existingSize = n.int64Value
        }
        // If partial file already matches expected size, skip network transfer and verify directly.
        if existingSize > 0 && existingSize == expectedSize {
            finish(with: .success(()))
            return
        }
        if existingSize > expectedSize {
            try? fm.removeItem(at: partFileURL)
            existingSize = 0
        }

        startOffset = existingSize
        bytesReceived = existingSize
        speedWindowStart = CFAbsoluteTimeGetCurrent()
        speedWindowBytes = 0

        var req = URLRequest(url: remoteURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        if startOffset > 0 {
            req.setValue("bytes=\(startOffset)-", forHTTPHeaderField: "Range")
            if sameSourceURL, let validator = previousSidecar?.etag ?? previousSidecar?.lastModified, !validator.isEmpty {
                req.setValue(validator, forHTTPHeaderField: "If-Range")
            }
        }

        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 3600
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        let t = s.dataTask(with: req)
        lock.lock()
        guard !cancelRequested, !didFinish else {
            lock.unlock()
            s.invalidateAndCancel()
            finish(with: .failure(FormulaModelError.cancelled))
            return
        }
        session = s
        task = t
        lock.unlock()
        t.resume()
    }

    private func finish(with outcome: Result<Void, Error>) {
        lock.lock()
        guard !didFinish else {
            lock.unlock()
            return
        }
        didFinish = true
        result = outcome
        lock.unlock()
        doneSemaphore.signal()
    }

    private func cleanup() {
        lock.lock()
        let currentSession = session
        session = nil
        task = nil
        lock.unlock()
        try? fileHandle?.synchronize()
        try? fileHandle?.close()
        fileHandle = nil
        currentSession?.invalidateAndCancel()
    }

    private func saveSidecar(response: HTTPURLResponse, total: Int64?) {
        let meta = DownloadSidecarMeta(
            url: remoteURL.absoluteString,
            etag: response.value(forHTTPHeaderField: "ETag"),
            lastModified: response.value(forHTTPHeaderField: "Last-Modified"),
            totalBytes: total,
            expectedSHA256: expectedSHA256
        )
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: sidecarMetaURL, options: .atomic)
            FormulaModelStore.excludeFromBackup(sidecarMetaURL)
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let isCurrent = (dataTask === task)
        lock.unlock()
        guard isCurrent else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(with: .failure(FormulaModelError.downloadFailed("服务器未返回有效的 HTTP 响应。")))
            return
        }

        let fm = FileManager.default
        if http.statusCode == 416 {
            completionHandler(.cancel)
            if startOffset == expectedSize {
                finish(with: .success(()))
            } else if !retriedFromZero {
                retriedFromZero = true
                try? fm.removeItem(at: partFileURL)
                try? fm.removeItem(at: sidecarMetaURL)
                session.invalidateAndCancel()
                startAttempt()
            } else {
                finish(with: .failure(FormulaModelError.downloadFailed("HTTP 416 续传范围无效。")))
            }
            return
        }

        guard http.statusCode == 200 || http.statusCode == 206 else {
            completionHandler(.cancel)
            finish(with: .failure(FormulaModelError.downloadFailed("HTTP \(http.statusCode)")))
            return
        }

        var appendMode = false
        if http.statusCode == 206, FormulaModelStore.matchesContentRange(
            http.value(forHTTPHeaderField: "Content-Range"), offset: startOffset, size: expectedSize
        ) {
            let newETag = http.value(forHTTPHeaderField: "ETag")
            let etagCompatible = !sameSourceURL || previousSidecar?.etag == nil || newETag == nil || previousSidecar?.etag == newETag
            if etagCompatible {
                appendMode = true
                totalBytes = expectedSize
            }
        }

        if http.statusCode == 206 && !appendMode {
            completionHandler(.cancel)
            if startOffset > 0 && !retriedFromZero {
                retriedFromZero = true
                try? fm.removeItem(at: partFileURL)
                try? fm.removeItem(at: sidecarMetaURL)
                session.invalidateAndCancel()
                startAttempt()
            } else {
                finish(with: .failure(FormulaModelError.downloadFailed("续传范围与缓存不匹配，请切换下载源")))
            }
            return
        }
        if !appendMode, http.expectedContentLength > 0, http.expectedContentLength != expectedSize {
            completionHandler(.cancel)
            finish(with: .failure(FormulaModelError.downloadFailed("响应长度与模型大小不符")))
            return
        }
        if !appendMode {
            // A full 200 response replaces the partial file.
            startOffset = 0
            bytesReceived = 0
            totalBytes = http.expectedContentLength > 0 ? http.expectedContentLength : expectedSize
            fm.createFile(atPath: partFileURL.path, contents: nil)
        } else if !fm.fileExists(atPath: partFileURL.path) {
            fm.createFile(atPath: partFileURL.path, contents: nil)
        }

        FormulaModelStore.excludeFromBackup(partFileURL)
        saveSidecar(response: http, total: totalBytes)

        do {
            let handle = try FileHandle(forWritingTo: partFileURL)
            if appendMode {
                try handle.seekToEnd()
            } else {
                try handle.truncate(atOffset: 0)
            }
            self.fileHandle = handle
            completionHandler(.allow)
        } catch {
            completionHandler(.cancel)
            finish(with: .failure(FormulaModelError.downloadFailed("写入临时文件失败：\(error.localizedDescription)")))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let isCurrent = dataTask === task && !didFinish && !cancelRequested
        lock.unlock()
        guard isCurrent, let handle = fileHandle else { return }
        guard Int64(data.count) <= expectedSize - bytesReceived else {
            dataTask.cancel()
            finish(with: .failure(FormulaModelError.downloadFailed("响应超过模型预期大小")))
            return
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            dataTask.cancel()
            finish(with: .failure(FormulaModelError.downloadFailed("写入磁盘失败：\(error.localizedDescription)")))
            return
        }
        bytesReceived += Int64(data.count)
        speedWindowBytes += Int64(data.count)

        let now = CFAbsoluteTimeGetCurrent()
        let windowDt = now - speedWindowStart
        if windowDt >= 0.4 {
            lastSpeed = Double(speedWindowBytes) / windowDt
            speedWindowStart = now
            speedWindowBytes = 0
        }
        if now - lastReportedTime >= 0.1 || bytesReceived >= totalBytes {
            lastReportedTime = now
            onProgress(FormulaDownloadProgress(
                phase: phase,
                fileName: fileName,
                bytesCompleted: bytesReceived,
                bytesTotal: max(totalBytes, bytesReceived),
                bytesPerSecond: lastSpeed,
                sourceHost: remoteURL.host
            ))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let isCurrent = task === self.task && !didFinish
        lock.unlock()
        guard isCurrent else { return }
        if let error = error {
            if (error as NSError).code == NSURLErrorCancelled {
                finish(with: .failure(FormulaModelError.cancelled))
            } else {
                finish(with: .failure(FormulaModelError.downloadFailed(error.localizedDescription)))
            }
            return
        }
        guard bytesReceived == expectedSize else {
            finish(with: .failure(FormulaModelError.downloadFailed("响应不完整，已保留分片以便续传")))
            return
        }
        do {
            try fileHandle?.synchronize()
            try fileHandle?.close()
            fileHandle = nil
            finish(with: .success(()))
        } catch {
            finish(with: .failure(FormulaModelError.downloadFailed("同步文件失败：\(error.localizedDescription)")))
        }
    }
}
