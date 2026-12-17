import SwiftUI

private enum PlayerDisplayMode: Equatable, Sendable {
    case nowPlaying
    case lyrics
    case queue
}

private struct ParsedLRCLine: Identifiable, Hashable, Sendable {
    let id: Int
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
}

/// 1:1 Apple Music-inspired full-screen player presented via `.fullScreenCover`,
/// featuring vertical pull-to-dismiss, tight-radius album artwork, `···` quality/timer menu,
/// thumbless flat seek & system volume bars, live AirPlay route label, KaraokeText lyrics,
/// and integrated queue drawer.
struct FullScreenPlayerView: View {
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine
    @ObservedObject var sleepTimer: SleepTimerManager
    @Environment(\.dismiss) private var dismiss

    @StateObject private var volumeController = SystemVolumeController()

    @State private var displayMode: PlayerDisplayMode = .nowPlaying
    @State private var isDraggingSlider = false
    @State private var dragPreviewTime: TimeInterval = 0
    @State private var pendingSeekLockUntil: Date? = nil
    @State private var lockedTargetTime: TimeInterval = 0

    @State private var isShowingCustomTimerSheet = false
    @State private var isShowingDiagnosticsSheet = false
    @State private var customMinutesDraft: Int = 25
    @State private var isPreviewingKaraokeDemo = false

    @State private var dismissDragOffsetY: CGFloat = 0
    @State private var transportHapticTrigger: Int = 0
    @State private var modeHapticTrigger: Int = 0
    @State private var favoriteHapticTrigger: Int = 0

    private var snapshot: PlaybackSnapshot {
        audioEngine.snapshot
    }

    private var displayedTime: TimeInterval {
        if isDraggingSlider {
            return dragPreviewTime
        }
        if let lockUntil = pendingSeekLockUntil, Date() < lockUntil {
            return lockedTargetTime
        }
        return snapshot.currentTime
    }

    private var totalDuration: TimeInterval {
        max(1, snapshot.duration > 0 ? snapshot.duration : (snapshot.currentTrack?.duration ?? 1))
    }

    private var progressFraction: Double {
        guard totalDuration > 0 else { return 0 }
        return min(max(0, displayedTime / totalDuration), 1)
    }

    private var isTrialStream: Bool {
        snapshot.currentStream?.isTrial == true || snapshot.currentTrack?.isTrial == true
    }

    private var parsedLyrics: [ParsedLRCLine] {
        Self.parseLRC(snapshot.currentTrack?.lyrics?.originalLRC, totalDuration: totalDuration)
    }

    var body: some View {
        ZStack {
            FluidArtworkBackgroundView(artworkURL: snapshot.currentTrack?.coverURL)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topHandleBar
                    .gesture(pullToDismissGesture)

                Group {
                    switch displayMode {
                    case .nowPlaying:
                        nowPlayingStage
                            .gesture(pullToDismissGesture)
                    case .lyrics:
                        lyricsStage
                    case .queue:
                        queueStage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                bottomModeBar
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 14)
        }
        .background(HiddenMPVolumeView(controller: volumeController))
        .preferredColorScheme(.dark)
        .clipShape(RoundedRectangle(cornerRadius: min(dismissDragOffsetY / 4, 38), style: .continuous))
        .scaleEffect(1.0 - min(dismissDragOffsetY / 2400, 0.045))
        .offset(y: dismissDragOffsetY)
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
        DragGesture(minimumDistance: 20, coordinateSpace: .global)
            .onChanged { value in
                guard !isDraggingSlider, !volumeController.isUserDragging else { return }
                let dy = value.translation.height
                let dx = abs(value.translation.width)
                guard dy > 0, dy > dx else { return }
                dismissDragOffsetY = dy
            }
            .onEnded { value in
                guard dismissDragOffsetY > 0 else { return }
                let shouldDismiss = dismissDragOffsetY > 110 || value.predictedEndTranslation.height > 210
                if shouldDismiss {
                    withAnimation(.easeOut(duration: 0.20)) {
                        dismissDragOffsetY = 420
                    }
                    dismiss()
                } else {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                        dismissDragOffsetY = 0
                    }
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
        .padding(.top, 10)
        .padding(.bottom, 12)
        .contentShape(Rectangle())
    }

    // MARK: - Mode 1: Now Playing Stage

    private var nowPlayingStage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 6)

            ArtworkThumbnailView(
                url: snapshot.currentTrack?.coverURL,
                cornerRadius: 12,
                fallbackSymbol: "music.note",
                fallbackAccent: Color.white
            )
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 356)
            .shadow(
                color: Color.black.opacity(snapshot.isPlaying ? 0.46 : 0.24),
                radius: snapshot.isPlaying ? 28 : 14,
                x: 0,
                y: snapshot.isPlaying ? 16 : 8
            )
            .scaleEffect(snapshot.isPlaying ? 1.0 : 0.83)
            .animation(.spring(response: 0.45, dampingFraction: 0.78), value: snapshot.isPlaying)

            Spacer(minLength: 18)

            trackMetaRow
            inlineNoticeSection
                .padding(.top, 6)

            progressSection
                .padding(.top, 14)

            Spacer(minLength: 14)

            transportSection

            Spacer(minLength: 16)

            volumeSection
                .padding(.bottom, 16)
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
                .buttonStyle(.plain)
                .disabled(currentTrack == nil)
                .sensoryFeedback(.impact(weight: .light), trigger: favoriteHapticTrigger)
                .accessibilityLabel(isFav ? "取消收藏" : "收藏歌曲")

                moreOptionsMenu
            }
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

    private var progressSection: some View {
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
                        lockedTargetTime = target
                        pendingSeekLockUntil = Date().addingTimeInterval(0.45)
                        Task {
                            await coordinator.seek(to: target)
                        }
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

                if let badgeLabel = activeQualityBadgeLabel {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform")
                            .font(.system(size: 9, weight: .bold))
                        Text(badgeLabel)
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
        HStack(spacing: 44) {
            Button {
                transportHapticTrigger += 1
                audioEngine.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(snapshot.queue.isEmpty ? Color.white.opacity(0.35) : Color.white)
                    .frame(width: 48, height: 48)
            }
            .disabled(snapshot.queue.isEmpty)

            Button {
                transportHapticTrigger += 1
                audioEngine.togglePlayPause()
            } label: {
                if snapshot.status.isBusyLoading {
                    ProgressView()
                        .tint(Color.white)
                        .frame(width: 60, height: 60)
                } else {
                    Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 40, weight: .bold))
                        .foregroundStyle((snapshot.currentTrack == nil && snapshot.queue.isEmpty) ? Color.white.opacity(0.35) : Color.white)
                        .frame(width: 60, height: 60)
                }
            }
            .disabled(snapshot.currentTrack == nil && snapshot.queue.isEmpty)

            Button {
                transportHapticTrigger += 1
                audioEngine.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(snapshot.queue.isEmpty ? Color.white.opacity(0.35) : Color.white)
                    .frame(width: 48, height: 48)
            }
            .disabled(snapshot.queue.isEmpty)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .medium), trigger: transportHapticTrigger)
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

    // MARK: - Mode 2: Lyrics Stage (Vendored KaraokeText)

    private var lyricsStage: some View {
        VStack(alignment: .leading, spacing: 16) {
            compactTrackHeader

            if parsedLyrics.isEmpty {
                VStack(spacing: 18) {
                    Spacer()

                    if isPreviewingKaraokeDemo {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("逐字扫光动效预览")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.white.opacity(0.6))

                            Text("霓虹灯下听着最熟悉的旋律")
                                .font(.title2.weight(.bold))
                                .karaokeLoop(
                                    start: 0.3,
                                    end: 2.6,
                                    loop: 3.4,
                                    configuration: KaraokeConfiguration(
                                        dimColor: .white.opacity(0.38),
                                        litColor: .white,
                                        glowColor: .white
                                    )
                                )

                            Text("Music carries the moments words leave behind")
                                .font(.title3.weight(.bold))
                                .karaokeLoop(
                                    start: 0.2,
                                    end: 2.8,
                                    loop: 3.6,
                                    configuration: KaraokeConfiguration(
                                        dimColor: .white.opacity(0.35),
                                        litColor: .white,
                                        glowColor: .white
                                    )
                                )
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Image(systemName: "quote.bubble")
                            .font(.system(size: 38, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.45))

                        Text("暂无歌词")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.white)

                        Text("逐字歌词（YRC / QRC）接口将在下一阶段接入")
                            .font(.subheadline)
                            .foregroundStyle(Color.white.opacity(0.68))
                            .multilineTextAlignment(.center)
                    }

                    Button {
                        isPreviewingKaraokeDemo.toggle()
                    } label: {
                        Text(isPreviewingKaraokeDemo ? "返回歌词占位态" : "预览逐字动效")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(parsedLyrics) { line in
                                let isActive = displayedTime >= line.startTime && displayedTime < line.endTime
                                let isPast = displayedTime >= line.endTime
                                lyricLineRow(line: line, isActive: isActive, isPast: isPast)
                                    .id(line.id)
                            }
                        }
                        .padding(.vertical, 24)
                    }
                    .onChange(of: activeLyricLineID) { _, newID in
                        guard let newID else { return }
                        withAnimation(.easeInOut(duration: 0.35)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var activeLyricLineID: Int? {
        parsedLyrics.last(where: { displayedTime >= $0.startTime })?.id
    }

    @ViewBuilder
    private func lyricLineRow(line: ParsedLRCLine, isActive: Bool, isPast: Bool) -> some View {
        Button {
            Task {
                await coordinator.seek(to: line.startTime)
            }
        } label: {
            if isActive {
                Text(line.text)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.leading)
                    .karaoke(
                        time: displayedTime,
                        start: line.startTime,
                        end: line.endTime,
                        configuration: KaraokeConfiguration(
                            dimColor: .white.opacity(0.42),
                            litColor: .white,
                            glowColor: .white
                        )
                    )
            } else {
                Text(line.text)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(isPast ? Color.white.opacity(0.48) : Color.white.opacity(0.32))
                    .multilineTextAlignment(.leading)
                    .blur(radius: isPast ? 0 : 0.4)
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Mode 3: Queue Drawer Stage

    private var queueStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            compactTrackHeader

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

    private var compactTrackHeader: some View {
        HStack(spacing: 12) {
            ArtworkThumbnailView(
                url: snapshot.currentTrack?.coverURL,
                cornerRadius: 10,
                fallbackSymbol: "music.note",
                fallbackAccent: Color.white
            )
            .frame(width: 48, height: 48)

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
                transportHapticTrigger += 1
                audioEngine.togglePlayPause()
            } label: {
                Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(snapshot.currentTrack == nil && snapshot.queue.isEmpty)
        }
        .padding(.top, 4)
    }

    // MARK: - Borderless Bottom 3-Icon Bar

    private var bottomModeBar: some View {
        HStack(alignment: .top, spacing: 0) {
            modeToggleButton(
                mode: .lyrics,
                icon: displayMode == .lyrics ? "quote.bubble.fill" : "quote.bubble",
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
            withAnimation(.spring(response: 0.35, dampingFraction: 0.84)) {
                displayMode = (displayMode == mode) ? .nowPlaying : mode
            }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.70))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private static func parseLRC(_ rawLRC: String?, totalDuration: TimeInterval) -> [ParsedLRCLine] {
        guard let rawLRC, !rawLRC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        var rawEntries: [(TimeInterval, String)] = []
        for rawLine in rawLRC.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("["), let closeBracket = line.firstIndex(of: "]") else {
                continue
            }
            let tag = String(line[line.index(after: line.startIndex)..<closeBracket])
            let text = String(line[line.index(after: closeBracket)...]).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, let time = parseTimestamp(tag) else {
                continue
            }
            rawEntries.append((time, text))
        }

        rawEntries.sort { $0.0 < $1.0 }
        return rawEntries.enumerated().map { index, entry in
            let nextTime = (index + 1 < rawEntries.count)
                ? max(entry.0 + 0.5, rawEntries[index + 1].0)
                : max(entry.0 + 3.0, totalDuration)
            return ParsedLRCLine(id: index, startTime: entry.0, endTime: nextTime, text: entry.1)
        }
    }

    private static func parseTimestamp(_ tag: String) -> TimeInterval? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2,
              let minutes = Double(parts[0]),
              let seconds = Double(parts[1]) else {
            return nil
        }
        return minutes * 60 + seconds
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
