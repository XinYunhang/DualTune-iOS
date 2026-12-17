// Vendored and adapted from aviwad/LyricFever (https://github.com/aviwad/LyricFever)
//  QQMusicQrcDecoder.swift
//  Lyric Fever
//
//  QQ Music's lyric_download.fcg returns a tiny XML envelope wrapping hex-encoded,
//  3DES+zlib-compressed "QRC" lyric content.
//  Derived from jkbhuan/qrc2lrc, Copyright (c) 2026 jkbhuan, used under the MIT License
//  (https://github.com/jkbhuan/qrc2lrc/blob/main/LICENSE).

import Compression
import Foundation

enum QQMusicQrcDecoder {
    private static let tripleDesKey: [UInt8] = Array("!@#)(*$%123ZXC!@!@#)(NHL".utf8)
    private static let qrcMarkers = ["<Lyric_1", "LyricContent", "<QrcInfos", "<QrcHeadInfo", "["]

    private static func looksLikeQRC(_ text: String) -> Bool {
        qrcMarkers.contains { text.contains($0) }
    }

    /// Extracts the text content of a simple, non-nested XML tag (e.g. "<content>HEX</content>"
    /// or "<content><![CDATA[HEX]]></content>") without a full XML parser.
    static func extractTagText(_ tag: String, from xml: String) -> String? {
        guard let openStart = xml.range(of: "<\(tag)") else { return nil }
        guard let openEnd = xml.range(of: ">", range: openStart.upperBound..<xml.endIndex) else { return nil }
        guard let closeStart = xml.range(of: "</\(tag)>", range: openEnd.upperBound..<xml.endIndex) else { return nil }
        var text = String(xml[openEnd.upperBound..<closeStart.lowerBound])
        if text.hasPrefix("<![CDATA[") && text.hasSuffix("]]>") {
            text = String(text.dropFirst(9).dropLast(3))
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func isStrictHex(_ candidate: String) -> Bool {
        guard !candidate.isEmpty, candidate.count % 2 == 0 else { return false }
        return candidate.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    private static func hexDecode(_ hex: String) -> [UInt8]? {
        var bytes = [UInt8]()
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }

    private static func tryInflate(_ data: [UInt8]) -> String? {
        guard !data.isEmpty else { return nil }
        let maxSkip = min(8, data.count - 1)
        for skip in 0...maxSkip {
            let slice = Data(data[skip...])
            guard let inflated = try? (slice as NSData).decompressed(using: .zlib) as Data,
                  let text = String(data: inflated, encoding: .utf8) else { continue }
            if looksLikeQRC(text) {
                return text
            }
        }
        return nil
    }

    private static func extractLyricContentAttribute(from xmlString: String) -> String? {
        let marker = "LyricContent=\""
        guard let markerRange = xmlString.range(of: marker) else { return nil }
        let afterMarker = xmlString[markerRange.upperBound...]

        var escaped = false
        var endQuote: String.Index?
        for idx in afterMarker.indices {
            let character = afterMarker[idx]
            if escaped {
                escaped = false
                continue
            }
            if character == "\\" {
                escaped = true
                continue
            }
            if character == "\"" {
                endQuote = idx
                break
            }
        }
        guard let endQuote else { return nil }
        let content = String(afterMarker[..<endQuote])
        return content.isEmpty ? nil : content
    }

    private static func unescapeXMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func normalize(_ content: String) -> String {
        content
            .replacingOccurrences(of: #"\s+(?=\[\d+,\d+\])"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\]\s+\["#, with: "]\n[", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decryptHexPayload(_ hex: String) -> String? {
        guard let bytes = hexDecode(hex) else { return nil }
        let decrypted = QQMusicDES.tripleDESDecryptECB(bytes, key: tripleDesKey)
        return tryInflate(decrypted)
    }

    static func decrypt(hex: String) -> String? {
        let compact = hex.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !compact.isEmpty else { return nil }

        let decoded: String
        if isStrictHex(compact) {
            guard let decryptedText = decryptHexPayload(compact) else { return nil }
            decoded = decryptedText
        } else {
            decoded = compact
        }

        guard decoded.contains("<?xml") || decoded.contains("LyricContent=\"") else {
            return decoded
        }
        guard let attribute = extractLyricContentAttribute(from: decoded) else {
            return decoded
        }
        return normalize(unescapeXMLEntities(attribute))
    }

    static func parseLyricLines(from qrcText: String) -> [TimedLyricLine] {
        guard let lineRegex = try? NSRegularExpression(pattern: #"^\[(\d+),(\d+)\](.*)$"#, options: [.anchorsMatchLines]),
              let wordRegex = try? NSRegularExpression(pattern: #"(.*?)\((\d+),(\d+)\)"#) else {
            return []
        }

        let fullRange = NSRange(qrcText.startIndex..., in: qrcText)
        let lineMatches = lineRegex.matches(in: qrcText, range: fullRange)

        var parsed: [TimedLyricLine] = []
        for match in lineMatches {
            guard let startRange = Range(match.range(at: 1), in: qrcText),
                  let durRange = Range(match.range(at: 2), in: qrcText),
                  let contentRange = Range(match.range(at: 3), in: qrcText),
                  let startMs = Double(qrcText[startRange]),
                  let durMs = Double(qrcText[durRange]) else {
                continue
            }

            let content = String(qrcText[contentRange])
            let contentNSRange = NSRange(content.startIndex..., in: content)

            var wordTimings: [TimedLyricWord] = []
            var consumedUpTo = content.startIndex
            for wordMatch in wordRegex.matches(in: content, range: contentNSRange) {
                guard let textRange = Range(wordMatch.range(at: 1), in: content),
                      let offsetRange = Range(wordMatch.range(at: 2), in: content),
                      let durationRange = Range(wordMatch.range(at: 3), in: content),
                      let matchRange = Range(wordMatch.range, in: content),
                      let offsetMs = Double(content[offsetRange]),
                      let wordDurMs = Double(content[durationRange]) else { continue }
                consumedUpTo = matchRange.upperBound
                let text = String(content[textRange])
                guard !text.isEmpty else { continue }
                wordTimings.append(
                    TimedLyricWord(
                        text: text,
                        startTime: offsetMs / 1000.0,
                        duration: wordDurMs / 1000.0
                    )
                )
            }

            let trailing = String(content[consumedUpTo...])
            let lineText = (wordTimings.map(\.text).joined() + trailing).trimmingCharacters(in: .whitespaces)
            guard !lineText.isEmpty else { continue }

            let startSec = (wordTimings.first?.startTime ?? (startMs / 1000.0))
            let endSec = max(startSec + max(0.1, durMs / 1000.0), wordTimings.last?.endTime ?? startSec)

            parsed.append(
                TimedLyricLine(
                    id: parsed.count,
                    startTime: startSec,
                    endTime: endSec,
                    text: lineText,
                    translation: nil,
                    words: wordTimings.isEmpty ? nil : wordTimings
                )
            )
        }
        return parsed
    }
}
