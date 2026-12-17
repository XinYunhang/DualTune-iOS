import SwiftUI

/// Root 4-tab Apple Music-inspired shell with unified native iOS 26 Liquid Glass tab bar,
/// adaptive bottom playback accessory, and a top-level ZStack player presentation overlay
/// eliminating `.fullScreenCover` dismissal black screens.
struct RootTabView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var playerDragOffsetY: CGFloat = 0

    private var playerDragProgress: CGFloat {
        min(max(0, playerDragOffsetY / 380.0), 1.0)
    }

    private var backgroundScale: CGFloat {
        guard coordinator.isPresentingPlayerSheet else { return 1.0 }
        return 0.94 + 0.06 * playerDragProgress
    }

    private var backgroundDimOpacity: Double {
        guard coordinator.isPresentingPlayerSheet else { return 0.0 }
        return 0.28 * Double(1.0 - playerDragProgress)
    }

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
                    playerDragOffsetY = 0
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                        coordinator.isPresentingPlayerSheet = true
                    }
                }
            }
            .clippedIfCovered(radius: coordinator.isPresentingPlayerSheet ? 24 * (1.0 - playerDragProgress) : 0)
            .scaleEffect(backgroundScale)
            .overlay {
                Color.black
                    .opacity(backgroundDimOpacity)
                    .ignoresSafeArea(.all)
                    .allowsHitTesting(false)
            }
            .allowsHitTesting(!coordinator.isPresentingPlayerSheet)
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: coordinator.isPresentingPlayerSheet)

            if coordinator.isPresentingPlayerSheet {
                FullScreenPlayerView(
                    coordinator: coordinator,
                    audioEngine: coordinator.audioEngine,
                    sleepTimer: coordinator.sleepTimer,
                    dismissDragOffsetY: $playerDragOffsetY
                ) {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                        coordinator.isPresentingPlayerSheet = false
                        playerDragOffsetY = 0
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
    func clippedIfCovered(radius: CGFloat) -> some View {
        if radius > 0.5 {
            clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            self
        }
    }
}
