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

    func cleanupAll() {
        lock.lock()
        let task = resolveTask
        let timeoutTask = seekTimeoutTask
        let sysTokens = systemNotifications
        let itmTokens = itemNotifications
        let pKVOs = playerKVOs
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
        for obs in pKVOs + iKVOs {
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
    @Published public private(set) var isActivelyPlayingAudio: Bool = false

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

    private let snapshotSubject = CurrentValueSubject<PlaybackSnapshot, Never>(.empty)
    private let player: AVPlayer
    private let logger: AppLogger
    private let nowPlayingController: NowPlayingController
    private let resourceBox = EngineResourceBox()

    private var streamResolver: StreamURLResolver?
    private var playbackGeneration: UInt64 = 0
    private var pendingSeekTarget: TimeInterval? = nil
    private var seekGeneration: UInt64 = 0
    private var timeObserverToken: Any?

    private var currentItemID: String?
    private var wasPlayingBeforeInterruption = false
    private var isAudioSessionConfigured = false

    public init(
        logger: AppLogger = .shared,
        nowPlayingController: NowPlayingController? = nil
    ) {
        self.logger = logger
        self.player = AVPlayer()
        self.player.automaticallyWaitsToMinimizeStalling = true
        self.player.volume = Self.normalPlaybackVolume
        self.nowPlayingController = nowPlayingController ?? NowPlayingController(logger: logger)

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
    }

    public func clearQueue() {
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
                queue: [],
                currentIndex: nil,
                currentTime: 0,
                duration: 0,
                bufferedTime: 0,
                volume: player.volume,
                queueMode: state.queueMode
            )
        }

        logger.info(category: .audio, "Cleared playback queue and stopped player")
    }

    public func togglePlayPause() {
        if snapshot.isPlaying {
            pause()
        } else {
            resume()
        }
    }

    public func pause() {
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
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.nowPlayingController.update(with: self.snapshot, force: true)
        }
        logger.logPlayerEvent(event: "pause", trackID: track.id)
    }

    public func resume() {
        ensureNormalVolumeIfMuted(reason: "manual resume")

        guard let track = snapshot.currentTrack else {
            if !snapshot.queue.isEmpty {
                play(tracks: snapshot.queue, startIndex: snapshot.currentIndex ?? 0)
            }
            return
        }

        if player.currentItem == nil {
            if let index = snapshot.currentIndex {
                startPlayback(for: track, atIndex: index)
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
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.nowPlayingController.update(with: self.snapshot, force: true)
        }
        logger.logPlayerEvent(event: "resume", trackID: track.id)
    }

    public func stop() {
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
    /// while an asynchronous seek is still in flight), optionally subtracting clamped hardware output latency
    /// (e.g. Bluetooth / AirPods) during active audio rendering so lyrics stay aligned with what the user hears.
    public func precisePlaybackTime(compensatingOutputLatency: Bool = false) -> TimeInterval {
        if let locked = pendingSeekTarget {
            return locked
        }
        var position = timeStore.currentTime
        if player.currentItem != nil {
            let live = CMTimeGetSeconds(player.currentTime())
            if live.isFinite && live >= 0 {
                position = live
            }
        }
        if compensatingOutputLatency && isActivelyPlayingAudio {
            let rawLatency = AVAudioSession.sharedInstance().outputLatency
            let clampedLatency = min(max(rawLatency, 0.0), 0.35)
            return max(0, position - clampedLatency)
        }
        return position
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
        let effectiveDuration = max(timeStore.duration, snapshot.duration)
        let clamped = max(0, effectiveDuration > 0 ? min(time, effectiveDuration) : time)
        let targetCMTime = CMTime(seconds: clamped, preferredTimescale: 600)
        let seekTolerance = CMTime(seconds: 0.15, preferredTimescale: 600)

        pendingSeekTarget = clamped
        seekGeneration &+= 1
        let expectedSeekGen = seekGeneration
        timeStore.currentTime = clamped

        // Safety timeout: never leave `pendingSeekTarget` locked indefinitely if rapid seek cancels or CDN stalls.
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.seekGeneration == expectedSeekGen,
                      self.pendingSeekTarget != nil else { return }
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
                        "seekGen": "\(expectedSeekGen)"
                    ]
                )
            }
        }
        resourceBox.replaceSeekTimeoutTask(timeoutTask)

        player.seek(to: targetCMTime, toleranceBefore: seekTolerance, toleranceAfter: seekTolerance) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.seekGeneration == expectedSeekGen else { return }
                self.resourceBox.replaceSeekTimeoutTask(nil)
                self.pendingSeekTarget = nil

                let live = CMTimeGetSeconds(self.player.currentTime())
                let settledTime = (live.isFinite && live >= 0) ? live : clamped
                self.timeStore.currentTime = settledTime

                self.logger.info(
                    category: .audio,
                    "Seek completed",
                    metadata: [
                        "finished": finished ? "true" : "false",
                        "targetSec": String(format: "%.2f", clamped),
                        "actualSec": String(format: "%.2f", settledTime),
                        "seekGen": "\(expectedSeekGen)"
                    ]
                )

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
        autoPlay: Bool = true
    ) {
        resourceBox.replaceResolveTask(nil)
        resourceBox.replaceSeekTimeoutTask(nil)
        playbackGeneration &+= 1
        pendingSeekTarget = nil
        seekGeneration &+= 1
        isActivelyPlayingAudio = false
        let expectedGeneration = playbackGeneration

        clearCurrentPlayerItem()
        player.pause()

        timeStore.currentTime = resumeTime
        timeStore.duration = track.duration
        timeStore.bufferedTime = 0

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

        guard let resolver = streamResolver else {
            let error = PlaybackError.streamUnavailable(
                trackID: track.id,
                reason: "尚未配置音源直链解析器"
            )
            failPlayback(track: track, error: error)
            return
        }

        logger.logPlayerEvent(event: "resolve.start", trackID: track.id, detail: track.title)

        let task = Task { [weak self] in
            let startDate = Date()
            do {
                let stream = try await resolver(track)
                guard !Task.isCancelled else { return }

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    guard self.playbackGeneration == expectedGeneration else { return }

                    let elapsedMs = Int(Date().timeIntervalSince(startDate) * 1000)
                    self.logger.logStreamResolution(
                        category: track.platform.logCategory,
                        track: track,
                        stream: stream,
                        durationMs: elapsedMs
                    )
                    self.beginAssetPlayback(
                        track: track,
                        stream: stream,
                        expectedGeneration: expectedGeneration,
                        resumeTime: resumeTime,
                        autoPlay: autoPlay
                    )
                }
            } catch is CancellationError {
                return
            } catch let playbackError as PlaybackError {
                await MainActor.run { [weak self] in
                    guard let self, self.playbackGeneration == expectedGeneration else { return }
                    self.failPlayback(track: track, error: playbackError)
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.playbackGeneration == expectedGeneration else { return }
                    let wrapped = PlaybackError.streamUnavailable(
                        trackID: track.id,
                        reason: error.localizedDescription
                    )
                    self.failPlayback(track: track, error: wrapped)
                }
            }
        }
        resourceBox.replaceResolveTask(task)
    }

    private func beginAssetPlayback(
        track: Track,
        stream: PlayableStream,
        expectedGeneration: UInt64,
        resumeTime: TimeInterval = 0,
        autoPlay: Bool = true
    ) {
        guard playbackGeneration == expectedGeneration else { return }

        activateAudioSessionIfNeeded()
        ensureNormalVolumeIfMuted(reason: "beginAssetPlayback")

        let asset = makeURLAsset(for: stream)
        let item = AVPlayerItem(asset: asset)
        currentItemID = track.id

        observePlayerItem(item, for: track, expectedGeneration: expectedGeneration)
        player.replaceCurrentItem(with: item)

        updateSnapshot { state in
            state = PlaybackSnapshot(
                status: autoPlay ? .loading(track) : .paused(track),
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

        if resumeTime > 1.0 {
            let targetCMTime = CMTime(seconds: resumeTime, preferredTimescale: 600)
            let seekTolerance = CMTime(seconds: 0.15, preferredTimescale: 600)
            player.seek(to: targetCMTime, toleranceBefore: seekTolerance, toleranceAfter: seekTolerance)
        }

        if autoPlay {
            player.play()
        } else {
            player.pause()
        }
        nowPlayingController.update(with: snapshot, force: true)
    }

    /// Creates an `AVURLAsset` and injects CDN anti-hotlinking headers (`User-Agent`, `Referer`, etc.).
    private func makeURLAsset(for stream: PlayableStream) -> AVURLAsset {
        var options: [String: Any] = [:]
        if !stream.requestHeaders.isEmpty {
            options[Self.httpHeaderFieldsKey] = stream.requestHeaders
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

        return AVURLAsset(url: stream.url, options: options.isEmpty ? nil : options)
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
            logger.info(
                category: .audio,
                "Configured AVAudioSession (.playback) for background audio"
            )
        } catch {
            isAudioSessionConfigured = false
            logger.logPlayerEvent(
                event: "audioSession.configureFailed",
                detail: "Failed to configure AVAudioSession",
                nsError: error as NSError
            )
        }
    }

    private func activateAudioSessionIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        do {
            if !isAudioSessionConfigured {
                try session.setCategory(.playback, mode: .default, options: [])
                isAudioSessionConfigured = true
            }
            try session.setActive(true)
        } catch {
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
            wasPlayingBeforeInterruption = snapshot.isPlaying
            isActivelyPlayingAudio = false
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
            if snapshot.isPlaying {
                pause()
            }
        }
    }

    private func handleMediaServicesReset() {
        logger.warn(category: .audio, "Media services were reset; reconfiguring AVAudioSession")
        isAudioSessionConfigured = false
        configureAudioSession()
    }

    // MARK: - AVPlayer & AVPlayerItem Observation

    private func observePlayerStateAndTime() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: interval,
            queue: .main
        ) { [weak self] cmTime in
            let seconds = CMTimeGetSeconds(cmTime)
            Task { @MainActor [weak self] in
                self?.handlePeriodicTimeUpdate(seconds)
            }
        }

        let timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] avPlayer, _ in
            let status = avPlayer.timeControlStatus
            let waitReason = avPlayer.reasonForWaitingToPlay?.rawValue
            Task { @MainActor [weak self] in
                self?.handleTimeControlStatusChange(status, waitReason: waitReason)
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
            failPlayback(
                track: track,
                error: .playerFailed(domain: domain, code: code, description: desc)
            )
        @unknown default:
            break
        }
    }

    private func handleItemDidPlayToEnd(track: Track, expectedGeneration: UInt64) {
        guard playbackGeneration == expectedGeneration else { return }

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

    private func updateSnapshot(_ mutate: (inout PlaybackSnapshot) -> Void) {
        var copy = snapshot
        mutate(&copy)
        snapshot = copy
    }
}
