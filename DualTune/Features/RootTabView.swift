import SwiftUI

/// Root 4-tab Apple Music-inspired shell with unified native iOS 26 Liquid Glass tab bar,
/// adaptive bottom playback accessory, and system native `.fullScreenCover` + `.navigationTransition(.zoom)`.
struct RootTabView: View {
    @Bindable var coordinator: AppCoordinator
    @Namespace private var playerNamespace
    @StateObject private var crate = CrateStore()

    var body: some View {
        let snapshot = CrateLibrary(coordinator)
        TabView(selection: $coordinator.selectedRootTab) {
            Tab("主页", systemImage: "house", value: RootTab.home) {
                HomeView(coordinator: coordinator)
            }

            Tab("探索", systemImage: "safari", value: RootTab.explore) {
                ExplorePlaceholderView(coordinator: coordinator)
            }

            Tab("资料库", systemImage: "rectangle.stack", value: RootTab.library) {
                CrateLibraryView(coordinator: coordinator)
            }

            Tab("搜索", systemImage: "magnifyingglass", value: RootTab.search) {
                SearchPlaybackView(coordinator: coordinator)
            }
        }
        .environmentObject(crate)
        .task(id: snapshot) { await crate.synchronize(snapshot, cache: coordinator.cacheStore) }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerBarView(audioEngine: coordinator.audioEngine) {
                coordinator.isPresentingPlayerSheet = true
            }
            .matchedTransitionSource(id: "playerTransition", in: playerNamespace) { source in
                source.clipShape(.rect(cornerRadius: 28, style: .continuous))
            }
        }
        .fullScreenCover(isPresented: $coordinator.isPresentingPlayerSheet) {
            FullScreenPlayerView(
                coordinator: coordinator,
                audioEngine: coordinator.audioEngine,
                sleepTimer: coordinator.sleepTimer
            )
            .presentationBackground(.clear)
            .navigationTransition(.zoom(sourceID: "playerTransition", in: playerNamespace))
        }
        .sheet(isPresented: $coordinator.isPresentingProfileSheet) {
            ProfileSheetView(
                coordinator: coordinator,
                sleepTimer: coordinator.sleepTimer
            )
        }
        .overlay(alignment: .top) {
            if let toast = coordinator.transientToast {
                Text(toast)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.top, 56)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}
