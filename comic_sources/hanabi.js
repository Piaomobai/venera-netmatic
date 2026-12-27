/**
 * 花火漫画 web.hanabimanga.com
 * 结构：Next.js SSR 页面 + 阅读接口 /api/reader/comic/{comicId}/{slug}
 * 说明：阅读接口需要完整 slug（如 chapter-1），单次最多 15 页，需分批拉取
 *      站点搜索为客户端渲染，无法直接抓取，search 降级为「榜单标题匹配」
 *      不做登录，因此 VIP 章节可能返回错误或配额限制
 */
class HanabiManga extends ComicSource {
    name = "花火漫画"
    key = "hanabi"
    version = "1.1.0"
    minAppVersion = "1.6.0"
    url = ""

    base = "https://web.hanabimanga.com"
    lang = "/zh-CN"

    headers = {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36",
        "Referer": "https://web.hanabimanga.com/",
    }

    async getHtml(url) {
        let res = await Network.get(url, this.headers)
        if (res.status !== 200) throw `HTTP ${res.status}: ${url}`
        return res.body
    }

    // 卡片：a[href="/zh-CN/comic/{id}"] > img + h3
    parseList(html) {
        let doc = new HtmlDocument(html)
        let comics = []
        let seen = {}
        for (let a of doc.querySelectorAll('a[href*="/comic/"]')) {
            let href = a.attributes["href"] || ""
            let m = href.match(/\/comic\/(\d+)$/)
            if (!m) continue
            let id = m[1]
            if (seen[id]) continue
            seen[id] = true

            let img = a.querySelector("img")
            let h3 = a.querySelector("h3")
            let title = h3 ? h3.text.trim() : (img ? (img.attributes["alt"] || "") : "")
            comics.push(new Comic({
                id: id,
                title: title,
                cover: img ? (img.attributes["src"] || "") : "",
            }))
        }
        doc.dispose()
        return comics
    }

    // ---------- 发现页 ----------

    explore = [
        {
            title: "首页推荐",
            type: "multiPartPage",
            load: async () => {
                let html = await this.getHtml(this.base + this.lang)
                return [{ title: "首页推荐", comics: this.parseList(html) }]
            },
        },
        {
            title: "热门排行",
            type: "multiPartPage",
            load: async () => {
                let html = await this.getHtml(this.base + this.lang + "/ranking/hot")
                return [{ title: "热门排行", comics: this.parseList(html) }]
            },
        },
    ]

    // ---------- 分类（榜单） ----------

    category = {
        title: "榜单",
        parts: [
            {
                name: "排行",
                type: "fixed",
                categories: [
                    { label: "热门", target: { page: "category", attributes: { category: "hot" } } },
                    { label: "新作", target: { page: "category", attributes: { category: "new" } } },
                    { label: "评分", target: { page: "category", attributes: { category: "rating" } } },
                ],
            },
        ],
    }

    categoryComics = {
        load: async (category, param, options, page) => {
            if (page > 1) return { comics: [], maxPage: 1 }
            let key = category || "hot"
            let html = await this.getHtml(`${this.base}${this.lang}/ranking/${key}`)
            return { comics: this.parseList(html), maxPage: 1 }
        },
    }

    // ---------- 搜索（降级：扫榜单做标题匹配） ----------

    search = {
        load: async (keyword, options, page) => {
            let kw = (keyword || "").trim().toLowerCase()
            if (!kw || page > 1) return { comics: [], maxPage: 1 }

            let found = []
            let seen = {}
            // 站点搜索页是纯客户端渲染，拿不到结果，只能扫榜单页再按标题过滤
            let urls = [
                `${this.base}${this.lang}/ranking/hot`,
                `${this.base}${this.lang}/ranking/new`,
                `${this.base}${this.lang}`,
            ]
            let scanned = 0
            for (let u of urls) {
                try {
                    let list = this.parseList(await this.getHtml(u))
                    for (let c of list) {
                        scanned++
                        if (seen[c.id]) continue
                        if ((c.title || "").toLowerCase().indexOf(kw) >= 0) {
                            seen[c.id] = true
                            found.push(c)
                        }
                    }
                } catch (e) {
                    // 忽略单个页面失败
                }
            }
            if (found.length === 0) {
                throw `花火漫画 的站内搜索是纯前端渲染，脚本取不到结果；只能匹配首页与榜单作品（已扫 ${scanned} 部，未找到「${keyword}」）。可到「分类」里按题材浏览。`
            }
            return { comics: found, maxPage: 1 }
        },
        enableTagsSuggestions: false,
    }

    // ---------- 详情与阅读 ----------

    comic = {
        loadInfo: async (id) => {
            let html = await this.getHtml(`${this.base}${this.lang}/comic/${id}`)
            let doc = new HtmlDocument(html)

            let titleEl = doc.querySelector("h1")
            let cover = ""
            let om = html.match(/property="og:image"\s+content="([^"]+)"/)
            if (om) cover = om[1]

            let chapters = {}
            for (let a of doc.querySelectorAll('a[href*="/chapter-"]')) {
                let href = a.attributes["href"] || ""
                let m = href.match(/\/comic\/(\d+)\/(chapter-[\w-]+)$/)
                if (!m) continue
                if (m[1] !== id) continue
                let slug = m[2]
                chapters[slug] = a.text.trim() || slug
            }

            let info = new ComicDetails({
                title: titleEl ? titleEl.text.trim() : `漫画 ${id}`,
                cover: cover,
                tags: {},
                chapters: chapters,
            })
            doc.dispose()
            return info
        },

        loadEp: async (comicId, epId) => {
            let slug = epId
            if (slug.indexOf("chapter-") !== 0) slug = "chapter-" + slug

            let images = []
            let total = 0
            let offset = 0
            for (let i = 0; i < 12; i++) {
                let url = `${this.base}/api/reader/comic/${comicId}/${slug}?from=${offset}&limit=15`
                let res = await Network.get(url, {
                    "User-Agent": this.headers["User-Agent"],
                    "Referer": `${this.base}${this.lang}/comic/${comicId}/${slug}`,
                    "Accept": "application/json",
                })
                if (res.status !== 200) {
                    if (images.length > 0) break
                    throw `章节接口返回 ${res.status}（该章可能需要会员）`
                }

                let data = JSON.parse(res.body)
                if (!data || !data.pages) break
                if (data.chapter && data.chapter.totalPages) total = data.chapter.totalPages

                for (let p of data.pages) {
                    if (p && p.url) images.push(p.url)
                }
                if (data.pages.length === 0) break
                if (total > 0 && images.length >= total) break
                offset = images.length
            }

            if (images.length === 0) throw "未解析到章节图片（可能需要会员或该话未开放）"
            return { images: images }
        },
    }
}
