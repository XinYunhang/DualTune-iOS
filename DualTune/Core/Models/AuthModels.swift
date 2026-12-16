import Foundation

/// Authenticated account profile for a specific music platform.
public struct UserAccount: Equatable, Codable, Sendable {
    public let platform: MusicPlatform
    public let userId: String
    public let nickname: String
    public let avatarURL: URL?
    public let isVIP: Bool
    public let vipLabel: String?
    public let vipExpireDate: Date?

    public init(
        platform: MusicPlatform,
        userId: String,
        nickname: String,
        avatarURL: URL? = nil,
        isVIP: Bool = false,
        vipLabel: String? = nil,
        vipExpireDate: Date? = nil
    ) {
        self.platform = platform
        self.userId = userId
        self.nickname = nickname
        self.avatarURL = avatarURL
        self.isVIP = isVIP
        self.vipLabel = vipLabel
        self.vipExpireDate = vipExpireDate
    }
}

/// Platform authentication state across login, QR polling, and credential expiry.
public enum AuthStatus: Equatable, Sendable {
    case loggedOut
    case awaitingQRScan
    case qrScannedAwaitingConfirm(nickname: String?)
    case authenticated(UserAccount)
    case expired(reason: String)

    public var isAuthenticated: Bool {
        if case .authenticated = self {
            return true
        }
        return false
    }

    public var account: UserAccount? {
        if case let .authenticated(userAccount) = self {
            return userAccount
        }
        return nil
    }

    public var statusDescription: String {
        switch self {
        case .loggedOut:
            return "未登录"
        case .awaitingQRScan:
            return "等待扫码"
        case let .qrScannedAwaitingConfirm(nickname):
            if let nickname, !nickname.isEmpty {
                return "已扫码（\(nickname)），请在手机端确认"
            }
            return "已扫码，请在手机端确认"
        case let .authenticated(account):
            if account.isVIP {
                let badge = account.vipLabel ?? "VIP"
                return "\(account.nickname)（\(badge)）"
            }
            return "\(account.nickname)（普通用户）"
        case let .expired(reason):
            return "登录已失效：\(reason)"
        }
    }
}

/// Ephemeral QR code login session created by a platform adapter.
public struct QRLoginSession: Identifiable, Equatable, Sendable {
    public let id: String
    public let platform: MusicPlatform
    public let qrContentURL: URL?
    public let qrImageData: Data?
    public let createdAt: Date
    public let expiresAt: Date
    public let opaqueContext: [String: String]

    public init(
        id: String,
        platform: MusicPlatform,
        qrContentURL: URL? = nil,
        qrImageData: Data? = nil,
        createdAt: Date = Date(),
        expiresAt: Date,
        opaqueContext: [String: String] = [:]
    ) {
        self.id = id
        self.platform = platform
        self.qrContentURL = qrContentURL
        self.qrImageData = qrImageData
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.opaqueContext = opaqueContext
    }

    public var isExpired: Bool {
        Date() >= expiresAt
    }
}

/// Parsed cookie credential bundle persisted per platform in Keychain.
public struct PlatformCredentials: Codable, Equatable, Sendable {
    public let platform: MusicPlatform
    public let cookies: [String: String]
    public let updatedAt: Date

    public init(
        platform: MusicPlatform,
        cookies: [String: String],
        updatedAt: Date = Date()
    ) {
        self.platform = platform
        self.cookies = cookies
        self.updatedAt = updatedAt
    }

    /// Deterministic Cookie HTTP header string sorted by cookie key.
    public var cookieHeaderString: String {
        cookies
            .keys
            .sorted()
            .compactMap { key in
                guard let value = cookies[key], !key.isEmpty else { return nil }
                return "\(key)=\(value)"
            }
            .joined(separator: "; ")
    }

    /// Parses raw cookie header text (supporting optional `Cookie:` prefix, `;` and newline delimiters).
    public static func parseRawCookieString(
        _ raw: String,
        platform: MusicPlatform
    ) -> PlatformCredentials {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("cookie:") {
            cleaned = String(cleaned.dropFirst("cookie:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var parsed: [String: String] = [:]
        let segments = cleaned
            .replacingOccurrences(of: "\r\n", with: ";")
            .replacingOccurrences(of: "\n", with: ";")
            .split(separator: ";", omittingEmptySubsequences: true)

        for segment in segments {
            let trimmedSegment = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let separatorIndex = trimmedSegment.firstIndex(of: "=") else { continue }
            let key = String(trimmedSegment[..<separatorIndex])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let valueStart = trimmedSegment.index(after: separatorIndex)
            let value = String(trimmedSegment[valueStart...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            parsed[key] = value
        }

        return PlatformCredentials(platform: platform, cookies: parsed, updatedAt: Date())
    }
}
