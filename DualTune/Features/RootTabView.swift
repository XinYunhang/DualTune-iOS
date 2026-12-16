import SwiftUI

private enum RootTab: Hashable {
    case search
    case playlists
    case queue
    case account
    case logs
}

/// Root 5-tab shell hosting Search, Playlists, Queue, Account Management, and Log Console.
struct RootTabView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var selectedTab: RootTab = .search

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("搜索", systemImage: "magnifyingglass", value: RootTab.search) {
                SearchPlaybackView(
                    coordinator: coordinator,
                    audioEngine: coordinator.audioEngine,
                    sleepTimer: coordinator.sleepTimer
                )
            }

            Tab("歌单", systemImage: "music.note.list", value: RootTab.playlists) {
                PlaylistsView(
                    coordinator: coordinator,
                    audioEngine: coordinator.audioEngine,
                    sleepTimer: coordinator.sleepTimer
                )
            }

            Tab("队列", systemImage: "list.bullet", value: RootTab.queue) {
                PlayQueueView(
                    coordinator: coordinator,
                    audioEngine: coordinator.audioEngine,
                    sleepTimer: coordinator.sleepTimer
                )
            }

            Tab("账号", systemImage: "person.crop.circle", value: RootTab.account) {
                AccountManagementView(
                    coordinator: coordinator,
                    audioEngine: coordinator.audioEngine,
                    sleepTimer: coordinator.sleepTimer
                )
            }

            Tab("日志", systemImage: "terminal", value: RootTab.logs) {
                LogConsoleView(logger: coordinator.logger)
            }
        }
        .sheet(isPresented: $coordinator.isPresentingPlayerSheet) {
            MiniPlayerSheetView(
                coordinator: coordinator,
                audioEngine: coordinator.audioEngine,
                sleepTimer: coordinator.sleepTimer
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .overlay(alignment: .top) {
            if let toast = coordinator.transientToast {
                Text(toast)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.thinMaterial)
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
                    .padding(.top, 54)
                    .transition(.opacity)
            }
        }
    }
}
