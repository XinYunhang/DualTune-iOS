import CryptoKit
import Foundation

/// Thread-safe local metadata store supporting instant SWR (Stale-While-Revalidate) hydration.
///
/// Architectural boundary: persists ONLY static metadata (`Playlist`, `[Track]`, `ParsedLyricsDocument`,
/// and per-track lyric offsets). Never persists expiring audio stream URLs (`PlayableStream`).
public final class LocalLibraryCacheStore: @unchecked Sendable {
    public static let shared = LocalLibraryCacheStore()

    public struct PlatformPlaylistsCache: Codable, Sendable {
        public let platform: MusicPlatform
        public let accountKey: String?
        public let playlists: [Playlist]
        public let updatedAt: Date
    }

    /// Persisted playback checkpoint (tracks/index/position/mode only; never stores stream URLs).
    public struct PlaybackSessionSnapshot: Codable, Equatable, Sendable {
        public let queue: [Track]
        public let currentIndex: Int
        public let position: TimeInterval
        public let queueMode: PlaybackQueueMode
        public let savedAt: Date

        public init(
            queue: [Track],
            currentIndex: Int,
            position: TimeInterval,
            queueMode: PlaybackQueueMode,
            savedAt: Date = Date()
        ) {
            self.queue = queue
            self.currentIndex = currentIndex
            self.position = max(0, position)
            self.queueMode = queueMode
            self.savedAt = savedAt
        }
    }

    private struct CachedPlaylistTracks: Codable, Sendable {
        let playlistID: String
        let platform: MusicPlatform
        let tracks: [Track]
        let updatedAt: Date
    }

    private struct LyricsLRUEntry: Codable, Sendable {
        let trackID: String
        let fileName: String
        var lastAccessedAt: Date
    }

    private struct LyricsLRUIndex: Codable, Sendable {
        var entries: [LyricsLRUEntry]
    }

    private static let maxLyricsCacheEntries = 100

    private let rootDirectoryURL: URL
    private let playlistsDirectoryURL: URL
    private let tracksDirectoryURL: URL
    private let lyricsDirectoryURL: URL
    private let lyricOffsetsFileURL: URL
    private let playbackSessionFileURL: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let root = appSupport.appendingPathComponent("DualTuneCache", isDirectory: true)
        self.rootDirectoryURL = root
        self.playlistsDirectoryURL = root.appendingPathComponent("playlists", isDirectory: true)
        self.tracksDirectoryURL = root.appendingPathComponent("tracks", isDirectory: true)
        self.lyricsDirectoryURL = root.appendingPathComponent("lyrics", isDirectory: true)
        self.lyricOffsetsFileURL = root.appendingPathComponent("lyric_offsets.json", isDirectory: false)
        self.playbackSessionFileURL = root.appendingPathComponent("playback_session.json", isDirectory: false)

        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .iso8601
        self.encoder = jsonEncoder

        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .iso8601
        self.decoder = jsonDecoder

        ensureDirectoriesExist()
    }

    // MARK: - Playlists Cache (Isolated by Platform & Account)

    public func loadCachedPlatformPlaylists(for platform: MusicPlatform) -> PlatformPlaylistsCache? {
        lock.lock()
        defer { lock.unlock() }

        let fileURL = playlistFileURL(for: platform)
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? decoder.decode(PlatformPlaylistsCache.self, from: data) else {
            return nil
        }
        return decoded
    }

    public func cachedAccountKey(for platform: MusicPlatform) -> String? {
        loadCachedPlatformPlaylists(for: platform)?.accountKey
    }

    public func loadCachedPlaylists(filter: SearchSourceFilter) -> [Playlist] {
        var merged: [Playlist] = []
        for platform in filter.targetPlatforms {
            if let entry = loadCachedPlatformPlaylists(for: platform) {
                merged.append(contentsOf: entry.playlists)
            }
        }
        merged.sort { lhs, rhs in
            if lhs.isLikedPlaylist != rhs.isLikedPlaylist {
                return lhs.isLikedPlaylist
            }
            return false
        }
        return merged
    }

    public func savePlaylists(
        _ playlists: [Playlist],
        for platform: MusicPlatform,
        accountKey: String?
    ) {
        lock.lock()
        defer { lock.unlock() }

        ensureDirectoriesExist()
        let payload = PlatformPlaylistsCache(
            platform: platform,
            accountKey: accountKey,
            playlists: playlists,
            updatedAt: Date()
        )
        guard let data = try? encoder.encode(payload) else { return }
        try? data.write(to: playlistFileURL(for: platform), options: .atomic)
    }

    public func clearPlatformCache(for platform: MusicPlatform) {
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        try? fm.removeItem(at: playlistFileURL(for: platform))

        let prefix = "\(platform.rawValue)_"
        if let files = try? fm.contentsOfDirectory(at: tracksDirectoryURL, includingPropertiesForKeys: nil) {
            for fileURL in files where fileURL.lastPathComponent.hasPrefix(prefix) {
                try? fm.removeItem(at: fileURL)
            }
        }
    }

    // MARK: - Playlist Tracks Cache

    public func loadCachedTracks(for playlist: Playlist) -> [Track]? {
        lock.lock()
        defer { lock.unlock() }

        let fileURL = tracksFileURL(for: playlist)
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? decoder.decode(CachedPlaylistTracks.self, from: data) else {
            return nil
        }
        return decoded.tracks
    }

    public func saveTracks(_ tracks: [Track], for playlist: Playlist) {
        lock.lock()
        defer { lock.unlock() }

        ensureDirectoriesExist()
        let payload = CachedPlaylistTracks(
            playlistID: playlist.id,
            platform: playlist.platform,
            tracks: tracks,
            updatedAt: Date()
        )
        guard let data = try? encoder.encode(payload) else { return }
        try? data.write(to: tracksFileURL(for: playlist), options: .atomic)
    }

    // MARK: - Lyrics LRU Disk Cache (Max 100 Tracks)

    public func loadCachedLyrics(forTrackID trackID: String) -> ParsedLyricsDocument? {
        lock.lock()
        defer { lock.unlock() }

        let fileName = "\(sha256Hex(trackID)).json"
        let fileURL = lyricsDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? decoder.decode(ParsedLyricsDocument.self, from: data) else {
            return nil
        }

        // Touch LRU timestamp on cache hit.
        var index = loadLyricsIndexUnlocked()
        if let existingIdx = index.entries.firstIndex(where: { $0.trackID == trackID }) {
            index.entries[existingIdx].lastAccessedAt = Date()
        } else {
            index.entries.append(
                LyricsLRUEntry(trackID: trackID, fileName: fileName, lastAccessedAt: Date())
            )
        }
        saveLyricsIndexUnlocked(index)
        return decoded
    }

    public func saveLyrics(_ document: ParsedLyricsDocument, forTrackID trackID: String) {
        lock.lock()
        defer { lock.unlock() }

        ensureDirectoriesExist()
        let fileName = "\(sha256Hex(trackID)).json"
        let fileURL = lyricsDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
        guard let data = try? encoder.encode(document) else { return }
        try? data.write(to: fileURL, options: .atomic)

        var index = loadLyricsIndexUnlocked()
        index.entries.removeAll { $0.trackID == trackID }
        index.entries.append(
            LyricsLRUEntry(trackID: trackID, fileName: fileName, lastAccessedAt: Date())
        )
        index.entries.sort { $0.lastAccessedAt > $1.lastAccessedAt }

        if index.entries.count > Self.maxLyricsCacheEntries {
            let overflow = index.entries.suffix(from: Self.maxLyricsCacheEntries)
            let fm = FileManager.default
            for victim in overflow {
                let victimURL = lyricsDirectoryURL.appendingPathComponent(victim.fileName, isDirectory: false)
                try? fm.removeItem(at: victimURL)
            }
            index.entries = Array(index.entries.prefix(Self.maxLyricsCacheEntries))
        }

        saveLyricsIndexUnlocked(index)
    }

    // MARK: - Per-Track Lyric Offset Persistence

    public func loadLyricOffsets() -> [String: TimeInterval] {
        lock.lock()
        defer { lock.unlock() }

        guard let data = try? Data(contentsOf: lyricOffsetsFileURL),
              let decoded = try? decoder.decode([String: TimeInterval].self, from: data) else {
            return [:]
        }
        return decoded.filter { abs($0.value) >= 0.05 }
    }

    public func saveLyricOffsets(_ offsets: [String: TimeInterval]) {
        lock.lock()
        defer { lock.unlock() }

        ensureDirectoriesExist()
        let sanitized = offsets.filter { abs($0.value) >= 0.05 }
        guard let data = try? encoder.encode(sanitized) else { return }
        try? data.write(to: lyricOffsetsFileURL, options: .atomic)
    }

    // MARK: - Playback Session Checkpoint Persistence (Zero Stream URLs)

    public func loadPlaybackSession() -> PlaybackSessionSnapshot? {
        lock.lock()
        defer { lock.unlock() }

        guard let data = try? Data(contentsOf: playbackSessionFileURL),
              let decoded = try? decoder.decode(PlaybackSessionSnapshot.self, from: data),
              !decoded.queue.isEmpty,
              decoded.queue.indices.contains(decoded.currentIndex) else {
            return nil
        }
        return decoded
    }

    public func savePlaybackSession(_ session: PlaybackSessionSnapshot) {
        lock.lock()
        defer { lock.unlock() }

        guard !session.queue.isEmpty, session.queue.indices.contains(session.currentIndex) else {
            try? FileManager.default.removeItem(at: playbackSessionFileURL)
            return
        }
        ensureDirectoriesExist()
        guard let data = try? encoder.encode(session) else { return }
        try? data.write(to: playbackSessionFileURL, options: .atomic)
    }

    public func clearPlaybackSession() {
        lock.lock()
        defer { lock.unlock() }

        try? FileManager.default.removeItem(at: playbackSessionFileURL)
    }

    // Only downloaded metadata is disposable. Queue checkpoints and lyric offsets live outside these folders.
    public func metadataCacheBytes() -> Int64 {
        lock.withLock {
            var total: Int64 = 0
            for folder in [playlistsDirectoryURL, tracksDirectoryURL, lyricsDirectoryURL] {
                let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
                for file in files ?? [] {
                    total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
            }
            return total
        }
    }

    public func clearMetadataCache() {
        lock.withLock {
            for folder in [playlistsDirectoryURL, tracksDirectoryURL, lyricsDirectoryURL] {
                try? FileManager.default.removeItem(at: folder)
            }
            ensureDirectoriesExist()
        }
    }

    // MARK: - Helpers

    private func ensureDirectoriesExist() {
        let fm = FileManager.default
        try? fm.createDirectory(at: rootDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: playlistsDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: tracksDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: lyricsDirectoryURL, withIntermediateDirectories: true)
    }

    private func playlistFileURL(for platform: MusicPlatform) -> URL {
        playlistsDirectoryURL.appendingPathComponent("\(platform.rawValue).json", isDirectory: false)
    }

    private func tracksFileURL(for playlist: Playlist) -> URL {
        let hash = sha256Hex(playlist.id)
        return tracksDirectoryURL.appendingPathComponent("\(playlist.platform.rawValue)_\(hash).json", isDirectory: false)
    }

    private func lyricsIndexFileURL() -> URL {
        lyricsDirectoryURL.appendingPathComponent("index.json", isDirectory: false)
    }

    private func loadLyricsIndexUnlocked() -> LyricsLRUIndex {
        guard let data = try? Data(contentsOf: lyricsIndexFileURL()),
              let decoded = try? decoder.decode(LyricsLRUIndex.self, from: data) else {
            return LyricsLRUIndex(entries: [])
        }
        return decoded
    }

    private func saveLyricsIndexUnlocked(_ index: LyricsLRUIndex) {
        guard let data = try? encoder.encode(index) else { return }
        try? data.write(to: lyricsIndexFileURL(), options: .atomic)
    }

    private func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
