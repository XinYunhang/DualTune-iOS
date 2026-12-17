import Combine
import Foundation
import Observation
import SwiftUI

/// Primary 4-tab navigation destinations in the unified Liquid Glass bottom bar.
public enum RootTab: Hashable, Sendable {
    case home
    case explore
    case library
    case search
}

/// User-selected app color scheme preference.
public enum AppAppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .system:
            return "跟随系统"
        case .light:
            return "浅色"
        case .dark:
            return "深色"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }
}

/// Default sleep timer preset configurable from Profile settings.
public enum DefaultSleepTimerPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case min15
    case min30
    case min45
    case min60
    case endOfCurrentTrack

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .min15:
            return "15 分钟"
        case .min30:
            return "30 分钟"
        case .min45:
            return "45 分钟"
        case .min60:
            return "60 分钟"
        case .endOfCurrentTrack:
            return "播完当前曲目"
        }
    }

    public var sleepTimerOption: SleepTimerOption {
        switch self {
        case .min15:
            return .minutes(15)
        case .min30:
            return .minutes(30)
        case .min45:
            return .minutes(45)
        case .min60:
            return .minutes(60)
        case .endOfCurrentTrack:
            return .endOfCurrentTrack
        }
    }
}

/// Thread-safe storage for `PreferredAudioQuality` so the `@Sendable` `StreamURLResolver`
/// can read the latest user preference without capturing `@MainActor` `AppCoordinator`.
private final class QualityPreferenceBox: @unchecked Sendable {
    private static let defaultsKey = "com.dualtune.preferredAudioQuality"
    private let lock = NSLock()
    private var currentValue: PreferredAudioQuality

    init() {
        if let raw = UserDefaults.standard.string(forKey: Self.defaultsKey),
           let parsed = PreferredAudioQuality(rawValue: raw) {
            self.currentValue = parsed
        } else {
            self.currentValue = .autoHighest
        }
    }

    func get() -> PreferredAudioQuality {
        lock.lock()
        defer { lock.unlock() }
        return currentValue
    }

    func set(_ newValue: PreferredAudioQuality) {
        lock.lock()
        currentValue = newValue
        lock.unlock()
        UserDefaults.standard.set(newValue.rawValue, forKey: Self.defaultsKey)
    }
}

/// Central application coordinator assembling adapters, audio engine, sleep timer, and diagnostic logging.
@MainActor
@Observable
public final class AppCoordinator {
    public static let shared = AppCoordinator()

    private enum StorageKeys {
        static let recentTracks = "com.dualtune.recentTracks"
        static let searchHistory = "com.dualtune.searchHistory"
        static let favoriteTrackIDs = "com.dualtune.favoriteTrackIDs"
        static let appearanceMode = "com.dualtune.appearanceMode"
        static let defaultSleepTimerPreset = "com.dualtune.defaultSleepTimerPreset"
        static let showLyricTranslation = "com.dualtune.showLyricTranslation"
    }

    public let keychain: KeychainStore
    public let sourceHub: MusicSourceHub
    public let audioEngine: StreamAudioEngine
    public let sleepTimer: SleepTimerManager
    public let cacheStore: LocalLibraryCacheStore
    public let lyricsSync: LyricsSyncEngine
    public let logger: AppLogger

    // MARK: - Preferences

    public private(set) var preferredQuality: PreferredAudioQuality {
        didSet {
            guard preferredQuality != oldValue else { return }
            qualityBox.set(preferredQuality)
            logger.info(
                category: .audio,
                "Updated preferred audio quality",
                metadata: ["quality": preferredQuality.rawValue]
            )
        }
    }

    public var appearanceMode: AppAppearanceMode {
        didSet {
            guard appearanceMode != oldValue else { return }
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: StorageKeys.appearanceMode)
        }
    }

    public var defaultSleepTimerPreset: DefaultSleepTimerPreset {
        didSet {
            guard defaultSleepTimerPreset != oldValue else { return }
            UserDefaults.standard.set(defaultSleepTimerPreset.rawValue, forKey: StorageKeys.defaultSleepTimerPreset)
        }
    }

    public var showLyricTranslation: Bool {
        didSet {
            guard showLyricTranslation != oldValue else { return }
            UserDefaults.standard.set(showLyricTranslation, forKey: StorageKeys.showLyricTranslation)
        }
    }

    // MARK: - Local History & Favorites

    public private(set) var currentTrackID: String?
    public private(set) var recentTracks: [Track] = []
    public private(set) var searchHistory: [String] = []
    public private(set) var favoriteTrackIDs: Set<String> = []

    // MARK: - Search State

    public var searchKeyword: String = ""
    public var searchFilter: SearchSourceFilter = .all
    public var searchResults: [Track] = []
    public var searchPlatformErrors: [MusicPlatform: PlaybackError] = [:]
    public var isSearching: Bool = false

    // MARK: - Playlist & Lyrics State

    public var playlistFilter: SearchSourceFilter = .all
    public var playlists: [Playlist] = []
    public var playlistErrors: [MusicPlatform: PlaybackError] = [:]
    public var isLoadingPlaylists: Bool = false
    public private(set) var hasLoadedInitialSession: Bool = false

    public private(set) var activeLyricsTrackID: String? = nil
    public private(set) var activeLyricsDocument: ParsedLyricsDocument? = nil
    public private(set) var isLoadingLyrics: Bool = false
    public private(set) var lyricsErrorMessage: String? = nil
    public private(set) var lyricOffsets: [String: TimeInterval] = [:]

    // MARK: - Auth State

    public var authStatuses: [MusicPlatform: AuthStatus] = [
        .netease: .loggedOut,
        .qq: .loggedOut
    ]
    public var lastAuthRefresh: [MusicPlatform: Date] = [:]
    public var refreshingPlatforms: Set<MusicPlatform> = []

    // MARK: - UI Presentation

    public var selectedRootTab: RootTab = .home
    public var isPresentingPlayerSheet: Bool = false
    public var isPresentingProfileSheet: Bool = false
    public var transientToast: String? = nil

    @ObservationIgnored private var hasBootstrapped = false
    @ObservationIgnored private var isRefreshingPlaylistsInFlight = false
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private let qualityBox = QualityPreferenceBox()
    @ObservationIgnored private var recentTrackCancellable: AnyCancellable?
    @ObservationIgnored private var lastRecordedTrackID: String?
    @ObservationIgnored private var lyricsCache: [String: ParsedLyricsDocument] = [:]
    @ObservationIgnored private var lyricsFetchTask: Task<Void, Never>?

    public init(
        keychain: KeychainStore = .shared,
        sourceHub: MusicSourceHub = .shared,
        audioEngine: StreamAudioEngine = .shared,
        sleepTimer: SleepTimerManager = .shared,
        cacheStore: LocalLibraryCacheStore = .shared,
        logger: AppLogger = .shared
    ) {
        self.keychain = keychain
        self.sourceHub = sourceHub
        self.audioEngine = audioEngine
        self.sleepTimer = sleepTimer
        self.cacheStore = cacheStore
        self.lyricsSync = LyricsSyncEngine()
        self.logger = logger
        self.preferredQuality = qualityBox.get()

        if let rawAppearance = UserDefaults.standard.string(forKey: StorageKeys.appearanceMode),
           let parsedAppearance = AppAppearanceMode(rawValue: rawAppearance) {
            self.appearanceMode = parsedAppearance
        } else {
            self.appearanceMode = .system
        }

        if let rawTimer = UserDefaults.standard.string(forKey: StorageKeys.defaultSleepTimerPreset),
           let parsedTimer = DefaultSleepTimerPreset(rawValue: rawTimer) {
            self.defaultSleepTimerPreset = parsedTimer
        } else {
            self.defaultSleepTimerPreset = .min30
        }

        if UserDefaults.standard.object(forKey: StorageKeys.showLyricTranslation) != nil {
            self.showLyricTranslation = UserDefaults.standard.bool(forKey: StorageKeys.showLyricTranslation)
        } else {
            self.showLyricTranslation = true
        }

        self.recentTracks = Self.loadRecentTracks()
        self.searchHistory = Self.loadSearchHistory()
        self.favoriteTrackIDs = Self.loadFavoriteTrackIDs()
        self.lyricOffsets = cacheStore.loadLyricOffsets()
        self.playlists = cacheStore.loadCachedPlaylists(filter: playlistFilter)

        sleepTimer.attach(to: audioEngine)

        let hub = sourceHub
        let qualityStorage = qualityBox
        let fixtureResolver = AudioTestFixtures.makePublicTestResolver()
        audioEngine.configureQualityKeyProvider { qualityStorage.get().rawValue }
        audioEngine.configurePreferredQualityProvider { qualityStorage.get() }
        audioEngine.configureStreamResolver { track in
            if track.rawId.hasPrefix("fixture-") {
                return try await fixtureResolver(track)
            }
            let targetQuality = qualityStorage.get()
            return try await hub.resolvePlayableURL(for: track, preferredQuality: targetQuality)
        }

        let engineRef = audioEngine
        lyricsSync.configure(
            engineTimeProvider: { [weak engineRef] in
                engineRef?.precisePlaybackTime() ?? 0
            },
            seekHandler: { [weak engineRef] target in
                engineRef?.seek(to: target, source: "lyricTap")
            }
        )

        audioEngine.onActivePlaybackStateChanged = { [weak self] isPlaying, time in
            self?.lyricsSync.updatePlaybackState(isActivelyPlaying: isPlaying, engineTime: time)
        }
        audioEngine.onSeekPerformed = { [weak self] time, isPlaying in
            self?.lyricsSync.notifyExternalSeek(to: time, isActivelyPlaying: isPlaying)
        }
        audioEngine.onPeriodicTimeSample = { [weak self] time, isPlaying in
            self?.lyricsSync.ingestPeriodicSample(time, isActivelyPlaying: isPlaying)
        }
        let diskCache = cacheStore
        audioEngine.onSessionPersistenceHint = { snapshot in
            if let snapshot {
                diskCache.savePlaybackSession(snapshot)
            } else {
                diskCache.clearPlaybackSession()
            }
        }

        // Restore last playback queue & progress strictly in `.paused` state (zero auto-play or URL fetch).
        if let savedSession = cacheStore.loadPlaybackSession() {
            audioEngine.restorePausedSession(savedSession)
        }

        self.recentTrackCancellable = audioEngine.snapshotPublisher
            .map(\.currentTrack)
            .removeDuplicates { $0?.id == $1?.id }
            .sink { [weak self] track in
                self?.currentTrackID = track?.id
                guard let track else { return }
                Task { @MainActor [weak self] in
                    self?.recordRecentTrackIfNeeded(track)
                }
            }
    }

    // MARK: - Lifecycle

    /// Silently validates persisted Keychain credentials on app startup and performs SWR playlist refresh.
    public func bootstrap() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        logger.info(
            category: .auth,
            "DualTune bootstrapped; checking persisted platform credentials"
        )
        await refreshAllAuthStatuses()

        // Reconcile local playlist cache against verified accounts; keep stale cache only on transient offline states.
        var invalidatedCache = false
        for platform in MusicPlatform.allCases {
            let status = authStatuses[platform] ?? .loggedOut
            switch status {
            case .loggedOut:
                if cacheStore.loadCachedPlatformPlaylists(for: platform) != nil {
                    cacheStore.clearPlatformCache(for: platform)
                    invalidatedCache = true
                }
            case let .authenticated(account):
                if let cachedAccount = cacheStore.cachedAccountKey(for: platform),
                   cachedAccount != account.userId {
                    cacheStore.clearPlatformCache(for: platform)
                    invalidatedCache = true
                }
            case .expired, .awaitingQRScan, .qrScannedAwaitingConfirm:
                break
            }
        }

        if invalidatedCache {
            hydrateCachedPlaylistsForCurrentFilter()
        }

        let hasAnySession = authStatuses.values.contains { $0.isAuthenticated }
        if hasAnySession {
            await refreshPlaylists(silent: !playlists.isEmpty, force: true)
        }
        hasLoadedInitialSession = true
    }

    // MARK: - Account Profile Convenience

    /// Returns the first authenticated account (used for top-right avatar display).
    public var primaryAuthenticatedAccount: UserAccount? {
        for platform in MusicPlatform.allCases {
            if let account = authStatuses[platform]?.account {
                return account
            }
        }
        return nil
    }

    // MARK: - Search & Playback Actions

    public func performSearch() async {
        let trimmed = searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            searchPlatformErrors = [:]
            return
        }

        recordSearchHistory(trimmed)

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

    public func playNextTrack(_ track: Track) {
        audioEngine.insertNext(track)
        showToast("将在下一首播放：\(track.title)")
    }

    public func enqueueTrack(_ track: Track) {
        audioEngine.enqueue(track)
        showToast("已加入队列：\(track.title)")
    }

    public func seek(to time: TimeInterval) async {
        audioEngine.seek(to: time, source: "coordinator")
    }

    public func selectAudioQuality(_ quality: PreferredAudioQuality, reloadCurrentTrack: Bool = true) {
        guard quality != preferredQuality || reloadCurrentTrack else { return }
        preferredQuality = quality
        audioEngine.invalidatePrefetchCache()
        showToast(reloadCurrentTrack ? "已选择\(quality.displayTitle)" : "下次播放使用\(quality.displayTitle)")
        if reloadCurrentTrack && audioEngine.snapshot.currentTrack != nil {
            audioEngine.reloadCurrentTrackPreservingPosition()
        }
    }

    public func persistPlaybackSession() {
        if let session = audioEngine.currentSessionSnapshot() {
            cacheStore.savePlaybackSession(session)
        }
    }

    func clearCachedLyricsInMemory() {
        lyricsCache.removeAll()
    }

    public func isFavorite(_ track: Track) -> Bool {
        favoriteTrackIDs.contains(track.id)
    }

    public func toggleFavorite(_ track: Track) {
        if favoriteTrackIDs.contains(track.id) {
            favoriteTrackIDs.remove(track.id)
        } else {
            favoriteTrackIDs.insert(track.id)
        }
        UserDefaults.standard.set(Array(favoriteTrackIDs), forKey: StorageKeys.favoriteTrackIDs)
    }

    public func startDefaultSleepTimer() {
        let option = defaultSleepTimerPreset.sleepTimerOption
        sleepTimer.start(option: option)
        showToast("已开启定时关闭：\(option.displayTitle)")
    }

    // MARK: - History Persistence

    public func recordRecentTrack(_ track: Track) {
        var updated = recentTracks.filter { $0.id != track.id }
        updated.insert(track, at: 0)
        if updated.count > 30 {
            updated = Array(updated.prefix(30))
        }
        recentTracks = updated
        if let data = try? JSONEncoder().encode(updated) {
            UserDefaults.standard.set(data, forKey: StorageKeys.recentTracks)
        }
    }

    private func recordRecentTrackIfNeeded(_ track: Track) {
        guard lastRecordedTrackID != track.id else { return }
        lastRecordedTrackID = track.id
        recordRecentTrack(track)
    }

    public func recordSearchHistory(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = searchHistory.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        updated.insert(trimmed, at: 0)
        if updated.count > 12 {
            updated = Array(updated.prefix(12))
        }
        searchHistory = updated
        UserDefaults.standard.set(updated, forKey: StorageKeys.searchHistory)
    }

    public func removeSearchHistory(_ keyword: String) {
        searchHistory.removeAll { $0 == keyword }
        UserDefaults.standard.set(searchHistory, forKey: StorageKeys.searchHistory)
    }

    public func clearSearchHistory() {
        searchHistory.removeAll()
        UserDefaults.standard.removeObject(forKey: StorageKeys.searchHistory)
    }

    private static func loadRecentTracks() -> [Track] {
        guard let data = UserDefaults.standard.data(forKey: StorageKeys.recentTracks),
              let decoded = try? JSONDecoder().decode([Track].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func loadSearchHistory() -> [String] {
        UserDefaults.standard.stringArray(forKey: StorageKeys.searchHistory) ?? []
    }

    private static func loadFavoriteTrackIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: StorageKeys.favoriteTrackIDs) ?? [])
    }

    // MARK: - Playlists

    public func hydrateCachedPlaylistsForCurrentFilter() {
        let cached = cacheStore.loadCachedPlaylists(filter: playlistFilter)
        if cached != playlists {
            playlists = cached
        }
    }

    public func refreshPlaylists(silent: Bool = false, force: Bool = false) async {
        if isRefreshingPlaylistsInFlight && !force {
            return
        }
        isRefreshingPlaylistsInFlight = true
        defer { isRefreshingPlaylistsInFlight = false }

        let shouldShowSpinner = !silent || playlists.isEmpty
        if shouldShowSpinner {
            isLoadingPlaylists = true
        }
        defer {
            if shouldShowSpinner {
                isLoadingPlaylists = false
            }
        }

        let outcome = await sourceHub.fetchUserPlaylists(filter: playlistFilter)
        let queriedPlatforms = playlistFilter.targetPlatforms

        var mergedByPlatform: [Playlist] = []
        for platform in queriedPlatforms {
            if outcome.platformErrors[platform] == nil {
                let freshForPlatform = outcome.playlists.filter { $0.platform == platform }
                let accountKey = authStatuses[platform]?.account?.userId
                cacheStore.savePlaylists(freshForPlatform, for: platform, accountKey: accountKey)
                mergedByPlatform.append(contentsOf: freshForPlatform)
            } else if let cachedForPlatform = cacheStore.loadCachedPlatformPlaylists(for: platform) {
                // Retain cached playlists when offline or encountering transient API errors.
                mergedByPlatform.append(contentsOf: cachedForPlatform.playlists)
            }
        }

        mergedByPlatform.sort { lhs, rhs in
            if lhs.isLikedPlaylist != rhs.isLikedPlaylist {
                return lhs.isLikedPlaylist
            }
            return false
        }

        if mergedByPlatform != playlists {
            playlists = mergedByPlatform
        }

        if silent && !mergedByPlatform.isEmpty {
            playlistErrors = [:]
        } else {
            playlistErrors = outcome.platformErrors
        }
    }

    public func dismissPlaylistError(for platform: MusicPlatform) {
        playlistErrors.removeValue(forKey: platform)
    }

    public func cachedTracks(for playlist: Playlist) -> [Track]? {
        cacheStore.loadCachedTracks(for: playlist)
    }

    public func fetchTracks(for playlist: Playlist) async throws -> [Track] {
        let fresh = try await sourceHub.fetchPlaylistTracks(playlist: playlist)
        cacheStore.saveTracks(fresh, for: playlist)
        return fresh
    }

    // MARK: - Per-Track Lyric Offset Fine-Tuning

    /// Positive offset advances lyrics earlier relative to playback clock ("提前"); negative delays lyrics ("延后").
    public func lyricOffset(for trackID: String?) -> TimeInterval {
        guard let trackID else { return 0 }
        return lyricOffsets[trackID] ?? 0
    }

    public func adjustLyricOffset(for trackID: String, delta: TimeInterval) {
        let raw = (lyricOffsets[trackID] ?? 0) + delta
        let clamped = min(max(raw, -10.0), 10.0)
        let rounded = (clamped * 10.0).rounded() / 10.0
        if abs(rounded) < 0.05 {
            lyricOffsets.removeValue(forKey: trackID)
        } else {
            lyricOffsets[trackID] = rounded
        }
        cacheStore.saveLyricOffsets(lyricOffsets)
        if trackID == activeLyricsTrackID {
            lyricsSync.updateLyricOffset(lyricOffset(for: trackID), engineTime: audioEngine.precisePlaybackTime())
        }
        showToast("歌词时间微调：\(formattedLyricOffset(for: trackID))")
    }

    public func resetLyricOffset(for trackID: String) {
        lyricOffsets.removeValue(forKey: trackID)
        cacheStore.saveLyricOffsets(lyricOffsets)
        if trackID == activeLyricsTrackID {
            lyricsSync.updateLyricOffset(0, engineTime: audioEngine.precisePlaybackTime())
        }
        showToast("歌词时间微调已恢复默认 (0.0s)")
    }

    public func formattedLyricOffset(for trackID: String?) -> String {
        let value = lyricOffset(for: trackID)
        if abs(value) < 0.05 {
            return "0.0s"
        }
        return value > 0 ? String(format: "+%.1fs", value) : String(format: "%.1fs", value)
    }

    private func syncLyricsEngine(trackID: String?, document: ParsedLyricsDocument?) {
        lyricsSync.updateDocument(
            document,
            trackID: trackID,
            lyricOffset: lyricOffset(for: trackID),
            engineTime: audioEngine.precisePlaybackTime(),
            isActivelyPlaying: audioEngine.isActivelyPlayingAudio
        )
    }

    // MARK: - Lyrics Loading & Caching

    public func loadLyricsIfNeeded(for track: Track?, forceReload: Bool = false) {
        lyricsFetchTask?.cancel()
        lyricsErrorMessage = nil

        guard let track else {
            activeLyricsTrackID = nil
            activeLyricsDocument = nil
            isLoadingLyrics = false
            syncLyricsEngine(trackID: nil, document: nil)
            return
        }

        activeLyricsTrackID = track.id

        if track.rawId.hasPrefix("fixture-") {
            isLoadingLyrics = false
            let doc = ParsedLyricsDocument(lines: [], kind: .empty, hasTranslation: false, sourceSummary: "测试流")
            activeLyricsDocument = doc
            syncLyricsEngine(trackID: track.id, document: doc)
            return
        }

        if !forceReload, let cached = lyricsCache[track.id] {
            isLoadingLyrics = false
            activeLyricsDocument = cached
            syncLyricsEngine(trackID: track.id, document: cached)
            return
        }

        if !forceReload, let diskCached = cacheStore.loadCachedLyrics(forTrackID: track.id) {
            lyricsCache[track.id] = diskCached
            isLoadingLyrics = false
            activeLyricsDocument = diskCached
            syncLyricsEngine(trackID: track.id, document: diskCached)
            return
        }

        if !forceReload, let embeddedPayload = track.lyrics {
            let parsed = LyricsParserService.parse(embeddedPayload)
            if !parsed.lines.isEmpty || parsed.kind == .instrumental {
                lyricsCache[track.id] = parsed
                cacheStore.saveLyrics(parsed, forTrackID: track.id)
                isLoadingLyrics = false
                activeLyricsDocument = parsed
                syncLyricsEngine(trackID: track.id, document: parsed)
                return
            }
        }

        activeLyricsDocument = nil
        isLoadingLyrics = true
        syncLyricsEngine(trackID: track.id, document: nil)

        lyricsFetchTask = Task { [weak self] in
            guard let self else { return }
            do {
                let payload = try await sourceHub.fetchLyrics(for: track)
                guard !Task.isCancelled else { return }
                let parsed = LyricsParserService.parse(payload)
                self.lyricsCache[track.id] = parsed
                if !parsed.lines.isEmpty || parsed.kind == .instrumental {
                    self.cacheStore.saveLyrics(parsed, forTrackID: track.id)
                }
                if self.activeLyricsTrackID == track.id {
                    self.activeLyricsDocument = parsed
                    self.isLoadingLyrics = false
                    self.lyricsErrorMessage = nil
                    self.syncLyricsEngine(trackID: track.id, document: parsed)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if self.activeLyricsTrackID == track.id {
                    self.isLoadingLyrics = false
                    self.lyricsErrorMessage = error.localizedDescription
                }
            }
        }
    }

    public func playPlaylistTracks(_ tracks: [Track], startIndex: Int = 0) {
        guard !tracks.isEmpty else { return }
        audioEngine.play(tracks: tracks, startIndex: startIndex)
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
        cacheStore.clearPlatformCache(for: platform)
        audioEngine.invalidatePrefetchCache()
        hydrateCachedPlaylistsForCurrentFilter()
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
        cacheStore.clearPlatformCache(for: platform)
        await refreshAuthStatus(for: platform)
        if authStatuses[platform]?.isAuthenticated == true {
            await refreshPlaylists(silent: true)
        } else {
            hydrateCachedPlaylistsForCurrentFilter()
        }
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
