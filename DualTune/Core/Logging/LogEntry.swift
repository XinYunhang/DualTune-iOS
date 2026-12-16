import Foundation

/// Structured diagnostic categories required across all DualTune subsystems.
public enum LogCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case auth = "Auth"
    case netease = "NetEase"
    case qqMusic = "QQMusic"
    case crypto = "Crypto"
    case audio = "Audio"
    case sleepTimer = "SleepTimer"

    public var id: String { rawValue }

    /// Bracketed category prefix rendered in logs.
    public var tag: String {
        "[\(rawValue)]"
    }
}

/// Severity levels ordered from most verbose to critical failures.
public enum LogLevel: Int, Codable, CaseIterable, Comparable, Identifiable, Sendable {
    case debug = 0
    case info = 1
    case warn = 2
    case error = 3

    public var id: Int { rawValue }

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .debug:
            return "DEBUG"
        case .info:
            return "INFO"
        case .warn:
            return "WARN"
        case .error:
            return "ERROR"
        }
    }
}

/// Immutable structured log record stored in memory, OSLog, and disk ring files.
public struct LogEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let level: LogLevel
    public let category: LogCategory
    public let message: String
    public let metadata: [String: String]
    public let sourceFile: String
    public let line: Int

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        level: LogLevel,
        category: LogCategory,
        message: String,
        metadata: [String: String] = [:],
        sourceFile: String,
        line: Int
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
        self.metadata = metadata
        self.sourceFile = sourceFile
        self.line = line
    }

    /// Single-line formatted text used in the in-app log console and exported `.log` files.
    public var formattedLine: String {
        let timeText = Self.formatTimestamp(timestamp)
        let base = "\(timeText) [\(level.label)] \(category.tag) \(message)"
        guard !metadata.isEmpty else {
            return base
        }
        let sortedPairs = metadata.keys.sorted().compactMap { key -> String? in
            guard let value = metadata[key] else { return nil }
            return "\(key)=\(value)"
        }
        guard !sortedPairs.isEmpty else {
            return base
        }
        return "\(base) | \(sortedPairs.joined(separator: " "))"
    }

    /// Short file basename extracted from `#fileID` or path for compact inspection.
    public var sourceBasename: String {
        (sourceFile as NSString).lastPathComponent
    }

    private static func formatTimestamp(_ date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let components = cal.dateComponents(
            [.year, .month, .day, .hour, .minute, .second, .nanosecond],
            from: date
        )
        let ms = (components.nanosecond ?? 0) / 1_000_000
        return String(
            format: "%04d-%02d-%02d %02d:%02d:%02d.%03d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0,
            components.hour ?? 0,
            components.minute ?? 0,
            components.second ?? 0,
            ms
        )
    }
}
