import SwiftUI

/// Clean Apple Music-style playlist detail page with prominent rounded artwork,
/// capsule Play All / Shuffle actions, and borderless track rows.
struct PlaylistDetailView: View {
    let playlist: Playlist
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine

    @State private var tracks: [Track] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var playHapticTrigger: Int = 0

    var body: some View {
        Group {
            if isLoading && tracks.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在加载歌单曲目...")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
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
                    .listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 16, trailing: 20))

                    Section {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            trackRow(track: track, index: index)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        }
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
        .toolbar(.visible, for: .navigationBar)
        .task {
            await loadTracks()
        }
    }

    private var headerCard: some View {
        VStack(spacing: 14) {
            ArtworkThumbnailView(
                url: playlist.coverURL,
                cornerRadius: 18,
                fallbackSymbol: playlist.isLikedPlaylist ? "heart.fill" : "music.note.list",
                fallbackAccent: playlist.isLikedPlaylist ? Color.pink : Color.secondary
            )
            .frame(width: 220, height: 220)
            .shadow(color: Color.black.opacity(0.16), radius: 18, x: 0, y: 10)

            VStack(spacing: 5) {
                Text(playlist.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Color.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    Text(playlist.platform.displayName)
                    if !playlist.creatorName.isEmpty {
                        Text("·")
                        Text(playlist.creatorName)
                    }
                    Text("·")
                    Text("共 \(tracks.isEmpty ? playlist.trackCount : tracks.count) 首")
                }
                .font(.caption)
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
            }

            HStack(spacing: 12) {
                Button {
                    playHapticTrigger += 1
                    coordinator.playPlaylistTracks(tracks, startIndex: 0)
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.accentColor)
                        .foregroundStyle(Color.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(tracks.isEmpty)

                Button {
                    playHapticTrigger += 1
                    audioEngine.setQueueMode(.shuffle)
                    let start = tracks.isEmpty ? 0 : Int.random(in: 0..<tracks.count)
                    coordinator.playPlaylistTracks(tracks, startIndex: start)
                } label: {
                    Label("随机播放", systemImage: "shuffle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .glassEffect(.regular.interactive(), in: Capsule())
                        .foregroundStyle(Color.primary)
                }
                .buttonStyle(.plain)
                .disabled(tracks.isEmpty)
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: playHapticTrigger)
        }
        .frame(maxWidth: .infinity)
    }

    private func trackRow(track: Track, index: Int) -> some View {
        let isCurrent = audioEngine.snapshot.currentTrack?.id == track.id
        return HStack(spacing: 12) {
            Button {
                coordinator.playPlaylistTracks(tracks, startIndex: index)
            } label: {
                HStack(spacing: 12) {
                    ArtworkThumbnailView(
                        url: track.coverURL,
                        cornerRadius: 8,
                        fallbackSymbol: "music.note"
                    )
                    .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(.body.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                            .lineLimit(1)

                        Text("\(track.artistDisplay) · \(track.formattedDuration)")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    coordinator.playNextTrack(track)
                } label: {
                    Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
                }

                Button {
                    coordinator.enqueueTrack(track)
                } label: {
                    Label("加入队列", systemImage: "text.append")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body)
                    .foregroundStyle(Color.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多操作")
        }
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
