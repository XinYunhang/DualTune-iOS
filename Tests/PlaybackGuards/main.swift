// swiftc DualTune/Audio/PlaybackGuards.swift Tests/PlaybackGuards/main.swift -o /tmp/playback-tests && /tmp/playback-tests
import Foundation

let reset = NSError(domain: "AVFoundationErrorDomain", code: -11819)
let dead = NSError(domain: NSOSStatusErrorDomain, code: -17221)
let wrapped = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [NSUnderlyingErrorKey: dead])
precondition(MediaRecoveryPolicy.matches(reset))
precondition(MediaRecoveryPolicy.matches(wrapped))
precondition(!MediaRecoveryPolicy.matches(NSError(domain: NSURLErrorDomain, code: -17221)))
precondition(!MediaRecoveryPolicy.matches(nil))

var active = MediaRecoveryPolicy()
active.wantsPlayback = true
active.noteFailure()
active.noteFailure()
precondition(active.waiting && active.consumeRetry())
precondition(!active.waiting)
var failedAgain = active
failedAgain.noteFailure()
precondition(!failedAgain.consumeRetry())
active.observePlayback(active: true, now: 0)
active.observePlayback(active: true, now: 6)
precondition(active.consumeRetry())

var paused = MediaRecoveryPolicy()
paused.wantsPlayback = true
paused.noteFailure()
paused.wantsPlayback = false
precondition(!paused.consumeRetry())
precondition(!MediaRecoveryPolicy.matches(NSError(domain: "AVFoundationErrorDomain", code: -11850)))

var gate = SeekGate()
precondition(gate.accept(123.16, pending: nil, now: 0))
for index in 1...120 {
    precondition(!gate.accept(123.16, pending: nil, now: Double(index) * 0.25))
}
precondition(gate.accept(123.16, pending: nil, now: 31))
precondition(gate.accept(74, pending: 123.16, now: 31.01))
precondition(!gate.accept(74, pending: 74, now: 32))
precondition(!gate.accept(.nan, pending: nil, now: 32))

let start = Date(timeIntervalSince1970: 0)
let next = start.addingTimeInterval(277)
precondition(NextTrackWindow.valid(resolved: start, expires: start.addingTimeInterval(1200), now: next))
precondition(!NextTrackWindow.valid(resolved: start, expires: start.addingTimeInterval(288), now: next))
precondition(!NextTrackWindow.valid(resolved: start, expires: nil, now: next))
precondition(NextTrackWindow.current(position: 139, duration: 280) == .warm)
precondition(NextTrackWindow.current(position: 140, duration: 280) == .download)
precondition(NextTrackWindow.current(position: 245, duration: 280) == .finalCheck)
print("PASS: reset errors, bounded recovery, pause, repeated seeks, 277s expiry and download timing")
