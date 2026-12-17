import Foundation

/// Direct pure-Swift QQ Music adapter aligned 1:1 with `Timingyyds/folia-android/src/audioNative/qq.ts`:
/// - Direct `https://u.y.qq.com/cgi-bin/musicu.fcg` Android/yqq protocol (`UrlGetVkey`, `DoSearchForQQMusicLite`, `GetLoginUserInfo`)
/// - `ptlogin2` 5-step HTTP QR login + OAuth2 `authorize` -> `QQConnectLogin.LoginServer.QQLogin`
/// - First-class manual Cookie import (`uin`/`qqmusic_uin`/`o_cookie`/`p_uin`/`wxuin` + `qm_keyst`/`qqmusic_key`)
public final class QQMusicAdapter: MusicSourceAdapter, @unchecked Sendable {
    public let platform: MusicPlatform = .qq

    private static let musicuEndpoint = "https://u.y.qq.com/cgi-bin/musicu.fcg"
    private static let profileURL = "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?format=json&cid=205360838&reqfrom=1&reqtype=0"

    private static let qqAndroidUA = "QQMusic 14090008(android 10)"
    private static let webUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
    private static let referer = "https://y.qq.com/"

    private static let ptAid = "716027609"
    private static let ptDaid = "383"
    private static let pt3rdAid = "100497308"
    private static let ptU1 = "https://graph.qq.com/oauth2.0/login_jump"

    private let httpClient: DirectHTTPClient
    private let keychain: KeychainStore
    private let logger: AppLogger

    public init(
        httpClient: DirectHTTPClient = .shared,
        keychain: KeychainStore = .shared,
        logger: AppLogger = .shared
    ) {
        self.httpClient = httpClient
        self.keychain = keychain
        self.logger = logger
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

        // Primary check aligned with `audioNative/qq.ts`: `music.UserInfo.userInfoServer.GetLoginUserInfo`.
        do {
            let (json, response) = try await postMusicu(
                req: [
                    "module": "music.UserInfo.userInfoServer",
                    "method": "GetLoginUserInfo",
                    "param": [:] as [String: Any]
                ],
                endpointTag: "GetLoginUserInfo"
            )

            let req0 = json["req_0"] as? [String: Any]
            let req0Code = req0.flatMap { intValue($0["code"]) } ?? 0
            if req0Code == 1000 || req0Code == 10006 {
                logger.warn(
                    category: .auth,
                    "QQ GetLoginUserInfo indicated expired credentials",
                    metadata: ["bizCode": "\(req0Code)", "snippet": response.utf8Snippet400]
                )
                return .expired(reason: "Cookie 已失效 (code=\(req0Code))")
            }

            let dataDict = req0?["data"] as? [String: Any]
            let profile = (dataDict?["profile"] as? [String: Any]) ?? dataDict
            if let profile,
               let nickname = firstNonEmptyString(in: profile, keys: ["nick", "nickname", "name"]) {
                let avatarURL = secureURL(from: firstNonEmptyString(in: profile, keys: ["logo", "headpic", "avatarUrl", "avatar"]))
                let (isVIP, vipLabel) = parseVIPStatus(from: profile)

                let account = UserAccount(
                    platform: .qq,
                    userId: ctx.uin,
                    nickname: nickname,
                    avatarURL: avatarURL,
                    isVIP: isVIP,
                    vipLabel: vipLabel
                )
                logger.info(
                    category: .auth,
                    "Verified QQ Music session via GetLoginUserInfo",
                    metadata: [
                        "uin": LogRedactor.maskSecret(ctx.uin),
                        "nickname": nickname,
                        "isVIP": isVIP ? "true" : "false"
                    ]
                )
                return .authenticated(account)
            }
        } catch let error as PlaybackError {
            if case .cookieExpired = error {
                return .expired(reason: error.localizedDescription)
            }
            logger.debug(
                category: .auth,
                "GetLoginUserInfo fallback to homepage profile check",
                metadata: ["error": error.localizedDescription]
            )
        } catch {
            logger.debug(
                category: .auth,
                "GetLoginUserInfo error; falling back to homepage profile",
                metadata: ["error": error.localizedDescription]
            )
        }

        // Secondary fallback: `fcg_get_profile_homepage.fcg`.
        return await checkAuthStatusViaHomepage(credentials: credentials, ctx: ctx)
    }

    private func checkAuthStatusViaHomepage(
        credentials: PlatformCredentials,
        ctx: QQAuthContext
    ) async -> AuthStatus {
        guard let url = URL(string: Self.profileURL) else {
            return .expired(reason: "无效校验地址")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.referer, forHTTPHeaderField: "Referer")
        request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
        request.setValue(canonicalCookieHeader(credentials: credentials, ctx: ctx), forHTTPHeaderField: "Cookie")

        do {
            let response = try await httpClient.send(
                request,
                category: .qqMusic,
                endpointLabel: "fcg_get_profile_homepage"
            )

            guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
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
        let encodedU1 = Self.ptU1.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? Self.ptU1
        let qrURLString = "https://xui.ptlogin2.qq.com/ssl/ptqrshow?appid=\(Self.ptAid)&e=2&l=M&s=3&d=72&v=4&t=\(rand)&daid=\(Self.ptDaid)&pt_3rd_aid=\(Self.pt3rdAid)&u1=\(encodedU1)"
        guard let url = URL(string: qrURLString) else {
            throw PlaybackError.unknown("Invalid QQ ptqrshow URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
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
        let pollURLString = "https://ssl.ptlogin2.qq.com/ptqrlogin?u1=https%3A%2F%2Fgraph.qq.com%2Foauth2.0%2Flogin_jump&ptqrtoken=\(ptqrtoken)&ptredirect=0&h=1&t=1&g=1&from_ui=1&ptlang=2052&action=0-0-\(actionTs)&js_ver=23111510&js_type=1&login_sig=&pt_uistyle=40&aid=\(Self.ptAid)&daid=\(Self.ptDaid)&pt_3rd_aid=\(Self.pt3rdAid)"

        guard let pollURL = URL(string: pollURLString) else {
            throw PlaybackError.unknown("Invalid QQ ptqrlogin URL")
        }

        var request = URLRequest(url: pollURL)
        request.httpMethod = "GET"
        request.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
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
                detail: "缺少用户标识字段（需包含 uin / qqmusic_uin / o_cookie / p_uin / wxuin）"
            )
        }

        guard !ctx.keyst.isEmpty else {
            throw PlaybackError.invalidCookieFormat(
                platform: .qq,
                detail: "缺少鉴权密钥字段（需包含 qm_keyst / qqmusic_key / p_skey）"
            )
        }

        var normalizedCookies = parsed.cookies
        normalizedCookies["uin"] = ctx.uin
        normalizedCookies["qqmusic_uin"] = ctx.uin
        normalizedCookies["qm_keyst"] = ctx.keyst
        normalizedCookies["qqmusic_key"] = ctx.keyst

        let canonicalCredentials = PlatformCredentials(
            platform: .qq,
            cookies: normalizedCookies,
            updatedAt: Date()
        )
        try keychain.saveCredentials(canonicalCredentials)
        logger.info(
            category: .auth,
            "Imported manual QQ Music Cookie",
            metadata: [
                "uin": LogRedactor.maskSecret(ctx.uin),
                "keyst": LogRedactor.maskSecret(ctx.keyst),
                "cookieCount": "\(canonicalCredentials.cookies.count)"
            ]
        )
    }

    public func logout() async {
        keychain.deleteCredentials(for: .qq)
        logger.info(category: .auth, "Logged out of QQ Music")
    }

    // MARK: - Search & VIP Vkey Resolution (`audioNative/qq.ts` 1:1)

    public func search(keyword: String, limit: Int) async throws -> [Track] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let clampedLimit = max(1, min(limit, 50))
        let searchId = "\(Int(Date().timeIntervalSince1970 * 1000))\(Int.random(in: 0..<1000))"

        // 1:1 with `audioNative/qq.ts` lines 712-725:
        // `DoSearchForQQMusicLite` with `search_type: 7` and `tmeAppID: 'qqmusic'`.
        let req: [String: Any] = [
            "module": "music.search.SearchCgiService",
            "method": "DoSearchForQQMusicLite",
            "param": [
                "search_id": searchId,
                "remoteplace": "search.android.keyboard",
                "query": trimmed,
                "search_type": 7,
                "num_per_page": clampedLimit,
                "page_num": 1,
                "highlight": 0,
                "nqc_flag": 0,
                "page_id": 1,
                "grp": 1
            ]
        ]

        let commOverride: [String: Any] = [
            "ct": 11,
            "cv": "1003006",
            "v": "1003006",
            "tmeAppID": "qqmusic",
            "nettype": "NETWORK_WIFI",
            "udid": "0",
            "uid": "0"
        ]

        let (json, response) = try await postMusicu(
            req: req,
            endpointTag: "DoSearchForQQMusicLite",
            commOverride: commOverride
        )

        guard let req0 = json["req_0"] as? [String: Any],
              let dataDict = req0["data"] as? [String: Any],
              let bodyDict = dataDict["body"] as? [String: Any] else {
            logger.warn(
                category: .qqMusic,
                "QQ search response missing req_0.data.body",
                metadata: ["snippet": response.utf8Snippet400]
            )
            return []
        }

        let itemList: [[String: Any]]
        if let items = bodyDict["item_song"] as? [[String: Any]] {
            itemList = items
        } else if let songDict = bodyDict["song"] as? [String: Any],
                  let list = songDict["list"] as? [[String: Any]] {
            itemList = list
        } else {
            logger.warn(
                category: .qqMusic,
                "QQ search response missing body.item_song and body.song.list",
                metadata: ["snippet": response.utf8Snippet400]
            )
            return []
        }

        let tracks = itemList.compactMap(parseSearchSong)
        logger.info(
            category: .qqMusic,
            "QQ Music search completed",
            metadata: ["keyword": trimmed, "count": "\(tracks.count)"]
        )
        return tracks
    }

    public func resolvePlayableURL(
        for track: Track,
        preferredQuality: PreferredAudioQuality
    ) async throws -> PlayableStream {
        guard track.platform == .qq else {
            throw PlaybackError.unsupportedSource("QQMusicAdapter cannot resolve \(track.platform.shortTag)")
        }

        let songMid = track.rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        let initialMediaMid = track.adapterOpaqueMeta["media_mid"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var mediaMid = initialMediaMid
        var detailInfo: (mediaMid: String?, sizeFlac: Int64?, size320: Int64?)?

        if mediaMid.isEmpty {
            let fetched = await fetchSongDetailMediaInfo(for: songMid)
            detailInfo = fetched
            mediaMid = fetched.mediaMid ?? ""
        }
        if mediaMid.isEmpty {
            mediaMid = songMid
        }

        let credentials = keychain.loadCredentials(for: .qq)
        let ctx = credentials.map(extractAuthContext(from:))
        let candidates = qqStreamCandidates(for: preferredQuality, mediaMid: mediaMid)

        logger.debug(
            category: .qqMusic,
            "Resolving QQ stream URL",
            metadata: [
                "trackId": track.id,
                "preferred": preferredQuality.rawValue,
                "mediaMid": mediaMid,
                "loginType": ctx.map { "\($0.loginType)" } ?? "-",
                "keystPrefix": ctx.map { String($0.keyst.prefix(4)) } ?? "<none>",
                "metaSizeFlac": track.adapterOpaqueMeta["size_flac"] ?? "<unset>",
                "metaSize320": track.adapterOpaqueMeta["size_320mp3"] ?? "<unset>"
            ]
        )

        var lastSnippet = ""
        var lastResultCode: Int?
        var lastSubcode: Int?
        var triedDetailRefresh = detailInfo != nil

        for candidate in candidates {
            if let resolved = try await requestVkeyStream(
                track: track,
                songMid: songMid,
                filename: candidate.filename,
                quality: candidate.quality,
                ext: candidate.ext,
                kbps: candidate.kbps,
                isPreview: candidate.isPreview,
                ctx: ctx,
                lastSnippet: &lastSnippet,
                lastResultCode: &lastResultCode,
                lastSubcode: &lastSubcode
            ) {
                return resolved
            }

            // If a high-quality tier failed and we haven't checked authoritative `get_song_detail_yqq` yet,
            // fetch it once: search results sometimes omit `media_mid` or differ from `songmid`.
            if !triedDetailRefresh && (candidate.quality == .lossless || candidate.quality == .exhigh) {
                triedDetailRefresh = true
                let fetched = await fetchSongDetailMediaInfo(for: songMid)
                detailInfo = fetched
                logger.info(
                    category: .qqMusic,
                    "QQ high-tier miss detail check",
                    metadata: [
                        "trackId": track.id,
                        "failedFile": candidate.filename,
                        "result": lastResultCode.map(String.init) ?? "-",
                        "subcode": lastSubcode.map(String.init) ?? "-",
                        "detailMediaMid": fetched.mediaMid ?? "<nil>",
                        "detailSizeFlac": fetched.sizeFlac.map(String.init) ?? "<nil>",
                        "detailSize320": fetched.size320.map(String.init) ?? "<nil>"
                    ]
                )

                if let authMediaMid = fetched.mediaMid, !authMediaMid.isEmpty, authMediaMid != mediaMid {
                    mediaMid = authMediaMid
                    let refreshedCandidates = qqStreamCandidates(for: preferredQuality, mediaMid: authMediaMid)
                    for refreshed in refreshedCandidates {
                        if let resolved = try await requestVkeyStream(
                            track: track,
                            songMid: songMid,
                            filename: refreshed.filename,
                            quality: refreshed.quality,
                            ext: refreshed.ext,
                            kbps: refreshed.kbps,
                            isPreview: refreshed.isPreview,
                            ctx: ctx,
                            lastSnippet: &lastSnippet,
                            lastResultCode: &lastResultCode,
                            lastSubcode: &lastSubcode
                        ) {
                            return resolved
                        }
                    }
                    break
                }
            }
        }

        logger.error(
            category: .qqMusic,
            "QQ UrlGetVkey produced empty purl across all quality candidates",
            metadata: [
                "trackId": track.id,
                "preferred": preferredQuality.rawValue,
                "mediaMid": mediaMid,
                "detailSizeFlac": detailInfo?.sizeFlac.map(String.init) ?? (track.adapterOpaqueMeta["size_flac"] ?? "<unset>"),
                "detailSize320": detailInfo?.size320.map(String.init) ?? (track.adapterOpaqueMeta["size_320mp3"] ?? "<unset>"),
                "result": lastResultCode.map(String.init) ?? "-",
                "subcode": lastSubcode.map(String.init) ?? "-",
                "hasSession": (ctx?.hasMinimumSession == true) ? "true" : "false",
                "loginType": ctx.map { "\($0.loginType)" } ?? "-",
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

    private func qqStreamCandidates(
        for preferredQuality: PreferredAudioQuality,
        mediaMid: String
    ) -> [(filename: String, quality: AudioQuality, ext: String, kbps: Int, isPreview: Bool)] {
        switch preferredQuality {
        case .autoHighest, .lossless:
            return [
                ("F000\(mediaMid).flac", .lossless, "flac", 950, false),
                ("M800\(mediaMid).mp3", .exhigh, "mp3", 320, false),
                ("M500\(mediaMid).mp3", .standard, "mp3", 128, false),
                ("RS02\(mediaMid).mp3", .trial, "mp3", 128, true)
            ]
        case .high:
            return [
                ("M800\(mediaMid).mp3", .exhigh, "mp3", 320, false),
                ("M500\(mediaMid).mp3", .standard, "mp3", 128, false),
                ("RS02\(mediaMid).mp3", .trial, "mp3", 128, true)
            ]
        case .standard:
            return [
                ("M500\(mediaMid).mp3", .standard, "mp3", 128, false),
                ("RS02\(mediaMid).mp3", .trial, "mp3", 128, true)
            ]
        }
    }

    private func requestVkeyStream(
        track: Track,
        songMid: String,
        filename: String,
        quality: AudioQuality,
        ext: String,
        kbps: Int,
        isPreview: Bool,
        ctx: QQAuthContext?,
        lastSnippet: inout String,
        lastResultCode: inout Int?,
        lastSubcode: inout Int?
    ) async throws -> PlayableStream? {
        // 1:1 with `audioNative/qq.ts` lines 856-868:
        // `music.vkey.GetVkey.UrlGetVkey` on `musicu.fcg` with `commOverride: { ct: 24, cv: 0, format: 'json' }`.
        let req: [String: Any] = [
            "module": "music.vkey.GetVkey",
            "method": "UrlGetVkey",
            "param": [
                "filename": [filename],
                "guid": Self.randomLowerHex(bytes: 16),
                "songmid": [songMid],
                "songtype": [0],
                "uin": ctx?.uin ?? "0",
                "loginflag": 1,
                "platform": "20"
            ]
        ]

        let (json, response) = try await postMusicu(
            req: req,
            endpointTag: "UrlGetVkey",
            commOverride: [
                "ct": 24,
                "cv": 0,
                "format": "json"
            ]
        )
        lastSnippet = response.utf8Snippet400

        guard let req0 = json["req_0"] as? [String: Any],
              let dataDict = req0["data"] as? [String: Any],
              let midurlinfo = dataDict["midurlinfo"] as? [[String: Any]],
              let firstInfo = midurlinfo.first else {
            logger.warn(
                category: .qqMusic,
                "QQ UrlGetVkey returned empty midurlinfo",
                metadata: ["filename": filename, "snippet": lastSnippet]
            )
            return nil
        }

        lastResultCode = intValue(firstInfo["result"])
        lastSubcode = intValue(firstInfo["subcode"])
        let purl = (firstInfo["purl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard !purl.isEmpty else {
            logger.warn(
                category: .qqMusic,
                "QQ UrlGetVkey returned empty purl for candidate",
                metadata: [
                    "trackId": track.id,
                    "filename": filename,
                    "result": lastResultCode.map(String.init) ?? "-",
                    "subcode": lastSubcode.map(String.init) ?? "-",
                    "snippet": lastSnippet
                ]
            )
            return nil
        }

        guard let streamURL = buildStreamURL(from: purl, sipList: dataDict["sip"] as? [String]) else {
            return nil
        }

        let isTrial = isPreview
            || purl.uppercased().contains("RS02")
            || purl.uppercased().contains("RS01")
        if isTrial {
            logger.warn(
                category: .qqMusic,
                "QQ UrlGetVkey returned trial preview stream",
                metadata: ["trackId": track.id, "filename": filename]
            )
        }

        return PlayableStream(
            trackID: track.id,
            platform: .qq,
            url: streamURL,
            quality: isTrial ? .trial : quality,
            isTrial: isTrial,
            bitrateKbps: isTrial ? 128 : kbps,
            fileExtension: ext,
            expiresAt: Date().addingTimeInterval(3600),
            requestHeaders: [
                "User-Agent": Self.webUA,
                "Referer": Self.referer
            ]
        )
    }

    private func fetchSongDetailMediaInfo(
        for songMid: String
    ) async -> (mediaMid: String?, sizeFlac: Int64?, size320: Int64?) {
        do {
            let (json, _) = try await postMusicu(
                req: [
                    "module": "music.pf_song_detail_svr",
                    "method": "get_song_detail_yqq",
                    "param": [
                        "song_type": 0,
                        "song_mid": songMid
                    ]
                ],
                endpointTag: "get_song_detail_yqq"
            )
            let req0 = json["req_0"] as? [String: Any]
            let dataDict = req0?["data"] as? [String: Any]
            let trackInfo = dataDict?["track_info"] as? [String: Any]
            let fileDict = trackInfo?["file"] as? [String: Any]
            let fetched = (fileDict?["media_mid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sizeFlac = int64Value(fileDict?["size_flac"])
            let size320 = int64Value(fileDict?["size_320mp3"])
            return ((fetched?.isEmpty == false) ? fetched : nil, sizeFlac, size320)
        } catch {
            logger.debug(
                category: .qqMusic,
                "Failed to fetch song detail for media_mid fallback",
                metadata: ["songmid": songMid, "error": error.localizedDescription]
            )
            return (nil, nil, nil)
        }
    }

    // MARK: - Playlists

    public func fetchUserPlaylists() async throws -> [Playlist] {
        guard let credentials = keychain.loadCredentials(for: .qq) else {
            throw PlaybackError.notAuthenticated(platform: .qq)
        }
        let ctx = extractAuthContext(from: credentials)
        guard ctx.hasMinimumSession else {
            throw PlaybackError.notAuthenticated(platform: .qq)
        }

        var rawCollected: [Playlist] = []

        // 1. Primary `musicu.fcg`: `music.musicasset.PlaylistBaseRead.GetPlaylistByUin`
        do {
            let (json, _) = try await postMusicu(
                req: [
                    "module": "music.musicasset.PlaylistBaseRead",
                    "method": "GetPlaylistByUin",
                    "param": ["uin": ctx.uin]
                ],
                endpointTag: "GetPlaylistByUin"
            )
            let req0 = json["req_0"] as? [String: Any]
            let dataDict = req0?["data"] as? [String: Any]
            let list = (dataDict?["v_playlist"] as? [[String: Any]])
                ?? (dataDict?["playlist"] as? [[String: Any]])
                ?? []

            for item in list {
                if let parsed = parseMusicuPlaylistItem(item, defaultCreator: "") {
                    rawCollected.append(parsed)
                }
            }
        } catch {
            logger.warn(
                category: .qqMusic,
                "QQ GetPlaylistByUin failed; trying homepage playlists",
                metadata: ["error": error.localizedDescription]
            )
        }

        // 2. Homepage `fcg_get_profile_homepage.fcg`: captures `我喜欢` (dirid=201) + collected playlists.
        if let url = URL(string: Self.profileURL) {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
            request.setValue(Self.referer, forHTTPHeaderField: "Referer")
            request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
            request.setValue(canonicalCookieHeader(credentials: credentials, ctx: ctx), forHTTPHeaderField: "Cookie")

            if let response = try? await httpClient.send(
                request,
                category: .qqMusic,
                endpointLabel: "fcg_get_profile_homepage.playlists"
            ),
               let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
               intValue(json["code"]) == 0,
               let dataDict = json["data"] as? [String: Any] {
                let creatorNick = ((dataDict["creator"] as? [String: Any])?["nick"] as? String) ?? ""

                if let mymusic = dataDict["mymusic"] as? [[String: Any]] {
                    for entry in mymusic {
                        let idNum = intValue(entry["id"]) ?? 0
                        let title = (entry["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        guard idNum == 201 || title.contains("喜欢") else { continue }
                        let count = intValue(entry["num0"]) ?? 0
                        let cover = secureURL(from: entry["picurl"] as? String)
                        let rawId = idNum > 0 ? "\(idNum)" : "201"
                        rawCollected.append(
                            Playlist(
                                platform: .qq,
                                rawId: rawId,
                                title: title.isEmpty ? "我喜欢" : title,
                                coverURL: cover,
                                trackCount: count,
                                creatorName: creatorNick,
                                isLikedPlaylist: true,
                                adapterOpaqueMeta: ["dirid": rawId]
                            )
                        )
                    }
                }

                if let mydiss = dataDict["mydiss"] as? [String: Any],
                   let dissList = mydiss["list"] as? [[String: Any]] {
                    for entry in dissList {
                        guard let dissid = stringifyID(entry["dissid"]), dissid != "0",
                              let title = (entry["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !title.isEmpty else {
                            continue
                        }
                        let cover = secureURL(from: entry["picurl"] as? String)
                        let trackCount = extractCountFromSubtitle(entry["subtitle"] as? String)
                            ?? intValue(entry["song_cnt"])
                            ?? 0
                        rawCollected.append(
                            Playlist(
                                platform: .qq,
                                rawId: dissid,
                                title: title,
                                coverURL: cover,
                                trackCount: trackCount,
                                creatorName: creatorNick,
                                isLikedPlaylist: false,
                                adapterOpaqueMeta: ["disstid": dissid]
                            )
                        )
                    }
                }
            }
        }

        var collected = deduplicateQQPlaylists(rawCollected)

        // Guarantee "我喜欢" (dirid=201) entry exists when logged in even if all endpoints omitted it.
        if !collected.contains(where: { isQQLikedPlaylist($0) }) {
            collected.insert(
                Playlist(
                    platform: .qq,
                    rawId: "201",
                    title: "我喜欢",
                    coverURL: nil,
                    trackCount: 0,
                    creatorName: "",
                    isLikedPlaylist: true,
                    adapterOpaqueMeta: ["dirid": "201"]
                ),
                at: 0
            )
        }

        logger.info(
            category: .qqMusic,
            "Fetched QQ Music user playlists",
            metadata: ["count": "\(collected.count)"]
        )
        return collected
    }

    private func isQQLikedPlaylist(_ playlist: Playlist) -> Bool {
        if playlist.isLikedPlaylist { return true }
        let trimmed = playlist.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "我喜欢" || trimmed == "我喜欢的音乐" || trimmed.hasSuffix("喜欢的音乐")
    }

    private func deduplicateQQPlaylists(_ items: [Playlist]) -> [Playlist] {
        // 1. Merge exact ID duplicates keeping the richer metadata / higher trackCount entry.
        var byID: [String: Playlist] = [:]
        var orderedIDs: [String] = []
        for item in items {
            if let existing = byID[item.id] {
                if item.trackCount > existing.trackCount ||
                    (item.trackCount == existing.trackCount && existing.coverURL == nil && item.coverURL != nil) {
                    byID[item.id] = item
                }
            } else {
                byID[item.id] = item
                orderedIDs.append(item.id)
            }
        }

        let uniqueByID = orderedIDs.compactMap { byID[$0] }
        let likedCandidates = uniqueByID.filter { isQQLikedPlaylist($0) }
        let nonLiked = uniqueByID.filter { !isQQLikedPlaylist($0) }

        guard let winningLiked = likedCandidates.max(by: { lhs, rhs in
            let lhsHasTracks = lhs.trackCount > 0 ? 1 : 0
            let rhsHasTracks = rhs.trackCount > 0 ? 1 : 0
            if lhsHasTracks != rhsHasTracks { return lhsHasTracks < rhsHasTracks }
            if lhs.trackCount != rhs.trackCount { return lhs.trackCount < rhs.trackCount }
            let lhsFlag = lhs.isLikedPlaylist ? 1 : 0
            let rhsFlag = rhs.isLikedPlaylist ? 1 : 0
            if lhsFlag != rhsFlag { return lhsFlag < rhsFlag }
            let lhsCover = lhs.coverURL != nil ? 1 : 0
            let rhsCover = rhs.coverURL != nil ? 1 : 0
            return lhsCover < rhsCover
        }) else {
            return nonLiked
        }

        // Ensure winning liked entry carries `isLikedPlaylist = true` cleanly.
        let normalizedWinner = Playlist(
            platform: winningLiked.platform,
            rawId: winningLiked.rawId,
            title: winningLiked.title,
            coverURL: winningLiked.coverURL,
            trackCount: winningLiked.trackCount,
            creatorName: winningLiked.creatorName,
            isLikedPlaylist: true,
            adapterOpaqueMeta: winningLiked.adapterOpaqueMeta
        )

        return [normalizedWinner] + nonLiked
    }

    public func fetchPlaylistTracks(playlist: Playlist) async throws -> [Track] {
        guard playlist.platform == .qq else {
            throw PlaybackError.unsupportedSource("QQMusicAdapter cannot load \(playlist.platform.shortTag) playlist")
        }

        let dirIdStr = playlist.adapterOpaqueMeta["dirid"]
        let dissTidStr = playlist.adapterOpaqueMeta["disstid"]
        let numericRaw = Int64(playlist.rawId) ?? 0
        let isDir = (dirIdStr != nil) || (dissTidStr == nil && numericRaw > 0 && numericRaw < 10_000)

        let param: [String: Any]
        if isDir {
            let dirIdVal = Int64(dirIdStr ?? playlist.rawId) ?? 201
            param = [
                "dirid": dirIdVal,
                "disstid": 0,
                "tag": true,
                "song_begin": 0,
                "song_num": 300,
                "userinfo": true,
                "orderlist": true
            ]
        } else {
            let dissTidVal = Int64(dissTidStr ?? playlist.rawId) ?? numericRaw
            param = [
                "disstid": dissTidVal,
                "tag": true,
                "song_begin": 0,
                "song_num": 300,
                "userinfo": true,
                "orderlist": true
            ]
        }

        let (json, response) = try await postMusicu(
            req: [
                "module": "music.srfDissInfo.DissInfo",
                "method": "CgiGetDiss",
                "param": param
            ],
            endpointTag: "CgiGetDiss"
        )

        let req0 = json["req_0"] as? [String: Any]
        let dataDict = req0?["data"] as? [String: Any]
        var songList = dataDict?["songlist"] as? [[String: Any]] ?? []
        if songList.isEmpty,
           let cdlist = dataDict?["cdlist"] as? [[String: Any]],
           let firstList = cdlist.first?["songlist"] as? [[String: Any]] {
            songList = firstList
        }

        // Fallback: `music.srfDissInfo.aiDissInfo.uniform_get_Dissinfo`
        if songList.isEmpty {
            let fallbackId = Int64(dirIdStr ?? dissTidStr ?? playlist.rawId) ?? numericRaw
            if let (aiJSON, _) = try? await postMusicu(
                req: [
                    "module": "music.srfDissInfo.aiDissInfo",
                    "method": "uniform_get_Dissinfo",
                    "param": [
                        "dirid": fallbackId,
                        "optype": 3,
                        "tag": 1,
                        "userinfo": 0,
                        "pic_dpi": 300
                    ]
                ],
                endpointTag: "uniform_get_Dissinfo"
            ),
               let aiReq0 = aiJSON["req_0"] as? [String: Any],
               let aiData = aiReq0["data"] as? [String: Any],
               let aiSongs = aiData["songlist"] as? [[String: Any]] {
                songList = aiSongs
            }
        }

        if songList.isEmpty {
            logger.warn(
                category: .qqMusic,
                "QQ playlist tracks returned empty songlist",
                metadata: ["playlistId": playlist.rawId, "snippet": response.utf8Snippet400]
            )
            return []
        }

        let tracks = songList.compactMap(parseSearchSong)
        logger.info(
            category: .qqMusic,
            "Fetched QQ playlist tracks",
            metadata: ["playlistId": playlist.rawId, "count": "\(tracks.count)"]
        )
        return tracks
    }

    private func parseMusicuPlaylistItem(_ item: [String: Any], defaultCreator: String) -> Playlist? {
        let dirId = intValue(item["dirId"]) ?? intValue(item["dirid"]) ?? 0
        let tid = stringifyID(item["tid"]) ?? stringifyID(item["disstid"]) ?? stringifyID(item["dissid"])
        let dirShow = intValue(item["dirShow"])

        // Ignore empty/hidden system placeholder buckets unless it is "我喜欢" (201) or has a valid disstid.
        if dirShow == 0 && dirId != 201 {
            return nil
        }

        let title = (item["dirName"] as? String)
            ?? (item["dissname"] as? String)
            ?? (item["title"] as? String)
            ?? ""
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }

        let isLiked = dirId == 201
        let rawId: String
        var opaqueMeta: [String: String] = [:]

        if isLiked {
            rawId = "201"
            opaqueMeta["dirid"] = "201"
        } else if let tid, tid != "0" {
            rawId = tid
            opaqueMeta["disstid"] = tid
            if dirId > 0 {
                opaqueMeta["dirid"] = "\(dirId)"
            }
        } else if dirId > 0 {
            rawId = "\(dirId)"
            opaqueMeta["dirid"] = "\(dirId)"
        } else {
            return nil
        }

        let cover = secureURL(from: firstNonEmptyString(in: item, keys: ["bigpicUrl", "picUrl", "picurl", "logo"]))
        let trackCount = intValue(item["songNum"]) ?? intValue(item["songnum"]) ?? intValue(item["song_cnt"]) ?? 0
        let creatorDict = item["creator"] as? [String: Any]
        let creator = (creatorDict?["nick"] as? String) ?? defaultCreator

        return Playlist(
            platform: .qq,
            rawId: rawId,
            title: trimmedTitle,
            coverURL: cover,
            trackCount: trackCount,
            creatorName: creator,
            isLikedPlaylist: isLiked,
            adapterOpaqueMeta: opaqueMeta
        )
    }

    private func extractCountFromSubtitle(_ subtitle: String?) -> Int? {
        guard let subtitle else { return nil }
        let digits = subtitle.prefix { $0.isNumber }
        return digits.isEmpty ? nil : Int(digits)
    }

    /// Resolves `purl` into an HTTPS stream URL matching `audioNative/qq.ts` lines 872-875.
    private func buildStreamURL(from purl: String, sipList: [String]?) -> URL? {
        let rawURLString: String
        if purl.hasPrefix("http://") || purl.hasPrefix("https://") {
            rawURLString = purl
        } else if Self.startsWithDomainHost(purl) {
            rawURLString = "https://" + purl
        } else {
            let cleanSips = (sipList ?? []).filter { !$0.isEmpty }
            let chosenSip = cleanSips.first(where: { $0.hasPrefix("https://") })
                ?? cleanSips.first
                ?? "https://isure.stream.qqmusic.qq.com/"
            let normalizedSip = chosenSip.hasSuffix("/") ? chosenSip : (chosenSip + "/")
            let normalizedPurl = purl.hasPrefix("/") ? String(purl.dropFirst()) : purl
            rawURLString = normalizedSip + normalizedPurl
        }

        return secureURL(from: rawURLString)
    }

    // MARK: - Unified `musicu.fcg` Transport (`audioNative/qq.ts` lines 90-124)

    private func postMusicu(
        req: [String: Any],
        endpointTag: String,
        commOverride: [String: Any] = [:],
        overrideCredentials: PlatformCredentials? = nil,
        forceAnonymous: Bool = false
    ) async throws -> (json: [String: Any], response: HTTPResponse) {
        let start = Date()
        let credentials = forceAnonymous ? nil : (overrideCredentials ?? keychain.loadCredentials(for: .qq))
        let ctx = credentials.map(extractAuthContext(from:))
        let isAuthenticated = (ctx?.hasMinimumSession == true) && !forceAnonymous

        var comm: [String: Any]
        if isAuthenticated, let ctx {
            comm = [
                "ct": 11,
                "cv": 14_090_008,
                "v": 14_090_008,
                "chid": "10003505",
                "tmeAppID": "qqmusic",
                "OpenUDID": Self.randomLowerHex(bytes: 16),
                "udid": Self.randomLowerHex(bytes: 16),
                "os_ver": "10",
                "phonetype": "MI 6",
                "devicelevel": "29",
                "newdevicelevel": "29",
                "uin": ctx.uin,
                "qq": ctx.uin,
                "format": "json",
                "platform": "yqq.json",
                "authst": ctx.keyst,
                "tmeLoginType": ctx.loginType
            ]
        } else {
            comm = [
                "ct": 24,
                "cv": 0,
                "uin": 0,
                "format": "json"
            ]
        }

        for (key, value) in commOverride {
            comm[key] = value
        }

        let payload: [String: Any] = [
            "comm": comm,
            "req_0": req
        ]

        let bodyData = try JSONSerialization.data(
            withJSONObject: payload,
            options: [.withoutEscapingSlashes]
        )

        guard let url = URL(string: Self.musicuEndpoint) else {
            throw PlaybackError.unknown("Invalid QQ musicu.fcg URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(isAuthenticated ? Self.qqAndroidUA : Self.webUA, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.referer, forHTTPHeaderField: "Referer")

        if isAuthenticated, let credentials, let ctx {
            request.setValue(canonicalCookieHeader(credentials: credentials, ctx: ctx), forHTTPHeaderField: "Cookie")
        }

        let response = try await httpClient.send(
            request,
            category: .qqMusic,
            endpointLabel: endpointTag
        )

        guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
            logger.error(
                category: .qqMusic,
                "QQ musicu returned non-JSON response",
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
                message: "QQ musicu error code=\(effectiveCode)",
                responseSnippet: response.utf8Snippet400
            )
            if effectiveCode == 1000 || effectiveCode == 2000 || effectiveCode == 10006 {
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
            message: "QQ musicu success"
        )
        return (json, response)
    }

    // MARK: - OAuth2 `check_sig` -> `authorize` -> `QQLogin` (`audioNative/qq.ts` lines 224-309)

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
                userAgent: Self.webUA,
                category: .auth,
                endpointLabel: "ptlogin2.check_sig"
            )
            for (k, v) in redirectCookies where !v.isEmpty {
                collected[k] = v
            }
        }

        let pSkey = collected["p_skey"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let uinValue = firstNonEmptyValue(
            forKeys: ["uin", "qqmusic_uin", "p_uin", "superuin", "o_cookie", "wxuin"],
            in: collected
        ) ?? ""
        logger.info(
            category: .auth,
            "QQ check_sig cookie summary",
            metadata: [
                "cookieKeys": collected.keys.sorted().joined(separator: ","),
                "hasPSkey": pSkey.isEmpty ? "false" : "true",
                "hasUin": uinValue.isEmpty ? "false" : "true"
            ]
        )

        if !pSkey.isEmpty {
            let gTk = QQMusicSigner.gTk(from: pSkey)
            let formFields = makeOAuthAuthorizeBody(gTk: gTk)
            if let authURL = URL(string: "https://graph.qq.com/oauth2.0/authorize?\(formFields)") {
                var authReq = URLRequest(url: authURL)
                authReq.httpMethod = "POST"
                authReq.setValue("https://graph.qq.com/", forHTTPHeaderField: "Referer")
                authReq.setValue("https://graph.qq.com", forHTTPHeaderField: "Origin")
                authReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                authReq.httpBody = formFields.data(using: .utf8)

                do {
                    let (authResp, authCookies, visitedURLs) = try await httpClient.sendCollectingRedirects(
                        authReq,
                        initialCookies: collected,
                        referer: "https://graph.qq.com/",
                        userAgent: Self.webUA,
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

                    if foundCode == nil,
                       let bodyText = String(data: authResp.data, encoding: .utf8) {
                        foundCode = extractRegexCode(from: bodyText)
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
                        do {
                            let (loginJSON, loginResp) = try await postMusicu(
                                req: [
                                    "module": "QQConnectLogin.LoginServer",
                                    "method": "QQLogin",
                                    "param": ["code": codeParam]
                                ],
                                endpointTag: "QQConnectLogin.QQLogin",
                                commOverride: [
                                    "g_tk": 5381,
                                    "platform": "yqq"
                                ],
                                forceAnonymous: true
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
                                    collected["qqmusic_uin"] = musicUin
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

    private func makeOAuthAuthorizeBody(gTk: Int) -> String {
        let items: [(String, String)] = [
            ("response_type", "code"),
            ("client_id", Self.pt3rdAid),
            ("redirect_uri", "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/"),
            ("scope", "get_user_info,get_app_friends"),
            ("state", "state"),
            ("switch", ""),
            ("from_ptlogin", "1"),
            ("src", "1"),
            ("update_auth", "1"),
            ("openapi", "1010_1030"),
            ("g_tk", "\(gTk)"),
            ("auth_time", "\(Int(Date().timeIntervalSince1970 * 1000))"),
            ("ui", UUID().uuidString.lowercased())
        ]

        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+/?:")
        return items.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    // MARK: - Parsing & Credential Context

    private struct QQAuthContext {
        let uin: String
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
            forKeys: ["uin", "qqmusic_uin", "o_cookie", "p_uin", "wxuin", "superuin"],
            in: cookies
        ) ?? ""

        let normalizedUin = normalizeUin(rawUin)

        let keyst = firstNonEmptyValue(
            forKeys: ["qm_keyst", "qqmusic_key", "p_skey", "skey"],
            in: cookies
        ) ?? ""

        let gTk = keyst.isEmpty ? 5381 : QQMusicSigner.gTk(from: keyst)
        let hasWxUin = !(cookies["wxuin"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasUin = !(cookies["uin"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let loginType = (keyst.hasPrefix("W_X_") || (hasWxUin && !hasUin)) ? 1 : 2

        return QQAuthContext(
            uin: normalizedUin,
            keyst: keyst,
            gTk: gTk,
            loginType: loginType
        )
    }

    private func canonicalCookieHeader(credentials: PlatformCredentials, ctx: QQAuthContext) -> String {
        var merged = credentials.cookies
        if ctx.hasUserIdentifier {
            merged["uin"] = ctx.uin
            merged["qqmusic_uin"] = ctx.uin
        }
        if !ctx.keyst.isEmpty {
            merged["qm_keyst"] = ctx.keyst
            merged["qqmusic_key"] = ctx.keyst
        }
        return merged.keys.sorted().compactMap { key -> String? in
            guard let val = merged[key], !key.isEmpty, !val.isEmpty else { return nil }
            return "\(key)=\(val)"
        }.joined(separator: "; ")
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
        guard let songMid = firstNonEmptyString(in: song, keys: ["mid", "songmid", "qqMid"]),
              let title = firstNonEmptyString(in: song, keys: ["title", "name", "songname"]) else {
            return nil
        }

        let singers = song["singer"] as? [[String: Any]] ?? []
        let artists = singers.compactMap { $0["name"] as? String }

        let albumDict = song["album"] as? [String: Any]
        let albumName = firstNonEmptyString(in: albumDict ?? song, keys: ["name", "albumname"]) ?? "未知专辑"
        let albumMid = firstNonEmptyString(in: albumDict ?? song, keys: ["mid", "albummid"])
        let coverURL: URL? = albumMid.map { mid in
            URL(string: "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(mid).jpg")
        } ?? nil

        let interval = doubleValue(song["interval"]) ?? 0

        let fileDict = song["file"] as? [String: Any] ?? [:]
        let mediaMid = firstNonEmptyString(in: fileDict, keys: ["media_mid", "mediaMid", "strMediaMid"])
            ?? firstNonEmptyString(in: song, keys: ["media_mid", "mediaMid", "strMediaMid"])
            ?? songMid

        let sizeFlac = int64Value(fileDict["size_flac"] ?? song["sizeflac"])
        let size320 = int64Value(fileDict["size_320mp3"] ?? song["size320"])
        let size128 = int64Value(fileDict["size_128mp3"] ?? song["size128"])
        let sizeTry = int64Value(fileDict["size_try"] ?? song["sizetry"])

        let quality: AudioQuality
        if (sizeFlac ?? 0) > 0 {
            quality = .lossless
        } else if (size320 ?? 0) > 0 {
            quality = .exhigh
        } else {
            quality = .standard
        }

        let payDict = song["pay"] as? [String: Any] ?? [:]
        let payPlay = intValue(payDict["pay_play"] ?? payDict["payplay"]) ?? 0
        let requiresVIP = payPlay == 1

        var opaqueMeta: [String: String] = [
            "media_mid": mediaMid
        ]
        if let sizeFlac, sizeFlac > 0 {
            opaqueMeta["size_flac"] = "\(sizeFlac)"
        }
        if let size320, size320 > 0 {
            opaqueMeta["size_320mp3"] = "\(size320)"
        }
        if let size128, size128 > 0 {
            opaqueMeta["size_128mp3"] = "\(size128)"
        }
        if let sizeTry, sizeTry > 0 {
            opaqueMeta["size_try"] = "\(sizeTry)"
        }
        if let songID = stringifyID(song["id"] ?? song["songid"]) {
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

    private func parseVIPStatus(from dict: [String: Any]) -> (isVIP: Bool, label: String?) {
        if let lvinfo = dict["lvinfo"] as? [[String: Any]], !lvinfo.isEmpty {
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
        if let vipInfo = dict["vipinfo"] as? [String: Any] {
            let isSvip = (intValue(vipInfo["isSvip"]) ?? 0) == 1
            let isVip = (intValue(vipInfo["isVip"]) ?? 0) == 1
            if isSvip { return (true, "超级会员") }
            if isVip { return (true, "绿钻 VIP") }
        }
        if let svip = intValue(dict["svip"]), svip > 0 {
            return (true, "超级会员")
        }
        if let vip = intValue(dict["vip"]), vip > 0 {
            return (true, "绿钻 VIP")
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

    private func extractRegexCode(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"[?&]code=([^&"'\s]+)"#, options: []) else {
            return nil
        }
        let nsText = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: nsText.length)),
              match.numberOfRanges >= 2 else {
            return nil
        }
        let range = match.range(at: 1)
        guard range.location != NSNotFound else { return nil }
        let raw = nsText.substring(with: range)
        return raw.removingPercentEncoding ?? raw
    }

    private static func startsWithDomainHost(_ value: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: #"^[a-z][a-z0-9.-]*\.[a-z]{2,}/"#, options: [.caseInsensitive]) else {
            return false
        }
        let nsValue = value as NSString
        return regex.firstMatch(in: value, options: [], range: NSRange(location: 0, length: nsValue.length)) != nil
    }

    private func firstNonEmptyString(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let s = dict[key] as? String {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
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

    private static func randomLowerHex(bytes count: Int) -> String {
        (0..<count).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    // MARK: - Lyrics (QRC + LRC Fallback)

    /// Fetches QQ Music lyrics: prefers encrypted word-by-word QRC via `lyric_download.fcg` (requires numeric `song_id` + `Referer: https://y.qq.com/`),
    /// and seamlessly falls back to `fcg_query_lyric_new.fcg` (`songmid`) for LRC + Base64 translation when numeric ID or QRC is unavailable.
    public func fetchLyrics(for track: Track) async throws -> LyricPayload {
        guard track.platform == .qq else {
            throw PlaybackError.unsupportedSource("QQMusicAdapter cannot fetch \(track.platform.shortTag) lyrics")
        }

        let songMid = track.rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        var numericSongID: Int64? = int64Value(track.adapterOpaqueMeta["song_id"])

        if numericSongID == nil || (numericSongID ?? 0) <= 0 {
            numericSongID = await fetchSongDetailNumericID(for: songMid)
        }

        // 1. Primary path: word-by-word QRC via `lyric_download.fcg`
        if let musicID = numericSongID, musicID > 0 {
            do {
                if let qrcPayload = try await fetchQRCLyrics(musicID: musicID, trackID: track.id) {
                    return qrcPayload
                }
            } catch {
                logger.debug(
                    category: .qqMusic,
                    "QQ QRC lyric_download failed; falling back to fcg_query_lyric_new",
                    metadata: ["trackId": track.id, "musicId": "\(musicID)", "error": error.localizedDescription]
                )
            }
        } else {
            logger.debug(
                category: .qqMusic,
                "QQ numeric song_id unavailable; falling back to songmid LRC endpoint",
                metadata: ["trackId": track.id, "songmid": songMid]
            )
        }

        // 2. Fallback path: line-by-line Base64 LRC + translation via `fcg_query_lyric_new.fcg`
        return try await fetchFallbackLRCLyrics(songMid: songMid, trackID: track.id)
    }

    private func fetchSongDetailNumericID(for songMid: String) async -> Int64? {
        guard !songMid.isEmpty else { return nil }
        do {
            let (json, _) = try await postMusicu(
                req: [
                    "module": "music.pf_song_detail_svr",
                    "method": "get_song_detail_yqq",
                    "param": [
                        "song_type": 0,
                        "song_mid": songMid
                    ]
                ],
                endpointTag: "get_song_detail_yqq"
            )
            let req0 = json["req_0"] as? [String: Any]
            let dataDict = req0?["data"] as? [String: Any]
            let trackInfo = dataDict?["track_info"] as? [String: Any]
            return int64Value(trackInfo?["id"])
        } catch {
            return nil
        }
    }

    private func fetchQRCLyrics(musicID: Int64, trackID: String) async throws -> LyricPayload? {
        guard let url = URL(string: "https://c.y.qq.com/qqmusic/fcgi-bin/lyric_download.fcg") else {
            return nil
        }

        let bodyString = "musicid=\(musicID)&version=15&miniversion=82&lrctype=4"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyString.data(using: .utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.referer, forHTTPHeaderField: "Referer")
        request.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")

        let response = try await httpClient.send(
            request,
            category: .qqMusic,
            endpointLabel: "lyric_download.fcg"
        )
        guard let rawText = String(data: response.data, encoding: .utf8)?
            .replacingOccurrences(of: "<!--", with: "")
            .replacingOccurrences(of: "-->", with: "") else {
            return nil
        }

        guard let hexContent = QQMusicQrcDecoder.extractTagText("content", from: rawText),
              let decryptedQRC = QQMusicQrcDecoder.decrypt(hex: hexContent),
              !decryptedQRC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let parsedWords = QQMusicQrcDecoder.parseLyricLines(from: decryptedQRC)
        guard !parsedWords.isEmpty else {
            return nil
        }

        var decryptedTrans: String?
        if let hexTrans = QQMusicQrcDecoder.extractTagText("contentts", from: rawText) {
            decryptedTrans = QQMusicQrcDecoder.decrypt(hex: hexTrans)
        }

        logger.info(
            category: .qqMusic,
            "Fetched QQ lyrics",
            metadata: [
                "trackId": trackID,
                "musicId": "\(musicID)",
                "mode": "QRC 逐字",
                "lines": "\(parsedWords.count)",
                "hasTrans": (decryptedTrans?.isEmpty == false) ? "true" : "false"
            ]
        )

        return LyricPayload(
            originalLRC: nil,
            translatedLRC: decryptedTrans,
            wordByWordRaw: decryptedQRC,
            isInstrumental: false,
            formatHint: "qrc"
        )
    }

    private func fetchFallbackLRCLyrics(songMid: String, trackID: String) async throws -> LyricPayload {
        var components = URLComponents(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg")!
        components.queryItems = [
            URLQueryItem(name: "songmid", value: songMid),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "nobase64", value: "0")
        ]
        guard let url = components.url else {
            throw PlaybackError.networkUnavailable(detail: "无效的 QQ 歌词 URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.referer, forHTTPHeaderField: "Referer")
        request.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        if let cookies = keychain.loadCredentials(for: .qq)?.cookieHeaderString, !cookies.isEmpty {
            request.setValue(cookies, forHTTPHeaderField: "Cookie")
        }

        let response = try await httpClient.send(
            request,
            category: .qqMusic,
            endpointLabel: "fcg_query_lyric_new.fcg"
        )

        guard let rawBody = String(data: response.data, encoding: .utf8) else {
            return LyricPayload(originalLRC: nil, translatedLRC: nil, wordByWordRaw: nil, isInstrumental: false, formatHint: nil)
        }

        let cleanedJSONText = Self.stripJSONPWrapperIfPresent(rawBody)
        guard let jsonData = cleanedJSONText.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return LyricPayload(originalLRC: nil, translatedLRC: nil, wordByWordRaw: nil, isInstrumental: false, formatHint: nil)
        }

        let rawLRC = Self.decodeBase64UTF8(json["lyric"] as? String)
        let rawTrans = Self.decodeBase64UTF8(json["trans"] as? String)
        let trimmedLRC = rawLRC?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTrans = rawTrans?.trimmingCharacters(in: .whitespacesAndNewlines)

        let lowered = (trimmedLRC ?? "").lowercased()
        let isInstrumental = lowered.contains("此歌曲为没有填词的纯音乐")
            || lowered.contains("纯音乐，请欣赏")

        let modeLabel: String
        if isInstrumental {
            modeLabel = "纯音乐"
        } else if !(trimmedLRC ?? "").isEmpty {
            modeLabel = "LRC 逐行"
        } else {
            modeLabel = "无歌词"
        }

        logger.info(
            category: .qqMusic,
            "Fetched QQ lyrics",
            metadata: [
                "trackId": trackID,
                "songmid": songMid,
                "mode": modeLabel,
                "hasTrans": (trimmedTrans?.isEmpty == false) ? "true" : "false"
            ]
        )

        return LyricPayload(
            originalLRC: trimmedLRC,
            translatedLRC: trimmedTrans,
            wordByWordRaw: nil,
            isInstrumental: isInstrumental,
            formatHint: (trimmedLRC?.isEmpty == false) ? "lrc" : nil
        )
    }

    private static func stripJSONPWrapperIfPresent(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasPrefix("{"),
              let openParen = trimmed.firstIndex(of: "("),
              let closeParen = trimmed.lastIndex(of: ")"),
              openParen < closeParen else {
            return trimmed
        }
        return String(trimmed[trimmed.index(after: openParen)..<closeParen])
    }

    private static func decodeBase64UTF8(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let compact = raw.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !compact.isEmpty, let data = Data(base64Encoded: compact) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
