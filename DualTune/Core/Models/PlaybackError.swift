import Foundation

/// Standardized error taxonomy shared across adapters, audio engine, and UI.
public enum PlaybackError: Error, LocalizedError, Equatable, Sendable {
    case noCopyright(platform: MusicPlatform, trackTitle: String?)
    case vipRequired(platform: MusicPlatform, isTrialOnly: Bool)
    case cookieExpired(platform: MusicPlatform, detail: String?)
    case notAuthenticated(platform: MusicPlatform)
    case invalidCookieFormat(platform: MusicPlatform, detail: String)
    case signatureFailed(platform: MusicPlatform, detail: String)
    case cryptoError(platform: MusicPlatform, detail: String)
    case riskControlBlocked(platform: MusicPlatform, code: Int?, detail: String)
    case qrExpired(platform: MusicPlatform)
    case networkTimeout(endpoint: String)
    case networkUnavailable(detail: String)
    case httpError(statusCode: Int, endpoint: String, bodySnippet: String?)
    case invalidResponse(platform: MusicPlatform, code: Int?, message: String?)
    case streamUnavailable(trackID: String, reason: String)
    case playerFailed(domain: String, code: Int, description: String)
    case unsupportedSource(String)
    case unknown(String)

    /// Machine-readable short diagnostic code for logs and UI tags.
    public var shortCode: String {
        switch self {
        case .noCopyright:
            return "E_NO_COPYRIGHT"
        case .vipRequired:
            return "E_VIP_REQUIRED"
        case .cookieExpired:
            return "E_COOKIE_EXPIRED"
        case .notAuthenticated:
            return "E_NOT_AUTH"
        case .invalidCookieFormat:
            return "E_BAD_COOKIE"
        case .signatureFailed:
            return "E_SIGN_FAILED"
        case .cryptoError:
            return "E_CRYPTO"
        case .riskControlBlocked:
            return "E_RISK_CONTROL"
        case .qrExpired:
            return "E_QR_EXPIRED"
        case .networkTimeout:
            return "E_NET_TIMEOUT"
        case .networkUnavailable:
            return "E_NET_UNAVAILABLE"
        case .httpError:
            return "E_HTTP"
        case .invalidResponse:
            return "E_BAD_RESPONSE"
        case .streamUnavailable:
            return "E_STREAM_UNAVAILABLE"
        case .playerFailed:
            return "E_PLAYER_FAILED"
        case .unsupportedSource:
            return "E_UNSUPPORTED_SOURCE"
        case .unknown:
            return "E_UNKNOWN"
        }
    }

    public var errorDescription: String? {
        switch self {
        case let .noCopyright(platform, trackTitle):
            let song = trackTitle.map { "《\($0)》" } ?? "该歌曲"
            return "[\(platform.shortTag)] \(song)暂无播放版权"
        case let .vipRequired(platform, isTrialOnly):
            return isTrialOnly
                ? "[\(platform.shortTag)] 当前仅返回试听片段，需要有效 VIP 会员"
                : "[\(platform.shortTag)] 需要 VIP 会员才能播放完整音源"
        case let .cookieExpired(platform, detail):
            let extra = detail.map { "（\($0)）" } ?? ""
            return "[\(platform.shortTag)] 登录凭据已过期\(extra)"
        case let .notAuthenticated(platform):
            return "[\(platform.shortTag)] 尚未登录该平台"
        case let .invalidCookieFormat(platform, detail):
            return "[\(platform.shortTag)] Cookie 格式无效：\(detail)"
        case let .signatureFailed(platform, detail):
            return "[\(platform.shortTag)] 请求签名计算失败：\(detail)"
        case let .cryptoError(platform, detail):
            return "[\(platform.shortTag)] 加解密失败：\(detail)"
        case let .riskControlBlocked(platform, code, detail):
            let codeText = code.map { "code=\($0), " } ?? ""
            return "[\(platform.shortTag)] 触发平台风控（\(codeText)\(detail)）"
        case let .qrExpired(platform):
            return "[\(platform.shortTag)] 登录二维码已过期，请刷新重试"
        case let .networkTimeout(endpoint):
            return "请求超时：\(endpoint)"
        case let .networkUnavailable(detail):
            return "网络不可用：\(detail)"
        case let .httpError(statusCode, endpoint, _):
            return "HTTP \(statusCode) 错误：\(endpoint)"
        case let .invalidResponse(platform, code, message):
            let codeText = code.map { "code=\($0)" } ?? "unknown"
            let msgText = message ?? "响应解析失败"
            return "[\(platform.shortTag)] 接口异常（\(codeText)）：\(msgText)"
        case let .streamUnavailable(trackID, reason):
            return "无法获取播放直链（\(trackID)）：\(reason)"
        case let .playerFailed(domain, code, description):
            return "播放器错误（\(domain) #\(code)）：\(description)"
        case let .unsupportedSource(detail):
            return "不支持的音源：\(detail)"
        case let .unknown(detail):
            return "未知错误：\(detail)"
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .noCopyright:
            return "可尝试在搜索中切换另一平台音源播放。"
        case .vipRequired:
            return "请在账号管理页登录对应平台 VIP 账号或重新导入有效 Cookie。"
        case .cookieExpired, .notAuthenticated:
            return "请前往「账号」页重新扫码登录或粘贴最新 Cookie。"
        case .invalidCookieFormat:
            return "请粘贴完整 Cookie 字符串（例如包含 MUSIC_U=... 或 uin=...; qm_keyst=...）。"
        case .signatureFailed, .cryptoError:
            return "请在「日志」页导出错误详情以核对签名盐值或加密参数。"
        case .riskControlBlocked:
            return "建议稍后再试，或使用浏览器登录后手动粘贴 Cookie。"
        case .qrExpired:
            return "点击重新生成二维码。"
        case .networkTimeout, .networkUnavailable, .httpError:
            return "请检查当前网络连接后重试。"
        case .invalidResponse, .streamUnavailable, .playerFailed:
            return "可在「日志」页查看具体状态码与 NSError 详情。"
        case .unsupportedSource, .unknown:
            return "请查看日志获取更多上下文。"
        }
    }
}
