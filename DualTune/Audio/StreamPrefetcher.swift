import AVFoundation
import Foundation

/// Thread-safe holder for in-flight and scheduled prefetch tasks so `deinit` on `@MainActor`
/// `StreamPrefetcher` cancels tasks cleanly under `SWIFT_STRICT_CONCURRENCY: complete`.
private final class PrefetchTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var backgroundTask: Task<Void, Never>?
    private var inFlightResolves: [String: Task<PlayableStream, Error>] = [:]

    func replaceBackground(_ newTask: Task<Void, Never>?) {
        lock.lock()
        let prev = backgroundTask
        backgroundTask = newTask
        lock.unlock()
        prev?.cancel()
    }

    func inFlightTask(forKey key: String) -> Task<PlayableStream, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return inFlightResolves[key]
    }

    func setInFlightTask(_ task: Task<PlayableStream, Error>, forKey key: String) {
        lock.lock()
        inFlightResolves[key] = task
        lock.unlock()
    }

    func removeInFlightTask(_ task: Task<PlayableStream, Error>, forKey key: String) {
        lock.lock()
        if inFlightResolves[key] == task { inFlightResolves.removeValue(forKey: key) }
        lock.unlock()
    }

    func cancelAll() {
        lock.lock()
        let bg = backgroundTask
        let tasks = Array(inFlightResolves.values)
        backgroundTask = nil
        inFlightResolves.removeAll()
        lock.unlock()

        bg?.cancel()
        for task in tasks {
            task.cancel()
        }
    }
}

/// Strictly in-memory next-track pre-resolver and `AVURLAsset` warmer with expiry-aware reuse.
///
/// Architectural boundary: stream URLs NEVER touch disk; when the active track buffers bandwidth,
/// background prefetch pauses automatically without discarding valid resolved entries.
@MainActor
public final class StreamPrefetcher {
    private struct CachedEntry {
        let stream: PlayableStream
        let asset: AVURLAsset
        let resolvedAt: Date

        var isValid: Bool {
            NextTrackWindow.valid(resolved: resolvedAt, expires: stream.expiresAt, now: Date())
        }
    }

    private static let maxCachedEntries = 4

    private let taskBox = PrefetchTaskBox()
    private let logger: AppLogger
    private var cachedEntries: [String: CachedEntry] = [:]
    private var generation: UInt64 = 0

    public init(logger: AppLogger = .shared) {
        self.logger = logger
    }

    deinit {
        taskBox.cancelAll()
    }

    /// Consumes a valid cached `(stream, asset)`, awaits an in-flight resolve for the same track/quality,
    /// or invokes `resolver` fresh when neither exists.
    public func resolveOrConsume(
        track: Track,
        qualityKey: String,
        resolver: @escaping StreamURLResolver,
        assetBuilder: @escaping @MainActor (PlayableStream) -> AVURLAsset
    ) async throws -> (stream: PlayableStream, asset: AVURLAsset, fromPrefetch: Bool) {
        pruneExpired()
        let key = cacheKey(trackID: track.id, qualityKey: qualityKey)

        if let cached = cachedEntries.removeValue(forKey: key), cached.isValid {
            return (cached.stream, cached.asset, true)
        }

        if let existingTask = taskBox.inFlightTask(forKey: key) {
            let stream = try await existingTask.value
            if let cached = cachedEntries.removeValue(forKey: key), cached.isValid {
                return (cached.stream, cached.asset, true)
            }
            let asset = assetBuilder(stream)
            return (stream, asset, true)
        }

        let resolveTask = Task<PlayableStream, Error> {
            try await resolver(track)
        }
        taskBox.setInFlightTask(resolveTask, forKey: key)
        defer { taskBox.removeInFlightTask(resolveTask, forKey: key) }

        let stream = try await resolveTask.value
        let asset = assetBuilder(stream)
        return (stream, asset, false)
    }

    /// Schedules quiet background resolution + asset pre-warming for the upcoming track.
    public func scheduleNextTrackPrefetch(
        track: Track,
        qualityKey: String,
        resolver: @escaping StreamURLResolver,
        assetBuilder: @escaping @MainActor (PlayableStream) -> AVURLAsset,
        onReady: @escaping @MainActor (PlayableStream) -> Void
    ) {
        guard !track.rawId.hasPrefix("fixture-") else { return }

        pruneExpired()
        let key = cacheKey(trackID: track.id, qualityKey: qualityKey)
        if let existing = cachedEntries[key], existing.isValid {
            onReady(existing.stream)
            return
        }
        if taskBox.inFlightTask(forKey: key) != nil {
            return
        }

        let expectedGen = generation
        let task = Task { @MainActor [weak self] in
            // Wait 1.2s so rapid track skips do not waste API/network quota.
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self, self.generation == expectedGen else { return }

            guard self.taskBox.inFlightTask(forKey: key) == nil else { return }
            let resolveTask = Task<PlayableStream, Error> {
                try await resolver(track)
            }
            self.taskBox.setInFlightTask(resolveTask, forKey: key)
            defer { self.taskBox.removeInFlightTask(resolveTask, forKey: key) }

            do {
                let stream = try await resolveTask.value
                guard !Task.isCancelled, self.generation == expectedGen else { return }
                let asset = assetBuilder(stream)
                self.storeCachedEntry(
                    CachedEntry(stream: stream, asset: asset, resolvedAt: Date()),
                    forKey: key
                )
                onReady(stream)
                self.logger.debug(
                    category: .audio,
                    "Prefetched next track stream in memory",
                    metadata: [
                        "trackId": track.id,
                        "quality": stream.quality.displayLabel,
                        "host": stream.hostForLogging
                    ]
                )
                // Lightweight header/container pre-warm without blocking MainActor.
                Task(priority: .utility) {
                    _ = try? await asset.load(.isPlayable)
                }
            } catch is CancellationError {
                return
            } catch {
                self.logger.debug(
                    category: .audio,
                    "Next track background prefetch skipped",
                    metadata: ["trackId": track.id, "reason": error.localizedDescription]
                )
            }
        }
        taskBox.replaceBackground(task)
    }

    /// Cancels background prefetch scheduling while keeping any already-resolved TTL entries intact.
    public func pauseForBuffering() {
        taskBox.replaceBackground(nil)
    }

    /// Invalidates all memory-cached stream URLs and cancels in-flight prefetches (e.g. quality switch/logout).
    public func invalidateAll() {
        generation &+= 1
        taskBox.cancelAll()
        cachedEntries.removeAll()
    }

    // MARK: - Helpers

    private func cacheKey(trackID: String, qualityKey: String) -> String {
        "\(trackID)|\(qualityKey)"
    }

    private func pruneExpired() {
        cachedEntries = cachedEntries.filter { $0.value.isValid }
    }

    private func storeCachedEntry(_ entry: CachedEntry, forKey key: String) {
        pruneExpired()
        cachedEntries[key] = entry
        if cachedEntries.count > Self.maxCachedEntries {
            let sortedKeys = cachedEntries
                .sorted { $0.value.resolvedAt < $1.value.resolvedAt }
                .map(\.key)
            for victim in sortedKeys.prefix(cachedEntries.count - Self.maxCachedEntries) {
                cachedEntries.removeValue(forKey: victim)
            }
        }
    }
}
