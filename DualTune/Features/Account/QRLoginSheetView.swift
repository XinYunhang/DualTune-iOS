import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// Modal sheet supporting both URL-rendered QR codes (NetEase) and PNG-byte QR images (QQ Music)
/// with automatic polling and strict task cancellation on dismissal.
struct QRLoginSheetView: View {
    @Bindable var coordinator: AppCoordinator
    let platform: MusicPlatform
    @Environment(\.dismiss) private var dismiss

    @State private var qrImage: UIImage?
    @State private var statusMessage: String = "正在获取二维码..."
    @State private var errorMessage: String?
    @State private var isLoadingQR = true
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("使用 \(platform.displayName) 客户端扫码登录")
                    .font(.headline)

                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.white)
                        .frame(width: 230, height: 230)
                        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)

                    if isLoadingQR {
                        ProgressView("加载二维码...")
                    } else if let qrImage {
                        Image(uiImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 200, height: 200)
                    } else {
                        Image(systemName: "qrcode")
                            .font(.system(size: 64))
                            .foregroundStyle(.secondary)
                    }
                }

                Text(statusMessage)
                    .font(.subheadline)
                    .foregroundStyle(errorMessage == nil ? Color.primary : Color.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                Button("重新生成二维码") {
                    startQRSession()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLoadingQR)

                if platform == .qq {
                    Text("提示：若 QQ 扫码因设备风控未能换取完整凭据，可直接关闭此弹窗并使用「粘贴 Cookie」登录。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                Spacer()
            }
            .padding(.top, 24)
            .navigationTitle("\(platform.shortTag) 扫码登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        cancelPolling()
                        dismiss()
                    }
                }
            }
            .onAppear {
                startQRSession()
            }
            .onDisappear {
                cancelPolling()
            }
        }
    }

    // MARK: - QR Session & Polling

    private func startQRSession() {
        cancelPolling()
        isLoadingQR = true
        qrImage = nil
        errorMessage = nil
        statusMessage = "正在生成登录二维码..."

        pollTask = Task {
            guard let adapter = coordinator.adapter(for: platform) else {
                isLoadingQR = false
                errorMessage = "未找到 \(platform.displayName) 适配器"
                return
            }

            let session: QRLoginSession
            do {
                session = try await adapter.generateLoginQRCode()
            } catch {
                guard !Task.isCancelled else { return }
                isLoadingQR = false
                statusMessage = "二维码获取失败"
                errorMessage = error.localizedDescription
                return
            }

            guard !Task.isCancelled else { return }
            qrImage = renderQRCodeImage(from: session)
            isLoadingQR = false

            if qrImage == nil {
                statusMessage = "二维码图像渲染失败"
                errorMessage = "未能生成可识别的二维码图像，请刷新重试"
                return
            }

            statusMessage = "请使用手机端扫码（等待扫描）"
            var consecutiveNetworkErrors = 0
            let maxConsecutiveNetworkErrors = 5

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { break }

                do {
                    let pollStatus = try await adapter.pollLoginStatus(session: session)
                    guard !Task.isCancelled else { break }

                    consecutiveNetworkErrors = 0
                    errorMessage = nil

                    switch pollStatus {
                    case .awaitingQRScan:
                        statusMessage = "等待扫描二维码..."
                    case let .qrScannedAwaitingConfirm(nickname):
                        if let nickname, !nickname.isEmpty {
                            statusMessage = "已扫码（\(nickname)），请在手机端点击确认"
                        } else {
                            statusMessage = "已扫码，请在手机端点击确认"
                        }
                    case let .authenticated(account):
                        statusMessage = "登录成功：\(account.nickname)"
                        await coordinator.refreshAuthStatus(for: platform)
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        if !Task.isCancelled {
                            dismiss()
                        }
                        return
                    case .loggedOut, .expired:
                        statusMessage = pollStatus.statusDescription
                    }
                } catch let playbackError as PlaybackError {
                    guard !Task.isCancelled else { break }
                    switch playbackError {
                    case .networkUnavailable, .networkTimeout:
                        consecutiveNetworkErrors += 1
                        if consecutiveNetworkErrors <= maxConsecutiveNetworkErrors {
                            coordinator.logger.warn(
                                category: .auth,
                                "QR poll hit transient network error; auto-retrying",
                                metadata: [
                                    "platform": platform.shortTag,
                                    "attempt": "\(consecutiveNetworkErrors)/\(maxConsecutiveNetworkErrors)",
                                    "error": playbackError.localizedDescription
                                ]
                            )
                            statusMessage = "切屏网络恢复中，自动重试（\(consecutiveNetworkErrors)/\(maxConsecutiveNetworkErrors)）..."
                            errorMessage = nil
                            continue
                        }
                        statusMessage = "网络中断"
                        errorMessage = playbackError.localizedDescription
                        return

                    case .qrExpired:
                        statusMessage = "二维码已过期，请点击重新生成"
                        errorMessage = nil
                        return

                    default:
                        statusMessage = "登录中断"
                        errorMessage = playbackError.localizedDescription
                        return
                    }
                } catch {
                    guard !Task.isCancelled else { break }
                    statusMessage = "轮询异常"
                    errorMessage = error.localizedDescription
                    return
                }
            }
        }
    }

    private func cancelPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Dual-format QR decoder: uses direct PNG bytes (QQ Music) or CoreImage CIQRCodeGenerator (NetEase URL).
    private func renderQRCodeImage(from session: QRLoginSession) -> UIImage? {
        if let rawPNG = session.qrImageData, let image = UIImage(data: rawPNG) {
            return image
        }
        guard let urlString = session.qrContentURL?.absoluteString,
              let data = urlString.data(using: .utf8) else {
            return nil
        }

        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else {
            return nil
        }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
