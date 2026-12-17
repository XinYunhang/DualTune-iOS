import SwiftUI

/// 1:1 Apple Music synced lyrics view, strictly decoupled from `StreamAudioEngine`:
/// - Reads ONLY `LyricsSyncEngine` (`activeLineIndex`, `activeBreathingIndex`, `isClockRunning`, `clockRevision`)
///   so buffering, volume, or queue changes never trigger full lyric tree diffs.
/// - Pure alpha `.mask` feathering keeps `FluidArtworkBackgroundView` 100% seamless without dark edge bands.
/// - Horizontal `24pt` inner margin on `LazyVStack` ensures left-edge lyric glow never clips.
struct AppleMusicLyricsView: View {
    @Bindable var coordinator: AppCoordinator
    let lyricsSync: LyricsSyncEngine
    let currentTrack: Track?
    let controlsHidden: Bool
    let setControlsHidden: (Bool) -> Void

    @State private var scrollIntent = LyricScrollIntent()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isUserScrolling: Bool = false
    @State private var scrollReturnTask: Task<Void, Never>?
    @State private var seekHapticTrigger: Int = 0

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
                    GeometryReader { viewport in
                        lyricsScrollBody(document: document, minimumHeight: viewport.size.height)
                    }
                }
            } else {
                emptyPlaceholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sensoryFeedback(.impact(weight: .light), trigger: seekHapticTrigger)
        .onAppear {
            lyricsSync.setViewActive(true)
        }
        .onDisappear {
            scrollReturnTask?.cancel()
            scrollReturnTask = nil
            isUserScrolling = false
            scrollIntent.beginPhase(dragging: false)
            lyricsSync.setViewActive(false)
        }
    }

    // MARK: - Synced Lyrics Scroll Stage (Pure Alpha Mask + Inner 24pt Padding)

    private func lyricsScrollBody(document: ParsedLyricsDocument, minimumHeight: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 28) {
                    Color.clear.frame(height: 36)

                    if activeBreathingIndex == -1, let first = document.lines.first {
                        IntroBreathingDotsView(
                            lyricsSync: lyricsSync,
                            isPaused: !lyricsSync.isClockRunning,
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
                                isPaused: !lyricsSync.isClockRunning,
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
                .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .topLeading)
                .background {
                    // Only blank space handles recall. Lyric buttons keep their normal seek action.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { setControlsHidden(false) }
                        .allowsHitTesting(controlsHidden)
                        .accessibilityHidden(true)
                }
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.08),
                        .init(color: .black, location: 0.86),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y
            } action: { old, new in
                if let hidden = scrollIntent.change(by: new - old, hidden: controlsHidden) {
                    setControlsHidden(hidden)
                }
            }
            .onScrollPhaseChange { _, newPhase in
                scrollIntent.beginPhase(dragging: newPhase == .interacting)
                handleScrollPhaseChange(newPhase, proxy: proxy)
            }
            .onChange(of: lyricsSync.activeLineIndex) { _, newIndex in
                guard !isUserScrolling,
                      document.lines.indices.contains(newIndex) else {
                    return
                }
                let targetID = document.lines[newIndex].id
                withAnimation(.smooth(duration: 0.45)) {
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
            if isActive || isUserScrolling || reduceMotion {
                return 0
            }
            switch distance {
            case 0: return 0
            case 1: return 1.2
            case 2: return 2.2
            default: return 3.0
            }
        }()

        let textOpacity: Double = {
            if isActive { return 1.0 }
            if isUserScrolling { return 0.68 }
            switch distance {
            case 0: return 1.0
            case 1: return 0.45
            case 2: return 0.30
            default: return 0.20
            }
        }()

        let scale: CGFloat = isActive || reduceMotion ? 1.0 : max(0.93, 0.965 - CGFloat(distance) * 0.008)

        Button {
            seekHapticTrigger += 1
            scrollReturnTask?.cancel()
            isUserScrolling = false
            lyricsSync.tapLine(line, atIndex: index)
            withAnimation(.smooth(duration: 0.45)) {
                proxy.scrollTo(line.id, anchor: .center)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if isActive {
                        ZStack(alignment: .leading) {
                            StaticLyricGlowBackdrop(text: line.text)
                                .equatable()

                            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !lyricsSync.isClockRunning)) { _ in
                                let _ = lyricsSync.clockRevision
                                let liveTime = lyricsSync.currentEffectiveTime(forLine: line)
                                WordTimedKaraokeLineView(
                                    line: line,
                                    time: liveTime,
                                    configuration: KaraokeConfiguration(
                                        dimColor: .white.opacity(0.38),
                                        litColor: .white,
                                        bounceHeight: 1.2,
                                        bounceScale: 0.010
                                    )
                                )
                            }
                        }
                    } else {
                        Text(line.text)
                            .font(.system(size: 29, weight: .bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.leading)
                    }
                }
                .transaction { $0.animation = nil }
                .opacity(textOpacity)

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
            .animation(reduceMotion ? nil : .smooth(duration: 0.36), value: distance)
            .animation(.smooth(duration: 0.30), value: isActive)
            .animation(.smooth(duration: 0.30), value: isUserScrolling)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Scroll Handling

    private func handleScrollPhaseChange(_ phase: ScrollPhase, proxy: ScrollViewProxy) {
        switch phase {
        case .tracking, .interacting:
            scrollReturnTask?.cancel()
            scrollReturnTask = nil
            if !isUserScrolling {
                isUserScrolling = true
            }
        case .decelerating, .idle:
            // Start on release, without restarting the delay when momentum ends.
            guard isUserScrolling, scrollReturnTask == nil else { return }
            scrollReturnTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                scrollReturnTask = nil
                withAnimation(.smooth(duration: 0.45)) {
                    isUserScrolling = false
                    if let activeLineID {
                        proxy.scrollTo(activeLineID, anchor: .center)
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
