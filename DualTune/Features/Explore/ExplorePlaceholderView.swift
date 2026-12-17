import SwiftUI

/// Tab 2: Minimal Liquid Glass placeholder for the upcoming vertical discovery feed.
struct ExplorePlaceholderView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var jumpHapticTrigger: Int = 0

    var body: some View {
        NavigationStack {
            VStack {
                Spacer()

                VStack(spacing: 18) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 72, height: 72)
                        Image(systemName: "sparkles")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }

                    VStack(spacing: 6) {
                        Text("探索")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(Color.primary)

                        Text("垂直刷歌流即将上线")
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary)
                    }

                    HStack(spacing: 12) {
                        Button {
                            jumpHapticTrigger += 1
                            coordinator.selectedRootTab = .home
                        } label: {
                            Text("前往主页")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.primary)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .glassEffect(.regular.interactive(), in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            jumpHapticTrigger += 1
                            coordinator.selectedRootTab = .library
                        } label: {
                            Text("浏览资料库")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.primary)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .glassEffect(.regular.interactive(), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .sensoryFeedback(.impact(weight: .light), trigger: jumpHapticTrigger)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 34)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .padding(.horizontal, 24)

                Spacer()
            }
            .navigationTitle("探索")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    AvatarButtonView(coordinator: coordinator)
                }
            }
        }
    }
}
