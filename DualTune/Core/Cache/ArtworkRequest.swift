import Foundation

/// Only rewrite known public artwork forms. Preserve arbitrary signed queries.
struct ArtworkRequest: Hashable, Sendable {
    let original: URL
    let large: Bool

    var pixels: Int { large ? 1200 : 300 }
    var key: String { "\(pixels)|\(base.absoluteString)" }

    private var secure: URL {
        guard var parts = URLComponents(url: original, resolvingAgainstBaseURL: false) else { return original }
        if parts.scheme?.lowercased() == "http" { parts.scheme = "https" }
        parts.fragment = nil
        return parts.url ?? original
    }

    private var netease: Bool {
        guard let host = original.host?.lowercased() else { return false }
        return host.hasSuffix(".music.126.net")
    }

    private func sized(_ url: URL, pixels: Int?) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        if netease {
            var query = parts.percentEncodedQuery?.split(separator: "&").map(String.init) ?? []
            query.removeAll { $0.lowercased().hasPrefix("param=") }
            if let pixels { query.append("param=\(pixels)y\(pixels)") }
            parts.percentEncodedQuery = query.isEmpty ? nil : query.joined(separator: "&")
        } else if parts.host == "y.gtimg.cn", parts.path.hasPrefix("/music/photo_new/T002R") {
            let side = pixels == nil ? 500 : (large ? 800 : 300)
            parts.path = parts.path.replacingOccurrences(
                of: #"T002R\d+x\d+M000"#, with: "T002R\(side)x\(side)M000", options: .regularExpression
            )
        } else if parts.host == "p.qpic.cn", parts.path.hasPrefix("/music_cover/"),
                  ["0", "300", "600"].contains(url.lastPathComponent) {
            parts.path = url.deletingLastPathComponent().appendingPathComponent(pixels == nil ? "0" : (large ? "600" : "300")).path
        }
        return parts.url ?? url
    }

    private var base: URL { sized(secure, pixels: nil) }

    var candidates: [URL] {
        var urls = [sized(secure, pixels: pixels), secure, base]
        if netease, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false),
           let host = parts.host, ["p1.music.126.net", "p2.music.126.net"].contains(host) {
            parts.host = host == "p1.music.126.net" ? "p2.music.126.net" : "p1.music.126.net"
            if let alternate = parts.url { urls.append(alternate) }
        }
        var seen = Set<URL>()
        return urls.filter { seen.insert($0).inserted }
    }
}
