import Combine
import Foundation

/// Sleep timer presets supported in Phase 1.
public enum SleepTimerOption: Equatable, Hashable, Identifiable, Sendable {
    case off
    case minutes(Int)
    case custom(minutes: Int)
    case endOfCurrentTrack

    public static let presets: [SleepTimerOption] = [
        .minutes(15),
        .minutes(30),
        .minutes(45),
        .minutes(60),
        .endOfCurrentTrack
    ]

    public var id: String {
        switch self {
        case .off:
            return "off"
        case let .minutes(mins):
            return "minutes:\(mins)"
        case let .custom(mins):
            return "custom:\(mins)"
        case .endOfCurrentTrack:
            return "endOfCurrentTrack"
        }
    }

    public var displayTitle: String {
        switch self {
        case .off:
            return "关闭"
        case let .minutes(mins):
            return "\(mins) 分钟"
        case let .custom(mins):
            return "自定义 \(mins) 分钟"
        case .endOfCurrentTrack:
            return "播完当前曲目"
        }
    }
}

/// Thread-safe cancellation box so `@MainActor` deinit never reads actor-isolated mutable vars.
private final class SleepTimerCancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tickTask: Task<Void, Never>?

    func replaceTask(_ task: Task<Void, Never>?) {
        lock.lock()
        let previous = tickTask
        tickTask = task
        lock.unlock()
        previous?.cancel()
    }
}

/// Manages countdown and end-of-track sleep timers with a 15-second logarithmic volume fade-out
/// and guaranteed volume restoration to `1.0` when the user resumes playback later.
@MainActor
public final class SleepTimerManager: ObservableObject {
    public static let shared = SleepTimerManager()

    @Published public private(set) var activeOption: SleepTimerOption = .off
    @Published public private(set) var remainingSeconds: TimeInterval? = nil
    @Published public private(set) var isFadingOut: Bool = false

    public let fadeOutDuration: TimeInterval

    private weak var engine: (any AudioPlaybackEngine)?
    private let logger: AppLogger
    private let cancelBox = SleepTimerCancelBox()

    private var engineCancellable: AnyCancellable?
    private var targetFireDate: Date?
    private var preFadeVolume: Float = 1.0
    private var pendingVolumeRestoreOnNextPlay = false
    private var wasEnginePlaying = false

    public init(
        fadeOutDuration: TimeInterval = 15.0,
        logger: AppLogger = .shared
    ) {
        self.fadeOutDuration = max(1.0, fadeOutDuration)
        self.logger = logger
    }

    deinit {
        cancelBox.replaceTask(nil)
    }

    public var isActive: Bool {
        activeOption != .off
    }

    public var formattedRemaining: String? {
        guard let remainingSeconds else { return nil }
        let total = max(0, Int(ceil(remainingSeconds)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    /// Binds to `AudioPlaybackEngine` to control fade-out and guarantee volume restoration on next play.
    public func attach(to engine: any AudioPlaybackEngine) {
        self.engine = engine
        self.wasEnginePlaying = engine.snapshot.isPlaying

        engineCancellable = engine.snapshotPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                self?.handleEngineSnapshot(snapshot)
            }

        logger.info(
            category: .sleepTimer,
            "SleepTimerManager attached to audio engine",
            metadata: ["engineId": engine.engineIdentifier]
        )
    }

    /// Starts or replaces the active sleep timer option.
    public func start(option: SleepTimerOption) {
        cancelExistingTimer(restoreVolumeIfNeeded: true, logCancellation: false)

        guard option != .off else {
            logger.info(category: .sleepTimer, "Sleep timer turned off")
            return
        }

        switch option {
        case .off:
            break

        case let .minutes(minutes):
            startCountdown(minutes: minutes, option: .minutes(minutes))

        case let .custom(minutes):
            let clamped = max(1, min(180, minutes))
            startCountdown(minutes: clamped, option: .custom(minutes: clamped))

        case .endOfCurrentTrack:
            activeOption = .endOfCurrentTrack
            remainingSeconds = nil
            isFadingOut = false
            pendingVolumeRestoreOnNextPlay = false

            engine?.onTrackDidFinish = { [weak self] in
                self?.handleEndOfCurrentTrackTriggered()
            }

            logger.info(category: .sleepTimer, "Started end-of-current-track sleep timer")
        }
    }

    /// Cancels the active sleep timer and restores full volume if a fade-out was in progress.
    public func cancel() {
        cancelExistingTimer(restoreVolumeIfNeeded: true, logCancellation: true)
    }

    /// Computes a perceptual logarithmic gain in `[0.0, 1.0]` spanning `-30 dB` to `0 dB`.
    public static func logarithmicFadeGain(
        remaining: TimeInterval,
        fadeDuration: TimeInterval
    ) -> Float {
        guard fadeDuration > 0 else { return 0.0 }
        let progress = max(0.0, min(1.0, remaining / fadeDuration))
        if progress >= 1.0 { return 1.0 }
        if progress <= 0.0 { return 0.0 }

        let minDb = -30.0
        let minLinear = pow(10.0, minDb / 20.0)
        let currentDb = minDb * (1.0 - progress)
        let currentLinear = pow(10.0, currentDb / 20.0)
        let normalized = (currentLinear - minLinear) / (1.0 - minLinear)
        return Float(max(0.0, min(1.0, normalized)))
    }

    // MARK: - Internal Tick & Triggers

    private func startCountdown(minutes: Int, option: SleepTimerOption) {
        guard minutes > 0 else {
            logger.warn(
                category: .sleepTimer,
                "Ignored non-positive sleep timer minutes",
                metadata: ["minutes": "\(minutes)"]
            )
            return
        }

        let totalSeconds = TimeInterval(minutes * 60)
        targetFireDate = Date().addingTimeInterval(totalSeconds)
        activeOption = option
        remainingSeconds = totalSeconds
        isFadingOut = false
        pendingVolumeRestoreOnNextPlay = false

        let task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000) // 100 ms smooth fade steps
                guard !Task.isCancelled else { break }
                guard let self else { break }
                self.handleTick()
                if self.activeOption == .off {
                    break
                }
            }
        }
        cancelBox.replaceTask(task)

        logger.info(
            category: .sleepTimer,
            "Started countdown sleep timer",
            metadata: [
                "option": option.id,
                "minutes": "\(minutes)",
                "fadeOutSec": "\(Int(fadeOutDuration))"
            ]
        )
    }

    private func handleTick() {
        guard let targetFireDate else { return }
        let remaining = targetFireDate.timeIntervalSinceNow

        if remaining <= 0 {
            completeCountdownAndPause()
            return
        }

        remainingSeconds = remaining

        if remaining <= fadeOutDuration {
            if !isFadingOut {
                let currentVol = engine?.snapshot.volume ?? 1.0
                preFadeVolume = currentVol > 0.05 ? currentVol : 1.0
                isFadingOut = true
                logger.info(
                    category: .sleepTimer,
                    "Entering 15s logarithmic volume fade-out",
                    metadata: [
                        "remainingSec": String(format: "%.1f", remaining),
                        "startVolume": String(format: "%.2f", preFadeVolume)
                    ]
                )
            }

            let gain = Self.logarithmicFadeGain(remaining: remaining, fadeDuration: fadeOutDuration)
            engine?.setVolume(preFadeVolume * gain)
        }
    }

    private func completeCountdownAndPause() {
        cancelBox.replaceTask(nil)
        targetFireDate = nil

        engine?.setVolume(0.0)
        engine?.pause()
        // Immediately restore volume to 1.0 after pausing, and mark pending restore for the next manual play.
        engine?.setVolume(1.0)
        pendingVolumeRestoreOnNextPlay = true

        activeOption = .off
        remainingSeconds = nil
        isFadingOut = false

        logger.info(
            category: .sleepTimer,
            "Sleep timer expired: paused playback and reset player volume to 1.0"
        )
    }

    private func handleEndOfCurrentTrackTriggered() {
        guard activeOption == .endOfCurrentTrack else { return }

        engine?.pause()
        engine?.setVolume(1.0)
        engine?.onTrackDidFinish = nil
        pendingVolumeRestoreOnNextPlay = true

        activeOption = .off
        remainingSeconds = nil
        isFadingOut = false

        logger.info(
            category: .sleepTimer,
            "End-of-current-track timer fired: paused playback with volume 1.0"
        )
    }

    private func handleEngineSnapshot(_ snapshot: PlaybackSnapshot) {
        let isNowPlaying = snapshot.isPlaying
        defer { wasEnginePlaying = isNowPlaying }

        // Guard against silent playback after a previous sleep-timer fade-out.
        if !wasEnginePlaying && isNowPlaying {
            if pendingVolumeRestoreOnNextPlay || (!isFadingOut && snapshot.volume < 0.99) {
                pendingVolumeRestoreOnNextPlay = false
                if snapshot.volume < 0.99 {
                    engine?.setVolume(1.0)
                    logger.info(
                        category: .sleepTimer,
                        "Guaranteed volume reset to 1.0 on manual playback resume",
                        metadata: ["previousVolume": String(format: "%.2f", snapshot.volume)]
                    )
                }
            }
        }
    }

    private func cancelExistingTimer(
        restoreVolumeIfNeeded: Bool,
        logCancellation: Bool
    ) {
        let wasActive = activeOption != .off
        let wasFading = isFadingOut

        cancelBox.replaceTask(nil)
        targetFireDate = nil

        if activeOption == .endOfCurrentTrack {
            engine?.onTrackDidFinish = nil
        }

        if restoreVolumeIfNeeded && (wasFading || (engine?.snapshot.volume ?? 1.0) < 0.99) {
            engine?.setVolume(1.0)
            logger.info(
                category: .sleepTimer,
                "Restored player volume to 1.0 after timer cancellation"
            )
        }

        activeOption = .off
        remainingSeconds = nil
        isFadingOut = false

        if logCancellation && wasActive {
            logger.info(category: .sleepTimer, "Cancelled active sleep timer")
        }
    }
}
