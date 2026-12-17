import Foundation

/// Unified adapter contract isolating platform-specific auth, search, playlists, and stream resolution.
/// UI and audio engine layers must only communicate through this abstraction and domain models.
public protocol MusicSourceAdapter: AnyObject, Sendable {
    var platform: MusicPlatform { get }

    /// Verifies current persisted credentials against the platform or local state.
    func checkAuthStatus() async -> AuthStatus

    /// Requests a new QR code login session from the upstream platform.
    func generateLoginQRCode() async throws -> QRLoginSession

    /// Polls QR scan / confirmation state and persists credentials upon success.
    func pollLoginStatus(session: QRLoginSession) async throws -> AuthStatus

    /// Parses and validates a manually pasted Cookie string and saves it to Keychain.
    func importManualCookie(_ rawCookie: String) throws

    /// Clears persisted credentials and resets authentication state.
    func logout() async

    /// Searches tracks on this platform and maps raw payloads into unified `Track` models.
    func search(keyword: String, limit: Int) async throws -> [Track]

    /// Resolves a playable direct stream URL starting from `preferredQuality` and falling back downward.
    func resolvePlayableURL(
        for track: Track,
        preferredQuality: PreferredAudioQuality
    ) async throws -> PlayableStream

    /// Fetches user-created and subscribed playlists for the currently authenticated account.
    func fetchUserPlaylists() async throws -> [Playlist]

    /// Fetches all tracks inside a `Playlist` mapped into unified `Track` models.
    func fetchPlaylistTracks(playlist: Playlist) async throws -> [Track]

    /// Fetches word-by-word and/or line-by-line lyrics (plus translation) for a track.
    func fetchLyrics(for track: Track) async throws -> LyricPayload
}

public extension MusicSourceAdapter {
    func resolvePlayableURL(for track: Track) async throws -> PlayableStream {
        try await resolvePlayableURL(for: track, preferredQuality: .autoHighest)
    }
}

/// Aggregated multi-source search result preserving partial successes when one platform fails.
public struct SourceSearchOutcome: Sendable {
    public let tracks: [Track]
    public let platformErrors: [MusicPlatform: PlaybackError]

    public init(
        tracks: [Track],
        platformErrors: [MusicPlatform: PlaybackError] = [:]
    ) {
        self.tracks = tracks
        self.platformErrors = platformErrors
    }

    public var hasErrors: Bool {
        !platformErrors.isEmpty
    }
}

/// Aggregated multi-source user playlists preserving partial successes when one platform fails.
public struct SourcePlaylistsOutcome: Sendable {
    public let playlists: [Playlist]
    public let platformErrors: [MusicPlatform: PlaybackError]

    public init(
        playlists: [Playlist],
        platformErrors: [MusicPlatform: PlaybackError] = [:]
    ) {
        self.playlists = playlists
        self.platformErrors = platformErrors
    }

    public var hasErrors: Bool {
        !platformErrors.isEmpty
    }
}

/// Facade protocol coordinating multiple `MusicSourceAdapter` instances (Omni-style facade).
public protocol MusicSourceAggregating: AnyObject, Sendable {
    func adapter(for platform: MusicPlatform) -> (any MusicSourceAdapter)?

    func search(
        keyword: String,
        filter: SearchSourceFilter,
        limitPerSource: Int
    ) async -> SourceSearchOutcome

    func resolvePlayableURL(
        for track: Track,
        preferredQuality: PreferredAudioQuality
    ) async throws -> PlayableStream

    func fetchUserPlaylists(filter: SearchSourceFilter) async -> SourcePlaylistsOutcome

    func fetchPlaylistTracks(playlist: Playlist) async throws -> [Track]

    func fetchLyrics(for track: Track) async throws -> LyricPayload

    func checkAllAuthStatuses() async -> [MusicPlatform: AuthStatus]
}

public extension MusicSourceAggregating {
    func resolvePlayableURL(for track: Track) async throws -> PlayableStream {
        try await resolvePlayableURL(for: track, preferredQuality: .autoHighest)
    }
}
