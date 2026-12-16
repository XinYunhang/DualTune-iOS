import Foundation

/// Public domain HTTPS test audio streams for verifying `StreamAudioEngine`,
/// CDN HTTP header injection, lock screen metadata, and `SleepTimerManager` prior to Step 3 adapters.
public enum AudioTestFixtures {
    public static let sampleTracks: [Track] = [
        Track(
            platform: .netease,
            rawId: "fixture-ncm-1",
            title: "SoundHelix Song 1 (NCM Engine Test)",
            artists: ["T. Schürger"],
            album: "DualTune Engine Verification",
            coverURL: nil,
            duration: 372,
            availableQuality: .exhigh,
            isTrial: false,
            requiresVIP: false
        ),
        Track(
            platform: .qq,
            rawId: "fixture-qq-2",
            title: "SoundHelix Song 2 (QQ Engine Test)",
            artists: ["T. Schürger"],
            album: "DualTune Engine Verification",
            coverURL: nil,
            duration: 425,
            availableQuality: .lossless,
            isTrial: false,
            requiresVIP: false
        )
    ]

    /// Returns a `StreamURLResolver` mapping fixture tracks to public HTTPS MP3 streams with simulated CDN headers.
    public static func makePublicTestResolver() -> StreamURLResolver {
        { track in
            switch track.rawId {
            case "fixture-ncm-1":
                guard let url = URL(string: "https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3") else {
                    throw PlaybackError.streamUnavailable(trackID: track.id, reason: "Invalid fixture URL")
                }
                return PlayableStream(
                    trackID: track.id,
                    platform: track.platform,
                    url: url,
                    quality: .exhigh,
                    isTrial: false,
                    bitrateKbps: 320,
                    fileExtension: "mp3",
                    requestHeaders: [
                        "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) DualTune/0.1",
                        "Referer": "https://music.163.com/"
                    ]
                )

            case "fixture-qq-2":
                guard let url = URL(string: "https://www.soundhelix.com/examples/mp3/SoundHelix-Song-2.mp3") else {
                    throw PlaybackError.streamUnavailable(trackID: track.id, reason: "Invalid fixture URL")
                }
                return PlayableStream(
                    trackID: track.id,
                    platform: track.platform,
                    url: url,
                    quality: .lossless,
                    isTrial: false,
                    bitrateKbps: 320,
                    fileExtension: "mp3",
                    requestHeaders: [
                        "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) DualTune/0.1",
                        "Referer": "https://y.qq.com/"
                    ]
                )

            default:
                throw PlaybackError.streamUnavailable(
                    trackID: track.id,
                    reason: "No fixture stream mapped for \(track.id)"
                )
            }
        }
    }
}
