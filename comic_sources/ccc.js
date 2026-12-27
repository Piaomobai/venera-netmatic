/** @type {import('./_venera_.js')} */
// The new site supports guest sessions for explicitly free chapters.
// Account, purchase and restricted reading stay on the official site.
class CCC extends ComicSource {
    name = "CCC追漫台"
    key = "ccc"
    version = "1.1.1"
    minAppVersion = "1.6.0"
    url = "https://cdn.jsdelivr.net/gh/Souitou-iop/venerax-configs-enhanced@main/ccc.js"
    site = "https://www.creative-comic.tw"
    catalogCache = null
    reader = null

    async request(path, data) {
        const headers = { Accept: "application/json" };
        const url = this.site + "/api/v1/" + path;
        const res = data === undefined ? await Network.get(url, headers) :
            await Network.post(url, { ...headers, "Content-Type": "application/json" }, JSON.stringify(data));
        if (res.status === 401 || res.status === 403 || res.status === 451) {
            throw new Error("CCC 拒絕訪客存取，請至官方網站確認閱讀資格");
        }
        if (res.status < 200 || res.status >= 300) {
            throw new Error("CCC 服務回應 HTTP " + res.status);
        }
        const result = JSON.parse(res.body);
        if (!result || typeof result !== "object") throw new Error("CCC 回應格式錯誤");
        return result;
    }

    id(value) {
        const id = String(value);
        if (!/^\d+$/.test(id)) throw new Error("CCC 作品或章節 ID 無效");
        return id;
    }

    names(items) {
        return (items || []).map(x => x.name).filter(Boolean);
    }

    visible(value) {
        const { onlineAt, offlineAt } = value.visibility || {};
        const now = Date.now();
        return (!onlineAt || Date.parse(onlineAt) <= now) && (!offlineAt || Date.parse(offlineAt) > now);
    }

    card(item) {
        return {
            id: this.id(item.legacyId ?? item.id),
            title: item.title,
            description: item.summary,
            cover: item.cover?.url,
            subtitle: this.names(item.creators).join("、"),
            tags: this.names(item.categories),
        };
    }

    async catalog() {
        if (this.catalogCache && this.catalogCache.expires > Date.now()) return this.catalogCache.items;
        const data = await this.request("comics");
        if (!Array.isArray(data.items)) throw new Error("CCC 作品目錄格式錯誤");
        const items = data.items.filter(x => /^\d+$/.test(String(x.legacyId ?? x.id)) &&
            x.title && !x.isAdult && this.visible(x));
        this.catalogCache = { items, expires: Date.now() + 120000 };
        return items;
    }

    browse(items, page) {
        const p = Math.max(1, Number(page) || 1);
        return { comics: items.slice((p - 1) * 20, p * 20).map(x => this.card(x)),
            maxPage: Math.max(1, Math.ceil(items.length / 20)) };
    }

    latest(items) {
        return items.slice().sort((a, b) => (Date.parse(b.updatedAt) || 0) - (Date.parse(a.updatedAt) || 0));
    }

    explore = [{
        title: "CCC追漫台",
        type: "multiPageComicList",
        load: async page => this.browse(this.latest(await this.catalog()), page),
    }]

    search = {
        load: async (keyword, options, page) => {
            const query = String(keyword || "").trim().toLowerCase();
            const items = (await this.catalog()).filter(x => [
                x.title, ...(x.aliases || []).filter(a => typeof a === "string"), ...this.names(x.creators),
            ].some(v => String(v || "").toLowerCase().includes(query)));
            return this.browse(this.latest(items), page);
        },
    }

    category = { title: "CCC追漫台", parts: [{
        name: "分類", type: "fixed", categories: ["全部", "劇情", "愛情", "青春成長", "幽默搞笑", "歷史古裝",
            "奇幻架空", "溫馨療癒", "冒險動作", "恐怖驚悚", "新感覺推薦", "推理懸疑"],
        itemType: "category",
    }], enableRankingPage: false }

    categoryComics = {
        load: async (category, param, options, page) => {
            const items = await this.catalog();
            return this.browse(this.latest(category === "全部" ? items :
                items.filter(x => this.names(x.categories).includes(category))), page);
        },
    }

    async details(id) {
        const data = await this.request("comics/" + this.id(id));
        if (!data.title || !Array.isArray(data.chapters)) throw new Error("CCC 作品詳情格式錯誤");
        if (data.isAdult || !this.visible(data)) throw new Error("請至 CCC 官方網站查看此作品");
        return data;
    }

    isFree(chapter) {
        return chapter.access?.kind === "free" && !chapter.isAdult && !chapter.ageLimit && this.visible(chapter);
    }

    readerPath(comicId, epId) {
        return "comics/" + this.id(comicId) + "/chapters/" + this.id(epId) + "/reader/";
    }

    stampBatch(reader, batch) {
        if (!batch || !Array.isArray(batch.images) || !Number.isFinite(batch.validForMs) ||
            batch.validForMs <= 0) throw new Error("CCC 未返回有效的圖片批次");
        const expires = Date.now() + batch.validForMs;
        for (const image of batch.images) {
            if (typeof image.url === "string" && /^https:\/\/storage\.googleapis\.com\/creative-comic-collection-reader-private\//.test(image.url)) {
                reader.urls.set(String(image.id), { url: image.url, expires });
            }
        }
    }

    pagePrefix(comicId, epId) {
        // Stable HTTP identifiers for Venera's cache and VSA; the callback supplies the short-lived URL.
        return this.site + "/zh/comics/" + this.id(comicId) + "/" + this.id(epId) + "#venera-page-";
    }

    async startReader(comicId, epId) {
        const path = this.readerPath(comicId, epId);
        const data = await this.request(path + "session", {});
        const batchSize = Number(data.settings?.batchSize);
        if (!Array.isArray(data.pages) || !data.pages.length || !data.ticket ||
            !Number.isInteger(batchSize) || batchSize < 1) throw new Error("CCC 未返回有效的閱讀工作階段");
        const pages = data.pages.slice().sort((a, b) => Number(a.sequence) - Number(b.sequence));
        const reader = { path, pages, ticket: data.ticket, batchSize,
            expires: Date.now() + Number(data.batch?.validForMs || 0),
            urls: new Map(), pending: new Map() };
        this.stampBatch(reader, data.batch);
        this.reader = reader;
        return reader;
    }

    async guestReader(comicId, epId) {
        const data = await this.details(comicId);
        const chapter = data.chapters.find(x => String(x.legacyId ?? x.id) === this.id(epId));
        if (!chapter || !this.isFree(chapter)) throw new Error("此章節不是公開免費章節，請至 CCC 官方網站閱讀");
        return this.startReader(comicId, epId);
    }

    comic = {
        loadInfo: async id => {
            const data = await this.details(id);
            const chapters = {};
            for (const item of data.chapters) {
                if (!this.visible(item)) continue;
                const label = [item.volumeName, item.title].filter(Boolean).join(" · ");
                chapters[this.id(item.legacyId ?? item.id)] = (this.isFree(item) ? "" : "[官網限定] ") + label;
            }
            return new ComicDetails({
                title: data.title,
                description: data.summary,
                cover: data.cover?.url,
                likesCount: data.metrics?.likes,
                chapters,
                tags: { "作者": this.names(data.creators), "分類": this.names(data.categories),
                    "標籤": this.names(data.tags) },
                recommend: (data.recommendations || []).filter(x => !x.isAdult && this.visible(x)).map(x => this.card(x)),
            });
        },

        loadEp: async (comicId, epId) => {
            const reader = await this.guestReader(comicId, epId);
            return { images: reader.pages.map(x => this.pagePrefix(comicId, epId) + this.id(x.id)) };
        },

        onImageLoad: async (url, comicId, epId) => {
            const path = this.readerPath(comicId, epId);
            const prefix = this.pagePrefix(comicId, epId);
            if (typeof url !== "string" || !url.startsWith(prefix)) throw new Error("CCC 圖片標識無效");
            const id = this.id(url.slice(prefix.length));
            let reader = this.reader;
            if (!reader || reader.path !== path || reader.expires < Date.now() + 15000) {
                reader = await this.guestReader(comicId, epId);
            }
            const index = reader.pages.findIndex(x => String(x.id) === id);
            if (index < 0) throw new Error("CCC 圖片不屬於此章節");
            let image = reader.urls.get(id);
            if (!image || image.expires < Date.now() + 10000) {
                const start = Math.floor(index / reader.batchSize) * reader.batchSize + 1;
                if (!reader.pending.has(start)) {
                    const pending = this.request(path + "batch", { ticket: reader.ticket, start })
                        .then(batch => this.stampBatch(reader, batch))
                        .finally(() => reader.pending.delete(start));
                    reader.pending.set(start, pending);
                }
                await reader.pending.get(start);
                image = reader.urls.get(id);
            }
            if (!image || image.expires <= Date.now()) throw new Error("CCC 未返回此頁的圖片");
            return { url: image.url };
        },
    }
}
