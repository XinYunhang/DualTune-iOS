import SwiftUI

/// Full-screen Apple Music-style synced lyrics stage sharing the underlying fluid backdrop.
/// Performance-isolated: `TimelineView` wraps ONLY the single currently active lyric line,
/// while inactive lines use progressive AMLL-inspired depth blur and tap-to-seek.
struct AppleMusicLyricsView: View {
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine
    let onReturnToCover: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var clockAnchorTime: TimeInterval = 0
    @State private var clockAnchorDate: Date = Date()
    @State private var isUserScrolling: Bool = false
    @State private var scrollReturnTask: Task<Void, Never>?
    @State private var seekHapticTrigger: Int = 0
    @State private var toggleHapticTrigger: Int = 0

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
        VStack(alignment: .leading, spacing: 12) {
            compactHeader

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
        }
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

    // MARK: - Compact Top Header

    private var compactHeader: some View {
        HStack(spacing: 12) {
            Button {
                onReturnToCover()
            } label: {
                HStack(spacing: 12) {
                    ArtworkThumbnailView(
                        url: snapshot.currentTrack?.coverURL,
                        cornerRadius: 8,
                        fallbackSymbol: "music.note",
                        fallbackAccent: Color.white
                    )
                    .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(snapshot.currentTrack?.title ?? "未在播放")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color.white)
                            .lineLimit(1)

                        Text(snapshot.currentTrack?.artistDisplay ?? "-")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.68))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回专辑封面")

            if document?.hasTranslation == true {
                Button {
                    toggleHapticTrigger += 1
                    withAnimation(.easeInOut(duration: 0.2)) {
                        coordinator.showLyricTranslation.toggle()
                    }
                } label: {
                    Text("译")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(coordinator.showLyricTranslation ? Color.black : Color.white.opacity(0.85))
                        .frame(width: 28, height: 28)
                        .background(coordinator.showLyricTranslation ? Color.white : Color.white.opacity(0.16))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.impact(weight: .light), trigger: toggleHapticTrigger)
                .accessibilityLabel(coordinator.showLyricTranslation ? "隐藏歌词翻译" : "显示歌词翻译")
            }
        }
        .padding(.top, 4)
    }

    // MARK: - Synced Lyrics Scroll Stage

    private func lyricsScrollBody(document: ParsedLyricsDocument) -> some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 24) {
                    Color.clear.frame(height: 60)

                    ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                        let currentActive = activeLineIndex ?? 0
                        let isActive = index == currentActive
                        let distance = abs(index - currentActive)

                        lyricRow(line: line, isActive: isActive, distance: distance)
                            .id(line.id)
                    }

                    Color.clear.frame(height: 160)
                }
            }
            .onScrollPhaseChange { _, newPhase in
                handleScrollPhaseChange(newPhase, proxy: proxy)
            }
            .onChange(of: activeLineID) { _, newID in
                guard !isUserScrolling, let newID else { return }
                withAnimation(.spring(response: 0.52, dampingFraction: 0.84)) {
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
        let blurAmount: CGFloat = (isActive || isUserScrolling || reduceMotion)
            ? 0
            : min(CGFloat(distance) * 1.15, 4.2)
        let inactiveOpacity: Double = isUserScrolling
            ? 0.65
            : max(0.22, 0.52 - Double(distance) * 0.06)
        let scale: CGFloat = isActive ? 1.0 : max(0.92, 0.96 - CGFloat(distance) * 0.008)

        Button {
            seekHapticTrigger += 1
            scrollReturnTask?.cancel()
            isUserScrolling = false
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
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(Color.white.opacity(inactiveOpacity))
                        .multilineTextAlignment(.leading)
                }

                if coordinator.showLyricTranslation,
                   let translation = line.translation,
                   !translation.isEmpty {
                    Text(translation)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(isActive ? Color.white.opacity(0.84) : Color.white.opacity(inactiveOpacity * 0.85))
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .scaleEffect(scale, anchor: .leading)
            .blur(radius: blurAmount)
            .animation(.spring(response: 0.50, dampingFraction: 0.84), value: isActive)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Scroll & Clock Helpers

    private func handleScrollPhaseChange(_ phase: ScrollPhase, proxy: ScrollViewProxy) {
        switch phase {
        case .tracking, .interacting, .decelerating:
            scrollReturnTask?.cancel()
            if !isUserScrolling {
                withAnimation(.easeOut(duration: 0.18)) {
                    isUserScrolling = true
                }
            }
        case .idle:
            scrollReturnTask?.cancel()
            scrollReturnTask = Task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    withAnimation(.spring(response: 0.54, dampingFraction: 0.85)) {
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
