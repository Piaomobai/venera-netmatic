// Generated from src/copy_manga_next/ by node scripts/build-copy-manga.mjs. Do not edit.
class CopyManga extends ComicSource {

    name = "拷贝漫画 Next"

    key = "copy_manga_next"

    version = "1.0.0"

    minAppVersion = "1.6.0"

    url = "https://cdn.jsdelivr.net/gh/Venera-Works/venera-configs@main/copy_manga_next.js"

    // Detail-family endpoints (comic2, chapters, chapter2, roasts) consume the
    // request_id returned by the adoption marketing query3 endpoint. It is only
    // fetched for the mainland route (region=1), matching the official client.
    async resolveRequestId(ctx) {
        if (ctx.region === '0') return '';
        try {
            const userId = this.loadData('_user_id');
            let path = '/api/v2/adopr/query3/?ident=200100001&channels=2001%2C2007%2C2004%2C2010';
            if (userId) path += '&user_id=' + encodeURIComponent(userId);
            path += '&in_mainland=true&region=' + encodeURIComponent(ctx.region) + '&platform=3';
            const data = await this.request(ctx, 'marketing', path);
            const value = data.results?.request_id;
            if (typeof value === 'string' || Number.isSafeInteger(value)) return String(value);
        } catch (error) {
            if (!CopyManga.optionalFailure(error) && error.kind !== 'auth') throw error;
        }
        return '';
    }

    detailPath(ctx, id, requestId = '') {
        return '/api/v3/comic2/' + encodeURIComponent(id) +
            '?in_mainland=true&request_id=' + encodeURIComponent(requestId) + '&platform=3';
    }

    chapter2Path(ctx, id, epId, requestId = '') {
        return '/api/v3/comic/' + encodeURIComponent(id) + '/chapter2/' + encodeURIComponent(epId) +
            '?in_mainland=true&request_id=' + encodeURIComponent(requestId);
    }

    invalidateSession(ctx) {
        this._sessionVersion = (this._sessionVersion || 0) + 1;
        this._clearFavorites?.();
        if (ctx) {
            ctx.version = this._sessionVersion;
            ctx.main = this.loadData('token');
            ctx.route = this.routeStamp();
        }
    }

    routeStamp() {
        return JSON.stringify([this.apiUrl, this.copyRegion, this.temporaryDevice]);
    }

    sessionContext() {
        const device = this.deviceIdentity();
        const token = this.loadData('token');
        return {
            ...device, guard: {}, main: token, token, version: this._sessionVersion || 0,
            tapString: device.tapString || this.tapString,
            api: this.apiUrl, region: this.copyRegion, route: this.routeStamp(),
        };
    }

    checkContext(ctx) {
        if (ctx.guard.limit) throw ctx.guard.limit;
        if (ctx.guard.query?.invalidated || ctx.version !== (this._sessionVersion || 0) ||
            ctx.route !== this.routeStamp() || ctx.main !== this.loadData('token') ||
            ctx.api !== this.apiUrl || ctx.region !== this.copyRegion ||
            (!this.temporaryDevice && (ctx.device !== this.loadData('_device') ||
                ctx.deviceinfo !== this.loadData('_deviceinfo') || ctx.pseudoid !== this.loadData('_pseudoid') ||
                ctx.tapString !== this.tapString))) {
            throw CopyManga.failure('stale', '账号、设备或线路已变更，已停止本次操作');
        }
    }

    async withDeviceContext(fn) {
        let ctx;
        try {
            ctx = this.sessionContext();
            const result = await fn(ctx);
            if (!ctx.guard.confirmed) this.checkContext(ctx);
            return result;
        } catch (error) {
            if (error?.kind === 'auth' && ctx) {
                try { this.checkContext(ctx); } catch (stale) { throw stale.message; }
            }
            if (error?.kind) throw error.message;
            if (typeof error === 'string') throw error;
            throw '响应结构异常，请稍后重试';
        }
    }

    static formatDate(date) {
        return date.getFullYear() + '.' +
            String(date.getMonth() + 1).padStart(2, '0') + '.' +
            String(date.getDate()).padStart(2, '0');
    }

    static formatBodyDateTime(date) {
        const pad = (n, size = 2) => String(n).padStart(size, '0');
        return date.getFullYear() + '-' + pad(date.getMonth() + 1) + '-' + pad(date.getDate()) + ' ' +
            pad(date.getHours()) + ':' + pad(date.getMinutes()) + ':' + pad(date.getSeconds()) + '.' +
            pad(date.getMilliseconds(), 3) + 'Z';
    }

    static generateTapString() {
        const chars = '0123456789abcdef';
        let value = '';
        for (let i = 0; i < 32; i++) value += chars.charAt(randomInt(0, chars.length - 1));
        return value;
    }

    get headers() {
        return this.buildHeaders(this.sessionContext());
    }

    // Wire shape captured from the official Android 3.1.1 (85) client:
    // user-agent, source, x-auth-signature, deviceinfo, webp, dt,
    // [authorization], content-type, versioncode, platform, referer,
    // x-auth-timestamp, accept, accept-language, version, region, device,
    // pseudoid, umstring.
    buildHeaders(ctx, token = ctx.token) {
        let now = new Date(Date.now());
        let ts = Math.floor(now.getTime() / 1000).toString();
        // Recovered from the 3.1.1 snapshot (stub_c65d0):
        // X-Auth-Signature = lowercase hex HMAC-SHA256(key = utf8(tapString), message = utf8(ts)).
        // tapString is the session-stable 32-hex value that is also appended to POST bodies.
        let sig = Convert.hmacString(
            Convert.encodeUtf8(ctx.tapString),
            Convert.encodeUtf8(ts),
            "sha256"
        );

        const headers = {
            "user-agent": `COPY/${CopyManga.copyAppVersion}`,
            "source": "copyApp",
            "x-auth-signature": sig,
            "deviceinfo": ctx.deviceinfo,
            "webp": "1",
            "dt": CopyManga.formatDate(now),
        };
        if (token) headers["authorization"] = "Token " + token;
        Object.assign(headers, {
            "content-type": "application/x-www-form-urlencoded",
            "versioncode": CopyManga.copyAppVersionCode,
            "platform": "3",
            "referer": `com.copymanga.app-${CopyManga.copyAppVersion}`,
            "x-auth-timestamp": ts,
            "accept": "application/json",
            "accept-language": "",
            "version": CopyManga.copyAppVersion,
            "region": ctx.region,
            "device": ctx.device,
            "pseudoid": ctx.pseudoid,
            "umstring": "b4c89ca4104ea9a97750314d791520ac",
        });
        return headers;
    }

    // Every official POST is a urlencoded form that first carries the endpoint's
    // own fields, followed by this fixed common-parameter tail. The field order
    // and spelling (pseudoID / umString / deviceInfo / androidId / buildTime) are
    // copied from the captured /api/v3/member/collect/comic body.
    commonFormParams(ctx, token = ctx.token, now = new Date(Date.now())) {
        return {
            platform: "3",
            authorization: "Token " + (token || ""),
            version: CopyManga.copyAppVersion,
            source: "copyApp",
            region: ctx.region,
            webp: "1",
            userAgent: `COPY/${CopyManga.copyAppVersion}`,
            isGoogle: "false",
            pseudoID: ctx.pseudoid,
            dt: CopyManga.formatBodyDateTime(now),
            tapString: ctx.tapString,
            umString: "b4c89ca4104ea9a97750314d791520ac",
            buildTime: CopyManga.copyAppBuildTime,
            versionCode: CopyManga.copyAppVersionCode,
            androidId: ctx.device,
            referer: `com.copymanga.app-${CopyManga.copyAppVersion}`,
            deviceInfo: ctx.deviceinfo,
        };
    }

    static copyAppVersion = "3.1.1"

    static copyAppVersionCode = "85"

    static copyAppBuildTime = "2025.05.22"

    static maxRateLimitWaitSeconds = 60

    static clientRestrictionPatterns = [
        /更新最新\s*app/i, /破解版本/, /破解版/, /正版/, /等待\s*1\s*小[時时]/, /client restriction/i
    ]

    static failure(kind, message) {
        return Object.assign(new Error(message), { kind });
    }

    static requireShape(valid) {
        if (!valid) throw CopyManga.failure('shape', '响应结构异常，请检查接口或稍后重试');
    }

    static optionalFailure(error) {
        return ['network', 'http', 'format', 'shape', 'business'].includes(error?.kind);
    }

    static isAccessLimit(error) {
        return ['restriction', 'rate', 'unknown210'].includes(error?.kind);
    }

    static parse210Response(body, { allowWait = false } = {}) {
        let data = body;
        if (typeof body === 'string') {
            try { data = JSON.parse(body); } catch { data = null; }
        }
        // Never echo server text. It may include credentials or a host replay marker.
        const messages = [data?.message, data?.results?.detail].filter(value => typeof value === 'string');
        if (messages.some(msg => CopyManga.clientRestrictionPatterns.some(pattern => pattern.test(msg)))) {
            throw CopyManga.failure('restriction', 'Client restriction: 服务端限制了当前客户端，请停止请求');
        }
        const pattern = /\bExpected available in\s+(\d+)\s+seconds?\b/i;
        const match = messages.map(msg => msg.match(pattern)).find(Boolean);
        if (!match) throw CopyManga.failure('unknown210', 'Unknown 210 response: 请求受限，未提供明确等待时间');
        const seconds = Number(match[1]);
        if (seconds > CopyManga.maxRateLimitWaitSeconds) {
            throw CopyManga.failure('rate', `Rate limit too long (${seconds} seconds): 等待时间超过上限`);
        }
        if (!allowWait || seconds < 1) throw CopyManga.failure('rate', `Rate limit: 请求受限（${seconds} 秒）`);
        return { seconds };
    }

    static classify(res, ctx, endpoint, options) {
        const { status, body } = res;
        let data = body;
        if (typeof body === 'string') {
            try { data = JSON.parse(body); } catch { data = undefined; }
        }
        const code = data?.code;
        if (status === 210 || code === 210 || code === '210') {
            const { seconds } = CopyManga.parse210Response(data, {
                allowWait: options.chapter === true && (status === 200 || status === 210),
            });
            throw Object.assign(CopyManga.failure('rate', 'Rate limit: 读章请求受限'), { seconds });
        }
        if (status === 401 || (status === 200 && (code === 401 || code === '401'))) {
            const authenticated = endpoint === 'api' || endpoint === 'detail';
            let message = '认证失败，请检查账号或登录状态';
            if (authenticated && ctx.token) {
                message = options.replay ? 'Login expired' : '主号登录已过期，请重新登录';
            }
            throw CopyManga.failure('auth', message);
        }
        if (status !== 200) {
            const value = Number.isInteger(status) ? status : 'unknown';
            throw CopyManga.failure('http', 'Invalid status code: ' + value);
        }
        if (code !== undefined && code !== 200 && code !== '200') {
            const number = typeof code === 'number' || typeof code === 'string' ? String(code) : '';
            throw CopyManga.failure('business', '业务请求失败' + (/^\d{1,5}$/.test(number) ? '（代码 ' + number + '）' : ''));
        }
        if (endpoint === 'web') return body;
        if (data === undefined || data === 'error') {
            throw CopyManga.failure('format', '服务端返回异常内容（非 JSON 或 error）');
        }
        CopyManga.requireShape(data && typeof data === 'object' && !Array.isArray(data));
        if (data.success === false || data.error) throw CopyManga.failure('business', '业务请求失败');
        if (options.form && endpoint !== 'login') {
            CopyManga.requireShape(data.results !== false &&
                (code !== undefined || data.results === true ||
                    (data.results && typeof data.results === 'object' && !Array.isArray(data.results))));
        } else {
            CopyManga.requireShape(data.results && typeof data.results === 'object' && !Array.isArray(data.results));
        }
        if (options.page) {
            const { list, total } = data.results;
            CopyManga.requireShape(Array.isArray(list) && Number.isSafeInteger(total) && total >= 0 &&
                list.every(item => item && typeof item === 'object' && !Array.isArray(item)));
        }
        return data;
    }

    checkDestination(ctx, endpoint) {
        if (endpoint === 'marketing' || endpoint === 'discovery' || endpoint === 'login' || endpoint === 'web') return;
        const host = String(ctx.api || '').replace(/^https:\/\//i, '').toLowerCase();
        const recommended = String(this.loadData('_recommended_api_host') || '').toLowerCase();
        if (!CopyManga.isValidApiHost(host) ||
            (host !== CopyManga.defaultApiUrl.toLowerCase() && host !== recommended)) {
            throw CopyManga.failure('destination', 'API 节点未受信，已停止请求');
        }
    }

    withPlatform(path) {
        if (/[?&]platform=/.test(path)) return path;
        return path + (path.includes('?') ? '&' : '?') + 'platform=3';
    }

    encodeForm(params) {
        return Object.entries(params).map(([key, value]) =>
            encodeURIComponent(key) + '=' + encodeURIComponent(String(value)).replace(/%20/g, '+')).join('&');
    }

    async request(ctx, endpoint, path, options = {}) {
        if (endpoint !== 'detail') return this.send(ctx, endpoint, path, options);
        const queue = this._detailQueue ??= { active: 0, waiting: [] };
        if (queue.active < 2) queue.active++;
        else await new Promise(resolve => queue.waiting.push(resolve));

        const { directory } = options;
        try {
            if (directory?.error) throw directory.error;
            const data = await this.send(ctx, endpoint, path, options);
            if (directory?.error) throw directory.error;
            if (directory) options.consumePage(data.results);
            return data;
        } catch (error) {
            if (directory && !directory.error) directory.error = error;
            throw error;
        } finally {
            if (queue.waiting.length) queue.waiting.shift()();
            else queue.active--;
        }
    }

    async send(ctx, endpoint, path, options) {
        const authenticated = endpoint === 'api' || endpoint === 'detail' ||
            endpoint === 'marketing' || endpoint === 'discovery';
        const token = authenticated ? ctx.token : null;
        this.checkContext(ctx);
        const bases = {
            api: ctx.api, detail: ctx.api, marketing: 'https://marketing.aiacgn.com',
            discovery: 'https://' + CopyManga.discoveryApiUrl, login: ctx.api, web: 'https://www.copy20.com',
        };
        const base = bases[endpoint];
        CopyManga.requireShape(typeof base === 'string' && /^\/[^/\\]/.test(path));
        if (token || options.form) this.checkDestination(ctx, endpoint);
        const headers = endpoint === 'web' ? {} : this.buildHeaders(ctx, token);
        let form;
        if (options.form) {
            const merged = { ...options.form, ...this.commonFormParams(ctx, token) };
            form = this.encodeForm(merged);
        }
        const url = base + this.withPlatform(path);
        let res;
        try {
            res = form === undefined ? await Network.get(url, headers)
                : await Network.post(url, headers, form);
        } catch {
            if (form !== undefined) throw CopyManga.failure('network', '请求结果未知，请先核实操作结果');
            this.checkContext(ctx);
            throw CopyManga.failure('network', '网络请求失败');
        }

        const memberWrite = endpoint === 'api' && form !== undefined;
        if (!memberWrite) this.checkContext(ctx);
        try {
            CopyManga.requireShape(res && Number.isInteger(res.status));
            const result = CopyManga.classify(res, ctx, endpoint, options);
            if (memberWrite) ctx.guard.confirmed = true;
            return result;
        } catch (error) {
            if (memberWrite && error.kind === 'auth') this.checkContext(ctx);
            if (form !== undefined && ['http', 'format', 'shape'].includes(error.kind)) {
                throw CopyManga.failure(error.kind, error.message + '，请求结果未知，请先核实操作结果');
            }
            if (CopyManga.isAccessLimit(error) && !error.seconds) ctx.guard.limit = error;
            throw error;
        }
    }

    get imageHeaders() {
        return {
            "user-agent": "Dart/3.1 (dart:io)",
            "referer": `com.copymanga.app-${CopyManga.copyAppVersion}`,
        };
    }

    static defaultCopyRegion = "1"

    static defaultImageQuality = "1500"

    // api.copy202601.com is the list host currently returned by the official
    // network2 discovery endpoint; api.copy202602.com remains the bootstrap host.
    static defaultApiUrl = 'api.copy202601.com'

    static discoveryApiUrl = 'api.copy202602.com'

    static searchApi = "/api/v3/search/comic"

    // App-level signing token shared by the 3.1.1 build (the Kuaishou SDK
    // Ks-PkgId suffix captured from the official client). The HMAC key is
    // utf8(tapString); this is what the server recomputes for X-Auth-Signature.
    static tapString = "3af08590311032efe0660550a0563a53"

    get deviceinfo() {
        let info = this.loadData("_deviceinfo");
        if (!info) {
            info = CopyManga.generateDeviceInfo();
            this.saveData("_deviceinfo", info);
        }
        return info;
    }

    get device() {
        let dev = this.loadData("_device");
        if (!dev) {
            dev = CopyManga.generateDevice();
            this.saveData("_device", dev);
        }
        return dev;
    }

    get pseudoid() {
        let pid = this.loadData("_pseudoid");
        if (!pid) {
            pid = CopyManga.generatePseudoid();
            this.saveData("_pseudoid", pid);
        }
        return pid;
    }

    get tapString() {
        const saved = this.loadData("_tap_string");
        if (typeof saved === 'string' && /^[0-9a-f]{32}$/.test(saved)) return saved;
        return CopyManga.tapString;
    }

    static generateDeviceInfo() {
        return `${randomInt(1000000, 9999999)}V-${randomInt(1000, 9999)}`;
    }

    static generateDevice() {
        function randCharA() {
            return String.fromCharCode(65 + randomInt(0, 25));
        }
        function randDigit() {
            return String.fromCharCode(48 + randomInt(0, 9));
        }
        return (
            randCharA() + randCharA() + randDigit() + randCharA() + "." +
            randDigit() + randDigit() + randDigit() + randDigit() + randDigit() + randDigit() + "." +
            randDigit() + randDigit() + randDigit()
        );
    }

    static generatePseudoid() {
        const chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
        let pseudoid = '';
        for (let i = 0; i < 16; i++) pseudoid += chars.charAt(randomInt(0, chars.length - 1));
        return pseudoid;
    }

    clearDeviceInfo() {
        this.invalidateSession();
        this.deleteData("_deviceinfo");
        this.deleteData("_device");
        this.deleteData("_pseudoid");
        this.deleteData("_tap_string");
    }

    get temporaryDevice() {
        return this.loadSetting('auto_clear_device_info') === true;
    }

    deviceIdentity() {
        if (!this.temporaryDevice) {
            return { deviceinfo: this.deviceinfo, device: this.device, pseudoid: this.pseudoid, tapString: this.tapString };
        }
        if (['_deviceinfo', '_device', '_pseudoid'].some(key => this.loadData(key) != null)) {
            this.clearDeviceInfo();
        }
        return {
            deviceinfo: CopyManga.generateDeviceInfo(),
            device: CopyManga.generateDevice(),
            pseudoid: CopyManga.generatePseudoid(),
            tapString: CopyManga.tapString,
        };
    }

    static apiHostPattern = /^(?=.{1,253}$)(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$/

    static isValidApiHost(host) {
        return typeof host === "string" && CopyManga.apiHostPattern.test(host);
    }

    get apiHost() {
        return this._runtimeBaseUrl || CopyManga.defaultApiUrl;
    }

    get apiUrl() {
        return `https://${this.apiHost}`;
    }

    get copyRegion() {
        return this.loadSetting('region') || CopyManga.defaultCopyRegion;
    }

    get imageQuality() {
        return this.loadSetting('image_quality') || CopyManga.defaultImageQuality;
    }

    init() {
        const cachedHost = this.loadData("_recommended_api_host");
        this._runtimeBaseUrl = CopyManga.isValidApiHost(cachedHost) ? cachedHost : null;
        this.author_path_word_dict = {};
        this.refreshAppApi().catch(message => UI.showMessage(message));
    }

    account = {
        login: (username, password) => {
            this.invalidateSession();
            return this.withDeviceContext(async ctx => {
                const info = await this.loginToken(ctx, username, password);
                this.checkContext(ctx);
                this.saveData('token', info.token);
                if (info.userId) this.saveData("_user_id", info.userId);
                else this.deleteData("_user_id");
                this.invalidateSession(ctx);
                return 'ok';
            });
        },
        logout: () => {
            this.invalidateSession();
            this.deleteData('token');
            this.deleteData("_user_id");
        },
        registerWebsite: null
    }

    async loginToken(ctx, username, password) {
        const salt = randomInt(1000, 9999);
        const encoded = Convert.encodeBase64(Convert.encodeUtf8(password + '-' + salt));
        const data = await this.request(ctx, 'login', '/api/v3/login', {
            form: { username, password: encoded, salt }
        });
        const token = data.results?.token;
        CopyManga.requireShape(typeof token === 'string' && !!token.trim() && !/[\r\n]/.test(token));
        return {
            token,
            userId: typeof data.results?.user_id === 'string' ? data.results.user_id : null,
        };
    }

    async changeFavorite(ctx, comicId, isAdding) {
        if (!ctx.token) throw '未登录';
        this.checkDestination(ctx, 'api');
        // The official app writes straight from the loaded detail page. Reuse
        // the uuid learned in loadInfo and only fall back to a detail request
        // when the favorite was toggled without opening the comic first.
        let uuid = this._comicUuidCache?.[comicId];
        if (!uuid) {
            const rid = await this.resolveRequestId(ctx);
            const path = this.detailPath(ctx, comicId, rid);
            const data = await this.request(ctx, 'detail', path, { replay: true });
            uuid = data.results?.comic?.uuid;
        }
        CopyManga.requireShape(typeof uuid === 'string' && !!uuid.trim());
        this.checkContext(ctx);
        this.invalidateComic?.(ctx, comicId);
        try {
            await this.request(ctx, 'api', '/api/v3/member/collect/comic', {
                replay: true, form: { comic_id: uuid, is_collect: isAdding ? 1 : 0 },
            });
        } finally {
            try { this.invalidateComic?.(ctx, comicId); } catch {}
        }
        return 'ok';
    }

    async singleFavorites(ctx, page) {
        const ordering = this.loadSetting('favorites_ordering') || '-datetime_modifier';
        ctx.guard.ordering = ordering;
        return CopyManga.comicPage(await this.favoritePage(ctx, page, ordering));
    }

    async favoritePage(ctx, page, ordering, replay = true) {
        if (!ctx.token) throw '未登录';
        const path = '/api/v3/member/collect/comics?' + CopyManga.pageParams(page) +
            '&free_type=1&ordering=' + encodeURIComponent(ordering);
        const data = await this.request(ctx, 'api', path, { replay, page: true });
        CopyManga.requireShape(data.results.list.every(item => {
            const comic = item.comic ?? item;
            return comic.path_word && comic.name;
        }));
        return data.results;
    }

    static pageSizes = { comics: 18, comments: 10, chapters: 100 }

    static pageParams(page, kind = 'comics') {
        const size = CopyManga.pageSizes[kind];
        return `limit=${size}&offset=${(page - 1) * size}`;
    }

    static pageCount(total, kind = 'comics') {
        return Math.max(1, Math.ceil(total / CopyManga.pageSizes[kind]));
    }

    static comicCard(item, mode = 'list') {
        const comic = item?.comic ?? item;
        CopyManga.requireShape(comic?.path_word && comic.name);
        const authors = Array.isArray(comic.author) ? comic.author : [];
        const author = authors[0]?.name ?? null;
        const card = {
            id: comic.path_word, title: comic.name, subTitle: author, cover: comic.cover,
            tags: (comic.theme ?? []).map(tag => tag.name),
        };
        if (mode === 'home') return card;
        if (mode === 'category' && item.sort != null) {
            const arrow = item.rise_sort > 0 ? '▲' : item.rise_sort < 0 ? '▽' : '-';
            const byline = authors.length > 1 ? `${author} 等${authors.length}位` : author;
            card.description = `${item.sort} ${arrow}\n${byline}\n🔥${(item.popular / 10000).toFixed(1)}W`;
        } else {
            card.description = comic.datetime_updated;
        }
        return card;
    }

    static comicPage({ list, total }, mode = 'list') {
        return {
            comics: list.map(item => CopyManga.comicCard(item, mode)),
            maxPage: CopyManga.pageCount(total),
        };
    }

    /// explore pages
    explore = [
        {
            title: "拷贝漫画 Next",
            type: "singlePageWithMultiPart",
            load: () => this.withDeviceContext(async ctx => {
                const data = await this.request(ctx, 'api', '/api/v3/h5/homeIndex2');

                const parseComic = item => CopyManga.comicCard(item, 'home');
                let res = {};
                res["推荐"] = data["results"]["recComics"]["list"].map(parseComic);
                res["热门"] = data["results"]["hotComics"].map(parseComic);
                res["最新"] = data["results"]["newComics"].map(parseComic);
                res["完结"] = data["results"]["finishComics"]["list"].map(parseComic);
                res["今日排行"] = data["results"]["rankDayComics"]["list"].map(parseComic);
                res["本周排行"] = data["results"]["rankWeekComics"]["list"].map(parseComic);
                res["本月排行"] = data["results"]["rankMonthComics"]["list"].map(parseComic);

                if (Object.values(res).every(list => list.length === 0)) {
                    throw CopyManga.failure('emptyHome', '首页所有栏目均为空，请检查节点或稍后重试');
                }
                return res;
            })
        }
    ]

    static category_param_dict = {
        "全部": "",
        "愛情": "aiqing",
        "歡樂向": "huanlexiang",
        "冒險": "maoxian",
        "奇幻": "qihuan",
        "百合": "baihe",
        "校园": "xiaoyuan",
        "科幻": "kehuan",
        "東方": "dongfang",
        "耽美": "danmei",
        "生活": "shenghuo",
        "格鬥": "gedou",
        "轻小说": "qingxiaoshuo",
        "悬疑": "xuanyi",
        "其他": "qita",
        "神鬼": "shengui",
        "职场": "zhichang",
        "TL": "teenslove",
        "萌系": "mengxi",
        "治愈": "zhiyu",
        "長條": "changtiao",
        "四格": "sige",
        "节操": "jiecao",
        "舰娘": "jianniang",
        "竞技": "jingji",
        "搞笑": "gaoxiao",
        "伪娘": "weiniang",
        "热血": "rexue",
        "励志": "lizhi",
        "性转换": "xingzhuanhuan",
        "彩色": "COLOR",
        "後宮": "hougong",
        "美食": "meishi",
        "侦探": "zhentan",
        "AA": "aa",
        "音乐舞蹈": "yinyuewudao",
        "魔幻": "mohuan",
        "战争": "zhanzheng",
        "历史": "lishi",
        "异世界": "yishijie",
        "惊悚": "jingsong",
        "机战": "jizhan",
        "都市": "dushi",
        "穿越": "chuanyue",
        "恐怖": "kongbu",
        "C100": "comiket100",
        "重生": "chongsheng",
        "C99": "comiket99",
        "C101": "comiket101",
        "C97": "comiket97",
        "C96": "comiket96",
        "生存": "shengcun",
        "宅系": "zhaixi",
        "武侠": "wuxia",
        "C98": "C98",
        "C95": "comiket95",
        "FATE": "fate",
        "转生": "zhuansheng",
        "無修正": "Uncensored",
        "仙侠": "xianxia",
        "LoveLive": "loveLive"
    }

    category = {
        title: "拷贝漫画 Next",
        parts: [
            {
                name: "拷贝漫画 Next",
                type: "fixed",
                categories: ["排行"],
                categoryParams: ["ranking"],
                itemType: "category"
            },
            {
                name: "主题",
                type: "fixed",
                categories: Object.keys(CopyManga.category_param_dict),
                categoryParams: Object.values(CopyManga.category_param_dict),
                itemType: "category"
            }
        ]
    }

    categoryComics = {
        load: (category, param, options, page) => this.withDeviceContext(async ctx => {
            let category_url;
            // 分类-排行
            if (category === "排行" || param === "ranking") {
                category_url = `/api/v3/ranks?${CopyManga.pageParams(page)}&_update=true&type=1&audience_type=${options[0]}&date_type=${options[1]}`;
            } else {
                // 分类-主题
                if (category !== undefined && category !== null) {
                    param = CopyManga.category_param_dict[category] || "";
                }
                options = options.map(e => e.replace("*", "-"));
                category_url = `/api/v3/comics?${CopyManga.pageParams(page)}&ordering=${options[1]}&theme=${param}&top=${options[0]}`;
            }

            const data = await this.request(ctx, 'api', category_url, { page: true });

            return CopyManga.comicPage(data.results, 'category');
        }),
        optionList: [
            {
                options: [
                    "-全部",
                    "japan-日漫",
                    "korea-韩漫",
                    "west-美漫",
                    "finish-已完结"
                ],
                notShowWhen: null,
                showWhen: Object.keys(CopyManga.category_param_dict)
            },
            {
                options: [
                    "*datetime_updated-时间倒序",
                    "datetime_updated-时间正序",
                    "*popular-热度倒序",
                    "popular-热度正序",
                ],
                notShowWhen: null,
                showWhen: Object.keys(CopyManga.category_param_dict)
            },
            {
                options: [
                    "male-男频",
                    "female-女频"
                ],
                notShowWhen: null,
                showWhen: ["排行"]
            },
            {
                options: [
                    "day-上升最快",
                    "week-最近7天",
                    "month-最近30天",
                    "total-總榜單"
                ],
                notShowWhen: null,
                showWhen: ["排行"]
            }
        ]
    }

    search = {
        load: (keyword, options, page) => this.withDeviceContext(async ctx => {
            let author;
            if (keyword.startsWith("作者:")) {
                author = keyword.substring("作者:".length).trim();
            }
            let path;
            const params = CopyManga.pageParams(page);
            if (author && this.author_path_word_dict?.[author]) {
                path = '/api/v3/comics?' + params + '&ordering=-datetime_updated&author=' +
                    encodeURIComponent(this.author_path_word_dict[author]);
            } else {
                path = '/api/v3/search/comic?' + params +
                    '&q_type=' + encodeURIComponent(options?.[0] || '') +
                    '&q=' + encodeURIComponent(keyword);
            }
            const data = await this.request(ctx, 'api', path, { page: true });

            return CopyManga.comicPage(data.results, 'list');
        }),
        optionList: [
            {
                type: "select",
                options: [
                    "-全部",
                    "name-名称",
                    "author-作者",
                    "local-汉化组"
                ],
                label: "搜索选项"
            }
        ]
    }

    async favoriteStatus(ctx, id) {
        if (!ctx.token) return false;
        const data = await this.request(ctx, 'api', '/api/v3/comic2/' + encodeURIComponent(id) + '/query');
        return data.results.collect != null;
    }

    favorites = {
        multiFolder: false,
        addOrDelFavorite: (comicId, folderId, isAdding) =>
            this.withDeviceContext(ctx => this.changeFavorite(ctx, comicId, isAdding)),
        loadComics: page => this.withDeviceContext(ctx => this.singleFavorites(ctx, page))
    }

    static chapterGroups(groups) {
        const entries = groups && typeof groups === 'object' && !Array.isArray(groups)
            ? Object.values(groups) : [];
        if (!entries.length || entries.some(group =>
            typeof group?.path_word !== 'string' || !group.path_word.trim() || !group.name)) {
            throw 'Invalid chapter groups';
        }

        CopyManga.requireShape(new Set(entries.map(group => group.name)).size === entries.length);
        return entries;
    }

    async loadGroups(ctx, id, entries, requestId = '') {
        const directory = { error: null };
        const resultsByGroup = entries.map(() => new Map());
        let next = 0;
        const worker = async () => {
            while (!directory.error && next < entries.length) {
                const index = next++;
                const path = '/api/v3/comic/' + encodeURIComponent(id) + '/group/' +
                    encodeURIComponent(entries[index].path_word) + '/chapters?';
                const chapters = resultsByGroup[index];
                const size = CopyManga.pageSizes.chapters;
                let expected;
                let pages = 1;
                for (let page = 1; page <= pages && !directory.error; page++) {
                    const url = path + CopyManga.pageParams(page, 'chapters') +
                        '&in_mainland=true&request_id=' + encodeURIComponent(requestId);
                    const consumePage = ({ total, list }) => {
                        if (page === 1) {
                            expected = total;
                            pages = CopyManga.pageCount(total, 'chapters');
                        }
                        const offset = (page - 1) * size;
                        CopyManga.requireShape(total === expected && list.length === Math.min(size, expected - offset));
                        for (const chapter of list) {
                            CopyManga.requireShape(typeof chapter.uuid === 'string' && chapter.uuid.trim() &&
                                chapter.name && !chapters.has(chapter.uuid));
                            chapters.set(chapter.uuid, chapter.name);
                        }
                        if (page === pages) CopyManga.requireShape(chapters.size === expected);
                    };
                    await this.request(ctx, 'detail', url, { page: true, directory, consumePage });
                }
            }
        };
        await Promise.all([worker(), worker()]);
        return new Map(entries.map((group, i) => [group.name, resultsByGroup[i]]));
    }

    static qualityUrl(url, quality) {
        const suffix = url.search(/[?#]/);
        const path = suffix < 0 ? url : url.slice(0, suffix);
        if (/^[a-z][\w+.-]*:/i.test(path) && !/^https?:\/\//i.test(path)) return url;
        if (/^(?:https?:)?\/\/[^/]*$/i.test(path)) return url;
        return path.replace(/([./])[ch]\d+x\.(?:jpe?g|png|webp|gif|avif)$/i,
            (_, delimiter) => delimiter + 'c' + quality + 'x.webp') + url.slice(path.length);
    }

    chapterImages({ contents, words }) {
        CopyManga.requireShape(Array.isArray(contents) && contents.length &&
            contents.every(item => typeof item?.url === 'string' && item.url));
        const quality = this.imageQuality;
        const images = contents.map(item => CopyManga.qualityUrl(item.url, quality));
        if (words == null) return images;
        if (!Array.isArray(words) || words.length !== images.length ||
            !words.every(n => Number.isInteger(n) && n >= 0 && n < images.length) ||
            new Set(words).size !== images.length) {
            UI.showMessage('章节图片排序数据异常，已按原顺序显示');
            return images;
        }
        const sorted = images.slice();
        words.forEach((position, i) => { sorted[position] = images[i]; });
        return sorted;
    }

    comic = {
        loadInfo: (id) => this.withDeviceContext(async ctx => {
            const requestId = await this.resolveRequestId(ctx);
            const path = this.detailPath(ctx, id, requestId);
            const { results: data } = await this.request(ctx, 'detail', path);
            const comicData = data.comic;
            CopyManga.requireShape(comicData?.uuid && comicData.name && comicData.status?.display &&
                Array.isArray(comicData.author) && comicData.author.every(a => a?.name) && Array.isArray(comicData.theme));
            this._comicUuidCache = this._comicUuidCache || {};
            this._comicUuidCache[id] = comicData.uuid;
            const groups = CopyManga.chapterGroups(data.groups);
            const chapters = await this.loadGroups(ctx, id, groups, requestId);
            const isFavorite = await this.favoriteStatus(ctx, id);
            this.checkContext(ctx);

            let title = comicData.name;
            let cover = comicData.cover;
            let authors = comicData.author.map(e => e.name);
            if (!this.author_path_word_dict || Object.keys(this.author_path_word_dict).length > 100) {
                this.author_path_word_dict = {};
            }
            comicData.author.forEach(e => (this.author_path_word_dict[e.name] = e.path_word));
            let tags = comicData.theme.map(e => e?.name).filter(name => name !== undefined && name !== null);
            let updateTime = comicData.datetime_updated ? comicData.datetime_updated : "";
            let description = comicData.brief;
            let status = comicData.status.display;

            return {
                title: title,
                cover: cover,
                description: description,
                tags: {
                    "作者": authors,
                    "更新": [updateTime],
                    "标签": tags,
                    "状态": [status],
                },
                chapters: chapters,
                isFavorite,
                subId: comicData.uuid
            }
        }),
        loadEp: (comicId, epId) => this.withDeviceContext(async ctx => {
            const maxAttempts = 3;
            const requestId = await this.resolveRequestId(ctx);
            for (let attempt = 1; attempt <= maxAttempts; attempt++) {
                let data;
                try {
                    const path = this.chapter2Path(ctx, comicId, epId, requestId);
                    data = await this.request(ctx, 'detail', path, { chapter: true });
                } catch (error) {
                    if (error.kind !== 'rate' || !error.seconds) throw error;
                    if (attempt === maxAttempts) {
                        throw CopyManga.failure('rate', 'Rate limit retry exhausted after 3 attempts: 读章仍受限');
                    }
                    await new Promise(resolve => setTimeout(resolve, error.seconds * 1000));
                    continue;
                }
                return { images: this.chapterImages(data.results.chapter || {}) };
            }
        }),
        onImageLoad: (url, comicId, epId) => {
            return {
                headers: this.imageHeaders,
            };
        },
        onThumbnailLoad: (url) => {
            return {
                headers: this.imageHeaders,
            };
        },
        loadComments: (comicId, subId, page, replyTo) => this.withDeviceContext(async ctx => {
            let url = `/api/v3/comments?comic_id=${encodeURIComponent(subId)}&${CopyManga.pageParams(page, 'comments')}`;
            if (replyTo) {
                url = url + `&reply_id=${encodeURIComponent(replyTo)}&_update=true`;
            }
            const data = await this.request(ctx, 'api', url, { page: true });
            let total = data.results.total;

            return {
                comments: data.results.list.map(e => {
                    CopyManga.requireShape(typeof e.comment === 'string' && typeof e.user_name === 'string');
                    return {
                        userName: replyTo ? `${e.user_name}  👉  ${e.parent_user_name}` : e.user_name,
                        avatar: e.user_avatar,
                        content: e.comment,
                        time: e.create_at,
                        replyCount: e.count,
                        id: e.id,
                    };
                }),
                maxPage: CopyManga.pageCount(total, 'comments'),
            }
        }),
        sendComment: (comicId, subId, content, replyTo) => this.withDeviceContext(async ctx => {
            if (!ctx.token) throw '未登录';
            await this.request(ctx, 'api', '/api/v3/member/comment', {
                replay: true, form: { comic_id: subId, comment: content, reply_id: replyTo ?? '' },
            });
            return 'ok';
        }),
        loadChapterComments: (comicId, epId, page, replyTo) => this.withDeviceContext(async ctx => {
            const requestId = await this.resolveRequestId(ctx);
            let url = `/api/v3/roasts?chapter_id=${encodeURIComponent(epId)}&${CopyManga.pageParams(page, 'comments')}`;
            if (replyTo) {
                url = url + `&reply_id=${encodeURIComponent(replyTo)}&_update=true`;
            }
            url = url + `&request_id=${encodeURIComponent(requestId)}&view=chapter`;
            const data = await this.request(ctx, 'api', url, { page: true });
            let total = data.results.total;

            return {
                comments: data.results.list.map(e => {
                    CopyManga.requireShape(typeof e.comment === 'string' && typeof e.user_name === 'string');
                    return {
                        userName: e.user_name,
                        avatar: e.user_avatar,
                        content: e.comment,
                        time: e.create_at,
                        replyCount: null,
                        id: null,
                    };
                }),
                maxPage: CopyManga.pageCount(total, 'comments'),
            }
        }),
        sendChapterComment: (comicId, epId, content, replyTo) => this.withDeviceContext(async ctx => {
            if (!ctx.token) throw '未登录';
            await this.request(ctx, 'api', '/api/v3/member/roast', {
                replay: true, form: { chapter_id: epId, roast: content },
            });
            return 'ok';
        }),
        onClickTag: (namespace, tag) => {
            if (namespace === "标签") {
                return {
                    action: 'category',
                    keyword: `${tag}`,
                    param: null,
                }
            }
            if (namespace === "作者") {
                return {
                    action: 'search',
                    keyword: `${namespace}:${tag}`,
                    param: null,
                }
            }
            throw "未支持此类Tag检索"
        }
    }

    settings = {
        favorites_ordering: {
            title: "收藏排序方式",
            type: "select",
            options: [
                {
                    value: '-datetime_updated',
                    text: '更新时间'
                },
                {
                    value: '-datetime_modifier',
                    text: '收藏时间'
                },
                {
                    value: '-datetime_browse',
                    text: '阅读时间'
                }
            ],
            default: '-datetime_modifier',
        },
        region: {
            title: "CDN线路",
            type: "select",
            options: [
                {
                    value: "1",
                    text: '大陆线路'
                },
                {
                    value: "0",
                    text: '海外线路'
                },
            ],
            default: CopyManga.defaultCopyRegion,
        },
        image_quality: {
            title: "图片质量",
            type: "select",
            options: [
                {
                    value: '800',
                    text: '低 (800)'
                },
                {
                    value: '1200',
                    text: '中 (1200)'
                },
                {
                    value: '1500',
                    text: '高 (1500)'
                }
            ],
            default: CopyManga.defaultImageQuality,
        },
        clear_device_info: {
            title: "清除设备信息",
            type: "callback",
            buttonText: "清除信息",
            callback: async () => {
                this.clearDeviceInfo();
                UI.showMessage("已清除设备信息");
            }
        },
        auto_clear_device_info: {
            title: "每次操作使用临时设备信息",
            type: "switch",
            default: false
        },
    }

    async refreshAppApi() {
        const seq = (this._refreshAppApiSeq || 0) + 1;
        this._refreshAppApiSeq = seq;
        const pending = this.withDeviceContext(async ctx => {
            let data;
            try {
                data = await this.request(ctx, 'discovery', '/api/v3/system/network2?platform=3');
            } catch (error) {
                if (CopyManga.optionalFailure(error) || error.kind === 'auth') return null;
                throw error;
            }
            this.checkContext(ctx);
            const first = Array.isArray(data.results.api) ? data.results.api[0] : null;
            const host = Array.isArray(first) ? first[0] : null;
            if (seq !== this._refreshAppApiSeq || !CopyManga.isValidApiHost(host)) return null;
            if (host !== this._runtimeBaseUrl) {
                this.saveData('_recommended_api_host', host);
                this._runtimeBaseUrl = host;
                if (ctx.api !== this.apiUrl) this.invalidateSession(ctx);
            }
            return host;
        });
        try {
            return await pending;
        } catch (message) {
            if (seq !== this._refreshAppApiSeq) return null;
            throw message;
        }
    }
}
