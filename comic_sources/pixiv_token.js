class PixivToken extends ComicSource {
    name = "Pixiv"
    key = "pixiv_token"
    version = "0.3.55"
    minAppVersion = "2.0.0"
    url = "https://cdn.jsdelivr.net/gh/gallhall/venerav-configs@main/pixiv_token.js"
    get oauthUrl() {
        return "https://oauth.secure.pixiv.net/auth/token"
    }

    get apiUrl() {
        return "https://app-api.pixiv.net"
    }

    // 旧版设置仅用于迁移/兼容；新版不再声明这些输入项。
    legacySetting(key) {
        let settings = this.loadData("settings")
        if (!settings || typeof settings !== "object" || !Object.prototype.hasOwnProperty.call(settings, key)) return undefined
        return String(settings[key] ?? "").trim()
    }

    clientOverride(key) {
        let profile = this.loadData("client_profile_override")
        if (profile && typeof profile === "object") return String(profile[key] || "").trim()
        return this.legacySetting(key) || ""
    }

    // 社区 PixivPy 公开的客户端默认配置；并非用户凭据或官方授权声明。
    // https://github.com/upbit/pixivpy/blob/master/pixivpy3/api.py
    get clientId() {
        return this.clientOverride("clientId") || "MOBrBDS8blbauoSck0ZfDbtuzpyT"
    }

    get clientSecret() {
        return this.clientOverride("clientSecret") || "lsACyCD94FhDUtGTXi3QzcFE2uU1hqtDaKeqrdwj"
    }

    get hashSalt() {
        return this.clientOverride("hashSalt") || "28c1fdd170a5204386cb1313c7077b34f83e4aaf4aa829ce78c231e05b0bae2c"
    }

    get userAgent() {
        return "PixivAndroidApp/5.0.234 (Android 11; Venera)"
    }

    get imageUserAgent() {
        return "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Mobile Safari/537.36"
    }

    get imageHeaders() {
        return {
            "Referer": "https://www.pixiv.net/",
            "User-Agent": this.imageUserAgent,
            "Accept": "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8",
        }
    }

    get defaultHeaders() {
        return {
            "User-Agent": this.userAgent,
            "Accept-Language": "zh-CN",
            "App-OS": "android",
            "App-OS-Version": "11",
            "App-Version": "5.0.234",
            "Referer": "https://app-api.pixiv.net/",
        }
    }

    mergeHeaders(headers) {
        return Object.assign({}, this.defaultHeaders, headers || {})
    }

    md5(input) {
        // 优先用 Venera 内置 Convert，失败再回退手写实现
        try {
            if (typeof Convert !== "undefined" && Convert.md5 && Convert.encodeUtf8 && Convert.hexEncode) {
                return Convert.hexEncode(Convert.md5(Convert.encodeUtf8(String(input)))).toLowerCase()
            }
        } catch (_) {}
        function cmn(q, a, b, x, s, t) {
            a = add32(add32(a, q), add32(x, t))
            return add32((a << s) | (a >>> (32 - s)), b)
        }
        function ff(a, b, c, d, x, s, t) {
            return cmn((b & c) | ((~b) & d), a, b, x, s, t)
        }
        function gg(a, b, c, d, x, s, t) {
            return cmn((b & d) | (c & (~d)), a, b, x, s, t)
        }
        function hh(a, b, c, d, x, s, t) {
            return cmn(b ^ c ^ d, a, b, x, s, t)
        }
        function ii(a, b, c, d, x, s, t) {
            return cmn(c ^ (b | (~d)), a, b, x, s, t)
        }
        function md5cycle(x, k) {
            let a = x[0], b = x[1], c = x[2], d = x[3]
            a = ff(a, b, c, d, k[0], 7, -680876936)
            d = ff(d, a, b, c, k[1], 12, -389564586)
            c = ff(c, d, a, b, k[2], 17, 606105819)
            b = ff(b, c, d, a, k[3], 22, -1044525330)
            a = ff(a, b, c, d, k[4], 7, -176418897)
            d = ff(d, a, b, c, k[5], 12, 1200080426)
            c = ff(c, d, a, b, k[6], 17, -1473231341)
            b = ff(b, c, d, a, k[7], 22, -45705983)
            a = ff(a, b, c, d, k[8], 7, 1770035416)
            d = ff(d, a, b, c, k[9], 12, -1958414417)
            c = ff(c, d, a, b, k[10], 17, -42063)
            b = ff(b, c, d, a, k[11], 22, -1990404162)
            a = ff(a, b, c, d, k[12], 7, 1804603682)
            d = ff(d, a, b, c, k[13], 12, -40341101)
            c = ff(c, d, a, b, k[14], 17, -1502002290)
            b = ff(b, c, d, a, k[15], 22, 1236535329)
            a = gg(a, b, c, d, k[1], 5, -165796510)
            d = gg(d, a, b, c, k[6], 9, -1069501632)
            c = gg(c, d, a, b, k[11], 14, 643717713)
            b = gg(b, c, d, a, k[0], 20, -373897302)
            a = gg(a, b, c, d, k[5], 5, -701558691)
            d = gg(d, a, b, c, k[10], 9, 38016083)
            c = gg(c, d, a, b, k[15], 14, -660478335)
            b = gg(b, c, d, a, k[4], 20, -405537848)
            a = gg(a, b, c, d, k[9], 5, 568446438)
            d = gg(d, a, b, c, k[14], 9, -1019803690)
            c = gg(c, d, a, b, k[3], 14, -187363961)
            b = gg(b, c, d, a, k[8], 20, 1163531501)
            a = gg(a, b, c, d, k[13], 5, -1444681467)
            d = gg(d, a, b, c, k[2], 9, -51403784)
            c = gg(c, d, a, b, k[7], 14, 1735328473)
            b = gg(b, c, d, a, k[12], 20, -1926607734)
            a = hh(a, b, c, d, k[5], 4, -378558)
            d = hh(d, a, b, c, k[8], 11, -2022574463)
            c = hh(c, d, a, b, k[11], 16, 1839030562)
            b = hh(b, c, d, a, k[14], 23, -35309556)
            a = hh(a, b, c, d, k[1], 4, -1530992060)
            d = hh(d, a, b, c, k[4], 11, 1272893353)
            c = hh(c, d, a, b, k[7], 16, -155497632)
            b = hh(b, c, d, a, k[10], 23, -1094730640)
            a = hh(a, b, c, d, k[13], 4, 681279174)
            d = hh(d, a, b, c, k[0], 11, -358537222)
            c = hh(c, d, a, b, k[3], 16, -722521979)
            b = hh(b, c, d, a, k[6], 23, 76029189)
            a = hh(a, b, c, d, k[9], 4, -640364487)
            d = hh(d, a, b, c, k[12], 11, -421815835)
            c = hh(c, d, a, b, k[15], 16, 530742520)
            b = hh(b, c, d, a, k[2], 23, -995338651)
            a = ii(a, b, c, d, k[0], 6, -198630844)
            d = ii(d, a, b, c, k[7], 10, 1126891415)
            c = ii(c, d, a, b, k[14], 15, -1416354905)
            b = ii(b, c, d, a, k[5], 21, -57434055)
            a = ii(a, b, c, d, k[12], 6, 1700485571)
            d = ii(d, a, b, c, k[3], 10, -1894986606)
            c = ii(c, d, a, b, k[10], 15, -1051523)
            b = ii(b, c, d, a, k[1], 21, -2054922799)
            a = ii(a, b, c, d, k[8], 6, 1873313359)
            d = ii(d, a, b, c, k[15], 10, -30611744)
            c = ii(c, d, a, b, k[6], 15, -1560198380)
            b = ii(b, c, d, a, k[13], 21, 1309151649)
            a = ii(a, b, c, d, k[4], 6, -145523070)
            d = ii(d, a, b, c, k[11], 10, -1120210379)
            c = ii(c, d, a, b, k[2], 15, 718787259)
            b = ii(b, c, d, a, k[9], 21, -343485551)
            x[0] = add32(a, x[0])
            x[1] = add32(b, x[1])
            x[2] = add32(c, x[2])
            x[3] = add32(d, x[3])
        }
        function md5blk(s) {
            let md5blks = []
            for (let i = 0; i < 64; i += 4) {
                md5blks[i >> 2] =
                    s.charCodeAt(i) +
                    (s.charCodeAt(i + 1) << 8) +
                    (s.charCodeAt(i + 2) << 16) +
                    (s.charCodeAt(i + 3) << 24)
            }
            return md5blks
        }
        function md51(s) {
            let n = s.length
            let state = [1732584193, -271733879, -1732584194, 271733878]
            let i
            for (i = 64; i <= n; i += 64) {
                md5cycle(state, md5blk(s.substring(i - 64, i)))
            }
            s = s.substring(i - 64)
            let tail = new Array(16).fill(0)
            for (i = 0; i < s.length; i++) {
                tail[i >> 2] |= s.charCodeAt(i) << ((i % 4) << 3)
            }
            tail[i >> 2] |= 0x80 << ((i % 4) << 3)
            if (i > 55) {
                md5cycle(state, tail)
                for (i = 0; i < 16; i++) tail[i] = 0
            }
            tail[14] = n * 8
            md5cycle(state, tail)
            return state
        }
        function rhex(n) {
            let s = "", j
            for (j = 0; j < 4; j++) {
                s +=
                    ("0" + ((n >> (j * 8)) & 0xff).toString(16)).slice(-2)
            }
            return s
        }
        function hex(x) {
            return x.map(rhex).join("")
        }
        function add32(a, b) {
            return (a + b) & 0xffffffff
        }
        return hex(md51(unescape(encodeURIComponent(input))))
    }

    nowIso() {
        return new Date().toISOString().replace(/\.\d{3}Z$/, "+00:00")
    }

    createClientHash(time) {
        return this.md5(time + this.hashSalt)
    }

    buildAuthHeaders() {
        let time = this.nowIso()
        return this.mergeHeaders({
            "X-Client-Time": time,
            "X-Client-Hash": this.createClientHash(time),
        })
    }

    buildApiHeaders(accessToken) {
        let time = this.nowIso()
        let headers = this.mergeHeaders({
            "X-Client-Time": time,
            "X-Client-Hash": this.createClientHash(time),
        })
        if (accessToken) {
            headers["Authorization"] = `Bearer ${accessToken}`
        }
        return headers
    }

    get settingAccessToken() {
        return this.legacySetting("accessToken") || ""
    }

    get settingRefreshToken() {
        return this.legacySetting("refreshToken") || ""
    }

    bumpSession() {
        this._sessionGeneration = (this._sessionGeneration || 0) + 1
        this._refreshingPromise = null
        this._illustDetailCache = new Map()
        this._illustDetailPending = {}
        this._illustVersion = {}
        this._detailCacheGen = (this._detailCacheGen || 0) + 1
        this._userPageCache = new Map()
        this._authorNameIdCache = new Map()
        this._followLocks = {}
        this._followToggleAt = {}
        this._followingFoldersCache = null
        this._followingFoldersGen = (this._followingFoldersGen || 0) + 1
        return this._sessionGeneration
    }

    get sessionGeneration() {
        return this._sessionGeneration || 0
    }

    assertSession(session, msg) {
        // 异步返回后先同步设置，捕获「飞行中改 Token」
        this.syncTokensFromSettings()
        if (
            session !== this.sessionGeneration ||
            this.loadData("force_logged_out") === "1"
        ) {
            throw msg || "登录状态已变更，取消请求"
        }
    }

    /**
     * 统一 next_url 游标分页，带 50 条 LRU
     * firstPageFetcher: async () => api data with illusts + next_url
     */
    async paginateByCursor(cacheKey, page, firstPageFetcher) {
        this.syncTokensFromSettings()
        if (this.loadData("force_logged_out") === "1") {
            throw "Not logged in"
        }
        let session = this.sessionGeneration
        this.assertSession(session)
        if (!this._userPageCache) this._userPageCache = new Map()
        let scopedKey = cacheKey + "@" + session
        let appPage = Math.max(1, Number(page || 1))
        let cache = this._userPageCache.get(scopedKey)
        if (!cache) {
            cache = { nextByPage: {}, lastComicsPage: 0, gen: 0 }
        }
        let data
        let writeGen
        if (appPage <= 1) {
            this._pageRequestSeq = (this._pageRequestSeq || 0) + 1
            writeGen = this._pageRequestSeq
            cache = { nextByPage: {}, lastComicsPage: 0, gen: writeGen }
            this._userPageCache.set(scopedKey, cache)
            data = await firstPageFetcher()
            this.assertSession(session)
            let cur = this._userPageCache.get(scopedKey)
            if (!cur || cur.gen !== writeGen) {
                let illusts = data.illusts || []
                return {
                    comics: illusts.map(e => this.artworkToComic(e)),
                    maxPage: data.next_url && illusts.length ? 2 : 1,
                }
            }
            cache = { nextByPage: {}, lastComicsPage: 1, gen: writeGen }
            if (data.next_url) cache.nextByPage[2] = data.next_url
        } else {
            writeGen = cache.gen || 0
            let nextUrl = cache.nextByPage[appPage]
            if (!nextUrl) {
                return {
                    comics: [],
                    maxPage: Math.max(1, cache.lastComicsPage || (appPage - 1)),
                }
            }
            data = await this.apiGetByUrl(nextUrl)
            this.assertSession(session)
            let cur = this._userPageCache.get(scopedKey)
            if (!cur || cur.gen !== writeGen) {
                let illusts = data.illusts || []
                return {
                    comics: illusts.map(e => this.artworkToComic(e)),
                    maxPage: data.next_url && illusts.length ? appPage + 1 : appPage,
                }
            }
            cache = cur
            if (data.next_url) cache.nextByPage[appPage + 1] = data.next_url
            else delete cache.nextByPage[appPage + 1]
            cache.lastComicsPage = appPage
        }
        this.assertSession(session)
        this._userPageCache.delete(scopedKey)
        this._userPageCache.set(scopedKey, cache)
        while (this._userPageCache.size > 50) {
            let oldest = this._userPageCache.keys().next().value
            this._userPageCache.delete(oldest)
        }
        let illusts = data.illusts || []
        let hasNext = !!(data.next_url) && illusts.length > 0
        return {
            comics: illusts.map(e => this.artworkToComic(e)),
            maxPage: hasNext ? appPage + 1 : Math.max(1, appPage),
        }
    }

    setAuthorNameId(name, id) {
        if (!name || !id) return
        if (!this._authorNameIdCache) this._authorNameIdCache = new Map()
        this._authorNameIdCache.delete(String(name))
        this._authorNameIdCache.set(String(name), String(id))
        while (this._authorNameIdCache.size > 100) {
            let first = this._authorNameIdCache.keys().next().value
            this._authorNameIdCache.delete(first)
        }
    }

    clearLegacyCredentialHistory() {
        // 旧版本的备用 RT 无法可靠确认归属，不再用于恢复账号。
        this.saveData("last_good_refresh_token", "")
        this.saveData("discarded_setting_refresh", "")
    }

    settingFingerprint(value) {
        return "md5:" + this.md5(String(value || ""))
    }

    sameSetting(value, snapshot) {
        return snapshot === this.settingFingerprint(value) || snapshot === value
    }

    normalizeUserId(value) {
        if (typeof value === "number" && (!Number.isSafeInteger(value) || value <= 0)) return ""
        if (typeof value !== "number" && typeof value !== "string") return ""
        let uid = String(value).trim()
        return /^[1-9]\d*$/.test(uid) ? uid : ""
    }

    get settingUserId() {
        return this.legacySetting("userId") || ""
    }

    syncManualUserId(at, rt, atChanged, rtChanged) {
        let raw = this.settingUserId
        let last = this.loadData("last_setting_user_id") || ""
        let changed = this.legacySetting("userId") !== undefined && !this.sameSetting(raw, last)
        if (this.legacySetting("userId") !== undefined) this.saveData("last_setting_user_id", this.settingFingerprint(raw))
        // 只接受本次明确输入的 UID；换号时绝不复用旧设置框 UID。
        if (atChanged || rtChanged) {
            this.saveData("manual_user_id", "")
            this.saveData("manual_uid_at", "")
        }
        if (!changed) return false
        let uid = !rt && at ? this.normalizeUserId(raw) : ""
        this.saveData("manual_user_id", uid)
        this.saveData("manual_uid_at", uid ? this.settingFingerprint(at) : "")
        return true
    }

    syncTokensFromSettings() {
        let setAt = this.settingAccessToken
        let setRt = this.settingRefreshToken
        let lastAt = this.loadData("last_setting_access_token") || ""
        let lastRt = this.loadData("last_setting_refresh_token") || ""
        let hasAt = this.legacySetting("accessToken") !== undefined
        let hasRt = this.legacySetting("refreshToken") !== undefined
        let atChanged = hasAt && !this.sameSetting(setAt, lastAt)
        let rtChanged = hasRt && !this.sameSetting(setRt, lastRt)
        if (!atChanged && !rtChanged) {
            if (hasAt && lastAt !== this.settingFingerprint(setAt)) this.saveData("last_setting_access_token", this.settingFingerprint(setAt))
            if (hasRt && lastRt !== this.settingFingerprint(setRt)) this.saveData("last_setting_refresh_token", this.settingFingerprint(setRt))
            if (this.syncManualUserId(this.loadData("access_token") || "", this.loadData("refresh_token") || "", false, false)) this.bumpSession()
            return
        }

        let wasLoggedOut = this.loadData("force_logged_out") === "1"
        let curAt = this.loadData("access_token") || ""
        let nextAt = curAt
        let nextRt = this.loadData("refresh_token") || ""
        if (atChanged) {
            nextAt = setAt
            if (setAt && !rtChanged) nextRt = ""
        }
        if (rtChanged) {
            nextRt = setRt
            // 更换或清空 RT 都废弃关联的 AT；清空 RT 并同时填入新 AT 时例外。
            if (setRt || !atChanged) nextAt = ""
        }
        let accountChanged = (atChanged && !!setAt) || (rtChanged && !!setRt)
        this.clearLegacyCredentialHistory()
        if (hasAt) this.saveData("last_setting_access_token", this.settingFingerprint(setAt))
        if (hasRt) this.saveData("last_setting_refresh_token", this.settingFingerprint(setRt))
        this.saveData("access_token", nextAt)
        this.saveData("refresh_token", nextRt)
        this.syncManualUserId(nextAt, nextRt, atChanged, rtChanged)
        if (accountChanged || nextAt !== curAt || !nextAt) {
            this.saveData("token_time", "0")
            this.saveData("token_expires_in", "")
            this.saveData("user_id", "")
            this.saveData("user_name", "")
        }
        // 仅新增非空凭据可解除登出；单纯删除设置不得自动重登。
        let loggedOut = (!nextAt && !nextRt) || (!accountChanged && wasLoggedOut)
        this.saveData("force_logged_out", loggedOut ? "1" : "")
        this.bumpSession()
    }

    get accessToken() {
        // 凭据只由 syncTokensFromSettings / saveTokens / login 写入，getter 不再回退设置框
        this.syncTokensFromSettings()
        if (this.loadData("force_logged_out") === "1") return ""
        return this.loadData("access_token") || ""
    }

    get refreshToken() {
        this.syncTokensFromSettings()
        if (this.loadData("force_logged_out") === "1") return ""
        return this.loadData("refresh_token") || ""
    }

    get isLogged() {
        return !!(this.accessToken || this.refreshToken)
    }

    // 兼容：loadFollow 等处用了 isLoggedIn
    get isLoggedIn() {
        return this.isLogged
    }

    saveTokens(data, expectedSession) {
        if (expectedSession !== undefined && expectedSession !== this.sessionGeneration) {
            return
        }
        if (this.loadData("force_logged_out") === "1") {
            return
        }
        this.saveData("force_logged_out", "")
        this.saveData("access_token", data.access_token || "")
        if (data.refresh_token) this.saveData("refresh_token", data.refresh_token)
        this.saveData("manual_user_id", "")
        this.saveData("manual_uid_at", "")
        this.saveData("user_id", String(data.user?.id || ""))
        this.saveData("user_name", data.user?.name || "")
        this.saveData("token_time", String(Date.now()))
        this.saveData("token_expires_in", String(Number(data.expires_in) > 0 ? Number(data.expires_in) : 3600))
    }

    async postForm(url, headers, form, throwOnError = true) {
        let body = Object.keys(form || {})
            .map(k => `${encodeURIComponent(k)}=${encodeURIComponent(form[k])}`)
            .join("&")

        let res
        try {
            res = await Network.post(
                url,
                Object.assign({}, headers, {
                    "Content-Type": "application/x-www-form-urlencoded",
                }),
                body
            )
        } catch (_) {
            throw "网络请求失败，请稍后重试"
        }

        if (throwOnError && res.status !== 200 && res.status !== 204) {
            throw this.safeHttpError(res.status, res.body)
        }
        return res
    }

    async refreshAccessToken() {
        // getter 可能触发 sync/bump，先同步再开锁
        this.syncTokensFromSettings()
        if (this._refreshingPromise) {
            return await this._refreshingPromise
        }
        const promise = this._doRefreshAccessToken()
        this._refreshingPromise = promise
        try {
            return await promise
        } finally {
            if (this._refreshingPromise === promise) {
                this._refreshingPromise = null
            }
        }
    }

    httpErrorKind(body) {
        // 仅提取白名单错误类型；不返回任何原始响应内容。
        const allowed = ["invalid_grant", "invalid_client", "invalid_token", "access_denied", "temporarily_unavailable", "invalid_request", "unauthorized_client"]
        let raw = String(body || "")
        try {
            let json = JSON.parse(raw)
            let value = typeof json?.error === "string" ? json.error : json?.error?.code
            if (allowed.includes(value)) return value
            let message = typeof json?.error?.message === "string" ? json.error.message : ""
            return allowed.find(k => new RegExp("\\b" + k + "\\b", "i").test(message)) || ""
        } catch (_) {
            let value = raw.trim()
            return allowed.includes(value) ? value : ""
        }
    }

    safeHttpError(status, body, prefix = "Invalid Status Code") {
        let code = Number(status)
        let kind = this.httpErrorKind(body)
        return prefix + " " + (Number.isInteger(code) && code >= 100 && code <= 599 ? code : "unknown") + (kind ? ": " + kind : "")
    }

    isTokenRejectedResponse(res) {
        let status = Number(res.status)
        if (status === 401) return true
        if (status !== 400) return false
        let kind = this.httpErrorKind(res.body)
        return kind === "invalid_grant" || kind === "invalid_token"
    }

    rethrowCredentialError(e) {
        let msg = String(e || "")
        if (/\b(?:invalid_grant|invalid_token)\b/.test(msg) ||
            /^(?:Invalid Status Code|刷新 Token 失败：HTTP|登录验证失败：HTTP) 401(?:$|:)/.test(msg) ||
            msg === "Login expired" || msg.indexOf("Not logged in") === 0) {
            throw "登录已失效，请在漫画源中退出登录后重新登录"
        }
        if (["登录状态已变更", "登录已失效", "刷新 Token 失败", "请先在源设置填写", "仅 access_token", "无法获取当前用户 ID"].some(prefix => msg.indexOf(prefix) === 0)) {
            throw e
        }
    }

    async requestOAuthToken(rt) {
        if (!this.clientId || !this.clientSecret || !this.hashSalt) {
            throw "请先在源设置填写 clientId、clientSecret、hashSalt"
        }
        let res
        try {
            res = await this.postForm(this.oauthUrl, this.buildAuthHeaders(), {
                client_id: this.clientId,
                client_secret: this.clientSecret,
                grant_type: "refresh_token",
                refresh_token: rt,
                include_policy: "true",
            }, false)
        } catch (_) {
            throw "刷新 Token 失败：网络请求失败"
        }
        if (res.status !== 200) throw this.safeHttpError(res.status, res.body, "刷新 Token 失败：HTTP")
        let json
        try {
            json = JSON.parse(res.body || "{}")
        } catch (_) {
            throw "刷新 Token 失败：响应不是合法 JSON"
        }
        if (typeof json?.access_token !== "string" || !json.access_token.trim()) {
            throw "刷新 Token 失败：缺少 access_token"
        }
        return json
    }

    async _doRefreshAccessToken() {
        this.syncTokensFromSettings()
        let rt = this.refreshToken
        if (!rt) throw "Not logged in: refresh_token is empty"
        let session = this.sessionGeneration
        let json
        try {
            json = await this.requestOAuthToken(rt)
        } catch (e) {
            this.assertSession(session)
            throw e
        }
        this.assertSession(session)
        this.saveTokens(json, session)
        return json.access_token
    }

    async retryAccessToken(token, session) {
        this.assertSession(session)
        let current = this.accessToken
        // 延迟返回的 401 直接复用已更新的 AT，避免多余的 OAuth 刷新。
        if (current && current !== token) return current
        return await this.refreshAccessToken()
    }

    async manualRefreshAccessToken() {
        try {
            let token = await this.refreshAccessToken()
            if (!token) {
                UI.showMessage("刷新失败：没有拿到 access_token")
                return false
            }

            UI.showMessage("access_token 已刷新")
            return true
        } catch (e) {
            UI.showDialog(
                "刷新 access_token 失败",
                "refresh_token 刷新 access_token 失败。\n\n请检查 refresh_token 是否正确。\n\n原始错误：\n" + String(e),
                [{ text: "OK", callback: () => {} }]
            )
            return false
        }
    }

    async ensureAccessToken() {
        this.syncTokensFromSettings()
        if (this.loadData("force_logged_out") === "1") {
            throw "Not logged in"
        }
        let session = this.sessionGeneration
        let token = this.accessToken
        if (token) {
            let t = Number(this.loadData("token_time") || 0)
            let exp = Number(this.loadData("token_expires_in") || 3600)
            let ttl = Math.max(0, (exp - Math.min(120, exp / 2)) * 1000)
            if (t > 0 && Date.now() - t < ttl) {
                this.assertSession(session)
                return token
            }
            if (this.refreshToken) {
                try {
                    return await this.refreshAccessToken()
                } catch (e) {
                    this.assertSession(session)
                    // 仅传输故障时允许回退，不把 invalid_grant 等鉴权错误当网络故障。
                    if (String(e) === "刷新 Token 失败：网络请求失败" && t > 0 && Date.now() - t < exp * 1000) {
                        return token
                    }
                    throw e
                }
            }
            this.assertSession(session)
            return token
        }
        return await this.refreshAccessToken()
    }

    async apiGet(path, query) {
        let qs = ""
        if (query) {
            let arr = []
            for (let k in query) {
                if (query[k] !== undefined && query[k] !== null && query[k] !== "") {
                    arr.push(`${encodeURIComponent(k)}=${encodeURIComponent(query[k])}`)
                }
            }
            if (arr.length > 0) qs = "?" + arr.join("&")
        }

        let url = `${this.apiUrl}${path}${qs}`
        return await this.apiGetByUrl(url)
    }

    async safeNetworkGet(url, headers) {
        try { return await Network.get(url, headers) }
        catch (_) { throw "网络请求失败，请稍后重试" }
    }

    async apiGetByUrl(url) {
        this.syncTokensFromSettings()
        let u = String(url || "")
        if (
            u.indexOf("https://app-api.pixiv.net/") !== 0 &&
            u.indexOf("https://oauth.secure.pixiv.net/") !== 0
        ) {
            throw "拒绝请求非 Pixiv API 地址"
        }
        let session = this.sessionGeneration
        let token = await this.ensureAccessToken()
        this.assertSession(session)
        let res = await this.safeNetworkGet(url, this.buildApiHeaders(token))
        this.assertSession(session)

        if (this.refreshToken && this.isTokenRejectedResponse(res)) {
            this.assertSession(session)
            token = await this.retryAccessToken(token, session)
            this.assertSession(session)
            res = await this.safeNetworkGet(url, this.buildApiHeaders(token))
            this.assertSession(session)
        }

        if (res.status !== 200) {
            throw this.safeHttpError(res.status, res.body)
        }

        try {
            return JSON.parse(res.body || "{}")
        } catch (_) {
            throw "接口响应不是合法 JSON"
        }
    }

    async apiPost(path, form) {
        this.syncTokensFromSettings()
        let session = this.sessionGeneration
        let token = await this.ensureAccessToken()
        this.assertSession(session)
        let url = `${this.apiUrl}${path}`
        let res = await this.postForm(url, this.buildApiHeaders(token), form || {}, false)
        this.assertSession(session)

        if (this.refreshToken && this.isTokenRejectedResponse(res)) {
            this.assertSession(session)
            token = await this.retryAccessToken(token, session)
            this.assertSession(session)
            res = await this.postForm(url, this.buildApiHeaders(token), form || {}, false)
            this.assertSession(session)
        }
        if (res.status !== 200 && res.status !== 204) {
            throw this.safeHttpError(res.status, res.body)
        }
        if (!res.body) return {}
        try {
            return JSON.parse(res.body)
        } catch (_) {
            return {}
        }
    }

    async getSelfUserId() {
        this.syncTokensFromSettings()
        if (this.loadData("force_logged_out") === "1") {
            throw "Not logged in"
        }
        let session = this.sessionGeneration
        let uid = String(this.loadData("user_id") || "").trim()
        if (uid) {
            this.assertSession(session)
            return uid
        }
        if (!this.refreshToken) {
            let manual = this.normalizeUserId(this.loadData("manual_user_id"))
            let at = this.accessToken
            if (manual && at && this.loadData("manual_uid_at") === this.settingFingerprint(at)) {
                this.assertSession(session)
                return manual
            }
            throw "仅 access_token 时无法获取用户 ID，请填写 refresh_token 后重新登录"
        }
        await this.refreshAccessToken()
        this.assertSession(session)
        uid = String(this.loadData("user_id") || "").trim()
        if (!uid) throw "无法获取当前用户 ID，请重新配置 Token"
        return uid
    }

    normalizeImageUrl(url) {
        if (!url) return ""
        return String(url).replace(/\\/g, "")
    }

    /**
     * ugoira 静态预览（缩略图 / 官方协议失败时回退）
     */
    collectUgoiraStaticUrls(illust) {
        let urls = []
        let push = (u) => {
            u = this.normalizeImageUrl(u)
            if (u && urls.indexOf(u) < 0) urls.push(u)
        }
        push(illust.image_urls?.large)
        push(illust.image_urls?.medium)
        push(illust.meta_single_page?.original_image_url)
        push(illust.image_urls?.square_medium)
        return urls
    }

    /**
     * Pixiv App API ugoira 元数据
     * 返回 { zipUrl, frames: [{file, delay}, ...] }
     */
    async getUgoiraMeta(illustId) {
        let data = await this.apiGet("/v1/ugoira/metadata", {
            illust_id: String(illustId),
        })
        let ug = data.ugoira_metadata || data
        let zipUrls = ug.zip_urls || {}
        let zipUrl =
            this.normalizeImageUrl(zipUrls.medium) ||
            this.normalizeImageUrl(zipUrls.original) ||
            this.normalizeImageUrl(zipUrls["ugoira1920x1080"]) ||
            this.normalizeImageUrl(zipUrls["ugoira600x600"]) ||
            ""
        let frames = ug.frames || []
        if (!zipUrl) throw "无法获取 ugoira zip 地址"
        if (!frames.length) throw "ugoira 没有帧信息"
        return { zipUrl, frames }
    }

    /**
     * /v1/illust/detail 短时内存缓存，减少 loadInfo/loadEp/loadThumbnails 重复请求
     */
    async getIllustDetail(illustId) {
        this.syncTokensFromSettings()
        illustId = String(illustId || "")
        if (!this._illustDetailCache) this._illustDetailCache = new Map()
        if (!this._illustDetailPending) this._illustDetailPending = {}
        if (!this._illustVersion) this._illustVersion = {}
        let session = this.sessionGeneration
        let cacheGen = this._detailCacheGen || 0
        let ver = this._illustVersion[illustId] || 0
        let now = Date.now()
        let hit = this._illustDetailCache.get(illustId)
        if (
            hit &&
            now - hit.t < 45 * 1000 &&
            hit.ver === ver &&
            hit.cacheGen === cacheGen
        ) {
            this.assertSession(session)
            return hit.data
        }
        if (this._illustDetailPending[illustId]) {
            return await this._illustDetailPending[illustId]
        }
        let p = (async () => {
            let data = await this.apiGet("/v1/illust/detail", {
                illust_id: illustId,
            })
            // 仅同会话且作品版本未变才写缓存（收藏后会 bump 版本）
            if (
                session === this.sessionGeneration &&
                this._illustDetailCache &&
                (this._illustVersion[illustId] || 0) === ver &&
                (this._detailCacheGen || 0) === cacheGen
            ) {
                this._illustDetailCache.delete(illustId)
                this._illustDetailCache.set(illustId, {
                    t: Date.now(),
                    data: data,
                    ver: ver,
                    cacheGen: cacheGen,
                })
                while (this._illustDetailCache.size > 50) {
                    let oldest = this._illustDetailCache.keys().next().value
                    this._illustDetailCache.delete(oldest)
                }
            }
            this.assertSession(session)
            return data
        })()
        this._illustDetailPending[illustId] = p
        try {
            return await p
        } finally {
            if (this._illustDetailPending && this._illustDetailPending[illustId] === p) {
                delete this._illustDetailPending[illustId]
            }
        }
    }

    bumpIllustVersion(illustId) {
        illustId = String(illustId || "")
        if (!this._illustVersion) this._illustVersion = {}
        this._illustVersion[illustId] = (this._illustVersion[illustId] || 0) + 1
        if (this._illustDetailCache && this._illustDetailCache.delete) {
            this._illustDetailCache.delete(illustId)
        }
        if (this._illustDetailPending) {
            delete this._illustDetailPending[illustId]
        }
    }

    async searchUser(word) {
        let data = await this.apiGet("/v1/search/user", {
            word: word,
            filter: "for_android",
        })
        return data.user_previews || []
    }

    artworkToComic(item) {
        let id = String(item.id || "")
        let title = item.title || "Untitled"
        let userName = item.user?.name || ""
        let userId = String(item.user?.id || "")
        let pageCount = Number(item.page_count || 1)

        let cover =
            this.normalizeImageUrl(item.image_urls?.large) ||
            this.normalizeImageUrl(item.image_urls?.medium) ||
            this.normalizeImageUrl(item.image_urls?.square_medium)

        let sub = userName || ""
        if (pageCount > 1) {
            sub = sub ? `${sub} · ${pageCount}P` : `${pageCount}P`
        }
        return new Comic({
            id: id,
            title: title,
            subTitle: sub,
            cover: cover,
            description: userId ? `作者：${userName} / ${userId}` : `作者：${userName}`,
        })
    }

    // Pixiv 的括号表情按系列编号。仅传送本条评论中出现的表情，未知代码原样保留。
    commentEmotes(text) {
        const emotes = {}
        if (!text.includes("(")) return emotes
        const groups = [
            ["normal", "surprise", "serious", "heaven", "happy", "excited", "sing", "cry"],
            ["normal2", "shame2", "love2", "interesting2", "blush2", "fire2", "angry2", "shine2", "panic2"],
            ["normal3", "satisfaction3", "surprise3", "smile3", "shock3", "gaze3", "wink3", "happy3", "excited3", "love3"],
            ["normal4", "surprise4", "serious4", "love4", "shine4", "sweat4", "shame4", "sleep4"],
            ["heart", "teardrop", "star"],
        ]
        groups.forEach((names, group) => names.forEach((name, index) => {
            const code = "(" + name + ")"
            if (!text.includes(code)) return
            const id = (group + 1) * 100 + index + 1
            emotes[code] = "https://s.pximg.net/common/images/emoji/" + id + ".png"
        }))
        return emotes
    }

    mapPixivComment(c) {
        const text = String(c.comment || "").trim().replace(/</g, "＜")
        const emotes = this.commentEmotes(text)
        const stampUrl = c.stamp?.stamp_url || c.stamp?.url || c.stampLink || ""
        let content = text
        if (/^https?:\/\/[^\s"<>]+$/i.test(stampUrl)) {
            // 旧客户端仍可将带标记的图片作为附件显示。
            content += '<img data-emote="[贴纸]" size="48" src="' + stampUrl + '">'
        }
        if (!content) content = "[表情]"

        let time = c.date || c.commentDate || ""
        if (typeof time === "string" && time.indexOf("+") >= 0) {
            time = time.replace(/\+\d{2}:\d{2}$/, "").replace("T", " ")
        }

        return {
            userName: c.user?.name || c.userName || "anonymous",
            avatar:
                c.user?.profile_image_urls?.medium ||
                c.img ||
                "",
            content,
            emotes,
            time: time,
            id: String(c.id || ""),
            replyCount: c.has_replies || c.hasReplies ? 1 : 0,
        }
    }

    /**
     * Pixiv caption 常带 HTML（br/a/strong 等），Venera 描述区按纯文本显示，
     * 这里转成可读纯文本：换行、链接保留文字与 URL。
     */
    htmlToPlainText(html) {
        if (!html) return ""
        let s = String(html)
        // 统一换行
        s = s.replace(/<\s*br\s*\/?\s*>/gi, "\n")
        s = s.replace(/<\/\s*p\s*>/gi, "\n")
        s = s.replace(/<\s*p[^>]*>/gi, "")
        // <a href="url">text</a> → text (url) 或仅 url
        s = s.replace(/<\s*a\s+[^>]*href\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)<\s*\/\s*a\s*>/gi, (m, href, text) => {
            let t = String(text || "").replace(/<[^>]+>/g, "").trim()
            let h = String(href || "").trim()
            if (t && h && t !== h) return `${t} (${h})`
            return t || h
        })
        // 去掉其余标签
        s = s.replace(/<[^>]+>/g, "")
        // HTML 实体（& 必须最后替换，避免二次反转义）
        s = s
            .replace(/&nbsp;/gi, " ")
            .replace(/&lt;/gi, "<")
            .replace(/&gt;/gi, ">")
            .replace(/&quot;/gi, '"')
            .replace(/&#39;/gi, "'")
            .replace(/&apos;/gi, "'")
            .replace(/&#(\d+);/g, (m, code) => {
                try {
                    return String.fromCodePoint(Number(code))
                } catch (_) {
                    return m
                }
            })
            .replace(/&#x([0-9a-fA-F]+);/g, (m, code) => {
                try {
                    return String.fromCodePoint(parseInt(code, 16))
                } catch (_) {
                    return m
                }
            })
            .replace(/&amp;/gi, "&")
        // 多余空行压成最多两个换行
        s = s.replace(/\n{3,}/g, "\n\n")
        return s.trim()
    }

    // 使用 Venera 原生账号密码登录，宿主在成功返回后记录登录状态。
    // 账号栏仅供宿主表单使用；密码栏填写 RT 或 gppt JSON，不需要 Pixiv 真实密码。
    account = {
        login: async (account, pwd) => {
            if (typeof account !== "string" || !account.trim() || typeof pwd !== "string" || !pwd.trim()) {
                throw "请填写账号（可填 1），密码栏填写 refresh_token、gppt JSON 或 1"
            }
            let result = await this.loginFromInput(pwd)
            this.saveData("native_password_login_v1", "1")
            return result
        },
        logout: async () => {
            this.syncTokensFromSettings()
            this.bumpSession()
            this.saveData("force_logged_out", "1")
            this.clearLegacyCredentialHistory()
        },
        registerWebsite: null,
    }

    async loginFromInput(input) {
        this.syncTokensFromSettings()
        this.clearLegacyCredentialHistory()
        let candidate = String(input || "").trim()
        // 空输入或占位符 1：仅验证已保存的有效凭据，不读取历史备用 Token。
        if (candidate === "1") candidate = ""
        if (candidate.startsWith("{")) return await this.importTokenJson(candidate)
        let fromDialog = !!candidate
        if (fromDialog && candidate.length <= 20) {
            throw "refresh_token 不完整；如需使用已有凭据，请在密码框填写 1"
        }
        let rt = fromDialog ? candidate : String(this.loadData("refresh_token") || "")
        let at = fromDialog ? "" : String(this.loadData("access_token") || "")
        return await this.loginCandidate(rt, at, fromDialog)
    }

    async loginCandidate(rt, at, fromDialog, manualUid = "", importFingerprint = null) {
        if (!rt && !at) {
            throw "没有可用的本地凭据，请在密码框粘贴完整 refresh_token 或 gppt JSON"
        }

        if (this._loginAttempt === this.sessionGeneration) throw "登录正在进行，请稍后重试"
        let wasLoggedOut = this.loadData("force_logged_out") === "1"
        let session = this.bumpSession()
        this._loginAttempt = session
        // 验证期间阻止普通 API 使用尚未确认的会话。
        this.saveData("force_logged_out", "1")
        let assertAttempt = () => {
            this.syncTokensFromSettings()
            if (session !== this.sessionGeneration) throw "登录状态已变更，取消请求"
            if (importFingerprint !== null && importFingerprint !== this.settingFingerprint(this.legacySetting("tokenJson") || "")) throw "导入内容已变更，请重新导入"
        }
        try {
            let json = null
            if (rt) {
                json = await this.requestOAuthToken(rt)
                assertAttempt()
            } else {
                let res
                try {
                    res = await Network.get(this.apiUrl + "/v1/illust/recommended?filter=for_android", this.buildApiHeaders(at))
                } catch (_) {
                    throw "登录验证失败：网络请求失败"
                }
                assertAttempt()
                if (res.status !== 200) throw this.safeHttpError(res.status, res.body, "登录验证失败：HTTP")
                try { JSON.parse(res.body || "{}") } catch (_) { throw "登录验证失败：响应不是合法 JSON" }
            }
            assertAttempt()
            this.saveData("force_logged_out", "")
            if (json) {
                // OAuth 未返回轮换 RT 时，保留本次已验证的候选 RT。
                this.saveData("refresh_token", rt)
                this.saveTokens(json, session)
            } else if (fromDialog) {
                // AT-only JSON：仅在访问验证通过后提交；UID 为用户提供的未核验标识。
                this.saveData("access_token", at)
                this.saveData("refresh_token", "")
                this.saveData("user_id", "")
                this.saveData("user_name", "")
                this.saveData("token_time", "0")
                this.saveData("token_expires_in", "")
                this.saveData("manual_user_id", manualUid)
                this.saveData("manual_uid_at", manualUid ? this.settingFingerprint(at) : "")
            }
            return "ok"
        } catch (e) {
            // 先同步设置，旧失败不能恢复状态或覆盖新的账号。
            this.syncTokensFromSettings()
            if (session === this.sessionGeneration) {
                this.saveData("force_logged_out", fromDialog && !wasLoggedOut ? "" : "1")
                this.bumpSession()
            }
            throw e
        } finally {
            if (this._loginAttempt === session) this._loginAttempt = null
        }
    }

    async importTokenJson(input = undefined) {
        this.syncTokensFromSettings()
        let raw = input === undefined ? (this.legacySetting("tokenJson") || "") : String(input).trim()
        let data
        try { data = JSON.parse(raw) } catch (_) { throw "Token JSON 格式无效" }
        if (!data || typeof data !== "object" || Array.isArray(data)) throw "Token JSON 格式无效"
        let rt = typeof data.refresh_token === "string" ? data.refresh_token.trim() : ""
        let at = typeof data.access_token === "string" ? data.access_token.trim() : ""
        if (!rt && !at) throw "Token JSON 缺少 access_token 或 refresh_token"
        if (rt && rt.length <= 20) throw "refresh_token 不完整"
        let uid = this.normalizeUserId(data.user_id)
        if (!rt && data.user_id != null && data.user_id !== "" && !uid) throw "Token JSON 中的 user_id 无效"
        // 不信任导入的有效期、用户名和 UID；RT 模式仅使用 OAuth 结果。
        return await this.loginCandidate(rt, rt ? "" : at, true, rt ? "" : uid, input === undefined ? this.settingFingerprint(raw) : null)
    }

    clearHostLoginState() {
        // Venera-V 将登录状态和同步用输入保存在本源 data 内。只删除，不自行伪造登录成功。
        for (let key of ["account", "_veneraSyncLoginInputs", "_veneraSyncLoginNeedsValidation"]) {
            if (this.loadData(key) == null) continue
            if (typeof this.deleteData === "function") this.deleteData(key)
            else this.saveData(key, null)
        }
    }

    clearLocalCredentials() {
        this.clearHostLoginState()
        this.bumpSession()
        for (let key of ["access_token", "refresh_token", "token_time", "token_expires_in", "user_id", "user_name", "manual_user_id", "manual_uid_at"]) {
            this.saveData(key, "")
        }
        this._loginAttempt = null
        this.clearLegacyCredentialHistory()
        // 保留设置快照，避免未修改的旧设置自动重新激活。
        if (this.legacySetting("accessToken") !== undefined) this.saveData("last_setting_access_token", this.settingFingerprint(this.settingAccessToken))
        if (this.legacySetting("refreshToken") !== undefined) this.saveData("last_setting_refresh_token", this.settingFingerprint(this.settingRefreshToken))
        if (this.legacySetting("userId") !== undefined) this.saveData("last_setting_user_id", this.settingFingerprint(this.settingUserId))
        this.saveData("force_logged_out", "1")
    }

    async init() {
        this.clearLegacyCredentialHistory()
        this.syncTokensFromSettings()
        // 从单栏或更早版本迁移一次：清除旧宿主登录记录，保留当前有效凭据。
        // 之后由原生 account.login 成功返回建立新的宿主记录，不自行写入登录标记。
        if (this.loadData("native_password_login_v1") !== "1") {
            if (this.loadData("account") != null || this.loadData("_veneraSyncLoginInputs") != null || this.loadData("_veneraSyncLoginNeedsValidation") != null) {
                this.clearHostLoginState()
                this.bumpSession()
                this.saveData("force_logged_out", "1")
            }
            this.saveData("native_password_login_v1", "1")
        }
    }

    explainToken() {
        UI.showDialog("Pixiv 使用帮助",
            "首次使用：点击漫画源设置底部原生「登录」。账号栏可填 Pixiv 用户名、UID 或 1；该栏仅供宿主表单使用，实际账号由 Token 决定。密码栏粘贴完整 refresh_token 或 gppt Token JSON，不要填写 Pixiv 真实密码。已有本地凭据时，账号和密码均可填 1；若仅有 AT，可在密码栏粘贴包含 access_token、可选 user_id 的 JSON。\n\n自动获取 AT 和 UID，支持自动续期。切换账号请先退出再登录。高级客户端配置通常无需修改。请勿分享 Token 或 JSON；宿主可能保存登录输入。",
            [{text: "确定", callback: () => {}}])
    }

    showAccountStatus() {
        this.syncTokensFromSettings()
        let active = this.isLogged
        let rt = !!this.loadData("refresh_token")
        let at = !!this.loadData("access_token")
        let uid = this.normalizeUserId(this.loadData("user_id"))
        let manual = !rt && at && this.loadData("manual_uid_at") === this.settingFingerprint(this.loadData("access_token"))
            ? this.normalizeUserId(this.loadData("manual_user_id")) : ""
        UI.showDialog("账号状态", [
            "本源会话：" + (active ? "已配置（有效性以请求结果为准）" : "未登录"),
            "凭据：" + (rt ? "Refresh Token（支持自动续期）" : at ? "Access Token（不可续期）" : "无"),
            "UID：" + (uid || (manual ? manual + "（手动填写，未核验）" : "未获取")),
            "首次登录或升级后，请点击宿主原生「登录」；已有本地凭据时账号和密码均填 1。"
        ].join("\n"), [{text: "确定", callback: () => {}}])
    }

    confirmClearCredentials() {
        UI.showDialog("清除本地凭据", "将退出登录并清除本源有效 Token、UID 及宿主登录记录；未修改的旧版设置不会恢复登录。历史设置、备份中的凭据可能仍然存在。", [
            {text: "取消", callback: () => {}},
            {text: "确认清除", style: "danger", callback: () => {
                this.clearLocalCredentials()
                UI.showMessage("凭据已清除；若登录页面未更新，请返回后重新打开漫画源设置")
            }}
        ])
    }

    async openAccountManager() {
        this.syncTokensFromSettings()
        let session = this.sessionGeneration
        try {
            let choice = await UI.showSelectDialog("账号与凭据", ["查看账号状态", "刷新 Access Token", "清除本地凭据"])
            if (choice == null) return false
            this.syncTokensFromSettings()
            if (session !== this.sessionGeneration) throw "登录状态已变更，请重新操作"
            if (choice === 0) { this.showAccountStatus(); return true }
            if (choice === 1) return await this.manualRefreshAccessToken()
            if (choice === 2) { this.confirmClearCredentials(); return true }
            return false
        } catch (e) {
            UI.showDialog("账号操作失败", String(e), [{text: "确定", callback: () => {}}])
            return false
        }
    }

    async openClientConfig() {
        this.syncTokensFromSettings()
        let session = this.sessionGeneration
        try {
            let choice = await UI.showSelectDialog("高级客户端配置（通常无需修改）", ["恢复内置默认值", "自定义客户端参数"])
            if (choice == null) return false
            let profile = {}
            if (choice === 1) {
                let raw = await UI.showInputDialog("输入客户端 JSON：clientId、clientSecret、hashSalt", v => String(v || "").trim() ? null : "请输入 JSON")
                if (raw == null) return false
                let data
                try { data = JSON.parse(raw) } catch (_) { throw "客户端 JSON 格式无效" }
                if (!data || typeof data !== "object" || Array.isArray(data)) throw "客户端 JSON 格式无效"
                for (let key of ["clientId", "clientSecret", "hashSalt"]) {
                    if (typeof data[key] !== "string" || !data[key].trim()) throw "请提供完整的三个客户端参数"
                    profile[key] = data[key].trim()
                }
            } else if (choice !== 0) return false
            this.syncTokensFromSettings()
            if (session !== this.sessionGeneration) throw "登录状态已变更，请重新操作"
            this.bumpSession()
            this.saveData("client_profile_override", profile)
            UI.showMessage(choice === 0 ? "已恢复内置默认配置" : "已保存自定义客户端配置")
            return true
        } catch (e) {
            UI.showDialog("配置失败", String(e), [{text: "确定", callback: () => {}}])
            return false
        }
    }

    explore = [
        {
            title: "Pixiv 推荐",
            type: "multiPageComicList",
            load: async (page) => {
                return await this.paginateByCursor("recommended", page, async () => {
                    return await this.apiGet("/v1/illust/recommended", {
                        include_ranking_illusts: "true",
                        filter: "for_android",
                    })
                })

            }
        },
        {
            title: "Pixiv R18 日榜",
            type: "multiPageComicList",
            load: async (page) => {
                return await this.loadRanking("day_r18", page)
            }
        },
        {
            title: "Pixiv R18 周榜",
            type: "multiPageComicList",
            load: async (page) => {
                return await this.loadRanking("week_r18", page)
            }
        }
    ]

    async loadRanking(mode, page) {
        // ranking 支持任意 offset，无需全局状态机
        let appPage = Math.max(1, Number(page || 1))
        let data = await this.apiGet("/v1/illust/ranking", {
            mode: mode,
            filter: "for_android",
            offset: (appPage - 1) * 30,
        })

        let illusts = data.illusts || []
        let hasNext = !!(data.next_url) && illusts.length > 0
        return {
            comics: illusts.map(e => this.artworkToComic(e)),
            maxPage: hasNext ? appPage + 1 : Math.max(1, appPage),
        }
    }

    /**
     * 加载指定用户的全部作品（插画 + 漫画）。
     * 不传 type，接口会返回 illust / manga。
     * 分页跟随 Pixiv 返回的 next_url，避免固定 offset 漏页/重复。
     */
    async loadUserIllusts(userId, page) {
        userId = String(userId || "")
        if (!userId) {
            return { comics: [], maxPage: 0 }
        }
        return await this.paginateByCursor("user:" + userId, page, async () => {
            return await this.apiGet("/v1/user/illusts", {
                user_id: userId,
                filter: "for_android",
            })
        })
    }

    category = {
        title: "Pixiv",
        parts: [
            {
                name: "快捷搜索",
                type: "fixed",
                categories: ["插画", "漫画", "风景", "原创", "角色设计"],
                itemType: "search",
            },
            {
                name: "排行榜",
                type: "fixed",
                categories: [
                    "日榜",
                    "周榜",
                    "月榜",
                    "漫画日榜",
                    "漫画周榜",
                    "漫画月榜",
                    "R18日榜",
                    "R18周榜",
                    "R18G周榜",
                ],
                categoryParams: [
                    "day",
                    "week",
                    "month",
                    "day_manga",
                    "week_manga",
                    "month_manga",
                    "day_r18",
                    "week_r18",
                    "week_r18g",
                ],
                itemType: "category",
            }
        ],
        enableRankingPage: true,
    }

    categoryComics = {
        load: async (category, param, options, page) => {
            if (param === "author") {
                return await this.loadUserIllusts(category, page)
            }

            // 点「作者」名字：先搜用户再进作品列表
            if (param === "author_name") {
                let name = String(category || "").trim()
                if (!name) return { comics: [], maxPage: 0 }
                if (!this._authorNameIdCache) this._authorNameIdCache = new Map()
                let userId = this._authorNameIdCache.get(name) || ""

                if (!userId) {
                    let previews = []
                    try {
                        previews = await this.searchUser(name)
                    } catch (e) {
                        throw "搜索作者失败：" + String(e)
                    }
                    if (previews.length) {
                        let exact = previews.find(p => {
                            let n = String(p.user?.name || "")
                            let a = String(p.user?.account || "")
                            return n === name || a === name ||
                                n.toLowerCase() === name.toLowerCase() ||
                                a.toLowerCase() === name.toLowerCase()
                        })
                        userId = String((exact || previews[0]).user.id)
                    } else if (/^\d+$/.test(name)) {
                        userId = name
                    } else {
                        throw "未找到作者：" + name
                    }
                    this.setAuthorNameId(name, userId)
                }
                return await this.loadUserIllusts(userId, page)
            }

            // 点「关注」标签：切换关注状态
            if (param === "follow_toggle" || param === "follow_add" || param === "follow_delete") {
                let uid = String(category || "").trim()
                if (!uid || !/^\d+$/.test(uid)) {
                    throw "无效的作者 ID"
                }
                let appPage = Math.max(1, Number(page || 1))
                let mode = param === "follow_add" ? "add"
                    : param === "follow_delete" ? "delete"
                    : "toggle"
                if (appPage <= 1) {
                    if (!this._followLocks) this._followLocks = {}
                    if (!this._followToggleAt) this._followToggleAt = {}
                    this.syncTokensFromSettings()
                    let session = this.sessionGeneration
                    let now = Date.now()
                    if (mode === "toggle") {
                        if (this._followToggleAt[uid] && now - this._followToggleAt[uid] < 3000) {
                            return { comics: [], maxPage: 0 }
                        }
                    }
                    // Promise 链真正串行，等待后校验会话
                    let previous = this._followLocks[uid] || Promise.resolve()
                    let lock = previous.catch(() => {}).then(async () => {
                        this.assertSession(session)
                        if (mode === "toggle") {
                            let t = this._followToggleAt[uid] || 0
                            if (t && Date.now() - t < 3000) return
                        }
                        let detail = await this.apiGet("/v1/user/detail", {
                            user_id: uid,
                            filter: "for_android",
                        })
                        this.assertSession(session)
                        let followed = !!(detail.user?.is_followed)
                        if (mode === "add") {
                            if (!followed) {
                                this.assertSession(session)
                                await this.apiPost("/v1/user/follow/add", {
                                    user_id: uid,
                                    restrict: "public",
                                })
                            }
                            try { UI.showMessage("已关注") } catch (_) {}
                        } else if (mode === "delete") {
                            if (followed) {
                                this.assertSession(session)
                                await this.apiPost("/v1/user/follow/delete", {
                                    user_id: uid,
                                })
                            }
                            try { UI.showMessage("已取消关注") } catch (_) {}
                        } else if (followed) {
                            this.assertSession(session)
                            await this.apiPost("/v1/user/follow/delete", {
                                user_id: uid,
                            })
                            try { UI.showMessage("已取消关注") } catch (_) {}
                        } else {
                            this.assertSession(session)
                            await this.apiPost("/v1/user/follow/add", {
                                user_id: uid,
                                restrict: "public",
                            })
                            try { UI.showMessage("已关注") } catch (_) {}
                        }
                        this.assertSession(session)
                        this._detailCacheGen = (this._detailCacheGen || 0) + 1
                        this._illustDetailCache = new Map()
                        this._illustDetailPending = {}
                        this._followingFoldersGen = (this._followingFoldersGen || 0) + 1
                        this._followingFoldersCache = null
                        if (mode === "toggle") {
                            this._followToggleAt[uid] = Date.now()
                        }
                    })
                    this._followLocks[uid] = lock
                    try {
                        await lock
                    } catch (e) {
                        if (session === this.sessionGeneration && mode === "toggle" && this._followToggleAt) {
                            delete this._followToggleAt[uid]
                        }
                        throw e
                    } finally {
                        if (this._followLocks[uid] === lock) {
                            delete this._followLocks[uid]
                        }
                    }
                }
                return { comics: [], maxPage: 0 }
            }

            let rankingModes = [
                "day",
                "week",
                "month",
                "day_manga",
                "week_manga",
                "month_manga",
                "day_r18",
                "week_r18",
                "week_r18g",
            ]

            let rankKey = String(param || category || "")
            if (rankKey.indexOf("-") >= 0) rankKey = rankKey.split("-")[0]
            if (rankingModes.indexOf(rankKey) >= 0) {
                return await this.loadRanking(rankKey, page)
            }
            if (rankingModes.indexOf(category) >= 0) {
                return await this.loadRanking(category, page)
            }

            return await this.search.load(category, options, page)
        },

        ranking: {
            options: [
                "day-日榜",
                "week-周榜",
                "month-月榜",
                "day_manga-漫画日榜",
                "week_manga-漫画周榜",
                "month_manga-漫画月榜",
                "day_r18-R18日榜",
                "week_r18-R18周榜",
                "week_r18g-R18G周榜",
            ],
            load: async (option, page) => {
                return await this.loadRanking(option, page)
            }
        }
    }

    search = {
        optionList: [
            {
                options: [
                    "illust-作品搜索",
                    "user-按用户名搜索",
                ],
                label: "搜索类型",
                default: "illust",
            }
        ],
        load: async (keyword, options, page) => {
            // 选项可能是 "user" 或 "user-按用户名搜索"，统一取 - 前面一段
            let rawMode = String((options && options[0]) || "illust")
            let mode = rawMode.split("-")[0] || "illust"
            keyword = String(keyword || "").trim()

            if (mode === "user") {
                if (!keyword) {
                    return { comics: [], maxPage: 0 }
                }

                let appPage = Number(page || 0)
                let cachedKeyword = this.loadData("search_user_keyword") || ""
                let cachedUserId = this.loadData("search_user_id") || ""
                let userId = ""

                // 只有明确在翻后续页时才复用缓存的 user_id
                // 首页（page 0/1 且无 next_url）每次都重新解析，避免二次搜索失败
                let isPaging = appPage > 1
                if (isPaging && cachedKeyword === keyword && cachedUserId) {
                    userId = cachedUserId
                } else {
                    let previews = []
                    try {
                        previews = await this.searchUser(keyword)
                    } catch (e) {
                        throw "搜索作者失败：" + String(e)
                    }

                    if (previews.length) {
                        // 优先精确匹配用户名 / account，否则取第一个
                        let exact = previews.find(p => {
                            let name = String(p.user?.name || "")
                            let account = String(p.user?.account || "")
                            return name === keyword || account === keyword ||
                                name.toLowerCase() === keyword.toLowerCase() ||
                                account.toLowerCase() === keyword.toLowerCase()
                        })
                        userId = String((exact || previews[0]).user.id)
                    } else if (/^\d+$/.test(keyword)) {
                        // 搜不到人时，若输入的是纯数字，按作者 ID 直接查
                        userId = keyword
                    } else {
                        this.saveData("search_user_keyword", "")
                        this.saveData("search_user_id", "")
                        return { comics: [], maxPage: 0 }
                    }

                    this.saveData("search_user_keyword", keyword)
                    this.saveData("search_user_id", userId)
                    // 新一次搜索时清掉旧的分页状态，强制从第一页开始
                }

                return await this.loadUserIllusts(userId, appPage)
            }

            let appPage = Math.max(1, Number(page || 1))
            let data = await this.apiGet("/v1/search/illust", {
                word: keyword,
                search_target: "partial_match_for_tags",
                sort: "date_desc",
                filter: "for_android",
                offset: (appPage - 1) * 30,
            })

            let illusts = data.illusts || []
            let hasNext = !!(data.next_url) && illusts.length > 0
            return {
                comics: illusts.map(e => this.artworkToComic(e)),
                maxPage: hasNext ? appPage + 1 : Math.max(1, appPage),
            }
        }
    }

    /**
     * 关注作者列表（显示作者名，点进去看作品）
     * Pixiv: /v1/user/following
     */
    async loadFollowingUsers(page) {
        if (!this.isLoggedIn) {
            throw "请先在漫画源设置里填写 refresh_token / access_token"
        }
        let appPage = Number(page || 1)
        if (appPage <= 0) appPage = 1
        let offset = (appPage - 1) * 30
        let session = this.sessionGeneration
        let selfId = await this.getSelfUserId()
        this.assertSession(session)
        let data = await this.apiGet("/v1/user/following", {
            user_id: selfId,
            restrict: "public",
            offset: offset,
        })
        // user_previews: [{ user, illusts, novels }, ...]
        let previews = data.user_previews || []
        let comics = previews.map(p => {
            let u = p.user || {}
            let uid = String(u.id || "")
            let name = u.name || u.account || uid
            let cover =
                this.normalizeImageUrl(u.profile_image_urls?.medium) ||
                this.normalizeImageUrl(p.illusts?.[0]?.image_urls?.square_medium) ||
                this.normalizeImageUrl(p.illusts?.[0]?.image_urls?.medium) ||
                ""
            return new Comic({
                id: `u:${uid}`,
                title: name,
                subTitle: u.account ? `@${u.account}` : `ID ${uid}`,
                cover: cover,
                description: `关注的作者 · ID ${uid}`,
                tags: ["作者"],
            })
        })
        let hasNext = !!(data.next_url)
        return {
            comics: comics,
            maxPage: hasNext ? appPage + 1 : Math.max(1, appPage),
        }
    }

    /**
     * 关注作者的最新作品（备用）
     */
    async loadFollowIllusts(page) {
        if (!this.isLoggedIn) {
            throw "请先在漫画源设置里填写 refresh_token / access_token"
        }
        return await this.paginateByCursor("follow", page, async () => {
            return await this.apiGet("/v2/illust/follow", {
                restrict: "all",
                filter: "for_android",
            })
        })
    }


    /**
     * 我的收藏（public / private）
     */
    async loadBookmarkIllusts(page, restrict) {
        if (!this.isLoggedIn) {
            throw "请先在漫画源设置里填写 refresh_token / access_token"
        }
        let r = restrict === "private" ? "private" : "public"
        let session = this.sessionGeneration
        return await this.paginateByCursor("bookmark:" + r, page, async () => {
            let userId = await this.getSelfUserId()
            this.assertSession(session)
            return await this.apiGet("/v1/user/bookmarks/illust", {
                user_id: userId,
                restrict: r,
                filter: "for_android",
            })
        })
    }

    favorites = {
        // 多文件夹：每个关注作者一个夹 + 我的收藏
        // 点作者名 → 直接出该作者作品列表
        multiFolder: true,

        loadFolders: async (comicId) => {
            if (!this.isLoggedIn) {
                throw "登录已失效，请在漫画源中退出登录后重新登录"
            }
            // 详情页点收藏：只返回收藏夹，不拉关注列表（避免串行风暴）
            let folders = {
                bookmark: "我的收藏(公开)",
                bookmark_private: "我的收藏(非公开)",
            }

            if (!comicId) {
                folders = {
                    follow: "关注动态",
                    bookmark: "我的收藏(公开)",
                    bookmark_private: "我的收藏(非公开)",
                }
                try {
                    let session = this.sessionGeneration
                    let foldersGen = this._followingFoldersGen || 0
                    let cache = this._followingFoldersCache
                    if (
                        cache &&
                        cache.session === session &&
                        cache.gen === foldersGen &&
                        Date.now() - cache.t < 3 * 60 * 1000 &&
                        cache.map
                    ) {
                        Object.assign(folders, cache.map)
                    } else {
                        let selfId = await this.getSelfUserId()
                        this.assertSession(session)
                        let data = await this.apiGet("/v1/user/following", {
                            user_id: selfId,
                            restrict: "public",
                        })
                        let map = {}
                        let guard = 0
                        while (guard < 30) {
                            guard++
                            let previews = data.user_previews || []
                            for (let p of previews) {
                                let u = p.user || {}
                                let uid = String(u.id || "")
                                if (!uid) continue
                                map["author:" + uid] = u.name || u.account || uid
                            }
                            if (!data.next_url || previews.length === 0 || guard >= 30) break
                            this.assertSession(session)
                            data = await this.apiGetByUrl(data.next_url)
                        }
                        this.assertSession(session)
                        // 同账号关注变化：允许本次列表返回，但不缓存旧快照。
                        if (foldersGen === (this._followingFoldersGen || 0)) {
                            this._followingFoldersCache = {
                                session: session,
                                gen: foldersGen,
                                t: Date.now(),
                                map: map,
                            }
                        }
                        Object.assign(folders, map)
                    }
                } catch (e) {
                    // 仅 AT 且缺少 UID：保留固定夹，关注动态不依赖 UID。
                    // 实际打开个人收藏时仍由 getSelfUserId 提示需要 RT。
                    if (String(e) !== "仅 access_token 时无法获取用户 ID，请填写 refresh_token 后重新登录") {
                        this.rethrowCredentialError(e)
                    }
                }
            }

            let favorited = []
            if (comicId && !String(comicId).startsWith("u:")) {
                try {
                    let bd = await this.apiGet("/v2/illust/bookmark/detail", {
                        illust_id: String(comicId),
                    })
                    let detail = bd.bookmark_detail || bd
                    if (!detail || typeof detail.is_bookmarked !== "boolean") {
                        throw "无法确认收藏状态，请稍后重试"
                    }
                    if (detail.is_bookmarked === true) {
                        let r = String(detail.restrict || "")
                        if (r === "private") {
                            favorited.push("bookmark_private")
                        } else if (r === "public") {
                            favorited.push("bookmark")
                        } else {
                            throw "无法确认收藏隐私（公开/非公开），请稍后重试"
                        }
                    }
                } catch (e) {
                    let msg = String(e || "")
                    this.rethrowCredentialError(e)
                    if (msg.indexOf("无法确认收藏") === 0) throw e
                    throw "无法确认收藏状态，请稍后重试"
                }
            }
            return {
                folders: folders,
                favorited: favorited,
            }
        },

        addOrDelFavorite: async (comicId, folderId, isAdding) => {
            if (!this.isLoggedIn) {
                throw "登录已失效，请在漫画源中退出登录后重新登录"
            }
            if (String(comicId).startsWith("u:")) {
                throw "请打开具体作品后再收藏"
            }
            let fid = folderId == null ? "bookmark" : String(folderId)
            if (fid !== "bookmark" && fid !== "bookmark_private") {
                throw "只能收藏到「我的收藏(公开/非公开)」"
            }
            if (isAdding) {
                await this.apiPost("/v2/illust/bookmark/add", {
                    illust_id: String(comicId),
                    restrict: fid === "bookmark_private" ? "private" : "public",
                })
            } else {
                await this.apiPost("/v1/illust/bookmark/delete", {
                    illust_id: String(comicId),
                })
            }
            // 收藏状态变了，清掉详情缓存
            this.bumpIllustVersion(comicId)
            return "ok"
        },

        /**
         * folder:
         *   follow = 关注动态（作品流）
         *   bookmark / bookmark_private = 收藏
         *   其它数字 = 作者 user_id → 作品列表
         */
        loadComics: async (page, folder) => {
            let folderId = folder == null ? "follow" : String(folder)
            if (folderId === "follow") {
                return await this.loadFollowIllusts(page)
            }
            if (folderId === "bookmark") {
                return await this.loadBookmarkIllusts(page, "public")
            }
            if (folderId === "bookmark_private") {
                return await this.loadBookmarkIllusts(page, "private")
            }
            if (folderId.startsWith("author:")) {
                return await this.loadUserIllusts(folderId.slice(7), page)
            }
            // 兼容旧数字 key
            return await this.loadUserIllusts(folderId, page)
        },
    }

    comic = {
        loadInfo: async (id) => {
            let sid = String(id || "")

            // 作者页：id 形如 u:123456，章节列表 = 该作者作品
            if (sid.startsWith("u:")) {
                let uid = sid.slice(2)
                let data = await this.apiGet("/v1/user/illusts", {
                    user_id: uid,
                    filter: "for_android",
                })
                let illusts = data.illusts || []
                let userName =
                    illusts[0]?.user?.name ||
                    illusts[0]?.user?.account ||
                    uid
                let cover =
                    this.normalizeImageUrl(illusts[0]?.user?.profile_image_urls?.medium) ||
                    this.normalizeImageUrl(illusts[0]?.image_urls?.square_medium) ||
                    this.normalizeImageUrl(illusts[0]?.image_urls?.medium) ||
                    ""

                // 尽量多拉几页作品进章节列表
                let all = illusts.slice()
                let nextUrl = data.next_url || ""
                let guard = 0
                while (nextUrl && guard < 5) {
                    guard++
                    let more = await this.apiGetByUrl(nextUrl)
                    let batch = more.illusts || []
                    if (!batch.length) break
                    all = all.concat(batch)
                    nextUrl = more.next_url || ""
                }

                let eps = new Map()
                for (let ill of all) {
                    let title = ill.title || String(ill.id)
                    let pc = Number(ill.page_count || 1)
                    if (pc > 1) title = `${title} (${pc}P)`
                    eps.set(String(ill.id), title)
                }
                let chapters = new Map()
                chapters.set("作品", eps)

                let tags = new Map()
                tags.set("作者ID", [uid])
                tags.set("作品数", [String(eps.size)])

                return new ComicDetails({
                    id: sid,
                    title: userName,
                    cover: cover,
                    description: `作者主页 · 共 ${eps.size} 个作品（可点章节阅读）`,
                    tags: tags,
                    chapters: chapters,
                    pages: eps.size || 1,
                    uploader: userName,
                })
            }

            let data = await this.getIllustDetail(id)

            let illust = data.illust
            if (!illust) throw "Invalid illust data"

            let tags = new Map()
            let tagList = (illust.tags || []).map(t => t.name).filter(Boolean)
            if (tagList.length) tags.set("标签", tagList)
            if (illust.user?.name) tags.set("作者", [illust.user.name])
            if (illust.user?.id) tags.set("作者ID", [String(illust.user.id)])
            // 缓存 name→id，点「作者」时优先命中真实作者
            if (illust.user?.name && illust.user?.id) {
                this.setAuthorNameId(illust.user.name, illust.user.id)
            }
            // 关注：点标签即可关注/取关（详情页无法在「继续」下加原生按钮）
            // 格式：文案#userId，点击时解析出 ID
            if (illust.user?.id) {
                let followed = !!illust.user.is_followed
                let uid = String(illust.user.id)
                if (followed) {
                    tags.set("关注", [`已关注·点按取关#${uid}#delete`])
                } else {
                    tags.set("关注", [`未关注·点按关注#${uid}#add`])
                }
            }
            if (illust.type) tags.set("类型", [illust.type])
            if (illust.page_count) tags.set("页数", [String(illust.page_count)])

            let cover =
                this.normalizeImageUrl(illust.image_urls?.large) ||
                this.normalizeImageUrl(illust.image_urls?.medium) ||
                this.normalizeImageUrl(illust.image_urls?.square_medium)

            let pixivUrl = `https://www.pixiv.net/artworks/${illust.id}`
            let desc = this.htmlToPlainText(illust.caption || "")
            if (illust.type === "ugoira") {
                let tip =
                    "【动图 ugoira】App 内循环播放（需 Venera ≥ 2.0）。\n" +
                    "作品页：" + pixivUrl
                desc = desc ? (desc + "\n\n" + tip) : tip
            }

            return new ComicDetails({
                id: String(illust.id),
                title: illust.title || "Untitled",
                cover: cover,
                description: desc,
                tags: tags,
                pages: illust.page_count || 1,
                uploader: illust.user?.name || "",
                // 提供官网链接后，详情页右上角 ··· 会出现「在浏览器中打开」
                url: pixivUrl,
                // 仅详情页底部按钮显示喜欢数 / 评论数
                likesCount: Number(illust.total_bookmarks || 0),
                isLiked: !!illust.is_bookmarked,
                isFavorite: !!illust.is_bookmarked,
                commentCount: Number(illust.total_comments || 0),
                commentsCount: Number(illust.total_comments || 0),
            })
        },

        /**
         * 加载作品评论（有此函数后详情页才会显示评论按钮和数量）
         * 根评论：/v3/illust/comments
         * 回复：优先 /v2/illust/comment/replies，失败再试 /v1
         */
        loadComments: async (comicId, subId, page, replyTo) => {
            // 作者页本身没有评论
            if (String(comicId).startsWith("u:")) {
                return { comments: [], maxPage: 1 }
            }
            let offset = Math.max(0, (Number(page || 1) - 1) * 30)
            let pageNum = Number(page || 1)

            // 楼中楼回复
            if (replyTo) {
                let data = null
                // 两个版本接口都试一下，避免 404
                for (let path of [
                    "/v2/illust/comment/replies",
                    "/v1/illust/comment/replies",
                ]) {
                    try {
                        data = await this.apiGet(path, {
                            comment_id: replyTo,
                            offset: offset,
                        })
                        break
                    } catch (_) {}
                }
                if (!data) {
                    // 不抛致命错误，返回空列表，避免整个评论页挂掉
                    return { comments: [], maxPage: pageNum }
                }
                let list = data.comments || []
                return {
                    comments: list.map(c => this.mapPixivComment(c)),
                    maxPage: data.next_url ? pageNum + 1 : pageNum,
                }
            }

            let data = await this.apiGet("/v3/illust/comments", {
                illust_id: comicId,
                offset: offset,
            })
            let list = data.comments || []
            return {
                comments: list.map(c => this.mapPixivComment(c)),
                maxPage: data.next_url ? pageNum + 1 : pageNum,
            }
        },

        loadThumbnails: async (id, next) => {
            if (next) return { thumbnails: [], next: null }
            // 作者页没有统一缩略图列表
            if (String(id).startsWith("u:")) {
                return { thumbnails: [], next: null }
            }

            let data = await this.getIllustDetail(id)

            let illust = data.illust
            if (!illust) throw "Invalid illust data"

            // ugoira：预览用静态图（动图帧在 zip 里，阅读器无法直接播放）
            if (illust.type === "ugoira") {
                let thumbs = this.collectUgoiraStaticUrls(illust)
                return { thumbnails: thumbs, next: null }
            }

            let thumbnails = []

            if (Number(illust.page_count || 1) <= 1) {
                let one =
                    this.normalizeImageUrl(illust.image_urls?.large) ||
                    this.normalizeImageUrl(illust.image_urls?.medium)
                if (one) thumbnails.push(one)
            } else {
                let metaPages = illust.meta_pages || []
                thumbnails = metaPages.map(p =>
                    this.normalizeImageUrl(p.image_urls?.large) ||
                    this.normalizeImageUrl(p.image_urls?.medium) ||
                    this.normalizeImageUrl(p.image_urls?.square_medium)
                ).filter(Boolean)
            }

            return {
                thumbnails: thumbnails,
                next: null,
            }
        },

        loadEp: async (comicId, epId) => {
            // 作者页：章节 epId 才是真正的作品 ID
            let illustId = String(comicId).startsWith("u:") ? epId : comicId
            let data = await this.getIllustDetail(illustId)

            let illust = data.illust
            if (!illust) throw "Invalid illust data"

            // ugoira：loadEp 只返回特殊 key，真正 zip + frames 在 onImageLoad 按官方协议返回
            if (illust.type === "ugoira") {
                return { images: [`ugoira:${illustId}`] }
            }

            // 默认 large（约 1200px）更流畅；需要原图在源设置改「阅读画质」
            let quality = String(this.loadSetting("imageQuality") || "large")
            let preferOriginal = quality === "original"

            let pickPageUrl = (pageUrls, singleOriginal) => {
                if (preferOriginal) {
                    return this.normalizeImageUrl(singleOriginal) ||
                        this.normalizeImageUrl(pageUrls?.original) ||
                        this.normalizeImageUrl(pageUrls?.large) ||
                        this.normalizeImageUrl(pageUrls?.medium)
                }
                return this.normalizeImageUrl(pageUrls?.large) ||
                    this.normalizeImageUrl(pageUrls?.medium) ||
                    this.normalizeImageUrl(pageUrls?.original) ||
                    this.normalizeImageUrl(singleOriginal)
            }

            let images = []

            if (Number(illust.page_count || 1) <= 1) {
                let one = pickPageUrl(
                    illust.image_urls,
                    illust.meta_single_page?.original_image_url
                )
                if (one) images.push(one)
            } else {
                let metaPages = illust.meta_pages || []
                images = metaPages
                    .map(p => pickPageUrl(p.image_urls, p.image_urls?.original))
                    .filter(Boolean)
            }

            return {
                images: images
            }
        },

        /**
         * Venera ≥ 2.0 官方 ugoira 协议：
         * return { url: zip地址, headers, ugoira: { frames: [{file, delay}] } }
         * App 负责下载 zip、按帧延时循环播放，并可离线缓存。
         */
        onImageLoad: async (url, comicId, epId) => {
            if (String(url).startsWith("ugoira:")) {
                let illustId = String(url).slice("ugoira:".length)
                try {
                    let meta = await this.getUgoiraMeta(illustId)
                    return {
                        url: meta.zipUrl,
                        method: "GET",
                        headers: this.imageHeaders,
                        ugoira: { frames: meta.frames },
                    }
                } catch (e) {
                    // 动图元数据失败时回退静态预览
                    try {
                        let data = await this.getIllustDetail(illustId)
                        let staticUrl =
                            this.normalizeImageUrl(data.illust?.image_urls?.large) ||
                            this.normalizeImageUrl(data.illust?.image_urls?.medium)
                        if (staticUrl) {
                            return {
                                url: staticUrl,
                                method: "GET",
                                headers: this.imageHeaders,
                            }
                        }
                    } catch (_) {}
                    throw e
                }
            }
            return {
                method: "GET",
                headers: this.imageHeaders,
            }
        },

        onThumbnailLoad: (url) => {
            return {
                method: "GET",
                headers: this.imageHeaders,
            }
        },

        likeComic: async (id, isLike) => {
            if (!this.isLoggedIn) throw "登录已失效，请在漫画源中退出登录后重新登录"
            if (String(id).startsWith("u:")) throw "作者页无法收藏"
            if (isLike) {
                let priv = String(this.loadSetting("defaultBookmarkRestrict") || "public")
                await this.apiPost("/v2/illust/bookmark/add", {
                    illust_id: String(id),
                    restrict: priv === "private" ? "private" : "public",
                })
            } else {
                await this.apiPost("/v1/illust/bookmark/delete", {
                    illust_id: String(id),
                })
            }
            this.bumpIllustVersion(id)
        },

        onClickTag: (namespace, tag) => {
            if (namespace === "作者ID") {
                return {
                    action: "category",
                    keyword: tag,
                    param: "author",
                }
            }
            // 点作者名 → 按用户名找作者并列出作品
            if (namespace === "作者") {
                return {
                    action: "category",
                    keyword: tag,
                    param: "author_name",
                }
            }
            // 点「关注」：tag 为「文案#userId」
            if (namespace === "关注") {
                let raw = String(tag || "")
                let parts = raw.split("#")
                let uid = parts.length >= 2 ? parts[1] : raw
                let act = parts.length >= 3 ? parts[2] : "toggle"
                let p = "follow_toggle"
                if (act === "add") p = "follow_add"
                else if (act === "delete") p = "follow_delete"
                return {
                    action: "category",
                    keyword: uid,
                    param: p,
                }
            }

            return {
                action: "search",
                keyword: tag,
            }
        }
    }

    settings = {
        accountManager: {
            title: "账号与凭据",
            type: "callback",
            buttonText: "管理",
            callback: async () => await this.openAccountManager(),
        },
        defaultBookmarkRestrict: {
            title: "默认收藏隐私",
            type: "select",
            default: "public",
            options: [
                { value: "public", text: "公开收藏" },
                { value: "private", text: "非公开收藏" },
            ],
        },

        imageQuality: {
            title: "阅读画质",
            type: "select",
            options: [
                {
                    value: "large",
                    text: "标准(更流畅，推荐)",
                },
                {
                    value: "original",
                    text: "原图(更清晰，更卡)",
                },
            ],
            default: "large",
        },
        advancedClient: {
            title: "高级客户端配置",
            type: "callback",
            buttonText: "设置",
            callback: async () => await this.openClientConfig(),
        },
        tokenHelp: {
            title: "使用帮助",
            type: "callback",
            buttonText: "查看",
            callback: () => this.explainToken(),
        },
    }

    translation = {
        "zh_CN": {
            "账号与凭据": "账号与凭据",
            "管理": "管理",
            "高级客户端配置": "高级客户端配置",
            "设置": "设置",
            "使用帮助": "使用帮助",
            "查看": "查看",
            "Pixiv 推荐": "Pixiv 推荐",
            "Pixiv 日榜": "Pixiv 日榜",
            "Pixiv 周榜": "Pixiv 周榜",
            "Pixiv 月榜": "Pixiv 月榜",
            "Pixiv 漫画日榜": "Pixiv 漫画日榜",
            "Pixiv 漫画周榜": "Pixiv 漫画周榜",
            "Pixiv R18 日榜": "Pixiv R18 日榜",
            "Pixiv R18 周榜": "Pixiv R18 周榜",
            "Pixiv R18G 周榜": "Pixiv R18G 周榜",
            "快捷搜索": "快捷搜索",
            "排行榜": "排行榜",
            "日榜": "日榜",
            "周榜": "周榜",
            "月榜": "月榜",
            "漫画日榜": "漫画日榜",
            "漫画周榜": "漫画周榜",
            "漫画月榜": "漫画月榜",
            "R18日榜": "R18日榜",
            "R18周榜": "R18周榜",
            "R18G周榜": "R18G周榜",
            "Pixiv Token 说明": "Pixiv Token 说明",
            "打开": "打开",
            "刷新 access_token": "刷新 access_token",
            "刷新": "刷新",
            "作者ID": "作者ID",
            "搜索类型": "搜索类型",
            "作品搜索": "作品搜索",
            "按用户名搜索": "按用户名搜索",
        },
        "zh_TW": {
            "账号与凭据": "帳號與憑證",
            "管理": "管理",
            "高级客户端配置": "進階用戶端設定",
            "设置": "設定",
            "使用帮助": "使用說明",
            "查看": "查看",
            "Pixiv 推荐": "Pixiv 推薦",
            "Pixiv 日榜": "Pixiv 日榜",
            "Pixiv 周榜": "Pixiv 週榜",
            "Pixiv 月榜": "Pixiv 月榜",
            "Pixiv 漫画日榜": "Pixiv 漫畫日榜",
            "Pixiv 漫画周榜": "Pixiv 漫畫週榜",
            "Pixiv R18 日榜": "Pixiv R18 日榜",
            "Pixiv R18 周榜": "Pixiv R18 週榜",
            "Pixiv R18G 周榜": "Pixiv R18G 週榜",
            "快捷搜索": "快捷搜尋",
            "排行榜": "排行榜",
            "日榜": "日榜",
            "周榜": "週榜",
            "月榜": "月榜",
            "漫画日榜": "漫畫日榜",
            "漫画周榜": "漫畫週榜",
            "漫画月榜": "漫畫月榜",
            "R18日榜": "R18日榜",
            "R18周榜": "R18週榜",
            "R18G周榜": "R18G週榜",
            "Pixiv Token 说明": "Pixiv Token 說明",
            "打开": "打開",
            "刷新 access_token": "刷新 access_token",
            "刷新": "刷新",
            "作者ID": "作者ID",
            "搜索类型": "搜索類型",
            "作品搜索": "作品搜尋",
            "按用户名搜索": "按用戶名搜尋",
            "用户 UID（仅 AT 时选填）": "使用者 UID（僅 AT 時選填）",
            "Token JSON（gppt）": "Token JSON（gppt）",
            "导入 Token JSON": "匯入 Token JSON",
            "导入": "匯入",
            "导入失败": "匯入失敗",
            "导入成功；请手动清空 JSON 输入框并保存": "匯入成功；請手動清空 JSON 輸入框並儲存",
            "清除本地凭据": "清除本機憑證",
            "清除": "清除",
            "取消": "取消",
            "确认清除": "確認清除",
            "本地凭据已清除；请手动清空并保存 Token、UID 和 JSON 输入框": "本機憑證已清除；請手動清空並儲存 Token、UID 和 JSON 輸入框",
            "将退出登录并清除本源保存的 Token。Venera 设置输入框由宿主管理，本按钮无法清空其中的文字。清除后请手动删除 access_token、refresh_token、用户 UID 和 Token JSON 输入框中的内容并保存；未修改的旧值不会自动恢复登录。": "將登出並清除本來源儲存的 Token。Venera 設定輸入框由宿主管理，本按鈕無法清空其中的文字。清除後請手動刪除 access_token、refresh_token、使用者 UID 和 Token JSON 輸入框中的內容並儲存；未修改的舊值不會自動恢復登入。",
            "默认收藏隐私": "預設收藏隱私",
            "公开收藏": "公開收藏",
            "非公开收藏": "非公開收藏",
            "阅读画质": "閱讀畫質",
            "标准(更流畅，推荐)": "標準(更流暢，推薦)",
            "原图(更清晰，更卡)": "原圖(更清晰，較不流暢)",
        }
    }
}
