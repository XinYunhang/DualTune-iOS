import CryptoKit
import Foundation
import UIKit

/// Thread-safe, zero-dependency two-tier artwork cache:
/// - **L1 (Memory)**: `NSCache` (~80 MB budget) supporting synchronous main-thread reads for zero-flicker transitions.
/// - **L2 (Disk)**: Persistent SHA-256 keyed files in `Caches/ArtworkCache/` for instant cold-start loading.
/// - **In-flight Deduplication**: Coalesces concurrent requests for the same URL into a single download task.
public final class ImageCacheManager: @unchecked Sendable {
    public static let shared = ImageCacheManager()

    private let memoryCache: NSCache<NSURL, UIImage>
    private let diskDirectoryURL: URL
    private let session: URLSession
    private let lock = NSLock()
    private var inFlightTasks: [URL: Task<UIImage?, Never>] = [:]

    public init(
        memoryCostLimitBytes: Int = 80 * 1024 * 1024,
        memoryCountLimit: Int = 400
    ) {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = memoryCostLimitBytes
        cache.countLimit = memoryCountLimit
        cache.name = "com.dualtune.artworkMemoryCache"
        self.memoryCache = cache

        let cachesBase = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = cachesBase.appendingPathComponent("ArtworkCache", isDirectory: true)
        self.diskDirectoryURL = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    /// Synchronous L1 lookup safe to call directly inside SwiftUI `View.body` on `@MainActor`.
    public func cachedImage(for url: URL) -> UIImage? {
        memoryCache.object(forKey: url as NSURL)
    }

    /// Resolves an artwork image via L1 memory cache -> L2 disk cache -> deduplicated network download.
    public func loadImage(for url: URL) async -> UIImage? {
        if let memoryHit = memoryCache.object(forKey: url as NSURL) {
            return memoryHit
        }

        let task = obtainOrCreateTask(for: url)
        return await task.value
    }

    /// Clears both L1 memory cache and L2 disk cache.
    public func clearCache() {
        memoryCache.removeAllObjects()
        let dir = diskDirectoryURL
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            try? fm.removeItem(at: dir)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    // MARK: - Internal Pipeline

    private func obtainOrCreateTask(for url: URL) -> Task<UIImage?, Never> {
        lock.lock()
        if let existing = inFlightTasks[url] {
            lock.unlock()
            return existing
        }

        let created = Task.detached(priority: .userInitiated) { [self] () -> UIImage? in
            defer {
                self.removeInFlightTask(for: url)
            }
            return await self.resolveDiskOrNetwork(for: url)
        }
        inFlightTasks[url] = created
        lock.unlock()
        return created
    }

    private func removeInFlightTask(for url: URL) {
        lock.lock()
        inFlightTasks.removeValue(forKey: url)
        lock.unlock()
    }

    private func resolveDiskOrNetwork(for url: URL) async -> UIImage? {
        if let memoryHit = memoryCache.object(forKey: url as NSURL) {
            return memoryHit
        }

        let fileURL = diskFileURL(for: url)
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path),
           let diskData = try? Data(contentsOf: fileURL),
           let decoded = UIImage(data: diskData) {
            let prepared = await decoded.byPreparingForDisplay() ?? decoded
            storeInMemory(prepared, for: url)
            return prepared
        }

        do {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 15

            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled else { return nil }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return nil
            }
            guard !data.isEmpty, let decoded = UIImage(data: data) else {
                return nil
            }

            let prepared = await decoded.byPreparingForDisplay() ?? decoded
            storeInMemory(prepared, for: url)

            // Persist original encoded image bytes atomically to L2 disk cache.
            try? fm.createDirectory(at: diskDirectoryURL, withIntermediateDirectories: true)
            try? data.write(to: fileURL, options: .atomic)

            return prepared
        } catch {
            return nil
        }
    }

    private func storeInMemory(_ image: UIImage, for url: URL) {
        memoryCache.setObject(image, forKey: url as NSURL, cost: estimatedByteCost(of: image))
    }

    private func estimatedByteCost(of image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            return max(1, cgImage.bytesPerRow * cgImage.height)
        }
        let scale = max(image.scale, 1.0)
        let pixelsW = Int(image.size.width * scale)
        let pixelsH = Int(image.size.height * scale)
        return max(1, pixelsW * pixelsH * 4)
    }

    private func diskFileURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let filename = digest.map { String(format: "%02x", $0) }.joined()
        return diskDirectoryURL.appendingPathComponent(filename, isDirectory: false)
    }
}
