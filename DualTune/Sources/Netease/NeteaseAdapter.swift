import Foundation

/// Direct pure-Swift NetEase Cloud Music adapter using native `eapi` encryption (`interface.music.163.com`).
public final class NeteaseAdapter: MusicSourceAdapter, @unchecked Sendable {
    public let platform: MusicPlatform = .netease

    private static let baseHost = "https://interface.music.163.com"
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 NeteaseMusicDesktop/3.0.18"
    private static let referer = "https://music.163.com/"
    private static let origin = "https://music.163.com"
    private static let userIdDefaultsKey = "com.dualtune.netease.userId"

    private let httpClient: DirectHTTPClient
    private let keychain: KeychainStore
    private let logger: AppLogger
    private let deviceId: String
    private let stateLock = NSLock()
    private var cachedUserId: String?

    public init(
        httpClient: DirectHTTPClient = .shared,
        keychain: KeychainStore = .shared,
        logger: AppLogger = .shared
    ) {
        self.httpClient = httpClient
        self.keychain = keychain
        self.logger = logger
        self.deviceId = Self.resolveOrCreateDeviceId()
        self.cachedUserId = UserDefaults.standard.string(forKey: Self.userIdDefaultsKey)
    }

    // MARK: - Auth

    public func checkAuthStatus() async -> AuthStatus {
        guard let credentials = keychain.loadCredentials(for: .netease),
              let musicU = credentials.cookies["MUSIC_U"],
              !musicU.isEmpty else {
            return .loggedOut
        }

        do {
            let (json, _) = try await postEapi(
                eapiPath: "/eapi/w/nuser/account/get",
                apiPath: "/api/w/nuser/account/get",
                params: [:]
            )

            let accountDict = json["account"] as? [String: Any]
            let profileDict = json["profile"] as? [String: Any]

            guard let accountDict, let profileDict else {
                logger.warn(
                    category: .netease,
                    "NetEase account check returned empty profile; cookie likely expired",
                    metadata: ["snippet": redactedJSONSnippet(json)]
                )
                return .expired(reason: "账号信息为空，请重新登录")
            }

            let rawUserId = accountDict["id"] ?? profileDict["userId"]
            let userId = stringifyID(rawUserId) ?? "unknown"
            if userId != "unknown" {
                saveCachedUserId(userId)
            }
            let nickname = (profileDict["nickname"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalNickname = (nickname?.isEmpty == false) ? nickname! : "网易云用户"
            let avatarURL = secureURL(from: profileDict["avatarUrl"] as? String)

            let accountVIPType = intValue(accountDict["vipType"]) ?? 0
            let profileVIPType = intValue(profileDict["vipType"]) ?? 0
            let vipType = max(accountVIPType, profileVIPType)
            let isVIP = vipType > 0
            let vipLabel: String? = isVIP ? (vipType == 11 ? "黑胶 VIP" : "VIP") : nil

            let account = UserAccount(
                platform: .netease,
                userId: userId,
                nickname: finalNickname,
                avatarURL: avatarURL,
                isVIP: isVIP,
                vipLabel: vipLabel
            )

            logger.info(
                category: .auth,
                "Verified NetEase session",
                metadata: [
                    "userId": userId,
                    "nickname": finalNickname,
                    "vipType": "\(vipType)"
                ]
            )
            return .authenticated(account)
        } catch let error as PlaybackError {
            switch error {
            case .cookieExpired, .notAuthenticated:
                return .expired(reason: error.localizedDescription)
            default:
                logger.warn(
                    category: .auth,
                    "NetEase auth check failed",
                    metadata: ["error": error.localizedDescription]
                )
                return .expired(reason: error.localizedDescription)
            }
        } catch {
            return .expired(reason: error.localizedDescription)
        }
    }

    public func generateLoginQRCode() async throws -> QRLoginSession {
        let (json, _) = try await postEapi(
            eapiPath: "/eapi/login/qrcode/unikey",
            apiPath: "/api/login/qrcode/unikey",
            params: ["type": 1]
        )

        guard let unikey = json["unikey"] as? String, !unikey.isEmpty else {
            let snippet = redactedJSONSnippet(json)
            logger.error(
                category: .netease,
                "Missing unikey in QR code generation response",
                metadata: ["snippet": snippet]
            )
            throw PlaybackError.invalidResponse(
                platform: .netease,
                code: intValue(json["code"]),
                message: "未返回二维码 unikey"
            )
        }

        let loginURL = URL(string: "https://music.163.com/login?codekey=\(unikey)")
        let now = Date()
        logger.info(
            category: .auth,
            "Generated NetEase QR login session",
            metadata: ["unikeyPrefix": String(unikey.prefix(8))]
        )
        return QRLoginSession(
            id: unikey,
            platform: .netease,
            qrContentURL: loginURL,
            qrImageData: nil,
            createdAt: now,
            expiresAt: now.addingTimeInterval(180),
            opaqueContext: ["unikey": unikey]
        )
    }

    public func pollLoginStatus(session: QRLoginSession) async throws -> AuthStatus {
        guard !session.isExpired else {
            throw PlaybackError.qrExpired(platform: .netease)
        }

        let (json, response) = try await postEapi(
            eapiPath: "/eapi/login/qrcode/client/login",
            apiPath: "/api/login/qrcode/client/login",
            params: [
                "type": 1,
                "key": session.id
            ],
            allowedBusinessCodes: [800, 801, 802, 803]
        )

        let code = intValue(json["code"]) ?? -1
        switch code {
        case 800:
            logger.info(category: .auth, "NetEase QR code expired (800)")
            throw PlaybackError.qrExpired(platform: .netease)

        case 801:
            return .awaitingQRScan

        case 802:
            let nickname = json["nickname"] as? String
            return .qrScannedAwaitingConfirm(nickname: nickname)

        case 803:
            var mergedCookies = response.cookies
            if let bodyCookieString = json["cookie"] as? String, !bodyCookieString.isEmpty {
                let parsed = PlatformCredentials.parseRawCookieString(bodyCookieString, platform: .netease)
                for (k, v) in parsed.cookies {
                    mergedCookies[k] = v
                }
            }

            guard let musicU = mergedCookies["MUSIC_U"], !musicU.isEmpty else {
                logger.error(
                    category: .auth,
                    "NetEase QR login returned 803 without MUSIC_U cookie",
                    metadata: ["snippet": response.utf8Snippet400]
                )
                throw PlaybackError.invalidResponse(
                    platform: .netease,
                    code: 803,
                    message: "登录成功但未提取到 MUSIC_U Cookie"
                )
            }

            let credentials = PlatformCredentials(platform: .netease, cookies: mergedCookies)
            try keychain.saveCredentials(credentials)
            logger.info(
                category: .auth,
                "NetEase QR login succeeded (803)",
                metadata: ["MUSIC_U": LogRedactor.maskSecret(musicU)]
            )

            let verifiedStatus = await checkAuthStatus()
            if case .authenticated = verifiedStatus {
                return verifiedStatus
            }
            return .authenticated(
                UserAccount(
                    platform: .netease,
                    userId: "ncm-qr",
                    nickname: (json["nickname"] as? String) ?? "网易云用户",
                    isVIP: false
                )
            )

        default:
            logger.error(
                category: .netease,
                "Unexpected NetEase QR poll status",
                metadata: ["bizCode": "\(code)", "snippet": response.utf8Snippet400]
            )
            throw PlaybackError.invalidResponse(
                platform: .netease,
                code: code,
                message: json["message"] as? String ?? "二维码状态异常"
            )
        }
    }

    public func importManualCookie(_ rawCookie: String) throws {
        let parsed = PlatformCredentials.parseRawCookieString(rawCookie, platform: .netease)
        guard let musicU = parsed.cookies["MUSIC_U"], !musicU.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PlaybackError.invalidCookieFormat(
                platform: .netease,
                detail: "未检测到有效 MUSIC_U 字段"
            )
        }

        try keychain.saveCredentials(parsed)
        logger.info(
            category: .auth,
            "Imported manual NetEase Cookie",
            metadata: [
                "MUSIC_U": LogRedactor.maskSecret(musicU),
                "cookieCount": "\(parsed.cookies.count)"
            ]
        )
    }

    public func logout() async {
        keychain.deleteCredentials(for: .netease)
        saveCachedUserId(nil)
        logger.info(category: .auth, "Logged out of NetEase")
    }

    // MARK: - Search & Stream Resolution

    public func search(keyword: String, limit: Int) async throws -> [Track] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let clampedLimit = max(1, min(limit, 50))
        let (json, response) = try await postEapi(
            eapiPath: "/eapi/cloudsearch/pc",
            apiPath: "/api/cloudsearch/pc",
            params: [
                "s": trimmed,
                "type": 1,
                "limit": clampedLimit,
                "offset": 0,
                "total": true
            ]
        )

        guard let result = json["result"] as? [String: Any] else {
            logger.warn(
                category: .netease,
                "NetEase search response missing result object",
                metadata: ["snippet": response.utf8Snippet400]
            )
            return []
        }

        let songs = result["songs"] as? [[String: Any]] ?? []
        let tracks = songs.compactMap(parseSearchSong)
        logger.info(
            category: .netease,
            "NetEase search completed",
            metadata: ["keyword": trimmed, "count": "\(tracks.count)"]
        )
        return tracks
    }

    public func resolvePlayableURL(
        for track: Track,
        preferredQuality: PreferredAudioQuality
    ) async throws -> PlayableStream {
        guard track.platform == .netease else {
            throw PlaybackError.unsupportedSource("NeteaseAdapter cannot resolve \(track.platform.shortTag)")
        }

        guard let songIDInt = Int64(track.rawId) else {
            throw PlaybackError.streamUnavailable(trackID: track.id, reason: "无效网易云歌曲 ID")
        }

        let levelAttempts = levelAttempts(for: preferredQuality)
        logger.debug(
            category: .netease,
            "Resolving NetEase stream with quality preference",
            metadata: [
                "trackId": track.id,
                "preferred": preferredQuality.rawValue,
                "levels": levelAttempts.map(\.level).joined(separator: "->")
            ]
        )

        var lastObservedCode: Int?
        var lastObservedFee: Int?
        var lastSnippet = ""

        for attempt in levelAttempts {
            let (json, response) = try await postEapi(
                eapiPath: "/eapi/song/enhance/player/url/v1",
                apiPath: "/api/song/enhance/player/url/v1",
                params: [
                    "ids": "[\(songIDInt)]",
                    "level": attempt.level,
                    "encodeType": attempt.encodeType
                ]
            )

            lastSnippet = response.utf8Snippet400
            guard let items = json["data"] as? [[String: Any]], let item = items.first else {
                logger.warn(
                    category: .netease,
                    "NetEase player/url/v1 returned empty data array",
                    metadata: ["level": attempt.level, "snippet": lastSnippet]
                )
                continue
            }

            let itemCode = intValue(item["code"]) ?? 200
            let fee = intValue(item["fee"])
            lastObservedCode = itemCode
            lastObservedFee = fee

            guard let urlString = item["url"] as? String,
                  !urlString.isEmpty,
                  let streamURL = URL(string: urlString) else {
                logger.warn(
                    category: .netease,
                    "NetEase stream URL empty at requested level",
                    metadata: [
                        "trackId": track.id,
                        "level": attempt.level,
                        "itemCode": "\(itemCode)",
                        "fee": fee.map(String.init) ?? "-",
                        "snippet": lastSnippet
                    ]
                )
                continue
            }

            // Strictly detect 30s preview streams via `freeTrialInfo`.
            let trialInfo = item["freeTrialInfo"] as? [String: Any]
            let isTrial = trialInfo != nil
            if let trialInfo {
                let startSec = trialInfo["start"] ?? 0
                let endSec = trialInfo["end"] ?? 0
                logger.warn(
                    category: .netease,
                    "NetEase returned 30s trial stream (freeTrialInfo non-nil)",
                    metadata: [
                        "trackId": track.id,
                        "level": attempt.level,
                        "trialStart": "\(startSec)",
                        "trialEnd": "\(endSec)",
                        "fee": fee.map(String.init) ?? "-"
                    ]
                )
            }

            let resolvedLevel = (item["level"] as? String) ?? attempt.level
            let quality = mapQuality(level: resolvedLevel, isTrial: isTrial)
            let bitrateBps = intValue(item["br"]) ?? 0
            let bitrateKbps = bitrateBps > 0 ? bitrateBps / 1000 : nil
            let fileExtension = (item["type"] as? String)?.lowercased()
            let sizeBytes = int64Value(item["size"])
            let expiSeconds = intValue(item["expi"]) ?? 1200
            let expiresAt = Date().addingTimeInterval(TimeInterval(max(60, expiSeconds)))

            return PlayableStream(
                trackID: track.id,
                platform: .netease,
                url: streamURL,
                quality: quality,
                isTrial: isTrial,
                bitrateKbps: bitrateKbps,
                fileExtension: fileExtension,
                contentLengthBytes: sizeBytes,
                expiresAt: expiresAt,
                requestHeaders: [
                    "User-Agent": Self.userAgent,
                    "Referer": Self.referer
                ]
            )
        }

        logger.error(
            category: .netease,
            "Failed to resolve NetEase playable stream across all quality tiers",
            metadata: [
                "trackId": track.id,
                "itemCode": lastObservedCode.map(String.init) ?? "-",
                "fee": lastObservedFee.map(String.init) ?? "-",
                "snippet": lastSnippet
            ]
        )

        if lastObservedFee == 1 || lastObservedFee == 4 {
            let hasCookie = !(keychain.loadCredentials(for: .netease)?.cookies["MUSIC_U"]?.isEmpty ?? true)
            if !hasCookie {
                throw PlaybackError.vipRequired(platform: .netease, isTrialOnly: false)
            }
            throw PlaybackError.vipRequired(platform: .netease, isTrialOnly: false)
        }
        if lastObservedCode == -110 || lastObservedCode == 404 {
            throw PlaybackError.noCopyright(platform: .netease, trackTitle: track.title)
        }
        throw PlaybackError.streamUnavailable(
            trackID: track.id,
            reason: "未获取到可用播放直链 (code=\(lastObservedCode.map(String.init) ?? "-"))"
        )
    }

    // MARK: - Playlists

    public func fetchUserPlaylists() async throws -> [Playlist] {
        let uid = try await resolveAuthenticatedUserId()
        let (json, response) = try await postEapi(
            eapiPath: "/eapi/user/playlist",
            apiPath: "/api/user/playlist",
            params: [
                "uid": uid,
                "limit": 100,
                "offset": 0,
                "includeVideo": true
            ]
        )

        guard let rawPlaylists = json["playlist"] as? [[String: Any]] else {
            logger.warn(
                category: .netease,
                "NetEase user/playlist response missing playlist array",
                metadata: ["snippet": response.utf8Snippet400]
            )
            return []
        }

        var mapped: [Playlist] = []
        mapped.reserveCapacity(rawPlaylists.count)

        for item in rawPlaylists {
            guard let rawId = stringifyID(item["id"]),
                  let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else {
                continue
            }

            let specialType = intValue(item["specialType"]) ?? 0
            let isLiked = specialType == 5 || name.contains("喜欢的音乐")
            let coverURL = secureURL(from: item["coverImgUrl"] as? String)
            let trackCount = intValue(item["trackCount"]) ?? 0
            let creator = item["creator"] as? [String: Any]
            let creatorName = (creator?["nickname"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            mapped.append(
                Playlist(
                    platform: .netease,
                    rawId: rawId,
                    title: name,
                    coverURL: coverURL,
                    trackCount: trackCount,
                    creatorName: creatorName,
                    isLikedPlaylist: isLiked
                )
            )
        }

        mapped.sort { lhs, rhs in
            if lhs.isLikedPlaylist != rhs.isLikedPlaylist {
                return lhs.isLikedPlaylist
            }
            return false
        }

        logger.info(
            category: .netease,
            "Fetched NetEase user playlists",
            metadata: ["count": "\(mapped.count)", "uid": uid]
        )
        return mapped
    }

    public func fetchPlaylistTracks(playlist: Playlist) async throws -> [Track] {
        guard playlist.platform == .netease else {
            throw PlaybackError.unsupportedSource("NeteaseAdapter cannot load \(playlist.platform.shortTag) playlist")
        }

        let (json, response) = try await postEapi(
            eapiPath: "/eapi/v6/playlist/detail",
            apiPath: "/api/v6/playlist/detail",
            params: [
                "id": playlist.rawId,
                "n": 100_000,
                "s": 8
            ]
        )

        guard let playlistDict = json["playlist"] as? [String: Any] else {
            logger.warn(
                category: .netease,
                "NetEase playlist/detail missing playlist object",
                metadata: ["playlistId": playlist.rawId, "snippet": response.utf8Snippet400]
            )
            return []
        }

        let inlineTracks = playlistDict["tracks"] as? [[String: Any]] ?? []
        let trackIdEntries = playlistDict["trackIds"] as? [[String: Any]] ?? []
        let orderedIDs = trackIdEntries.compactMap { stringifyID($0["id"]) }

        // If inline `tracks` already covers every `trackIds` entry, return directly.
        if !inlineTracks.isEmpty && (orderedIDs.isEmpty || inlineTracks.count >= orderedIDs.count) {
            let tracks = inlineTracks.compactMap(parseSearchSong)
            logger.info(
                category: .netease,
                "Fetched NetEase playlist tracks (inline)",
                metadata: ["playlistId": playlist.rawId, "count": "\(tracks.count)"]
            )
            return tracks
        }

        guard !orderedIDs.isEmpty else {
            return inlineTracks.compactMap(parseSearchSong)
        }

        // Complete all remaining IDs via `/eapi/v3/song/detail` in chunks of 400.
        let fullTracks = try await fetchSongsByIds(orderedIDs)
        logger.info(
            category: .netease,
            "Fetched NetEase playlist tracks via v3/song/detail",
            metadata: [
                "playlistId": playlist.rawId,
                "requestedIds": "\(orderedIDs.count)",
                "resolvedCount": "\(fullTracks.count)"
            ]
        )
        return fullTracks
    }

    private func fetchSongsByIds(_ songIds: [String]) async throws -> [Track] {
        var tracksById: [String: Track] = [:]
        tracksById.reserveCapacity(songIds.count)

        let chunkSize = 400
        var offset = 0
        while offset < songIds.count {
            let end = min(offset + chunkSize, songIds.count)
            let chunk = Array(songIds[offset..<end])
            let cEntries = chunk.compactMap { id -> [String: Int64]? in
                guard let numeric = Int64(id) else { return nil }
                return ["id": numeric]
            }
            let cData = try JSONSerialization.data(withJSONObject: cEntries, options: [])
            let cString = String(data: cData, encoding: .utf8) ?? "[]"
            let idsListString = "[\(chunk.joined(separator: ","))]"

            let (json, _) = try await postEapi(
                eapiPath: "/eapi/v3/song/detail",
                apiPath: "/api/v3/song/detail",
                params: [
                    "c": cString,
                    "ids": idsListString
                ]
            )

            let songs = json["songs"] as? [[String: Any]] ?? []
            for rawSong in songs {
                if let track = parseSearchSong(rawSong) {
                    tracksById[track.rawId] = track
                }
            }
            offset = end
        }

        return songIds.compactMap { tracksById[$0] }
    }

    private func resolveAuthenticatedUserId() async throws -> String {
        if let cached = readCachedUserId(), !cached.isEmpty, cached != "unknown" {
            return cached
        }
        let status = await checkAuthStatus()
        if case let .authenticated(account) = status, !account.userId.isEmpty, account.userId != "unknown" {
            saveCachedUserId(account.userId)
            return account.userId
        }
        if case let .expired(reason) = status {
            throw PlaybackError.cookieExpired(platform: .netease, detail: reason)
        }
        throw PlaybackError.notAuthenticated(platform: .netease)
    }

    private func readCachedUserId() -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cachedUserId
    }

    private func saveCachedUserId(_ userId: String?) {
        stateLock.lock()
        cachedUserId = userId
        stateLock.unlock()
        if let userId, !userId.isEmpty {
            UserDefaults.standard.set(userId, forKey: Self.userIdDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.userIdDefaultsKey)
        }
    }

    private func levelAttempts(for preferredQuality: PreferredAudioQuality) -> [(level: String, encodeType: String)] {
        switch preferredQuality {
        case .autoHighest, .lossless:
            return [
                ("lossless", "flac"),
                ("exhigh", "aac"),
                ("standard", "mp3")
            ]
        case .high:
            return [
                ("exhigh", "aac"),
                ("standard", "mp3")
            ]
        case .standard:
            return [
                ("standard", "mp3")
            ]
        }
    }

    // MARK: - EAPI Transport & Mapping

    private func postEapi(
        eapiPath: String,
        apiPath: String,
        params: [String: Any],
        allowedBusinessCodes: Set<Int> = [200]
    ) async throws -> (json: [String: Any], response: HTTPResponse) {
        let start = Date()
        let storedCookies = keychain.loadCredentials(for: .netease)?.cookies ?? [:]

        var effectiveCookies: [String: String] = [
            "os": "pc",
            "appver": "3.0.18",
            "osver": "macOS 15.0",
            "channel": "netease",
            "deviceId": deviceId
        ]
        for (k, v) in storedCookies where !k.isEmpty {
            effectiveCookies[k] = v
        }

        var headerDict: [String: String] = [
            "os": "pc",
            "appver": "3.0.18",
            "osver": "macOS 15.0",
            "channel": "netease",
            "deviceId": deviceId,
            "requestId": "\(Int(Date().timeIntervalSince1970 * 1000))_\(Int.random(in: 1000...9999))"
        ]
        if let musicU = effectiveCookies["MUSIC_U"], !musicU.isEmpty {
            headerDict["MUSIC_U"] = musicU
        }
        if let csrf = effectiveCookies["__csrf"], !csrf.isEmpty {
            headerDict["__csrf"] = csrf
        }

        let headerJSONData = try JSONSerialization.data(
            withJSONObject: headerDict,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        let headerJSONString = String(data: headerJSONData, encoding: .utf8) ?? "{}"

        var fullPayload = params
        fullPayload["header"] = headerJSONString
        fullPayload["e_r"] = false

        let body = try NeteaseCrypto.encryptEapi(
            apiPath: apiPath,
            payload: fullPayload,
            logger: logger
        )

        guard let url = URL(string: "\(Self.baseHost)\(eapiPath)") else {
            throw PlaybackError.unknown("Invalid NetEase URL: \(eapiPath)")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.referer, forHTTPHeaderField: "Referer")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let cookieHeader = effectiveCookies.keys.sorted().compactMap { key -> String? in
            guard let value = effectiveCookies[key] else { return nil }
            return "\(key)=\(value)"
        }.joined(separator: "; ")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        let response = try await httpClient.send(
            request,
            category: .netease,
            endpointLabel: eapiPath
        )

        let decryptedData = try NeteaseCrypto.decryptEapiResponse(response.data, logger: logger)
        guard let jsonObject = try? JSONSerialization.jsonObject(with: decryptedData) as? [String: Any] else {
            let snippet = LogRedactor.redact(String(data: decryptedData.prefix(400), encoding: .utf8) ?? "<invalid-utf8>")
            logger.error(
                category: .netease,
                "NetEase decrypted payload is not a JSON dictionary",
                metadata: ["endpoint": eapiPath, "snippet": snippet]
            )
            throw PlaybackError.invalidResponse(platform: .netease, code: nil, message: "响应非 JSON 对象")
        }

        let durationMs = max(0, Int(Date().timeIntervalSince(start) * 1000))
        let bizCode = intValue(jsonObject["code"]) ?? 200
        let snippet = redactedJSONSnippet(jsonObject)

        if !allowedBusinessCodes.contains(bizCode) {
            logger.logNetwork(
                category: .netease,
                method: "POST",
                endpoint: eapiPath,
                statusCode: response.statusCode,
                durationMs: durationMs,
                businessCode: bizCode,
                message: "NetEase business error code=\(bizCode)",
                responseSnippet: snippet
            )

            switch bizCode {
            case -460, -462:
                throw PlaybackError.riskControlBlocked(
                    platform: .netease,
                    code: bizCode,
                    detail: (jsonObject["message"] as? String) ?? "触发网易云风控拦截，请稍后重试或手动导入 Cookie"
                )
            case 301:
                throw PlaybackError.cookieExpired(
                    platform: .netease,
                    detail: (jsonObject["message"] as? String) ?? "需要登录 (301)"
                )
            default:
                throw PlaybackError.invalidResponse(
                    platform: .netease,
                    code: bizCode,
                    message: jsonObject["message"] as? String ?? jsonObject["msg"] as? String
                )
            }
        }

        logger.logNetwork(
            category: .netease,
            method: "POST",
            endpoint: eapiPath,
            statusCode: response.statusCode,
            durationMs: durationMs,
            businessCode: bizCode,
            message: "NetEase EAPI success"
        )
        return (jsonObject, response)
    }

    private func parseSearchSong(_ song: [String: Any]) -> Track? {
        guard let rawID = stringifyID(song["id"]),
              let title = song["name"] as? String else {
            return nil
        }

        let artistList = (song["ar"] as? [[String: Any]]) ?? (song["artists"] as? [[String: Any]]) ?? []
        let artists = artistList.compactMap { $0["name"] as? String }

        let albumDict = (song["al"] as? [String: Any]) ?? (song["album"] as? [String: Any])
        let albumName = (albumDict?["name"] as? String) ?? "未知专辑"
        let coverURL = secureURL(from: albumDict?["picUrl"] as? String)

        let durationMs = doubleValue(song["dt"]) ?? doubleValue(song["duration"]) ?? 0
        let duration = durationMs > 0 ? durationMs / 1000.0 : 0

        let fee = intValue(song["fee"]) ?? 0
        let requiresVIP = (fee == 1 || fee == 4)

        let quality: AudioQuality
        if song["hr"] is [String: Any] {
            quality = .hiRes
        } else if song["sq"] is [String: Any] {
            quality = .lossless
        } else if song["h"] is [String: Any] {
            quality = .exhigh
        } else if song["m"] is [String: Any] {
            quality = .higher
        } else {
            quality = .standard
        }

        return Track(
            platform: .netease,
            rawId: rawID,
            title: title,
            artists: artists,
            album: albumName,
            coverURL: coverURL,
            duration: duration,
            availableQuality: quality,
            isTrial: false,
            requiresVIP: requiresVIP
        )
    }

    private func mapQuality(level: String, isTrial: Bool) -> AudioQuality {
        if isTrial { return .trial }
        switch level.lowercased() {
        case "jymaster", "sky", "jyeffect", "hires":
            return .hiRes
        case "lossless":
            return .lossless
        case "exhigh":
            return .exhigh
        case "higher":
            return .higher
        default:
            return .standard
        }
    }

    private func redactedJSONSnippet(_ json: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: []),
              let text = String(data: data, encoding: .utf8) else {
            return "<non-json>"
        }
        return LogRedactor.redact(String(text.prefix(400)))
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

    private static func resolveOrCreateDeviceId() -> String {
        let key = "com.dualtune.netease.deviceId"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(generated, forKey: key)
        return generated
    }

    // MARK: - Lyrics

    /// Fetches word-by-word (`yrc`), line-by-line (`lrc`), and translated (`tlyric`) lyrics via `/eapi/song/lyric/v1`.
    public func fetchLyrics(for track: Track) async throws -> LyricPayload {
        guard track.platform == .netease else {
            throw PlaybackError.unsupportedSource("NeteaseAdapter cannot fetch \(track.platform.shortTag) lyrics")
        }

        let (json, _) = try await postEapi(
            eapiPath: "/eapi/song/lyric/v1",
            apiPath: "/api/song/lyric/v1",
            params: [
                "id": track.rawId,
                "cp": false,
                "lv": 1,
                "tv": 1,
                "yv": 1,
                "rv": 0,
                "kv": 0
            ]
        )

        let noLyric = (json["nolyric"] as? Bool) ?? false
        let yrcDict = json["yrc"] as? [String: Any]
        let lrcDict = json["lrc"] as? [String: Any]
        let tlyricDict = json["tlyric"] as? [String: Any]
        let ytlrcDict = json["ytlrc"] as? [String: Any]

        let rawYRC = (yrcDict?["lyric"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawLRC = (lrcDict?["lyric"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTrans = ((ytlrcDict?["lyric"] as? String) ?? (tlyricDict?["lyric"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let hasYRC = !(rawYRC ?? "").isEmpty && !NetEaseYrcParser.parseLyricLines(from: rawYRC ?? "").isEmpty
        let hasLRC = !(rawLRC ?? "").isEmpty

        let modeLabel: String
        if noLyric && !hasYRC && !hasLRC {
            modeLabel = "纯音乐"
        } else if hasYRC {
            modeLabel = "YRC 逐字"
        } else if hasLRC {
            modeLabel = "LRC 逐行"
        } else {
            modeLabel = "无歌词"
        }

        logger.info(
            category: .netease,
            "Fetched NetEase lyrics",
            metadata: [
                "trackId": track.id,
                "mode": modeLabel,
                "hasTrans": (rawTrans?.isEmpty == false) ? "true" : "false"
            ]
        )

        return LyricPayload(
            originalLRC: rawLRC,
            translatedLRC: rawTrans,
            wordByWordRaw: hasYRC ? rawYRC : nil,
            isInstrumental: noLyric && !hasYRC && !hasLRC,
            formatHint: hasYRC ? "yrc" : (hasLRC ? "lrc" : nil)
        )
    }
}
