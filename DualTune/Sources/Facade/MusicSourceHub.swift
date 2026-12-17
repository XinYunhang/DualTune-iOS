import Foundation

/// Omni-style aggregator facade coordinating `NeteaseAdapter` and `QQMusicAdapter`.
/// Isolates per-platform failures so one failing source never blocks aggregated search.
public final class MusicSourceHub: MusicSourceAggregating, Sendable {
    public static let shared = MusicSourceHub()

    private let adapters: [MusicPlatform: any MusicSourceAdapter]
    private let logger: AppLogger

    public init(
        neteaseAdapter: NeteaseAdapter = NeteaseAdapter(),
        qqAdapter: QQMusicAdapter = QQMusicAdapter(),
        logger: AppLogger = .shared
    ) {
        self.adapters = [
            .netease: neteaseAdapter,
            .qq: qqAdapter
        ]
        self.logger = logger
    }

    public init(
        adapters: [MusicPlatform: any MusicSourceAdapter],
        logger: AppLogger = .shared
    ) {
        self.adapters = adapters
        self.logger = logger
    }

    public func adapter(for platform: MusicPlatform) -> (any MusicSourceAdapter)? {
        adapters[platform]
    }

    public func search(
        keyword: String,
        filter: SearchSourceFilter,
        limitPerSource: Int = 20
    ) async -> SourceSearchOutcome {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SourceSearchOutcome(tracks: [], platformErrors: [:])
        }

        let targetPlatforms = filter.targetPlatforms
        var tracksByPlatform: [MusicPlatform: [Track]] = [:]
        var errorsByPlatform: [MusicPlatform: PlaybackError] = [:]

        await withTaskGroup(of: (MusicPlatform, Result<[Track], PlaybackError>).self) { group in
            for platform in targetPlatforms {
                guard let adapter = adapters[platform] else {
                    errorsByPlatform[platform] = .unsupportedSource("未注册 \(platform.displayName) 适配器")
                    continue
                }

                group.addTask {
                    do {
                        let results = try await adapter.search(keyword: trimmed, limit: limitPerSource)
                        return (platform, .success(results))
                    } catch let playbackError as PlaybackError {
                        return (platform, .failure(playbackError))
                    } catch {
                        return (platform, .failure(.unknown(error.localizedDescription)))
                    }
                }
            }

            for await (platform, outcome) in group {
                switch outcome {
                case let .success(tracks):
                    tracksByPlatform[platform] = tracks
                case let .failure(error):
                    errorsByPlatform[platform] = error
                    logger.warn(
                        category: platform.logCategory,
                        "Aggregated search isolated platform failure",
                        metadata: [
                            "platform": platform.shortTag,
                            "errorCode": error.shortCode,
                            "detail": error.localizedDescription
                        ]
                    )
                }
            }
        }

        let mergedTracks = interleaveTracks(
            from: tracksByPlatform,
            orderedPlatforms: targetPlatforms
        )

        return SourceSearchOutcome(
            tracks: mergedTracks,
            platformErrors: errorsByPlatform
        )
    }

    public func resolvePlayableURL(
        for track: Track,
        preferredQuality: PreferredAudioQuality
    ) async throws -> PlayableStream {
        guard let adapter = adapters[track.platform] else {
            throw PlaybackError.unsupportedSource("未找到 \(track.platform.displayName) 适配器")
        }
        return try await adapter.resolvePlayableURL(for: track, preferredQuality: preferredQuality)
    }

    public func fetchUserPlaylists(filter: SearchSourceFilter) async -> SourcePlaylistsOutcome {
        let targetPlatforms = filter.targetPlatforms
        var playlistsByPlatform: [MusicPlatform: [Playlist]] = [:]
        var errorsByPlatform: [MusicPlatform: PlaybackError] = [:]

        await withTaskGroup(of: (MusicPlatform, Result<[Playlist], PlaybackError>).self) { group in
            for platform in targetPlatforms {
                guard let adapter = adapters[platform] else {
                    errorsByPlatform[platform] = .unsupportedSource("未注册 \(platform.displayName) 适配器")
                    continue
                }

                group.addTask {
                    do {
                        let items = try await adapter.fetchUserPlaylists()
                        return (platform, .success(items))
                    } catch let playbackError as PlaybackError {
                        return (platform, .failure(playbackError))
                    } catch {
                        return (platform, .failure(.unknown(error.localizedDescription)))
                    }
                }
            }

            for await (platform, outcome) in group {
                switch outcome {
                case let .success(items):
                    playlistsByPlatform[platform] = items
                case let .failure(error):
                    errorsByPlatform[platform] = error
                    logger.warn(
                        category: platform.logCategory,
                        "Aggregated playlists isolated platform failure",
                        metadata: [
                            "platform": platform.shortTag,
                            "errorCode": error.shortCode,
                            "detail": error.localizedDescription
                        ]
                    )
                }
            }
        }

        var merged: [Playlist] = []
        for platform in targetPlatforms {
            if let list = playlistsByPlatform[platform] {
                merged.append(contentsOf: list)
            }
        }

        merged.sort { lhs, rhs in
            if lhs.isLikedPlaylist != rhs.isLikedPlaylist {
                return lhs.isLikedPlaylist
            }
            return false
        }

        return SourcePlaylistsOutcome(
            playlists: merged,
            platformErrors: errorsByPlatform
        )
    }

    public func fetchPlaylistTracks(playlist: Playlist) async throws -> [Track] {
        guard let adapter = adapters[playlist.platform] else {
            throw PlaybackError.unsupportedSource("未找到 \(playlist.platform.displayName) 适配器")
        }
        return try await adapter.fetchPlaylistTracks(playlist: playlist)
    }

    public func fetchLyrics(for track: Track) async throws -> LyricPayload {
        guard let adapter = adapters[track.platform] else {
            throw PlaybackError.unsupportedSource("未找到 \(track.platform.displayName) 适配器")
        }
        return try await adapter.fetchLyrics(for: track)
    }

    public func checkAllAuthStatuses() async -> [MusicPlatform: AuthStatus] {
        var statuses: [MusicPlatform: AuthStatus] = [:]
        await withTaskGroup(of: (MusicPlatform, AuthStatus).self) { group in
            for (platform, adapter) in adapters {
                group.addTask {
                    let status = await adapter.checkAuthStatus()
                    return (platform, status)
                }
            }

            for await (platform, status) in group {
                statuses[platform] = status
            }
        }
        return statuses
    }

    private func interleaveTracks(
        from map: [MusicPlatform: [Track]],
        orderedPlatforms: [MusicPlatform]
    ) -> [Track] {
        let lists = orderedPlatforms.compactMap { map[$0] }
        guard !lists.isEmpty else { return [] }
        if lists.count == 1 { return lists[0] }

        let maxCount = lists.map(\.count).max() ?? 0
        var interleaved: [Track] = []
        interleaved.reserveCapacity(lists.reduce(0) { $0 + $1.count })

        for index in 0..<maxCount {
            for list in lists where index < list.count {
                interleaved.append(list[index])
            }
        }
        return interleaved
    }
}
