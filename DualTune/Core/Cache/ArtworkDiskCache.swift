import Foundation

/// Serialized file I/O. The first scan includes the previous version's URL hashes.
final class ArtworkDiskCache: @unchecked Sendable {
    private let lock = NSLock()
    private let directory: URL
    private let limit: Int64
    private var bytes: Int64?
    private let fm = FileManager.default

    init(
        root: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory,
        limit: Int64 = 256 * 1024 * 1024
    ) {
        self.limit = limit
        directory = root.appendingPathComponent("DualTuneArtworkCache", isDirectory: true)
        let legacy = root.appendingPathComponent("ArtworkCache", isDirectory: true)
        if !fm.fileExists(atPath: directory.path), fm.fileExists(atPath: legacy.path) {
            try? fm.moveItem(at: legacy, to: directory)
        }
    }

    private func entries() -> [(url: URL, size: Int64, date: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        return files.compactMap { url in
            guard let info = try? url.resourceValues(forKeys: keys), let size = info.fileSize else { return nil }
            return (url, Int64(size), info.contentModificationDate ?? .distantPast)
        }
    }

    private func measureAndTrim() -> Int64 {
        let files = entries()
        var sum = files.reduce(Int64(0)) { $0 + $1.size }
        if sum > limit {
            for file in files.sorted(by: { $0.date < $1.date }) {
                // Leave room for the next batch of thumbnails before another directory scan.
                if sum <= limit - limit / 20 { break }
                if (try? fm.removeItem(at: file.url)) != nil { sum -= file.size }
            }
        }
        bytes = sum
        return sum
    }

    func totalBytes() -> Int64 {
        lock.withLock { measureAndTrim() }
    }

    func read(_ hash: String) -> Data? {
        lock.withLock {
            if bytes == nil { _ = measureAndTrim() }
            let url = directory.appendingPathComponent(hash)
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return data
        }
    }

    func store(_ data: Data, as hash: String) {
        lock.withLock {
            guard !Task.isCancelled, data.count <= limit else { return }
            let current = bytes ?? measureAndTrim()
            let url = directory.appendingPathComponent(hash)
            let old = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                let newSize = current + Int64(data.count - old)
                bytes = newSize
                if newSize > limit { _ = measureAndTrim() }
            } catch {
                bytes = nil
            }
        }
    }

    func clear() {
        lock.withLock {
            try? fm.removeItem(at: directory)
            bytes = nil
        }
    }
}
