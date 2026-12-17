import AVFoundation
import Combine
import Foundation
import Observation

/// Lightweight observable store holding high-frequency time/duration values so periodic ticks
/// invalidate ONLY progress scrubbers instead of the entire player view hierarchy.
@MainActor
@Observable
public final class PlaybackTimeStore {
    public var currentTime: TimeInterval = 0
    public var duration: TimeInterval = 0
    public var bufferedTime: TimeInterval = 0

    public init() {}
}

/// Thread-safe holder so tasks, KVO observations, and NotificationCenter tokens can be cleaned up in `deinit`
/// without triggering Swift strict concurrency errors on `@MainActor`-isolated properties.
private final class EngineResourceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var resolveTask: Task<Void, Never>?
    private var seekTimeoutTask: Task<Void, Never>?
    private var systemNotifications: [NSObjectProtocol] = []
    private var itemNotifications: [NSObjectProtocol] = []
    private var playerKVOs: [NSKeyValueObservation] = []
    private var itemKVOs: [NSKeyValueObservation] = []

    func replaceResolveTask(_ task: Task<Void, Never>?) {
        lock.lock()
        let prev = resolveTask
        resolveTask = task
        lock.unlock()
        prev?.cancel()
    }

    func replaceSeekTimeoutTask(_ task: Task<Void, Never>?) {
        lock.lock()
        let prev = seekTimeoutTask
        seekTimeoutTask = task
        lock.unlock()
        prev?.cancel()
    }

    func storeSystemNotification(_ token: NSObjectProtocol) {
        lock.lock()
        systemNotifications.append(token)
        lock.unlock()
    }

    func storeItemNotification(_ token: NSObjectProtocol) {
        lock.lock()
        itemNotifications.append(token)
        lock.unlock()
    }

    func storePlayerKVO(_ observation: NSKeyValueObservation) {
        lock.lock()
        playerKVOs.append(observation)
        lock.unlock()
    }

    func storeItemKVO(_ observation: NSKeyValueObservation) {
        lock.lock()
        itemKVOs.append(observation)
        lock.unlock()
    }

    func clearItemObservers() {
        lock.lock()
        let tokens = itemNotifications
        let kvos = itemKVOs
        itemNotifications.removeAll()
        itemKVOs.removeAll()
        lock.unlock()

        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
        for obs in kvos {
            obs.invalidate()
        }
    }

    private var periodicObserver: (AVPlayer, Any)?

    func storePeriodicObserver(_ token: Any, on player: AVPlayer) {
        lock.withLock { periodicObserver = (player, token) }
    }

    func clearPlayerObservers() {
        lock.lock()
        let periodic = periodicObserver
        periodicObserver = nil
        let observations = playerKVOs
        playerKVOs.removeAll()
        lock.unlock()
        if let (owner, token) = periodic { owner.removeTimeObserver(token) }
        observations.forEach { $0.invalidate() }
    }

    func cleanupAll() {
        clearPlayerObservers()
        lock.lock()
        let task = resolveTask
        let timeoutTask = seekTimeoutTask
        let sysTokens = systemNotifications
        let itmTokens = itemNotifications
        let iKVOs = itemKVOs
        resolveTask = nil
        seekTimeoutTask = nil
        systemNotifications.removeAll()
        itemNotifications.removeAll()
        playerKVOs.removeAll()
        itemKVOs.removeAll()
        lock.unlock()

        task?.cancel()
        timeoutTask?.cancel()
        for token in sysTokens + itmTokens {
            NotificationCenter.default.removeObserver(token)
        }
        for obs in iKVOs {
            obs.invalidate()
        }
    }
}

/// `AVPlayer`-backed implementation of `AudioPlaybackEngine` with background audio session management,
/// CDN HTTP header injection, lock screen synchronization, and detailed `[Audio]` diagnostics.
@MainActor
public final class StreamAudioEngine: ObservableObject, AudioPlaybackEngine {
    public static let shared = StreamAudioEngine()

    /// Kept as a string literal because `AVURLAssetHTTPHeaderFieldsKey` is not exposed as a Swift symbol.
    private static let httpHeaderFieldsKey = "AVURLAssetHTTPHeaderFieldsKey"
    private static let normalPlaybackVolume: Float = 1.0

    public let engineIdentifier = "avplayer.stream"
    public let timeStore = PlaybackTimeStore()

    /// Reflects `AVPlayer.timeControlStatus == .playing` (actual audio rendering, excluding waiting/buffering).
    @Published public private(set) var isActivelyPlayingAudio: Bool = false {
        didSet {
            if isActivelyPlayingAudio != oldValue {
                onActivePlaybackStateChanged?(isActivelyPlayingAudio, precisePlaybackTime())
            }
        }
    }

    @Published public private(set) var snapshot: PlaybackSnapshot = .empty {
        didSet {
            snapshotSubject.send(snapshot)
            nowPlayingController.update(with: snapshot)
        }
    }

    public var snapshotPublisher: AnyPublisher<PlaybackSnapshot, Never> {
        snapshotSubject.eraseToAnyPublisher()
    }

    public var onTrackDidFinish: (() -> Void)?
    public var onPeriodicTimeSample: ((TimeInterval, Bool) -> Void)?
    public var onSeekPerformed: ((TimeInterval, Bool) -> Void)?
    public var onActivePlaybackStateChanged: ((Bool, TimeInterval) -> Void)?
    public var onSessionPersistenceHint: ((LocalLibraryCacheStore.PlaybackSessionSnapshot?) -> Void)?

    private let snapshotSubject = CurrentValueSubject<PlaybackSnapshot, Never>(.empty)
    private var player: AVPlayer
    private let logger: AppLogger
    private let nowPlayingController: NowPlayingController
    private let prefetcher: StreamPrefetcher
    private let audioFileCache: AudioFileCacheManager
    private let resourceBox = EngineResourceBox()

    private var streamResolver: StreamURLResolver?
    private var qualityKeyProvider: () -> String = { "autoHighest" }
    private var preferredQualityProvider: () -> PreferredAudioQuality = { .autoHighest }
    private var playbackGeneration: UInt64 = 0
    private var pendingSeekTarget: TimeInterval? = nil
    private var seekGeneration: UInt64 = 0
    private var seekStartUptime: TimeInterval = 0
    private var pipelineID: UInt64 = 0
    private var recovery = MediaRecoveryPolicy()
    private var recoveryFallback: Task<Void, Never>?
    private var seekGate = SeekGate()
    private var nextPrefetch: (id: String, window: NextTrackWindow, checkAfter: TimeInterval)?
    private var lastCheckpointSaveUptime: TimeInterval = 0

    private var currentItemID: String?
    private var wasPlayingBeforeInterruption = false
    private var isAudioSessionConfigured = false
    private var isAudioSessionActive = false

    public init(
        logger: AppLogger = .shared,
        nowPlayingController: NowPlayingController? = nil,
        audioFileCache: AudioFileCacheManager = .shared
    ) {
        self.logger = logger
        self.player = AVPlayer()
        self.player.automaticallyWaitsToMinimizeStalling = true
        self.player.volume = Self.normalPlaybackVolume
        self.nowPlayingController = nowPlayingController ?? NowPlayingController(logger: logger)
        self.prefetcher = StreamPrefetcher(logger: logger)
        self.audioFileCache = audioFileCache

        self.nowPlayingController.attach(to: self)
        configureAudioSession()
        observeSystemAudioNotifications()
        observePlayerStateAndTime()

        logger.info(
            category: .audio,
            "Initialized StreamAudioEngine",
            metadata: ["engineId": engineIdentifier]
        )
    }

    deinit {
        recoveryFallback?.cancel()
        resourceBox.cleanupAll()
    }

    // MARK: - AudioPlaybackEngine Conformance

    public func canHandle(track: Track) -> Bool {
        true
    }

    public func configureStreamResolver(_ resolver: @escaping StreamURLResolver) {
        self.streamResolver = resolver
        logger.info(category: .audio, "Stream URL resolver configured")
    }

    public func configureQualityKeyProvider(_ provider: @escaping () -> String) {
        self.qualityKeyProvider = provider
    }

    public func configurePreferredQualityProvider(_ provider: @escaping () -> PreferredAudioQuality) {
        self.preferredQualityProvider = provider
    }

    public func invalidatePrefetchCache() {
        nextPrefetch = nil
        prefetcher.invalidateAll()
        audioFileCache.cancelPrefetch()
    }

    public func currentSessionSnapshot() -> LocalLibraryCacheStore.PlaybackSessionSnapshot? {
        guard !snapshot.queue.isEmpty,
              let index = snapshot.currentIndex,
              snapshot.queue.indices.contains(index) else {
            return nil
        }
        return LocalLibraryCacheStore.PlaybackSessionSnapshot(
            queue: snapshot.queue,
            currentIndex: index,
            position: max(0, precisePlaybackTime()),
            queueMode: snapshot.queueMode
        )
    }

    /// Restores a previously saved queue & playback checkpoint strictly in `.paused` state without
    /// resolving any stream URL or auto-playing audio on startup.
    public func restorePausedSession(_ session: LocalLibraryCacheStore.PlaybackSessionSnapshot) {
        guard session.queue.indices.contains(session.currentIndex) else { return }
        recovery.wantsPlayback = false

        resourceBox.replaceResolveTask(nil)
        resourceBox.replaceSeekTimeoutTask(nil)
        prefetcher.invalidateAll()
        audioFileCache.cancelPrefetch()
        playbackGeneration &+= 1
        pendingSeekTarget = nil
        seekGeneration &+= 1

        clearCurrentPlayerItem()
        player.pause()

        let track = session.queue[session.currentIndex]
        let clampedPosition: TimeInterval
        if track.duration > 0 {
            clampedPosition = min(max(0, session.position), track.duration)
        } else {
            clampedPosition = max(0, session.position)
        }

        timeStore.currentTime = clampedPosition
        timeStore.duration = track.duration
        timeStore.bufferedTime = 0
        isActivelyPlayingAudio = false

        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: .paused(track),
                currentTrack: track,
                currentStream: nil,
                queue: session.queue,
                currentIndex: session.currentIndex,
                currentTime: clampedPosition,
                duration: track.duration,
                bufferedTime: 0,
                volume: player.volume,
                queueMode: session.queueMode
            )
        }

        logger.info(
            category: .audio,
            "Restored paused playback session checkpoint",
            metadata: [
                "trackId": track.id,
                "positionSec": String(format: "%.1f", clampedPosition),
                "queueCount": "\(session.queue.count)"
            ]
        )
    }

    public func play(track: Track) {
        ensureNormalVolumeIfMuted(reason: "play(track:)")

        if let existingIndex = snapshot.queue.firstIndex(where: { $0.id == track.id }) {
            updateSnapshot { state in
                state = PlaybackSnapshot(
                    status: state.status,
                    currentTrack: track,
                    currentStream: nil,
                    queue: state.queue,
                    currentIndex: existingIndex,
                    currentTime: 0,
                    duration: track.duration,
                    bufferedTime: 0,
                    volume: player.volume,
                    queueMode: state.queueMode
                )
            }
            startPlayback(for: track, atIndex: existingIndex)
        } else {
            var newQueue = snapshot.queue
            let insertIndex: Int
            if let currentIndex = snapshot.currentIndex, currentIndex < newQueue.count {
                insertIndex = currentIndex + 1
                newQueue.insert(track, at: insertIndex)
            } else {
                insertIndex = newQueue.count
                newQueue.append(track)
            }
            play(tracks: newQueue, startIndex: insertIndex)
        }
    }

    public func play(tracks: [Track], startIndex: Int) {
        guard !tracks.isEmpty else {
            logger.warn(category: .audio, "Ignored play(tracks:) with empty queue")
            return
        }
        ensureNormalVolumeIfMuted(reason: "play(tracks:)")

        let clampedIndex = max(0, min(startIndex, tracks.count - 1))
        let targetTrack = tracks[clampedIndex]

        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: .resolvingStream(targetTrack),
                currentTrack: targetTrack,
                currentStream: nil,
                queue: tracks,
                currentIndex: clampedIndex,
                currentTime: 0,
                duration: targetTrack.duration,
                bufferedTime: 0,
                volume: player.volume,
                queueMode: state.queueMode
            )
        }

        startPlayback(for: targetTrack, atIndex: clampedIndex)
    }

    public func enqueue(_ track: Track) {
        var updatedQueue = snapshot.queue
        updatedQueue.append(track)
        let shouldStartImmediately = snapshot.currentTrack == nil

        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: state.status,
                currentTrack: state.currentTrack,
                currentStream: state.currentStream,
                queue: updatedQueue,
                currentIndex: state.currentIndex,
                currentTime: state.currentTime,
                duration: state.duration,
                bufferedTime: state.bufferedTime,
                volume: state.volume,
                queueMode: state.queueMode
            )
        }

        logger.info(
            category: .audio,
            "Enqueued track",
            metadata: ["trackId": track.id, "queueCount": "\(updatedQueue.count)"]
        )
        persistSessionCheckpoint(force: true)

        if shouldStartImmediately {
            play(tracks: updatedQueue, startIndex: 0)
        }
    }

    /// Inserts a track immediately after the currently playing track without interrupting playback.
    /// If nothing is playing yet, starts playing the track immediately.
    public func insertNext(_ track: Track) {
        guard let currentTrack = snapshot.currentTrack,
              let currentIndex = snapshot.currentIndex else {
            play(track: track)
            return
        }

        if currentTrack.id == track.id {
            return
        }

        var updatedQueue = snapshot.queue
        var adjustedCurrentIndex = currentIndex

        if let existingIndex = updatedQueue.firstIndex(where: { $0.id == track.id }) {
            updatedQueue.remove(at: existingIndex)
            if existingIndex < adjustedCurrentIndex {
                adjustedCurrentIndex -= 1
            }
        }

        let insertIndex = min(adjustedCurrentIndex + 1, updatedQueue.count)
        updatedQueue.insert(track, at: insertIndex)

        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: state.status,
                currentTrack: state.currentTrack,
                currentStream: state.currentStream,
                queue: updatedQueue,
                currentIndex: adjustedCurrentIndex,
                currentTime: state.currentTime,
                duration: state.duration,
                bufferedTime: state.bufferedTime,
                volume: state.volume,
                queueMode: state.queueMode
            )
        }

        logger.info(
            category: .audio,
            "Inserted track as play next",
            metadata: ["trackId": track.id, "insertIndex": "\(insertIndex)", "queueCount": "\(updatedQueue.count)"]
        )
        persistSessionCheckpoint(force: true)
    }

    public func removeFromQueue(at index: Int) {
        var updatedQueue = snapshot.queue
        guard updatedQueue.indices.contains(index) else { return }

        let removedTrack = updatedQueue.remove(at: index)
        let currentIndex = snapshot.currentIndex

        logger.info(
            category: .audio,
            "Removed track from queue",
            metadata: ["trackId": removedTrack.id, "index": "\(index)"]
        )

        if updatedQueue.isEmpty {
            clearQueue()
            return
        }

        if currentIndex == index {
            let nextIndex = min(index, updatedQueue.count - 1)
            play(tracks: updatedQueue, startIndex: nextIndex)
            return
        }

        let adjustedCurrentIndex: Int?
        if let currentIndex {
            adjustedCurrentIndex = index < currentIndex ? currentIndex - 1 : currentIndex
        } else {
            adjustedCurrentIndex = nil
        }

        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: state.status,
                currentTrack: state.currentTrack,
                currentStream: state.currentStream,
                queue: updatedQueue,
                currentIndex: adjustedCurrentIndex,
                currentTime: state.currentTime,
                duration: state.duration,
                bufferedTime: state.bufferedTime,
                volume: state.volume,
                queueMode: state.queueMode
            )
        }
        persistSessionCheckpoint(force: true)
    }

    public func clearQueue() {
        recovery.wantsPlayback = false
        resourceBox.replaceResolveTask(nil)
        resourceBox.replaceSeekTimeoutTask(nil)
        prefetcher.invalidateAll()
        audioFileCache.cancelPrefetch()
        playbackGeneration &+= 1
        pendingSeekTarget = nil
        seekGeneration &+= 1

        clearCurrentPlayerItem()
        player.pause()
        nowPlayingController.clear()

        timeStore.currentTime = 0
        timeStore.duration = 0
        timeStore.bufferedTime = 0
        isActivelyPlayingAudio = false

        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: .idle,
                currentTrack: nil,
                currentStream: nil,
                queue: [],
                currentIndex: nil,
                currentTime: 0,
                duration: 0,
                bufferedTime: 0,
                volume: player.volume,
                queueMode: state.queueMode
            )
        }
        onSessionPersistenceHint?(nil)

        logger.info(category: .audio, "Cleared playback queue and stopped player")
    }

    public func togglePlayPause() {
        switch snapshot.status {
        case .playing, .buffering:
            pause()
        default:
            resume()
        }
    }

    public func pause() {
        recovery.wantsPlayback = false
        player.pause()
        isActivelyPlayingAudio = false
        wasPlayingBeforeInterruption = false

        guard let track = snapshot.currentTrack else { return }
        let exactTime = precisePlaybackTime()
        timeStore.currentTime = exactTime
        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: .paused(track),
                currentTrack: track,
                currentStream: state.currentStream,
                queue: state.queue,
                currentIndex: state.currentIndex,
                currentTime: exactTime,
                duration: timeStore.duration > 0 ? timeStore.duration : state.duration,
                bufferedTime: timeStore.bufferedTime,
                volume: player.volume,
                queueMode: state.queueMode
            )
        }
        logger.logPlayerEvent(event: "pause", trackID: track.id)
        persistSessionCheckpoint(force: true)
    }

    public func resume() {
        recovery.wantsPlayback = true
        if recovery.waiting || player.status == .failed {
            recovery = MediaRecoveryPolicy()
            recovery.wantsPlayback = true
            handleMediaServicesReset()
            return
        }
        ensureNormalVolumeIfMuted(reason: "manual resume")

        guard let track = snapshot.currentTrack else {
            if !snapshot.queue.isEmpty {
                play(tracks: snapshot.queue, startIndex: snapshot.currentIndex ?? 0)
            }
            return
        }

        if player.currentItem == nil {
            if let index = snapshot.currentIndex {
                let resumePos = max(0, max(timeStore.currentTime, snapshot.currentTime))
                startPlayback(for: track, atIndex: index, resumeTime: resumePos, autoPlay: true)
            }
            return
        }

        activateAudioSessionIfNeeded()
        player.play()
        isActivelyPlayingAudio = (player.timeControlStatus == .playing)
        let exactTime = precisePlaybackTime()
        timeStore.currentTime = exactTime
        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: .playing(track),
                currentTrack: track,
                currentStream: state.currentStream,
                queue: state.queue,
                currentIndex: state.currentIndex,
                currentTime: exactTime,
                duration: timeStore.duration > 0 ? timeStore.duration : state.duration,
                bufferedTime: timeStore.bufferedTime,
                volume: player.volume,
                queueMode: state.queueMode
            )
        }
        logger.logPlayerEvent(event: "resume", trackID: track.id)
    }

    public func stop() {
        prefetcher.pauseForBuffering()
        audioFileCache.cancelPrefetch()
        recovery.wantsPlayback = false
        resourceBox.replaceResolveTask(nil)
        resourceBox.replaceSeekTimeoutTask(nil)
        playbackGeneration &+= 1
        pendingSeekTarget = nil
        seekGeneration &+= 1
        isActivelyPlayingAudio = false

        clearCurrentPlayerItem()
        player.pause()
        nowPlayingController.clear()

        timeStore.currentTime = 0
        timeStore.duration = 0
        timeStore.bufferedTime = 0

        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: .idle,
                currentTrack: nil,
                currentStream: nil,
                queue: state.queue,
                currentIndex: nil,
                currentTime: 0,
                duration: 0,
                bufferedTime: 0,
                volume: player.volume,
                queueMode: state.queueMode
            )
        }

        logger.logPlayerEvent(event: "stop", detail: "Playback stopped")
    }

    public func next() {
        advanceToNext(autoTriggered: false)
    }

    /// Returns the live hardware playback position directly from `AVPlayer` (or the locked seek target
    /// while an asynchronous seek is still in flight). `AVPlayer.currentTime()` already tracks the
    /// synchronized audio render clock, so hardware `outputLatency` is NOT subtracted manually.
    public func precisePlaybackTime() -> TimeInterval {
        if recovery.waiting { return pendingSeekTarget ?? timeStore.currentTime }
        if let locked = pendingSeekTarget {
            return locked
        }
        if player.currentItem != nil {
            let live = CMTimeGetSeconds(player.currentTime())
            if live.isFinite && live >= 0 {
                return live
            }
        }
        return timeStore.currentTime
    }

    public func previous() {
        guard !snapshot.queue.isEmpty else { return }

        if precisePlaybackTime() > 3.0, snapshot.currentTrack != nil {
            seek(to: 0)
            if !snapshot.isPlaying {
                resume()
            }
            return
        }

        let currentIndex = snapshot.currentIndex ?? 0
        let targetIndex: Int
        if snapshot.queueMode == .shuffle && snapshot.queue.count > 1 {
            targetIndex = randomQueueIndex(excluding: currentIndex, count: snapshot.queue.count)
        } else {
            targetIndex = (currentIndex - 1 + snapshot.queue.count) % snapshot.queue.count
        }
        play(tracks: snapshot.queue, startIndex: targetIndex)
    }

    public func seek(to time: TimeInterval) {
        seek(to: time, source: "transport")
    }

    func seek(to time: TimeInterval, source: String) {
        guard !recovery.waiting else { return }
        let effectiveDuration = max(timeStore.duration, snapshot.duration)
        let clamped = max(0, effectiveDuration > 0 ? min(time, effectiveDuration) : time)
        guard time.isFinite, seekGate.accept(clamped, pending: pendingSeekTarget,
              now: ProcessInfo.processInfo.systemUptime) else { return }
        let targetCMTime = CMTime(seconds: clamped, preferredTimescale: 600)
        let seekTolerance = CMTime(seconds: 0.03, preferredTimescale: 600)

        // If a background lossless download finished while this track was streaming remotely,
        // seamlessly switch to the local file asset for 0ms frame-accurate seeking.
        if let currentTrack = snapshot.currentTrack,
           let currentStream = snapshot.currentStream,
           !currentStream.url.isFileURL,
           let ext = currentStream.fileExtension,
           ext.lowercased() == "flac" || currentStream.quality == .lossless || currentStream.quality == .hiRes,
           let localURL = audioFileCache.cachedFileURL(
               forTrackID: currentTrack.id,
               quality: currentStream.quality,
               fileExtension: ext
           ) {
            let wasPlaying = snapshot.isPlaying || isActivelyPlayingAudio
            resourceBox.replaceSeekTimeoutTask(nil)
            playbackGeneration &+= 1
            clearCurrentPlayerItem()

            let localStream = PlayableStream(
                trackID: currentTrack.id,
                platform: currentStream.platform,
                url: localURL,
                quality: currentStream.quality,
                isTrial: currentStream.isTrial,
                bitrateKbps: currentStream.bitrateKbps,
                fileExtension: currentStream.fileExtension,
                contentLengthBytes: currentStream.contentLengthBytes,
                expiresAt: nil,
                requestHeaders: [:]
            )
            let localAsset = AVURLAsset(
                url: localURL,
                options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
            )
            pendingSeekTarget = nil
            seekGeneration &+= 1
            timeStore.currentTime = clamped

            logger.info(
                category: .audio,
                "Upgraded active FLAC stream to local audio cache on seek",
                metadata: [
                    "trackId": currentTrack.id,
                    "targetSec": String(format: "%.2f", clamped)
                ]
            )

            beginAssetPlayback(
                track: currentTrack,
                stream: localStream,
                prebuiltAsset: localAsset,
                expectedGeneration: playbackGeneration,
                resumeTime: clamped,
                autoPlay: wasPlaying
            )
            onSeekPerformed?(clamped, wasPlaying)
            persistSessionCheckpoint(force: true)
            return
        }

        seekStartUptime = ProcessInfo.processInfo.systemUptime
        pendingSeekTarget = clamped
        seekGeneration &+= 1
        let expectedSeekGen = seekGeneration
        timeStore.currentTime = clamped
        onSeekPerformed?(clamped, isActivelyPlayingAudio)

        // Safety timeout: never leave `pendingSeekTarget` locked indefinitely if rapid seek cancels or CDN stalls.
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.seekGeneration == expectedSeekGen,
                      self.pendingSeekTarget != nil else { return }
                let seekDurationMs = Int(((ProcessInfo.processInfo.systemUptime - self.seekStartUptime) * 1000).rounded())
                self.pendingSeekTarget = nil
                let live = CMTimeGetSeconds(self.player.currentTime())
                let actualSec = (live.isFinite && live >= 0) ? live : clamped
                self.timeStore.currentTime = actualSec
                self.logger.warn(
                    category: .audio,
                    "Seek completion timeout (1.5s); auto-unlocked pendingSeekTarget",
                    metadata: [
                        "targetSec": String(format: "%.2f", clamped),
                        "actualSec": String(format: "%.2f", actualSec),
                        "seekDurationMs": "\(seekDurationMs)",
                        "seekGen": "\(expectedSeekGen)"
                    ]
                )
                self.onSeekPerformed?(actualSec, self.isActivelyPlayingAudio)
            }
        }
        resourceBox.replaceSeekTimeoutTask(timeoutTask)

        player.seek(to: targetCMTime, toleranceBefore: seekTolerance, toleranceAfter: seekTolerance) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.seekGeneration == expectedSeekGen else { return }
                self.resourceBox.replaceSeekTimeoutTask(nil)
                self.pendingSeekTarget = nil

                let seekDurationMs = Int(((ProcessInfo.processInfo.systemUptime - self.seekStartUptime) * 1000).rounded())
                let live = CMTimeGetSeconds(self.player.currentTime())
                let settledTime = (live.isFinite && live >= 0) ? live : clamped
                self.timeStore.currentTime = settledTime
                self.persistSessionCheckpoint(force: true)

                self.logger.info(
                    category: .audio,
                    "Seek completed",
                    metadata: [
                        "finished": finished ? "true" : "false",
                        "targetSec": String(format: "%.2f", clamped),
                        "actualSec": String(format: "%.2f", settledTime),
                        "seekDurationMs": "\(seekDurationMs)",
                        "seekGen": "\(expectedSeekGen)"
                    ]
                )

                self.onSeekPerformed?(settledTime, self.isActivelyPlayingAudio)

                let syncedSnapshot = PlaybackSnapshot(
                    status: self.snapshot.status,
                    currentTrack: self.snapshot.currentTrack,
                    currentStream: self.snapshot.currentStream,
                    queue: self.snapshot.queue,
                    currentIndex: self.snapshot.currentIndex,
                    currentTime: settledTime,
                    duration: self.timeStore.duration > 0 ? self.timeStore.duration : self.snapshot.duration,
                    bufferedTime: self.timeStore.bufferedTime,
                    volume: self.player.volume,
                    queueMode: self.snapshot.queueMode
                )
                self.nowPlayingController.update(with: syncedSnapshot, force: true)
            }
        }

        logger.debug(
            category: .audio,
            "Seek requested",
            metadata: [
                "source": source,
                "trackId": snapshot.currentTrack?.id ?? "-",
                "targetSec": String(format: "%.2f", clamped),
                "seekGen": "\(expectedSeekGen)"
            ]
        )
    }

    public func setVolume(_ volume: Float) {
        let clamped = max(0.0, min(1.0, volume))
        player.volume = clamped
        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: state.status,
                currentTrack: state.currentTrack,
                currentStream: state.currentStream,
                queue: state.queue,
                currentIndex: state.currentIndex,
                currentTime: state.currentTime,
                duration: state.duration,
                bufferedTime: state.bufferedTime,
                volume: clamped,
                queueMode: state.queueMode
            )
        }
    }

    public func setQueueMode(_ mode: PlaybackQueueMode) {
        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: state.status,
                currentTrack: state.currentTrack,
                currentStream: state.currentStream,
                queue: state.queue,
                currentIndex: state.currentIndex,
                currentTime: state.currentTime,
                duration: state.duration,
                bufferedTime: state.bufferedTime,
                volume: state.volume,
                queueMode: mode
            )
        }
        logger.info(
            category: .audio,
            "Changed playback queue mode",
            metadata: ["mode": mode.rawValue]
        )
        persistSessionCheckpoint(force: true)
    }

    /// Re-resolves the active track's stream URL (e.g. after switching preferred audio quality)
    /// while preserving playback position and play/pause state.
    public func reloadCurrentTrackPreservingPosition() {
        guard let currentTrack = snapshot.currentTrack else { return }
        let currentIndex = snapshot.currentIndex ?? 0
        let resumeTime = max(0, precisePlaybackTime())
        let wasPlaying = snapshot.isPlaying

        logger.info(
            category: .audio,
            "Reloading current track for quality switch",
            metadata: [
                "trackId": currentTrack.id,
                "resumeSec": String(format: "%.1f", resumeTime),
                "wasPlaying": wasPlaying ? "true" : "false"
            ]
        )

        startPlayback(
            for: currentTrack,
            atIndex: currentIndex,
            resumeTime: resumeTime,
            autoPlay: wasPlaying
        )
    }

    // MARK: - Playback Pipeline & Asset Header Injection

    private func startPlayback(
        for track: Track,
        atIndex index: Int,
        resumeTime: TimeInterval = 0,
        autoPlay: Bool = true,
        recovering: Bool = false
    ) {
        if !recovering {
            if recovery.waiting || player.status == .failed { rebuildPlayer() }
            recovery = MediaRecoveryPolicy()
        }
        recovery.wantsPlayback = autoPlay
        audioFileCache.cancelPrefetch(unlessPlaying: track.id)
        prefetcher.pauseForBuffering()
        nextPrefetch = nil
        seekGate = SeekGate()
        resourceBox.replaceResolveTask(nil)
        resourceBox.replaceSeekTimeoutTask(nil)
        playbackGeneration &+= 1
        pendingSeekTarget = nil
        seekGeneration &+= 1
        let expectedGeneration = playbackGeneration

        clearCurrentPlayerItem()
        player.pause()

        timeStore.currentTime = resumeTime
        timeStore.duration = track.duration
        timeStore.bufferedTime = 0
        isActivelyPlayingAudio = false

        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: .resolvingStream(track),
                currentTrack: track,
                currentStream: nil,
                queue: state.queue,
                currentIndex: index,
                currentTime: resumeTime,
                duration: track.duration,
                bufferedTime: 0,
                volume: player.volume,
                queueMode: state.queueMode
            )
        }
        persistSessionCheckpoint(force: true)

        // Check local binary audio cache first for instant playback & frame-accurate seeking.
        if !track.rawId.hasPrefix("fixture-"),
           let cachedHit = audioFileCache.cachedFileURL(
               forTrackID: track.id,
               preferredQuality: preferredQualityProvider()
           ) {
            let localStream = PlayableStream(
                trackID: track.id,
                platform: track.platform,
                url: cachedHit.url,
                quality: cachedHit.quality,
                isTrial: false,
                bitrateKbps: nil,
                fileExtension: cachedHit.fileExtension,
                requestHeaders: [:]
            )
            let localAsset = AVURLAsset(
                url: cachedHit.url,
                options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
            )
            logger.info(
                category: .audio,
                "Playing from local audio cache",
                metadata: [
                    "trackId": track.id,
                    "fileName": cachedHit.url.lastPathComponent,
                    "quality": cachedHit.quality.displayLabel
                ]
            )
            beginAssetPlayback(
                track: track,
                stream: localStream,
                prebuiltAsset: localAsset,
                expectedGeneration: expectedGeneration,
                resumeTime: resumeTime,
                autoPlay: autoPlay
            )
            return
        }

        guard let resolver = streamResolver else {
            let error = PlaybackError.streamUnavailable(
                trackID: track.id,
                reason: "尚未配置音源直链解析器"
            )
            failPlayback(track: track, error: error)
            return
        }

        logger.logPlayerEvent(event: "resolve.start", trackID: track.id, detail: track.title)

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let startDate = Date()
            let qualityKey = self.qualityKeyProvider()
            do {
                let resolved = try await self.prefetcher.resolveOrConsume(
                    track: track,
                    qualityKey: qualityKey,
                    resolver: resolver,
                    assetBuilder: { [weak self] stream in
                        guard let self else {
                            return AVURLAsset(
                                url: stream.url,
                                options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
                            )
                        }
                        return self.makeURLAsset(for: stream)
                    }
                )
                guard !Task.isCancelled, self.playbackGeneration == expectedGeneration else { return }

                let elapsedMs = Int(Date().timeIntervalSince(startDate) * 1000)
                if resolved.fromPrefetch {
                    self.logger.info(
                        category: .audio,
                        "Consumed prefetched stream/asset",
                        metadata: [
                            "trackId": track.id,
                            "quality": resolved.stream.quality.displayLabel,
                            "host": resolved.stream.hostForLogging
                        ]
                    )
                }
                self.logger.logStreamResolution(
                    category: track.platform.logCategory,
                    track: track,
                    stream: resolved.stream,
                    durationMs: elapsedMs
                )
                self.beginAssetPlayback(
                    track: track,
                    stream: resolved.stream,
                    prebuiltAsset: resolved.asset,
                    expectedGeneration: expectedGeneration,
                    resumeTime: resumeTime,
                    autoPlay: autoPlay
                )
            } catch is CancellationError {
                return
            } catch let playbackError as PlaybackError {
                guard self.playbackGeneration == expectedGeneration else { return }
                self.failPlayback(track: track, error: playbackError)
            } catch {
                guard self.playbackGeneration == expectedGeneration else { return }
                let wrapped = PlaybackError.streamUnavailable(
                    trackID: track.id,
                    reason: error.localizedDescription
                )
                self.failPlayback(track: track, error: wrapped)
            }
        }
        resourceBox.replaceResolveTask(task)
    }

    private func beginAssetPlayback(
        track: Track,
        stream: PlayableStream,
        prebuiltAsset: AVURLAsset? = nil,
        expectedGeneration: UInt64,
        resumeTime: TimeInterval = 0,
        autoPlay: Bool = true
    ) {
        guard playbackGeneration == expectedGeneration else { return }

        activateAudioSessionIfNeeded()
        ensureNormalVolumeIfMuted(reason: "beginAssetPlayback")

        let asset = prebuiltAsset ?? makeURLAsset(for: stream)
        let item = AVPlayerItem(asset: asset)
        currentItemID = track.id

        observePlayerItem(item, for: track, expectedGeneration: expectedGeneration)
        player.replaceCurrentItem(with: item)

        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: autoPlay && recovery.wantsPlayback ? .loading(track) : .paused(track),
                currentTrack: track,
                currentStream: stream,
                queue: state.queue,
                currentIndex: state.currentIndex,
                currentTime: resumeTime,
                duration: track.duration,
                bufferedTime: 0,
                volume: player.volume,
                queueMode: state.queueMode
            )
        }

        if resumeTime > 0.05 {
            let targetCMTime = CMTime(seconds: resumeTime, preferredTimescale: 600)
            let tolerance = stream.url.isFileURL
                ? CMTime.zero
                : CMTime(seconds: 0.03, preferredTimescale: 600)
            player.seek(to: targetCMTime, toleranceBefore: tolerance, toleranceAfter: tolerance)
        }

        if autoPlay && recovery.wantsPlayback {
            player.play()
        } else {
            player.pause()
        }
        nowPlayingController.update(with: snapshot, force: true)
    }

    /// Creates an `AVURLAsset` with `AVURLAssetPreferPreciseDurationAndTimingKey` enabled and injects
    /// CDN anti-hotlinking headers (`User-Agent`, `Referer`, etc.) for remote streams.
    private func makeURLAsset(for stream: PlayableStream) -> AVURLAsset {
        var options: [String: Any] = [
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ]
        if !stream.url.isFileURL && !stream.requestHeaders.isEmpty {
            options[Self.httpHeaderFieldsKey] = stream.requestHeaders
        }

        if stream.url.isFileURL {
            return AVURLAsset(url: stream.url, options: options)
        }

        var metadata: [String: String] = [
            "trackId": stream.trackID,
            "host": stream.hostForLogging
        ]

        let safeHeaderKeys = stream.requestHeaders.keys
            .filter { !isSensitiveHeaderName($0) }
            .sorted()
        metadata["headerKeys"] = safeHeaderKeys.isEmpty ? "<none>" : safeHeaderKeys.joined(separator: ",")

        if let ua = headerValue(named: "User-Agent", in: stream.requestHeaders) {
            metadata["userAgent"] = ua
        }
        if let referer = headerValue(named: "Referer", in: stream.requestHeaders) {
            metadata["referer"] = referer
        }
        let redactedSensitiveKeys = stream.requestHeaders.keys
            .filter { isSensitiveHeaderName($0) }
            .sorted()
        if !redactedSensitiveKeys.isEmpty {
            metadata["sensitiveHeaderKeys"] = redactedSensitiveKeys.joined(separator: ",")
        }

        logger.info(
            category: .audio,
            "Prepared AVURLAsset with custom HTTP headers",
            metadata: metadata
        )

        return AVURLAsset(url: stream.url, options: options)
    }

    private func isSensitiveHeaderName(_ key: String) -> Bool {
        let lower = key.lowercased()
        return lower.contains("cookie")
            || lower.contains("authorization")
            || lower.contains("token")
            || lower.contains("keyst")
            || lower.contains("secret")
    }

    private func headerValue(named name: String, in headers: [String: String]) -> String? {
        let target = name.lowercased()
        return headers.first { $0.key.lowercased() == target }?.value
    }

    // MARK: - Audio Session & System Interruptions

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            isAudioSessionConfigured = true
            isAudioSessionActive = true
            logger.info(
                category: .audio,
                "Configured AVAudioSession (.playback) for background audio"
            )
        } catch {
            isAudioSessionConfigured = false
            isAudioSessionActive = false
            logger.logPlayerEvent(
                event: "audioSession.configureFailed",
                detail: "Failed to configure AVAudioSession",
                nsError: error as NSError
            )
        }
    }

    private func activateAudioSessionIfNeeded() {
        if isAudioSessionConfigured && isAudioSessionActive {
            return
        }
        let session = AVAudioSession.sharedInstance()
        do {
            if !isAudioSessionConfigured {
                try session.setCategory(.playback, mode: .default, options: [])
                isAudioSessionConfigured = true
            }
            try session.setActive(true)
            isAudioSessionActive = true
        } catch {
            isAudioSessionActive = false
            logger.logPlayerEvent(
                event: "audioSession.activateFailed",
                detail: "Failed to activate AVAudioSession",
                nsError: error as NSError
            )
        }
    }

    private func observeSystemAudioNotifications() {
        let center = NotificationCenter.default

        let interruptionToken = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
            }
        }
        resourceBox.storeSystemNotification(interruptionToken)

        let routeToken = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleRouteChange(reasonRaw: reasonRaw)
            }
        }
        resourceBox.storeSystemNotification(routeToken)

        let resetToken = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMediaServicesReset()
            }
        }
        resourceBox.storeSystemNotification(resetToken)
    }

    private func handleAudioInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }

        switch type {
        case .began:
            recovery.wantsPlayback = false
            wasPlayingBeforeInterruption = snapshot.isPlaying
            isActivelyPlayingAudio = false
            isAudioSessionActive = false
            logger.warn(
                category: .audio,
                "Audio session interruption began",
                metadata: ["wasPlaying": wasPlayingBeforeInterruption ? "true" : "false"]
            )
            if snapshot.isPlaying {
                player.pause()
                if let track = snapshot.currentTrack {
                    updateSnapshot { state in
                        state = PlaybackSnapshot(
                            status: .paused(track),
                            currentTrack: track,
                            currentStream: state.currentStream,
                            queue: state.queue,
                            currentIndex: state.currentIndex,
                            currentTime: state.currentTime,
                            duration: state.duration,
                            bufferedTime: state.bufferedTime,
                            volume: player.volume,
                            queueMode: state.queueMode
                        )
                    }
                }
            }

        case .ended:
            let options = optionsRaw.map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            let shouldResume = options.contains(.shouldResume) && wasPlayingBeforeInterruption
            logger.info(
                category: .audio,
                "Audio session interruption ended",
                metadata: ["shouldResume": shouldResume ? "true" : "false"]
            )
            wasPlayingBeforeInterruption = false
            if shouldResume {
                resume()
            }

        @unknown default:
            break
        }
    }

    private func handleRouteChange(reasonRaw: UInt?) {
        guard let reasonRaw,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else {
            return
        }

        if reason == .oldDeviceUnavailable {
            logger.info(
                category: .audio,
                "Audio route old device unavailable (headphones disconnected); pausing"
            )
            if snapshot.isPlaying || recovery.wantsPlayback {
                pause()
            }
        }
    }

    private func handleServiceFailure(_ error: NSError?) -> Bool {
        guard MediaRecoveryPolicy.matches(error) else { return false }
        guard !recovery.waiting else { return true }
        recovery.noteFailure()
        logger.warn(category: .audio, "Media connection lost; awaiting reset notification")
        // A dead connection can report only OSStatus, without a subsequent session notification.
        recoveryFallback = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            guard let self, self.recovery.waiting else { return }
            self.handleMediaServicesReset()
        }
        return true
    }

    private func rebuildPlayer() {
        recoveryFallback?.cancel()
        recoveryFallback = nil
        pipelineID &+= 1
        playbackGeneration &+= 1
        seekGeneration &+= 1
        resourceBox.replaceResolveTask(nil)
        resourceBox.replaceSeekTimeoutTask(nil)
        resourceBox.clearPlayerObservers()
        prefetcher.invalidateAll()
        audioFileCache.cancelPrefetch()
        pendingSeekTarget = nil
        seekGate = SeekGate()
        clearCurrentPlayerItem()
        isActivelyPlayingAudio = false
        isAudioSessionConfigured = false
        isAudioSessionActive = false
        configureAudioSession()
        player = AVPlayer()
        player.automaticallyWaitsToMinimizeStalling = true
        player.volume = snapshot.volume
        observePlayerStateAndTime()
        nowPlayingController.resetMediaServices()
        logger.info(category: .audio, "Rebuilt AVPlayer after media service failure",
                    metadata: ["pipeline": String(pipelineID)])
    }

    private func handleMediaServicesReset() {
        let position = pendingSeekTarget ?? timeStore.currentTime
        let retry = recovery.consumeRetry()
        logger.info(category: .audio, "Media reset recovery",
                    metadata: ["retry": String(retry), "position": String(format: "%.2f", position)])
        rebuildPlayer()
        guard let track = snapshot.currentTrack, let index = snapshot.currentIndex,
              snapshot.queue.indices.contains(index), snapshot.queue[index].id == track.id else {
            nowPlayingController.update(with: snapshot, force: true)
            return
        }
        timeStore.currentTime = position
        timeStore.bufferedTime = 0
        if retry {
            logger.info(category: .audio, "Retrying current track once after reset", metadata: ["trackId": track.id])
            startPlayback(for: track, atIndex: index, resumeTime: position, recovering: true)
        } else {
            updateSnapshot { state in
                state = PlaybackSnapshot(status: .paused(track), currentTrack: track, currentStream: nil,
                    queue: state.queue, currentIndex: index, currentTime: position, duration: state.duration,
                    bufferedTime: 0, volume: state.volume, queueMode: state.queueMode)
            }
            nowPlayingController.update(with: snapshot, force: true)
            persistSessionCheckpoint(force: true)
        }
    }

    // MARK: - AVPlayer & AVPlayerItem Observation

    private func observePlayerStateAndTime() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        let observedPipeline = pipelineID
        let token = player.addPeriodicTimeObserver(
            forInterval: interval,
            queue: .main
        ) { [weak self] cmTime in
            let seconds = CMTimeGetSeconds(cmTime)
            Task { @MainActor [weak self] in
                guard let self, self.pipelineID == observedPipeline else { return }
                self.handlePeriodicTimeUpdate(seconds)
            }
        }

        resourceBox.storePeriodicObserver(token, on: player)

        let playerStatus = player.observe(\.status, options: [.new]) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            let error = observed.error as NSError?
            Task { @MainActor [weak self] in
                guard let self, self.pipelineID == observedPipeline else { return }
                _ = self.handleServiceFailure(error)
            }
        }
        resourceBox.storePlayerKVO(playerStatus)
        let timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] avPlayer, _ in
            let status = avPlayer.timeControlStatus
            let waitReason = avPlayer.reasonForWaitingToPlay?.rawValue
            Task { @MainActor [weak self] in
                guard let self, self.pipelineID == observedPipeline else { return }
                self.handleTimeControlStatusChange(status, waitReason: waitReason)
            }
        }
        resourceBox.storePlayerKVO(timeControlObs)
    }

    private func observePlayerItem(
        _ item: AVPlayerItem,
        for track: Track,
        expectedGeneration: UInt64
    ) {
        let statusObs = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            let itemStatus = observedItem.status
            let durationSec = CMTimeGetSeconds(observedItem.duration)
            let nsError = observedItem.error as NSError?
            let lastLogEvent = observedItem.errorLog()?.events.last
            let logDetail = lastLogEvent.map { event in
                "httpStatus=\(event.errorStatusCode) domain=\(event.errorDomain) comment=\(event.errorComment ?? "-")"
            }

            Task { @MainActor [weak self] in
                self?.handleItemStatusChange(
                    itemStatus,
                    durationSeconds: durationSec,
                    nsError: nsError,
                    errorLogDetail: logDetail,
                    track: track,
                    expectedGeneration: expectedGeneration
                )
            }
        }
        resourceBox.storeItemKVO(statusObs)

        let bufferEmptyObs = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] observedItem, _ in
            let isEmpty = observedItem.isPlaybackBufferEmpty
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == expectedGeneration, isEmpty else { return }
                self.logger.debug(
                    category: .audio,
                    "Player buffer empty",
                    metadata: ["trackId": track.id]
                )
            }
        }
        resourceBox.storeItemKVO(bufferEmptyObs)

        let keepUpObs = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] observedItem, _ in
            let likelyToKeepUp = observedItem.isPlaybackLikelyToKeepUp
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == expectedGeneration else { return }
                self.logger.debug(
                    category: .audio,
                    "Player buffer keep-up changed",
                    metadata: ["trackId": track.id, "likelyToKeepUp": likelyToKeepUp ? "true" : "false"]
                )
            }
        }
        resourceBox.storeItemKVO(keepUpObs)

        let center = NotificationCenter.default

        let endToken = center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleItemDidPlayToEnd(track: track, expectedGeneration: expectedGeneration)
            }
        }
        resourceBox.storeItemNotification(endToken)

        let failToken = center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let nsError = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            Task { @MainActor [weak self] in
                self?.handleItemFailedToPlayToEnd(
                    track: track,
                    nsError: nsError,
                    expectedGeneration: expectedGeneration
                )
            }
        }
        resourceBox.storeItemNotification(failToken)

        let stallToken = center.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == expectedGeneration else { return }
                self.logger.warn(
                    category: .audio,
                    "Player playback stalled",
                    metadata: ["trackId": track.id]
                )
                self.updateSnapshot { state in
                    state = PlaybackSnapshot(
                        status: .buffering(track),
                        currentTrack: track,
                        currentStream: state.currentStream,
                        queue: state.queue,
                        currentIndex: state.currentIndex,
                        currentTime: state.currentTime,
                        duration: state.duration,
                        bufferedTime: state.bufferedTime,
                        volume: self.player.volume,
                        queueMode: state.queueMode
                    )
                }
            }
        }
        resourceBox.storeItemNotification(stallToken)
    }

    private func handlePeriodicTimeUpdate(_ seconds: Double) {
        guard let track = snapshot.currentTrack,
              let item = player.currentItem else {
            return
        }

        // Suppress stale ticks while an asynchronous zero-tolerance seek is still settling.
        guard pendingSeekTarget == nil else {
            return
        }

        guard !recovery.waiting else { return }
        recovery.observePlayback(active: isActivelyPlayingAudio, now: ProcessInfo.processInfo.systemUptime)
        let safeCurrent = seconds.isFinite && seconds >= 0 ? seconds : timeStore.currentTime
        let rawDuration = CMTimeGetSeconds(item.duration)
        let effectiveDuration: TimeInterval
        if rawDuration.isFinite && rawDuration > 0 {
            effectiveDuration = rawDuration
        } else {
            effectiveDuration = timeStore.duration > 0 ? timeStore.duration : track.duration
        }

        var buffered = timeStore.bufferedTime
        if let firstRange = item.loadedTimeRanges.first?.timeRangeValue {
            let rangeEnd = CMTimeGetSeconds(CMTimeRangeGetEnd(firstRange))
            if rangeEnd.isFinite && rangeEnd >= 0 {
                buffered = rangeEnd
            }
        }

        timeStore.currentTime = safeCurrent
        timeStore.duration = effectiveDuration
        timeStore.bufferedTime = buffered
        onPeriodicTimeSample?(safeCurrent, isActivelyPlayingAudio)
        if isActivelyPlayingAudio { scheduleNextTrackPrefetchIfEligible() }
        persistSessionCheckpoint(force: false)

        // Broadcast full PlaybackSnapshot ONLY when duration meaningfully changes,
        // keeping high-frequency ticks isolated to `timeStore`.
        if abs(effectiveDuration - snapshot.duration) > 0.5 {
            updateSnapshot { state in
                state = PlaybackSnapshot(
                    status: state.status,
                    currentTrack: state.currentTrack,
                    currentStream: state.currentStream,
                    queue: state.queue,
                    currentIndex: state.currentIndex,
                    currentTime: safeCurrent,
                    duration: effectiveDuration,
                    bufferedTime: buffered,
                    volume: player.volume,
                    queueMode: state.queueMode
                )
            }
        }
    }

    private func handleTimeControlStatusChange(
        _ status: AVPlayer.TimeControlStatus,
        waitReason: String?
    ) {
        guard !recovery.waiting else { return }
        if status != .playing { recovery.observePlayback(active: false, now: ProcessInfo.processInfo.systemUptime) }
        let nowActivelyPlaying = (status == .playing)
        let wasActivelyPlaying = isActivelyPlayingAudio
        if nowActivelyPlaying != wasActivelyPlaying {
            isActivelyPlayingAudio = nowActivelyPlaying
        }

        guard let track = snapshot.currentTrack else { return }

        if nowActivelyPlaying && !wasActivelyPlaying {
            let live = CMTimeGetSeconds(player.currentTime())
            let actualSec = (live.isFinite && live >= 0) ? live : timeStore.currentTime
            let latencyMs = Int((AVAudioSession.sharedInstance().outputLatency * 1000).rounded())
            logger.info(
                category: .audio,
                "Player timeControlStatus -> .playing",
                metadata: [
                    "trackId": track.id,
                    "actualSec": String(format: "%.2f", actualSec),
                    "outputLatencyMs": "\(latencyMs)"
                ]
            )
            if let activeStream = snapshot.currentStream, !activeStream.url.isFileURL {
                audioFileCache.enqueueBackgroundCacheIfNeeded(track: track, stream: activeStream)
            }
            scheduleNextTrackPrefetchIfEligible()
        }

        if case .failed = snapshot.status { return }
        if case .resolvingStream = snapshot.status { return }

        let nextStatus: PlaybackStatus
        switch status {
        case .paused:
            if case .loading = snapshot.status {
                nextStatus = .loading(track)
            } else {
                nextStatus = .paused(track)
            }
        case .waitingToPlayAtSpecifiedRate:
            nextStatus = .buffering(track)
            prefetcher.pauseForBuffering()
            audioFileCache.cancelPrefetch()
            nextPrefetch = nil
            logger.debug(
                category: .audio,
                "Player waiting to play",
                metadata: [
                    "trackId": track.id,
                    "reason": waitReason ?? "unknown"
                ]
            )
        case .playing:
            nextStatus = .playing(track)
        @unknown default:
            return
        }

        guard nextStatus != snapshot.status else { return }
        let liveTime = precisePlaybackTime()
        timeStore.currentTime = liveTime
        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: nextStatus,
                currentTrack: state.currentTrack,
                currentStream: state.currentStream,
                queue: state.queue,
                currentIndex: state.currentIndex,
                currentTime: liveTime,
                duration: timeStore.duration > 0 ? timeStore.duration : state.duration,
                bufferedTime: timeStore.bufferedTime,
                volume: player.volume,
                queueMode: state.queueMode
            )
        }
    }

    private func handleItemStatusChange(
        _ status: AVPlayerItem.Status,
        durationSeconds: Double,
        nsError: NSError?,
        errorLogDetail: String?,
        track: Track,
        expectedGeneration: UInt64
    ) {
        guard playbackGeneration == expectedGeneration else { return }

        switch status {
        case .unknown:
            break
        case .readyToPlay:
            let validDuration = durationSeconds.isFinite && durationSeconds > 0 ? durationSeconds : track.duration
            timeStore.duration = validDuration
            logger.logPlayerEvent(
                event: "item.readyToPlay",
                trackID: track.id,
                detail: String(format: "duration=%.2fs", validDuration)
            )
            updateSnapshot { state in
                state = PlaybackSnapshot(
                    status: player.timeControlStatus == .playing ? .playing(track) : state.status,
                    currentTrack: track,
                    currentStream: state.currentStream,
                    queue: state.queue,
                    currentIndex: state.currentIndex,
                    currentTime: state.currentTime,
                    duration: validDuration,
                    bufferedTime: state.bufferedTime,
                    volume: player.volume,
                    queueMode: state.queueMode
                )
            }
        case .failed:
            let domain = nsError?.domain ?? "AVPlayerItem"
            let code = nsError?.code ?? -1
            let desc = nsError?.localizedDescription ?? "Unknown AVPlayerItem failure"
            logger.logPlayerEvent(
                event: "item.failed",
                trackID: track.id,
                detail: errorLogDetail,
                nsError: nsError
            )
            if handleServiceFailure(nsError) { return }
            failPlayback(
                track: track,
                error: .playerFailed(domain: domain, code: code, description: desc)
            )
        @unknown default:
            break
        }
    }

    private func handleItemDidPlayToEnd(track: Track, expectedGeneration: UInt64) {
        guard playbackGeneration == expectedGeneration, !recovery.waiting else { return }

        logger.logPlayerEvent(event: "item.didPlayToEnd", trackID: track.id)

        // Allow SleepTimerManager ("播完当前曲目") to intercept before auto-advancing.
        if let onTrackDidFinish {
            onTrackDidFinish()
            if !snapshot.isPlaying && player.timeControlStatus == .paused {
                return
            }
        }

        advanceToNext(autoTriggered: true)
    }

    private func handleItemFailedToPlayToEnd(
        track: Track,
        nsError: NSError?,
        expectedGeneration: UInt64
    ) {
        guard playbackGeneration == expectedGeneration else { return }
        logger.logPlayerEvent(
            event: "item.failedToPlayToEnd",
            trackID: track.id,
            nsError: nsError
        )
        if handleServiceFailure(nsError) { return }
        let domain = nsError?.domain ?? "AVPlayerItem"
        let code = nsError?.code ?? -1
        let desc = nsError?.localizedDescription ?? "Failed to play to end time"
        failPlayback(track: track, error: .playerFailed(domain: domain, code: code, description: desc))
    }

    // MARK: - Helpers

    private func advanceToNext(autoTriggered: Bool) {
        guard !snapshot.queue.isEmpty else { return }

        if autoTriggered && snapshot.queueMode == .repeatOne,
           let currentIndex = snapshot.currentIndex,
           snapshot.queue.indices.contains(currentIndex) {
            play(tracks: snapshot.queue, startIndex: currentIndex)
            return
        }

        let currentIndex = snapshot.currentIndex ?? 0
        switch snapshot.queueMode {
        case .repeatOne, .sequential:
            if currentIndex + 1 < snapshot.queue.count {
                play(tracks: snapshot.queue, startIndex: currentIndex + 1)
            } else if !autoTriggered && snapshot.queue.count > 1 {
                play(tracks: snapshot.queue, startIndex: 0)
            } else {
                pause()
                seek(to: 0)
            }
        case .shuffle:
            if snapshot.queue.count == 1 {
                if autoTriggered {
                    pause()
                    seek(to: 0)
                } else {
                    play(tracks: snapshot.queue, startIndex: 0)
                }
            } else {
                let nextIndex = randomQueueIndex(excluding: currentIndex, count: snapshot.queue.count)
                play(tracks: snapshot.queue, startIndex: nextIndex)
            }
        }
    }

    private func randomQueueIndex(excluding current: Int, count: Int) -> Int {
        guard count > 1 else { return 0 }
        var candidate = Int.random(in: 0..<count)
        if candidate == current {
            candidate = (current + 1) % count
        }
        return candidate
    }

    private func clearCurrentPlayerItem() {
        resourceBox.clearItemObservers()

        player.replaceCurrentItem(with: nil)
        currentItemID = nil
    }

    private func failPlayback(track: Track, error: PlaybackError) {
        recovery.wantsPlayback = false
        player.pause()
        isActivelyPlayingAudio = false
        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: .failed(track, error),
                currentTrack: track,
                currentStream: state.currentStream,
                queue: state.queue,
                currentIndex: state.currentIndex,
                currentTime: state.currentTime,
                duration: state.duration,
                bufferedTime: state.bufferedTime,
                volume: player.volume,
                queueMode: state.queueMode
            )
        }
        nowPlayingController.update(with: snapshot, force: true)
    }

    private func ensureNormalVolumeIfMuted(reason: String) {
        guard player.volume <= 0.05 else { return }
        player.volume = Self.normalPlaybackVolume
        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: state.status,
                currentTrack: state.currentTrack,
                currentStream: state.currentStream,
                queue: state.queue,
                currentIndex: state.currentIndex,
                currentTime: state.currentTime,
                duration: state.duration,
                bufferedTime: state.bufferedTime,
                volume: Self.normalPlaybackVolume,
                queueMode: state.queueMode
            )
        }
        logger.info(
            category: .audio,
            "Restored player volume to 1.0 before playback",
            metadata: ["reason": reason]
        )
    }

    private func scheduleNextTrackPrefetchIfEligible() {
        guard let resolver = streamResolver, snapshot.queueMode == .sequential,
              let currentIndex = snapshot.currentIndex, snapshot.queue.indices.contains(currentIndex + 1) else {
            if nextPrefetch != nil {
                nextPrefetch = nil
                prefetcher.pauseForBuffering()
                audioFileCache.cancelPrefetch()
            }
            return
        }
        let nextIndex = currentIndex + 1

        let nextTrack = snapshot.queue[nextIndex]
        let window = NextTrackWindow.current(position: timeStore.currentTime, duration: timeStore.duration)
        let now = ProcessInfo.processInfo.systemUptime
        if let last = nextPrefetch, last.id == nextTrack.id,
           last.window == window, now < last.checkAfter { return }

        // Resolve early in memory. Only spend bandwidth on a complete file in the second half.
        if nextPrefetch?.id != nextTrack.id { audioFileCache.cancelPrefetch() }
        let busy = audioFileCache.hasActiveDownload
        nextPrefetch = (nextTrack.id, window, now + (busy && window != .warm ? 8 : 60))
        guard audioFileCache.cachedFileURL(forTrackID: nextTrack.id, preferredQuality: preferredQualityProvider()) == nil else {
            nextPrefetch?.checkAfter = now + 60
            return
        }
        let expectedGeneration = playbackGeneration
        let quality = qualityKeyProvider()
        prefetcher.scheduleNextTrackPrefetch(
            track: nextTrack,
            qualityKey: quality,
            resolver: resolver,
            assetBuilder: { [weak self] stream in
                self?.makeURLAsset(for: stream) ?? AVURLAsset(
                    url: stream.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
                )
            },
            onReady: { [weak self] stream in
                guard let self, self.playbackGeneration == expectedGeneration,
                      self.qualityKeyProvider() == quality, self.isActivelyPlayingAudio,
                      self.snapshot.queueMode == .sequential, self.snapshot.currentIndex == currentIndex,
                      self.snapshot.queue.indices.contains(nextIndex), self.snapshot.queue[nextIndex].id == nextTrack.id,
                      window != .warm, !stream.isExpired else { return }
                self.audioFileCache.enqueueBackgroundCacheIfNeeded(track: nextTrack, stream: stream, onlyIfIdle: true)
            }
        )
    }

    private func persistSessionCheckpoint(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if !force && (now - lastCheckpointSaveUptime) < 10.0 {
            return
        }
        guard let session = currentSessionSnapshot() else { return }
        lastCheckpointSaveUptime = now
        onSessionPersistenceHint?(session)
    }

    private func updateSnapshot(_ mutate: (inout PlaybackSnapshot) -> Void) {
        var copy = snapshot
        mutate(&copy)
        snapshot = copy
    }
}
