import SwiftUI

private enum PlayerDisplayMode: Equatable, Sendable {
    case nowPlaying
    case lyrics
    case queue
}

/// 1:1 Apple Music-inspired full-screen player overlay hosted in `RootTabView`'s top `ZStack`.
/// Isolates high-frequency time updates into `PlayerProgressDeckView`, freezes background/lyric
/// loops during drags and mode switches, and gives `AppleMusicLyricsView` full-bleed horizontal width.
struct FullScreenPlayerView: View {
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine
    @ObservedObject var sleepTimer: SleepTimerManager
    let onDismiss: () -> Void

    @StateObject private var volumeController = SystemVolumeController()

    @State private var displayMode: PlayerDisplayMode = .nowPlaying
    @State private var showLyricsContent: Bool = false
    @State private var lyricsOpacity: Double = 0
    @State private var dismissDragOffsetY: CGFloat = 0
    @State private var isDraggingProgress: Bool = false
    @State private var isModeTransitioning: Bool = false
    @State private var modeTransitionTask: Task<Void, Never>?

    @State private var isShowingCustomTimerSheet = false
    @State private var isShowingDiagnosticsSheet = false
    @State private var customMinutesDraft: Int = 25

    @State private var prevBounceTrigger: Int = 0
    @State private var nextBounceTrigger: Int = 0
    @State private var favoriteHapticTrigger: Int = 0
    @State private var translationHapticTrigger: Int = 0
    @State private var modeHapticTrigger: Int = 0

    private var snapshot: PlaybackSnapshot {
        audioEngine.snapshot
    }

    private var isDraggingDown: Bool {
        dismissDragOffsetY > 0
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
            FluidArtworkBackgroundView(
                artworkURL: snapshot.currentTrack?.coverURL,
                isPaused: isDraggingDown || isModeTransitioning
            )
            .ignoresSafeArea(.all)

            VStack(spacing: 0) {
                topHandleBar
                    .padding(.horizontal, 24)
                    .gesture(pullToDismissGesture)

                upperInteractiveStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if displayMode == .lyrics && activeLyricsHasTranslation && showLyricsContent {
                    floatingTranslationBar
                        .padding(.horizontal, 24)
                        .opacity(lyricsOpacity)
                        .transition(.opacity.combined(with: .scale(scale: 0.90)))
                }

                if displayMode != .queue {
                    persistentControlDeck
                        .padding(.horizontal, 24)
                        .transition(.opacity)
                }

                bottomModeBar
                    .padding(.horizontal, 24)
            }
            .padding(.bottom, 12)
        }
        .overlay {
            HiddenMPVolumeView(controller: volumeController)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .opacity(0.001)
        }
        .preferredColorScheme(.dark)
        .offset(y: dismissDragOffsetY)
        .task(id: snapshot.currentTrack?.id) {
            coordinator.loadLyricsIfNeeded(for: snapshot.currentTrack)
        }
        .onDisappear {
            modeTransitionTask?.cancel()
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

    // MARK: - Pull-to-Dismiss Gesture

    private var pullToDismissGesture: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .global)
            .onChanged { value in
                guard !isDraggingProgress, !volumeController.isUserDragging else { return }
                let dy = value.translation.height
                let dx = abs(value.translation.width)
                guard dy > 0, dy > dx else { return }
                dismissDragOffsetY = dy
            }
            .onEnded { value in
                guard dismissDragOffsetY > 0 else { return }
                let shouldDismiss = dismissDragOffsetY > 110 || value.predictedEndTranslation.height > 210
                if shouldDismiss {
                    onDismiss()
                } else {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                        dismissDragOffsetY = 0
                    }
                }
            }
    }

    // MARK: - Mode Transition Helper (Soft Spring Cover + Staggered Lyrics Fade)

    private func switchDisplayMode(to target: PlayerDisplayMode) {
        guard displayMode != target else { return }
        modeTransitionTask?.cancel()
        isModeTransitioning = true

        if target == .lyrics {
            showLyricsContent = false
            lyricsOpacity = 0
            withAnimation(.spring(response: 0.56, dampingFraction: 0.88)) {
                displayMode = .lyrics
            }
            modeTransitionTask = Task {
                // Let the persistent artwork spring launch smoothly before mounting the scrolled lyrics stack.
                try? await Task.sleep(nanoseconds: 65_000_000)
                guard !Task.isCancelled else { return }
                showLyricsContent = true
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.28)) {
                    lyricsOpacity = 1.0
                }
                try? await Task.sleep(nanoseconds: 460_000_000)
                guard !Task.isCancelled else { return }
                isModeTransitioning = false
            }
        } else {
            withAnimation(.easeOut(duration: 0.12)) {
                lyricsOpacity = 0
            }
            withAnimation(.spring(response: 0.56, dampingFraction: 0.88)) {
                displayMode = target
            }
            modeTransitionTask = Task {
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled else { return }
                showLyricsContent = false
                try? await Task.sleep(nanoseconds: 380_000_000)
                guard !Task.isCancelled else { return }
                isModeTransitioning = false
            }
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
        .padding(.top, 8)
        .padding(.bottom, 10)
        .contentShape(Rectangle())
    }

    // MARK: - Shared Upper Stage (Single Persistent Artwork Across Now Playing <-> Lyrics)

    private var hasInlineNotice: Bool {
        if case .failed = snapshot.status { return true }
        if isTrialStream { return true }
        if sleepTimer.isFadingOut { return true }
        return false
    }

    private var upperInteractiveStage: some View {
        GeometryReader { geo in
            let horizontalPadding: CGFloat = 24
            let availableWidth = max(160, geo.size.width - horizontalPadding * 2)
            let reservedMetaHeight: CGFloat = hasInlineNotice ? 106 : 84
            let availableArtworkHeight = max(160, geo.size.height - reservedMetaHeight - 16)
            let bigArtworkSize = min(availableWidth, min(356, availableArtworkHeight))

            let isLyricsMode = (displayMode == .lyrics)
            let isQueueMode = (displayMode == .queue)

            let targetSize: CGFloat = isLyricsMode ? 50 : bigArtworkSize
            let targetCornerRadius: CGFloat = isLyricsMode ? 8 : 12
            let targetCenterX: CGFloat = isLyricsMode ? (horizontalPadding + 25) : (geo.size.width * 0.5)
            let bigStageHeight = max(bigArtworkSize, geo.size.height - reservedMetaHeight)
            let targetCenterY: CGFloat = isLyricsMode ? 25 : (bigStageHeight * 0.5)
            let targetScale: CGFloat = isLyricsMode ? 1.0 : (snapshot.isPlaying ? 1.0 : 0.83)

            ZStack(alignment: .topLeading) {
                if displayMode == .nowPlaying {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        trackMetaRow
                        inlineNoticeSection
                            .padding(.top, 6)
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.bottom, 12)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .gesture(pullToDismissGesture)
                    .transition(.opacity)
                } else if displayMode == .lyrics {
                    VStack(spacing: 8) {
                        lyricsTopCompactHeader
                            .padding(.horizontal, horizontalPadding)
                            .gesture(pullToDismissGesture)

                        if showLyricsContent {
                            AppleMusicLyricsView(
                                coordinator: coordinator,
                                lyricsSync: coordinator.lyricsSync,
                                currentTrack: snapshot.currentTrack,
                                isPausedForTransition: isDraggingDown || isModeTransitioning
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .opacity(lyricsOpacity)
                        } else {
                            Spacer(minLength: 0)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                    .transition(.opacity)
                } else {
                    queueStage
                        .padding(.horizontal, horizontalPadding)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .transition(.opacity)
                }

                // Single persistent ArtworkThumbnailView stays mounted across Now Playing <-> Lyrics,
                // avoiding any matchedGeometryEffect view destruction/rebuild stutter.
                ArtworkThumbnailView(
                    url: snapshot.currentTrack?.coverURL,
                    cornerRadius: targetCornerRadius,
                    fallbackSymbol: "music.note",
                    fallbackAccent: Color.white
                )
                .frame(width: targetSize, height: targetSize)
                .shadow(
                    color: Color.black.opacity(isLyricsMode ? 0.28 : (snapshot.isPlaying ? 0.44 : 0.22)),
                    radius: isLyricsMode ? 8 : (snapshot.isPlaying ? 26 : 12),
                    x: 0,
                    y: isLyricsMode ? 4 : (snapshot.isPlaying ? 15 : 7)
                )
                .scaleEffect(targetScale)
                .position(x: targetCenterX, y: targetCenterY)
                .opacity(isQueueMode ? 0 : 1)
                .allowsHitTesting(false)
                .animation(.spring(response: 0.56, dampingFraction: 0.88), value: displayMode)
                .animation(.spring(response: 0.45, dampingFraction: 0.78), value: snapshot.isPlaying)
            }
        }
    }

    private var trackMetaRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(snapshot.currentTrack?.title ?? "未在播放")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)

                Text(snapshot.currentTrack?.artistDisplay ?? "选择歌曲开始播放")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.65))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            rightActionButtons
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
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Circle())
            }
            .buttonStyle(SpringControlPressStyle())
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
        } else if sleepTimer.isFadingOut {
            Text("定时淡出中（音量 \(Int(snapshot.volume * 100))%），暂停后自动恢复")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.75))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Mode 2: Lyrics Compact Header (50x50 Slot Owned by Persistent Artwork)

    private var lyricsTopCompactHeader: some View {
        HStack(spacing: 12) {
            Button {
                PlayerHaptics.shared.triggerControlFeedback()
                switchDisplayMode(to: .nowPlaying)
            } label: {
                HStack(spacing: 12) {
                    Color.clear
                        .frame(width: 50, height: 50)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(snapshot.currentTrack?.title ?? "未在播放")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color.white)
                            .lineLimit(1)

                        Text(snapshot.currentTrack?.artistDisplay ?? "-")
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.65))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SpringControlPressStyle())
            .accessibilityLabel("返回专辑封面")

            rightActionButtons
        }
        .padding(.bottom, 4)
    }

    private var floatingTranslationBar: some View {
        HStack {
            Button {
                translationHapticTrigger += 1
                withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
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
            .buttonStyle(SpringControlPressStyle())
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
                onScrubbingChanged: { dragging in
                    isDraggingProgress = dragging
                },
                onSeekCommitted: { target in
                    audioEngine.seek(to: target)
                }
            )

            transportSection
                .padding(.top, 16)

            volumeSection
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

    private var transportSection: some View {
        HStack(spacing: 40) {
            Button {
                PlayerHaptics.shared.triggerSeekFeedback()
                prevBounceTrigger += 1
                audioEngine.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(snapshot.queue.isEmpty ? Color.white.opacity(0.35) : Color.white)
                    .symbolEffect(.bounce, value: prevBounceTrigger)
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(SpringControlPressStyle(showsPressHalo: true))
            .disabled(snapshot.queue.isEmpty)

            Button {
                PlayerHaptics.shared.triggerSeekFeedback()
                withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                    audioEngine.togglePlayPause()
                }
            } label: {
                if isInitialTrackLoading {
                    ProgressView()
                        .tint(Color.white)
                        .frame(width: 64, height: 64)
                } else {
                    Image(systemName: showsPauseSymbol ? "pause.fill" : "play.fill")
                        .font(.system(size: 40, weight: .bold))
                        .foregroundStyle((snapshot.currentTrack == nil && snapshot.queue.isEmpty) ? Color.white.opacity(0.35) : Color.white)
                        .contentTransition(.symbolEffect(.replace.offUp.byLayer))
                        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: showsPauseSymbol)
                        .frame(width: 64, height: 64)
                }
            }
            .buttonStyle(SpringControlPressStyle(showsPressHalo: true))
            .disabled(snapshot.currentTrack == nil && snapshot.queue.isEmpty)

            Button {
                PlayerHaptics.shared.triggerSeekFeedback()
                nextBounceTrigger += 1
                audioEngine.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(snapshot.queue.isEmpty ? Color.white.opacity(0.35) : Color.white)
                    .symbolEffect(.bounce, value: nextBounceTrigger)
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(SpringControlPressStyle(showsPressHalo: true))
            .disabled(snapshot.queue.isEmpty)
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

    private var volumeSection: some View {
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
    }

    // MARK: - Mode 3: Queue Drawer Stage

    private var queueStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            queueCompactHeader
                .gesture(pullToDismissGesture)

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
                    .buttonStyle(SpringControlPressStyle())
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
                    .buttonStyle(SpringControlPressStyle())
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
                PlayerHaptics.shared.triggerSeekFeedback()
                audioEngine.togglePlayPause()
            } label: {
                Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .contentTransition(.symbolEffect(.replace.offUp.byLayer))
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Circle())
            }
            .buttonStyle(SpringControlPressStyle())
            .disabled(snapshot.currentTrack == nil && snapshot.queue.isEmpty)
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
            PlayerHaptics.shared.triggerControlFeedback()
            modeHapticTrigger += 1
            let next: PlayerDisplayMode = (displayMode == mode) ? .nowPlaying : mode
            switchDisplayMode(to: next)
        } label: {
            ZStack {
                if isActive {
                    Circle()
                        .fill(Color.white.opacity(0.22))
                        .frame(width: 36, height: 36)
                }
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.72))
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SpringControlPressStyle())
        .sensoryFeedback(.impact(weight: .light), trigger: modeHapticTrigger)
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
    let onScrubbingChanged: (Bool) -> Void
    let onSeekCommitted: (TimeInterval) -> Void

    @State private var isDraggingSlider = false
    @State private var dragPreviewTime: TimeInterval = 0
    @State private var pendingSeekLockUntil: Date? = nil
    @State private var lockedTargetTime: TimeInterval = 0

    private var displayedTime: TimeInterval {
        if isDraggingSlider {
            return dragPreviewTime
        }
        if let lockUntil = pendingSeekLockUntil, Date() < lockUntil {
            return lockedTargetTime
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
                    onScrubbingChanged(editing)
                    if editing {
                        if !isDraggingSlider {
                            dragPreviewTime = displayedTime
                            isDraggingSlider = true
                        }
                    } else if isDraggingSlider {
                        isDraggingSlider = false
                        let target = min(max(0, dragPreviewTime), totalDuration)
                        lockedTargetTime = target
                        pendingSeekLockUntil = Date().addingTimeInterval(0.45)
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

private struct SpringControlPressStyle: ButtonStyle {
    var showsPressHalo: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if showsPressHalo {
                    Circle()
                        .fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0))
                        .scaleEffect(configuration.isPressed ? 1.0 : 0.72)
                }
            }
            .scaleEffect(configuration.isPressed ? (showsPressHalo ? 0.84 : 0.88) : 1.0)
            .animation(.spring(response: 0.28, dampingFraction: 0.72), value: configuration.isPressed)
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
                        LabeledContent("CDN 域名", value: stream.hostForLogging)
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
