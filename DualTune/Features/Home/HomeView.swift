import SwiftUI

/// Tab 1 ("主页"): Inline bold title + avatar header, followed by horizontal square carousels
/// for Recent Plays and Liked / Synced Playlists matching Apple Music visual hierarchy.
struct HomeView: View {
    @Bindable var coordinator: AppCoordinator

    private var sortedPlaylists: [Playlist] {
        coordinator.playlists.sorted { lhs, rhs in
            if lhs.isLikedPlaylist != rhs.isLikedPlaylist {
                return lhs.isLikedPlaylist
            }
            return false
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    headerRow
                    recentPlaysSection
                    syncedPlaylistsSection
                }
                .padding(.bottom, 32)
            }
            .refreshable {
                await coordinator.refreshPlaylists(silent: false, force: true)
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: - Top Header

    private var headerRow: some View {
        HStack(alignment: .center) {
            Text("主页")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(Color.primary)

            Spacer()

            AvatarButtonView(coordinator: coordinator)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    // MARK: - Section 1: 最近播放 >

    private var recentPlaysSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                Text("最近播放")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Color.primary)
                Image(systemName: "chevron.right")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Color.secondary)
            }
            .padding(.horizontal, 16)

            if coordinator.recentTracks.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.title3)
                        .foregroundStyle(Color.secondary)
                    Text("播放过的歌曲会出现在这里")
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemFill).opacity(0.55))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(coordinator.recentTracks) { track in
                            recentTrackCard(track)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private func recentTrackCard(_ track: Track) -> some View {
        Button {
            coordinator.playTrackFromSearch(track)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ArtworkThumbnailView(
                    url: track.coverURL,
                    cornerRadius: 12,
                    fallbackSymbol: "music.note"
                )
                .frame(width: 160, height: 160)
                .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 4)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)

                    Text(track.artistDisplay)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 160, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Section 2: 喜爱与同步歌单 >

    private var syncedPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                coordinator.selectedRootTab = .library
            } label: {
                HStack(spacing: 4) {
                    Text("喜爱与同步歌单")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(Color.primary)
                    Image(systemName: "chevron.right")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(Color.secondary)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)

            if sortedPlaylists.isEmpty {
                onboardingCard
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(sortedPlaylists.prefix(16)) { playlist in
                            NavigationLink {
                                PlaylistDetailView(
                                    playlist: playlist,
                                    coordinator: coordinator,
                                    audioEngine: coordinator.audioEngine
                                )
                            } label: {
                                SquarePlaylistCardView(playlist: playlist)
                                    .frame(width: 160)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private var onboardingCard: some View {
        Button {
            coordinator.isPresentingProfileSheet = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 52, height: 52)
                    Image(systemName: "music.note.house.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(coordinator.isLoadingPlaylists ? "正在同步双平台歌单..." : "登录同步歌单")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.primary)
                    Text("登录网易云或 QQ 音乐即可在此浏览你的我喜欢与自建歌单")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(2)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.secondary)
            }
            .padding(14)
            .background(Color(.secondarySystemFill).opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
