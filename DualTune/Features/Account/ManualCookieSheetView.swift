import SwiftUI
import UIKit

/// Modal sheet for pasting raw Cookie strings from desktop browsers as a reliable login fallback.
struct ManualCookieSheetView: View {
    @Bindable var coordinator: AppCoordinator
    let platform: MusicPlatform
    @Environment(\.dismiss) private var dismiss

    @State private var rawCookieText: String = ""
    @State private var isSubmitting = false
    @State private var feedbackMessage: String?
    @State private var isSuccess = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(cookieHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Button {
                        if let pasteboardText = UIPasteboard.general.string {
                            rawCookieText = pasteboardText
                        }
                    } label: {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    if !rawCookieText.isEmpty {
                        Button("清空") {
                            rawCookieText = ""
                            feedbackMessage = nil
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                TextEditor(text: $rawCookieText)
                    .font(.system(.caption, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(8)
                    .frame(minHeight: 160)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                    )

                if let feedbackMessage {
                    Text(feedbackMessage)
                        .font(.caption)
                        .foregroundStyle(isSuccess ? .green : .red)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background((isSuccess ? Color.green : Color.red).opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Button {
                    submitCookie()
                } label: {
                    HStack {
                        if isSubmitting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(isSubmitting ? "正在保存并校验..." : "保存并校验登录态")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(rawCookieText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmitting)

                Spacer()
            }
            .padding()
            .navigationTitle("导入 \(platform.shortTag) Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }

    private var cookieHint: String {
        switch platform {
        case .netease:
            return "请粘贴包含 MUSIC_U=... 的完整 Cookie 字符串（支持 Cookie: 前缀与换行），保存后将立即请求网易云账号接口验证 VIP 状态。"
        case .qq:
            return "请粘贴包含 uin（或 o_cookie / wxuin）与 qm_keyst（或 qqmusic_key）的完整 Cookie，保存后将自动组装 comm 请求参数并验证。"
        }
    }

    private func submitCookie() {
        isSubmitting = true
        feedbackMessage = nil
        isSuccess = false

        Task {
            defer { isSubmitting = false }
            do {
                let status = try await coordinator.importManualCookie(rawCookieText, for: platform)
                switch status {
                case let .authenticated(account):
                    isSuccess = true
                    let vipText = account.isVIP ? (account.vipLabel ?? "VIP") : "普通用户"
                    feedbackMessage = "校验成功：\(account.nickname)（\(vipText)）"
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    dismiss()
                default:
                    isSuccess = false
                    feedbackMessage = "Cookie 已保存，但线上校验未通过：\(status.statusDescription)"
                }
            } catch {
                isSuccess = false
                feedbackMessage = error.localizedDescription
            }
        }
    }
}
