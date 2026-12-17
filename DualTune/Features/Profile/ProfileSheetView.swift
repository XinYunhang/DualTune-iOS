import SwiftUI

private struct ProfilePlatformSheetTarget: Identifiable {
    let platform: MusicPlatform

    var id: String { platform.rawValue }
}

/// Unified "我的" modal sheet opened from the top-right avatar button across primary tabs.
/// Houses NetEase / QQ Music account cards, quality/appearance/sleep timer settings,
/// and a collapsible Developer Tools section for live logs and public test streams.
struct ProfileSheetView: View {
    @Bindable var coordinator: AppCoordinator
    @ObservedObject var sleepTimer: SleepTimerManager
    @Environment(\.dismiss) private var dismiss

    @State private var qrSheetTarget: ProfilePlatformSheetTarget?
    @State private var cookieSheetTarget: ProfilePlatformSheetTarget?
    @State private var isDeveloperToolsExpanded: Bool = false
    @State private var audioCacheSizeText: String = ""
    @State private var devHapticTrigger: Int = 0
    @State private var isPresentingExpressiveSandbox: Bool = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(MusicPlatform.allCases) { platform in
                        platformAccountCard(for: platform)
                    }
                } header: {
                    HStack {
                        Text("音乐账号")
                        Spacer()
                        Button("全部刷新") {
                            Task {
                                await coordinator.refreshAllAuthStatuses()
                            }
                        }
                        .font(.caption.weight(.medium))
                        .disabled(!coordinator.refreshingPlatforms.isEmpty)
                    }
                }

                Section("播放与偏好") {
                    Picker("音质偏好", selection: $coordinator.preferredQuality) {
                        ForEach(PreferredAudioQuality.allCases) { quality in
                            Text(quality.displayTitle).tag(quality)
                        }
                    }

                    Picker("外观模式", selection: $coordinator.appearanceMode) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }

                    Picker("默认定时关闭", selection: $coordinator.defaultSleepTimerPreset) {
                        ForEach(DefaultSleepTimerPreset.allCases) { preset in
                            Text(preset.displayTitle).tag(preset)
                        }
                    }

                    Button {
                        if sleepTimer.isActive {
                            sleepTimer.cancel()
                        } else {
                            coordinator.startDefaultSleepTimer()
                        }
                    } label: {
                        HStack {
                            Label(
                                sleepTimer.isActive ? "取消当前定时关闭" : "立即开启默认定时（\(coordinator.defaultSleepTimerPreset.displayTitle)）",
                                systemImage: sleepTimer.isActive ? "moon.zzz.fill" : "moon.zzz"
                            )
                            Spacer()
                            if sleepTimer.isActive {
                                Text(sleepTimer.formattedRemaining ?? sleepTimer.activeOption.displayTitle)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Color.indigo)
                            }
                        }
                    }
                }

                Section {
                    DisclosureGroup("开发者工具", isExpanded: $isDeveloperToolsExpanded) {
                        Button {
                            devHapticTrigger += 1
                            isPresentingExpressiveSandbox = true
                        } label: {
                            Label("Expressive 动效沙盒", systemImage: "sparkles")
                        }
                        .sensoryFeedback(.impact(weight: .light), trigger: devHapticTrigger)

                        NavigationLink {
                            LogConsoleView(logger: coordinator.logger)
                        } label: {
                            Label("实时日志控制台", systemImage: "terminal")
                        }

                        Button {
                            devHapticTrigger += 1
                            coordinator.playPublicTestStreams()
                            dismiss()
                        } label: {
                            Label("播放测试流（公开音频）", systemImage: "waveform.badge.magnifyingglass")
                        }
                        .sensoryFeedback(.impact(weight: .light), trigger: devHapticTrigger)

                        Button {
                            devHapticTrigger += 1
                            coordinator.clearAudioFileCache()
                            audioCacheSizeText = coordinator.audioCacheSizeDescription()
                        } label: {
                            HStack {
                                Label("清理无损音频缓存", systemImage: "trash")
                                Spacer()
                                Text(audioCacheSizeText)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                        .sensoryFeedback(.impact(weight: .light), trigger: devHapticTrigger)
                    }
                    .onAppear {
                        audioCacheSizeText = coordinator.audioCacheSizeDescription()
                    }
                } footer: {
                    Text("DualTune · 纯客户端直连双源播放器")
                }
            }
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .sheet(item: $qrSheetTarget) { target in
                QRLoginSheetView(coordinator: coordinator, platform: target.platform)
            }
            .sheet(item: $cookieSheetTarget) { target in
                ManualCookieSheetView(coordinator: coordinator, platform: target.platform)
            }
            .fullScreenCover(isPresented: $isPresentingExpressiveSandbox) {
                ExpressivePlayerSandboxView()
            }
        }
    }

    private func platformAccountCard(for platform: MusicPlatform) -> some View {
        let status = coordinator.authStatuses[platform] ?? .loggedOut
        let isRefreshing = coordinator.refreshingPlatforms.contains(platform)
        let lastRefresh = coordinator.lastAuthRefresh[platform]

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(platform.displayName)
                    .font(.headline)
                    .foregroundStyle(Color.primary)

                Spacer()

                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    statusBadge(status)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                if let account = status.account {
                    HStack(spacing: 8) {
                        Text(account.nickname)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)

                        if account.isVIP {
                            Text(account.vipLabel ?? "VIP")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18))
                                .foregroundStyle(Color.orange)
                                .clipShape(Capsule())
                        }
                    }

                    Text("账号 ID：\(account.userId)")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                } else {
                    Text(status.statusDescription)
                        .font(.subheadline)
                        .foregroundStyle(statusColor(status))
                }

                Text("上次校验：\(formattedRefreshTime(lastRefresh))")
                    .font(.caption2)
                    .foregroundStyle(Color.secondary)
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
                    qrSheetTarget = ProfilePlatformSheetTarget(platform: platform)
                } label: {
                    Label("扫码登录", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    cookieSheetTarget = ProfilePlatformSheetTarget(platform: platform)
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
        .padding(.vertical, 4)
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
