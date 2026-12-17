import SwiftUI
import CryptoKit

@Observable final class CratePigment {
    var value: CrateInk?
}

struct CrateOverride: Codable, Equatable {
    var name: String?
    var file: String?
    var url: URL? { file.map { Self.directory.appendingPathComponent($0) } }
    static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("PlaylistArtwork", isDirectory: true)
    }
}

/// Owned above TabView. The shelf never starts downloads or discards colors on reuse.
@MainActor
final class CrateStore: ObservableObject {
    @Published private(set) var records: [CrateRecord] = []
    @Published private(set) var ready = false
    @Published private(set) var edits: [String: CrateOverride]
    @Published var filter = CrateFilter.all {
        didSet { if filter != oldValue { rebuild() } }
    }
    @Published var grid = false
    private(set) var tracks: [Track] = []
    private var previousSnapshot: CrateLibrary?
    private var playlists: [Playlist] = []
    private var pigments: [String: CratePigment] = [:]
    private var sampling: Task<Void, Never>?
    private static let editsKey = "DualTune.crate.display.v1"

    init() {
        let data = UserDefaults.standard.data(forKey: Self.editsKey) ?? Data()
        edits = (try? JSONDecoder().decode([String: CrateOverride].self, from: data)) ?? [:]
    }

    func synchronize(_ snapshot: CrateLibrary, cache: LocalLibraryCacheStore) async {
        if let previousSnapshot, previousSnapshot.lists == snapshot.lists,
           previousSnapshot.loading == snapshot.loading, previousSnapshot.source == snapshot.source {
            if tracks != snapshot.recent {
                tracks = snapshot.recent
                if filter == .recent { rebuild() }
            }
            self.previousSnapshot = snapshot
            return
        }
        let merged = await snapshot.merged(using: cache)
        guard !Task.isCancelled else { return }
        previousSnapshot = snapshot
        // Disk and network responses can enumerate platforms in different orders.
        let sorted = merged.sorted {
            if $0.isLikedPlaylist != $1.isLikedPlaylist { return $0.isLikedPlaylist }
            return $0.id < $1.id
        }
        let changed = !ready || playlists != sorted || (filter == .recent && tracks != snapshot.recent)
        playlists = sorted
        tracks = snapshot.recent
        if changed { rebuild() }
        if !ready { ready = true }
    }

    func apply(_ original: CrateRecord) -> CrateRecord {
        var item = original
        if let playlist = item.playlist {
            let edit = edits[playlist.id]
            item.title = edit?.name ?? playlist.displayTitleNormalized
            item.cover = edit?.url ?? playlist.coverURL
        }
        if let cover = item.cover {
            let key = Self.colorKey(cover)
            if let existing = pigments[key] {
                item.pigment = existing
            } else {
                let pigment = CratePigment()
                if let rgb = UserDefaults.standard.array(forKey: key) as? [Double], rgb.count == 3 {
                    pigment.value = CrateInk(rgb[0], rgb[1], rgb[2])
                }
                pigments[key] = pigment
                item.pigment = pigment
            }
        } else {
            item.pigment = CratePigment()
        }
        return item
    }

    private static func colorKey(_ url: URL) -> String {
        let identity = url.isFileURL ? url.lastPathComponent : url.absoluteString
        return "DualTune.crate.rgb." + Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
    }

    private func rebuild() {
        records = CrateRecord.records(playlists, recent: tracks, filter: filter).map(apply)
        sampling?.cancel()
        let missing = records.compactMap { item -> (URL, CratePigment)? in
            guard item.pigment.value == nil, let cover = item.cover else { return nil }
            return (cover, item.pigment)
        }
        sampling = Task {
            // Bounded prefetch is tied to the library snapshot, never to a virtual row.
            for start in stride(from: 0, to: missing.count, by: 4) {
                guard !Task.isCancelled else { return }
                await withTaskGroup(of: (Int, CrateInk?).self) { group in
                    for index in start..<min(start + 4, missing.count) {
                        let url = missing[index].0
                        group.addTask { (index, await CratePress.shared.ink(for: url)) }
                    }
                    for await (index, ink) in group {
                        guard let ink, !Task.isCancelled else { continue }
                        let (url, pigment) = missing[index]
                        UserDefaults.standard.set(ink.rgb, forKey: Self.colorKey(url))
                        pigment.value = ink
                    }
                }
            }
        }
    }

    func save(_ playlist: Playlist, name: String, jpeg: Data?, reset: Bool = false) async throws {
        let old = edits[playlist.id]
        var edit = old ?? CrateOverride()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        edit.name = trimmed.isEmpty || trimmed == playlist.displayTitleNormalized ? nil : trimmed
        if reset {
            edit = CrateOverride()
        } else if let jpeg {
            let file = UUID().uuidString + ".jpg"
            let url = CrateOverride.directory.appendingPathComponent(file)
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try jpeg.write(to: url, options: .atomic)
            }.value
            edit.file = file
            if let ink = await CratePress.shared.ink(for: url) {
                UserDefaults.standard.set(ink.rgb, forKey: Self.colorKey(url))
            }
        }
        var next = edits
        next[playlist.id] = edit.name == nil && edit.file == nil ? nil : edit
        UserDefaults.standard.set(try JSONEncoder().encode(next), forKey: Self.editsKey)
        edits = next
        rebuild()
        if let previous = old?.url, previous != edit.url {
            UserDefaults.standard.removeObject(forKey: Self.colorKey(previous))
            pigments[Self.colorKey(previous)] = nil
            try? FileManager.default.removeItem(at: previous)
        }
    }
}
