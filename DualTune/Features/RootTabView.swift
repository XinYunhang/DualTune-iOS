import SwiftUI

/// Root 4-tab Apple Music-inspired shell with unified native iOS 26 Liquid Glass tab bar,
/// adaptive bottom playback accessory, and a top-level ZStack player overlay.
/// Avoids per-pixel drag binding on `TabView` so player pull-to-dismiss never re-samples Liquid Glass.
struct RootTabView: View {
    @Bindable var coordinator: AppCoordinator

    var body: some View {
        ZStack {
            TabView(selection: $coordinator.selectedRootTab) {
                Tab("主页", systemImage: "house", value: RootTab.home) {
                    HomeView(coordinator: coordinator)
                }

                Tab("探索", systemImage: "safari", value: RootTab.explore) {
                    ExplorePlaceholderView(coordinator: coordinator)
                }

                Tab("资料库", systemImage: "rectangle.stack", value: RootTab.library) {
                    PlaylistsView(coordinator: coordinator)
                }

                Tab("搜索", systemImage: "magnifyingglass", value: RootTab.search) {
                    SearchPlaybackView(
                        coordinator: coordinator,
                        audioEngine: coordinator.audioEngine
                    )
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory {
                MiniPlayerBarView(audioEngine: coordinator.audioEngine) {
                    withAnimation(.spring(response: 0.40, dampingFraction: 0.86)) {
                        coordinator.isPresentingPlayerSheet = true
                    }
                }
            }
            .clippedIfCovered(active: coordinator.isPresentingPlayerSheet)
            .scaleEffect(coordinator.isPresentingPlayerSheet ? 0.95 : 1.0)
            .overlay {
                Color.black
                    .opacity(coordinator.isPresentingPlayerSheet ? 0.26 : 0.0)
                    .ignoresSafeArea(.all)
                    .allowsHitTesting(false)
            }
            .allowsHitTesting(!coordinator.isPresentingPlayerSheet)
            .animation(.spring(response: 0.40, dampingFraction: 0.86), value: coordinator.isPresentingPlayerSheet)

            if coordinator.isPresentingPlayerSheet {
                FullScreenPlayerView(
                    coordinator: coordinator,
                    audioEngine: coordinator.audioEngine,
                    sleepTimer: coordinator.sleepTimer
                ) {
                    withAnimation(.spring(response: 0.40, dampingFraction: 0.86)) {
                        coordinator.isPresentingPlayerSheet = false
                    }
                }
                .transition(.move(edge: .bottom))
                .zIndex(10)
            }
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

private extension View {
    @ViewBuilder
    func clippedIfCovered(active: Bool) -> some View {
        if active {
            clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        } else {
            self
        }
    }
}
