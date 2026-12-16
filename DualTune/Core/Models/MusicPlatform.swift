import Foundation

/// Supported upstream music platforms for DualTune Phase 1.
public enum MusicPlatform: String, Codable, CaseIterable, Identifiable, Sendable {
    case netease
    case qq

    public var id: String { rawValue }

    /// Full localized platform name for UI and error messages.
    public var displayName: String {
        switch self {
        case .netease:
            return "网易云音乐"
        case .qq:
            return "QQ 音乐"
        }
    }

    /// Compact badge tag used in track rows and logs.
    public var shortTag: String {
        switch self {
        case .netease:
            return "NCM"
        case .qq:
            return "QQ"
        }
    }

    /// Corresponding structured log category for platform adapter requests.
    public var logCategory: LogCategory {
        switch self {
        case .netease:
            return .netease
        case .qq:
            return .qqMusic
        }
    }
}

/// Filter option for aggregated or single-platform search.
public enum SearchSourceFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case netease
    case qq

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all:
            return "全部"
        case .netease:
            return "网易云"
        case .qq:
            return "QQ 音乐"
        }
    }

    public var targetPlatforms: [MusicPlatform] {
        switch self {
        case .all:
            return [.netease, .qq]
        case .netease:
            return [.netease]
        case .qq:
            return [.qq]
        }
    }
}
