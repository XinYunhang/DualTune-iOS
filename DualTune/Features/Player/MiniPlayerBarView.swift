import SwiftUI

/// Dual-state Liquid Glass mini player bar hosted inside `TabView.tabViewBottomAccessory`.
/// Automatically adapts between `.expanded` (above tab capsule) and `.inline` (merged on scroll-down).
struct MiniPlayerBarView: View {
    @ObservedObject var audioEngine: StreamAudioEngine
    let onTap: () -> Void

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @State private var playTrigger: Int = 0
    @State private var nextTrigger = 0
    @State private var openHapticTrigger: Int = 0

    private var snapshot: PlaybackSnapshot {
        audioEngine.snapshot
    }

    private var isInline: Bool {
        // Guard transient `nil` placement during system tab-bar reparenting so compact containers
        // never briefly receive full-width expanded controls.
        placement != .expanded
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

    private var isTrialStream: Bool {
        snapshot.currentStream?.isTrial == true || snapshot.currentTrack?.isTrial == true
    }

    private var hasPlayableItem: Bool {
        snapshot.currentTrack != nil || !snapshot.queue.isEmpty
    }

    var body: some View {
        HStack(spacing: isInline ? 8 : 12) {
            Button {
                openHapticTrigger += 1
                onTap()
            } label: {
                HStack(spacing: isInline ? 8 : 10) {
                    ArtworkThumbnailView(
                        url: snapshot.currentTrack?.coverURL,
                        cornerRadius: isInline ? 6 : 8,
                        fallbackSymbol: snapshot.isPlaying ? "waveform" : "music.note",
                        fallbackAccent: snapshot.currentTrack == nil ? Color.secondary : Color.accentColor
                    )
                    .frame(width: isInline ? 30 : 38, height: isInline ? 30 : 38)
                    .overlay(alignment: .bottomTrailing) {
                        if case let .failed(_, error) = snapshot.status {
                            Image(systemName: "exclamationmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .red)
                                .font(.caption)
                                .accessibilityLabel(error.localizedDescription)
                        }
                    }

                    // The system accessory already provides its own vertical insets.
                    // Reserve both baselines even in the smaller inline capsule.
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 3) {
                            Text(snapshot.currentTrack?.title ?? "未在播放")
                                .font(.system(size: isInline ? 12 : 14, weight: .bold))
                                .foregroundStyle(.primary)
                            if isTrialStream {
                                Text("试听")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.orange)
                                    .fixedSize()
                            }
                        }
                        .frame(height: isInline ? 15 : 18)
                        Text(snapshot.currentTrack?.artistDisplay ?? "选择歌曲开始播放")
                            .font(.system(size: isInline ? 10 : 12, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.72))
                            .frame(maxWidth: .infinity, minHeight: isInline ? 13 : 15, alignment: .leading)
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(snapshot.currentTrack?.title ?? "未在播放")，\(snapshot.currentTrack?.artistDisplay ?? "选择歌曲开始播放")")
            .sensoryFeedback(.impact(weight: .light), trigger: openHapticTrigger)

            HStack(spacing: isInline ? 6 : 12) {
                Button {
                    playTrigger += 1
                    audioEngine.togglePlayPause()
                } label: {
                    Image(systemName: showsPauseSymbol ? "pause.fill" : "play.fill")
                        .font(.system(size: isInline ? 16 : 18, weight: .semibold))
                        .foregroundStyle(hasPlayableItem ? Color.primary : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .opacity(isInitialTrackLoading ? 0 : 1)
                        .frame(width: 30, height: 30)
                        .overlay {
                            if isInitialTrackLoading { ProgressView().controlSize(.small) }
                        }
                        .animation(.smooth(duration: 0.18), value: isInitialTrackLoading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasPlayableItem || isInitialTrackLoading)

                // Inline collapsed mode keeps only artwork + title/artist + Play/Pause.
                if !isInline {
                    Button {
                        nextTrigger += 1
                        audioEngine.next()
                    } label: {
                        Image(systemName: "forward.fill")
                            .symbolEffect(.bounce, value: nextTrigger)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(snapshot.queue.isEmpty ? Color.secondary : Color.primary)
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(snapshot.queue.isEmpty)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            .sensoryFeedback(.impact(weight: .light), trigger: playTrigger)
            .sensoryFeedback(.impact(weight: .light), trigger: nextTrigger)
        }
        .padding(.horizontal, isInline ? 10 : 14)
        .frame(height: isInline ? 30 : 38, alignment: .center)
    }
}
