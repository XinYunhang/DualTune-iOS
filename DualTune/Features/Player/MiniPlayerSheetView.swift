import SwiftUI

/// Minimal playback control sheet with interactive seek bar, stream diagnostics, and sleep timer presets.
struct MiniPlayerSheetView: View {
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine
    @ObservedObject var sleepTimer: SleepTimerManager
    @Environment(\.dismiss) private var dismiss

    @State private var isDraggingSlider = false
    @State private var dragPreviewTime: TimeInterval = 0
    @State private var pendingSeekLockUntil: Date? = nil
    @State private var lockedTargetTime: TimeInterval = 0
    @State private var isShowingCustomTimerSheet = false
    @State private var customMinutesDraft: Int = 25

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

    private var isTrialStream: Bool {
        snapshot.currentStream?.isTrial == true || snapshot.currentTrack?.isTrial == true
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    trackHeaderSection
                    trialOrErrorBannerSection
                    progressSection
                    transportSection
                    Divider()
                    audioQualitySection
                    Divider()
                    sleepTimerSection
                    if let stream = snapshot.currentStream {
                        Divider()
                        streamDiagnosticsSection(stream)
                    }
                }
                .padding()
            }
            .navigationTitle("正在播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $isShowingCustomTimerSheet) {
                CustomSleepTimerSheet(initialMinutes: customMinutesDraft) { selectedMinutes in
                    customMinutesDraft = selectedMinutes
                    sleepTimer.start(option: .custom(minutes: selectedMinutes))
                }
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
        }
    }

    // MARK: - Sections

    private var trackHeaderSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let track = snapshot.currentTrack {
                    Text(track.platform.displayName)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(track.platform == .netease ? Color.red.opacity(0.15) : Color.green.opacity(0.15))
                        .foregroundStyle(track.platform == .netease ? .red : .green)
                        .clipShape(Capsule())
                }

                if let stream = snapshot.currentStream {
                    Text(stream.quality.displayLabel)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.15))
                        .clipShape(Capsule())
                }

                Text(snapshot.status.statusLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(snapshot.currentTrack?.title ?? "未选择歌曲")
                .font(.title3.bold())
                .lineLimit(2)

            Text(snapshot.currentTrack?.artistDisplay ?? "-")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if let album = snapshot.currentTrack?.album, !album.isEmpty {
                Text("专辑：\(album)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var trialOrErrorBannerSection: some View {
        if isTrialStream {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("当前返回的是 30 秒试听流。如需完整曲目，请检查对应平台 VIP 登录态或重新导入 Cookie。")
                    .font(.caption)
                    .foregroundStyle(.primary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.14))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }

        if case let .failed(_, error) = snapshot.status {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(error.shortCode) · \(error.localizedDescription)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                if let suggestion = error.recoverySuggestion {
                    Text(suggestion)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private var progressSection: some View {
        VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: { min(displayedTime, totalDuration) },
                    set: { newValue in
                        // Only update local preview while dragging; never call `seek()` per frame.
                        dragPreviewTime = newValue
                    }
                ),
                in: 0...totalDuration,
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
                }
            )
            .disabled(snapshot.currentTrack == nil)

            HStack {
                Text(formatTime(displayedTime))
                Spacer()
                if snapshot.bufferedTime > 0 {
                    Text("缓冲 \(formatTime(snapshot.bufferedTime))")
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Text(formatTime(snapshot.duration > 0 ? snapshot.duration : (snapshot.currentTrack?.duration ?? 0)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var transportSection: some View {
        HStack(spacing: 24) {
            Button {
                let modes = PlaybackQueueMode.allCases
                if let idx = modes.firstIndex(of: snapshot.queueMode) {
                    let nextMode = modes[(idx + 1) % modes.count]
                    audioEngine.setQueueMode(nextMode)
                }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: queueModeIcon(snapshot.queueMode))
                        .font(.body)
                    Text(snapshot.queueMode.displayName)
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                audioEngine.previous()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.title2)
            }
            .disabled(snapshot.queue.isEmpty)

            Button {
                audioEngine.togglePlayPause()
            } label: {
                if snapshot.status.isBusyLoading {
                    ProgressView()
                        .frame(width: 48, height: 48)
                } else {
                    Image(systemName: snapshot.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 48))
                }
            }
            .disabled(snapshot.currentTrack == nil && snapshot.queue.isEmpty)

            Button {
                audioEngine.next()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.title2)
            }
            .disabled(snapshot.queue.isEmpty)

            Spacer()

            Text("队列 \(snapshot.queue.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    private var audioQualitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("音质偏好", systemImage: "hifispeaker")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(coordinator.preferredQuality.displayTitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
            }

            Picker("音质偏好", selection: $coordinator.preferredQuality) {
                ForEach(PreferredAudioQuality.allCases) { quality in
                    Text(quality.shortLabel).tag(quality)
                }
            }
            .pickerStyle(.segmented)

            Text("\(coordinator.preferredQuality.detailDescription)（切换后将于下次点播/切歌生效）")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var sleepTimerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("定时关闭（末 15 秒平滑淡出）", systemImage: "moon.zzz")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if sleepTimer.isActive {
                    Text(sleepTimer.formattedRemaining ?? sleepTimer.activeOption.displayTitle)
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.indigo)
                }
            }

            if sleepTimer.isFadingOut {
                Text("正在执行最后 15 秒对数音量淡出（当前音量 \(Int(snapshot.volume * 100))%），暂停后将自动恢复正常音量。")
                    .font(.caption)
                    .foregroundStyle(.indigo)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                timerOptionButton(.off)
                ForEach(SleepTimerOption.presets) { option in
                    timerOptionButton(option)
                }
                customTimerButton
            }
        }
    }

    private var customTimerButton: some View {
        let isCustomActive: Bool = {
            if case .custom = sleepTimer.activeOption { return true }
            return false
        }()
        let title: String = {
            if case let .custom(mins) = sleepTimer.activeOption {
                return "自定义 \(mins) 分"
            }
            return "自定义"
        }()

        return Button {
            if case let .custom(mins) = sleepTimer.activeOption {
                customMinutesDraft = mins
            }
            isShowingCustomTimerSheet = true
        } label: {
            Text(title)
                .font(.caption.weight(isCustomActive ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(isCustomActive ? Color.indigo.opacity(0.2) : Color.secondary.opacity(0.12))
                .foregroundStyle(isCustomActive ? Color.indigo : Color.primary)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func timerOptionButton(_ option: SleepTimerOption) -> some View {
        let isSelected = sleepTimer.activeOption == option
        return Button {
            if option == .off {
                sleepTimer.cancel()
            } else {
                sleepTimer.start(option: option)
            }
        } label: {
            Text(option.displayTitle)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(isSelected ? Color.indigo.opacity(0.2) : Color.secondary.opacity(0.12))
                .foregroundStyle(isSelected ? Color.indigo : Color.primary)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func streamDiagnosticsSection(_ stream: PlayableStream) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("直链诊断信息")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Group {
                Text("CDN 域名：\(stream.hostForLogging)")
                Text("音质：\(stream.quality.displayLabel) · 码率：\(stream.bitrateKbps.map { "\($0) kbps" } ?? "-") · 格式：\(stream.fileExtension ?? "-")")
                Text("透传请求头：\(stream.requestHeaders.keys.sorted().joined(separator: ", "))")
            }
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
        }
    }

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
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%02d:%02d", total / 60, total % 60)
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
                    .foregroundStyle(.secondary)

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
