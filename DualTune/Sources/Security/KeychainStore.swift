import Foundation
import Security

/// Thread-safe Keychain persistence for per-platform `PlatformCredentials`.
/// Uses `NSLock` + local `JSONEncoder`/`JSONDecoder` to satisfy Swift strict concurrency.
public final class KeychainStore: @unchecked Sendable {
    public static let shared = KeychainStore()

    private let serviceName: String
    private let logger: AppLogger
    private let lock = NSLock()

    public init(
        serviceName: String = "com.dualtune.player.credentials",
        logger: AppLogger = .shared
    ) {
        self.serviceName = serviceName
        self.logger = logger
    }

    public func saveCredentials(_ credentials: PlatformCredentials) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let payloadData = try encoder.encode(credentials)
        let account = accountKey(for: credentials.platform)

        lock.lock()
        defer { lock.unlock() }

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: payloadData
        ]

        var status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let matchQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: account
            ]
            let updateAttributes: [String: Any] = [
                kSecValueData as String: payloadData,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            status = SecItemUpdate(matchQuery as CFDictionary, updateAttributes as CFDictionary)
        }

        guard status == errSecSuccess else {
            let errMsg = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            logger.error(
                category: .auth,
                "Failed to save credentials to Keychain",
                metadata: [
                    "platform": credentials.platform.shortTag,
                    "status": "\(status)",
                    "detail": errMsg
                ]
            )
            throw PlaybackError.unknown("Keychain save failed (\(status)): \(errMsg)")
        }

        logger.info(
            category: .auth,
            "Saved platform credentials to Keychain",
            metadata: credentialSummaryMetadata(credentials)
        )
    }

    public func loadCredentials(for platform: MusicPlatform) -> PlatformCredentials? {
        let account = accountKey(for: platform)

        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess, let data = item as? Data else {
            logger.warn(
                category: .auth,
                "Failed to query Keychain credentials",
                metadata: ["platform": platform.shortTag, "status": "\(status)"]
            )
            return nil
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        do {
            return try decoder.decode(PlatformCredentials.self, from: data)
        } catch {
            logger.warn(
                category: .auth,
                "Corrupted Keychain credentials payload; ignoring",
                metadata: ["platform": platform.shortTag, "error": error.localizedDescription]
            )
            return nil
        }
    }

    public func deleteCredentials(for platform: MusicPlatform) {
        let account = accountKey(for: platform)

        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]

        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            logger.info(
                category: .auth,
                "Cleared platform credentials from Keychain",
                metadata: ["platform": platform.shortTag]
            )
        } else {
            logger.warn(
                category: .auth,
                "Unexpected OSStatus deleting Keychain credentials",
                metadata: ["platform": platform.shortTag, "status": "\(status)"]
            )
        }
    }

    private func accountKey(for platform: MusicPlatform) -> String {
        "credentials.\(platform.rawValue)"
    }

    private func credentialSummaryMetadata(_ credentials: PlatformCredentials) -> [String: String] {
        var meta: [String: String] = [
            "platform": credentials.platform.shortTag,
            "cookieCount": "\(credentials.cookies.count)"
        ]
        switch credentials.platform {
        case .netease:
            if let musicU = credentials.cookies["MUSIC_U"] {
                meta["MUSIC_U"] = LogRedactor.maskSecret(musicU)
            }
            if let csrf = credentials.cookies["__csrf"] {
                meta["__csrf"] = LogRedactor.maskSecret(csrf)
            }
        case .qq:
            for key in ["uin", "o_cookie", "p_uin", "qm_keyst", "qqmusic_key", "p_skey"] {
                if let val = credentials.cookies[key] {
                    meta[key] = LogRedactor.maskSecret(val)
                }
            }
        }
        return meta
    }
}
