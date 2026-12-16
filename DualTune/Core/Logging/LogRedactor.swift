import Foundation

/// Masks sensitive credentials (`MUSIC_U`, `qm_keyst`, `Cookie`, etc.) before logs hit memory, OSLog, or disk.
public enum LogRedactor {
    private static let sensitiveKeys: Set<String> = [
        "music_u",
        "music_a",
        "music_r_t",
        "qm_keyst",
        "qqmusic_key",
        "p_skey",
        "skey",
        "pskey",
        "pt4_token",
        "qrsig",
        "__csrf",
        "csrf",
        "cookie",
        "set-cookie",
        "authorization",
        "token",
        "access_token",
        "refresh_token",
        "uin",
        "p_uin"
    ]

    private static let sensitivePatternGroup = sensitiveKeys
        .sorted { $0.count > $1.count }
        .map { NSRegularExpression.escapedPattern(for: $0) }
        .joined(separator: "|")

    private struct SendableRegex: @unchecked Sendable {
        let regex: NSRegularExpression?

        init(_ pattern: String) {
            self.regex = try? NSRegularExpression(pattern: pattern, options: [])
        }
    }

    private static let headerCookieRegex = SendableRegex(
        #"(?im)\b(cookie|set-cookie)\s*:\s*([^\r\n]+)"#
    )

    private static let authorizationHeaderRegex = SendableRegex(
        #"(?im)\b(authorization)\s*:\s*([^\r\n]+)"#
    )

    private static let jsonKeyValueRegex = SendableRegex(
        #"(?i)"(\#(sensitivePatternGroup))"\s*:\s*"([^"]*)""#
    )

    private static let keyValuePairRegex = SendableRegex(
        #"(?i)\b(\#(sensitivePatternGroup))=([^;\s&"'\r\n]+)"#
    )

    /// Preserves the first 4 and last 4 characters for long tokens so presence can be verified safely.
    public static func maskSecret(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "<empty>" }
        if trimmed.contains("***") {
            return trimmed
        }
        let count = trimmed.count
        if count <= 8 {
            return "***(\(count))"
        }
        let prefix = trimmed.prefix(4)
        let suffix = trimmed.suffix(4)
        return "\(prefix)***\(suffix)(\(count))"
    }

    /// Redacts sensitive credential values embedded inside free-form log messages or raw header/body snippets.
    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = text

        if let regex = headerCookieRegex.regex {
            result = replaceMatches(in: result, regex: regex) { match, source in
                let key = substring(source, range: match.range(at: 1))
                let rawHeaderValue = substring(source, range: match.range(at: 2))
                return "\(key): \(redactCookieHeaderValue(rawHeaderValue))"
            }
        }

        if let regex = authorizationHeaderRegex.regex {
            result = replaceMatches(in: result, regex: regex) { match, source in
                let key = substring(source, range: match.range(at: 1))
                let rawValue = substring(source, range: match.range(at: 2))
                return "\(key): \(maskSecret(rawValue))"
            }
        }

        if let regex = jsonKeyValueRegex.regex {
            result = replaceMatches(in: result, regex: regex) { match, source in
                let key = substring(source, range: match.range(at: 1))
                let value = substring(source, range: match.range(at: 2))
                return "\"\(key)\": \"\(maskSecret(value))\""
            }
        }

        if let regex = keyValuePairRegex.regex {
            result = replaceMatches(in: result, regex: regex) { match, source in
                let key = substring(source, range: match.range(at: 1))
                let value = substring(source, range: match.range(at: 2))
                return "\(key)=\(maskSecret(value))"
            }
        }

        return result
    }

    /// Redacts structured metadata values based on both key sensitivity and embedded token patterns.
    public static func redactMetadata(_ metadata: [String: String]) -> [String: String] {
        guard !metadata.isEmpty else { return metadata }
        var output: [String: String] = [:]
        output.reserveCapacity(metadata.count)

        for (key, value) in metadata {
            if isSensitiveKey(key) {
                if value.contains("=") && value.contains(";") {
                    output[key] = redactCookieHeaderValue(value)
                } else {
                    output[key] = maskSecret(value)
                }
            } else {
                output[key] = redact(value)
            }
        }
        return output
    }

    private static let benignMetadataKeys: Set<String> = [
        "cookiecount",
        "cookiekeys",
        "headerkeys",
        "sensitiveheaderkeys",
        "keycount"
    ]

    private static func isSensitiveKey(_ key: String) -> Bool {
        let lower = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if benignMetadataKeys.contains(lower) {
            return false
        }
        if sensitiveKeys.contains(lower) {
            return true
        }
        return lower.contains("cookie")
            || lower.contains("keyst")
            || lower.contains("music_u")
            || lower.contains("token")
            || lower.contains("secret")
            || lower.contains("authorization")
    }

    private static func redactCookieHeaderValue(_ rawValue: String) -> String {
        let parts = rawValue.split(separator: ";", omittingEmptySubsequences: true)
        if parts.isEmpty {
            return maskSecret(rawValue)
        }
        let maskedParts = parts.map { part -> String in
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIndex = trimmed.firstIndex(of: "=") else {
                return maskSecret(trimmed)
            }
            let key = String(trimmed[..<eqIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            let valStart = trimmed.index(after: eqIndex)
            let val = String(trimmed[valStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(key)=\(maskSecret(val))"
        }
        return maskedParts.joined(separator: "; ")
    }

    private static func replaceMatches(
        in input: String,
        regex: NSRegularExpression,
        transform: (NSTextCheckingResult, NSString) -> String
    ) -> String {
        let nsInput = input as NSString
        let matches = regex.matches(in: input, options: [], range: NSRange(location: 0, length: nsInput.length))
        guard !matches.isEmpty else { return input }

        let mutable = NSMutableString(string: input)
        for match in matches.reversed() {
            let replacement = transform(match, nsInput)
            mutable.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable as String
    }

    private static func substring(_ source: NSString, range: NSRange) -> String {
        guard range.location != NSNotFound, range.length >= 0 else { return "" }
        return source.substring(with: range)
    }
}
