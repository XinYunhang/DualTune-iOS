import SwiftUI

/// Persistent compact playback bar displayed above the tab bar across primary tabs.
struct MiniPlayerBarView: View {
    @ObservedObject var audioEngine: StreamAudioEngine
    @ObservedObject var sleepTimer: SleepTimerManager
    let onTap: () -> Void

    private var snapshot: PlaybackSnapshot {
        audioEngine.snapshot
    }

    private var isTrialStream: Bool {
        snapshot.currentStream?.isTrial == true || snapshot.currentTrack?.isTrial == true
    }

    private var activeQuality: AudioQuality? {
        snapshot.currentStream?.quality ?? snapshot.currentTrack?.availableQuality
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 10) {
                    Image(systemName: snapshot.isPlaying ? "waveform" : "music.note")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(snapshot.currentTrack == nil ? Color.secondary : Color.accentColor)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(snapshot.currentTrack?.title ?? "未在播放")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)

                            if let track = snapshot.currentTrack {
                                Text(track.platform.shortTag)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(platformColor(track.platform).opacity(0.15))
                                    .foregroundStyle(platformColor(track.platform))
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }

                            if let quality = activeQuality, snapshot.currentTrack != nil {
                                Text(quality.displayLabel)
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.14))
                                    .foregroundStyle(.secondary)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }

                            if isTrialStream {
                                Text("试听")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.2))
                                    .foregroundStyle(.orange)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
                        }

                        HStack(spacing: 6) {
                            Text(subtitleText)
                                .font(.caption)
                                .foregroundStyle(subtitleColor)
                                .lineLimit(1)

                            if sleepTimer.isActive {
                                Text("· \(sleepTimer.formattedRemaining ?? sleepTimer.activeOption.displayTitle)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.indigo)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 14) {
                if snapshot.status.isBusyLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        audioEngine.togglePlayPause()
                    } label: {
                        Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .frame(width: 28, height: 28)
                    }
                    .disabled(snapshot.currentTrack == nil && snapshot.queue.isEmpty)
                }

                Button {
                    audioEngine.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.body)
                        .frame(width: 28, height: 28)
                }
                .disabled(snapshot.queue.isEmpty)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private var subtitleText: String {
        switch snapshot.status {
        case let .failed(_, error):
            return "\(error.shortCode): \(error.localizedDescription)"
        case .resolvingStream:
            return "正在解析音频直链..."
        case .loading, .buffering:
            return "正在缓冲音频流..."
        default:
            return snapshot.currentTrack?.artistDisplay ?? "点击歌曲或「播放测试流」开始"
        }
    }

    private var subtitleColor: Color {
        if case .failed = snapshot.status {
            return .red
        }
        return .secondary
    }

    private func platformColor(_ platform: MusicPlatform) -> Color {
        switch platform {
        case .netease:
            return .red
        case .qq:
            return .green
        }
    }
}
