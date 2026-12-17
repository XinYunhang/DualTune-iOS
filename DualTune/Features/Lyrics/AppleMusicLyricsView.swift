import SwiftUI

/// 1:1 Apple Music synced lyrics body view hosted inside `FullScreenPlayerView`.
/// Performance-isolated: `TimelineView` runs ONLY on the active line and active breathing dots;
/// inactive lines remain static with progressive AMLL depth blur and vertical edge feathering.
struct AppleMusicLyricsView: View {
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var clockAnchorTime: TimeInterval = 0
    @State private var clockAnchorDate: Date = Date()
    @State private var isUserScrolling: Bool = false
    @State private var scrollReturnTask: Task<Void, Never>?
    @State private var seekHapticTrigger: Int = 0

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

    private var activeLineIndex: Int? {
        guard let lines = document?.lines, !lines.isEmpty else { return nil }
        let t = snapshot.currentTime
        if let idx = lines.lastIndex(where: { t + 0.08 >= $0.startTime }) {
            return idx
        }
        return 0
    }

    private var activeLineID: Int? {
        guard let idx = activeLineIndex,
              let lines = document?.lines,
              lines.indices.contains(idx) else {
            return nil
        }
        return lines[idx].id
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
            syncClockAnchor()
        }
        .onChange(of: snapshot.currentTime) { _, _ in
            syncClockAnchor()
        }
        .onChange(of: snapshot.isPlaying) { _, _ in
            syncClockAnchor()
        }
        .onDisappear {
            scrollReturnTask?.cancel()
        }
    }

    // MARK: - Synced Lyrics Scroll Stage

    private func lyricsScrollBody(document: ParsedLyricsDocument) -> some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 28) {
                    Color.clear.frame(height: 36)

                    // Intro 3-dot breathing indicator when lead-in exceeds 3.5s
                    if let first = document.lines.first,
                       first.startTime >= 3.5,
                       snapshot.currentTime < first.startTime - 0.35 {
                        IntroBreathingDotsView(
                            anchorTime: clockAnchorTime,
                            anchorDate: clockAnchorDate,
                            isPlaying: snapshot.isPlaying,
                            gapStart: 0,
                            gapEnd: first.startTime - 0.25
                        )
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                    }

                    ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                        let currentActive = activeLineIndex ?? 0
                        let isBeforeFirstStart = (document.lines.first?.startTime ?? 0) >= 3.5
                            && snapshot.currentTime < ((document.lines.first?.startTime ?? 0) - 0.35)
                        let isActive = !isBeforeFirstStart && index == currentActive
                        let distance = isBeforeFirstStart ? (index + 1) : abs(index - currentActive)

                        // Long interlude 3-dot breathing indicator (>3.5s instrumental gap before this line)
                        if index > 0 {
                            let prev = document.lines[index - 1]
                            let gap = line.startTime - prev.endTime
                            if gap >= 3.5,
                               snapshot.currentTime >= prev.endTime,
                               snapshot.currentTime < line.startTime - 0.35 {
                                IntroBreathingDotsView(
                                    anchorTime: clockAnchorTime,
                                    anchorDate: clockAnchorDate,
                                    isPlaying: snapshot.isPlaying,
                                    gapStart: prev.endTime,
                                    gapEnd: line.startTime - 0.25
                                )
                                .transition(.scale(scale: 0.7).combined(with: .opacity))
                            }
                        }

                        lyricRow(line: line, isActive: isActive, distance: distance)
                            .id(line.id)
                    }

                    Color.clear.frame(height: 110)
                }
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .white, location: 0.08),
                        .init(color: .white, location: 0.82),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onScrollPhaseChange { _, newPhase in
                handleScrollPhaseChange(newPhase, proxy: proxy)
            }
            .onChange(of: activeLineID) { _, newID in
                guard !isUserScrolling, let newID else { return }
                withAnimation(.spring(response: 0.50, dampingFraction: 0.84)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
            .onAppear {
                if let activeLineID {
                    proxy.scrollTo(activeLineID, anchor: .center)
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: seekHapticTrigger)
    }

    @ViewBuilder
    private func lyricRow(line: TimedLyricLine, isActive: Bool, distance: Int) -> some View {
        let blurAmount: CGFloat = {
            if isActive || isUserScrolling || reduceMotion { return 0 }
            switch distance {
            case 0: return 0
            case 1: return 1.5
            case 2: return 3.0
            default: return 4.5
            }
        }()

        let textOpacity: Double = {
            if isActive { return 1.0 }
            if isUserScrolling { return 0.68 }
            switch distance {
            case 1: return 0.45
            case 2: return 0.34
            default: return 0.25
            }
        }()

        let scale: CGFloat = isActive ? 1.0 : max(0.92, 0.965 - CGFloat(distance) * 0.008)

        Button {
            seekHapticTrigger += 1
            scrollReturnTask?.cancel()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.84)) {
                isUserScrolling = false
            }
            clockAnchorTime = line.startTime
            clockAnchorDate = Date()
            Task {
                await coordinator.seek(to: line.startTime)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                if isActive {
                    // Performance isolation: ONLY the active lyric line drives a 60fps TimelineView.
                    TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !snapshot.isPlaying)) { context in
                        let elapsed = snapshot.isPlaying ? max(0, context.date.timeIntervalSince(clockAnchorDate)) : 0
                        let liveTime = clockAnchorTime + elapsed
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
            .animation(.spring(response: 0.50, dampingFraction: 0.84), value: isActive)
            .animation(.spring(response: 0.36, dampingFraction: 0.85), value: isUserScrolling)
            .contentShape(Rectangle())
        }
        .buttonStyle(LyricLinePressStyle())
    }

    // MARK: - Scroll & Clock Helpers

    private func handleScrollPhaseChange(_ phase: ScrollPhase, proxy: ScrollViewProxy) {
        switch phase {
        case .tracking, .interacting, .decelerating:
            scrollReturnTask?.cancel()
            if !isUserScrolling {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    isUserScrolling = true
                }
            }
        case .idle:
            scrollReturnTask?.cancel()
            scrollReturnTask = Task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    withAnimation(.spring(response: 0.52, dampingFraction: 0.84)) {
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

    private func syncClockAnchor() {
        clockAnchorTime = snapshot.currentTime
        clockAnchorDate = Date()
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
    let anchorTime: TimeInterval
    let anchorDate: Date
    let isPlaying: Bool
    let gapStart: TimeInterval
    let gapEnd: TimeInterval

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isPlaying)) { context in
            let elapsed = isPlaying ? max(0, context.date.timeIntervalSince(anchorDate)) : 0
            let liveTime = anchorTime + elapsed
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
            .animation(.spring(response: 0.28, dampingFraction: 0.72), value: configuration.isPressed)
    }
}
