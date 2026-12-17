import CoreMotion
import UIKit

/// Speeds are measured in records per second. Gravity is expressed in the
/// device's portrait coordinates, even when the artwork is rotated.
struct CrateTiltResponse {
    private(set) var speed = 0.0
    private var engaged = false

    mutating func update(x: Double, y: Double, rotation: Int, dt: Double) -> Double {
        let side = rotation > 0 ? -y : y
        let upright = rotation > 0 ? -x : x
        // A manual landscape preview in an upright phone must not run away.
        let tilt = upright > 0.28 ? atan2(side, upright) * 180 / .pi : 0
        let angle = abs(tilt)
        engaged = angle > (engaged ? 3 : 5)
        let fraction = min(1, max(0, (angle - 3) / 21))
        let desired = engaged ? (tilt < 0 ? -1.0 : 1.0) * (0.32 + 3.3 * pow(fraction, 1.45)) : 0
        let seconds = min(0.05, max(0, dt))
        speed += (desired - speed) * (1 - exp(-seconds / (engaged ? 0.12 : 0.065)))
        if !engaged && abs(speed) < 0.04 { speed = 0 }
        return speed * seconds
    }
}

/// Pull gravity on display ticks instead of sending sensor updates through SwiftUI.
@MainActor
final class CrateTilt {
    private final class TickTarget: NSObject {
        weak var owner: CrateTilt?
        @MainActor @objc func tick(_ link: CADisplayLink) { owner?.tick(link) }
    }

    private let manager = CMMotionManager()
    private var link: CADisplayLink?
    private var response = CrateTiltResponse()
    private var rotation = 0
    private var previous = 0.0
    private var suspendedUntil = 0.0
    var advance: ((CGFloat) -> Void)?

    func configure(rotation: Int) {
        guard self.rotation != rotation else { return }
        stop()
        guard rotation != 0, manager.isDeviceMotionAvailable else { return }
        self.rotation = rotation
        manager.deviceMotionUpdateInterval = 1.0 / 60
        manager.startDeviceMotionUpdates()
        let target = TickTarget()
        target.owner = self
        let display = CADisplayLink(target: target, selector: #selector(TickTarget.tick(_:)))
        display.add(to: .main, forMode: .common)
        link = display
        suspend()
    }

    func suspend() {
        response = CrateTiltResponse()
        suspendedUntil = CACurrentMediaTime() + 0.42
    }

    func stop() {
        link?.invalidate()
        link = nil
        manager.stopDeviceMotionUpdates()
        previous = 0
        rotation = 0
    }

    private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        defer { previous = now }
        guard now >= suspendedUntil, previous > 0, let gravity = manager.deviceMotion?.gravity else { return }
        let moving = response.speed != 0
        let delta = response.update(x: gravity.x, y: gravity.y, rotation: rotation, dt: now - previous)
        if moving || delta != 0 { advance?(delta) }
    }
}
