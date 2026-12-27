import Foundation

public struct SFMathnoteExportReport: Equatable {
    public let json: String
    public let missingHashes: Set<String>
    public let corruptedHashes: Set<String>
    public let affectedPages: [Int]

    public var isComplete: Bool {
        missingHashes.isEmpty && corruptedHashes.isEmpty
    }

    public init(
        json: String,
        missingHashes: Set<String> = [],
        corruptedHashes: Set<String> = [],
        affectedPages: [Int] = []
    ) {
        self.json = json
        self.missingHashes = missingHashes
        self.corruptedHashes = corruptedHashes
        self.affectedPages = affectedPages
    }
}

/// Bidirectional `.mathnote` v2 media blob hydration (export) and externalization (import).
/// Keeps exported `.mathnote` archives self-contained for Android MathBoard Studio parity while
/// stripping media payloads out of `PageOverlay` JSON into `SFMediaBlobStore` on import.
public enum SFMathnoteBlobCodec {
    /// Hydrates top-level `media_blobs` with Base64 bytes loaded from `blobStore` for every valid
    /// `assetHash` referenced by `sfOverlay.cards` across all pages.
    public static func hydrateMediaBlobsForExport(
        mathnoteJSON: String,
        blobStore: SFMediaBlobStore
    ) -> String {
        hydrateMediaBlobsForExportChecked(mathnoteJSON: mathnoteJSON, blobStore: blobStore).json
    }

    /// Checked variant that verifies SHA-256 checksums for every referenced blob and reports
    /// missing or corrupted hashes along with affected 1-based page numbers.
    public static func hydrateMediaBlobsForExportChecked(
        mathnoteJSON: String,
        blobStore: SFMediaBlobStore
    ) -> SFMathnoteExportReport {
        guard let rawData = mathnoteJSON.data(using: .utf8),
              var root = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any],
              var pages = root["pages"] as? [[String: Any]] else {
            return SFMathnoteExportReport(json: mathnoteJSON)
        }

        var mediaBlobs = (root["media_blobs"] as? [String: String]) ?? [:]
        var changed = false
        var missingHashes = Set<String>()
        var corruptedHashes = Set<String>()
        var affectedPages = Set<Int>()

        for pIdx in pages.indices {
            var page = pages[pIdx]
            var pageChanged = false
            var referencedInPage: [String: String] = [:] // cardID -> hash

            if let overlay = page["sfOverlay"] as? [String: Any],
               let cards = overlay["cards"] as? [[String: Any]] {
                for card in cards {
                    for kind in ["image", "geogebra"] {
                        guard let args = card[kind] as? [String: Any],
                              let model = args["_0"] as? [String: Any] else { continue }
                        for field in ["assetHash", "ggbAssetHash"] {
                            guard let rawHash = model[field] as? String else { continue }
                            let hash = rawHash.lowercased()
                            guard SFMediaBlobStore.isValidHash(hash) else { continue }
                            if field == "assetHash", let cardID = model["id"] as? String {
                                referencedInPage[cardID] = hash
                            }
                            var existingValid = false
                            if let existingB64 = mediaBlobs[hash],
                               let existingBytes = Data(base64Encoded: existingB64, options: .ignoreUnknownCharacters),
                               !existingBytes.isEmpty,
                               SFMediaBlobStore.sha256Hex(existingBytes) == hash {
                                existingValid = true
                            }
                            if !existingValid {
                                if let bytes = blobStore.load(hash: hash, verifyChecksum: true) {
                                    mediaBlobs[hash] = bytes.base64EncodedString()
                                    changed = true
                                } else {
                                    if blobStore.exists(hash: hash) {
                                        corruptedHashes.insert(hash)
                                    } else {
                                        missingHashes.insert(hash)
                                    }
                                    affectedPages.insert(pIdx + 1)
                                }
                            }
                        }
                    }
                }
            }

            if var images = page["images"] as? [[String: Any]], !referencedInPage.isEmpty {
                for iIdx in images.indices {
                    var img = images[iIdx]
                    let existingKey = (img["blobKey"] as? String) ?? ""
                    if existingKey.isEmpty,
                       let id = img["id"] as? String,
                       let hash = referencedInPage[id] {
                        img["blobKey"] = hash
                        images[iIdx] = img
                        pageChanged = true
                        changed = true
                    }
                }
                if pageChanged {
                    page["images"] = images
                    pages[pIdx] = page
                }
            }
        }

        let finalJSON: String
        if changed {
            root["media_blobs"] = mediaBlobs
            root["pages"] = pages
            if let out = try? JSONSerialization.data(withJSONObject: root, options: [.withoutEscapingSlashes]),
               let str = String(data: out, encoding: .utf8) {
                finalJSON = str
            } else {
                finalJSON = mathnoteJSON
            }
        } else {
            finalJSON = mathnoteJSON
        }
        return SFMathnoteExportReport(
            json: finalJSON,
            missingHashes: missingHashes,
            corruptedHashes: corruptedHashes,
            affectedPages: affectedPages.sorted()
        )
    }

    /// Externalizes inline Base64 and top-level `media_blobs` / `blobs` entries from an imported
    /// `.mathnote` v2 archive into `blobStore`, replacing inline bytes with `assetHash` references
    /// before passing the normalized JSON into Rust `sf_import_mathnote_v2`.
    public static func externalizeMediaBlobsForImport(
        mathnoteData: Data,
        blobStore: SFMediaBlobStore
    ) -> String? {
        guard var root = (try? JSONSerialization.jsonObject(with: mathnoteData)) as? [String: Any] else {
            return nil
        }

        var keyToBlob: [String: (hash: String, count: Int)] = [:]
        var externalizedKeys = Set<String>()

        func ingestTable(_ tableName: String) {
            guard var table = root[tableName] as? [String: Any] else { return }
            var remaining: [String: Any] = [:]
            for (key, value) in table {
                guard let b64 = value as? String,
                      let bytes = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                      !bytes.isEmpty,
                      let hash = try? blobStore.put(bytes) else {
                    remaining[key] = value
                    continue
                }
                keyToBlob[key] = (hash, bytes.count)
                externalizedKeys.insert(key)
            }
            if !remaining.isEmpty {
                root[tableName] = remaining
            } else {
                root[tableName] = [String: String]()
            }
        }

        ingestTable("media_blobs")
        ingestTable("blobs")

        if var pages = root["pages"] as? [[String: Any]] {
            for pIdx in pages.indices {
                var page = pages[pIdx]
                if var overlay = page["sfOverlay"] as? [String: Any],
                   var cards = overlay["cards"] as? [[String: Any]] {
                    for cIdx in cards.indices {
                        var card = cards[cIdx]
                        for kind in ["image", "geogebra"] {
                            guard var args = card[kind] as? [String: Any],
                                  var model = args["_0"] as? [String: Any] else {
                                continue
                            }
                            if let inlineB64 = args["_1"] as? String, !inlineB64.isEmpty,
                               let bytes = Data(base64Encoded: inlineB64, options: .ignoreUnknownCharacters),
                               !bytes.isEmpty,
                               let hash = try? blobStore.put(bytes) {
                                model["assetHash"] = hash
                                model["assetByteCount"] = bytes.count
                                args["_0"] = model
                                args["_1"] = ""
                                card[kind] = args
                            } else if let refKey = model["assetHash"] as? String,
                                      let mapped = keyToBlob[refKey] {
                                model["assetHash"] = mapped.hash
                                model["assetByteCount"] = mapped.count
                                args["_0"] = model
                                card[kind] = args
                            }
                        }
                        cards[cIdx] = card
                    }
                    overlay["cards"] = cards
                    page["sfOverlay"] = overlay
                } else if var images = page["images"] as? [[String: Any]] {
                    for iIdx in images.indices {
                        var item = images[iIdx]
                        if let existingHash = (item["assetHash"] as? String)?.lowercased(),
                           SFMediaBlobStore.isValidHash(existingHash) {
                            continue
                        }
                        if let blobKey = item["blobKey"] as? String, !blobKey.isEmpty {
                            if let mapped = keyToBlob[blobKey] {
                                item["assetHash"] = mapped.hash
                                item["assetByteCount"] = mapped.count
                                item["blobKey"] = mapped.hash
                                images[iIdx] = item
                            } else if !SFMediaBlobStore.isValidHash(blobKey.lowercased()),
                                      let bytes = Data(base64Encoded: blobKey, options: .ignoreUnknownCharacters),
                                      !bytes.isEmpty,
                                      let hash = try? blobStore.put(bytes) {
                                item["assetHash"] = hash
                                item["assetByteCount"] = bytes.count
                                item["blobKey"] = hash
                                images[iIdx] = item
                            }
                        }
                    }
                    page["images"] = images
                }
                pages[pIdx] = page
            }
            root["pages"] = pages
        }

        _ = externalizedKeys
        guard let out = try? JSONSerialization.data(withJSONObject: root, options: [.withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: out, encoding: .utf8)
    }
}
