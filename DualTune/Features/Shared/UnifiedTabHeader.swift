import SwiftUI

private struct UnifiedTabHeader<Actions: View>: View {
    let title: String
    let coordinator: AppCoordinator
    let actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 0)
            actions
            AvatarButtonView(coordinator: coordinator)
                .frame(width: 36, height: 36)
        }
        .frame(height: 48)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

extension View {
    func unifiedTabHeader<Actions: View>(
        _ title: String, coordinator: AppCoordinator,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) -> some View {
        VStack(spacing: 0) {
            UnifiedTabHeader(title: title, coordinator: coordinator, actions: actions())
            self
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .toolbar(.hidden, for: .navigationBar)
    }
}
