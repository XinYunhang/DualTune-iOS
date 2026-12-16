import CryptoKit
import Foundation

/// Native Swift implementation of QQ Music `zzc` (`qmweb-sign`) request signing
/// and `ptqrlogin` / `g_tk` token hashes using `CryptoKit.Insecure.SHA1`.
public enum QQMusicSigner {
    // Note: Index 40 is intentionally beyond the 40-character SHA-1 hex string (0...39),
    // matching JS `hash[40] === undefined` (omitted) in QQ Music's web signing routine.
    private static let part1Indexes = [23, 14, 6, 36, 16, 40, 7, 19]
    private static let part2Indexes = [16, 1, 32, 12, 19, 27, 8, 5]
    private static let scrambleValues: [UInt8] = [
        89, 39, 179, 150, 218, 82, 58, 252, 177, 52,
        186, 123, 120, 64, 242, 133, 143, 161, 121, 179
    ]

    /// Computes the `zzc...` signature string for a serialized JSON body sent to `musics.fcg`.
    public static func sign(
        _ payload: String,
        logger: AppLogger = .shared
    ) throws -> String {
        guard let payloadData = payload.data(using: .utf8), !payloadData.isEmpty else {
            logger.logCrypto(
                category: .crypto,
                algorithm: "QQ-ZZC",
                stage: "sign",
                success: false,
                detail: "Empty payload"
            )
            throw PlaybackError.signatureFailed(platform: .qq, detail: "待签名请求体为空")
        }

        let digestBytes = Array(Insecure.SHA1.hash(data: payloadData))
        guard digestBytes.count == scrambleValues.count else {
            throw PlaybackError.signatureFailed(
                platform: .qq,
                detail: "SHA-1 长度异常: \(digestBytes.count)"
            )
        }

        let upperHexChars = Array(digestBytes.map { String(format: "%02X", $0) }.joined())

        var part1 = ""
        part1.reserveCapacity(part1Indexes.count)
        for idx in part1Indexes where idx >= 0 && idx < upperHexChars.count {
            part1.append(upperHexChars[idx])
        }

        var part2 = ""
        part2.reserveCapacity(part2Indexes.count)
        for idx in part2Indexes where idx >= 0 && idx < upperHexChars.count {
            part2.append(upperHexChars[idx])
        }

        var xored = Data(capacity: digestBytes.count)
        for index in 0..<digestBytes.count {
            xored.append(digestBytes[index] ^ scrambleValues[index])
        }

        let part3 = xored.base64EncodedString()
            .replacingOccurrences(of: "+", with: "")
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "=", with: "")

        let signature = ("zzc" + part1 + part3 + part2).lowercased()
        logger.logCrypto(
            category: .crypto,
            algorithm: "QQ-ZZC",
            stage: "sign",
            success: true,
            detail: "payloadBytes=\(payloadData.count) signLen=\(signature.count)"
        )
        return signature
    }

    /// Computes `ptqrtoken` from the `qrsig` cookie returned by `ptqrshow`.
    public static func ptqrToken(from qrsig: String) -> String {
        var hash: Int32 = 0
        for unit in qrsig.utf16 {
            hash = hash &+ (hash &<< 5) &+ Int32(unit)
        }
        return String(hash & 0x7fff_ffff)
    }

    /// Computes QQ Music `g_tk` / `g_tk_new_20200303` from `qm_keyst`, `qqmusic_key`, `p_skey`, or `skey`.
    public static func gTk(from key: String) -> Int {
        var hash: Int32 = 5381
        for unit in key.utf16 {
            hash = hash &+ (hash &<< 5) &+ Int32(unit)
        }
        return Int(hash & 0x7fff_ffff)
    }
}
