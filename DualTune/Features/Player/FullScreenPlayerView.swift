import Combine
import SwiftUI

private enum PlayerDisplayMode: Equatable, Sendable {
    case nowPlaying
    case lyrics
    case queue
}

/// 1:1 Apple Music-inspired full-screen player presented via native iOS `.fullScreenCover` + `.navigationTransition(.zoom)`.
/// Uses system native `.matchedGeometryEffect` + `.geometryGroup()` for smooth Cover <-> Lyrics switching,
/// native `.symbolEffect` / `.contentTransition` for controls, and `.sensoryFeedback` for tactile responses.
struct FullScreenPlayerView: View {
    @Bindable var coordinator: AppCoordinator
    let audioEngine: StreamAudioEngine
    let sleepTimer: SleepTimerManager

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visibleSnapshot: PlaybackSnapshot?
    @Namespace private var modeNamespace

    @State private var lyricsControlsHidden = false
    @State private var displayMode: PlayerDisplayMode = .nowPlaying
    @State private var isShowingCustomTimerSheet = false
    @State private var isShowingDiagnosticsSheet = false
    @State private var customMinutesDraft: Int = 25

    @State private var prevBounceTrigger: Int = 0
    @State private var nextBounceTrigger: Int = 0
    @State private var playPauseHapticTrigger: Int = 0
    @State private var favoriteHapticTrigger: Int = 0
    @State private var translationHapticTrigger: Int = 0
    @State private var modeHapticTrigger: Int = 0

    private var snapshot: PlaybackSnapshot {
        visibleSnapshot ?? audioEngine.snapshot
    }

    // Progress, buffering metrics and fade volume belong to their leaf views.
    private func updatePresentation(_ next: PlaybackSnapshot) {
        if let old = visibleSnapshot,
           old.status == next.status, old.currentTrack == next.currentTrack,
           old.currentStream == next.currentStream, old.currentIndex == next.currentIndex,
           old.queueMode == next.queueMode, old.duration == next.duration,
           old.queue == next.queue { return }
        visibleSnapshot = next
    }

    private var isTrialStream: Bool {
        snapshot.currentStream?.isTrial == true || snapshot.currentTrack?.isTrial == true
    }

    private var activeLyricsHasTranslation: Bool {
        guard let currentID = snapshot.currentTrack?.id,
              coordinator.activeLyricsTrackID == currentID else {
            return false
        }
        return coordinator.activeLyricsDocument?.hasTranslation == true
    }

    var body: some View {
        ZStack {
            FluidArtworkBackgroundView(artworkURL: snapshot.currentTrack?.coverURL)
                .equatable()
                .ignoresSafeArea(.all)

            VStack(spacing: 0) {
                topHandleBar
                    .padding(.horizontal, 24)

                VStack(spacing: 8) {
                    switch displayMode {
                    case .nowPlaying:
                        nowPlayingUpperStage
                            .padding(.horizontal, 24)
                    case .lyrics:
                        lyricsUpperStage
                    case .queue:
                        queueStage
                            .padding(.horizontal, 24)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if displayMode != .queue {
                        movingArtwork
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }

                VStack(spacing: 0) {
                    if displayMode == .lyrics && activeLyricsHasTranslation {
                        floatingTranslationBar
                            .transition(.opacity)
                    }
                    if displayMode != .queue {
                        persistentControlDeck
                    }
                    bottomModeBar
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: lyricsControlsHidden ? 0 : nil, alignment: .top)
                .opacity(lyricsControlsHidden ? 0 : 1)
                .allowsHitTesting(!lyricsControlsHidden)
                .accessibilityHidden(lyricsControlsHidden)
            }
            .ignoresSafeArea(.container, edges: lyricsControlsHidden ? .bottom : [])
        }
        .preferredColorScheme(.dark)
        .sensoryFeedback(.impact(weight: .light), trigger: modeHapticTrigger)
        .onReceive(audioEngine.snapshotPublisher, perform: updatePresentation)
        .onChange(of: snapshot.currentTrack?.id) { _, _ in setLyricsControlsHidden(false) }
        .task(id: snapshot.currentTrack?.id) {
            coordinator.loadLyricsIfNeeded(for: snapshot.currentTrack)
        }
        .sheet(isPresented: $isShowingCustomTimerSheet) {
            CustomSleepTimerSheet(initialMinutes: customMinutesDraft) { selectedMinutes in
                customMinutesDraft = selectedMinutes
                sleepTimer.start(option: .custom(minutes: selectedMinutes))
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isShowingDiagnosticsSheet) {
            StreamDiagnosticsSheet(
                track: snapshot.currentTrack,
                stream: snapshot.currentStream,
                status: snapshot.status
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Native Mode Switch

    private func setLyricsControlsHidden(_ hidden: Bool) {
        guard displayMode == .lyrics, lyricsControlsHidden != hidden else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .smooth(duration: 0.38)) {
            lyricsControlsHidden = hidden
        }
    }

    private func switchDisplayMode(to target: PlayerDisplayMode) {
        guard displayMode != target else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.48, bounce: 0.025)) {
            lyricsControlsHidden = false
            displayMode = target
        }
    }

    // MARK: - Top Handle

    private var topHandleBar: some View {
        HStack {
            Spacer()
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.35))
                .frame(width: 36, height: 5)
            Spacer()
        }
        .overlay(alignment: .trailing) {
            SleepCountdownView(sleepTimer: sleepTimer)
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
        .contentShape(Rectangle())
    }

    // MARK: - Mode 1: Now Playing Upper Stage

    // Only the layout slots change. The artwork and its image loader stay mounted.
    private var artworkSlot: some View {
        Color.clear
            .matchedGeometryEffect(id: "playerArtwork", in: modeNamespace)
    }

    private var movingArtwork: some View {
        let compact = displayMode == .lyrics
        let resting = !compact && !showsPauseSymbol
        return ArtworkThumbnailView(
            url: snapshot.currentTrack?.coverURL,
            large: true,
            cornerRadius: compact ? 8 : 12,
            fallbackSymbol: "music.note",
            fallbackAccent: .white
        )
        .aspectRatio(1, contentMode: .fit)
        .shadow(
            color: .black.opacity(compact ? 0 : (resting ? 0.18 : 0.38)),
            radius: compact ? 0 : (resting ? 10 : 23),
            y: compact ? 0 : (resting ? 5 : 13)
        )
        .scaleEffect(resting && !reduceMotion ? 0.92 : 1)
        .animation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.10), value: showsPauseSymbol)
        .geometryGroup()
        .matchedGeometryEffect(id: "playerArtwork", in: modeNamespace, isSource: false)
    }

    private var nowPlayingUpperStage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 4)

            artworkSlot
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: 356)

            Spacer(minLength: 16)

            trackMetaRow
            inlineNoticeSection
                .padding(.top, 6)
        }
        .padding(.bottom, 12)
        .transition(.identity)
    }

    private func trackTitle(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 3) {
            Text(snapshot.currentTrack?.title ?? "未在播放")
                .font(.system(size: compact ? 16 : 22, weight: .bold))
                .foregroundStyle(.white)
            Text(snapshot.currentTrack?.artistDisplay ?? "选择歌曲开始播放")
                .font(.system(size: compact ? 14 : 19))
                .foregroundStyle(.white.opacity(0.65))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .geometryGroup()
        .matchedGeometryEffect(id: "trackTitle", in: modeNamespace, properties: .position, anchor: .leading)
    }

    private var trackMetaRow: some View {
        HStack(alignment: .center, spacing: 12) {
            trackTitle(compact: false)
            rightActionButtons
                .matchedGeometryEffect(id: "trackActions", in: modeNamespace, properties: .position)
        }
    }

    private var rightActionButtons: some View {
        HStack(spacing: 12) {
            let currentTrack = snapshot.currentTrack
            let isFav = currentTrack.map { coordinator.isFavorite($0) } ?? false

            Button {
                guard let currentTrack else { return }
                favoriteHapticTrigger += 1
                coordinator.toggleFavorite(currentTrack)
            } label: {
                Image(systemName: isFav ? "star.fill" : "star")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isFav ? Color.yellow : Color.white.opacity(0.88))
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: favoriteHapticTrigger)
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(currentTrack == nil)
            .sensoryFeedback(.impact(weight: .light), trigger: favoriteHapticTrigger)
            .accessibilityLabel(isFav ? "取消收藏" : "收藏歌曲")

            moreOptionsMenu
        }
    }

    private var moreOptionsMenu: some View {
        Menu {
            Menu {
                ForEach(PreferredAudioQuality.allCases) { quality in
                    Button {
                        coordinator.selectAudioQuality(quality, reloadCurrentTrack: true)
                    } label: {
                        if coordinator.preferredQuality == quality {
                            Label(quality.displayTitle, systemImage: "checkmark")
                        } else {
                            Text(quality.displayTitle)
                        }
                    }
                }
            } label: {
                Label("音质选择（\(coordinator.preferredQuality.shortLabel)）", systemImage: "hifispeaker")
            }

            SleepOptionsMenu(
                sleepTimer: sleepTimer,
                customMinutesDraft: $customMinutesDraft,
                isShowingCustomTimerSheet: $isShowingCustomTimerSheet
            )

            Menu {
                ForEach(PlaybackQueueMode.allCases, id: \.self) { mode in
                    Button {
                        audioEngine.setQueueMode(mode)
                    } label: {
                        if snapshot.queueMode == mode {
                            Label(mode.displayName, systemImage: "checkmark")
                        } else {
                            Text(mode.displayName)
                        }
                    }
                }
            } label: {
                Label("播放模式（\(snapshot.queueMode.displayName)）", systemImage: queueModeIcon(snapshot.queueMode))
            }

            Menu {
                let trackID = snapshot.currentTrack?.id
                let currentOffset = coordinator.lyricOffset(for: trackID)

                Button {
                    if let trackID {
                        coordinator.adjustLyricOffset(for: trackID, delta: 0.5)
                    }
                } label: {
                    Label("提前 0.5s", systemImage: "backward.end")
                }
                .disabled(trackID == nil)

                Button {
                    if let trackID {
                        coordinator.adjustLyricOffset(for: trackID, delta: 0.2)
                    }
                } label: {
                    Label("提前 0.2s", systemImage: "gobackward")
                }
                .disabled(trackID == nil)

                Button {
                    if let trackID {
                        coordinator.resetLyricOffset(for: trackID)
                    }
                } label: {
                    if abs(currentOffset) < 0.05 {
                        Label("恢复默认 (0.0s)", systemImage: "checkmark")
                    } else {
                        Text("恢复默认 (0.0s)")
                    }
                }
                .disabled(trackID == nil)

                Button {
                    if let trackID {
                        coordinator.adjustLyricOffset(for: trackID, delta: -0.2)
                    }
                } label: {
                    Label("延后 0.2s", systemImage: "goforward")
                }
                .disabled(trackID == nil)

                Button {
                    if let trackID {
                        coordinator.adjustLyricOffset(for: trackID, delta: -0.5)
                    }
                } label: {
                    Label("延后 0.5s", systemImage: "forward.end")
                }
                .disabled(trackID == nil)
            } label: {
                Label(
                    "歌词时间微调（\(coordinator.formattedLyricOffset(for: snapshot.currentTrack?.id))）",
                    systemImage: "clock.arrow.2.circlepath"
                )
            }

            Divider()

            Button {
                isShowingDiagnosticsSheet = true
            } label: {
                Label("查看直链诊断", systemImage: "info.circle")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.88))
                .frame(width: 30, height: 30)
                .background(Color.white.opacity(0.14))
                .clipShape(Circle())
        }
        .accessibilityLabel("更多播放选项")
    }

    @ViewBuilder
    private var inlineNoticeSection: some View {
        if case let .failed(_, error) = snapshot.status {
            Text("\(error.shortCode)：\(error.localizedDescription)")
                .font(.caption)
                .foregroundStyle(Color.red)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if isTrialStream {
            Text("当前命中 30 秒试听流，请确认对应平台 VIP 登录状态")
                .font(.caption)
                .foregroundStyle(Color.orange)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            SleepFadeNotice(sleepTimer: sleepTimer, audioEngine: audioEngine)
        }
    }

    // MARK: - Mode 2: Lyrics Upper Stage (Native Matched Artwork + Seamless Lyrics)

    @ViewBuilder
    private var lyricsUpperStage: some View {
        lyricsTopCompactHeader
            .padding(.horizontal, 24)
            .transition(.identity)

        AppleMusicLyricsView(
            coordinator: coordinator,
            lyricsSync: coordinator.lyricsSync,
            currentTrack: snapshot.currentTrack,
            controlsHidden: lyricsControlsHidden,
            setControlsHidden: setLyricsControlsHidden
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.asymmetric(
            insertion: .opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.98, anchor: .top))
                .animation(.smooth(duration: 0.30).delay(reduceMotion ? 0 : 0.12)),
            removal: .opacity.animation(.easeOut(duration: 0.14))
        ))
    }

    private var lyricsTopCompactHeader: some View {
        HStack(spacing: 12) {
            Button {
                if lyricsControlsHidden {
                    setLyricsControlsHidden(false)
                    return
                }
                modeHapticTrigger += 1
                switchDisplayMode(to: .nowPlaying)
            } label: {
                HStack(spacing: 12) {
                    artworkSlot
                        .frame(width: 50, height: 50)
                    trackTitle(compact: true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(lyricsControlsHidden ? "显示播放控制" : "返回专辑封面")

            rightActionButtons
                .matchedGeometryEffect(id: "trackActions", in: modeNamespace, properties: .position)
        }
        .padding(.bottom, 4)
    }

    private var floatingTranslationBar: some View {
        HStack {
            Button {
                translationHapticTrigger += 1
                withAnimation(.smooth(duration: 0.30)) {
                    coordinator.showLyricTranslation.toggle()
                }
            } label: {
                Group {
                    if coordinator.showLyricTranslation {
                        Text("译")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.black)
                            .frame(width: 36, height: 36)
                            .background(Color.white)
                            .clipShape(Circle())
                    } else {
                        Text("译")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 36, height: 36)
                            .glassEffect(.regular.interactive(), in: Circle())
                    }
                }
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .light), trigger: translationHapticTrigger)
            .accessibilityLabel(coordinator.showLyricTranslation ? "隐藏歌词翻译" : "显示歌词翻译")

            Spacer()
        }
        .padding(.bottom, 6)
    }

    // MARK: - Persistent Bottom Control Deck (Shared by Now Playing & Lyrics)

    private var persistentControlDeck: some View {
        VStack(spacing: 0) {
            PlayerProgressDeckView(
                timeStore: audioEngine.timeStore,
                snapshot: snapshot,
                isTrialStream: isTrialStream,
                qualityBadgeLabel: activeQualityBadgeLabel,
                onSeekCommitted: { target in
                    audioEngine.seek(to: target, source: "progressSlider")
                }
            )

            transportSection
                .padding(.top, 16)

            PlayerVolumeBarView()
                .padding(.top, 16)
                .padding(.bottom, 12)
        }
    }

    private var activeQualityBadgeLabel: String? {
        guard let quality = snapshot.currentStream?.quality ?? snapshot.currentTrack?.availableQuality,
              snapshot.currentTrack != nil else {
            return nil
        }
        if isTrialStream {
            return "试听"
        }
        switch quality {
        case .hiRes:
            return "Hi-Res"
        case .lossless:
            return "无损"
        case .exhigh:
            return "HQ"
        case .higher:
            return "较高"
        case .standard:
            return "标准"
        case .trial:
            return "试听"
        }
    }

    private var isInitialTrackLoading: Bool {
        switch snapshot.status {
        case .resolvingStream, .loading:
            return true
        default:
            return false
        }
    }

    private var showsPauseSymbol: Bool {
        switch snapshot.status {
        case .playing, .buffering:
            return true
        default:
            return false
        }
    }

    private var transportSection: some View {
        HStack(spacing: 40) {
            Button {
                prevBounceTrigger += 1
                audioEngine.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(snapshot.queue.isEmpty ? Color.white.opacity(0.35) : Color.white)
                    .symbolEffect(.bounce, value: prevBounceTrigger)
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(snapshot.queue.isEmpty)
            .sensoryFeedback(.impact(weight: .medium), trigger: prevBounceTrigger)

            Button {
                playPauseHapticTrigger += 1
                audioEngine.togglePlayPause()
            } label: {
                Image(systemName: showsPauseSymbol ? "pause.fill" : "play.fill")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(snapshot.currentTrack == nil && snapshot.queue.isEmpty ? Color.white.opacity(0.35) : .white)
                    .contentTransition(.symbolEffect(.replace))
                    .opacity(isInitialTrackLoading ? 0 : 1)
                    .frame(width: 64, height: 64)
                    .overlay {
                        if isInitialTrackLoading { ProgressView().tint(.white) }
                    }
                    .animation(.smooth(duration: 0.18), value: isInitialTrackLoading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(snapshot.currentTrack == nil && snapshot.queue.isEmpty)
            .sensoryFeedback(.impact(weight: .medium), trigger: playPauseHapticTrigger)

            Button {
                nextBounceTrigger += 1
                audioEngine.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(snapshot.queue.isEmpty ? Color.white.opacity(0.35) : Color.white)
                    .symbolEffect(.bounce, value: nextBounceTrigger)
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(snapshot.queue.isEmpty)
            .sensoryFeedback(.impact(weight: .medium), trigger: nextBounceTrigger)
        }
    }

    // MARK: - Mode 3: Queue Drawer Stage

    private var queueStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            queueCompactHeader

            HStack(spacing: 8) {
                Text("待播清单（\(snapshot.queue.count)）")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Color.white)

                Spacer()

                ForEach(PlaybackQueueMode.allCases, id: \.self) { mode in
                    let isSelected = snapshot.queueMode == mode
                    Button {
                        modeHapticTrigger += 1
                        audioEngine.setQueueMode(mode)
                    } label: {
                        Image(systemName: queueModeIcon(mode))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? Color.black : Color.white.opacity(0.85))
                            .frame(width: 30, height: 28)
                            .background(isSelected ? Color.white : Color.white.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(mode.displayName)
                }

                if !snapshot.queue.isEmpty {
                    Button {
                        audioEngine.clearQueue()
                    } label: {
                        Text("清空")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(Color.white.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if snapshot.queue.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "list.bullet")
                        .font(.system(size: 36))
                        .foregroundStyle(Color.white.opacity(0.45))
                    Text("播放队列为空")
                        .font(.headline)
                        .foregroundStyle(Color.white)
                    Text("在搜索或资料库中添加歌曲即可在此切换排序与删除。")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.68))
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List {
                    ForEach(Array(snapshot.queue.enumerated()), id: \.offset) { index, track in
                        queueTrackRow(track: track, index: index)
                            .listRowBackground(Color.clear)
                            .listRowSeparatorTint(Color.white.opacity(0.12))
                    }
                    .onDelete { offsets in
                        for index in offsets.sorted(by: >) {
                            audioEngine.removeFromQueue(at: index)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func queueTrackRow(track: Track, index: Int) -> some View {
        let isCurrent = snapshot.currentIndex == index
        return Button {
            audioEngine.play(tracks: snapshot.queue, startIndex: index)
        } label: {
            HStack(spacing: 12) {
                ArtworkThumbnailView(
                    url: track.coverURL,
                    cornerRadius: 8,
                    fallbackSymbol: "music.note",
                    fallbackAccent: Color.white
                )
                .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.subheadline.weight(isCurrent ? .bold : .medium))
                        .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.92))
                        .lineLimit(1)

                    Text("\(track.artistDisplay) · \(track.formattedDuration)")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.65))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isCurrent {
                    Image(systemName: snapshot.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color.white)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var queueCompactHeader: some View {
        HStack(spacing: 12) {
            ArtworkThumbnailView(
                url: snapshot.currentTrack?.coverURL,
                cornerRadius: 8,
                fallbackSymbol: "music.note",
                fallbackAccent: Color.white
            )
            .frame(width: 50, height: 50)

            VStack(alignment: .leading, spacing: 2) {
                Text(snapshot.currentTrack?.title ?? "未在播放")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)

                Text(snapshot.currentTrack?.artistDisplay ?? "-")
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.70))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                playPauseHapticTrigger += 1
                audioEngine.togglePlayPause()
            } label: {
                Image(systemName: showsPauseSymbol ? "pause.fill" : "play.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(snapshot.currentTrack == nil && snapshot.queue.isEmpty)
            .sensoryFeedback(.impact(weight: .medium), trigger: playPauseHapticTrigger)
        }
        .padding(.top, 4)
    }

    // MARK: - Borderless Bottom 3-Icon Bar

    private var bottomModeBar: some View {
        HStack(alignment: .top, spacing: 0) {
            modeToggleButton(
                mode: .lyrics,
                icon: "quote.bubble",
                label: "歌词"
            )

            AudioRoutePickerButton()

            modeToggleButton(
                mode: .queue,
                icon: "list.bullet",
                label: "队列"
            )
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }

    private func modeToggleButton(mode: PlayerDisplayMode, icon: String, label: String) -> some View {
        let isActive = displayMode == mode
        return Button {
            modeHapticTrigger += 1
            let next: PlayerDisplayMode = (displayMode == mode) ? .nowPlaying : mode
            switchDisplayMode(to: next)
        } label: {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(isActive ? 0.22 : 0))
                    .frame(width: 36, height: 36)
                    .scaleEffect(isActive || reduceMotion ? 1 : 0.82)
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.72))
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - Helpers

    private func queueModeIcon(_ mode: PlaybackQueueMode) -> String {
        switch mode {
        case .sequential:
            return "repeat"
        case .repeatOne:
            return "repeat.1"
        case .shuffle:
            return "shuffle"
        }
    }
}

/// Isolated `@Observable` progress deck view so `0.25s` playback time ticks ONLY redraw
/// the progress bar & timestamps without re-evaluating `FullScreenPlayerView`.
private struct PlayerProgressDeckView: View {
    var timeStore: PlaybackTimeStore
    let snapshot: PlaybackSnapshot
    let isTrialStream: Bool
    let qualityBadgeLabel: String?
    let onSeekCommitted: (TimeInterval) -> Void

    @State private var isDraggingSlider = false
    @State private var dragPreviewTime: TimeInterval = 0

    private var displayedTime: TimeInterval {
        if isDraggingSlider {
            return dragPreviewTime
        }
        return timeStore.currentTime
    }

    private var totalDuration: TimeInterval {
        let storeDur = timeStore.duration
        let snapDur = snapshot.duration
        let trackDur = snapshot.currentTrack?.duration ?? 0
        return max(1, storeDur > 0 ? storeDur : (snapDur > 0 ? snapDur : trackDur))
    }

    private var progressFraction: Double {
        guard totalDuration > 0 else { return 0 }
        return min(max(0, displayedTime / totalDuration), 1)
    }

    var body: some View {
        VStack(spacing: 4) {
            FlatCapsuleSlider(
                progress: progressFraction,
                isEnabled: snapshot.currentTrack != nil,
                onEditingChanged: { editing in
                    if editing {
                        if !isDraggingSlider {
                            dragPreviewTime = displayedTime
                            isDraggingSlider = true
                        }
                    } else if isDraggingSlider {
                        isDraggingSlider = false
                        let target = min(max(0, dragPreviewTime), totalDuration)
                        onSeekCommitted(target)
                    }
                },
                onValueChanged: { ratio in
                    dragPreviewTime = ratio * totalDuration
                }
            )

            HStack(alignment: .center) {
                Text(formatTime(displayedTime))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.55))

                Spacer()

                if let qualityBadgeLabel {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform")
                            .font(.system(size: 9, weight: .bold))
                        Text(qualityBadgeLabel)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(isTrialStream ? Color.orange : Color.white.opacity(0.84))
                    .padding(.horizontal, 8)
                    .frame(height: 18)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Capsule(style: .continuous))
                }

                Spacer()

                Text("-\(formatTime(max(0, totalDuration - displayedTime)))")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.55))
            }
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Lightweight diagnostic sheet accessed via `··· -> 查看直链诊断`.
private struct StreamDiagnosticsSheet: View {
    let track: Track?
    let stream: PlayableStream?
    let status: PlaybackStatus
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("曲目信息") {
                    LabeledContent("歌名", value: track?.title ?? "-")
                    LabeledContent("歌手", value: track?.artistDisplay ?? "-")
                    LabeledContent("来源平台", value: track?.platform.displayName ?? "-")
                    LabeledContent("状态", value: status.statusLabel)
                }

                if let stream {
                    Section("音频直链诊断") {
                        LabeledContent("CDN 域名", value: stream.url.isFileURL ? "本地缓存文件" : stream.hostForLogging)
                        LabeledContent("命中音质", value: stream.quality.displayLabel)
                        LabeledContent("码率", value: stream.bitrateKbps.map { "\($0) kbps" } ?? "-")
                        LabeledContent("封装格式", value: stream.fileExtension ?? "-")
                        LabeledContent("试听片段", value: stream.isTrial ? "是" : "否")
                        LabeledContent(
                            "透传头",
                            value: stream.requestHeaders.isEmpty ? "<none>" : stream.requestHeaders.keys.sorted().joined(separator: ", ")
                        )
                    }
                }
            }
            .navigationTitle("直链诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
        }
    }
}

/// Custom 1...180 minute sleep timer picker sheet with steppers and estimated stop time preview.
private struct CustomSleepTimerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var minutes: Int
    let onConfirm: (Int) -> Void

    init(initialMinutes: Int, onConfirm: @escaping (Int) -> Void) {
        self._minutes = State(initialValue: max(1, min(180, initialMinutes)))
        self.onConfirm = onConfirm
    }

    private var estimatedStopTimeText: String {
        let targetDate = Date().addingTimeInterval(TimeInterval(minutes * 60))
        return targetDate.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Picker("定时分钟数", selection: $minutes) {
                    ForEach(1...180, id: \.self) { value in
                        Text("\(value) 分钟").tag(value)
                    }
                }
                .pickerStyle(.wheel)
                .frame(height: 150)

                HStack(spacing: 10) {
                    stepButton(delta: -5, label: "-5")
                    stepButton(delta: -1, label: "-1")
                    stepButton(delta: 1, label: "+1")
                    stepButton(delta: 5, label: "+5")
                }

                Text("预计将于 \(estimatedStopTimeText) 自动淡出暂停（最后 15 秒平滑衰减）")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)

                Button {
                    onConfirm(minutes)
                    dismiss()
                } label: {
                    Text("启动 \(minutes) 分钟定时关闭")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
            }
            .padding()
            .navigationTitle("自定义定时关闭")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func stepButton(delta: Int, label: String) -> some View {
        Button(label) {
            minutes = max(1, min(180, minutes + delta))
        }
        .buttonStyle(.bordered)
        .font(.subheadline.monospacedDigit())
    }
}

private struct PlayerVolumeBarView: View {
    @StateObject private var volumeController = SystemVolumeController()

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.60))

            FlatCapsuleSlider(
                progress: Double(volumeController.volume),
                isEnabled: true,
                onEditingChanged: { editing in
                    volumeController.isUserDragging = editing
                },
                onValueChanged: { ratio in
                    volumeController.setSystemVolume(Float(ratio))
                }
            )

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.60))
        }
        .overlay {
            HiddenMPVolumeView(controller: volumeController)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .opacity(0.001)
        }
    }
}

private struct SleepCountdownView: View {
    @ObservedObject var sleepTimer: SleepTimerManager

    var body: some View {
        if sleepTimer.isActive {
            HStack(spacing: 4) {
                Image(systemName: "moon.fill")
                    .font(.system(size: 10))
                Text(sleepTimer.formattedRemaining ?? "本曲后")
                    .monospacedDigit()
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.55))
        }
    }
}

private struct SleepFadeNotice: View {
    @ObservedObject var sleepTimer: SleepTimerManager
    let audioEngine: StreamAudioEngine
    @State private var percentage = 100

    var body: some View {
        if sleepTimer.isFadingOut {
            Text("定时淡出中（音量 \(percentage)%），暂停后自动恢复")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.75))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onReceive(audioEngine.snapshotPublisher.map { Int($0.volume * 100) }.removeDuplicates()) {
                    percentage = $0
                }
        }
    }
}

private struct SleepOptionsMenu: View {
    @ObservedObject var sleepTimer: SleepTimerManager
    @Binding var customMinutesDraft: Int
    @Binding var isShowingCustomTimerSheet: Bool

    var body: some View {
        Menu {
            Button {
                sleepTimer.cancel()
            } label: {
                if sleepTimer.activeOption == .off {
                    Label("关闭定时", systemImage: "checkmark")
                } else {
                    Text("关闭定时")
                }
            }

            ForEach(SleepTimerOption.presets) { option in
                Button {
                    sleepTimer.start(option: option)
                } label: {
                    if sleepTimer.activeOption == option {
                        Label(option.displayTitle, systemImage: "checkmark")
                    } else {
                        Text(option.displayTitle)
                    }
                }
            }

            Divider()

            Button {
                if case let .custom(mins) = sleepTimer.activeOption {
                    customMinutesDraft = mins
                }
                isShowingCustomTimerSheet = true
            } label: {
                Label("自定义时长...", systemImage: "slider.horizontal.3")
            }
        } label: {
            Label("定时关闭", systemImage: "moon.zzz")
        }
    }
}
