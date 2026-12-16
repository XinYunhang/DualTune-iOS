import Combine
import Foundation
import OSLog

/// First-class dual-channel diagnostic logger writing to both `OSLog` and a rotating JSONL ring file.
/// All sensitive credentials are automatically redacted by `LogRedactor` prior to emission.
public final class AppLogger: ObservableObject, @unchecked Sendable {
    public static let shared = AppLogger()

    public static let maxMemoryEntries = 2_000
    public static let maxFileSizeBytes: UInt64 = 2 * 1024 * 1024
    public static let maxRetainedLinesOnDisk = 2_000

    /// Live log stream observed by the in-app Log Console tab.
    @MainActor @Published public private(set) var entries: [LogEntry] = []

    private let subsystem: String
    private let ioQueue = DispatchQueue(label: "com.dualtune.logger.io", qos: .utility)
    private let logDirectoryURL: URL
    private let activeLogFileURL: URL
    private let rotatedLogFileURL: URL

    private var ringBuffer: [LogEntry] = []
    private var osLoggers: [LogCategory: Logger] = [:]

    public init(logDirectory: URL? = nil) {
        self.subsystem = Bundle.main.bundleIdentifier ?? "com.dualtune.player"

        let resolvedDirectory: URL
        if let logDirectory {
            resolvedDirectory = logDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            resolvedDirectory = appSupport
                .appendingPathComponent("DualTune", isDirectory: true)
                .appendingPathComponent("Logs", isDirectory: true)
        }

        self.logDirectoryURL = resolvedDirectory
        self.activeLogFileURL = resolvedDirectory.appendingPathComponent("dualtune.log", isDirectory: false)
        self.rotatedLogFileURL = resolvedDirectory.appendingPathComponent("dualtune.prev.log", isDirectory: false)

        for category in LogCategory.allCases {
            osLoggers[category] = Logger(subsystem: subsystem, category: category.rawValue)
        }

        ioQueue.async { [weak self] in
            self?.bootstrapStorageAndLoadHistory()
        }
    }

    // MARK: - Core Logging API

    public func log(
        _ level: LogLevel,
        category: LogCategory,
        _ message: String,
        metadata: [String: String] = [:],
        file: String = #fileID,
        line: Int = #line
    ) {
        let safeMessage = LogRedactor.redact(message)
        let safeMetadata = LogRedactor.redactMetadata(metadata)
        let entry = LogEntry(
            level: level,
            category: category,
            message: safeMessage,
            metadata: safeMetadata,
            sourceFile: file,
            line: line
        )

        ioQueue.async { [weak self] in
            self?.recordEntryOnQueue(entry)
        }
    }

    public func debug(
        category: LogCategory,
        _ message: String,
        metadata: [String: String] = [:],
        file: String = #fileID,
        line: Int = #line
    ) {
        log(.debug, category: category, message, metadata: metadata, file: file, line: line)
    }

    public func info(
        category: LogCategory,
        _ message: String,
        metadata: [String: String] = [:],
        file: String = #fileID,
        line: Int = #line
    ) {
        log(.info, category: category, message, metadata: metadata, file: file, line: line)
    }

    public func warn(
        category: LogCategory,
        _ message: String,
        metadata: [String: String] = [:],
        file: String = #fileID,
        line: Int = #line
    ) {
        log(.warn, category: category, message, metadata: metadata, file: file, line: line)
    }

    public func error(
        category: LogCategory,
        _ message: String,
        metadata: [String: String] = [:],
        file: String = #fileID,
        line: Int = #line
    ) {
        log(.error, category: category, message, metadata: metadata, file: file, line: line)
    }

    // MARK: - Structured Instrumentation Helpers

    /// Records upstream HTTP request/response diagnostics (endpoint, HTTP code, latency, business code).
    public func logNetwork(
        category: LogCategory,
        method: String,
        endpoint: String,
        statusCode: Int?,
        durationMs: Int,
        businessCode: Int? = nil,
        message: String? = nil,
        responseSnippet: String? = nil,
        file: String = #fileID,
        line: Int = #line
    ) {
        var meta: [String: String] = [
            "method": method.uppercased(),
            "endpoint": endpoint,
            "durationMs": "\(durationMs)"
        ]
        if let statusCode {
            meta["http"] = "\(statusCode)"
        }
        if let businessCode {
            meta["bizCode"] = "\(businessCode)"
        }
        if let responseSnippet, !responseSnippet.isEmpty {
            let trimmed = String(responseSnippet.prefix(320))
            meta["snippet"] = trimmed
        }

        let isSuccessHTTP = statusCode.map { (200...299).contains($0) } ?? false
        let level: LogLevel = isSuccessHTTP ? .info : .warn
        let summary = message ?? "HTTP \(method.uppercased()) \(endpoint)"
        log(level, category: category, summary, metadata: meta, file: file, line: line)
    }

    /// Records resolved playable audio stream details (host domain, quality tier, trial flag, bitrate).
    public func logStreamResolution(
        category: LogCategory,
        track: Track,
        stream: PlayableStream,
        durationMs: Int,
        file: String = #fileID,
        line: Int = #line
    ) {
        var meta: [String: String] = [
            "trackId": track.id,
            "title": track.title,
            "host": stream.hostForLogging,
            "quality": stream.quality.displayLabel,
            "isTrial": stream.isTrial ? "true" : "false",
            "durationMs": "\(durationMs)"
        ]
        if let bitrateKbps = stream.bitrateKbps {
            meta["kbps"] = "\(bitrateKbps)"
        }
        if let ext = stream.fileExtension {
            meta["ext"] = ext
        }
        if let expiresAt = stream.expiresAt {
            meta["ttlSec"] = "\(Int(expiresAt.timeIntervalSinceNow))"
        }

        let level: LogLevel = stream.isTrial ? .warn : .info
        let msg = stream.isTrial
            ? "Resolved trial stream (30s preview)"
            : "Resolved full playable stream"
        log(level, category: category, msg, metadata: meta, file: file, line: line)
    }

    /// Records AVPlayer / AVPlayerItem state transitions and extracts nested `NSError` details.
    public func logPlayerEvent(
        event: String,
        trackID: String? = nil,
        detail: String? = nil,
        nsError: NSError? = nil,
        file: String = #fileID,
        line: Int = #line
    ) {
        var meta: [String: String] = ["event": event]
        if let trackID {
            meta["trackId"] = trackID
        }
        if let detail, !detail.isEmpty {
            meta["detail"] = detail
        }
        if let nsError {
            meta["errDomain"] = nsError.domain
            meta["errCode"] = "\(nsError.code)"
            meta["errDesc"] = nsError.localizedDescription
            if let underlying = Self.extractUnderlyingErrorSummary(from: nsError) {
                meta["underlying"] = underlying
            }
        }

        let level: LogLevel = nsError == nil ? .info : .error
        let msg = nsError == nil ? "Player event: \(event)" : "Player failure: \(event)"
        log(level, category: .audio, msg, metadata: meta, file: file, line: line)
    }

    /// Records native encryption / signature lifecycle diagnostics without exposing secret material.
    public func logCrypto(
        category: LogCategory = .crypto,
        algorithm: String,
        stage: String,
        success: Bool,
        detail: String? = nil,
        file: String = #fileID,
        line: Int = #line
    ) {
        var meta: [String: String] = [
            "algo": algorithm,
            "stage": stage,
            "ok": success ? "true" : "false"
        ]
        if let detail, !detail.isEmpty {
            meta["detail"] = detail
        }
        log(
            success ? .debug : .error,
            category: category,
            success ? "\(algorithm) \(stage) ok" : "\(algorithm) \(stage) failed",
            metadata: meta,
            file: file,
            line: line
        )
    }

    // MARK: - Query, Export & Clear

    /// Returns thread-safe filtered log entries matching category, minimum level, and search keyword.
    public func filteredEntries(
        category: LogCategory? = nil,
        minLevel: LogLevel? = nil,
        exactLevel: LogLevel? = nil,
        keyword: String = ""
    ) -> [LogEntry] {
        let snapshot = ioQueue.sync { ringBuffer }
        return Self.filter(
            snapshot,
            category: category,
            minLevel: minLevel,
            exactLevel: exactLevel,
            keyword: keyword
        )
    }

    /// Helper for filtering an existing `@MainActor` entry array directly inside SwiftUI views.
    public static func filter(
        _ source: [LogEntry],
        category: LogCategory? = nil,
        minLevel: LogLevel? = nil,
        exactLevel: LogLevel? = nil,
        keyword: String = ""
    ) -> [LogEntry] {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return source.filter { entry in
            if let category, entry.category != category {
                return false
            }
            if let exactLevel, entry.level != exactLevel {
                return false
            }
            if let minLevel, entry.level < minLevel {
                return false
            }
            if !trimmedKeyword.isEmpty {
                return entry.formattedLine.lowercased().contains(trimmedKeyword)
            }
            return true
        }
    }

    /// Formats filtered entries into a shareable diagnostic log text block.
    public func exportPlainText(
        category: LogCategory? = nil,
        minLevel: LogLevel? = nil,
        exactLevel: LogLevel? = nil,
        keyword: String = ""
    ) -> String {
        let matched = filteredEntries(
            category: category,
            minLevel: minLevel,
            exactLevel: exactLevel,
            keyword: keyword
        )
        let header = [
            "=== DualTune Diagnostic Log ===",
            "ExportedAt: \(Date().ISO8601Format())",
            "EntryCount: \(matched.count)",
            "==============================="
        ].joined(separator: "\n")

        guard !matched.isEmpty else {
            return "\(header)\n(empty)"
        }
        let body = matched.map(\.formattedLine).joined(separator: "\n")
        return "\(header)\n\(body)\n"
    }

    /// Writes filtered logs to a temporary `.log` file suitable for SwiftUI `ShareLink`.
    public func prepareExportFileURL(
        category: LogCategory? = nil,
        minLevel: LogLevel? = nil,
        exactLevel: LogLevel? = nil,
        keyword: String = ""
    ) throws -> URL {
        let content = exportPlainText(
            category: category,
            minLevel: minLevel,
            exactLevel: exactLevel,
            keyword: keyword
        )
        let stamp = Self.formatExportStamp(Date())
        let exportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DualTune-\(stamp).log", isDirectory: false)
        try content.write(to: exportURL, atomically: true, encoding: .utf8)
        return exportURL
    }

    /// Clears all in-memory and persisted ring log entries.
    public func clearLogs() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.ringBuffer.removeAll(keepingCapacity: false)
            try? FileManager.default.removeItem(at: self.activeLogFileURL)
            try? FileManager.default.removeItem(at: self.rotatedLogFileURL)
            FileManager.default.createFile(atPath: self.activeLogFileURL.path, contents: nil)

            Task { @MainActor [weak self] in
                self?.entries = []
            }
        }
    }

    // MARK: - Internal Storage & Formatting

    private func bootstrapStorageAndLoadHistory() {
        do {
            try FileManager.default.createDirectory(
                at: logDirectoryURL,
                withIntermediateDirectories: true
            )
            if !FileManager.default.fileExists(atPath: activeLogFileURL.path) {
                FileManager.default.createFile(atPath: activeLogFileURL.path, contents: nil)
            }
        } catch {
            osLoggers[.auth]?.error("Failed to prepare log directory: \(error.localizedDescription, privacy: .public)")
        }

        var loaded: [LogEntry] = []
        loaded.append(contentsOf: readEntries(from: rotatedLogFileURL))
        loaded.append(contentsOf: readEntries(from: activeLogFileURL))

        if loaded.count > Self.maxMemoryEntries {
            loaded = Array(loaded.suffix(Self.maxMemoryEntries))
        }
        ringBuffer = loaded

        let initialSnapshot = loaded
        Task { @MainActor [weak self] in
            self?.entries = initialSnapshot
        }
    }

    private func recordEntryOnQueue(_ entry: LogEntry) {
        emitToOSLog(entry)

        ringBuffer.append(entry)
        if ringBuffer.count > Self.maxMemoryEntries {
            ringBuffer.removeFirst(ringBuffer.count - Self.maxMemoryEntries)
        }

        appendEntryToDisk(entry)

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.entries.append(entry)
            if self.entries.count > Self.maxMemoryEntries {
                self.entries.removeFirst(self.entries.count - Self.maxMemoryEntries)
            }
        }
    }

    private func emitToOSLog(_ entry: LogEntry) {
        let logger = osLoggers[entry.category] ?? Logger(subsystem: subsystem, category: entry.category.rawValue)
        let text = entry.formattedLine
        switch entry.level {
        case .debug:
            logger.debug("\(text, privacy: .public)")
        case .info:
            logger.info("\(text, privacy: .public)")
        case .warn:
            logger.notice("\(text, privacy: .public)")
        case .error:
            logger.error("\(text, privacy: .public)")
        }
    }

    private func appendEntryToDisk(_ entry: LogEntry) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard var data = try? encoder.encode(entry) else { return }
        data.append(0x0A) // newline

        rotateIfNeeded(incomingBytes: UInt64(data.count))

        if !FileManager.default.fileExists(atPath: activeLogFileURL.path) {
            FileManager.default.createFile(atPath: activeLogFileURL.path, contents: nil)
        }

        guard let handle = try? FileHandle(forWritingTo: activeLogFileURL) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Avoid recursive logging on disk I/O errors; report directly to OSLog.
            osLoggers[.audio]?.error("Disk log write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func rotateIfNeeded(incomingBytes: UInt64) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: activeLogFileURL.path),
              let fileSize = attributes[.size] as? UInt64 else {
            return
        }

        if fileSize + incomingBytes >= Self.maxFileSizeBytes {
            try? FileManager.default.removeItem(at: rotatedLogFileURL)
            try? FileManager.default.moveItem(at: activeLogFileURL, to: rotatedLogFileURL)
            FileManager.default.createFile(atPath: activeLogFileURL.path, contents: nil)
        } else if ringBuffer.count >= Self.maxRetainedLinesOnDisk && fileSize > Self.maxFileSizeBytes / 2 {
            // Compact oversized active file while preserving the most recent in-memory ring.
            rewriteActiveFileFromRingBuffer()
        }
    }

    private func rewriteActiveFileFromRingBuffer() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        var payload = Data()
        for entry in ringBuffer.suffix(Self.maxRetainedLinesOnDisk) {
            if let encoded = try? encoder.encode(entry) {
                payload.append(encoded)
                payload.append(0x0A)
            }
        }
        try? payload.write(to: activeLogFileURL, options: .atomic)
    }

    private func readEntries(from fileURL: URL) -> [LogEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let lines = content.split(separator: "\n", omittingEmptySubsequences: true)
        var parsed: [LogEntry] = []
        parsed.reserveCapacity(min(lines.count, Self.maxMemoryEntries))

        for line in lines.suffix(Self.maxMemoryEntries) {
            if let data = line.data(using: .utf8),
               let entry = try? decoder.decode(LogEntry.self, from: data) {
                parsed.append(entry)
            }
        }
        return parsed
    }

    private static func extractUnderlyingErrorSummary(from error: NSError, depth: Int = 0) -> String? {
        guard depth < 4,
              let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError else {
            return nil
        }
        let current = "\(underlying.domain)#\(underlying.code): \(underlying.localizedDescription)"
        if let nested = extractUnderlyingErrorSummary(from: underlying, depth: depth + 1) {
            return "\(current) -> \(nested)"
        }
        return current
    }

    private static func formatExportStamp(_ date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02d-%02d%02d%02d",
            c.year ?? 0,
            c.month ?? 0,
            c.day ?? 0,
            c.hour ?? 0,
            c.minute ?? 0,
            c.second ?? 0
        )
    }
}
