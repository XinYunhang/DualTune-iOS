import SwiftUI

private enum CacheCategory: String, CaseIterable, Identifiable, Sendable {
    case audio = "无损音频"
    case images = "封面图片"
    case library = "歌单与歌词"

    var id: Self { self }
    var color: Color {
        switch self {
        case .audio: .pink
        case .images: .indigo
        case .library: .teal
        }
    }
}

struct StorageSection: View {
    let coordinator: AppCoordinator
    @State private var sizes: [CacheCategory: Int64] = [:]
    @State private var busy = false
    @State private var feedback = 0
    @State private var message: String?

    private var total: Int64 { sizes.values.reduce(0, +) }

    var body: some View {
        Section("存储空间") {
            VStack(spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("缓存占用").font(.subheadline)
                    Spacer()
                    Text(sizes.isEmpty ? "正在统计…" : formatted(total))
                        .font(.headline.monospacedDigit())
                        .contentTransition(.numericText())
                }
                GeometryReader { proxy in
                    HStack(spacing: 0) {
                        ForEach(CacheCategory.allCases) { category in
                            category.color.frame(width: proxy.size.width * CGFloat(sizes[category] ?? 0) / CGFloat(max(total, 1)))
                        }
                    }
                }
                .frame(height: 13)
                .background(.quaternary)
                .clipShape(Capsule())
                .accessibilityHidden(true)

                ForEach(CacheCategory.allCases) { category in
                    let count = sizes[category] ?? 0
                    HStack(spacing: 9) {
                        Circle().fill(category.color).frame(width: 9, height: 9)
                        Text(category.rawValue).font(.subheadline)
                        Spacer(minLength: 0)
                        Text(sizes.isEmpty ? "—" : formatted(count))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("\(count) 字节")
                        Button("清理") { clear([category]) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("清理\(category.rawValue)缓存")
                            .disabled(busy || count == 0)
                    }
                }
                Divider()
                Button("一键清理全部缓存", role: .destructive) { clear(CacheCategory.allCases) }
                    .buttonStyle(.borderless)
                    .disabled(busy || total == 0)
                if let message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
            .sensoryFeedback(.impact(weight: .light), trigger: feedback)
            .task { await refresh(removing: []) }
        }
    }

    private func formatted(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file, spellsOutZero: false))
    }

    private func clear(_ categories: [CacheCategory]) {
        Task { await refresh(removing: categories) }
    }

    private func refresh(removing categories: [CacheCategory]) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = nil
        let store = coordinator.cacheStore
        if categories.contains(.library) { coordinator.clearCachedLyricsInMemory() }
        let updated = await Task.detached(priority: .utility) {
            let audio = AudioFileCacheManager.shared
            let images = ImageCacheManager.shared
            if categories.contains(.audio) { audio.clearAllCache() }
            if categories.contains(.images) { images.clearCache() }
            if categories.contains(.library) { store.clearMetadataCache() }
            return [CacheCategory.audio: audio.totalCacheBytes(),
                    .images: images.totalCacheBytes(),
                    .library: store.metadataCacheBytes()]
        }.value
        withAnimation(.smooth(duration: 0.32)) { sizes = updated }
        if !categories.isEmpty {
            feedback += 1
            message = categories.contains { updated[$0, default: 0] > 0 }
                ? "仍有缓存文件，可能正在使用或重新下载。"
                : "已清理，播放进度和歌词偏移已保留。"
        }
    }
}
