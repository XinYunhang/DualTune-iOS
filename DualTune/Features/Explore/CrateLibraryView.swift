import SwiftUI

struct CrateLibraryView: View {
    let coordinator: AppCoordinator
    @EnvironmentObject private var store: CrateStore
    @State private var session: CrateSession?
    @State private var editing: Playlist?

    var body: some View {
        if store.grid {
            PlaylistsView(coordinator: coordinator)
        } else {
            NavigationStack {
                content
                    .unifiedTabHeader("资料库", coordinator: coordinator) {
                        Menu {
                            Picker("来源", selection: $store.filter) {
                                ForEach(CrateFilter.allCases, id: \.self) { item in
                                    Text(item.rawValue).tag(item)
                                }
                            }
                            Button("方形网格", systemImage: "square.grid.2x2") { store.grid = true }
                            Button("刷新资料库", systemImage: "arrow.clockwise") {
                                Task { await coordinator.refreshPlaylists(silent: true, force: true) }
                            }
                        } label: {
                            Label(store.filter.rawValue, systemImage: "line.3.horizontal.decrease")
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .glassEffect(.regular.interactive(), in: Capsule())
                        }
                    }
                    .sensoryFeedback(.selection, trigger: store.filter)
                    .sensoryFeedback(.impact(weight: .light), trigger: session?.id)
                    .sheet(item: $editing) { CrateEditor(playlist: $0, store: store) }
                    .fullScreenCover(item: $session) { snapshot in
                        CratePlayer(session: snapshot, coordinator: coordinator)
                            .interactiveDismissDisabled(true)
                    }
            }
        }
    }

    @ViewBuilder private var content: some View {
        let records = store.records
        if !records.isEmpty {
            // One fixed-height child per virtual slot. No boundary callbacks or data mutations.
            let middle = 50_000
            let count = records.count == 1 ? 1 : 2 * middle + 1
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(0..<count, id: \.self) { slot in
                        let index = ((slot - middle) % records.count + records.count) % records.count
                        let item = records[index]
                        Button {
                            session = CrateSession(records: records, tracks: store.tracks, start: index)
                        } label: {
                            PrintedSpine(record: item)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.title)，\(item.platform.displayName)，\(item.subtitle)")
                        .accessibilityHint("展开唱片")
                        .contextMenu {
                            if let playlist = item.playlist {
                                Button("自定义封面与名称", systemImage: "pencil") { editing = playlist }
                            }
                        }
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 14)
            }
            .defaultScrollAnchor(.center, for: .initialOffset)
            .scrollIndicators(.hidden)
            .id(store.filter)
        } else if !store.ready || (store.filter != .recent && (coordinator.isLoadingPlaylists || !coordinator.hasLoadedInitialSession)) {
            VStack(spacing: 3) {
                ForEach(0..<9) { _ in
                    RoundedRectangle(cornerRadius: 4).fill(.secondary.opacity(0.12)).frame(height: 46)
                }
            }
            .padding(.horizontal, 10)
            .overlay { ProgressView() }
        } else {
            ContentUnavailableView(store.filter == .recent ? "暂无播放记录" : "暂无歌单",
                                   systemImage: "opticaldisc",
                                   description: Text(store.filter == .all ? "请登录音乐平台或刷新资料库" : "试试其他筛选条件"))
        }
    }
}

private struct PrintedSpine: View {
    let record: CrateRecord

    var body: some View {
        CrateSpine(record: record, ink: record.pigment.value ?? record.stock)
            .frame(height: 47)
            .clipShape(.rect(cornerRadius: 4))
    }
}
