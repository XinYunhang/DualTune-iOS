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

/// All tunable parameters of the karaoke effect — colors, sweep and
/// per-character bounce. The defaults reproduce the feel of Apple Music's
/// karaoke lyrics.
public struct KaraokeConfiguration: Sendable {

    // MARK: Colors

    /// Color of the not-yet-sung text (typically semi-transparent).
    public var dimColor: Color
    /// Color the text is revealed with as it is sung.
    public var litColor: Color

    // MARK: Sweep

    /// Width in points of the soft lit/dim transition band.
    /// `nil` adapts to the text: `min(totalWidth * 0.6, 34)`.
    public var feather: CGFloat?

    // MARK: Per-character bounce

    /// How high (points) a character lifts as it is swept. `0` disables the bounce.
    public var bounceHeight: CGFloat
    /// Extra scale applied while lifted, anchored at the character's baseline center.
    public var bounceScale: CGFloat
    /// Seconds a character takes to rise.
    public var bounceRise: TimeInterval
    /// How long (seconds) a character stays lifted after being swept before it
    /// falls back — making the fall a left-to-right wave, just like the rise.
    /// `nil` makes all characters wait and fall together when the line ends at `end`.
    public var bounceHold: TimeInterval?
    /// Damping of the settle oscillation (higher = stops sooner).
    public var settleDamping: Double
    /// Frequency (rad/s) of the settle oscillation.
    public var settleFrequency: Double

    public init(
        dimColor: Color = .white.opacity(0.45),
        litColor: Color = .white,
        feather: CGFloat? = nil,
        bounceHeight: CGFloat = 1.4,
        bounceScale: CGFloat = 0.012,
        bounceRise: TimeInterval = 0.30,
        bounceHold: TimeInterval? = 0.5,
        settleDamping: Double = 4.5,
        settleFrequency: Double = 6.5
    ) {
        self.dimColor = dimColor
        self.litColor = litColor
        self.feather = feather
        self.bounceHeight = bounceHeight
        self.bounceScale = bounceScale
        self.bounceRise = bounceRise
        self.bounceHold = bounceHold
        self.settleDamping = settleDamping
        self.settleFrequency = settleFrequency
    }

    /// The stock Apple Music feel.
    public static let standard = KaraokeConfiguration()
}
