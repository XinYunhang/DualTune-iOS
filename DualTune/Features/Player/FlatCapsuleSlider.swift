import SwiftUI

/// Thumbless Apple Music-style flat capsule slider that stays at 7pt when idle
/// and smoothly expands to 14pt while being dragged.
struct FlatCapsuleSlider: View {
    let progress: Double
    var isEnabled: Bool = true
    let onEditingChanged: (Bool) -> Void
    let onValueChanged: (Double) -> Void

    @State private var isDragging: Bool = false

    private var clampedProgress: Double {
        guard progress.isFinite else { return 0 }
        return min(max(0, progress), 1)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let fillWidth = max(0, min(width, width * clampedProgress))

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(isDragging ? 0.28 : 0.20))

                Capsule(style: .continuous)
                    .fill(Color.white.opacity(isDragging ? 0.96 : 0.85))
                    .frame(width: fillWidth)
            }
            .animation(.spring(duration: 0.26, bounce: 0.06)) { content in
                content.frame(height: isDragging ? 14 : 7)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard isEnabled else { return }
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let ratio = min(max(0, Double(value.location.x / width)), 1)
                        onValueChanged(ratio)
                    }
                    .onEnded { value in
                        guard isEnabled else {
                            if isDragging {
                                isDragging = false
                                onEditingChanged(false)
                            }
                            return
                        }
                        let ratio = min(max(0, Double(value.location.x / width)), 1)
                        onValueChanged(ratio)
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 28)
        .sensoryFeedback(.impact(weight: .light), trigger: isDragging) { _, pressed in pressed }
    }
}
