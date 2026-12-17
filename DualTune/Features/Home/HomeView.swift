import SwiftUI

/// Tab 1: Apple Music-inspired Home screen with inline-aligned bold title & avatar,
/// split vertical Featured cards (`248x320`), and Recent Plays square cards.
struct HomeView: View {
    @Bindable var coordinator: AppCoordinator

    private var featuredPlaylists: [Playlist] {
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
                    featuredSection
                    recentPlaysSection
                }
                .padding(.bottom, 32)
            }
            .refreshable {
                await coordinator.refreshPlaylists()
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: - Top Header (Title & Avatar on Same Baseline)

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

    // MARK: - Section 1: 专属精选推荐

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("专属精选推荐")
                .font(.title2.weight(.bold))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 16)

            if featuredPlaylists.isEmpty {
                onboardingCard
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(featuredPlaylists.prefix(12)) { playlist in
                            NavigationLink {
                                PlaylistDetailView(
                                    playlist: playlist,
                                    coordinator: coordinator,
                                    audioEngine: coordinator.audioEngine
                                )
                            } label: {
                                featuredCard(playlist)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private func featuredCard(_ playlist: Playlist) -> some View {
        VStack(spacing: 0) {
            // Top artwork section (zero giant faded heart watermark)
            ZStack {
                if let coverURL = playlist.coverURL {
                    ArtworkThumbnailView(
                        url: coverURL,
                        cornerRadius: 0,
                        fallbackSymbol: "music.note.list",
                        fallbackAccent: Color.secondary
                    )
                } else if playlist.isLikedPlaylist {
                    likedPlaylistArtworkFallback
                } else {
                    ArtworkThumbnailView(
                        url: nil,
                        cornerRadius: 0,
                        fallbackSymbol: "music.note.list",
                        fallbackAccent: Color.secondary
                    )
                }
            }
            .frame(width: 248, height: 224)
            .clipped()

            // Bottom clean 3-line info panel
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.isLikedPlaylist ? "由你制作" : "专属歌单")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)

                Text(normalizedFeaturedTitle(playlist))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)

                Text(unifiedTrackCountText(playlist))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemGroupedBackground))
        }
        .frame(width: 248, height: 320)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: Color.black.opacity(0.10), radius: 12, x: 0, y: 6)
    }

    private var likedPlaylistArtworkFallback: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.98, green: 0.89, blue: 0.92),
                    Color(red: 0.94, green: 0.78, blue: 0.84)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.99, green: 0.34, blue: 0.45),
                            Color(red: 0.90, green: 0.16, blue: 0.33)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .padding(24)
                .overlay {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 56, weight: .semibold))
                        .foregroundStyle(Color.white)
                }
        }
    }

    private var onboardingCard: some View {
        Button {
            coordinator.isPresentingProfileSheet = true
        } label: {
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.accentColor.opacity(0.15))
                        .frame(width: 56, height: 56)
                    Image(systemName: "music.note.house.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(coordinator.isLoadingPlaylists ? "正在同步专属歌单..." : "连接双平台音乐账号")
                        .font(.headline)
                        .foregroundStyle(Color.primary)
                    Text("登录后即可在主页查看网易云与 QQ 音乐的我喜欢与精选歌单")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(2)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.secondary)
            }
            .padding(16)
            .background(Color(.secondarySystemFill).opacity(0.65))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Section 2: 最近播放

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

            if !coordinator.recentTracks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(coordinator.recentTracks) { track in
                            recentTrackCard(track)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            } else if !featuredPlaylists.isEmpty {
                // Before any song has been played, populate square slots with synced playlists
                // so the home screen stays balanced and visibly passes beneath the Liquid Glass bar.
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(featuredPlaylists.prefix(8)) { playlist in
                            NavigationLink {
                                PlaylistDetailView(
                                    playlist: playlist,
                                    coordinator: coordinator,
                                    audioEngine: coordinator.audioEngine
                                )
                            } label: {
                                recentPlaylistFallbackCard(playlist)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            } else {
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
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 16)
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
                .frame(width: 148, height: 148)
                .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 4)

                Text(track.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)

                Text(track.artistDisplay)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
            }
            .frame(width: 148, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func recentPlaylistFallbackCard(_ playlist: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ArtworkThumbnailView(
                url: playlist.coverURL,
                cornerRadius: 12,
                fallbackSymbol: playlist.isLikedPlaylist ? "heart.fill" : "music.note.list",
                fallbackAccent: playlist.isLikedPlaylist ? Color.pink : Color.secondary
            )
            .frame(width: 148, height: 148)
            .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 4)

            Text(normalizedFeaturedTitle(playlist))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.primary)
                .lineLimit(1)

            Text(unifiedTrackCountText(playlist))
                .font(.caption)
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
        }
        .frame(width: 148, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: - Helpers

    private func normalizedFeaturedTitle(_ playlist: Playlist) -> String {
        let trimmed = playlist.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if playlist.isLikedPlaylist || trimmed.hasSuffix("喜欢的音乐") || trimmed == "我喜欢" {
            return "我喜欢的音乐"
        }
        return trimmed
    }

    private func unifiedTrackCountText(_ playlist: Playlist) -> String {
        let platformName = playlist.platform == .netease ? "网易云" : "QQ 音乐"
        if playlist.trackCount > 0 {
            return "\(platformName) · \(playlist.trackCount) 首"
        }
        return platformName
    }
}
