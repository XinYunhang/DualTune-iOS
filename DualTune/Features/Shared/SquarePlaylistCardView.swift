import SwiftUI

extension Playlist {
    /// Strips long platform-generated prefixes like "RayLamb0617喜欢的音乐" to "我喜欢的音乐".
    var displayTitleNormalized: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if isLikedPlaylist || trimmed.hasSuffix("喜欢的音乐") || trimmed == "我喜欢" {
            return "我喜欢的音乐"
        }
        return trimmed
    }

    /// Unified source & track-count subtitle (e.g. "网易云 · 273 首" or "QQ 音乐 · 421 首").
    var unifiedSubtitle: String {
        let source = platform == .netease ? "网易云" : "QQ 音乐"
        return trackCount > 0 ? "\(source) · \(trackCount) 首" : source
    }
}

/// Pure SwiftUI Apple Music-style square cover for liked playlists (no platform giant heart watermark).
struct LikedPlaylistCoverView: View {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 12
    var iconSize: CGFloat = 64

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(colorScheme == .dark ? Color(white: 0.18) : Color(white: 0.94))

            Image(systemName: "heart.fill")
                .font(.system(size: iconSize, weight: .bold))
                .foregroundStyle(
                    LinearGradient(
                        colors: [
                            Color(red: 0.99, green: 0.28, blue: 0.42),
                            Color(red: 0.91, green: 0.13, blue: 0.28)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Unified playlist artwork view handling both custom Apple Music-style liked covers and remote artwork URLs.
struct PlaylistCoverView: View {
    let playlist: Playlist
    var cornerRadius: CGFloat = 12
    var likedIconSize: CGFloat = 64

    var body: some View {
        Group {
            if playlist.isLikedPlaylist {
                LikedPlaylistCoverView(cornerRadius: cornerRadius, iconSize: likedIconSize)
            } else {
                ArtworkThumbnailView(
                    url: playlist.coverURL,
                    cornerRadius: cornerRadius,
                    fallbackSymbol: "music.note.list",
                    fallbackAccent: Color.secondary
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Borderless Apple Music-style square playlist card: rounded square cover + 2 external text lines below.
struct SquarePlaylistCardView: View {
    let playlist: Playlist

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            PlaylistCoverView(playlist: playlist, cornerRadius: 12)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 4)

            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.displayTitleNormalized)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)

                Text(playlist.unifiedSubtitle)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}
