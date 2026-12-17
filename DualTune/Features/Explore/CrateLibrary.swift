import Foundation

enum CrateFilter: String, CaseIterable {
    case all = "全部", liked = "喜爱", netease = "网易云", qq = "QQ 音乐", recent = "最近播放"
}

struct CrateRecord: Identifiable {
    let id: String
    var title: String
    let subtitle: String
    var cover: URL?
    var pigment = CratePigment()
    let platform: MusicPlatform
    let playlist: Playlist?
    let trackIndex: Int?
    let seed: UInt32

    private init(playlist: Playlist?, track: Track?, index: Int?) {
        self.playlist = playlist
        trackIndex = index
        id = playlist.map { "list/" + $0.id } ?? "track/" + (track?.id ?? "")
        title = playlist?.displayTitleNormalized ?? track?.title ?? ""
        subtitle = playlist.map { "\($0.trackCount) 首" } ?? track?.artists.joined(separator: " / ") ?? ""
        cover = playlist?.coverURL ?? track?.coverURL
        platform = playlist?.platform ?? track?.platform ?? .netease
        // FNV-1a stays consistent across launches and filter changes.
        seed = id.utf8.reduce(2166136261) { ($0 ^ UInt32($1)) &* 16777619 }
    }

    static func records(_ lists: [Playlist], recent: [Track], filter: CrateFilter) -> [Self] {
        if filter == .recent {
            return recent.enumerated().map { Self(playlist: nil, track: $0.element, index: $0.offset) }
        }
        return lists.filter {
            switch filter {
            case .all: true
            case .liked: $0.isLikedPlaylist
            case .netease: $0.platform == .netease
            case .qq: $0.platform == .qq
            case .recent: false
            }
        }.map { Self(playlist: $0, track: nil, index: nil) }
    }
}

struct CrateLibrary: Equatable {
    let lists: [Playlist]
    let recent: [Track]
    let source: SearchSourceFilter
    let loading: Bool

    @MainActor init(_ coordinator: AppCoordinator) {
        recent = coordinator.recentTracks
        lists = coordinator.playlists
        source = coordinator.playlistFilter
        loading = coordinator.isLoadingPlaylists || !coordinator.hasLoadedInitialSession
    }

    // The Library tab may only expose one platform. Supplement it without changing its filter.
    func merged(using store: LocalLibraryCacheStore) async -> [Playlist] {
        var result = lists
        for platform in MusicPlatform.allCases where !source.targetPlatforms.contains(platform) {
            result += store.loadCachedPlatformPlaylists(for: platform)?.playlists ?? []
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
    }
}
