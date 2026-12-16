import Combine
import Foundation

/// Closure injected into the audio engine to lazily resolve a playable URL for a `Track`.
public typealias StreamURLResolver = @Sendable (Track) async throws -> PlayableStream

/// Playback state machine exposed to UI and diagnostics.
public enum PlaybackStatus: Equatable, Sendable {
    case idle
    case resolvingStream(Track)
    case loading(Track)
    case playing(Track)
    case paused(Track)
    case buffering(Track)
    case failed(Track?, PlaybackError)

    public var isPlaying: Bool {
        if case .playing = self {
            return true
        }
        return false
    }

    public var isBusyLoading: Bool {
        switch self {
        case .resolvingStream, .loading, .buffering:
            return true
        default:
            return false
        }
    }

    public var statusLabel: String {
        switch self {
        case .idle:
            return "空闲"
        case .resolvingStream:
            return "解析直链中"
        case .loading:
            return "加载音频中"
        case .playing:
            return "播放中"
        case .paused:
            return "已暂停"
        case .buffering:
            return "缓冲中"
        case let .failed(_, error):
            return "播放失败（\(error.shortCode)）"
        }
    }
}

/// Queue traversal order mode.
public enum PlaybackQueueMode: String, CaseIterable, Codable, Sendable {
    case sequential
    case repeatOne
    case shuffle

    public var displayName: String {
        switch self {
        case .sequential:
            return "顺序播放"
        case .repeatOne:
            return "单曲循环"
        case .shuffle:
            return "随机播放"
        }
    }
}

/// Immutable snapshot of the player engine state for reactive SwiftUI binding.
public struct PlaybackSnapshot: Equatable, Sendable {
    public let status: PlaybackStatus
    public let currentTrack: Track?
    public let currentStream: PlayableStream?
    public let queue: [Track]
    public let currentIndex: Int?
    public let currentTime: TimeInterval
    public let duration: TimeInterval
    public let bufferedTime: TimeInterval
    public let volume: Float
    public let queueMode: PlaybackQueueMode

    public init(
        status: PlaybackStatus,
        currentTrack: Track?,
        currentStream: PlayableStream?,
        queue: [Track],
        currentIndex: Int?,
        currentTime: TimeInterval,
        duration: TimeInterval,
        bufferedTime: TimeInterval,
        volume: Float,
        queueMode: PlaybackQueueMode
    ) {
        self.status = status
        self.currentTrack = currentTrack
        self.currentStream = currentStream
        self.queue = queue
        self.currentIndex = currentIndex
        self.currentTime = currentTime
        self.duration = duration
        self.bufferedTime = bufferedTime
        self.volume = volume
        self.queueMode = queueMode
    }

    public static let empty = PlaybackSnapshot(
        status: .idle,
        currentTrack: nil,
        currentStream: nil,
        queue: [],
        currentIndex: nil,
        currentTime: 0,
        duration: 0,
        bufferedTime: 0,
        volume: 1.0,
        queueMode: .sequential
    )

    public var isPlaying: Bool {
        status.isPlaying
    }
}

/// Abstract audio engine interface decoupling UI/Queue logic from `AVPlayer` (and future MusicKit/local engines).
@MainActor
public protocol AudioPlaybackEngine: AnyObject {
    /// Engine identifier for diagnostics and multi-engine routing (e.g., "avplayer.stream").
    var engineIdentifier: String { get }

    /// Extension hook indicating whether this engine supports playing the given track.
    func canHandle(track: Track) -> Bool

    var snapshot: PlaybackSnapshot { get }
    var snapshotPublisher: AnyPublisher<PlaybackSnapshot, Never> { get }

    /// Configures the stream URL resolver used before loading each track.
    func configureStreamResolver(_ resolver: @escaping StreamURLResolver)

    /// Plays a single track immediately (inserting or replacing active item in queue).
    func play(track: Track)

    /// Replaces queue with `tracks` and starts playback at `startIndex`.
    func play(tracks: [Track], startIndex: Int)

    /// Appends a track to the end of the playback queue.
    func enqueue(_ track: Track)

    /// Removes the track at `index` from the queue.
    func removeFromQueue(at index: Int)

    /// Clears the playback queue and stops active playback.
    func clearQueue()

    func togglePlayPause()
    func pause()
    func resume()
    func stop()
    func next()
    func previous()
    func seek(to time: TimeInterval)
    func setVolume(_ volume: Float)
    func setQueueMode(_ mode: PlaybackQueueMode)

    /// Hook invoked when the current track finishes playing naturally (used by SleepTimer "播完当前曲目").
    var onTrackDidFinish: (() -> Void)? { get set }
}
