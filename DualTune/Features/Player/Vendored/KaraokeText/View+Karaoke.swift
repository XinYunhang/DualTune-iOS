// Vendored from WillSuo-Github/KaraokeText (https://github.com/WillSuo-Github/KaraokeText)
// MIT License — Copyright (c) 2026 WillSuo
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.

import SwiftUI

public extension View {
    /// Karaoke sweep driven by an external clock.
    func karaoke(
        time: TimeInterval,
        start: TimeInterval,
        end: TimeInterval,
        configuration: KaraokeConfiguration = .standard
    ) -> some View {
        textRenderer(KaraokeRenderer(time: time, start: start, end: end, config: configuration))
    }

    /// Self-looping karaoke sweep: starts playing on appearance and restarts
    /// every `loop` seconds. Within each loop the sweep runs from `start` to `end`.
    func karaokeLoop(
        start: TimeInterval,
        end: TimeInterval,
        loop: TimeInterval,
        configuration: KaraokeConfiguration = .standard
    ) -> some View {
        modifier(
            KaraokeLoopModifier(
                start: start,
                end: end,
                loopDuration: loop,
                configuration: configuration
            )
        )
    }
}

struct KaraokeLoopModifier: ViewModifier {
    let start: TimeInterval
    let end: TimeInterval
    let loopDuration: TimeInterval
    let configuration: KaraokeConfiguration
    @State private var epoch = Date()

    func body(content: Content) -> some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSince(epoch)
                .truncatingRemainder(dividingBy: max(loopDuration, 0.1))
            content.karaoke(time: t, start: start, end: end, configuration: configuration)
        }
    }
}
