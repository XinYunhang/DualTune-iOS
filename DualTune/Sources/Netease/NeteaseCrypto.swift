import CommonCrypto
import CryptoKit
import Foundation

/// Native Swift implementation of NetEase Cloud Music `eapi` (AES-128-ECB + MD5) crypto.
/// Zero third-party dependencies.
public enum NeteaseCrypto {
    /// Fixed 16-byte `eapi` AES-128-ECB key used by `interface.music.163.com/eapi/...`.
    private static let eapiKeyData = Data("e82ckenh8dichen8".utf8)
    private static let separator = "-36cd479b6b5-"

    /// Encrypts an `eapi` request payload into `application/x-www-form-urlencoded` body (`params=<HEX>`).
    public static func encryptEapi(
        apiPath: String,
        payload: [String: Any],
        logger: AppLogger = .shared
    ) throws -> Data {
        let jsonData: Data
        do {
            jsonData = try JSONSerialization.data(
                withJSONObject: payload,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
        } catch {
            logger.logCrypto(
                category: .crypto,
                algorithm: "NetEase-EAPI",
                stage: "serialize",
                success: false,
                detail: error.localizedDescription
            )
            throw PlaybackError.cryptoError(
                platform: .netease,
                detail: "JSON 序列化失败：\(error.localizedDescription)"
            )
        }

        guard let text = String(data: jsonData, encoding: .utf8) else {
            throw PlaybackError.cryptoError(platform: .netease, detail: "UTF-8 编码失败")
        }

        let digestSource = "nobody\(apiPath)use\(text)md5forencrypt"
        let md5Hex = md5LowercaseHex(Data(digestSource.utf8))
        let plainMessage = "\(apiPath)\(separator)\(text)\(separator)\(md5Hex)"

        guard let plainData = plainMessage.data(using: .utf8) else {
            throw PlaybackError.cryptoError(platform: .netease, detail: "明文 UTF-8 编码失败")
        }

        let cipherData: Data
        do {
            cipherData = try aes128ECB(
                operation: CCOperation(kCCEncrypt),
                input: plainData,
                key: eapiKeyData
            )
        } catch {
            logger.logCrypto(
                category: .crypto,
                algorithm: "NetEase-EAPI",
                stage: "encrypt",
                success: false,
                detail: error.localizedDescription
            )
            throw error
        }

        let upperHex = hexEncode(cipherData, uppercase: true)
        guard let formBody = "params=\(upperHex)".data(using: .utf8) else {
            throw PlaybackError.cryptoError(platform: .netease, detail: "表单编码失败")
        }

        logger.logCrypto(
            category: .crypto,
            algorithm: "NetEase-EAPI",
            stage: "encrypt",
            success: true,
            detail: "path=\(apiPath) bytes=\(cipherData.count)"
        )
        return formBody
    }

    /// Decrypts a raw `eapi` HTTP response (supports plain JSON when `e_r=false` as well as binary/hex AES ciphertext).
    public static func decryptEapiResponse(
        _ rawData: Data,
        logger: AppLogger = .shared
    ) throws -> Data {
        guard !rawData.isEmpty else {
            throw PlaybackError.cryptoError(platform: .netease, detail: "响应体为空")
        }

        // When `e_r: false` is sent, upstream returns plaintext JSON directly.
        if looksLikeJSON(rawData), (try? JSONSerialization.jsonObject(with: rawData)) != nil {
            return rawData
        }

        // Try raw binary AES-128-ECB decryption first.
        if let decrypted = try? aes128ECB(
            operation: CCOperation(kCCDecrypt),
            input: rawData,
            key: eapiKeyData
        ), (try? JSONSerialization.jsonObject(with: decrypted)) != nil {
            logger.logCrypto(
                category: .crypto,
                algorithm: "NetEase-EAPI",
                stage: "decrypt",
                success: true,
                detail: "mode=binary bytes=\(decrypted.count)"
            )
            return decrypted
        }

        // Fallback: some endpoints return hex-encoded AES ciphertext string.
        if let hexText = String(data: rawData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let decodedCipher = hexDecode(hexText),
           let decrypted = try? aes128ECB(
               operation: CCOperation(kCCDecrypt),
               input: decodedCipher,
               key: eapiKeyData
           ),
           (try? JSONSerialization.jsonObject(with: decrypted)) != nil {
            logger.logCrypto(
                category: .crypto,
                algorithm: "NetEase-EAPI",
                stage: "decrypt",
                success: true,
                detail: "mode=hex bytes=\(decrypted.count)"
            )
            return decrypted
        }

        let preview = String(data: rawData.prefix(400), encoding: .utf8)
            ?? "hex=\(hexEncode(rawData.prefix(64), uppercase: false))"
        let safePreview = LogRedactor.redact(preview)
        logger.logCrypto(
            category: .crypto,
            algorithm: "NetEase-EAPI",
            stage: "decrypt",
            success: false,
            detail: "snippet=\(safePreview)"
        )
        throw PlaybackError.cryptoError(
            platform: .netease,
            detail: "eapi 响应解密失败（非有效 JSON 或 AES-128-ECB 密文）"
        )
    }

    // MARK: - Primitives

    private static func aes128ECB(
        operation: CCOperation,
        input: Data,
        key: Data
    ) throws -> Data {
        guard key.count == kCCKeySizeAES128 else {
            throw PlaybackError.cryptoError(platform: .netease, detail: "AES-128 密钥长度无效: \(key.count)")
        }

        let capacity = input.count + kCCBlockSizeAES128
        var output = Data(count: capacity)
        var outLength: size_t = 0

        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outPtr in
            input.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES128),
                        CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                        keyPtr.baseAddress,
                        key.count,
                        nil,
                        inPtr.baseAddress,
                        input.count,
                        outPtr.baseAddress,
                        capacity,
                        &outLength
                    )
                }
            }
        }

        guard status == kCCSuccess else {
            throw PlaybackError.cryptoError(
                platform: .netease,
                detail: "CCCrypt 失败 (CCCryptorStatus=\(status))"
            )
        }

        output.count = outLength
        return output
    }

    private static func md5LowercaseHex(_ data: Data) -> String {
        let digest = Insecure.MD5.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func hexEncode<S: Sequence>(_ bytes: S, uppercase: Bool) -> String where S.Element == UInt8 {
        let format = uppercase ? "%02X" : "%02x"
        return bytes.map { String(format: format, $0) }.joined()
    }

    private static func hexDecode(_ hex: String) -> Data? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 2, cleaned.count.isMultiple(of: 2) else { return nil }
        var bytes = Data(capacity: cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let nextIndex = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<nextIndex], radix: 16) else { return nil }
            bytes.append(byte)
            index = nextIndex
        }
        return bytes
    }

    private static func looksLikeJSON(_ data: Data) -> Bool {
        for byte in data {
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                continue
            }
            return byte == 0x7B || byte == 0x5B // JSON object or array prefix
        }
        return false
    }
}
