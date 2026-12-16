import SwiftUI

private struct PlatformSheetTarget: Identifiable {
    let platform: MusicPlatform

    var id: String { platform.rawValue }
}

/// Tab 3: Dual-platform authentication management (status refresh, QR login, manual Cookie import, logout).
struct AccountManagementView: View {
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var audioEngine: StreamAudioEngine
    @ObservedObject var sleepTimer: SleepTimerManager

    @State private var qrSheetTarget: PlatformSheetTarget?
    @State private var cookieSheetTarget: PlatformSheetTarget?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ForEach(MusicPlatform.allCases) { platform in
                        platformCard(for: platform)
                    }
                    audioPreferencesCard
                }
                .padding()
            }
            .navigationTitle("账号管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("全部刷新") {
                        Task {
                            await coordinator.refreshAllAuthStatuses()
                        }
                    }
                    .disabled(!coordinator.refreshingPlatforms.isEmpty)
                }
            }
            .sheet(item: $qrSheetTarget) { target in
                QRLoginSheetView(coordinator: coordinator, platform: target.platform)
            }
            .sheet(item: $cookieSheetTarget) { target in
                ManualCookieSheetView(coordinator: coordinator, platform: target.platform)
            }
            .safeAreaInset(edge: .bottom) {
                MiniPlayerBarView(
                    audioEngine: audioEngine,
                    sleepTimer: sleepTimer
                ) {
                    coordinator.isPresentingPlayerSheet = true
                }
            }
        }
    }

    private var audioPreferencesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("播放设置 · 默认音质偏好", systemImage: "hifispeaker")
                    .font(.headline)
                Spacer()
                Text(coordinator.preferredQuality.shortLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }

            Picker("音质偏好", selection: $coordinator.preferredQuality) {
                ForEach(PreferredAudioQuality.allCases) { quality in
                    Text(quality.shortLabel).tag(quality)
                }
            }
            .pickerStyle(.segmented)

            Text(coordinator.preferredQuality.detailDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func platformCard(for platform: MusicPlatform) -> some View {
        let status = coordinator.authStatuses[platform] ?? .loggedOut
        let isRefreshing = coordinator.refreshingPlatforms.contains(platform)
        let lastRefresh = coordinator.lastAuthRefresh[platform]

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Text(platform.displayName)
                        .font(.headline)
                    Text(platform.shortTag)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(platform == .netease ? Color.red.opacity(0.15) : Color.green.opacity(0.15))
                        .foregroundStyle(platform == .netease ? .red : .green)
                        .clipShape(Capsule())
                }

                Spacer()

                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    statusBadge(status)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                if let account = status.account {
                    HStack(spacing: 8) {
                        Text(account.nickname)
                            .font(.subheadline.weight(.semibold))

                        if account.isVIP {
                            Text(account.vipLabel ?? "VIP")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18))
                                .foregroundStyle(.orange)
                                .clipShape(Capsule())
                        } else {
                            Text("非 VIP")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15))
                                .foregroundStyle(.secondary)
                                .clipShape(Capsule())
                        }
                    }

                    Text("账号 ID：\(account.userId)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(status.statusDescription)
                        .font(.subheadline)
                        .foregroundStyle(statusColor(status))
                }

                Text("上次校验：\(formattedRefreshTime(lastRefresh))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                Button {
                    Task {
                        await coordinator.refreshAuthStatus(for: platform)
                    }
                } label: {
                    Label("刷新状态", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isRefreshing)

                Button {
                    qrSheetTarget = PlatformSheetTarget(platform: platform)
                } label: {
                    Label("扫码登录", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    cookieSheetTarget = PlatformSheetTarget(platform: platform)
                } label: {
                    Label("粘贴 Cookie", systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    Task {
                        await coordinator.logout(platform: platform)
                    }
                } label: {
                    Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!status.isAuthenticated && coordinator.keychain.loadCredentials(for: platform) == nil)
            }
            .font(.caption.weight(.medium))
        }
        .padding(14)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func statusBadge(_ status: AuthStatus) -> some View {
        let text: String
        switch status {
        case .authenticated:
            text = "已登录"
        case .expired:
            text = "已过期"
        case .awaitingQRScan, .qrScannedAwaitingConfirm:
            text = "登录中"
        case .loggedOut:
            text = "未登录"
        }
        return Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(statusColor(status).opacity(0.15))
            .foregroundStyle(statusColor(status))
            .clipShape(Capsule())
    }

    private func statusColor(_ status: AuthStatus) -> Color {
        switch status {
        case .authenticated:
            return .green
        case .expired:
            return .orange
        case .awaitingQRScan, .qrScannedAwaitingConfirm:
            return .blue
        case .loggedOut:
            return .secondary
        }
    }

    private func formattedRefreshTime(_ date: Date?) -> String {
        guard let date else { return "尚未刷新" }
        return date.formatted(date: .omitted, time: .standard)
    }
}
