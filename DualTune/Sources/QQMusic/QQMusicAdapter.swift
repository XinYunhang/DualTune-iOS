import Foundation

/// Direct pure-Swift QQ Music adapter using native `zzc` signing (`u.y.qq.com/cgi-bin/musics.fcg`),
/// `ptlogin2` QR login, and first-class manual Cookie import.
public final class QQMusicAdapter: MusicSourceAdapter, @unchecked Sendable {
    public let platform: MusicPlatform = .qq

    private static let signedGatewayURL = "https://u.y.qq.com/cgi-bin/musics.fcg"
    private static let unsignedGatewayURL = "https://u.y.qq.com/cgi-bin/musicu.fcg"
    private static let profileURL = "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?format=json&cid=205360838&reqfrom=1&reqtype=0"

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private static let referer = "https://y.qq.com/"
    private static let origin = "https://y.qq.com"

    private let httpClient: DirectHTTPClient
    private let keychain: KeychainStore
    private let logger: AppLogger
    private let guid: String

    public init(
        httpClient: DirectHTTPClient = .shared,
        keychain: KeychainStore = .shared,
        logger: AppLogger = .shared
    ) {
        self.httpClient = httpClient
        self.keychain = keychain
        self.logger = logger
        self.guid = Self.resolveOrCreateGUID()
    }

    // MARK: - Auth

    public func checkAuthStatus() async -> AuthStatus {
        guard let credentials = keychain.loadCredentials(for: .qq) else {
            return .loggedOut
        }

        let ctx = extractAuthContext(from: credentials)
        guard ctx.hasMinimumSession else {
            return .loggedOut
        }

        guard let url = URL(string: Self.profileURL) else {
            return .expired(reason: "无效校验地址")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.referer, forHTTPHeaderField: "Referer")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        request.setValue(credentials.cookieHeaderString, forHTTPHeaderField: "Cookie")

        do {
            let response = try await httpClient.send(
                request,
                category: .qqMusic,
                endpointLabel: "fcg_get_profile_homepage"
            )

            guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
                logger.warn(
                    category: .qqMusic,
                    "QQ profile response is not JSON",
                    metadata: ["snippet": response.utf8Snippet400]
                )
                return .expired(reason: "账号校验响应格式异常")
            }

            let code = intValue(json["code"]) ?? -1
            if code == 1000 {
                logger.warn(
                    category: .auth,
                    "QQ credentials expired (code=1000)",
                    metadata: ["snippet": response.utf8Snippet400]
                )
                return .expired(reason: "Cookie 已失效 (code=1000)")
            }

            guard code == 0,
                  let dataDict = json["data"] as? [String: Any],
                  let creator = dataDict["creator"] as? [String: Any] else {
                logger.warn(
                    category: .qqMusic,
                    "QQ profile check unexpected business code",
                    metadata: ["bizCode": "\(code)", "snippet": response.utf8Snippet400]
                )
                // WeChat-linked cookies (`wxuin` + `qm_keyst`) sometimes omit web homepage profile;
                // treat valid `qm_keyst`/`qqmusic_key` as usable if not explicitly 1000.
                if !ctx.keyst.isEmpty && code != 1000 {
                    return .authenticated(
                        UserAccount(
                            platform: .qq,
                            userId: ctx.uin,
                            nickname: "QQ 音乐用户(\(ctx.uin))",
                            isVIP: false
                        )
                    )
                }
                return .expired(reason: "接口返回码异常 (code=\(code))")
            }

            let nickname = (creator["nick"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalNickname = (nickname?.isEmpty == false) ? nickname! : "QQ 音乐用户"
            let avatarURL = secureURL(from: creator["headpic"] as? String)
            let (isVIP, vipLabel) = parseVIPStatus(from: creator)

            let account = UserAccount(
                platform: .qq,
                userId: ctx.uin,
                nickname: finalNickname,
                avatarURL: avatarURL,
                isVIP: isVIP,
                vipLabel: vipLabel
            )

            logger.info(
                category: .auth,
                "Verified QQ Music session",
                metadata: [
                    "uin": LogRedactor.maskSecret(ctx.uin),
                    "nickname": finalNickname,
                    "isVIP": isVIP ? "true" : "false"
                ]
            )
            return .authenticated(account)
        } catch {
            logger.warn(
                category: .auth,
                "QQ auth check request failed",
                metadata: ["error": error.localizedDescription]
            )
            return .expired(reason: error.localizedDescription)
        }
    }

    public func generateLoginQRCode() async throws -> QRLoginSession {
        let rand = String(format: "%.16f", Double.random(in: 0..<1))
        let qrURLString = "https://ssl.ptlogin2.qq.com/ptqrshow?appid=716027609&e=2&l=M&s=3&d=72&v=4&t=\(rand)&daid=383&pt_3rd_aid=100497308"
        guard let url = URL(string: qrURLString) else {
            throw PlaybackError.unknown("Invalid QQ ptqrshow URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")

        let response = try await httpClient.send(
            request,
            category: .qqMusic,
            endpointLabel: "ptqrshow"
        )

        guard let qrsig = response.cookies["qrsig"], !qrsig.isEmpty else {
            logger.error(
                category: .qqMusic,
                "QQ ptqrshow did not return qrsig Set-Cookie",
                metadata: ["http": "\(response.statusCode)"]
            )
            throw PlaybackError.invalidResponse(
                platform: .qq,
                code: response.statusCode,
                message: "未获取到 QQ 二维码 qrsig"
            )
        }

        let ptqrtoken = QQMusicSigner.ptqrToken(from: qrsig)
        let now = Date()
        logger.info(
            category: .auth,
            "Generated QQ Music QR login session",
            metadata: ["imageBytes": "\(response.data.count)"]
        )

        return QRLoginSession(
            id: qrsig,
            platform: .qq,
            qrContentURL: nil,
            qrImageData: response.data,
            createdAt: now,
            expiresAt: now.addingTimeInterval(180),
            opaqueContext: [
                "qrsig": qrsig,
                "ptqrtoken": ptqrtoken
            ]
        )
    }

    public func pollLoginStatus(session: QRLoginSession) async throws -> AuthStatus {
        guard !session.isExpired else {
            throw PlaybackError.qrExpired(platform: .qq)
        }

        guard let qrsig = session.opaqueContext["qrsig"],
              let ptqrtoken = session.opaqueContext["ptqrtoken"] else {
            throw PlaybackError.qrExpired(platform: .qq)
        }

        let actionTs = Int(Date().timeIntervalSince1970 * 1000)
        let pollURLString = "https://ssl.ptlogin2.qq.com/ptqrlogin?u1=https%3A%2F%2Fgraph.qq.com%2Foauth2.0%2Flogin_jump&ptqrtoken=\(ptqrtoken)&ptredirect=0&h=1&t=1&g=1&from_ui=1&ptlang=2052&action=0-0-\(actionTs)&js_ver=24030715&js_type=1&login_sig=&pt_uistyle=40&aid=716027609&daid=383&pt_3rd_aid=100497308&has_onekey=1"

        guard let pollURL = URL(string: pollURLString) else {
            throw PlaybackError.unknown("Invalid QQ ptqrlogin URL")
        }

        var request = URLRequest(url: pollURL)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("qrsig=\(qrsig)", forHTTPHeaderField: "Cookie")

        let response = try await httpClient.send(
            request,
            category: .qqMusic,
            endpointLabel: "ptqrlogin"
        )

        guard let body = String(data: response.data, encoding: .utf8),
              let callbackArgs = parsePtuiCB(body) else {
            logger.error(
                category: .qqMusic,
                "Failed to parse ptuiCB response",
                metadata: ["snippet": response.utf8Snippet400]
            )
            throw PlaybackError.invalidResponse(
                platform: .qq,
                code: nil,
                message: "无法解析 QQ 扫码回调"
            )
        }

        let code = callbackArgs.count > 0 ? callbackArgs[0] : ""
        let redirectURLString = callbackArgs.count > 2 ? callbackArgs[2] : ""
        let message = callbackArgs.count > 4 ? callbackArgs[4] : ""
        let nickname = callbackArgs.count > 5 ? callbackArgs[5] : nil

        switch code {
        case "66":
            return .awaitingQRScan

        case "67":
            return .qrScannedAwaitingConfirm(nickname: nickname)

        case "65":
            logger.info(category: .auth, "QQ QR code expired (65)")
            throw PlaybackError.qrExpired(platform: .qq)

        case "0":
            logger.info(
                category: .auth,
                "QQ ptqrlogin confirmed (0); collecting redirect cookies"
            )
            let mergedCookies = try await exchangeQQRedirectAndOAuth(
                redirectURLString: redirectURLString,
                initialCookies: response.cookies
            )

            let credentials = PlatformCredentials(platform: .qq, cookies: mergedCookies)
            let ctx = extractAuthContext(from: credentials)
            guard ctx.hasMinimumSession else {
                logger.error(
                    category: .auth,
                    "QQ QR redirect completed without qm_keyst/qqmusic_key/p_skey; recommend manual Cookie paste",
                    metadata: ["cookieKeys": mergedCookies.keys.sorted().joined(separator: ",")]
                )
                throw PlaybackError.riskControlBlocked(
                    platform: .qq,
                    code: nil,
                    detail: "QQ OAuth 换取 musicu keyst 未返回核心凭据（可能受设备风控拦截），请在「账号」页使用手动粘贴 Cookie 登录"
                )
            }

            try keychain.saveCredentials(credentials)
            return await checkAuthStatus()

        default:
            logger.error(
                category: .qqMusic,
                "Unexpected QQ ptqrlogin code",
                metadata: ["bizCode": code, "message": message, "snippet": response.utf8Snippet400]
            )
            throw PlaybackError.invalidResponse(
                platform: .qq,
                code: Int(code),
                message: message.isEmpty ? "QQ 扫码登录异常" : message
            )
        }
    }

    public func importManualCookie(_ rawCookie: String) throws {
        let parsed = PlatformCredentials.parseRawCookieString(rawCookie, platform: .qq)
        let ctx = extractAuthContext(from: parsed)

        guard ctx.hasUserIdentifier else {
            throw PlaybackError.invalidCookieFormat(
                platform: .qq,
                detail: "缺少用户标识字段（需包含 uin / o_cookie / p_uin / wxuin）"
            )
        }

        guard !ctx.keyst.isEmpty else {
            throw PlaybackError.invalidCookieFormat(
                platform: .qq,
                detail: "缺少鉴权密钥字段（需包含 qm_keyst / qqmusic_key / p_skey）"
            )
        }

        try keychain.saveCredentials(parsed)
        logger.info(
            category: .auth,
            "Imported manual QQ Music Cookie",
            metadata: [
                "uin": LogRedactor.maskSecret(ctx.uin),
                "keyst": LogRedactor.maskSecret(ctx.keyst),
                "cookieCount": "\(parsed.cookies.count)"
            ]
        )
    }

    public func logout() async {
        keychain.deleteCredentials(for: .qq)
        logger.info(category: .auth, "Logged out of QQ Music")
    }

    // MARK: - Search & VIP Vkey Resolution

    public func search(keyword: String, limit: Int) async throws -> [Track] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let clampedLimit = max(1, min(limit, 50))
        let modules: [String: Any] = [
            "req_0": [
                "module": "music.search.SearchCgiService",
                "method": "DoSearchForQQMusicDesktop",
                "param": [
                    "remoteplace": "txt.yqq.song",
                    "searchid": "\(Int(Date().timeIntervalSince1970 * 1000))",
                    "search_type": 0,
                    "query": trimmed,
                    "page_num": 1,
                    "num_per_page": clampedLimit
                ]
            ]
        ]

        let (json, response) = try await postGateway(modules: modules, endpointTag: "DoSearchForQQMusicDesktop")

        guard let req0 = json["req_0"] as? [String: Any],
              let dataDict = req0["data"] as? [String: Any],
              let bodyDict = dataDict["body"] as? [String: Any],
              let songDict = bodyDict["song"] as? [String: Any],
              let list = songDict["list"] as? [[String: Any]] else {
            logger.warn(
                category: .qqMusic,
                "QQ search response missing req_0.data.body.song.list",
                metadata: ["snippet": response.utf8Snippet400]
            )
            return []
        }

        let tracks = list.compactMap(parseSearchSong)
        logger.info(
            category: .qqMusic,
            "QQ Music search completed",
            metadata: ["keyword": trimmed, "count": "\(tracks.count)"]
        )
        return tracks
    }

    public func resolvePlayableURL(for track: Track) async throws -> PlayableStream {
        guard track.platform == .qq else {
            throw PlaybackError.unsupportedSource("QQMusicAdapter cannot resolve \(track.platform.shortTag)")
        }

        let songMid = track.rawId
        let mediaMid = track.adapterOpaqueMeta["media_mid"] ?? songMid
        let credentials = keychain.loadCredentials(for: .qq)
        let ctx = credentials.map(extractAuthContext(from:))

        // Build quality priority chain from FLAC -> 320k MP3 -> 128k MP3 -> 128k M4A.
        var candidates: [(filename: String, quality: AudioQuality, ext: String, kbps: Int)] = []
        if track.adapterOpaqueMeta["size_flac"] != "0" {
            candidates.append(("F000\(mediaMid).flac", .lossless, "flac", 950))
        }
        if track.adapterOpaqueMeta["size_320mp3"] != "0" {
            candidates.append(("M800\(mediaMid).mp3", .exhigh, "mp3", 320))
        }
        candidates.append(("M500\(mediaMid).mp3", .standard, "mp3", 128))
        candidates.append(("C400\(mediaMid).m4a", .standard, "m4a", 128))

        var lastSnippet = ""
        var lastResultCode: Int?

        for candidate in candidates {
            let modules: [String: Any] = [
                "req_0": [
                    "module": "music.vkey.GetVkey",
                    "method": "CgiGetVkey",
                    "param": [
                        "guid": guid,
                        "songmid": [songMid],
                        "filename": [candidate.filename],
                        "songtype": [0],
                        "uin": ctx?.uin ?? "0",
                        "loginflag": (ctx?.hasMinimumSession == true) ? 1 : 0,
                        "platform": "20"
                    ]
                ]
            ]

            let (json, response) = try await postGateway(modules: modules, endpointTag: "CgiGetVkey")
            lastSnippet = response.utf8Snippet400

            guard let req0 = json["req_0"] as? [String: Any],
                  let dataDict = req0["data"] as? [String: Any],
                  let midurlinfo = dataDict["midurlinfo"] as? [[String: Any]],
                  let firstInfo = midurlinfo.first else {
                logger.warn(
                    category: .qqMusic,
                    "QQ CgiGetVkey returned empty midurlinfo",
                    metadata: ["filename": candidate.filename, "snippet": lastSnippet]
                )
                continue
            }

            lastResultCode = intValue(firstInfo["result"])
            let purl = (firstInfo["purl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !purl.isEmpty else {
                logger.warn(
                    category: .qqMusic,
                    "QQ CgiGetVkey returned empty purl for candidate",
                    metadata: [
                        "trackId": track.id,
                        "filename": candidate.filename,
                        "result": lastResultCode.map(String.init) ?? "-",
                        "snippet": lastSnippet
                    ]
                )
                continue
            }

            let sipList = (dataDict["sip"] as? [String])?.filter { !$0.isEmpty } ?? []
            let sipHost = sipList.first(where: { $0.hasPrefix("https://") })
                ?? sipList.first
                ?? "https://ws.stream.qqmusic.qq.com/"

            let normalizedSip = sipHost.hasSuffix("/") ? sipHost : (sipHost + "/")
            let normalizedPurl = purl.hasPrefix("/") ? String(purl.dropFirst()) : purl
            guard let streamURL = URL(string: normalizedSip + normalizedPurl) else {
                continue
            }

            // QQ trial clips typically arrive under `RS02...` / `RS01...` filename prefixes.
            let isTrial = purl.uppercased().contains("RS02") || purl.uppercased().contains("RS01")
            if isTrial {
                logger.warn(
                    category: .qqMusic,
                    "QQ CgiGetVkey returned trial preview stream",
                    metadata: ["trackId": track.id, "filename": candidate.filename]
                )
            }

            return PlayableStream(
                trackID: track.id,
                platform: .qq,
                url: streamURL,
                quality: isTrial ? .trial : candidate.quality,
                isTrial: isTrial,
                bitrateKbps: isTrial ? 128 : candidate.kbps,
                fileExtension: candidate.ext,
                expiresAt: Date().addingTimeInterval(3600),
                requestHeaders: [
                    "User-Agent": Self.userAgent,
                    "Referer": Self.referer
                ]
            )
        }

        logger.error(
            category: .qqMusic,
            "QQ CgiGetVkey produced empty purl across all quality candidates",
            metadata: [
                "trackId": track.id,
                "result": lastResultCode.map(String.init) ?? "-",
                "hasSession": (ctx?.hasMinimumSession == true) ? "true" : "false",
                "snippet": lastSnippet
            ]
        )

        if ctx?.hasMinimumSession != true {
            throw PlaybackError.vipRequired(platform: .qq, isTrialOnly: false)
        }
        if track.requiresVIP {
            throw PlaybackError.vipRequired(platform: .qq, isTrialOnly: false)
        }
        throw PlaybackError.noCopyright(platform: .qq, trackTitle: track.title)
    }

    // MARK: - Unified Gateway & OAuth Helpers

    private func postGateway(
        modules: [String: Any],
        endpointTag: String,
        useSignedEndpoint: Bool = true,
        overrideCredentials: PlatformCredentials? = nil
    ) async throws -> (json: [String: Any], response: HTTPResponse) {
        let start = Date()
        let credentials = overrideCredentials ?? keychain.loadCredentials(for: .qq)
        let ctx = credentials.map(extractAuthContext(from:))

        var comm: [String: Any] = [
            "ct": 24,
            "cv": 0,
            "format": "json",
            "inCharset": "utf-8",
            "outCharset": "utf-8",
            "notice": 0,
            "platform": "yqq.json",
            "needNewCode": 1,
            "uin": ctx?.numericUin ?? 0,
            "g_tk": ctx?.gTk ?? 5381,
            "g_tk_new_20200303": ctx?.gTk ?? 5381,
            "tmeLoginType": ctx?.loginType ?? 2
        ]
        if let keyst = ctx?.keyst, !keyst.isEmpty {
            comm["authst"] = keyst
        }

        var fullPayload = modules
        fullPayload["comm"] = comm

        let bodyData = try JSONSerialization.data(
            withJSONObject: fullPayload,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        guard let bodyString = String(data: bodyData, encoding: .utf8) else {
            throw PlaybackError.signatureFailed(platform: .qq, detail: "请求体 UTF-8 编码失败")
        }

        let targetURLString: String
        if useSignedEndpoint {
            let sign = try QQMusicSigner.sign(bodyString, logger: logger)
            targetURLString = "\(Self.signedGatewayURL)?sign=\(sign)&format=json&inCharset=utf8&outCharset=utf-8"
        } else {
            targetURLString = Self.unsignedGatewayURL
        }

        guard let url = URL(string: targetURLString) else {
            throw PlaybackError.unknown("Invalid QQ gateway URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.referer, forHTTPHeaderField: "Referer")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if let cookieHeader = credentials?.cookieHeaderString, !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        let response = try await httpClient.send(
            request,
            category: .qqMusic,
            endpointLabel: endpointTag
        )

        guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
            logger.error(
                category: .qqMusic,
                "QQ gateway returned non-JSON response",
                metadata: ["endpoint": endpointTag, "snippet": response.utf8Snippet400]
            )
            throw PlaybackError.invalidResponse(platform: .qq, code: nil, message: "QQ 网关响应非 JSON")
        }

        let durationMs = max(0, Int(Date().timeIntervalSince(start) * 1000))
        let topCode = intValue(json["code"]) ?? -1
        let req0Code = (json["req_0"] as? [String: Any]).flatMap { intValue($0["code"]) } ?? 0

        if topCode != 0 || req0Code != 0 {
            let effectiveCode = topCode != 0 ? topCode : req0Code
            logger.logNetwork(
                category: .qqMusic,
                method: "POST",
                endpoint: endpointTag,
                statusCode: response.statusCode,
                durationMs: durationMs,
                businessCode: effectiveCode,
                message: "QQ gateway error code=\(effectiveCode)",
                responseSnippet: response.utf8Snippet400
            )
            if effectiveCode == 1000 || effectiveCode == 2000 {
                throw PlaybackError.cookieExpired(platform: .qq, detail: "QQ 网关鉴权失效 (code=\(effectiveCode))")
            }
            throw PlaybackError.invalidResponse(
                platform: .qq,
                code: effectiveCode,
                message: "QQ 网关业务码异常 (\(effectiveCode))"
            )
        }

        logger.logNetwork(
            category: .qqMusic,
            method: "POST",
            endpoint: endpointTag,
            statusCode: response.statusCode,
            durationMs: durationMs,
            businessCode: 0,
            message: "QQ gateway success"
        )
        return (json, response)
    }

    /// Follows QQ ptlogin2 `check_sig` redirects and performs the OAuth2 `QQLogin` exchange when `p_skey` is returned.
    /// Note: Tencent risk control on fresh/unsigned device environments may omit `code` during `oauth2.0/authorize`,
    /// in which case manual Cookie import (`uin` + `qm_keyst`/`qqmusic_key`) serves as the reliable primary fallback.
    private func exchangeQQRedirectAndOAuth(
        redirectURLString: String,
        initialCookies: [String: String]
    ) async throws -> [String: String] {
        var collected = initialCookies

        if let redirectURL = URL(string: redirectURLString), !redirectURLString.isEmpty {
            let (_, redirectCookies) = try await httpClient.followRedirectsCollectingCookies(
                startingAt: redirectURL,
                initialCookies: collected,
                referer: "https://xui.ptlogin2.qq.com/",
                userAgent: Self.userAgent,
                category: .auth,
                endpointLabel: "ptlogin2.check_sig"
            )
            for (k, v) in redirectCookies where !v.isEmpty {
                collected[k] = v
            }
        }

        let pSkey = collected["p_skey"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let uinValue = firstNonEmptyValue(forKeys: ["uin", "p_uin", "superuin", "o_cookie", "wxuin"], in: collected) ?? ""
        logger.info(
            category: .auth,
            "QQ check_sig cookie summary",
            metadata: [
                "cookieKeys": collected.keys.sorted().joined(separator: ","),
                "hasPSkey": pSkey.isEmpty ? "false" : "true",
                "hasUin": uinValue.isEmpty ? "false" : "true"
            ]
        )

        // If `p_skey` was captured from graph.qq.com, perform OAuth2 authorize -> musicu `QQLogin` exchange.
        if !pSkey.isEmpty {
            let gTk = QQMusicSigner.gTk(from: pSkey)
            if let authURL = URL(string: "https://graph.qq.com/oauth2.0/authorize") {
                var authReq = URLRequest(url: authURL)
                authReq.httpMethod = "POST"
                authReq.setValue(
                    "https://graph.qq.com/oauth2.0/show?which=Login&display=pc&response_type=code&client_id=100497308&redirect_uri=https%3A%2F%2Fy.qq.com%2Fportal%2Fwx_redirect.html%3Flogin_type%3D1",
                    forHTTPHeaderField: "Referer"
                )
                authReq.setValue("https://graph.qq.com", forHTTPHeaderField: "Origin")
                authReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

                let formFields = [
                    "response_type=code",
                    "client_id=100497308",
                    "redirect_uri=https%3A%2F%2Fy.qq.com%2Fportal%2Fwx_redirect.html%3Flogin_type%3D1",
                    "scope=all",
                    "state=state",
                    "switch=",
                    "from_ptlogin=1",
                    "src=1",
                    "update_auth=1",
                    "openapi=1010_1030",
                    "g_tk=\(gTk)",
                    "auth_time=\(Int(Date().timeIntervalSince1970 * 1000))",
                    "ui=\(UUID().uuidString.uppercased())"
                ].joined(separator: "&")
                authReq.httpBody = formFields.data(using: .utf8)

                do {
                    let (authResp, authCookies, visitedURLs) = try await httpClient.sendCollectingRedirects(
                        authReq,
                        initialCookies: collected,
                        referer: "https://graph.qq.com/oauth2.0/show?which=Login&display=pc&response_type=code&client_id=100497308&redirect_uri=https%3A%2F%2Fy.qq.com%2Fportal%2Fwx_redirect.html%3Flogin_type%3D1",
                        userAgent: Self.userAgent,
                        category: .auth,
                        endpointLabel: "oauth2.0/authorize"
                    )
                    for (k, v) in authCookies where !v.isEmpty {
                        collected[k] = v
                    }

                    var candidateURLs = visitedURLs
                    if let finalURL = authResp.finalURL {
                        candidateURLs.append(finalURL)
                    }
                    if let location = authResp.headers["Location"] ?? authResp.headers["location"],
                       let locURL = URL(string: location) {
                        candidateURLs.append(locURL)
                    }

                    var foundCode: String?
                    for candidate in candidateURLs {
                        if let query = candidate.query,
                           let code = extractQueryValue(named: "code", from: query),
                           !code.isEmpty {
                            foundCode = code
                            break
                        }
                    }

                    logger.info(
                        category: .auth,
                        "QQ oauth2.0/authorize completed",
                        metadata: [
                            "hasOAuthCode": foundCode == nil ? "false" : "true",
                            "codeLen": "\(foundCode?.count ?? 0)",
                            "redirectCount": "\(visitedURLs.count)"
                        ]
                    )

                    if let codeParam = foundCode {
                        let loginModules: [String: Any] = [
                            "req_0": [
                                "module": "QQConnectLogin.LoginServer",
                                "method": "QQLogin",
                                "param": [
                                    "code": codeParam
                                ]
                            ]
                        ]
                        do {
                            let (loginJSON, loginResp) = try await postGateway(
                                modules: loginModules,
                                endpointTag: "QQConnectLogin.QQLogin",
                                useSignedEndpoint: false,
                                overrideCredentials: PlatformCredentials(platform: .qq, cookies: collected)
                            )
                            for (k, v) in loginResp.cookies where !v.isEmpty {
                                collected[k] = v
                            }
                            if let req0 = loginJSON["req_0"] as? [String: Any],
                               let dataDict = req0["data"] as? [String: Any] {
                                let musicKey = dataDict["musickey"] as? String ?? ""
                                if !musicKey.isEmpty {
                                    collected["qm_keyst"] = musicKey
                                    collected["qqmusic_key"] = musicKey
                                }
                                if let musicUin = stringifyID(dataDict["musicid"]) {
                                    collected["uin"] = musicUin
                                }
                                logger.info(
                                    category: .auth,
                                    "QQConnectLogin.QQLogin exchanged credentials",
                                    metadata: [
                                        "hasMusicKey": musicKey.isEmpty ? "false" : "true",
                                        "hasMusicId": stringifyID(dataDict["musicid"]) == nil ? "false" : "true"
                                    ]
                                )
                            }
                        } catch {
                            logger.warn(
                                category: .auth,
                                "QQConnectLogin.QQLogin exchange failed",
                                metadata: ["error": error.localizedDescription]
                            )
                        }
                    }
                } catch {
                    logger.warn(
                        category: .auth,
                        "QQ oauth2.0/authorize request failed",
                        metadata: ["error": error.localizedDescription]
                    )
                }
            }
        }

        return collected
    }

    // MARK: - Parsing & Credential Context

    private struct QQAuthContext {
        let uin: String
        let numericUin: Int64
        let keyst: String
        let gTk: Int
        let loginType: Int

        var hasUserIdentifier: Bool {
            !uin.isEmpty && uin != "0"
        }

        var hasMinimumSession: Bool {
            hasUserIdentifier && !keyst.isEmpty
        }
    }

    private func firstNonEmptyValue(forKeys keys: [String], in cookies: [String: String]) -> String? {
        for key in keys {
            if let value = cookies[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private func extractAuthContext(from credentials: PlatformCredentials) -> QQAuthContext {
        let cookies = credentials.cookies
        let rawUin = firstNonEmptyValue(
            forKeys: ["uin", "o_cookie", "p_uin", "wxuin", "superuin"],
            in: cookies
        ) ?? ""

        let normalizedUin = normalizeUin(rawUin)
        let numericUin = Int64(normalizedUin) ?? 0

        let keyst = firstNonEmptyValue(
            forKeys: ["qm_keyst", "qqmusic_key", "p_skey", "skey"],
            in: cookies
        ) ?? ""

        let gTkSource = firstNonEmptyValue(
            forKeys: ["qm_keyst", "qqmusic_key", "p_skey", "skey"],
            in: cookies
        ) ?? ""
        let gTk = gTkSource.isEmpty ? 5381 : QQMusicSigner.gTk(from: gTkSource)
        let hasWxUin = !(cookies["wxuin"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasUin = !(cookies["uin"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let loginType = (hasWxUin && !hasUin) ? 1 : 2

        return QQAuthContext(
            uin: normalizedUin,
            numericUin: numericUin,
            keyst: keyst,
            gTk: gTk,
            loginType: loginType
        )
    }

    private func normalizeUin(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("o") || trimmed.hasPrefix("O") {
            let stripped = String(trimmed.dropFirst()).drop(while: { $0 == "0" })
            if !stripped.isEmpty {
                trimmed = String(stripped)
            }
        }
        return trimmed
    }

    private func parseSearchSong(_ song: [String: Any]) -> Track? {
        guard let songMid = song["mid"] as? String, !songMid.isEmpty,
              let title = (song["title"] as? String) ?? (song["name"] as? String) else {
            return nil
        }

        let singers = song["singer"] as? [[String: Any]] ?? []
        let artists = singers.compactMap { $0["name"] as? String }

        let albumDict = song["album"] as? [String: Any]
        let albumName = (albumDict?["name"] as? String) ?? "未知专辑"
        let albumMid = albumDict?["mid"] as? String
        let coverURL: URL? = albumMid.flatMap { mid in
            guard !mid.isEmpty else { return nil }
            return URL(string: "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(mid).jpg")
        }

        let interval = doubleValue(song["interval"]) ?? 0

        let fileDict = song["file"] as? [String: Any] ?? [:]
        let mediaMid = (fileDict["media_mid"] as? String) ?? songMid
        let sizeFlac = int64Value(fileDict["size_flac"]) ?? 0
        let size320 = int64Value(fileDict["size_320mp3"]) ?? 0
        let size128 = int64Value(fileDict["size_128mp3"]) ?? 0
        let sizeTry = int64Value(fileDict["size_try"]) ?? 0

        let quality: AudioQuality
        if sizeFlac > 0 {
            quality = .lossless
        } else if size320 > 0 {
            quality = .exhigh
        } else {
            quality = .standard
        }

        let payDict = song["pay"] as? [String: Any] ?? [:]
        let payPlay = intValue(payDict["pay_play"]) ?? 0
        let requiresVIP = payPlay == 1

        var opaqueMeta: [String: String] = [
            "media_mid": mediaMid,
            "size_flac": "\(sizeFlac)",
            "size_320mp3": "\(size320)",
            "size_128mp3": "\(size128)",
            "size_try": "\(sizeTry)"
        ]
        if let songID = stringifyID(song["id"]) {
            opaqueMeta["song_id"] = songID
        }

        return Track(
            platform: .qq,
            rawId: songMid,
            title: title,
            artists: artists,
            album: albumName,
            coverURL: coverURL,
            duration: interval,
            availableQuality: quality,
            isTrial: false,
            requiresVIP: requiresVIP,
            adapterOpaqueMeta: opaqueMeta
        )
    }

    private func parseVIPStatus(from creator: [String: Any]) -> (isVIP: Bool, label: String?) {
        if let lvinfo = creator["lvinfo"] as? [[String: Any]], !lvinfo.isEmpty {
            for item in lvinfo {
                if let iconURL = item["iconurl"] as? String,
                   iconURL.lowercased().contains("svip") {
                    return (true, "超级会员")
                }
                if let name = item["name"] as? String, !name.isEmpty {
                    return (true, name)
                }
            }
            return (true, "绿钻 VIP")
        }
        if let vipInfo = creator["vipinfo"] as? [String: Any] {
            let isSvip = (intValue(vipInfo["isSvip"]) ?? 0) == 1
            let isVip = (intValue(vipInfo["isVip"]) ?? 0) == 1
            if isSvip { return (true, "超级会员") }
            if isVip { return (true, "绿钻 VIP") }
        }
        return (false, nil)
    }

    private func parsePtuiCB(_ text: String) -> [String]? {
        guard let startRange = text.range(of: "ptuiCB("),
              let endRange = text.range(of: ")", options: .backwards),
              startRange.upperBound <= endRange.lowerBound else {
            return nil
        }

        let inner = String(text[startRange.upperBound..<endRange.lowerBound])
        var args: [String] = []
        var current = ""
        var inQuotes = false

        for ch in inner {
            if ch == "'" {
                inQuotes.toggle()
            } else if ch == "," && !inQuotes {
                args.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        args.append(current.trimmingCharacters(in: .whitespaces))
        return args
    }

    private func extractQueryValue(named name: String, from query: String) -> String? {
        for pair in query.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2, String(kv[0]) == name {
                return String(kv[1]).removingPercentEncoding ?? String(kv[1])
            }
        }
        return nil
    }

    private func secureURL(from raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("http://") {
            return URL(string: "https://" + raw.dropFirst("http://".count))
        }
        return URL(string: raw)
    }

    private func stringifyID(_ value: Any?) -> String? {
        if let s = value as? String, !s.isEmpty { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private func int64Value(_ value: Any?) -> Int64? {
        if let i = value as? Int64 { return i }
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String { return Int64(s) }
        return nil
    }

    private func doubleValue(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    private static func resolveOrCreateGUID() -> String {
        let key = "com.dualtune.qq.guid"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let generated = String((0..<10).map { _ in "0123456789".randomElement()! })
        UserDefaults.standard.set(generated, forKey: key)
        return generated
    }
}
