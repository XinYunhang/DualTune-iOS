import SwiftUI
import UIKit

/// Two-tier cached async image component replacing SwiftUI `AsyncImage`.
/// Synchronously hits `ImageCacheManager` L1 memory cache in `body` so Cover <-> Lyrics
/// switches render immediately without flashing a placeholder frame.
public struct CachedAsyncImage<Content: View, Placeholder: View>: View {
    private let url: URL?
    private let content: (Image) -> Content
    private let placeholder: () -> Placeholder

    @State private var loadedURL: URL?
    @State private var loadedImage: UIImage?

    public init(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
    }

    private var resolvedUIImage: UIImage? {
        guard let url else { return nil }
        if let memoryHit = ImageCacheManager.shared.cachedImage(for: url) {
            return memoryHit
        }
        if loadedURL == url {
            return loadedImage
        }
        return nil
    }

    public var body: some View {
        Group {
            if let resolvedUIImage {
                content(Image(uiImage: resolvedUIImage))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else {
                loadedURL = nil
                loadedImage = nil
                return
            }

            if let memoryHit = ImageCacheManager.shared.cachedImage(for: url) {
                loadedURL = url
                loadedImage = memoryHit
                return
            }

            let fetched = await ImageCacheManager.shared.loadImage(for: url)
            guard !Task.isCancelled else { return }
            loadedURL = url
            loadedImage = fetched
        }
    }
}
