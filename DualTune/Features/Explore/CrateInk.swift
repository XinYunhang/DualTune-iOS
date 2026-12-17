import SwiftUI

struct CrateInk: Sendable {
    let rgb: [Double]
    let paper: Color
    let type: Color

    init(_ r: Double, _ g: Double, _ b: Double) {
        rgb = [r,g,b]
        paper = Color(red: r, green: g, blue: b)
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let y = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        type = y > 0.179 ? .black : .white
    }

    static let stock = [
        Self(0.75, 0.32, 0.21), Self(0.86, 0.78, 0.59), Self(0.14, 0.34, 0.33),
        Self(0.26, 0.29, 0.43), Self(0.76, 0.62, 0.48)
    ]
}

actor CratePress {
    static let shared = CratePress()
    private var inks: [URL: CrateInk] = [:]

    private let local = NSCache<NSURL, UIImage>()

    func artwork(_ url: URL, large: Bool = false) async -> UIImage? {
        if !url.isFileURL { return await ImageCacheManager.shared.loadImage(for: url, large: large) }
        if let hit = local.object(forKey: url as NSURL) { return hit }
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        local.countLimit = 12
        local.setObject(image, forKey: url as NSURL)
        return image
    }

    func ink(for url: URL) async -> CrateInk? {
        if let ink = inks[url] { return ink }
        guard let image = await artwork(url)?.cgImage,
              !Task.isCancelled else { return nil }
        if let ink = inks[url] { return ink }

        // Quantize a small sRGB sample, then average only the most common color bin.
        let side = 24
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var bins = Array(repeating: (count: 0, r: 0, g: 0, b: 0), count: 512)
        for i in stride(from: 0, to: side * side * 4, by: 4) where bytes[i + 3] > 240 {
            let r = Int(bytes[i]), g = Int(bytes[i + 1]), b = Int(bytes[i + 2])
            let key = (r >> 5) * 64 + (g >> 5) * 8 + (b >> 5)
            bins[key].count += 1
            bins[key].r += r
            bins[key].g += g
            bins[key].b += b
        }
        guard let bin = bins.max(by: { $0.count < $1.count }), bin.count > 0 else { return nil }
        let divisor = Double(bin.count * 255)
        let ink = CrateInk(Double(bin.r) / divisor, Double(bin.g) / divisor, Double(bin.b) / divisor)
        if inks.count >= 512 { inks.removeAll(keepingCapacity: true) }
        inks[url] = ink
        return ink
    }
}
