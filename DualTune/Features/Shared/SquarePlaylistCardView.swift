import SwiftUI
import UIKit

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

/// Platform-distinct Apple Music-style square cover for liked playlists (`LikedCoverNetease` / `LikedCoverQQ` asset or vector fallback).
struct LikedPlaylistCoverView: View {
    @Environment(\.colorScheme) private var colorScheme
    let platform: MusicPlatform
    var cornerRadius: CGFloat = 12
    var iconSize: CGFloat = 64

    var body: some View {
        let assetName = platform == .netease ? "LikedCoverNetease" : "LikedCoverQQ"
        Group {
            if let bundledImage = UIImage(named: assetName) {
                Image(uiImage: bundledImage)
                    .resizable()
                    .scaledToFill()
            } else {
                vectorFallback
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var vectorFallback: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(colorScheme == .dark ? Color(white: 0.18) : Color(white: 0.94))

            if platform == .netease {
                // NetEase: subtle vinyl disc halo + rich crimson heart + crisp white musical note
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(colorScheme == .dark ? 0.42 : 0.08))
                        .frame(width: iconSize * 1.38, height: iconSize * 1.38)
                        .overlay {
                            Circle()
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        }

                    Image(systemName: "heart.fill")
                        .font(.system(size: iconSize, weight: .bold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.93, green: 0.11, blue: 0.21),
                                    Color(red: 0.72, green: 0.03, blue: 0.12)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .shadow(color: Color.black.opacity(0.18), radius: 6, x: 0, y: 3)

                    Image(systemName: "music.note")
                        .font(.system(size: iconSize * 0.40, weight: .black))
                        .foregroundStyle(Color.white)
                        .offset(y: -iconSize * 0.03)
                }
            } else {
                // QQ Music: emerald green heart (#31C27C) + bright yellow musical note (#FFDC00)
                ZStack {
                    Image(systemName: "heart.fill")
                        .font(.system(size: iconSize, weight: .bold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.192, green: 0.761, blue: 0.486),
                                    Color(red: 0.133, green: 0.655, blue: 0.396)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .shadow(color: Color(red: 0.192, green: 0.761, blue: 0.486).opacity(0.24), radius: 6, x: 0, y: 3)

                    Image(systemName: "music.note")
                        .font(.system(size: iconSize * 0.40, weight: .black))
                        .foregroundStyle(Color(red: 1.0, green: 0.863, blue: 0.0))
                        .offset(y: -iconSize * 0.03)
                }
            }
        }
    }
}

/// Unified playlist artwork view handling both custom platform-distinct liked covers and remote artwork URLs.
struct PlaylistCoverView: View {
    let playlist: Playlist
    var cornerRadius: CGFloat = 12
    var likedIconSize: CGFloat = 64

    var body: some View {
        Group {
            if playlist.isLikedPlaylist {
                LikedPlaylistCoverView(
                    platform: playlist.platform,
                    cornerRadius: cornerRadius,
                    iconSize: likedIconSize
                )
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
    @EnvironmentObject private var crate: CrateStore
    let playlist: Playlist

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            LibraryCover(playlist: playlist, radius: 12, iconSize: 64)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 4)

            VStack(alignment: .leading, spacing: 2) {
                Text(crate.edits[playlist.id]?.name ?? playlist.displayTitleNormalized)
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
