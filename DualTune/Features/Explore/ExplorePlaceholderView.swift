import SwiftUI

struct ExplorePlaceholderView: View {
    let coordinator: AppCoordinator

    var body: some View {
        NavigationStack {
            ContentUnavailableView("探索", systemImage: "safari", description: Text("更多内容即将上线"))
                .unifiedTabHeader("探索", coordinator: coordinator)
        }
    }
}
