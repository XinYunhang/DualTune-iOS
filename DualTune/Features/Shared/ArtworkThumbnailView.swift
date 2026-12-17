import SwiftUI

/// Unified rounded cover artwork view with smooth image loading and calm fallback gradient.
struct ArtworkThumbnailView: View {
    let url: URL?
    var cornerRadius: CGFloat = 10
    var fallbackSymbol: String = "music.note"
    var fallbackAccent: Color = .secondary

    var body: some View {
        Group {
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.22))) { phase in
                    switch phase {
                    case let .success(image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        placeholderView
                    }
                }
            } else {
                placeholderView
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var placeholderView: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(.secondarySystemFill),
                    Color(.tertiarySystemFill)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: fallbackSymbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(fallbackAccent.opacity(0.75))
        }
    }
}
