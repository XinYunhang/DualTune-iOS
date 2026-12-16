import Foundation

/// Unified domain model representing a user playlist from any supported music source.
public struct Playlist: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let platform: MusicPlatform
    public let rawId: String
    public let title: String
    public let coverURL: URL?
    public let trackCount: Int
    public let creatorName: String
    public let isLikedPlaylist: Bool

    /// Opaque adapter-specific hints (e.g., QQ `dirid`/`disstid`) strictly for the originating adapter.
    public let adapterOpaqueMeta: [String: String]

    public init(
        platform: MusicPlatform,
        rawId: String,
        title: String,
        coverURL: URL? = nil,
        trackCount: Int = 0,
        creatorName: String = "",
        isLikedPlaylist: Bool = false,
        adapterOpaqueMeta: [String: String] = [:]
    ) {
        self.id = "\(platform.rawValue):\(rawId)"
        self.platform = platform
        self.rawId = rawId
        self.title = title
        self.coverURL = coverURL
        self.trackCount = max(0, trackCount)
        self.creatorName = creatorName
        self.isLikedPlaylist = isLikedPlaylist
        self.adapterOpaqueMeta = adapterOpaqueMeta
    }
}
