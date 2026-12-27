/**
 * Yaimer（Utifa） bx.yaimer.com
 * 参考 keiyoushi/extensions-source 的 src/zh/utifa 实现：
 *   列表 POST /api/manga/common/list   {pageNum,pageSize,keyword,orderBy,order,theme,grade,updateStatus}
 *   详情 GET  /api/manga/common/get?id={id}
 *   章节 GET  /api/manga/common/getChapterList?chapterId={id} -> data.chapters[].url
 *   分类 GET  /api/manga/common/categoryTree
 * 图片地址 = api + 相对路径（签名约 30 分钟，过期需重新取章节）
 */
class Yaimer extends ComicSource {
    name = "Yaimer"
    key = "yaimer"
    version = "1.1.0"
    minAppVersion = "1.6.0"
    url = ""

    base = "https://bx.yaimer.com"
    api = "https://bx.yaimer.com/api"
    pageSize = 24

    headers = {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36",
        "Referer": "https://bx.yaimer.com/",
        "Accept": "application/json, text/plain, */*",
    }

    async getJson(url) {
        let res = await Network.get(url, this.headers)
        if (res.status !== 200) throw `HTTP ${res.status}: ${url}`
        let data = JSON.parse(res.body)
        if (data.code !== 1000 && data.code !== 200) throw data.message || "接口返回异常"
        return data.data
    }

    async postJson(url, body) {
        // 站点会返回「系统繁忙，请稍后再试」这类限流提示，重试即可
        let lastMsg = ""
        for (let attempt = 0; attempt < 3; attempt++) {
            let res
            try {
                res = await Network.post(url, this.headers, JSON.stringify(body))
            } catch (e) {
                lastMsg = (e && e.message) || String(e)
                if (attempt < 2) await new Promise((r) => setTimeout(r, 500 * (attempt + 1)))
                continue
            }
            if (res.status !== 200) {
                lastMsg = `HTTP ${res.status}: ${url}`
                if (res.status < 500) break
            } else {
                let data = JSON.parse(res.body)
                if (data.code === 1000 || data.code === 200) return data.data
                lastMsg = data.message || "接口返回异常"
                if (!/繁忙|稍后|频繁|限流/.test(lastMsg)) break
            }
            if (attempt < 2) await new Promise((r) => setTimeout(r, 500 * (attempt + 1)))
        }
        throw lastMsg || "接口返回异常"
    }

    toComic(r) {
        return new Comic({
            id: String(r.id),
            title: r.title || "",
            subTitle: r.author || "",
            cover: r.cover ? (r.cover.startsWith("http") ? r.cover : this.api + r.cover) : "",
        })
    }

    // 列表：热门 / 更新 / 搜索 共用
    async list(page, opts) {
        let body = {
            pageNum: page,
            pageSize: this.pageSize,
            orderBy: opts.orderBy || "views",
            order: "desc",
        }
        if (opts.keyword) body.keyword = opts.keyword
        if (opts.theme && opts.theme !== "all") body.theme = opts.theme
        if (opts.updateStatus && opts.updateStatus !== "all") body.updateStatus = opts.updateStatus
        if (opts.grade && opts.grade !== "all") body.grade = opts.grade

        let data = await this.postJson(this.api + "/manga/common/list", body)
        let records = (data && data.records) || []
        return {
            comics: records.map((r) => this.toComic(r)),
            maxPage: data && data.pages ? data.pages : page,
        }
    }

    // ---------- 发现页 ----------

    explore = [
        {
            title: "热门",
            type: "multiPartPage",
            load: async () => {
                let r = await this.list(1, { orderBy: "views" })
                return [{ title: "热门", comics: r.comics }]
            },
        },
        {
            title: "最近更新",
            type: "multiPartPage",
            load: async () => {
                let r = await this.list(1, { orderBy: "updateTime" })
                return [{ title: "最近更新", comics: r.comics }]
            },
        },
        {
            title: "最多收藏",
            type: "multiPartPage",
            load: async () => {
                let r = await this.list(1, { orderBy: "likes" })
                return [{ title: "最多收藏", comics: r.comics }]
            },
        },
    ]

    // ---------- 分类 ----------

    category = {
        title: "分类",
        parts: [
            {
                name: "题材",
                type: "fixed",
                categories: [
                    { label: "全部", target: { page: "category", attributes: { category: "all" } } },
                    { label: "热血", target: { page: "category", attributes: { category: "hot_blooded" } } },
                    { label: "恋爱", target: { page: "category", attributes: { category: "romance" } } },
                    { label: "校园", target: { page: "category", attributes: { category: "school" } } },
                    { label: "冒险", target: { page: "category", attributes: { category: "adventure" } } },
                    { label: "科幻", target: { page: "category", attributes: { category: "sci-fi" } } },
                    { label: "生活", target: { page: "category", attributes: { category: "slice_of_life" } } },
                    { label: "悬疑", target: { page: "category", attributes: { category: "mystery" } } },
                    { label: "运动", target: { page: "category", attributes: { category: "sports" } } },
                    { label: "奇幻", target: { page: "category", attributes: { category: "fantasy" } } },
                    { label: "喜剧", target: { page: "category", attributes: { category: "comedy" } } },
                ],
            },
            {
                name: "进度",
                type: "fixed",
                categories: [
                    { label: "连载中", target: { page: "category", attributes: { category: "all", param: "0" } } },
                    { label: "已完结", target: { page: "category", attributes: { category: "all", param: "1" } } },
                ],
            },
        ],
    }

    categoryComics = {
        load: async (category, param, options, page) => {
            return this.list(page, {
                theme: category || "all",
                updateStatus: param || "all",
                orderBy: "views",
            })
        },
    }

    // ---------- 搜索 ----------

    search = {
        load: async (keyword, options, page) => {
            return this.list(page, { keyword: keyword, orderBy: "views" })
        },
        enableTagsSuggestions: false,
    }

    // ---------- 详情与阅读 ----------

    comic = {
        loadInfo: async (id) => {
            let d = await this.getJson(`${this.api}/manga/common/get?id=${id}`)
            let tags = {}
            if (d.author) tags["作者"] = [d.author]
            if (d.genres && d.genres.length > 0) tags["题材"] = d.genres

            // 接口返回倒序，反转成正序
            let arr = d.chapters || []
            let chapters = {}
            for (let i = arr.length - 1; i >= 0; i--) {
                chapters[String(arr[i].id)] = arr[i].title || String(arr[i].id)
            }

            let cover = d.cover || ""
            if (cover && !cover.startsWith("http")) cover = this.api + cover

            return new ComicDetails({
                title: d.title || `漫画 ${id}`,
                cover: cover,
                description: d.description || "",
                tags: tags,
                chapters: chapters,
            })
        },

        loadEp: async (comicId, epId) => {
            let d = await this.getJson(`${this.api}/manga/common/getChapterList?chapterId=${epId}`)
            let files = (d && d.chapters) || []
            let images = []
            for (let f of files) {
                if (!f || !f.url) continue
                images.push(f.url.startsWith("http") ? f.url : this.api + f.url)
            }
            if (images.length === 0) throw "未解析到章节图片"
            return { images: images }
        },

        onImageLoad: (url, comicId, epId) => {
            return { headers: { "Referer": "https://bx.yaimer.com/" } }
        },

        onThumbnailLoad: (url) => {
            return { headers: { "Referer": "https://bx.yaimer.com/" } }
        },
    }
}
