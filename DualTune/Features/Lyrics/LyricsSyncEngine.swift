import Foundation
import Observation

/// Thread-safe holder for the single scheduled boundary transition task so `deinit`
/// remains strict-concurrency clean without touching `@MainActor` stored properties.
private final class LyricsTransitionTaskBox: @unchecked Sendable {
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

/// Pure monotonic projection clock whose anchor slews smoothly on jittered engine samples.
private struct LyricAnchorClock: Sendable {
    private(set) var anchorPosition: TimeInterval = 0
    private(set) var anchorUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private(set) var playbackRate: Double = 0
    private(set) var lastSampleUptime: TimeInterval = ProcessInfo.processInfo.systemUptime

    func projectedTime(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        let elapsed = max(0, uptime - anchorUptime)
        return max(0, anchorPosition + elapsed * playbackRate)
    }

    mutating func reanchor(
        engineTime: TimeInterval,
        isPlaying: Bool,
        forceSnap: Bool,
        at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let safeTime = engineTime.isFinite ? max(0, engineTime) : 0
        let nextRate = isPlaying ? 1.0 : 0.0

        var resolvedAnchor = safeTime
        if !forceSnap, isPlaying, playbackRate > 0 {
            let projected = projectedTime(at: uptime)
            let drift = safeTime - projected
            // Small observer jitter (< 120ms) converges softly and never snaps backward across boundaries.
            if abs(drift) < 0.12 {
                let dt = max(0, uptime - lastSampleUptime)
                resolvedAnchor = projected + max(drift * 0.12, -dt * 0.5)
            }
        }

        anchorPosition = max(0, resolvedAnchor)
        anchorUptime = uptime
        playbackRate = nextRate
        lastSampleUptime = uptime
    }
}

/// Decoupled, event-driven lyrics synchronization engine.
///
/// Isolates lyric views from `StreamAudioEngine` (`@Published` volume/buffering churn) and schedules
/// a single `Task.sleep` to the next exact line/breathing boundary rather than polling continuously.
@MainActor
@Observable
public final class LyricsSyncEngine {
    public private(set) var activeLineIndex: Int = 0
    public private(set) var activeBreathingIndex: Int? = nil
    public private(set) var isClockRunning: Bool = false
    public private(set) var optimisticActiveID: Int? = nil
    public private(set) var clockRevision: UInt64 = 0

    @ObservationIgnored private var clock = LyricAnchorClock()
    @ObservationIgnored private var lines: [TimedLyricLine] = []
    @ObservationIgnored private var activeTrackID: String?
    @ObservationIgnored private var lyricOffset: TimeInterval = 0
    @ObservationIgnored private var isViewActive: Bool = false
    @ObservationIgnored private var isTransitionPaused: Bool = false
    @ObservationIgnored private var optimisticLockUntilUptime: TimeInterval = 0
    @ObservationIgnored private var scheduleGeneration: UInt64 = 0
    @ObservationIgnored private let taskBox = LyricsTransitionTaskBox()

    @ObservationIgnored private var engineTimeProvider: (() -> TimeInterval)?
    @ObservationIgnored private var seekHandler: ((TimeInterval) -> Void)?

    public init() {}

    deinit {
        taskBox.replace(nil)
    }

    public func configure(
        engineTimeProvider: @escaping () -> TimeInterval,
        seekHandler: @escaping (TimeInterval) -> Void
    ) {
        self.engineTimeProvider = engineTimeProvider
        self.seekHandler = seekHandler
    }

    // MARK: - View Lifecycle & Transition Controls

    public func setViewActive(_ active: Bool) {
        guard isViewActive != active else { return }
        cancelScheduledTransition()
        isViewActive = active

        if active {
            if let liveTime = engineTimeProvider?() {
                clock.reanchor(engineTime: liveTime, isPlaying: isClockRunning, forceSnap: true)
            }
            recomputeActiveIndices(at: effectiveTimeLocked())
            clockRevision &+= 1
            scheduleNextTransitionIfNeeded()
        }
    }

    public func setTransitionPaused(_ paused: Bool) {
        guard isTransitionPaused != paused else { return }
        cancelScheduledTransition()
        isTransitionPaused = paused

        if !paused, isViewActive {
            if let liveTime = engineTimeProvider?() {
                clock.reanchor(engineTime: liveTime, isPlaying: isClockRunning, forceSnap: true)
            }
            recomputeActiveIndices(at: effectiveTimeLocked())
            scheduleNextTransitionIfNeeded()
        }
    }

    // MARK: - Track, Document & Clock Updates

    public func updateDocument(
        _ document: ParsedLyricsDocument?,
        trackID: String?,
        lyricOffset: TimeInterval,
        engineTime: TimeInterval,
        isActivelyPlaying: Bool
    ) {
        cancelScheduledTransition()

        let trackChanged = activeTrackID != trackID
        activeTrackID = trackID
        self.lyricOffset = lyricOffset
        lines = document?.lines ?? []

        if trackChanged {
            optimisticActiveID = nil
            optimisticLockUntilUptime = 0
            activeLineIndex = 0
            activeBreathingIndex = nil
        }

        isClockRunning = isActivelyPlaying
        clock.reanchor(engineTime: engineTime, isPlaying: isActivelyPlaying, forceSnap: true)
        recomputeActiveIndices(at: effectiveTimeLocked())
        clockRevision &+= 1
        scheduleNextTransitionIfNeeded()
    }

    public func updatePlaybackState(isActivelyPlaying: Bool, engineTime: TimeInterval) {
        cancelScheduledTransition()

        isClockRunning = isActivelyPlaying
        clock.reanchor(engineTime: engineTime, isPlaying: isActivelyPlaying, forceSnap: true)
        recomputeActiveIndices(at: effectiveTimeLocked())
        clockRevision &+= 1
        scheduleNextTransitionIfNeeded()
    }

    public func updateLyricOffset(_ offset: TimeInterval, engineTime: TimeInterval) {
        cancelScheduledTransition()

        lyricOffset = offset
        optimisticActiveID = nil
        optimisticLockUntilUptime = 0
        clock.reanchor(engineTime: engineTime, isPlaying: isClockRunning, forceSnap: true)
        recomputeActiveIndices(at: effectiveTimeLocked())
        clockRevision &+= 1
        scheduleNextTransitionIfNeeded()
    }

    public func notifyExternalSeek(to time: TimeInterval, isActivelyPlaying: Bool) {
        cancelScheduledTransition()

        isClockRunning = isActivelyPlaying
        clock.reanchor(engineTime: time, isPlaying: isActivelyPlaying, forceSnap: true)
        recomputeActiveIndices(at: effectiveTimeLocked())
        clockRevision &+= 1
        scheduleNextTransitionIfNeeded()
    }

    /// Consumes periodic engine observer samples to gently slew drift without invalidating SwiftUI views
    /// unless a line/breathing boundary actually changes.
    public func ingestPeriodicSample(_ engineTime: TimeInterval, isActivelyPlaying: Bool) {
        let playingChanged = isActivelyPlaying != isClockRunning
        if playingChanged {
            cancelScheduledTransition()
            isClockRunning = isActivelyPlaying
        }

        clock.reanchor(engineTime: engineTime, isPlaying: isActivelyPlaying, forceSnap: playingChanged)
        recomputeActiveIndices(at: effectiveTimeLocked())

        if playingChanged {
            clockRevision &+= 1
            scheduleNextTransitionIfNeeded()
        }
    }

    // MARK: - User Lyric Tap

    public func tapLine(_ line: TimedLyricLine, atIndex index: Int) {
        guard lines.indices.contains(index) else { return }

        cancelScheduledTransition()

        let now = ProcessInfo.processInfo.systemUptime
        let targetAudioTime = max(0, line.startTime - lyricOffset + 0.02)

        optimisticActiveID = line.id
        optimisticLockUntilUptime = now + 0.90
        if activeBreathingIndex != nil {
            activeBreathingIndex = nil
        }
        if activeLineIndex != index {
            activeLineIndex = index
        }

        // Unconditionally snap clock to tapped target and hold running=false until seek settles.
        isClockRunning = false
        clock.reanchor(engineTime: targetAudioTime, isPlaying: false, forceSnap: true, at: now)
        clockRevision &+= 1

        seekHandler?(targetAudioTime)
        scheduleNextTransitionIfNeeded()
    }

    // MARK: - Clock Readout for Active Line TimelineView

    public func currentEffectiveTime(forLine line: TimedLyricLine? = nil) -> TimeInterval {
        let base = effectiveTimeLocked()
        if let line, optimisticActiveID == line.id {
            return max(base, line.startTime)
        }
        return base
    }

    // MARK: - Boundary Synchronization & Single-Shot Scheduler

    private func effectiveTimeLocked(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        max(0, clock.projectedTime(at: uptime) + lyricOffset)
    }

    private func recomputeActiveIndices(
        at effectiveTime: TimeInterval,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard !lines.isEmpty else {
            if activeLineIndex != 0 { activeLineIndex = 0 }
            if activeBreathingIndex != nil { activeBreathingIndex = nil }
            optimisticActiveID = nil
            optimisticLockUntilUptime = 0
            return
        }

        if let lockedID = optimisticActiveID,
           let lockedIndex = lines.firstIndex(where: { $0.id == lockedID }) {
            let lockExpired = now >= optimisticLockUntilUptime
            let clockReachedTarget = effectiveTime + 0.05 >= lines[lockedIndex].startTime
            if clockReachedTarget || lockExpired {
                optimisticActiveID = nil
                optimisticLockUntilUptime = 0
            } else {
                if activeLineIndex != lockedIndex { activeLineIndex = lockedIndex }
                if activeBreathingIndex != nil { activeBreathingIndex = nil }
                return
            }
        }

        let nextLine = computeActiveLineIndex(in: lines, at: effectiveTime)
        let nextBreathing = computeActiveBreathingIndex(in: lines, at: effectiveTime)

        if nextLine != activeLineIndex {
            activeLineIndex = nextLine
        }
        if nextBreathing != activeBreathingIndex {
            activeBreathingIndex = nextBreathing
        }
    }

    private func computeActiveLineIndex(in lines: [TimedLyricLine], at t: TimeInterval) -> Int {
        if let idx = lines.lastIndex(where: { t + 0.05 >= $0.startTime }) {
            return idx
        }
        return 0
    }

    private func computeActiveBreathingIndex(in lines: [TimedLyricLine], at t: TimeInterval) -> Int? {
        if let first = lines.first, first.startTime >= 3.5, t < first.startTime - 0.35 {
            return -1
        }
        for idx in 1..<lines.count {
            let prev = lines[idx - 1]
            let current = lines[idx]
            let gap = current.startTime - prev.endTime
            if gap >= 3.5, t >= prev.endTime, t < current.startTime - 0.35 {
                return idx
            }
        }
        return nil
    }

    private func cancelScheduledTransition() {
        scheduleGeneration &+= 1
        taskBox.replace(nil)
    }

    private func scheduleNextTransitionIfNeeded() {
        guard isViewActive,
              isClockRunning,
              !isTransitionPaused,
              !lines.isEmpty else {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let effective = effectiveTimeLocked(at: now)
        guard let nextDelay = computeNextWakeDelay(from: effective, now: now) else {
            return
        }

        let clampedDelay = min(max(nextDelay + 0.008, 0.015), 10.0)
        let expectedGen = scheduleGeneration
        let delayNs = UInt64((clampedDelay * 1_000_000_000).rounded(.up))

        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled else { return }
            self?.handleScheduledBoundaryWakeup(expectedGeneration: expectedGen)
        }
        taskBox.replace(task)
    }

    private func handleScheduledBoundaryWakeup(expectedGeneration: UInt64) {
        guard expectedGeneration == scheduleGeneration,
              isViewActive,
              isClockRunning,
              !isTransitionPaused else {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        if let liveTime = engineTimeProvider?() {
            clock.reanchor(engineTime: liveTime, isPlaying: isClockRunning, forceSnap: false, at: now)
        }
        recomputeActiveIndices(at: effectiveTimeLocked(at: now), now: now)
        scheduleNextTransitionIfNeeded()
    }

    private func computeNextWakeDelay(from effective: TimeInterval, now: TimeInterval) -> TimeInterval? {
        var earliest: TimeInterval? = nil

        func consider(_ delta: TimeInterval) {
            guard delta > 0.001 else { return }
            if let existing = earliest {
                if delta < existing { earliest = delta }
            } else {
                earliest = delta
            }
        }

        // 1. Optimistic tap-lock expiry.
        if optimisticActiveID != nil {
            consider(optimisticLockUntilUptime - now)
        }

        // 2. Upcoming lyric line start transitions (`t + 0.05 >= line.startTime`).
        for line in lines {
            let boundary = line.startTime - 0.05
            if boundary > effective {
                consider(boundary - effective)
                break
            }
        }

        // 3. Upcoming breathing dots enter/exit boundaries.
        if let first = lines.first, first.startTime >= 3.5 {
            let introEnd = first.startTime - 0.35
            if introEnd > effective {
                consider(introEnd - effective)
            }
        }
        if lines.count > 1 {
            for idx in 1..<lines.count {
                let prev = lines[idx - 1]
                let current = lines[idx]
                let gap = current.startTime - prev.endTime
                guard gap >= 3.5 else { continue }

                if prev.endTime > effective {
                    consider(prev.endTime - effective)
                    break
                }
                let gapEnd = current.startTime - 0.35
                if gapEnd > effective {
                    consider(gapEnd - effective)
                    break
                }
            }
        }

        return earliest
    }
}
