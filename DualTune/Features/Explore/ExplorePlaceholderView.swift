import SwiftUI

struct ExplorePlaceholderView: View {
    let coordinator: AppCoordinator
    @State private var playlists: [Playlist] = []
    @State private var ready = false
    @State private var filter = CrateFilter.all
    @State private var spines = false
    @State private var focus: String?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let library = CrateLibrary(coordinator)
        NavigationStack {
            CrateBrowser(coordinator: coordinator, playlists: playlists,
                         loading: !ready || library.loading, filter: filter,
                         spines: spines, focus: $focus)
                .safeAreaInset(edge: .bottom, spacing: 0) { filters }
                .unifiedTabHeader("唱片架", coordinator: coordinator) {
                    Button {
                        withAnimation(reduced ? .smooth : .spring(duration: 0.42)) {
                            spines.toggle()
                        }
                    } label: {
                        Label(spines ? "翻阅" : "侧脊", systemImage: spines ? "square.stack" : "books.vertical")
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .glassEffect(.regular.interactive(), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .sensoryFeedback(.selection, trigger: spines)
                .task(id: library) {
                    let items = await library.merged(using: coordinator.cacheStore)
                    guard !Task.isCancelled else { return }
                    playlists = items
                    ready = true
                }
        }
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(CrateFilter.allCases, id: \.self) { item in
                    Button {
                        withAnimation(.smooth(duration: 0.32)) {
                            focus = nil
                            filter = item
                        }
                    } label: {
                        Text(item.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .foregroundStyle(filter == item ? Color(.systemBackground) : Color.primary)
                            .glassEffect(.regular.tint(filter == item ? .primary : nil).interactive(), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(item == filter ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollIndicators(.hidden)
        .sensoryFeedback(.selection, trigger: filter)
    }
}

private struct CrateBrowser: View {
    let coordinator: AppCoordinator
    @Namespace private var playlistNamespace
    let playlists: [Playlist]
    let loading: Bool
    let filter: CrateFilter
    let spines: Bool
    @Binding var focus: String?
    @State private var tint = Color.secondary
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let tracks = filter == .recent ? coordinator.recentTracks : []
        let records = CrateRecord.records(playlists, recent: tracks, filter: filter)
        let current = records.first { $0.id == focus } ?? records.first
        Group {
            if records.isEmpty {
                if loading && filter != .recent {
                    ProgressView("正在整理唱片架")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            RoundedRectangle(cornerRadius: 8).fill(.secondary.opacity(0.1))
                                .aspectRatio(1, contentMode: .fit).padding(40)
                        }
                } else {
                    ContentUnavailableView(filter == .recent ? "暂无播放记录" : "暂无歌单",
                                           systemImage: "opticaldisc",
                                           description: Text(filter == .all ? "请登录音乐平台或刷新资料库" : "试试其他筛选条件"))
                }
            } else {
                GeometryReader { viewport in
                    let disableTilt = spines || reduced
                    let side = max(1, min(viewport.size.width - 44, viewport.size.height * 0.62))
                    ScrollView {
                        LazyVStack(spacing: spines ? 1 : 16) {
                            ForEach(records) { record in
                                entry(record, tracks: tracks)
                                    .buttonStyle(.plain)
                                    .frame(width: spines ? max(1, viewport.size.width - 28) : side,
                                           height: spines ? nil : side)
                                    .scrollTransition(.interactive, axis: .vertical) { view, phase in
                                        let amount: CGFloat = disableTilt ? 0 : CGFloat(phase.value)
                                        let angle = Angle.degrees(-63 * Double(amount))
                                        let scale: CGFloat = 1 - abs(amount) * 0.12
                                        let shift: CGFloat = -amount * side * 0.22
                                        return view
                                            .rotation3DEffect(angle, axis: (x: 1, y: 0, z: 0), perspective: 0.65)
                                            .scaleEffect(scale)
                                            .offset(y: shift)
                                    }
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .contentMargins(.vertical, spines ? 10 : (viewport.size.height - side) / 2, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned(limitBehavior: spines ? .never : .alwaysByOne, anchor: .center))
                    .scrollPosition(id: $focus, anchor: .center)
                    .scrollIndicators(.hidden)
                    .id(filter)
                }
            }
        }
        .background {
            LinearGradient(colors: [tint.opacity(0.28), tint.opacity(0.65), tint.opacity(0.12)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
        .task(id: current?.cover) {
            var color = Color.secondary
            if let url = current?.cover, let ink = await CratePress.shared.ink(for: url) {
                color = ink.paper
            }
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.55)) { tint = color }
        }
    }

    @ViewBuilder private func entry(_ record: CrateRecord, tracks: [Track]) -> some View {
        if let playlist = record.playlist {
            PlaylistZoomLink(playlist: playlist, coordinator: coordinator, namespace: playlistNamespace) {
                CrateSleeve(record: record, spine: spines)
            }
        } else if let index = record.trackIndex {
            Button {
                coordinator.playPlaylistTracks(tracks, startIndex: index)
            } label: {
                CrateSleeve(record: record, spine: spines)
            }
        }
    }
}
