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

/// 1:1 Apple Music synced lyrics view, strictly decoupled from `StreamAudioEngine`:
/// - Reads ONLY `LyricsSyncEngine` (`activeLineIndex`, `activeBreathingIndex`, `isClockRunning`, `clockRevision`)
///   so buffering, volume, or queue changes never trigger full lyric tree diffs.
/// - 60fps `TimelineView` runs inside ONLY the single active row with zero per-frame CPU shadow blurs;
///   soft glow comes from a static, once-rasterized `StaticLyricGlowBackdrop` inside the 24pt horizontal margin.
struct AppleMusicLyricsView: View {
    @Bindable var coordinator: AppCoordinator
    let lyricsSync: LyricsSyncEngine
    let currentTrack: Track?
    var isPausedForTransition: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isUserScrolling: Bool = false
    @State private var scrollReturnTask: Task<Void, Never>?

    private var document: ParsedLyricsDocument? {
        guard let currentID = currentTrack?.id,
              coordinator.activeLyricsTrackID == currentID else {
            return nil
        }
        return coordinator.activeLyricsDocument
    }

    private var activeLineIndex: Int {
        lyricsSync.activeLineIndex
    }

    private var activeBreathingIndex: Int? {
        lyricsSync.activeBreathingIndex
    }

    private var activeLineID: Int? {
        guard let lines = document?.lines, lines.indices.contains(activeLineIndex) else {
            return nil
        }
        return lines[activeLineIndex].id
    }

    private var shouldAnimateClock: Bool {
        lyricsSync.isClockRunning && !isPausedForTransition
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
        .onAppear {
            lyricsSync.setTransitionPaused(isPausedForTransition)
            lyricsSync.setViewActive(true)
        }
        .onChange(of: isPausedForTransition) { _, paused in
            lyricsSync.setTransitionPaused(paused)
        }
        .onDisappear {
            scrollReturnTask?.cancel()
            lyricsSync.setViewActive(false)
        }
    }

    // MARK: - Synced Lyrics Scroll Stage (Full-Bleed ScrollView + Inner 24pt Padding)

    private func lyricsScrollBody(document: ParsedLyricsDocument) -> some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 28) {
                    Color.clear.frame(height: 36)

                    if activeBreathingIndex == -1, let first = document.lines.first {
                        IntroBreathingDotsView(
                            lyricsSync: lyricsSync,
                            isPaused: !shouldAnimateClock,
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
                                lyricsSync: lyricsSync,
                                isPaused: !shouldAnimateClock,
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
            .onChange(of: lyricsSync.activeLineIndex) { _, newIndex in
                guard !isUserScrolling,
                      document.lines.indices.contains(newIndex) else {
                    return
                }
                let targetID = document.lines[newIndex].id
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
            lyricsSync.tapLine(line, atIndex: index)
            withAnimation(.spring(response: 0.46, dampingFraction: 0.84)) {
                proxy.scrollTo(line.id, anchor: .center)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if isActive {
                        ZStack(alignment: .leading) {
                            StaticLyricGlowBackdrop(text: line.text)
                                .equatable()

                            // Performance isolation: 60fps TimelineView wraps ONLY the single active row's
                            // foreground wipe (zero per-frame shadow filters).
                            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldAnimateClock)) { _ in
                                let _ = lyricsSync.clockRevision
                                let liveTime = lyricsSync.currentEffectiveTime(forLine: line)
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

            if let currentTrack {
                Button {
                    coordinator.loadLyricsIfNeeded(for: currentTrack, forceReload: true)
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

/// Static soft glow layer rasterized once per active lyric text instead of running CPU Gaussian shadow
/// blurs inside the 60fps TextRenderer loop. Lives inside the 24pt padded `LazyVStack` so left edges never clip.
private struct StaticLyricGlowBackdrop: View, Equatable {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 29, weight: .bold))
            .foregroundStyle(Color.white.opacity(0.26))
            .multilineTextAlignment(.leading)
            .blur(radius: 6.5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Three circular breathing dots displayed during long (>3.5s) intro or interlude gaps.
private struct IntroBreathingDotsView: View {
    let lyricsSync: LyricsSyncEngine
    let isPaused: Bool
    let gapStart: TimeInterval
    let gapEnd: TimeInterval

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: isPaused)) { _ in
            let _ = lyricsSync.clockRevision
            let liveTime = lyricsSync.currentEffectiveTime()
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
