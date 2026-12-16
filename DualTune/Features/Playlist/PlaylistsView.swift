import SwiftUI

/// Tab: Dual-platform user playlists browser with source filtering and pull-to-refresh.
struct PlaylistsView: View {
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine
    @ObservedObject var sleepTimer: SleepTimerManager

    @State private var hasLoadedOnce = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                filterBar
                Divider()
                contentBody
            }
            .navigationTitle("歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await coordinator.refreshPlaylists()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(coordinator.isLoadingPlaylists)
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
                guard !hasLoadedOnce else { return }
                hasLoadedOnce = true
                await coordinator.refreshPlaylists()
            }
            .onChange(of: coordinator.playlistFilter) { _, _ in
                Task {
                    await coordinator.refreshPlaylists()
                }
            }
        }
    }

    private var filterBar: some View {
        Picker("歌单来源", selection: $coordinator.playlistFilter) {
            ForEach(SearchSourceFilter.allCases) { filter in
                Text(filter.displayName).tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var contentBody: some View {
        if coordinator.isLoadingPlaylists && coordinator.playlists.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在拉取双平台歌单...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if coordinator.playlists.isEmpty && coordinator.playlistErrors.isEmpty {
            ContentUnavailableView(
                "暂无歌单",
                systemImage: "music.note.list",
                description: Text("请先在「账号」页登录网易云音乐或 QQ 音乐，再下拉刷新获取歌单。")
            )
            .refreshable {
                await coordinator.refreshPlaylists()
            }
        } else {
            List {
                if !coordinator.playlistErrors.isEmpty {
                    Section {
                        ForEach(MusicPlatform.allCases) { platform in
                            if let error = coordinator.playlistErrors[platform] {
                                platformErrorBanner(platform: platform, error: error)
                            }
                        }
                    }
                }

                Section {
                    ForEach(coordinator.playlists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(
                                playlist: playlist,
                                coordinator: coordinator,
                                audioEngine: audioEngine,
                                sleepTimer: sleepTimer
                            )
                        } label: {
                            playlistRow(playlist)
                        }
                    }
                } header: {
                    Text("我的歌单（\(coordinator.playlists.count)）")
                }
            }
            .listStyle(.plain)
            .refreshable {
                await coordinator.refreshPlaylists()
            }
        }
    }

    private func platformErrorBanner(platform: MusicPlatform, error: PlaybackError) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(platform.shortTag) 歌单获取异常（\(error.shortCode)）")
                    .font(.caption.weight(.semibold))
                Text(error.localizedDescription)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                coordinator.dismissPlaylistError(for: platform)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.orange.opacity(0.08))
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        HStack(spacing: 12) {
            playlistCover(playlist.coverURL, isLiked: playlist.isLikedPlaylist)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if playlist.isLikedPlaylist {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    Text(playlist.title)
                        .font(.body.weight(playlist.isLikedPlaylist ? .semibold : .regular))
                        .lineLimit(1)

                    Text(playlist.platform.shortTag)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(playlist.platform == .netease ? Color.red.opacity(0.14) : Color.green.opacity(0.14))
                        .foregroundStyle(playlist.platform == .netease ? Color.red : Color.green)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }

                HStack(spacing: 6) {
                    Text(playlist.trackCount > 0 ? "\(playlist.trackCount) 首" : "点击查看曲目")
                    if !playlist.creatorName.isEmpty {
                        Text("·")
                        Text(playlist.creatorName)
                            .lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private func playlistCover(_ url: URL?, isLiked: Bool) -> some View {
        Group {
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case let .success(image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        placeholderCover(isLiked: isLiked)
                    }
                }
            } else {
                placeholderCover(isLiked: isLiked)
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func placeholderCover(isLiked: Bool) -> some View {
        ZStack {
            Color(.secondarySystemBackground)
            Image(systemName: isLiked ? "heart.fill" : "music.note.list")
                .foregroundStyle(isLiked ? Color.red : Color.secondary)
        }
    }
}
