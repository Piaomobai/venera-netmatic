/**
 * 漫画160 m.mh160mh.com
 * 结构：qingtiancms(qTcms) 服务端渲染；阅读页图片地址在 qTcms_S_m_murl_e 里做 base64
 * 注意：
 *  - 封面/图片 CDN 有防盗链，必须带 Referer（否则 403，App 里表现为封面空白）
 *  - 站点无关键词搜索（搜索图标指向分类页），search 用「更新页标题匹配」降级实现
 */
class ManHua160 extends ComicSource {
    name = "漫画160"
    key = "mh160"
    version = "1.3.0"
    minAppVersion = "1.6.0"
    url = ""

    base = "https://m.mh160mh.com"
    // 图片 CDN：站点按章节 id 取模选主机（见官方 show.js 的 f_qTcms_Pic_curUrl_realpic）
    imgHosts = [
        "https://mhpic5er.tgmhfc.uk",
        "https://mhpic789-5.tgmhfc.uk",
        "https://mhpic7fr.tgmhfc.uk",
        "https://mhpicwt.tgmhfc.uk",
        "https://mhpicwx.tgmhfc.uk",
    ]
    legacyHost = "https://mhpic6.tgmhfc.uk"

    headers = {
        "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
        "Referer": "https://m.mh160mh.com/",
    }

    async getHtml(url) {
        let res = await Network.get(url, this.headers)
        if (res.status !== 200) throw `HTTP ${res.status}: ${url}`
        return res.body
    }

    slugOf(href) {
        let m = (href || "").match(/^\/kanmanhua\/([A-Za-z0-9_%-]+)\/$/)
        return m ? m[1] : null
    }

    // 通用：抓列表里指向详情页 /kanmanhua/{slug}/ 的卡片
    parseList(html) {
        let doc = new HtmlDocument(html)
        let comics = []
        let seen = {}

        // 更新/排行页把标题单独放在 a.title 里，先建索引
        let titles = {}
        for (let t of doc.querySelectorAll("a.title")) {
            let slug = this.slugOf(t.attributes["href"])
            if (slug) titles[slug] = t.text.trim()
        }

        for (let a of doc.querySelectorAll('a[href^="/kanmanhua/"]')) {
            let slug = this.slugOf(a.attributes["href"])
            if (!slug) continue
            if (slug.indexOf("zaixian_") === 0) continue
            if (seen[slug]) continue
            let img = a.querySelector("img")
            if (!img) continue
            let cover = img.attributes["src"] || ""
            if (cover.indexOf("arrow") >= 0) continue
            seen[slug] = true

            let title = a.attributes["title"] || img.attributes["alt"] || a.text.trim()
            if (!title && titles[slug]) title = titles[slug]
            comics.push(new Comic({
                id: slug,
                title: title.replace(/漫画$/, "").trim(),
                cover: cover,
            }))
        }
        doc.dispose()
        return comics
    }

    // 首页按 .manList 分区块，顺带取出区块「更多」对应的分类，供 viewMore 使用
    parseHome(html) {
        let doc = new HtmlDocument(html)
        let parts = []
        for (let box of doc.querySelectorAll(".manList")) {
            let t = box.querySelector(".titleBar .title")
            let more = box.querySelector(".titleBar a.other")
            let catSlug = more ? this.slugOf(more.attributes["href"]) : null

            let comics = []
            let seen = {}
            for (let li of box.querySelectorAll("ul li")) {
                let a = li.querySelector('a[href^="/kanmanhua/"]')
                if (!a) continue
                let slug = this.slugOf(a.attributes["href"])
                if (!slug || seen[slug]) continue
                let img = li.querySelector("img")
                if (!img) continue
                seen[slug] = true
                let title = a.attributes["title"] || img.attributes["alt"] || ""
                comics.push(new Comic({
                    id: slug,
                    title: title.replace(/漫画$/, "").trim(),
                    cover: img.attributes["src"] || "",
                }))
            }
            if (comics.length === 0) continue

            let part = { title: t ? t.text.trim() : "推荐", comics: comics }
            if (catSlug) {
                part.viewMore = { page: "category", attributes: { category: catSlug, param: null } }
            }
            parts.push(part)
        }
        doc.dispose()
        return parts
    }

    maxPageOf(html, slug) {
        let max = 1
        let re = new RegExp("/kanmanhua/" + slug + "/(\\d+)\\.html", "g")
        let m
        while ((m = re.exec(html)) != null) {
            let n = parseInt(m[1])
            if (n > max) max = n
        }
        return max
    }

    // ---------- 发现页 ----------

    explore = [
        {
            title: "首页推荐",
            type: "multiPartPage",
            load: async () => this.parseHome(await this.getHtml(this.base + "/")),
        },
        {
            title: "最近更新",
            type: "multiPartPage",
            load: async () => {
                let html = await this.getHtml(this.base + "/kanmanhua/zaixian_recent.html")
                return [{
                    title: "最近更新",
                    comics: this.parseList(html),
                    viewMore: { page: "category", attributes: { category: "recent", param: null } },
                }]
            },
        },
        {
            title: "排行榜",
            type: "multiPartPage",
            load: async () => {
                let html = await this.getHtml(this.base + "/kanmanhua/zaixian_hit.html")
                return [{
                    title: "排行榜",
                    comics: this.parseList(html),
                    viewMore: { page: "category", attributes: { category: "hit", param: null } },
                }]
            },
        },
    ]

    // ---------- 分类 ----------

    category = {
        title: "分类",
        parts: [
            {
                name: "状态",
                type: "fixed",
                categories: [
                    { label: "连载中", target: { page: "category", attributes: { category: "lianzai", param: null } } },
                    { label: "已完结", target: { page: "category", attributes: { category: "wanjie", param: null } } },
                ],
            },
            {
                name: "地区",
                type: "fixed",
                categories: [
                    { label: "日韩", target: { page: "category", attributes: { category: "zaixian_rhmh", param: null } } },
                    { label: "内地", target: { page: "category", attributes: { category: "zaixian_dlmh", param: null } } },
                    { label: "港台", target: { page: "category", attributes: { category: "zaixian_gtmh", param: null } } },
                    { label: "欧美", target: { page: "category", attributes: { category: "zaixian_ommh", param: null } } },
                    { label: "其他", target: { page: "category", attributes: { category: "zaixian_qita", param: null } } },
                ],
            },
            {
                name: "题材",
                type: "fixed",
                categories: [
                    { label: "热血", target: { page: "category", attributes: { category: "rexue", param: null } } },
                    { label: "少年", target: { page: "category", attributes: { category: "shaonianqu", param: null } } },
                    { label: "少女", target: { page: "category", attributes: { category: "shaonvqu", param: null } } },
                    { label: "青年", target: { page: "category", attributes: { category: "qingnian", param: null } } },
                    { label: "少儿", target: { page: "category", attributes: { category: "shaoer", param: null } } },
                ],
            },
        ],
    }

    categoryComics = {
        load: async (category, param, options, page) => {
            let slug = category || "lianzai"

            // 更新 / 排行是单页，没有分页
            if (slug === "recent" || slug === "hit") {
                if (page > 1) return { comics: [], maxPage: 1 }
                let path = slug === "hit" ? "/kanmanhua/zaixian_hit.html" : "/kanmanhua/zaixian_recent.html"
                let html = await this.getHtml(this.base + path)
                return { comics: this.parseList(html), maxPage: 1 }
            }

            let url = page <= 1
                ? `${this.base}/kanmanhua/${slug}/`
                : `${this.base}/kanmanhua/${slug}/${page}.html`
            let html = await this.getHtml(url)
            let comics = this.parseList(html)
            // 站点不输出分页控件：有结果就允许继续翻，越界页会返回 404
            return { comics: comics, maxPage: comics.length > 0 ? page + 1 : page }
        },
    }

    // ---------- 搜索（降级：扫更新页做标题匹配） ----------

    search = {
        load: async (keyword, options, page) => {
            let kw = (keyword || "").trim().toLowerCase()
            if (!kw || page > 1) return { comics: [], maxPage: 1 }

            let found = []
            // 该站没有站内搜索接口，只能扫列表页再按标题过滤
            let urls = [
                this.base + "/kanmanhua/zaixian_hit.html",
                this.base + "/kanmanhua/zaixian_recent.html",
                this.base + "/kanmanhua/html/fenlei.html",
                this.base + "/",
            ]
            let scanned = 0
            for (let u of urls) {
                try {
                    let list = this.parseList(await this.getHtml(u))
                    for (let c of list) {
                        scanned++
                        if ((c.title || "").toLowerCase().indexOf(kw) >= 0) found.push(c)
                    }
                } catch (e) {
                    // 忽略单个页面失败
                }
                if (found.length >= 20) break
            }
            if (found.length === 0) {
                throw `漫画160 没有站内搜索功能，脚本只能匹配首页/榜单作品；已扫描 ${scanned} 部，未找到「${keyword}」。可到「分类」里按题材查找，或用其他源搜同一部作品。`
            }
            return { comics: found, maxPage: 1 }
        },
        enableTagsSuggestions: false,
    }

    // ---------- 详情与阅读 ----------

    comic = {
        loadInfo: async (id) => {
            let html = await this.getHtml(`${this.base}/kanmanhua/${id}/`)
            let doc = new HtmlDocument(html)

            let titleEl = doc.querySelector(".mh-date-info-name h4 a")
            if (!titleEl) titleEl = doc.querySelector(".Introduct_Sub .txtItme.h1")
            let coverEl = doc.querySelector(".mh-date-bgpic img")
            if (!coverEl) coverEl = doc.querySelector("#Cover img")
            let descEl = doc.querySelector("#workint")
            if (!descEl) descEl = doc.querySelector(".detailContent p")

            let tags = {}
            let updateInfo = ""
            for (let p of doc.querySelectorAll(".Introduct_Sub .txtItme")) {
                let t = p.text.trim()
                if (t.startsWith("作者")) {
                    tags["作者"] = [t.replace(/^作者[:：]\s*/, "")]
                } else if (t.startsWith("标签")) {
                    let v = t.replace(/^标签[:：]\s*/, "")
                    if (v) tags["题材"] = [v]
                } else if (t.startsWith("状态")) {
                    updateInfo = t.replace(/^状态[:：]\s*/, "")
                }
            }
            if (updateInfo) tags["状态"] = [updateInfo]

            // 章节：正序
            let chapters = {}
            let links = doc.querySelectorAll('a[href^="/kanmanhua/' + id + '/"]')
            for (let a of links) {
                let href = a.attributes["href"] || ""
                let m = href.match(/\/kanmanhua\/[^/]+\/(\d+)\.html/)
                if (!m) continue
                chapters[m[1]] = a.text.trim() || m[1]
            }

            let info = new ComicDetails({
                title: titleEl ? titleEl.text.trim() : `漫画 ${id}`,
                cover: coverEl ? coverEl.attributes["src"] || "" : "",
                description: descEl ? descEl.text.trim() : "",
                tags: tags,
                chapters: chapters,
            })
            doc.dispose()
            return info
        },

        loadEp: async (comicId, epId) => {
            let html = await this.getHtml(`${this.base}/kanmanhua/${comicId}/${epId}.html`)
            return { images: this.parseImages(html) }
        },

        onImageLoad: (url, comicId, epId) => {
            return { headers: { "Referer": `${this.base}/` } }
        },

        // 封面同样有防盗链，缺 Referer 会 403（App 里表现为封面空白）
        onThumbnailLoad: (url) => {
            return { headers: { "Referer": `${this.base}/` } }
        },
    }

    // 阅读页：qTcms_S_m_murl_e 为 base64 的「路径1$qingtiandy$路径2$...」
    // 图片主机按章节 id 取模选择，路径需要逐段 URL 编码
    parseImages(html) {
        let m = html.match(/qTcms_S_m_murl_e\s*=\s*"([^"]*)"/)
        if (!m || !m[1]) throw "未找到章节图片参数"

        let decoded = Convert.decodeUtf8(Convert.decodeBase64(m[1]))
        if (decoded.indexOf("+http://") >= 0 || decoded.indexOf("+https://") >= 0) {
            throw "该章节已下架"
        }

        let pidM = html.match(/qTcms_S_p_id\s*=\s*"(\d+)"/)
        let pid = pidM ? parseInt(pidM[1]) : 0
        let host = this.legacyHost
        if (pid > 542724) {
            host = this.imgHosts[pid % this.imgHosts.length]
        }

        let parts = decoded.split("$qingtiandy$")
        let images = []
        for (let p of parts) {
            let s = (p || "").trim()
            if (!s) continue
            if (s.startsWith("http")) {
                images.push(s)
            } else if (s.startsWith("/")) {
                let encoded = s.split("/").map((seg) => encodeURIComponent(seg).replace(/\+/g, "%20")).join("/")
                images.push(host + encoded)
            } else {
                images.push(this.base + "/statics/pic/?p=" + encodeURIComponent(s))
            }
        }
        if (images.length === 0) throw "章节图片解析为空"
        return images
    }
}
