import Foundation

/// Accumulate direct finger travel locally. Never publish individual scroll samples to SwiftUI.
final class LyricScrollIntent {
    private var dragging = false
    private var travel: CGFloat = 0

    func beginPhase(dragging: Bool) {
        self.dragging = dragging
        travel = 0
    }

    func change(by delta: CGFloat, hidden: Bool) -> Bool? {
        guard dragging, delta.isFinite else { return nil }
        // Finger down reduces the content offset. Reveal requires a shorter upward gesture.
        travel = max(0, travel + (hidden ? delta : -delta))
        guard travel >= (hidden ? 12 : 26) else { return nil }
        // Ignore geometry changes from the expanding viewport until the next drag.
        beginPhase(dragging: false)
        return !hidden
    }
}
