// Adapted from aviwad/LyricFever (https://github.com/aviwad/LyricFever)
// MIT License — Copyright (c) 2024 Avi Wadhwa

import Foundation

/// Word-by-word (or CJK character) timing span in seconds within a `TimedLyricLine`.
public struct TimedLyricWord: Hashable, Codable, Sendable {
    public let text: String
    public let startTime: TimeInterval
    public let duration: TimeInterval

    public var endTime: TimeInterval {
        startTime + max(0.02, duration)
    }

    public init(text: String, startTime: TimeInterval, duration: TimeInterval) {
        self.text = text
        self.startTime = max(0, startTime)
        self.duration = max(0, duration)
    }
}

/// Single parsed lyric line with optional translation and word-by-word spans.
public struct TimedLyricLine: Identifiable, Hashable, Codable, Sendable {
    public let id: Int
    public let startTime: TimeInterval
    public var endTime: TimeInterval
    public let text: String
    public var translation: String?
    public let words: [TimedLyricWord]?

    public init(
        id: Int,
        startTime: TimeInterval,
        endTime: TimeInterval,
        text: String,
        translation: String? = nil,
        words: [TimedLyricWord]? = nil
    ) {
        self.id = id
        self.startTime = max(0, startTime)
        self.endTime = max(startTime, endTime)
        self.text = text
        self.translation = translation
        self.words = words
    }
}

/// Classification of a fetched lyric document.
public enum LyricKind: String, Codable, Sendable {
    case wordByWord
    case lineByLine
    case instrumental
    case empty
}

/// Parsed and translation-aligned lyrics document ready for rendering.
public struct ParsedLyricsDocument: Hashable, Codable, Sendable {
    public let lines: [TimedLyricLine]
    public let kind: LyricKind
    public let hasTranslation: Bool
    public let sourceSummary: String

    public init(
        lines: [TimedLyricLine],
        kind: LyricKind,
        hasTranslation: Bool,
        sourceSummary: String
    ) {
        self.lines = lines
        self.kind = kind
        self.hasTranslation = hasTranslation
        self.sourceSummary = sourceSummary
    }
}
