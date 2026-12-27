/**
 * yymanhua http://yymanhua.com
 * 结构：服务端渲染；阅读页图片用 Dean Edwards P.A.C.K.E.R 打包成一段 eval 代码，
 * 源里实现了同样算法的解包（不能用 eval），再抽出图片 URL。
 */
class YyManHua extends ComicSource {
    name = "YY漫画"
    key = "yymanhua"
    version = "1.0.1"
    minAppVersion = "1.6.0"
    url = ""

    base = "http://yymanhua.com"

    headers = {
        "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
        "Referer": "http://yymanhua.com/",
    }

    async getHtml(url) {
        let res = await Network.get(url, this.headers)
        if (res.status !== 200) throw `HTTP ${res.status}: ${url}`
        return res.body
    }

    // 漫画详情页形如 /54yy/，章节页形如 /m9008/
    parseList(html) {
        let doc = new HtmlDocument(html)
        let comics = []
        let seen = {}
        for (let a of doc.querySelectorAll("a[href]")) {
            let href = a.attributes["href"] || ""
            let m = href.match(/^\/(\d+)yy\/$/)
            if (!m) continue
            let id = m[1]
            if (seen[id]) continue
            let img = a.querySelector("img")
            if (!img) continue
            seen[id] = true

            let title = a.attributes["title"] || img.attributes["alt"] || ""
            if (!title) {
                let p = a.parent
                if (p) {
                    let t = p.querySelector(".rank-item-title a")
                    if (t) title = t.text.trim()
                }
            }
            comics.push(new Comic({
                id: id,
                title: title.trim(),
                cover: img.attributes["data-src"] || img.attributes["src"] || "",
            }))
        }
        doc.dispose()
        return comics
    }

    // ---------- 发现页 ----------

    explore = [
        {
            title: "首页",
            type: "multiPartPage",
            load: async () => {
                let html = await this.getHtml(this.base + "/")
                return [{ title: "首页", comics: this.parseList(html) }]
            },
        },
    ]

    // ---------- 分类 ----------

    category = {
        title: "分类",
        parts: [
            {
                name: "浏览",
                type: "fixed",
                categories: [
                    { label: "首页推荐", target: { page: "category", attributes: { category: "home" } } },
                ],
            },
        ],
    }

    categoryComics = {
        load: async (category, param, options, page) => {
            if (page > 1) return { comics: [], maxPage: 1 }
            let html = await this.getHtml(this.base + "/")
            return { comics: this.parseList(html), maxPage: 1 }
        },
    }

    // ---------- 搜索 ----------

    search = {
        load: async (keyword, options, page) => {
            if (page > 1) return { comics: [], maxPage: 1 }
            let url = `${this.base}/search?title=${encodeURIComponent(keyword)}&language=1&f=2`
            let html = await this.getHtml(url)
            return { comics: this.parseList(html), maxPage: 1 }
        },
        enableTagsSuggestions: false,
    }

    // ---------- 详情与阅读 ----------

    comic = {
        loadInfo: async (id) => {
            let html = await this.getHtml(`${this.base}/${id}yy/`)
            let doc = new HtmlDocument(html)

            let titleEl = doc.querySelector(".detail-main-top-info-title")
            let coverEl = doc.querySelector(".detail-main-top-cover-img")
            let authorEl = doc.querySelector(".detail-main-top-info-author")

            let tags = {}
            if (authorEl) {
                let a = authorEl.text.trim().replace(/^作者[:：]\s*/, "")
                if (a) tags["作者"] = [a]
            }
            let classes = []
            for (let c of doc.querySelectorAll(".detail-main-top-info-class-item")) {
                let t = c.text.trim()
                if (t) classes.push(t)
            }
            if (classes.length > 0) tags["题材"] = classes

            let chapters = {}
            for (let a of doc.querySelectorAll(".detail-list-item a")) {
                let href = a.attributes["href"] || ""
                let m = href.match(/^\/m(\d+)\/$/)
                if (!m) continue
                chapters[m[1]] = a.text.trim() || m[1]
            }

            let info = new ComicDetails({
                title: titleEl ? titleEl.text.trim() : `漫画 ${id}`,
                cover: coverEl ? (coverEl.attributes["src"] || "") : "",
                tags: tags,
                chapters: chapters,
            })
            doc.dispose()
            return info
        },

        // 图床有防盗链：不带 Referer 直接 403
        onImageLoad: (url, comicId, epId) => {
            return { headers: { "Referer": this.base + "/", "User-Agent": this.headers["User-Agent"] } }
        },

        onThumbnailLoad: (url) => {
            return { headers: { "Referer": this.base + "/", "User-Agent": this.headers["User-Agent"] } }
        },

        loadEp: async (comicId, epId) => {
            let html = await this.getHtml(`${this.base}/m${epId}/`)
            return { images: this.unpackImages(html) }
        },
    }

    // ---------- P.A.C.K.E.R 解包 ----------
    // 页面里形如：eval(function(p,a,c,k,e,d){...}('...',58,58,'词表'.split('|'),0,{}))
    unpackImages(html) {
        let m = html.match(/eval\(function\(p,a,c,k,e,d\)[\s\S]*?\}\('([\s\S]*?)',(\d+),(\d+),'([\s\S]*?)'\.split\('\|'\)/)
        let out = html
        if (m) {
            let payload = m[1]
            let base = parseInt(m[2])
            let count = parseInt(m[3])
            let words = m[4].split("|")

            // packer 的进制编码：>35 的数字用 fromCharCode(c+29)
            let enc = (c) => {
                let s = c < base ? "" : enc(Math.floor(c / base))
                let r = c % base
                s += r > 35 ? String.fromCharCode(r + 29) : r.toString(36)
                return s
            }

            out = payload
            for (let i = count - 1; i >= 0; i--) {
                if (!words[i]) continue
                let token = enc(i)
                out = out.replace(new RegExp("\\b" + token + "\\b", "g"), () => words[i])
            }
        }

        let urls = out.match(/https?:\/\/[^'"\\]+/g)
        let images = []
        if (urls) {
            for (let u of urls) {
                if (u.indexOf("yymanhua.com") < 0) continue
                if (u.indexOf("/image/") < 0 && u.indexOf("_") < 0) continue
                if (images.indexOf(u) < 0) images.push(u)
            }
        }
        if (images.length === 0) throw "未解析到章节图片"
        return images
    }
}
