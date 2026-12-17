import SwiftUI
import UIKit

/// Pure SwiftUI `MeshGradient` ambient backdrop inspired by `aviwad/LyricFever` (`ColorSpot` drift)
/// and `1orgar/amr-client-ios` (`AmbientBackdropView` Reduce Motion handling).
struct FluidArtworkBackgroundView: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.artworkURL == rhs.artworkURL
    }

    let artworkURL: URL?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var palette: [Color] = Self.defaultPalette

    private static let defaultPalette: [Color] = [
        Color(red: 0.22, green: 0.14, blue: 0.36),
        Color(red: 0.34, green: 0.16, blue: 0.42),
        Color(red: 0.12, green: 0.19, blue: 0.34),
        Color(red: 0.26, green: 0.22, blue: 0.48),
        Color(red: 0.16, green: 0.14, blue: 0.28)
    ]

    private var isBackgroundSuspended: Bool {
        reduceMotion || scenePhase != .active
    }

    var body: some View {
        ZStack {
            (palette.first ?? Self.defaultPalette[0])
            ArtworkMesh(palette: palette, isBackgroundSuspended: isBackgroundSuspended)
                .compositingGroup()
                .id(palette)
                .transition(.opacity)
        }
        .ignoresSafeArea(.all)
        .task(id: artworkURL) {
            await loadPalette(for: artworkURL)
        }
    }

    private func loadPalette(for url: URL?) async {
        let next: [Color]
        if let url {
            if let cached = ArtworkPaletteCache.shared.colors(for: url) {
                next = cached
            } else {
                next = await ArtworkPaletteCache.shared.extractPalette(from: url) ?? Self.defaultPalette
            }
        } else {
            next = Self.defaultPalette
        }
        guard !Task.isCancelled, next != palette else { return }
        withAnimation(.easeInOut(duration: 0.58)) {
            palette = next
        }
    }
}

// Each side of a crossfade retains its own colors as the timeline advances.
private struct ArtworkMesh: View {
    let palette: [Color]
    let isBackgroundSuspended: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: isBackgroundSuspended)) { context in
            let t = isBackgroundSuspended ? 0.0 : context.date.timeIntervalSinceReferenceDate * 0.22
            let spots = makeColorSpots(phase: t)

            ZStack {
                Color.black

                MeshGradient(
                    width: 3,
                    height: 3,
                    points: [
                        SIMD2<Float>(0.0, 0.0),
                        SIMD2<Float>(0.5, 0.0),
                        SIMD2<Float>(1.0, 0.0),
                        SIMD2<Float>(0.0, 0.5),
                        SIMD2<Float>(Float(spots[0].position.x), Float(spots[0].position.y)),
                        SIMD2<Float>(1.0, 0.5),
                        SIMD2<Float>(0.0, 1.0),
                        SIMD2<Float>(0.5, 1.0),
                        SIMD2<Float>(1.0, 1.0)
                    ],
                    colors: [
                        colorAt(0).opacity(0.95),
                        colorAt(1).opacity(0.90),
                        colorAt(2).opacity(0.92),
                        colorAt(3).opacity(0.88),
                        spots[1].color.opacity(0.95),
                        colorAt(0).opacity(0.85),
                        colorAt(4).opacity(0.96),
                        colorAt(2).opacity(0.90),
                        colorAt(3).opacity(0.94)
                    ],
                    smoothsColors: true
                )

                // Gentle vignette preserves vivid fluid artwork tones while keeping white text legible.
                LinearGradient(
                    colors: [
                        Color.black.opacity(0.16),
                        Color.black.opacity(0.08),
                        Color.black.opacity(0.28)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .ignoresSafeArea(.all)
        }
    }

    private func colorAt(_ index: Int) -> Color {
        guard !palette.isEmpty else { return .black }
        return palette[index % palette.count]
    }

    private func makeColorSpots(phase: Double) -> [ColorSpot] {
        let cx = 0.5 + 0.16 * sin(phase) * cos(phase * 0.63)
        let cy = 0.5 + 0.16 * cos(phase * 0.79)
        let cAlt = colorAt(1)
        return [
            ColorSpot(position: UnitPoint(x: cx, y: cy), color: colorAt(0)),
            ColorSpot(position: UnitPoint(x: 1.0 - cx, y: 1.0 - cy), color: cAlt)
        ]
    }
}

/// Lightweight in-memory palette extractor sampling artwork pixels via `CGContext`.
@MainActor
private final class ArtworkPaletteCache {
    static let shared = ArtworkPaletteCache()
    private var cache: [URL: [Color]] = [:]

    func colors(for url: URL) -> [Color]? {
        cache[url]
    }

    func extractPalette(from url: URL) async -> [Color]? {
        if let existing = cache[url] {
            return existing
        }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return nil
            }
            let extracted = await Task.detached(priority: .utility) {
                Self.sampleColors(from: data)
            }.value
            if let extracted {
                if cache.count > 64, let firstKey = cache.keys.first {
                    cache.removeValue(forKey: firstKey)
                }
                cache[url] = extracted
            }
            return extracted
        } catch {
            return nil
        }
    }

    private nonisolated static func sampleColors(from data: Data) -> [Color]? {
        guard let image = UIImage(data: data), let cgImage = image.cgImage else {
            return nil
        }

        let sampleSize = 12
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * sampleSize
        var rawBytes = [UInt8](repeating: 0, count: sampleSize * sampleSize * bytesPerPixel)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &rawBytes,
                  width: sampleSize,
                  height: sampleSize,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        // Sample 5 spatially distributed points across the downscaled artwork.
        let coordinates = [(2, 2), (9, 2), (6, 6), (2, 9), (9, 9)]
        var results: [Color] = []
        results.reserveCapacity(coordinates.count)

        for (x, y) in coordinates {
            let offset = (y * sampleSize + x) * bytesPerPixel
            let r = Double(rawBytes[offset]) / 255.0
            let g = Double(rawBytes[offset + 1]) / 255.0
            let b = Double(rawBytes[offset + 2]) / 255.0

            let uiColor = UIColor(red: r, green: g, blue: b, alpha: 1.0)
            var h: CGFloat = 0
            var s: CGFloat = 0
            var br: CGFloat = 0
            var a: CGFloat = 0
            uiColor.getHue(&h, saturation: &s, brightness: &br, alpha: &a)

            // Preserve vibrant fluid color transparency while capping highlights for white foreground legibility.
            let tunedSat = min(max(s * 1.25, 0.32), 0.88)
            let tunedBright = min(max(br * 0.84, 0.22), 0.64)
            results.append(Color(hue: Double(h), saturation: Double(tunedSat), brightness: Double(tunedBright)))
        }

        return results.isEmpty ? nil : results
    }
}
