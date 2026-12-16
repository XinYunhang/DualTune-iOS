import Foundation

/// Immutable HTTP response wrapper with extracted cookies and redacted diagnostic snippet.
public struct HTTPResponse: Sendable {
    public let statusCode: Int
    public let data: Data
    public let headers: [String: String]
    public let cookies: [String: String]
    public let durationMs: Int
    public let finalURL: URL?

    public init(
        statusCode: Int,
        data: Data,
        headers: [String: String],
        cookies: [String: String],
        durationMs: Int,
        finalURL: URL?
    ) {
        self.statusCode = statusCode
        self.data = data
        self.headers = headers
        self.cookies = cookies
        self.durationMs = durationMs
        self.finalURL = finalURL
    }

    /// Returns the first 400 characters of UTF-8 text (or hex summary for binary bodies),
    /// always scrubbed via `LogRedactor.redact`.
    public var utf8Snippet400: String {
        guard !data.isEmpty else { return "<empty>" }
        if let text = String(data: data, encoding: .utf8) {
            let normalized = text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            return LogRedactor.redact(String(normalized.prefix(400)))
        }
        let hexPreview = data.prefix(64).map { String(format: "%02x", $0) }.joined()
        return "<binary \(data.count) bytes hex=\(hexPreview)>"
    }
}

/// Captures `Set-Cookie` headers and redirect URLs across every HTTP hop during QR login handshakes.
private final class RedirectCookieCollector: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var accumulatedCookies: [String: String]
    private var visitedURLs: [URL] = []
    private let referer: String?
    private let userAgent: String

    init(
        initialCookies: [String: String],
        referer: String?,
        userAgent: String
    ) {
        self.accumulatedCookies = initialCookies
        self.referer = referer
        self.userAgent = userAgent
    }

    func mergeCookies(from response: HTTPURLResponse) {
        let extracted = DirectHTTPClient.extractCookies(from: response)
        guard !extracted.isEmpty else { return }
        lock.lock()
        for (key, value) in extracted where !value.isEmpty {
            accumulatedCookies[key] = value
        }
        lock.unlock()
    }

    func recordURL(_ url: URL?) {
        guard let url else { return }
        lock.lock()
        visitedURLs.append(url)
        lock.unlock()
    }

    func snapshotCookies() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return accumulatedCookies
    }

    func snapshotVisitedURLs() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return visitedURLs
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        mergeCookies(from: response)
        recordURL(response.url)
        recordURL(request.url)
        let currentCookies = snapshotCookies()

        var nextRequest = request
        nextRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let referer {
            nextRequest.setValue(referer, forHTTPHeaderField: "Referer")
        }
        if !currentCookies.isEmpty {
            let cookieHeader = currentCookies
                .keys
                .sorted()
                .compactMap { key -> String? in
                    guard let value = currentCookies[key], !key.isEmpty, !value.isEmpty else { return nil }
                    return "\(key)=\(value)"
                }
                .joined(separator: "; ")
            nextRequest.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        completionHandler(nextRequest)
    }
}

/// Ephemeral direct HTTP client with strict cookie isolation (no shared `HTTPCookieStorage`)
/// and standardized `PlaybackError` + `AppLogger` instrumentation.
public final class DirectHTTPClient: @unchecked Sendable {
    public static let shared = DirectHTTPClient()

    private let session: URLSession
    private let logger: AppLogger

    public init(logger: AppLogger = .shared) {
        self.logger = logger
        self.session = URLSession(configuration: Self.makeEphemeralConfiguration())
    }

    private static func makeEphemeralConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return config
    }

    public func send(
        _ request: URLRequest,
        category: LogCategory,
        endpointLabel: String,
        maxConnectionLostRetries: Int = 2
    ) async throws -> HTTPResponse {
        let method = request.httpMethod ?? "GET"
        let retryLimit = max(0, maxConnectionLostRetries)
        var currentRequest = request

        for attempt in 0...retryLimit {
            let start = Date()
            do {
                let (data, urlResponse) = try await session.data(for: currentRequest)
                let durationMs = max(0, Int(Date().timeIntervalSince(start) * 1000))

                guard let httpResponse = urlResponse as? HTTPURLResponse else {
                    throw PlaybackError.networkUnavailable(detail: "非 HTTP 响应：\(endpointLabel)")
                }

                let headers = Self.normalizeHeaders(httpResponse)
                let cookies = Self.extractCookies(from: httpResponse)
                let wrapped = HTTPResponse(
                    statusCode: httpResponse.statusCode,
                    data: data,
                    headers: headers,
                    cookies: cookies,
                    durationMs: durationMs,
                    finalURL: httpResponse.url
                )

                if !(200...299).contains(httpResponse.statusCode) {
                    logger.logNetwork(
                        category: category,
                        method: method,
                        endpoint: endpointLabel,
                        statusCode: httpResponse.statusCode,
                        durationMs: durationMs,
                        message: "HTTP error response",
                        responseSnippet: wrapped.utf8Snippet400
                    )
                    throw PlaybackError.httpError(
                        statusCode: httpResponse.statusCode,
                        endpoint: endpointLabel,
                        bodySnippet: wrapped.utf8Snippet400
                    )
                }

                logger.debug(
                    category: category,
                    "HTTP \(method) \(endpointLabel) -> \(httpResponse.statusCode)",
                    metadata: [
                        "http": "\(httpResponse.statusCode)",
                        "durationMs": "\(durationMs)",
                        "bytes": "\(data.count)"
                    ]
                )
                return wrapped
            } catch let error as PlaybackError {
                throw error
            } catch let urlError as URLError {
                let durationMs = max(0, Int(Date().timeIntervalSince(start) * 1000))
                if urlError.code == .networkConnectionLost && attempt < retryLimit {
                    logger.warn(
                        category: category,
                        "Transient URLError -1005 (networkConnectionLost); retrying with fresh connection",
                        metadata: [
                            "endpoint": endpointLabel,
                            "attempt": "\(attempt + 1)/\(retryLimit)",
                            "durationMs": "\(durationMs)"
                        ]
                    )
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    currentRequest.setValue("close", forHTTPHeaderField: "Connection")
                    continue
                }

                logger.logNetwork(
                    category: category,
                    method: method,
                    endpoint: endpointLabel,
                    statusCode: nil,
                    durationMs: durationMs,
                    message: "URLError (\(urlError.errorCode)): \(urlError.localizedDescription)"
                )
                throw mapURLError(urlError, endpoint: endpointLabel)
            } catch {
                let durationMs = max(0, Int(Date().timeIntervalSince(start) * 1000))
                logger.logNetwork(
                    category: category,
                    method: method,
                    endpoint: endpointLabel,
                    statusCode: nil,
                    durationMs: durationMs,
                    message: "Request failed: \(error.localizedDescription)"
                )
                throw PlaybackError.networkUnavailable(detail: error.localizedDescription)
            }
        }

        throw PlaybackError.networkUnavailable(detail: "请求重试耗尽：\(endpointLabel)")
    }

    /// Follows HTTP redirects while accumulating all `Set-Cookie` headers across intermediate hops.
    public func followRedirectsCollectingCookies(
        startingAt url: URL,
        initialCookies: [String: String] = [:],
        referer: String? = nil,
        userAgent: String,
        category: LogCategory,
        endpointLabel: String
    ) async throws -> (finalResponse: HTTPResponse, accumulatedCookies: [String: String]) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let result = try await sendCollectingRedirects(
            request,
            initialCookies: initialCookies,
            referer: referer,
            userAgent: userAgent,
            category: category,
            endpointLabel: endpointLabel
        )
        return (result.finalResponse, result.accumulatedCookies)
    }

    /// Sends any `URLRequest` (GET or POST) while capturing all `Set-Cookie` headers and redirect hop URLs.
    public func sendCollectingRedirects(
        _ originalRequest: URLRequest,
        initialCookies: [String: String] = [:],
        referer: String? = nil,
        userAgent: String,
        category: LogCategory,
        endpointLabel: String
    ) async throws -> (finalResponse: HTTPResponse, accumulatedCookies: [String: String], visitedURLs: [URL]) {
        let start = Date()
        let collector = RedirectCookieCollector(
            initialCookies: initialCookies,
            referer: referer,
            userAgent: userAgent
        )
        let redirectSession = URLSession(
            configuration: Self.makeEphemeralConfiguration(),
            delegate: collector,
            delegateQueue: nil
        )
        defer { redirectSession.finishTasksAndInvalidate() }

        var request = originalRequest
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        if !initialCookies.isEmpty {
            let header = initialCookies.keys.sorted().compactMap { key -> String? in
                guard let value = initialCookies[key], !key.isEmpty, !value.isEmpty else { return nil }
                return "\(key)=\(value)"
            }.joined(separator: "; ")
            if !header.isEmpty {
                request.setValue(header, forHTTPHeaderField: "Cookie")
            }
        }

        do {
            let (data, urlResponse) = try await redirectSession.data(for: request)
            let durationMs = max(0, Int(Date().timeIntervalSince(start) * 1000))

            guard let httpResponse = urlResponse as? HTTPURLResponse else {
                throw PlaybackError.networkUnavailable(detail: "非 HTTP 重定向响应：\(endpointLabel)")
            }

            collector.mergeCookies(from: httpResponse)
            collector.recordURL(httpResponse.url)
            let allCookies = collector.snapshotCookies()
            let visitedURLs = collector.snapshotVisitedURLs()
            let wrapped = HTTPResponse(
                statusCode: httpResponse.statusCode,
                data: data,
                headers: Self.normalizeHeaders(httpResponse),
                cookies: allCookies,
                durationMs: durationMs,
                finalURL: httpResponse.url
            )

            logger.info(
                category: category,
                "Completed redirect cookie chain for \(endpointLabel)",
                metadata: [
                    "http": "\(httpResponse.statusCode)",
                    "durationMs": "\(durationMs)",
                    "cookieCount": "\(allCookies.count)"
                ]
            )
            return (wrapped, allCookies, visitedURLs)
        } catch let error as PlaybackError {
            throw error
        } catch let urlError as URLError {
            throw mapURLError(urlError, endpoint: endpointLabel)
        } catch {
            throw PlaybackError.networkUnavailable(detail: error.localizedDescription)
        }
    }

    public static func extractCookies(from response: HTTPURLResponse) -> [String: String] {
        var stringHeaders: [String: String] = [:]
        for (rawKey, rawValue) in response.allHeaderFields {
            if let key = rawKey as? String, let value = rawValue as? String {
                stringHeaders[key] = value
            }
        }
        guard let url = response.url else { return [:] }
        let now = Date()
        let parsed = HTTPCookie.cookies(withResponseHeaderFields: stringHeaders, for: url)
        var result: [String: String] = [:]
        for cookie in parsed where !cookie.name.isEmpty {
            // Skip cookie-deletion instructions (`value == ""` or `Expires` in the past)
            // so `ptlogin2.check_sig` never wipes valid cookies set on earlier hops.
            if cookie.value.isEmpty { continue }
            if let expiresDate = cookie.expiresDate, expiresDate <= now { continue }
            result[cookie.name] = cookie.value
        }
        return result
    }

    private static func normalizeHeaders(_ response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (rawKey, rawValue) in response.allHeaderFields {
            if let key = rawKey as? String, let value = rawValue as? String {
                headers[key] = value
            }
        }
        return headers
    }

    private func mapURLError(_ error: URLError, endpoint: String) -> PlaybackError {
        switch error.code {
        case .timedOut:
            return .networkTimeout(endpoint: endpoint)
        case .notConnectedToInternet,
             .networkConnectionLost,
             .cannotFindHost,
             .cannotConnectToHost,
             .dnsLookupFailed:
            return .networkUnavailable(detail: "URLError(\(error.errorCode)): \(error.localizedDescription)")
        default:
            return .networkUnavailable(detail: "URLError(\(error.errorCode)): \(error.localizedDescription)")
        }
    }
}
