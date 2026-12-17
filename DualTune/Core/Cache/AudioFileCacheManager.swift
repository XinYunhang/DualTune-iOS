import Foundation

/// Thread-safe local LRU binary cache for lossless (FLAC) audio tracks under `Caches/DualTuneAudioCache/`.
///
/// Architectural boundary: caches ONLY pure audio binary files (`.flac`, etc.) keyed by sanitized track ID
/// and quality; NEVER persists remote expiring stream URLs. Enforces an 800 MB LRU storage ceiling.
public final class AudioFileCacheManager: @unchecked Sendable {
    public static let shared = AudioFileCacheManager()

    public static let defaultMaxCapacityBytes: Int64 = 800 * 1024 * 1024 // 800 MB

    private static let minimumValidFileBytes: Int64 = 16_384

    private let cacheDirectoryURL: URL
    private let maxCapacityBytes: Int64
    private let session: URLSession
    private let logger: AppLogger
    private let lock = NSLock()
    private var activeTask: Task<Void, Never>?
    private var activeKey: String?
    private var speculativeTrackID: String?
    private var generation: UInt64 = 0

    public init(
        maxCapacityBytes: Int64 = AudioFileCacheManager.defaultMaxCapacityBytes,
        logger: AppLogger = .shared
    ) {
        self.maxCapacityBytes = max(64 * 1024 * 1024, maxCapacityBytes)
        self.logger = logger

        let cachesBase = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = cachesBase.appendingPathComponent("DualTuneAudioCache", isDirectory: true)
        self.cacheDirectoryURL = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: config)
    }

    deinit {
        lock.lock()
        let task = activeTask
        activeTask = nil
        activeKey = nil
        lock.unlock()
        task?.cancel()
    }

    // MARK: - Lookup

    /// Looks up a complete cached audio file matching the user's preferred quality tier.
    public func cachedFileURL(
        forTrackID trackID: String,
        preferredQuality: PreferredAudioQuality
    ) -> (url: URL, quality: AudioQuality, fileExtension: String)? {
        let candidateQualities: [AudioQuality]
        switch preferredQuality {
        case .autoHighest, .lossless:
            candidateQualities = [.hiRes, .lossless]
        case .high:
            candidateQualities = [.exhigh, .higher]
        case .standard:
            candidateQualities = [.standard]
        }

        let candidateExts = ["flac", "m4a", "mp3"]
        for quality in candidateQualities {
            for ext in candidateExts {
                if let url = cachedFileURL(forTrackID: trackID, quality: quality, fileExtension: ext) {
                    return (url, quality, ext)
                }
            }
        }
        return nil
    }

    /// Looks up an exact cached audio file by track ID, quality, and extension, updating its LRU timestamp.
    public func cachedFileURL(
        forTrackID trackID: String,
        quality: AudioQuality,
        fileExtension: String
    ) -> URL? {
        let ext = normalizedExtension(fileExtension)
        let targetURL = fileURL(forTrackID: trackID, quality: quality, fileExtension: ext)

        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        guard fm.fileExists(atPath: targetURL.path),
              let attrs = try? fm.attributesOfItem(atPath: targetURL.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size > Self.minimumValidFileBytes else {
            return nil
        }

        // Touch modification date for LRU ordering.
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: targetURL.path)
        return targetURL
    }

    // MARK: - Single-Concurrency Low-Priority Background Caching

    /// Enqueues a background download for remote lossless/FLAC streams after yielding bandwidth for active startup.
    /// Downloads to a temporary file and atomically moves into `DualTuneAudioCache/` once complete.
    public func enqueueBackgroundCacheIfNeeded(track: Track, stream: PlayableStream, onlyIfIdle: Bool = false) {
        guard !track.rawId.hasPrefix("fixture-"),
              !stream.isTrial,
              !stream.url.isFileURL else {
            return
        }

        let ext = normalizedExtension(stream.fileExtension ?? "flac")
        let isLossless = ext == "flac" || stream.quality == .lossless || stream.quality == .hiRes
        guard isLossless, ["flac", "mp3", "m4a"].contains(ext) else { return }

        if cachedFileURL(forTrackID: track.id, quality: stream.quality, fileExtension: ext) != nil {
            return
        }

        let key = "\(track.id)|\(stream.quality.rawValue)|\(ext)"
        let destURL = fileURL(forTrackID: track.id, quality: stream.quality, fileExtension: ext)

        lock.lock()
        if activeTask != nil && (activeKey == key || onlyIfIdle) {
            lock.unlock()
            return
        }
        let previous = activeTask
        activeKey = key
        speculativeTrackID = onlyIfIdle ? track.id : nil
        generation &+= 1
        let token = generation
        let created = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.performDownload(
                token: token,
                trackID: track.id,
                stream: stream,
                ext: ext,
                destinationURL: destURL
            )
        }
        activeTask = created
        lock.unlock()

        previous?.cancel()
    }

    /// Prioritize the current track. Promote a matching download when the queue advances.
    func cancelPrefetch(unlessPlaying trackID: String? = nil) {
        lock.lock()
        guard let speculativeTrackID else { lock.unlock(); return }
        self.speculativeTrackID = nil
        if speculativeTrackID == trackID { lock.unlock(); return }
        let task = activeTask
        activeTask = nil
        activeKey = nil
        generation &+= 1
        lock.unlock()
        task?.cancel()
    }

    var hasActiveDownload: Bool { lock.withLock { activeTask != nil } }

    // MARK: - Storage Management

    public func totalCacheBytes() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return computeTotalBytesUnlocked()
    }

    public func formattedCacheSize() -> String {
        let bytes = totalCacheBytes()
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    public func clearAllCache() {
        lock.lock()
        let running = activeTask
        activeTask = nil
        activeKey = nil
        speculativeTrackID = nil
        let fm = FileManager.default
        try? fm.removeItem(at: cacheDirectoryURL)
        try? fm.createDirectory(at: cacheDirectoryURL, withIntermediateDirectories: true)
        lock.unlock()

        running?.cancel()
        logger.info(category: .audio, "Cleared local audio file cache")
    }

    // MARK: - Internal Download & LRU Pipeline

    private func performDownload(
        token: UInt64,
        trackID: String,
        stream: PlayableStream,
        ext: String,
        destinationURL: URL
    ) async {
        defer {
            clearActiveTaskIfMatching(token: token)
        }

        // Yield 2.0s so active stream startup buffering completes without network contention.
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        guard !Task.isCancelled else { return }

        var request = URLRequest(url: stream.url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        for (header, value) in stream.requestHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }

        do {
            let (tempURL, response) = try await session.download(for: request)
            defer {
                try? FileManager.default.removeItem(at: tempURL)
            }

            guard !Task.isCancelled else { return }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 || http.value(forHTTPHeaderField: "Content-Range") != nil {
                logger.warn(
                    category: .audio,
                    "Skipped caching lossless audio due to incomplete HTTP response",
                    metadata: ["trackId": trackID, "http": "\(http.statusCode)"]
                )
                return
            }

            let fm = FileManager.default
            guard let attrs = try? fm.attributesOfItem(atPath: tempURL.path),
                  let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
                  fileSize > Self.minimumValidFileBytes, fileSize <= maxCapacityBytes,
                  response.expectedContentLength < 0 || response.expectedContentLength == fileSize,
                  Self.hasAudioHeader(at: tempURL, ext: ext) else {
                return
            }

            try moveDownloadedFileAndEvictLRU(tempURL: tempURL, destinationURL: destinationURL, token: token)

            let sizeMB = String(format: "%.1f", Double(fileSize) / (1024.0 * 1024.0))
            logger.info(
                category: .audio,
                "Cached lossless audio file locally",
                metadata: [
                    "trackId": trackID,
                    "quality": stream.quality.displayLabel,
                    "ext": ext,
                    "sizeMB": sizeMB
                ]
            )
        } catch is CancellationError {
            return
        } catch {
            logger.debug(
                category: .audio,
                "Background lossless audio cache skipped",
                metadata: ["trackId": trackID, "reason": error.localizedDescription]
            )
        }
    }

    private static func hasAudioHeader(at url: URL, ext: String) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 12), data.count == 12 else { return false }
        switch ext {
        case "flac": return data.starts(with: "fLaC".utf8)
        case "m4a": return data.dropFirst(4).starts(with: "ftyp".utf8)
        case "mp3": return data.starts(with: "ID3".utf8) || (data[0] == 0xff && data[1] & 0xe0 == 0xe0)
        default: return false
        }
    }

    private func moveDownloadedFileAndEvictLRU(tempURL: URL, destinationURL: URL, token: UInt64) throws {
        lock.lock()
        defer { lock.unlock() }

        // A clear or a newer download invalidates even a completed request awaiting the lock.
        guard activeKey != nil, generation == token else { throw CancellationError() }
        let fm = FileManager.default
        try fm.createDirectory(at: cacheDirectoryURL, withIntermediateDirectories: true)
        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: destinationURL)
        }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: destinationURL.path)
        evictLRUUnlocked()
    }

    private func evictLRUUnlocked() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        struct CachedFileMeta {
            let url: URL
            let size: Int64
            let modified: Date
        }

        var items: [CachedFileMeta] = []
        var totalSize: Int64 = 0

        for url in urls {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? values?.creationDate ?? Date.distantPast
            totalSize += size
            items.append(CachedFileMeta(url: url, size: size, modified: modified))
        }

        guard totalSize > maxCapacityBytes else { return }

        items.sort { $0.modified < $1.modified }
        for victim in items {
            guard totalSize > maxCapacityBytes else { break }
            if (try? fm.removeItem(at: victim.url)) != nil {
                totalSize -= victim.size
            }
        }
    }

    private func computeTotalBytesUnlocked() -> Int64 {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for url in urls {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }

    private func clearActiveTaskIfMatching(token: UInt64) {
        lock.lock()
        if generation == token {
            activeTask = nil
            activeKey = nil
            speculativeTrackID = nil
        }
        lock.unlock()
    }

    private func fileURL(forTrackID trackID: String, quality: AudioQuality, fileExtension: String) -> URL {
        let sanitizedID = sanitizeTrackID(trackID)
        let ext = normalizedExtension(fileExtension)
        let filename = "\(sanitizedID)_\(quality.rawValue).\(ext)"
        return cacheDirectoryURL.appendingPathComponent(filename, isDirectory: false)
    }

    private func sanitizeTrackID(_ trackID: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        var scalars = String.UnicodeScalarView()
        for scalar in trackID.unicodeScalars {
            scalars.append(allowed.contains(scalar) ? scalar : "_")
        }
        let result = String(scalars)
        return result.isEmpty ? "unknown" : result
    }

    private func normalizedExtension(_ raw: String) -> String {
        let cleaned = raw
            .lowercased()
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        return cleaned.isEmpty ? "flac" : cleaned
    }
}
