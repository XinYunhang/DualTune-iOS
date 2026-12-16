import SwiftUI

/// Tab 2: Mixed-platform playback queue management view.
struct PlayQueueView: View {
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine
    @ObservedObject var sleepTimer: SleepTimerManager

    private var snapshot: PlaybackSnapshot {
        audioEngine.snapshot
    }

    var body: some View {
        NavigationStack {
            Group {
                if snapshot.queue.isEmpty {
                    ContentUnavailableView(
                        "播放队列为空",
                        systemImage: "list.bullet",
                        description: Text("在「搜索」页点击歌曲或加号按钮即可加入当前混排队列。")
                    )
                } else {
                    List {
                        ForEach(Array(snapshot.queue.enumerated()), id: \.offset) { index, track in
                            queueRow(track: track, index: index)
                        }
                        .onDelete { offsets in
                            for index in offsets.sorted(by: >) {
                                audioEngine.removeFromQueue(at: index)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("播放队列（\(snapshot.queue.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", role: .destructive) {
                        audioEngine.clearQueue()
                    }
                    .disabled(snapshot.queue.isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) {
                MiniPlayerBarView(
                    audioEngine: audioEngine,
                    sleepTimer: sleepTimer
                ) {
                    coordinator.isPresentingPlayerSheet = true
                }
            }
        }
    }

    private func queueRow(track: Track, index: Int) -> some View {
        let isCurrent = snapshot.currentIndex == index
        return Button {
            audioEngine.play(tracks: snapshot.queue, startIndex: index)
        } label: {
            HStack(spacing: 10) {
                Group {
                    if isCurrent {
                        Image(systemName: snapshot.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text("\(index + 1)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 24, alignment: .center)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(track.title)
                            .font(.body.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                            .lineLimit(1)

                        Text(track.platform.shortTag)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(track.platform == .netease ? Color.red.opacity(0.14) : Color.green.opacity(0.14))
                            .foregroundStyle(track.platform == .netease ? .red : .green)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }

                    Text("\(track.artistDisplay) · \(track.formattedDuration)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
