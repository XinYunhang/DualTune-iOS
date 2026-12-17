// Vendored and adapted from aviwad/LyricFever (https://github.com/aviwad/LyricFever)
//  NetEaseYrcParser.swift
//  Lyric Fever
//
//  Based on the YRC parsing in MxIris-LyricsX-Project/LyricsKit's NetEaseKLyricParser.swift
//  (https://github.com/MxIris-LyricsX-Project/LyricsKit).
//
//  This file is a modified version of a file from LyricsKit and, unlike the rest of
//  this project, is licensed under the Mozilla Public License, v. 2.0. This Source Code
//  Form is subject to the terms of the MPL: if a copy of the MPL was not distributed with
//  this file, You can obtain one at https://mozilla.org/MPL/2.0/.
//  Original source: https://github.com/MxIris-LyricsX-Project/LyricsKit

import Foundation

enum NetEaseYrcParser {
    static func parseLyricLines(from yrcText: String) -> [TimedLyricLine] {
        guard let lineRegex = try? NSRegularExpression(pattern: #"^\[(\d+),(\d+)\](.*)$"#, options: [.anchorsMatchLines]),
              let wordRegex = try? NSRegularExpression(pattern: #"\((\d+),(\d+),\d+\)([^(]*)"#) else {
            return []
        }

        let fullRange = NSRange(yrcText.startIndex..., in: yrcText)
        var parsed: [TimedLyricLine] = []

        for match in lineRegex.matches(in: yrcText, range: fullRange) {
            guard let startRange = Range(match.range(at: 1), in: yrcText),
                  let durRange = Range(match.range(at: 2), in: yrcText),
                  let contentRange = Range(match.range(at: 3), in: yrcText),
                  let lineStartMs = Double(yrcText[startRange]),
                  let lineDurMs = Double(yrcText[durRange]) else {
                continue
            }

            let content = String(yrcText[contentRange])
            let contentNSRange = NSRange(content.startIndex..., in: content)

            var assembled = ""
            var words: [TimedLyricWord] = []
            for wordMatch in wordRegex.matches(in: content, range: contentNSRange) {
                guard let startRange = Range(wordMatch.range(at: 1), in: content),
                      let durationRange = Range(wordMatch.range(at: 2), in: content),
                      let textRange = Range(wordMatch.range(at: 3), in: content),
                      let startMs = Double(content[startRange]),
                      let durMs = Double(content[durationRange]) else { continue }
                let fragment = String(content[textRange])
                assembled += fragment
                guard !fragment.isEmpty else { continue }
                words.append(
                    TimedLyricWord(
                        text: fragment,
                        startTime: startMs / 1000.0,
                        duration: durMs / 1000.0
                    )
                )
            }

            let trimmed = assembled.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            let startSec = words.first?.startTime ?? (lineStartMs / 1000.0)
            let endSec = max(startSec + max(0.1, lineDurMs / 1000.0), words.last?.endTime ?? startSec)

            parsed.append(
                TimedLyricLine(
                    id: parsed.count,
                    startTime: startSec,
                    endTime: endSec,
                    text: trimmed,
                    translation: nil,
                    words: words.isEmpty ? nil : words
                )
            )
        }

        return parsed
    }
}
