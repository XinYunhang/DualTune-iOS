import SwiftUI

/// Displays tracks inside a selected NetEase or QQ playlist with one-tap Play All and single-track controls.
struct PlaylistDetailView: View {
    let playlist: Playlist
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine
    @ObservedObject var sleepTimer: SleepTimerManager

    @State private var tracks: [Track] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading && tracks.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在加载歌单曲目...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, tracks.isEmpty {
                ContentUnavailableView(
                    "加载失败",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else {
                List {
                    Section {
                        headerCard
                    }
                    .listRowSeparator(.hidden)

                    Section {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            trackRow(track: track, index: index)
                        }
                    } header: {
                        Text("歌曲列表（\(tracks.count)）")
                    }
                }
                .listStyle(.plain)
                .refreshable {
                    await loadTracks()
                }
            }
        }
        .navigationTitle(playlist.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("播放全部") {
                    coordinator.playPlaylistTracks(tracks, startIndex: 0)
                }
                .disabled(tracks.isEmpty)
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
        .task {
            await loadTracks()
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                AsyncImage(url: playlist.coverURL) { phase in
                    switch phase {
                    case let .success(image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        ZStack {
                            Color(.secondarySystemBackground)
                            Image(systemName: playlist.isLikedPlaylist ? "heart.fill" : "music.note.list")
                                .foregroundStyle(playlist.isLikedPlaylist ? Color.red : Color.secondary)
                        }
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 4) {
                    Text(playlist.title)
                        .font(.headline)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Text(playlist.platform.displayName)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(playlist.platform == .netease ? Color.red.opacity(0.14) : Color.green.opacity(0.14))
                            .foregroundStyle(playlist.platform == .netease ? Color.red : Color.green)
                            .clipShape(Capsule())

                        if !playlist.creatorName.isEmpty {
                            Text(playlist.creatorName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Text("共 \(tracks.isEmpty ? playlist.trackCount : tracks.count) 首")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                coordinator.playPlaylistTracks(tracks, startIndex: 0)
            } label: {
                Label("播放全部（\(tracks.count) 首）", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(tracks.isEmpty)
        }
        .padding(.vertical, 4)
    }

    private func trackRow(track: Track, index: Int) -> some View {
        let isCurrent = audioEngine.snapshot.currentTrack?.id == track.id
        return HStack(spacing: 10) {
            Button {
                coordinator.playPlaylistTracks(tracks, startIndex: index)
            } label: {
                HStack(spacing: 10) {
                    Text("\(index + 1)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                        .frame(width: 26, alignment: .center)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(track.title)
                                .font(.body.weight(isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                                .lineLimit(1)

                            if track.requiresVIP {
                                Text("VIP")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.yellow.opacity(0.22))
                                    .foregroundStyle(Color.orange)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                            }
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

            Button {
                coordinator.enqueueTrack(track)
            } label: {
                Image(systemName: "plus.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("加入队列")
        }
        .padding(.vertical, 2)
    }

    private func loadTracks() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            tracks = try await coordinator.fetchTracks(for: playlist)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
