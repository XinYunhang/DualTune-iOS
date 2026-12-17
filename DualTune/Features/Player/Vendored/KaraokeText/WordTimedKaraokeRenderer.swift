// Extended from WillSuo-Github/KaraokeText (MIT License — Copyright (c) 2026 WillSuo)
// High-performance SwiftUI `TextRenderer` using `WordTimingAttribute` tags.
// GPU fast-path: unsung and fully sung glyphs draw directly with zero `drawLayer` offscreen passes;
// ONLY the 1–2 glyphs crossing the live feathered sweep edge use an offscreen mask pass.

import SwiftUI

/// Attaches a specific word timing span onto a segment of `Text` for `WordTimedKaraokeRenderer`.
struct WordTimingAttribute: TextAttribute, Hashable, Sendable {
    let wordIndex: Int
    let startTime: TimeInterval
    let endTime: TimeInterval
}

/// Renders word-by-word karaoke sweep using per-word `WordTimingAttribute` metadata attached to `Text` segments.
struct WordTimedKaraokeRenderer: TextRenderer {
    var time: TimeInterval
    var fallbackStart: TimeInterval
    var fallbackEnd: TimeInterval
    var config: KaraokeConfiguration

    var displayPadding: EdgeInsets {
        let glowPad = config.glowStrength > 0 ? max(config.glowRadius, 4) * 3 + 6 : 6
        return EdgeInsets(
            top: glowPad + config.bounceHeight * 1.3,
            leading: glowPad,
            bottom: glowPad,
            trailing: glowPad
        )
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        struct GlyphItem {
            let slice: Text.Layout.RunSlice
            let rect: CGRect
            let wordIndex: Int?
            let wordStart: TimeInterval
            let wordEnd: TimeInterval
            let cumInWord: CGFloat
            let globalIndex: Int
        }

        var wordTotalWidths: [Int: CGFloat] = [:]
        var rawSlices: [(slice: Text.Layout.RunSlice, rect: CGRect, attr: WordTimingAttribute?)] = []
        var totalLineWidth: CGFloat = 0

        for line in layout {
            for run in line {
                for slice in run {
                    let rect = slice.typographicBounds.rect
                    let attr = slice[WordTimingAttribute.self]
                    if let attr {
                        wordTotalWidths[attr.wordIndex, default: 0] += max(rect.width, 0.5)
                    }
                    totalLineWidth += rect.width
                    rawSlices.append((slice, rect, attr))
                }
            }
        }

        guard !rawSlices.isEmpty else { return }

        var wordAccumulated: [Int: CGFloat] = [:]
        var globalCum: CGFloat = 0
        var items: [GlyphItem] = []
        items.reserveCapacity(rawSlices.count)

        for (index, entry) in rawSlices.enumerated() {
            if let attr = entry.attr {
                let currentCum = wordAccumulated[attr.wordIndex, default: 0]
                wordAccumulated[attr.wordIndex] = currentCum + max(entry.rect.width, 0.5)
                items.append(
                    GlyphItem(
                        slice: entry.slice,
                        rect: entry.rect,
                        wordIndex: attr.wordIndex,
                        wordStart: attr.startTime,
                        wordEnd: max(attr.endTime, attr.startTime + 0.04),
                        cumInWord: currentCum,
                        globalIndex: index
                    )
                )
            } else {
                items.append(
                    GlyphItem(
                        slice: entry.slice,
                        rect: entry.rect,
                        wordIndex: nil,
                        wordStart: fallbackStart,
                        wordEnd: max(fallbackEnd, fallbackStart + 0.05),
                        cumInWord: globalCum,
                        globalIndex: index
                    )
                )
            }
            globalCum += entry.rect.width
        }

        let safeLineWidth = max(totalLineWidth, 1)

        for item in items {
            let r = item.rect
            let spanWidth: CGFloat = {
                if let idx = item.wordIndex {
                    return max(wordTotalWidths[idx] ?? r.width, 1)
                }
                return safeLineWidth
            }()

            let duration = max(item.wordEnd - item.wordStart, 0.04)
            let fill = kClamp01((time - item.wordStart) / duration)
            let feather = min(max(spanWidth * 0.45, 8), 26)
            let edge = -feather + CGFloat(fill) * (spanWidth + feather)

            let centerFrac = Double((item.cumInWord + r.width * 0.5) / spanWidth)
            let charSung = item.wordStart + centerFrac * duration

            let attack = kSmoothstep(charSung - 0.04, charSung + min(config.glowAttack, duration + 0.18), time)
            let releaseAt = fallbackEnd + Double(item.globalIndex) * min(config.releaseStagger, 0.04)
            let release = time <= releaseAt
                ? 1.0
                : exp(-(time - releaseAt) / max(config.glowRelease, 0.01))
            let glow = attack * release * config.glowStrength

            var lift = 0.0
            if config.bounceHeight > 0 || config.bounceScale > 0 {
                let rise = kSmoothstep(charSung - 0.04, charSung + min(config.bounceRise, 0.24), time)
                let fallAt = config.bounceHold.map { charSung + $0 } ?? fallbackEnd
                if time <= fallAt {
                    lift = rise
                } else {
                    let dt = time - fallAt
                    lift = rise * exp(-config.settleDamping * dt) * cos(config.settleFrequency * dt)
                }
            }

            var base = context
            if lift != 0 {
                base.translateBy(x: 0, y: -config.bounceHeight * CGFloat(lift))
                if config.bounceScale != 0 {
                    let s = 1 + config.bounceScale * CGFloat(lift)
                    base.translateBy(x: r.midX, y: r.maxY)
                    base.scaleBy(x: s, y: s)
                    base.translateBy(x: -r.midX, y: -r.maxY)
                }
            }

            let localEdge = edge - item.cumInWord

            // Fast Path 1: Unsung glyph — direct draw with foreground opacity, zero offscreen drawLayer.
            if localEdge + feather <= 0 {
                var dimCtx = base
                dimCtx.opacity = 0.36
                dimCtx.draw(item.slice)
                continue
            }

            // Fast Path 2: Fully sung glyph — direct draw with single subtle glow, zero offscreen drawLayer.
            if localEdge >= r.width + 2 {
                var litCtx = base
                if glow > 0.02 {
                    litCtx.addFilter(.shadow(color: config.glowColor.opacity(0.45 * glow), radius: 3.5))
                }
                litCtx.draw(item.slice)
                continue
            }

            // Transition Path: Only the glyph currently crossing the sweep edge renders dim base + feathered mask.
            var dimCtx = base
            dimCtx.opacity = 0.36
            dimCtx.draw(item.slice)

            let maskRect = r.insetBy(dx: -2, dy: -2)
            let w = max(maskRect.width, 1)
            let solidFrac = kClamp01(Double((localEdge + 2) / w))
            let fadeFrac = min(
                max(kClamp01(Double((localEdge + 2 + feather) / w)), solidFrac + 0.0001),
                1.0
            )

            var litCtx = base
            if glow > 0.02 {
                litCtx.addFilter(.shadow(color: config.glowColor.opacity(0.45 * glow), radius: 3.5))
            }
            litCtx.drawLayer { (l: inout GraphicsContext) in
                l.draw(item.slice)
                l.blendMode = .destinationIn
                l.fill(
                    Path(maskRect),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: .white, location: 0),
                            .init(color: .white, location: solidFrac),
                            .init(color: .white.opacity(0), location: fadeFrac),
                            .init(color: .white.opacity(0), location: 1)
                        ]),
                        startPoint: CGPoint(x: maskRect.minX, y: maskRect.midY),
                        endPoint: CGPoint(x: maskRect.maxX, y: maskRect.midY)
                    )
                )
            }
        }
    }
}

/// Renders either word-timed tagged `Text` or line-level `KaraokeText` sweep cleanly.
struct WordTimedKaraokeLineView: View {
    let line: TimedLyricLine
    let time: TimeInterval
    var configuration: KaraokeConfiguration = .standard

    var body: some View {
        if let words = line.words, !words.isEmpty {
            taggedText(words: words)
                .font(.system(size: 29, weight: .bold))
                .foregroundStyle(Color.white)
                .multilineTextAlignment(.leading)
                .textRenderer(
                    WordTimedKaraokeRenderer(
                        time: time,
                        fallbackStart: line.startTime,
                        fallbackEnd: line.endTime,
                        config: configuration
                    )
                )
        } else {
            Text(line.text)
                .font(.system(size: 29, weight: .bold))
                .foregroundStyle(Color.white)
                .multilineTextAlignment(.leading)
                .karaoke(
                    time: time,
                    start: line.startTime,
                    end: line.endTime,
                    configuration: configuration
                )
        }
    }

    private func taggedText(words: [TimedLyricWord]) -> Text {
        var combined = Text("")
        for (index, word) in words.enumerated() {
            let segment = Text(word.text)
                .customAttribute(
                    WordTimingAttribute(
                        wordIndex: index,
                        startTime: word.startTime,
                        endTime: word.endTime
                    )
                )
            combined = Text("\(combined)\(segment)")
        }
        return combined
    }
}
