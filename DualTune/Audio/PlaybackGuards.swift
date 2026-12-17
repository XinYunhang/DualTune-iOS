import Foundation

struct MediaRecoveryPolicy {
    var wantsPlayback = false
    private(set) var waiting = false
    private var retried = false
    private var healthySince: TimeInterval?

    static func matches(_ error: NSError?) -> Bool {
        var current = error
        for _ in 0..<8 {
            guard let next = current else { break }
            if (next.domain == "AVFoundationErrorDomain" && next.code == -11819) ||
                (next.domain == NSOSStatusErrorDomain && next.code == -17221) { return true }
            current = next.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    mutating func noteFailure() {
        waiting = true
        healthySince = nil
    }

    mutating func consumeRetry() -> Bool {
        waiting = false
        healthySince = nil
        guard wantsPlayback, !retried else {
            wantsPlayback = false
            return false
        }
        retried = true
        return true
    }

    mutating func observePlayback(active: Bool, now: TimeInterval) {
        guard active, !waiting else { healthySince = nil; return }
        if let start = healthySince {
            if now - start >= 5 { retried = false }
        } else {
            healthySince = now
        }
    }
}

struct SeekGate {
    private var last: (target: Double, uptime: Double)?
    mutating func accept(_ target: Double, pending: Double?, now: Double) -> Bool {
        guard target.isFinite else { return false }
        if let pending, abs(pending - target) < 0.01 {
            last = (target, now)
            return false
        }
        if let last, abs(last.target - target) < 0.01, now - last.uptime < 0.45 {
            // Sliding window: a continuous stream of identical requests cannot restart the seek.
            self.last = (target, now)
            return false
        }
        last = (target, now)
        return true
    }
}

enum NextTrackWindow: Int {
    case warm, download, finalCheck

    static func current(position: Double, duration: Double) -> Self {
        guard duration.isFinite, duration > 0, position >= duration / 2 else { return .warm }
        return duration - position <= 45 ? .finalCheck : .download
    }

    static func valid(resolved: Date, expires: Date?, now: Date) -> Bool {
        let age = now.timeIntervalSince(resolved)
        guard age >= 0 else { return false }
        guard let expires else { return age < 180 }
        return age < 600 && expires.timeIntervalSince(now) > 20
    }
}
