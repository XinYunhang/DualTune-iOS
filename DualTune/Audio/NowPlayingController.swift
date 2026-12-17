import Foundation
import MediaPlayer
import UIKit

private final class ArtworkTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func replace(_ newTask: Task<Void, Never>?) {
        lock.lock()
        let previous = task
        task = newTask
        lock.unlock()
        previous?.cancel()
    }
}

/// Synchronizes lock-screen / Control Center metadata (`MPNowPlayingInfoCenter`)
/// and remote transport controls (`MPRemoteCommandCenter`) with `AudioPlaybackEngine`.
@MainActor
public final class NowPlayingController {
    private weak var engine: (any AudioPlaybackEngine)?
    private let logger: AppLogger
    private let artworkTaskBox = ArtworkTaskBox()

    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var lastSyncedTrackID: String?
    private var lastSyncedIsPlaying: Bool?
    private var lastSyncedDuration: TimeInterval = 0
    private var lastSyncedElapsed: TimeInterval = 0
    private var lastUpdateTimestamp: Date = .distantPast
    private var latestSnapshot: PlaybackSnapshot = .empty

    private var cachedArtwork: (url: URL, size: CGSize, data: Data)?
    private var pendingArtworkURL: URL?

    public init(logger: AppLogger = .shared) {
        self.logger = logger
    }

    deinit {
        artworkTaskBox.replace(nil)
    }

    /// Binds to the playback engine and registers system remote command handlers once.
    public func attach(to engine: any AudioPlaybackEngine) {
        self.engine = engine
        configureRemoteCommandsIfNeeded()
    }

    /// Updates `MPNowPlayingInfoCenter` using throttled diffs to avoid excessive IPC traffic.
    public func update(with snapshot: PlaybackSnapshot, force: Bool = false) {
        latestSnapshot = snapshot

        guard let track = snapshot.currentTrack else {
            clear()
            return
        }

        let effectiveDuration = snapshot.duration > 0 ? snapshot.duration : track.duration
        let trackChanged = lastSyncedTrackID != track.id
        let playStateChanged = lastSyncedIsPlaying != snapshot.isPlaying
        let durationChanged = abs(lastSyncedDuration - effectiveDuration) > 0.5
        let timeJumped = abs(snapshot.currentTime - lastSyncedElapsed) > 2.0
        let intervalElapsed = Date().timeIntervalSince(lastUpdateTimestamp) >= 5.0

        if let coverURL = track.coverURL {
            if cachedArtwork?.url != coverURL && pendingArtworkURL != coverURL {
                fetchArtworkIfNeeded(for: coverURL)
            }
        } else {
            artworkTaskBox.replace(nil)
            pendingArtworkURL = nil
            cachedArtwork = nil
        }

        guard force || trackChanged || playStateChanged || durationChanged || timeJumped || intervalElapsed else {
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artistDisplay,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: max(0, effectiveDuration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, snapshot.currentTime),
            MPNowPlayingInfoPropertyPlaybackRate: snapshot.isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyIsLiveStream: false
        ]

        if let artworkCache = cachedArtwork, artworkCache.url == track.coverURL {
            let imageData = artworkCache.data
            let boundsSize = artworkCache.size
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: boundsSize) { _ in
                UIImage(data: imageData) ?? UIImage()
            }
        }

        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = snapshot.isPlaying ? .playing : .paused

        lastSyncedTrackID = track.id
        lastSyncedIsPlaying = snapshot.isPlaying
        lastSyncedDuration = effectiveDuration
        lastSyncedElapsed = snapshot.currentTime
        lastUpdateTimestamp = Date()
    }

    /// Clears lock screen metadata and cancels any in-flight artwork download.
    public func clear() {
        artworkTaskBox.replace(nil)
        pendingArtworkURL = nil

        lastSyncedTrackID = nil
        lastSyncedIsPlaying = nil
        lastSyncedDuration = 0
        lastSyncedElapsed = 0
        lastUpdateTimestamp = .distantPast

        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }

    // MARK: - Remote Command Center

    func resetMediaServices() {
        for (command, token) in commandTargets { command.removeTarget(token) }
        commandTargets.removeAll()
        clear()
        configureRemoteCommandsIfNeeded()
    }

    private func configureRemoteCommandsIfNeeded() {
        guard commandTargets.isEmpty else { return }

        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        let playToken = center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleRemotePlay()
            }
            return .success
        }
        commandTargets.append((center.playCommand, playToken))

        center.pauseCommand.isEnabled = true
        let pauseToken = center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleRemotePause()
            }
            return .success
        }
        commandTargets.append((center.pauseCommand, pauseToken))

        center.togglePlayPauseCommand.isEnabled = true
        let togglePlayPauseToken = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleRemoteToggle()
            }
            return .success
        }
        commandTargets.append((center.togglePlayPauseCommand, togglePlayPauseToken))

        center.nextTrackCommand.isEnabled = true
        let nextTrackToken = center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleRemoteNext()
            }
            return .success
        }
        commandTargets.append((center.nextTrackCommand, nextTrackToken))

        center.previousTrackCommand.isEnabled = true
        let previousTrackToken = center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleRemotePrevious()
            }
            return .success
        }
        commandTargets.append((center.previousTrackCommand, previousTrackToken))

        center.changePlaybackPositionCommand.isEnabled = true
        let changePlaybackPositionToken = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = positionEvent.positionTime
            Task { @MainActor [weak self] in
                self?.handleRemoteSeek(to: targetTime)
            }
            return .success
        }
        commandTargets.append((center.changePlaybackPositionCommand, changePlaybackPositionToken))

        logger.info(category: .audio, "Configured MPRemoteCommandCenter transport controls")
    }

    private func handleRemotePlay() {
        logger.debug(category: .audio, "Remote command received: play")
        engine?.resume()
    }

    private func handleRemotePause() {
        logger.debug(category: .audio, "Remote command received: pause")
        engine?.pause()
    }

    private func handleRemoteToggle() {
        logger.debug(category: .audio, "Remote command received: togglePlayPause")
        engine?.togglePlayPause()
    }

    private func handleRemoteNext() {
        logger.debug(category: .audio, "Remote command received: nextTrack")
        engine?.next()
    }

    private func handleRemotePrevious() {
        logger.debug(category: .audio, "Remote command received: previousTrack")
        engine?.previous()
    }

    private func handleRemoteSeek(to position: TimeInterval) {
        logger.debug(
            category: .audio,
            "Remote command received: changePlaybackPosition",
            metadata: ["positionSec": String(format: "%.2f", position)]
        )
        engine?.seek(to: position)
    }

    // MARK: - Artwork Loading

    private func fetchArtworkIfNeeded(for url: URL) {
        pendingArtworkURL = url

        let task = Task { [weak self] in
            var request = URLRequest(url: url)
            request.timeoutInterval = 10

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard !Task.isCancelled else { return }
                if let httpResponse = response as? HTTPURLResponse,
                   !(200...299).contains(httpResponse.statusCode) {
                    self?.logger.debug(
                        category: .audio,
                        "Artwork fetch returned non-2xx HTTP status",
                        metadata: ["http": "\(httpResponse.statusCode)", "host": url.host ?? "unknown"]
                    )
                    return
                }

                guard let image = UIImage(data: data) else {
                    self?.logger.debug(
                        category: .audio,
                        "Artwork response data could not be decoded as UIImage",
                        metadata: ["bytes": "\(data.count)"]
                    )
                    return
                }

                let size = image.size
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    guard self.latestSnapshot.currentTrack?.coverURL == url else { return }
                    self.cachedArtwork = (url: url, size: size, data: data)
                    self.pendingArtworkURL = nil
                    self.update(with: self.latestSnapshot, force: true)
                }
            } catch is CancellationError {
                return
            } catch {
                self?.logger.debug(
                    category: .audio,
                    "Artwork fetch failed",
                    metadata: ["host": url.host ?? "unknown", "error": error.localizedDescription]
                )
            }
        }
        artworkTaskBox.replace(task)
    }
}
