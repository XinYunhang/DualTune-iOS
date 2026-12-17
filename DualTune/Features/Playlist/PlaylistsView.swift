import SwiftUI

/// Tab 3 ("资料库"): Borderless 2-column square playlist grid matching Apple Music visual language,
/// with source filtering, pull-to-refresh, and reserved Rewind shelf slot.
struct PlaylistsView: View {
    @Bindable var coordinator: AppCoordinator

    @State private var hasLoadedOnce = false

    private let gridColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    filterBar
                    errorBanners
                    contentGrid
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .refreshable {
                await coordinator.refreshPlaylists(silent: false, force: true)
            }
            .navigationTitle("资料库")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // Reserved view-mode toggle slot for the upcoming Rewind record shelf.
                    Menu {
                        Button {
                            // Square grid mode active
                        } label: {
                            Label("方形网格", systemImage: "checkmark")
                        }

                        Button {
                            coordinator.showToast("唱片侧脊架视图将在下阶段上线")
                        } label: {
                            Label("唱片架视图（即将上线）", systemImage: "books.vertical")
                        }
                    } label: {
                        Image(systemName: "square.grid.2x2")
                            .font(.subheadline.weight(.medium))
                    }
                    .accessibilityLabel("切换视图模式")

                    AvatarButtonView(coordinator: coordinator)
                }
            }
            .task {
                guard !hasLoadedOnce else { return }
                hasLoadedOnce = true
                if !coordinator.hasLoadedInitialSession && coordinator.playlists.isEmpty {
                    await coordinator.refreshPlaylists(silent: !coordinator.playlists.isEmpty)
                }
            }
            .onChange(of: coordinator.playlistFilter) { _, _ in
                coordinator.hydrateCachedPlaylistsForCurrentFilter()
                if !coordinator.hasLoadedInitialSession && coordinator.playlists.isEmpty {
                    Task {
                        await coordinator.refreshPlaylists(silent: !coordinator.playlists.isEmpty)
                    }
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
    }

    @ViewBuilder
    private var errorBanners: some View {
        if !coordinator.playlistErrors.isEmpty {
            VStack(spacing: 8) {
                ForEach(MusicPlatform.allCases) { platform in
                    if let error = coordinator.playlistErrors[platform] {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Color.orange)
                                .font(.caption)
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(platform.displayName)歌单获取异常（\(error.shortCode)）")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.primary)
                                Text(error.localizedDescription)
                                    .font(.caption2)
                                    .foregroundStyle(Color.secondary)
                            }

                            Spacer()

                            Button {
                                coordinator.dismissPlaylistError(for: platform)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                                    .foregroundStyle(Color.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(12)
                        .background(Color(.secondarySystemFill).opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var contentGrid: some View {
        if coordinator.isLoadingPlaylists && coordinator.playlists.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载歌单...")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 64)
        } else if coordinator.playlists.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.secondary)
                Text("暂无歌单")
                    .font(.headline)
                    .foregroundStyle(Color.primary)
                Text("请先点右上角头像登录网易云音乐或 QQ 音乐，或下拉刷新。")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                    .multilineTextAlignment(.center)
                Button("前往登录") {
                    coordinator.isPresentingProfileSheet = true
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 56)
        } else {
            LazyVGrid(columns: gridColumns, spacing: 18) {
                ForEach(coordinator.playlists) { playlist in
                    NavigationLink {
                        PlaylistDetailView(
                            playlist: playlist,
                            coordinator: coordinator,
                            audioEngine: coordinator.audioEngine
                        )
                    } label: {
                        SquarePlaylistCardView(playlist: playlist)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
