import Foundation

/// Standardized audio quality tiers across music platforms.
public enum AudioQuality: String, Codable, CaseIterable, Comparable, Sendable {
    case trial
    case standard
    case higher
    case exhigh
    case lossless
    case hiRes

    /// Numeric rank used for sorting and quality comparisons.
    public var rank: Int {
        switch self {
        case .trial:
            return 0
        case .standard:
            return 1
        case .higher:
            return 2
        case .exhigh:
            return 3
        case .lossless:
            return 4
        case .hiRes:
            return 5
        }
    }

    public static func < (lhs: AudioQuality, rhs: AudioQuality) -> Bool {
        lhs.rank < rhs.rank
    }

    public var displayLabel: String {
        switch self {
        case .trial:
            return "试听"
        case .standard:
            return "标准"
        case .higher:
            return "较高"
        case .exhigh:
            return "HQ"
        case .lossless:
            return "SQ"
        case .hiRes:
            return "Hi-Res"
        }
    }
}

/// User-configured target audio quality preference persisted in `UserDefaults`.
public enum PreferredAudioQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case autoHighest
    case lossless
    case high
    case standard

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .autoHighest:
            return "自动最高"
        case .lossless:
            return "无损 FLAC"
        case .high:
            return "高品质 320k"
        case .standard:
            return "标准 128k"
        }
    }

    public var shortLabel: String {
        switch self {
        case .autoHighest:
            return "自动"
        case .lossless:
            return "无损"
        case .high:
            return "320k"
        case .standard:
            return "128k"
        }
    }

    public var detailDescription: String {
        switch self {
        case .autoHighest:
            return "优先请求平台最高可用音质，无权限或无该档位时自动向下兼容"
        case .lossless:
            return "优先无损 FLAC，无该档位时自动降级至 320k / 128k"
        case .high:
            return "从 320k 高品质起跳，节省流量并保持清晰度"
        case .standard:
            return "固定从 128k 标准音质起跳，加载最快、最省流量"
        }
    }
}

/// Lyric container carrying raw YRC/QRC/LRC payloads and translation strings.
public struct LyricPayload: Hashable, Codable, Sendable {
    public let originalLRC: String?
    public let translatedLRC: String?
    public let wordByWordRaw: String?
    public let isInstrumental: Bool
    public let formatHint: String?

    public init(
        originalLRC: String? = nil,
        translatedLRC: String? = nil,
        wordByWordRaw: String? = nil,
        isInstrumental: Bool = false,
        formatHint: String? = nil
    ) {
        self.originalLRC = originalLRC
        self.translatedLRC = translatedLRC
        self.wordByWordRaw = wordByWordRaw
        self.isInstrumental = isInstrumental
        self.formatHint = formatHint
    }
}

/// Unified domain model representing a track from any supported music source.
public struct Track: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let platform: MusicPlatform
    public let rawId: String
    public let title: String
    public let artists: [String]
    public let album: String
    public let coverURL: URL?
    public let duration: TimeInterval
    public let availableQuality: AudioQuality
    public let isTrial: Bool
    public let requiresVIP: Bool
    public let lyrics: LyricPayload?

    /// Opaque adapter-specific hints (e.g., QQ `mediaMid`/`songId`) strictly for the originating adapter.
    /// UI and audio engine layers must never inspect or parse this dictionary.
    public let adapterOpaqueMeta: [String: String]

    public init(
        platform: MusicPlatform,
        rawId: String,
        title: String,
        artists: [String],
        album: String,
        coverURL: URL? = nil,
        duration: TimeInterval = 0,
        availableQuality: AudioQuality = .standard,
        isTrial: Bool = false,
        requiresVIP: Bool = false,
        lyrics: LyricPayload? = nil,
        adapterOpaqueMeta: [String: String] = [:]
    ) {
        self.id = "\(platform.rawValue):\(rawId)"
        self.platform = platform
        self.rawId = rawId
        self.title = title
        self.artists = artists
        self.album = album
        self.coverURL = coverURL
        self.duration = max(0, duration)
        self.availableQuality = availableQuality
        self.isTrial = isTrial
        self.requiresVIP = requiresVIP
        self.lyrics = lyrics
        self.adapterOpaqueMeta = adapterOpaqueMeta
    }

    public var artistDisplay: String {
        let joined = artists
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " / ")
        return joined.isEmpty ? "未知歌手" : joined
    }

    public var formattedDuration: String {
        guard duration.isFinite, duration > 0 else { return "00:00" }
        let totalSeconds = Int(duration.rounded(.down))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

/// Resolved direct audio stream returned by an adapter for playback.
public struct PlayableStream: Hashable, Codable, Sendable {
    public let trackID: String
    public let platform: MusicPlatform
    public let url: URL
    public let quality: AudioQuality
    public let isTrial: Bool
    public let bitrateKbps: Int?
    public let fileExtension: String?
    public let contentLengthBytes: Int64?
    public let expiresAt: Date?
    public let requestHeaders: [String: String]

    public init(
        trackID: String,
        platform: MusicPlatform,
        url: URL,
        quality: AudioQuality,
        isTrial: Bool,
        bitrateKbps: Int? = nil,
        fileExtension: String? = nil,
        contentLengthBytes: Int64? = nil,
        expiresAt: Date? = nil,
        requestHeaders: [String: String] = [:]
    ) {
        self.trackID = trackID
        self.platform = platform
        self.url = url
        self.quality = quality
        self.isTrial = isTrial
        self.bitrateKbps = bitrateKbps
        self.fileExtension = fileExtension
        self.contentLengthBytes = contentLengthBytes
        self.expiresAt = expiresAt
        self.requestHeaders = requestHeaders
    }

    public var isExpired: Bool {
        guard let expiresAt else { return false }
        return Date() >= expiresAt
    }

    public var hostForLogging: String {
        url.host ?? "unknown-host"
    }
}
