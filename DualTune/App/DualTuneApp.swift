import SwiftUI

@main
struct DualTuneApp: App {
    @State private var coordinator = AppCoordinator.shared

    var body: some Scene {
        WindowGroup {
            RootTabView(coordinator: coordinator)
                .preferredColorScheme(coordinator.appearanceMode.colorScheme)
                .task {
                    await coordinator.bootstrap()
                }
        }
    }
}
