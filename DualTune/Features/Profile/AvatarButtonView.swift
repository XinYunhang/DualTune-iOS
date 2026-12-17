import SwiftUI

/// Circular Liquid Glass top-right profile entry used across Home, Explore, and Library.
struct AvatarButtonView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var tapCount: Int = 0

    private var account: UserAccount? {
        coordinator.primaryAuthenticatedAccount
    }

    var body: some View {
        Button {
            tapCount += 1
            coordinator.isPresentingProfileSheet = true
        } label: {
            avatarContent
                .frame(width: 36, height: 36)
                .clipShape(Circle())
                .glassEffect(.regular.interactive(), in: Circle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: tapCount)
        .accessibilityLabel("我的账号与设置")
    }

    @ViewBuilder
    private var avatarContent: some View {
        if let avatarURL = account?.avatarURL {
            AsyncImage(url: avatarURL) { phase in
                switch phase {
                case let .success(image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    initialOrIconView
                }
            }
        } else {
            initialOrIconView
        }
    }

    @ViewBuilder
    private var initialOrIconView: some View {
        if let nickname = account?.nickname.trimmingCharacters(in: .whitespacesAndNewlines),
           let first = nickname.first {
            ZStack {
                Color.accentColor.opacity(0.22)
                Text(String(first))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
            }
        } else {
            Image(systemName: "person.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
        }
    }
}
