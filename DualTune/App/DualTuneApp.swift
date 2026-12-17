import SwiftUI

@main
struct DualTuneApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var coordinator = AppCoordinator.shared

    var body: some Scene {
        WindowGroup {
            RootTabView(coordinator: coordinator)
                .preferredColorScheme(coordinator.appearanceMode.colorScheme)
                .task {
                    await coordinator.bootstrap()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase != .active {
                        coordinator.persistPlaybackSession()
                    }
                }
        }
    }
}
