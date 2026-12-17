import SwiftUI
import UIKit

/// Pre-warmed main-actor haptic helper ensuring zero-latency feedback on lyric & transport taps.
@MainActor
final class PlayerHaptics {
    static let shared = PlayerHaptics()

    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)

    private init() {
        mediumImpact.prepare()
        lightImpact.prepare()
    }

    func triggerSeekFeedback() {
        mediumImpact.impactOccurred(intensity: 0.9)
        mediumImpact.prepare()
    }

    func triggerControlFeedback() {
        lightImpact.impactOccurred(intensity: 0.85)
        lightImpact.prepare()
    }
}

/// 1:1 Apple Music synced lyrics view:
/// - Light 10Hz observer updates `activeLineIndex` ONLY when the active sentence actually changes.
/// - 60fps `TimelineView` is strictly isolated inside the single active row, reading `audioEngine.precisePlaybackTime()`.
/// - Horizontal `24pt` padding lives inside `LazyVStack` (so glow/blur never clip against `ScrollView`/`.mask` edges).
/// - Zero-flicker line taps with pre-warmed `UIImpactFeedbackGenerator` and `pendingSeekTarget` lock.
struct AppleMusicLyricsView: View {
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine
    var isPausedForTransition: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var activeLineIndex: Int = 0
    @State private var activeBreathingIndex: Int? = nil
    @State private var optimisticActiveID: Int? = nil
    @State private var optimisticLockUntil: Date? = nil
    @State private var isUserScrolling: Bool = false
    @State private var scrollReturnTask: Task<Void, Never>?

    private var snapshot: PlaybackSnapshot {
        audioEngine.snapshot
    }

    private var document: ParsedLyricsDocument? {
        guard let currentID = snapshot.currentTrack?.id,
              coordinator.activeLyricsTrackID == currentID else {
            return nil
        }
        return coordinator.activeLyricsDocument
    }

    private var currentTrackLyricOffset: TimeInterval {
        coordinator.lyricOffset(for: snapshot.currentTrack?.id)
    }

    private var shouldAnimateLyricsClock: Bool {
        audioEngine.isActivelyPlayingAudio && !isPausedForTransition
    }

    private func effectiveLyricTime() -> TimeInterval {
        max(0, audioEngine.precisePlaybackTime() + currentTrackLyricOffset)
    }

    private var pollerKey: String {
        let trackID = snapshot.currentTrack?.id ?? "none"
        let lineCount = document?.lines.count ?? 0
        let offsetTenths = Int((currentTrackLyricOffset * 10).rounded())
        return "\(trackID)|\(audioEngine.isActivelyPlayingAudio)|\(lineCount)|\(isPausedForTransition)|\(offsetTenths)"
    }

    private var activeLineID: Int? {
        guard let lines = document?.lines, lines.indices.contains(activeLineIndex) else {
            return nil
        }
        return lines[activeLineIndex].id
    }

    var body: some View {
        Group {
            if coordinator.isLoadingLyrics {
                loadingPlaceholder
            } else if let errorMessage = coordinator.lyricsErrorMessage, (document?.lines.isEmpty ?? true) {
                errorPlaceholder(message: errorMessage)
            } else if let document {
                switch document.kind {
                case .instrumental:
                    instrumentalPlaceholder
                case .empty:
                    emptyPlaceholder
                case .wordByWord, .lineByLine:
                    lyricsScrollBody(document: document)
                }
            } else {
                emptyPlaceholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: pollerKey) {
            syncActivePositions()
            guard shouldAnimateLyricsClock,
                  let lines = document?.lines,
                  !lines.isEmpty else {
                return
            }

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled else { break }
                syncActivePositions()
            }
        }
        .onChange(of: snapshot.currentTrack?.id) { _, _ in
            optimisticActiveID = nil
            optimisticLockUntil = nil
        }
        .onDisappear {
            scrollReturnTask?.cancel()
        }
    }

    // MARK: - 10Hz Lightweight Line Sync

    private func syncActivePositions() {
        guard let lines = document?.lines, !lines.isEmpty else {
            if activeLineIndex != 0 { activeLineIndex = 0 }
            if activeBreathingIndex != nil { activeBreathingIndex = nil }
            optimisticActiveID = nil
            optimisticLockUntil = nil
            return
        }

        let liveTime = effectiveLyricTime()
        if let lockedID = optimisticActiveID,
           let lockedIndex = lines.firstIndex(where: { $0.id == lockedID }) {
            let lockExpired = Date() >= (optimisticLockUntil ?? .distantPast)
            let clockReachedTarget = liveTime + 0.05 >= lines[lockedIndex].startTime
            if clockReachedTarget || lockExpired {
                optimisticActiveID = nil
                optimisticLockUntil = nil
            } else {
                if activeLineIndex != lockedIndex { activeLineIndex = lockedIndex }
                if activeBreathingIndex != nil { activeBreathingIndex = nil }
                return
            }
        }

        let nextLine = computeActiveLineIndex(in: lines, at: liveTime)
        let nextBreathing = computeActiveBreathingIndex(in: lines, at: liveTime)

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

    // MARK: - Synced Lyrics Scroll Stage (Full-Bleed ScrollView + Inner 24pt Padding)

    private func lyricsScrollBody(document: ParsedLyricsDocument) -> some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 28) {
                    Color.clear.frame(height: 36)

                    if activeBreathingIndex == -1, let first = document.lines.first {
                        IntroBreathingDotsView(
                            audioEngine: audioEngine,
                            isPaused: !shouldAnimateLyricsClock,
                            lyricOffset: currentTrackLyricOffset,
                            gapStart: 0,
                            gapEnd: first.startTime - 0.25
                        )
                        .transition(.scale(scale: 0.72).combined(with: .opacity))
                    }

                    ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                        let isBeforeFirst = (activeBreathingIndex == -1)
                        let isActive = !isBeforeFirst && index == activeLineIndex
                        let distance = isBeforeFirst ? (index + 1) : abs(index - activeLineIndex)

                        if index > 0 && activeBreathingIndex == index {
                            let prev = document.lines[index - 1]
                            IntroBreathingDotsView(
                                audioEngine: audioEngine,
                                isPaused: !shouldAnimateLyricsClock,
                                lyricOffset: currentTrackLyricOffset,
                                gapStart: prev.endTime,
                                gapEnd: line.startTime - 0.25
                            )
                            .transition(.scale(scale: 0.72).combined(with: .opacity))
                        }

                        lyricRow(line: line, index: index, isActive: isActive, distance: distance, proxy: proxy)
                            .id(line.id)
                    }

                    Color.clear.frame(height: 110)
                }
                .padding(.horizontal, 24)
            }
            .overlay(alignment: .top) {
                LinearGradient(
                    colors: [Color.black.opacity(0.32), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 26)
                .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.38)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 40)
                .allowsHitTesting(false)
            }
            .onScrollPhaseChange { _, newPhase in
                handleScrollPhaseChange(newPhase, proxy: proxy)
            }
            .onChange(of: activeLineIndex) { _, newIndex in
                guard !isUserScrolling,
                      let lines = document.lines as [TimedLyricLine]?,
                      lines.indices.contains(newIndex) else {
                    return
                }
                let targetID = lines[newIndex].id
                withAnimation(.spring(response: 0.50, dampingFraction: 0.84)) {
                    proxy.scrollTo(targetID, anchor: .center)
                }
            }
            .onAppear {
                if let activeLineID {
                    proxy.scrollTo(activeLineID, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private func lyricRow(
        line: TimedLyricLine,
        index: Int,
        isActive: Bool,
        distance: Int,
        proxy: ScrollViewProxy
    ) -> some View {
        let blurAmount: CGFloat = {
            if isActive || isUserScrolling || isPausedForTransition || reduceMotion || distance > 2 {
                return 0
            }
            switch distance {
            case 1: return 1.2
            case 2: return 2.0
            default: return 0
            }
        }()

        let textOpacity: Double = {
            if isActive { return 1.0 }
            if isUserScrolling { return 0.68 }
            switch distance {
            case 1: return 0.45
            case 2: return 0.34
            case 3: return 0.22
            default: return 0.16
            }
        }()

        let scale: CGFloat = isActive ? 1.0 : max(0.93, 0.965 - CGFloat(distance) * 0.008)

        Button {
            PlayerHaptics.shared.triggerSeekFeedback()
            scrollReturnTask?.cancel()
            isUserScrolling = false
            optimisticActiveID = line.id
            optimisticLockUntil = Date().addingTimeInterval(0.75)
            activeBreathingIndex = nil
            activeLineIndex = index
            audioEngine.seek(to: max(0, line.startTime - currentTrackLyricOffset + 0.02))
            withAnimation(.spring(response: 0.46, dampingFraction: 0.84)) {
                proxy.scrollTo(line.id, anchor: .center)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if isActive {
                        // Performance isolation: 60fps TimelineView wraps ONLY the single active row
                        // and pauses automatically whenever audio is buffering/waiting or paused.
                        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldAnimateLyricsClock)) { _ in
                            let rawTime = effectiveLyricTime()
                            let liveTime = (optimisticActiveID == line.id) ? max(rawTime, line.startTime) : rawTime
                            WordTimedKaraokeLineView(
                                line: line,
                                time: liveTime,
                                configuration: KaraokeConfiguration(
                                    dimColor: .white.opacity(0.38),
                                    litColor: .white,
                                    glowColor: .white,
                                    bounceHeight: 1.2,
                                    bounceScale: 0.010
                                )
                            )
                        }
                    } else {
                        Text(line.text)
                            .font(.system(size: 29, weight: .bold))
                            .foregroundStyle(Color.white.opacity(textOpacity))
                            .multilineTextAlignment(.leading)
                    }
                }
                // Suppress SwiftUI's default cross-fade flash when swapping active/inactive branch.
                .transaction { $0.animation = nil }

                if coordinator.showLyricTranslation,
                   let translation = line.translation,
                   !translation.isEmpty {
                    Text(translation)
                        .font(.system(size: 18.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(isActive ? 0.65 : textOpacity * 0.82))
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .scaleEffect(scale, anchor: .leading)
            .blur(radius: blurAmount)
            .animation(.spring(response: 0.44, dampingFraction: 0.85), value: isActive)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: isUserScrolling)
            .contentShape(Rectangle())
        }
        .buttonStyle(LyricLinePressStyle())
    }

    // MARK: - Scroll Handling

    private func handleScrollPhaseChange(_ phase: ScrollPhase, proxy: ScrollViewProxy) {
        switch phase {
        case .tracking, .interacting, .decelerating:
            scrollReturnTask?.cancel()
            if !isUserScrolling {
                isUserScrolling = true
            }
        case .idle:
            scrollReturnTask?.cancel()
            scrollReturnTask = Task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    withAnimation(.spring(response: 0.50, dampingFraction: 0.84)) {
                        isUserScrolling = false
                        if let activeLineID {
                            proxy.scrollTo(activeLineID, anchor: .center)
                        }
                    }
                }
            }
        case .animating:
            break
        @unknown default:
            break
        }
    }

    // MARK: - Boundary States

    private var loadingPlaceholder: some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(Color.white)
            Text("正在加载歌词...")
                .font(.subheadline)
                .foregroundStyle(Color.white.opacity(0.68))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var instrumentalPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note")
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.50))
            Text("纯音乐，请欣赏")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.86))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "quote.bubble")
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.45))
            Text("暂无歌词")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.white.opacity(0.82))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorPlaceholder(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))

            Text("歌词加载失败")
                .font(.headline)
                .foregroundStyle(Color.white.opacity(0.88))

            Text(message)
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.62))
                .multilineTextAlignment(.center)
                .lineLimit(3)

            if let track = snapshot.currentTrack {
                Button {
                    coordinator.loadLyricsIfNeeded(for: track, forceReload: true)
                } label: {
                    Text("重试")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.18))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Three circular breathing dots displayed during long (>3.5s) intro or interlude gaps.
private struct IntroBreathingDotsView: View {
    @ObservedObject var audioEngine: StreamAudioEngine
    let isPaused: Bool
    let lyricOffset: TimeInterval
    let gapStart: TimeInterval
    let gapEnd: TimeInterval

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: isPaused)) { _ in
            let liveTime = max(0, audioEngine.precisePlaybackTime() + lyricOffset)
            let span = max(gapEnd - gapStart, 0.5)
            let progress = min(max(0, (liveTime - gapStart) / span), 1.0)
            let breath = 0.5 + 0.5 * sin(liveTime * 3.0)

            HStack(spacing: 9) {
                ForEach(0..<3, id: \.self) { index in
                    let dotThreshold = Double(index) / 3.0
                    let localActive = min(max(0, (progress - dotThreshold) * 3.0), 1.0)
                    let scale = 0.86 + 0.28 * localActive + 0.12 * breath
                    let opacity = 0.28 + 0.62 * localActive

                    Circle()
                        .fill(Color.white.opacity(opacity))
                        .frame(width: 10, height: 10)
                        .scaleEffect(scale)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

private struct LyricLinePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0, anchor: .leading)
            .animation(.spring(response: 0.26, dampingFraction: 0.74), value: configuration.isPressed)
    }
}
