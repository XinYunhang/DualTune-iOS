import Foundation
import Observation

/// Central application coordinator assembling adapters, audio engine, sleep timer, and diagnostic logging.
@MainActor
@Observable
public final class AppCoordinator {
    public static let shared = AppCoordinator()

    public let keychain: KeychainStore
    public let sourceHub: MusicSourceHub
    public let audioEngine: StreamAudioEngine
    public let sleepTimer: SleepTimerManager
    public let logger: AppLogger

    // MARK: - Search State

    public var searchKeyword: String = ""
    public var searchFilter: SearchSourceFilter = .all
    public var searchResults: [Track] = []
    public var searchPlatformErrors: [MusicPlatform: PlaybackError] = [:]
    public var isSearching: Bool = false

    // MARK: - Auth State

    public var authStatuses: [MusicPlatform: AuthStatus] = [
        .netease: .loggedOut,
        .qq: .loggedOut
    ]
    public var lastAuthRefresh: [MusicPlatform: Date] = [:]
    public var refreshingPlatforms: Set<MusicPlatform> = []

    // MARK: - UI Presentation

    public var isPresentingPlayerSheet: Bool = false
    public var transientToast: String? = nil

    @ObservationIgnored private var hasBootstrapped = false
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    public init(
        keychain: KeychainStore = .shared,
        sourceHub: MusicSourceHub = .shared,
        audioEngine: StreamAudioEngine = .shared,
        sleepTimer: SleepTimerManager = .shared,
        logger: AppLogger = .shared
    ) {
        self.keychain = keychain
        self.sourceHub = sourceHub
        self.audioEngine = audioEngine
        self.sleepTimer = sleepTimer
        self.logger = logger

        sleepTimer.attach(to: audioEngine)

        let hub = sourceHub
        let fixtureResolver = AudioTestFixtures.makePublicTestResolver()
        audioEngine.configureStreamResolver { track in
            if track.rawId.hasPrefix("fixture-") {
                return try await fixtureResolver(track)
            }
            return try await hub.resolvePlayableURL(for: track)
        }
    }

    // MARK: - Lifecycle

    /// Silently validates persisted Keychain credentials on app startup.
    public func bootstrap() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        logger.info(
            category: .auth,
            "DualTune Phase 1 bootstrapped; checking persisted platform credentials"
        )
        await refreshAllAuthStatuses()
    }

    // MARK: - Search & Playback Actions

    public func performSearch() async {
        let trimmed = searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            searchPlatformErrors = [:]
            return
        }

        isSearching = true
        defer { isSearching = false }

        let outcome = await sourceHub.search(
            keyword: trimmed,
            filter: searchFilter,
            limitPerSource: 20
        )
        searchResults = outcome.tracks
        searchPlatformErrors = outcome.platformErrors
    }

    public func dismissSearchError(for platform: MusicPlatform) {
        searchPlatformErrors.removeValue(forKey: platform)
    }

    public func clearSearchErrors() {
        searchPlatformErrors.removeAll()
    }

    public func playTrackFromSearch(_ track: Track) {
        audioEngine.play(track: track)
    }

    public func enqueueTrack(_ track: Track) {
        audioEngine.enqueue(track)
        showToast("已加入队列：\(track.title)")
    }

    /// Loads public HTTPS test streams (`AudioTestFixtures`) so engine, lock screen, and sleep timer
    /// can be verified immediately without logging into any music platform.
    public func playPublicTestStreams() {
        logger.info(category: .audio, "Playing public AudioTestFixtures debug streams")
        audioEngine.play(tracks: AudioTestFixtures.sampleTracks, startIndex: 0)
        showToast("已加载公开测试音频流")
    }

    // MARK: - Auth Actions

    public func adapter(for platform: MusicPlatform) -> (any MusicSourceAdapter)? {
        sourceHub.adapter(for: platform)
    }

    public func refreshAllAuthStatuses() async {
        for platform in MusicPlatform.allCases {
            refreshingPlatforms.insert(platform)
        }
        defer {
            for platform in MusicPlatform.allCases {
                refreshingPlatforms.remove(platform)
            }
        }

        let statuses = await sourceHub.checkAllAuthStatuses()
        let now = Date()
        for (platform, status) in statuses {
            authStatuses[platform] = status
            lastAuthRefresh[platform] = now
            logger.info(
                category: .auth,
                "Startup/batch auth status checked",
                metadata: [
                    "platform": platform.shortTag,
                    "status": status.statusDescription
                ]
            )
        }
    }

    public func refreshAuthStatus(for platform: MusicPlatform) async {
        guard let adapter = sourceHub.adapter(for: platform) else { return }
        refreshingPlatforms.insert(platform)
        defer { refreshingPlatforms.remove(platform) }

        let status = await adapter.checkAuthStatus()
        authStatuses[platform] = status
        lastAuthRefresh[platform] = Date()

        logger.info(
            category: .auth,
            "Refreshed auth status",
            metadata: [
                "platform": platform.shortTag,
                "status": status.statusDescription
            ]
        )
    }

    public func logout(platform: MusicPlatform) async {
        guard let adapter = sourceHub.adapter(for: platform) else { return }
        await adapter.logout()
        authStatuses[platform] = .loggedOut
        lastAuthRefresh[platform] = Date()
        showToast("已退出 \(platform.displayName)")
    }

    public func importManualCookie(
        _ rawCookie: String,
        for platform: MusicPlatform
    ) async throws -> AuthStatus {
        guard let adapter = sourceHub.adapter(for: platform) else {
            throw PlaybackError.unsupportedSource("未注册 \(platform.displayName) 适配器")
        }
        try adapter.importManualCookie(rawCookie)
        await refreshAuthStatus(for: platform)
        return authStatuses[platform] ?? .loggedOut
    }

    // MARK: - Feedback

    public func showToast(_ message: String) {
        toastTask?.cancel()
        transientToast = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.transientToast = nil
        }
    }
}
