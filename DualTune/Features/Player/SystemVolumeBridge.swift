import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// Thread-safe holder for KVO observation so `@MainActor` `deinit` invalidates safely.
private final class VolumeObserverBox: @unchecked Sendable {
    private let lock = NSLock()
    private var observation: NSKeyValueObservation?

    func set(_ newObservation: NSKeyValueObservation?) {
        lock.lock()
        let previous = observation
        observation = newObservation
        lock.unlock()
        previous?.invalidate()
    }

    func invalidate() {
        lock.lock()
        let current = observation
        observation = nil
        lock.unlock()
        current?.invalidate()
    }
}

/// Bridges `AVAudioSession.outputVolume` hardware key updates and hidden `MPVolumeView` `UISlider` control.
@MainActor
final class SystemVolumeController: ObservableObject {
    @Published var volume: Float
    var isUserDragging: Bool = false

    private weak var systemSlider: UISlider?
    private let observerBox = VolumeObserverBox()

    init() {
        let session = AVAudioSession.sharedInstance()
        self.volume = session.outputVolume

        let obs = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            let newVol = change.newValue
            Task { @MainActor [weak self] in
                guard let self, !self.isUserDragging else { return }
                let resolved = newVol ?? AVAudioSession.sharedInstance().outputVolume
                self.volume = max(0, min(1, resolved))
            }
        }
        observerBox.set(obs)
    }

    deinit {
        observerBox.invalidate()
    }

    func attachSlider(_ slider: UISlider) {
        systemSlider = slider
    }

    func setSystemVolume(_ newValue: Float) {
        let clamped = max(0, min(1, newValue))
        volume = clamped
        guard let slider = systemSlider else { return }
        if abs(slider.value - clamped) > 0.002 {
            slider.setValue(clamped, animated: false)
            slider.sendActions(for: .valueChanged)
        }
    }
}

/// Invisible `MPVolumeView` host used solely to write user slider changes back to system hardware volume.
struct HiddenMPVolumeView: UIViewRepresentable {
    @ObservedObject var controller: SystemVolumeController

    func makeUIView(context: Context) -> MPVolumeView {
        let volumeView = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 120, height: 20))
        volumeView.alpha = 0.001
        volumeView.isUserInteractionEnabled = false

        DispatchQueue.main.async {
            if let slider = volumeView.subviews.compactMap({ $0 as? UISlider }).first {
                controller.attachSlider(slider)
            }
        }
        return volumeView
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        if let slider = uiView.subviews.compactMap({ $0 as? UISlider }).first {
            DispatchQueue.main.async {
                controller.attachSlider(slider)
            }
        }
    }
}
