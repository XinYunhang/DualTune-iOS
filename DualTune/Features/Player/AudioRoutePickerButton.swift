import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// Thread-safe holder for `AVAudioSession` route change notifications across `@MainActor` deinit.
private final class RouteObserverBox: @unchecked Sendable {
    private let lock = NSLock()
    private var token: NSObjectProtocol?

    func set(_ newToken: NSObjectProtocol?) {
        lock.lock()
        let previous = token
        token = newToken
        lock.unlock()
        if let previous {
            NotificationCenter.default.removeObserver(previous)
        }
    }

    func removeAll() {
        lock.lock()
        let current = token
        token = nil
        lock.unlock()
        if let current {
            NotificationCenter.default.removeObserver(current)
        }
    }
}

/// Tracks the active `AVAudioSession` output device name and icon (e.g., iPhone / AirPods Pro / AirPlay).
@MainActor
final class AudioRouteMonitor: ObservableObject {
    @Published private(set) var outputPortName: String
    @Published private(set) var outputSymbolName: String

    private let observerBox = RouteObserverBox()

    init() {
        let initial = Self.resolveCurrentOutput()
        self.outputPortName = initial.name
        self.outputSymbolName = initial.symbol

        let token = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        observerBox.set(token)
    }

    deinit {
        observerBox.removeAll()
    }

    func refresh() {
        let updated = Self.resolveCurrentOutput()
        outputPortName = updated.name
        outputSymbolName = updated.symbol
    }

    private static func resolveCurrentOutput() -> (name: String, symbol: String) {
        guard let output = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
            return ("iPhone", "airplayaudio")
        }

        let name = output.portName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = name.isEmpty ? "iPhone" : name

        let symbol: String
        switch output.portType {
        case .airPlay:
            symbol = "airplayaudio"
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            if displayName.localizedCaseInsensitiveContains("AirPods") {
                symbol = "airpodspro"
            } else {
                symbol = "headphones"
            }
        case .headphones, .headsetMic:
            symbol = "headphones"
        default:
            symbol = "airplayaudio"
        }

        return (displayName, symbol)
    }
}

/// Transparent native `AVRoutePickerView` layered over the custom AirPlay icon + device name label.
private struct NativeRoutePickerOverlay: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView(frame: .zero)
        picker.prioritizesVideoDevices = false
        picker.backgroundColor = .clear
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        picker.alpha = 0.02
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Borderless AirPlay route button showing the system output icon and live connected device name below.
struct AudioRoutePickerButton: View {
    @StateObject private var monitor = AudioRouteMonitor()

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: monitor.outputSymbolName)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.75))

            Text(monitor.outputPortName)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.65))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .overlay {
            NativeRoutePickerOverlay()
        }
        .accessibilityLabel("音频输出设备：\(monitor.outputPortName)")
    }
}
