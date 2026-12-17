import SwiftUI

private struct CrateSession: Identifiable {
    let records: [CrateRecord]
    let tracks: [Track]
    let start: Int
    var id: String { records[start].id }
}

struct ExplorePlaceholderView: View {
    let coordinator: AppCoordinator
    @State private var playlists: [Playlist] = []
    @State private var ready = false
    @State private var filter = CrateFilter.all
    @State private var session: CrateSession?
    @State private var destination: Playlist?
    @State private var pending: Playlist?
    @State private var selected: String?
    @Namespace private var transition

    var body: some View {
        let library = CrateLibrary(coordinator)
        let tracks = filter == .recent ? coordinator.recentTracks : []
        let records = CrateRecord.records(playlists, recent: tracks, filter: filter)
        NavigationStack {
            Group {
                if !records.isEmpty {
                    shelf(records, tracks: tracks)
                } else if filter != .recent && (!ready || library.loading) {
                    VStack(spacing: 3) {
                        ForEach(0..<9) { _ in
                            RoundedRectangle(cornerRadius: 4).fill(.secondary.opacity(0.12)).frame(height: 46)
                        }
                    }
                    .padding(.horizontal, 10)
                    .overlay { ProgressView() }
                } else {
                    ContentUnavailableView(filter == .recent ? "暂无播放记录" : "暂无歌单",
                                           systemImage: "opticaldisc",
                                           description: Text(filter == .all ? "请登录音乐平台或刷新资料库" : "试试其他筛选条件"))
                }
            }
            .unifiedTabHeader("唱片架", coordinator: coordinator) {
                Menu {
                    Picker("来源", selection: $filter) {
                        ForEach(CrateFilter.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                } label: {
                    Label(filter.rawValue, systemImage: "line.3.horizontal.decrease")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .glassEffect(.regular.interactive(), in: Capsule())
                }
            }
            .sensoryFeedback(.selection, trigger: filter)
            .sensoryFeedback(.impact(weight: .light), trigger: session?.id)
            .task(id: library) {
                let items = await library.merged(using: coordinator.cacheStore)
                guard !Task.isCancelled else { return }
                playlists = items
                ready = true
            }
            .navigationDestination(item: $destination) { playlist in
                PlaylistDetailView(playlist: playlist, coordinator: coordinator, audioEngine: coordinator.audioEngine)
                    .navigationTransition(.zoom(sourceID: "list/" + playlist.id, in: transition))
            }
            .fullScreenCover(item: $session, onDismiss: {
                if let pending {
                    destination = pending
                    self.pending = nil
                }
            }) { snapshot in
                CratePlayer(session: snapshot, selected: $selected) { item in
                    if let playlist = item.playlist {
                        pending = playlist
                    } else if let index = item.trackIndex {
                        coordinator.playPlaylistTracks(snapshot.tracks, startIndex: index)
                    }
                    session = nil
                }
                .navigationTransition(.zoom(sourceID: selected ?? snapshot.id, in: transition))
            }
        }
    }

    private func shelf(_ records: [CrateRecord], tracks: [Track]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(records.enumerated()), id: \.element.id) { index, item in
                        Button {
                            selected = item.id
                            session = CrateSession(records: records, tracks: tracks, start: index)
                        } label: {
                            CrateRow(record: item)
                                .matchedTransitionSource(id: item.id, in: transition)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(item.title)，\(item.platform.displayName)，\(item.subtitle)")
                        .accessibilityHint("展开唱片")
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 14)
            }
            .scrollIndicators(.hidden)
            .background(Color(uiColor: .systemBackground))
            .onChange(of: selected) { old, new in
                if let new, old != nil, session != nil { proxy.scrollTo(new, anchor: .center) }
            }
        }
        .id(filter)
    }
}

private struct CratePlayer: View {
    let session: CrateSession
    @Binding var selected: String?
    let open: (CrateRecord) -> Void
    @State private var index: Int
    @State private var tint: Color
    @State private var rotation = 0
    @State private var pinned = false
    @State private var tiltEnabled = true
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(session: CrateSession, selected: Binding<String?>, open: @escaping (CrateRecord) -> Void) {
        self.session = session
        _selected = selected
        self.open = open
        _index = State(initialValue: session.start)
        _tint = State(initialValue: session.records[session.start].stock.paper)
    }

    private var current: CrateRecord { session.records[index] }

    var body: some View {
        GeometryReader { area in
            let turned = rotation != 0
            let size = turned ? CGSize(width: area.size.height, height: area.size.width) : area.size
            let wide = size.width > size.height
            ZStack {
                RadialGradient(colors: [tint.opacity(0.68), tint.opacity(0.26), .black],
                               center: .center, startRadius: 0, endRadius: max(size.width, size.height) * 0.65)
                    .animation(.smooth(duration: 0.5), value: tint)
                CrateStage(records: session.records, index: index, wide: wide, reduced: reduced,
                           tiltRotation: tiltEnabled && phase == .active ? rotation : 0) { item, ink in
                    tint = ink.paper
                    if item != index {
                        index = item
                        selected = current.id
                    }
                } open: {
                    open(current)
                } close: {
                    dismiss()
                }
                .padding(.top, wide ? 31 : 50)
                .padding(.bottom, wide ? 10 : 31)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(current.title)
                .accessibilityHint(current.playlist == nil ? "播放" : "打开歌单")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { open(current) }

                VStack {
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.backward").frame(width: 42, height: 42)
                        }
                        .accessibilityLabel("返回唱片架")
                        Spacer()
                        if wide {
                            Text(current.title).font(.subheadline.bold())
                            Text(current.subtitle).font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("唱片架").font(.headline)
                        }
                        Spacer()
                        if wide {
                            Button {
                                tiltEnabled.toggle()
                            } label: {
                                Image(systemName: tiltEnabled ? "gyroscope" : "pause.circle")
                                    .frame(width: 42, height: 42)
                            }
                            .accessibilityLabel(tiltEnabled ? "暂停倾斜滚动" : "启用倾斜滚动")
                            Button {
                                pinned.toggle()
                                if !pinned { followOrientation() }
                            } label: {
                                Image(systemName: pinned ? "lock.fill" : "lock.open")
                                    .frame(width: 42, height: 42)
                                    .background(.white.opacity(pinned ? 0.18 : 0), in: Circle())
                            }
                            .accessibilityLabel(pinned ? "取消固定横屏" : "固定横屏")
                        }
                        Button {
                            pinned = false
                            turn(turned ? 0 : 90)
                        } label: {
                            Image(systemName: "rotate.right").frame(width: 42, height: 42)
                        }
                        .accessibilityLabel(turned ? "切换竖屏" : "切换横屏")
                    }
                    .lineLimit(1)
                    .padding(.horizontal, wide ? 46 : 14)
                    .padding(.top, wide ? 2 : max(44, area.safeAreaInsets.top))
                    Spacer()
                }
            }
            .frame(width: size.width, height: size.height)
            .rotationEffect(.degrees(Double(rotation)))
            .position(x: area.size.width / 2, y: area.size.height / 2)
        }
        .background(.black)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .sensoryFeedback(.impact(weight: .light, intensity: 0.65), trigger: index)
        .sensoryFeedback(.impact(weight: .medium), trigger: pinned)
        .sensoryFeedback(.selection, trigger: tiltEnabled)
        .sensoryFeedback(.selection, trigger: rotation)
        .onAppear {
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            followOrientation()
        }
        .onDisappear { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            followOrientation()
        }
    }

    private func followOrientation() {
        guard !pinned else { return }
        switch UIDevice.current.orientation {
        case .landscapeLeft: turn(90)
        case .landscapeRight: turn(-90)
        case .portrait: turn(0)
        default: break
        }
    }

    private func turn(_ degrees: Int) {
        withAnimation(reduced ? nil : .smooth(duration: 0.36)) { rotation = degrees }
    }
}
