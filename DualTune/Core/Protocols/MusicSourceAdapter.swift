import Foundation

/// Unified adapter contract isolating platform-specific auth, search, and stream resolution.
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

    /// Resolves a playable direct stream URL (prioritizing VIP / high quality when available).
    func resolvePlayableURL(for track: Track) async throws -> PlayableStream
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

/// Facade protocol coordinating multiple `MusicSourceAdapter` instances (Omni-style facade).
public protocol MusicSourceAggregating: AnyObject, Sendable {
    func adapter(for platform: MusicPlatform) -> (any MusicSourceAdapter)?

    func search(
        keyword: String,
        filter: SearchSourceFilter,
        limitPerSource: Int
    ) async -> SourceSearchOutcome

    func resolvePlayableURL(for track: Track) async throws -> PlayableStream

    func checkAllAuthStatuses() async -> [MusicPlatform: AuthStatus]
}
