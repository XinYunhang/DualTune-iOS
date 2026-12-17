import Foundation

/// Pure-Foundation parser transforming NetEase YRC / QQ QRC / LRC + translation payloads
/// into unified `ParsedLyricsDocument` timelines (with bilingual matching inspired by Lyricify-Lyrics-Helper).
enum LyricsParserService {
    private static let instrumentalMarkers = [
        "纯音乐，请欣赏",
        "此歌曲为没有填词的纯音乐",
        "pure music",
        "instrumental"
    ]

    static func parse(_ payload: LyricPayload) -> ParsedLyricsDocument {
        if payload.isInstrumental {
            return ParsedLyricsDocument(lines: [], kind: .instrumental, hasTranslation: false, sourceSummary: "纯音乐")
        }

        var primaryLines: [TimedLyricLine] = []
        var kind: LyricKind = .empty
        var summary = "无歌词"

        // 1. Prefer word-by-word YRC / QRC when available.
        if let rawWord = payload.wordByWordRaw?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawWord.isEmpty {
            let hint = payload.formatHint?.lowercased()
            if hint == "qrc" {
                primaryLines = QQMusicQrcDecoder.parseLyricLines(from: rawWord)
                if !primaryLines.isEmpty {
                    kind = .wordByWord
                    summary = "QRC 逐字"
                }
            } else {
                primaryLines = NetEaseYrcParser.parseLyricLines(from: rawWord)
                if primaryLines.isEmpty {
                    primaryLines = QQMusicQrcDecoder.parseLyricLines(from: rawWord)
                    if !primaryLines.isEmpty {
                        kind = .wordByWord
                        summary = "QRC 逐字"
                    }
                } else {
                    kind = .wordByWord
                    summary = "YRC 逐字"
                }
            }
        }

        // 2. Fallback to line-by-line LRC.
        if primaryLines.isEmpty,
           let rawLRC = payload.originalLRC?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawLRC.isEmpty {
            let lrcLines = parseLRCLines(rawLRC)
            if !lrcLines.isEmpty {
                primaryLines = lrcLines
                kind = .lineByLine
                summary = "LRC 逐行"
            }
        }

        if primaryLines.isEmpty {
            let combinedRaw = ((payload.originalLRC ?? "") + "\n" + (payload.wordByWordRaw ?? "")).lowercased()
            if instrumentalMarkers.contains(where: { combinedRaw.contains($0.lowercased()) }) {
                return ParsedLyricsDocument(lines: [], kind: .instrumental, hasTranslation: false, sourceSummary: "纯音乐")
            }
            return ParsedLyricsDocument(lines: [], kind: .empty, hasTranslation: false, sourceSummary: "无歌词")
        }

        // Detect single-line instrumental notices returned inside LRC/YRC payloads.
        if primaryLines.count <= 2 && primaryLines.contains(where: { line in
            let lowered = line.text.lowercased()
            return instrumentalMarkers.contains(where: { lowered.contains($0.lowercased()) })
        }) {
            return ParsedLyricsDocument(lines: [], kind: .instrumental, hasTranslation: false, sourceSummary: "纯音乐")
        }

        // Normalize ordering & fill line endTimes cleanly.
        primaryLines.sort { $0.startTime < $1.startTime }
        for index in primaryLines.indices {
            let nextStart = (index + 1 < primaryLines.count)
                ? max(primaryLines[index].startTime + 0.35, primaryLines[index + 1].startTime)
                : (primaryLines[index].startTime + 4.5)
            if kind == .lineByLine || primaryLines[index].endTime <= primaryLines[index].startTime {
                primaryLines[index].endTime = nextStart
            } else {
                // Keep word-by-word duration, clamped so adjacent lines never wildly overlap.
                primaryLines[index].endTime = min(max(primaryLines[index].endTime, primaryLines[index].startTime + 0.35), nextStart + 0.8)
            }
        }

        // 3. Parse and align translations (LRC or QRC-formatted) within 0.65s tolerance.
        var hasTranslation = false
        if let rawTrans = payload.translatedLRC?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTrans.isEmpty {
            var transLines = parseLRCLines(rawTrans)
            if transLines.isEmpty {
                transLines = QQMusicQrcDecoder.parseLyricLines(from: rawTrans)
            }
            if transLines.isEmpty {
                transLines = parseBracketMillisecondTranslationLines(rawTrans)
            }
            if !transLines.isEmpty {
                for index in primaryLines.indices {
                    let targetStart = primaryLines[index].startTime
                    if let matched = bestMatchingTranslation(near: targetStart, in: transLines) {
                        primaryLines[index].translation = matched
                        hasTranslation = true
                    }
                }
            }
        }

        let reindexed = primaryLines.enumerated().map { idx, item in
            TimedLyricLine(
                id: idx,
                startTime: item.startTime,
                endTime: item.endTime,
                text: item.text,
                translation: item.translation,
                words: item.words
            )
        }

        return ParsedLyricsDocument(
            lines: reindexed,
            kind: kind,
            hasTranslation: hasTranslation,
            sourceSummary: summary
        )
    }

    private static func bestMatchingTranslation(
        near timestamp: TimeInterval,
        in candidates: [TimedLyricLine]
    ) -> String? {
        var bestText: String?
        var bestDelta = 0.65

        for item in candidates {
            let delta = abs(item.startTime - timestamp)
            if delta <= bestDelta {
                let cleaned = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty, cleaned != "//" else { continue }
                bestDelta = delta
                bestText = cleaned
            }
        }
        return bestText
    }

    static func parseLRCLines(_ rawLRC: String) -> [TimedLyricLine] {
        guard let tagRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]"#) else {
            return []
        }

        var rawEntries: [(TimeInterval, String)] = []
        for rawLine in rawLRC.components(separatedBy: .newlines) {
            let trimmedLine = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }
            if trimmedLine.hasPrefix("{") && trimmedLine.hasSuffix("}") {
                // Skip NetEase JSON metadata lines.
                continue
            }

            let nsLine = trimmedLine as NSString
            let matches = tagRegex.matches(in: trimmedLine, range: NSRange(location: 0, length: nsLine.length))
            guard !matches.isEmpty else { continue }

            var timestamps: [TimeInterval] = []
            for match in matches {
                guard let minStr = substring(in: trimmedLine, nsRange: match.range(at: 1)),
                      let secStr = substring(in: trimmedLine, nsRange: match.range(at: 2)),
                      let minutes = Double(minStr),
                      let seconds = Double(secStr) else {
                    continue
                }
                var fraction = 0.0
                if let fracStr = substring(in: trimmedLine, nsRange: match.range(at: 3)),
                   let fracVal = Double(fracStr) {
                    let divisor = pow(10.0, Double(fracStr.count))
                    fraction = fracVal / divisor
                }
                timestamps.append(minutes * 60.0 + seconds + fraction)
            }

            guard let lastEnd = matches.last?.range else { continue }
            let textStart = lastEnd.location + lastEnd.length
            let body = nsLine.substring(from: textStart).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, body != "//" else { continue }

            for ts in timestamps {
                rawEntries.append((ts, body))
            }
        }

        rawEntries.sort { $0.0 < $1.0 }
        return rawEntries.enumerated().map { index, entry in
            let nextStart = (index + 1 < rawEntries.count)
                ? max(entry.0 + 0.35, rawEntries[index + 1].0)
                : (entry.0 + 4.5)
            return TimedLyricLine(
                id: index,
                startTime: entry.0,
                endTime: nextStart,
                text: entry.1,
                translation: nil,
                words: nil
            )
        }
    }

    private static func parseBracketMillisecondTranslationLines(_ raw: String) -> [TimedLyricLine] {
        guard let regex = try? NSRegularExpression(pattern: #"^\[(\d+),(\d+)\](.*)$"#, options: [.anchorsMatchLines]) else {
            return []
        }
        let fullRange = NSRange(raw.startIndex..., in: raw)
        var lines: [TimedLyricLine] = []
        for match in regex.matches(in: raw, range: fullRange) {
            guard let startStr = substring(in: raw, nsRange: match.range(at: 1)),
                  let contentStr = substring(in: raw, nsRange: match.range(at: 3)),
                  let startMs = Double(startStr) else {
                continue
            }
            let cleaned = contentStr
                .replacingOccurrences(of: #"\(\d+,\d+(?:,\d+)?\)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, cleaned != "//" else { continue }
            let startSec = startMs / 1000.0
            lines.append(
                TimedLyricLine(
                    id: lines.count,
                    startTime: startSec,
                    endTime: startSec + 3.0,
                    text: cleaned
                )
            )
        }
        return lines
    }

    private static func substring(in string: String, nsRange: NSRange) -> String? {
        guard nsRange.location != NSNotFound,
              let range = Range(nsRange, in: string) else {
            return nil
        }
        return String(string[range])
    }
}
