import CryptoKit
import Foundation
import ImageIO
import UIKit

public final class ImageCacheManager: @unchecked Sendable {
    public static let shared = ImageCacheManager()

    private let memory = NSCache<NSString, UIImage>()
    private let disk = ArtworkDiskCache()
    private let session: URLSession
    private let lock = NSLock()
    private var pending: [String: Task<UIImage?, Never>] = [:]

    public init(memoryCostLimitBytes: Int = 80 * 1024 * 1024, memoryCountLimit: Int = 400) {
        memory.totalCostLimit = memoryCostLimitBytes
        memory.countLimit = memoryCountLimit
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        session = URLSession(configuration: config)
    }

    public func cachedImage(for url: URL, large: Bool = false) -> UIImage? {
        memory.object(forKey: ArtworkRequest(original: url, large: large).key as NSString)
    }

    public func loadImage(for url: URL, large: Bool = false) async -> UIImage? {
        let request = ArtworkRequest(original: url, large: large)
        let key = request.key
        if let image = memory.object(forKey: key as NSString) { return image }
        let task = lock.withLock {
            if let existing = pending[key] { return existing }
            let created = Task.detached(priority: .userInitiated) { [self] () -> UIImage? in
                let image = await resolve(request, key: key)
                return lock.withLock {
                    // A clear cancels all previous owners, including those waiting on this lock.
                    guard !Task.isCancelled else { return nil }
                    pending[key] = nil
                    if let image, let cg = image.cgImage {
                        memory.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
                    }
                    return image
                }
            }
            pending[key] = created
            return created
        }
        return await task.value
    }

    func totalCacheBytes() -> Int64 { disk.totalBytes() }

    public func clearCache() {
        lock.withLock {
            for task in pending.values { task.cancel() }
            pending.removeAll()
            memory.removeAllObjects()
            disk.clear()
        }
    }

    private func hash(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func resolve(_ request: ArtworkRequest, key: String) async -> UIImage? {
        let filename = hash(key)
        var hashes = [filename]
        if !request.large {
            hashes.append(hash(ArtworkRequest(original: request.original, large: true).key))
        }
        hashes.append(hash(request.original.absoluteString))
        for name in hashes {
            if let data = disk.read(name), let image = decode(data, pixels: request.pixels) { return image }
        }

        let thumbnail = ArtworkRequest(original: request.original, large: false)
        if request.large, let data = disk.read(hash(thumbnail.key)),
           request.candidates == thumbnail.candidates,
           let image = decode(data, pixels: request.pixels) { return image }

        let deadline = ContinuousClock.now + .seconds(10)
        for url in request.candidates {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            do {
                let (data, response) = try await session.data(from: url)
                guard !Task.isCancelled, let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let image = decode(data, pixels: request.pixels) else { continue }
                // Preserve original bytes for unsized URLs shared by both display sizes.
                let sharedSource = request.candidates == ArtworkRequest(original: request.original, large: !request.large).candidates
                let encoded = data.count > 512 * 1024 && !sharedSource
                    ? image.jpegData(compressionQuality: 0.91) ?? data : data
                disk.store(encoded, as: filename)
                return image
            } catch {
                continue
            }
        }
        if request.large, !Task.isCancelled {
            if let cached = memory.object(forKey: thumbnail.key as NSString) { return cached }
            if let data = disk.read(hash(thumbnail.key)), let image = decode(data, pixels: thumbnail.pixels) {
                return image
            }
            if let other = lock.withLock({ pending[thumbnail.key] }) { return await other.value }
        }
        return nil
    }

    private func decode(_ data: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              cg.width > 1, cg.height > 1 else { return nil }
        return UIImage(cgImage: cg)
    }
}
