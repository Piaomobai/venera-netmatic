"""界面测试用的假网站与假 NAS：本机的漫画源、图片服务器和 WebDAV，不连外网。"""
import http.server
import json
import re
import struct
import threading
import zlib

from headless_smoke_test import Dav

# 功能齐全的漫画源。选项与页面类型照 doc/comic_source.md 写，每一种都有。
SOURCE = r'''class UpgradeFixture extends ComicSource {
  name = "Upgrade Fixture";
  key = "upgrade_fixture";
  version = "1.0.0";
  minAppVersion = "1.0.0";
  url = "SITE/source.js";
  one(i) {
    return {id: "c" + i, title: i % 5 ? "Comic " + i : "Comic " + i + " 很長的標題 'quotes' & <tags> 100%_",
      subtitle: "Author " + i % 3, cover: "SITE/cover/" + i % 12 + ".png", tags: ["tag" + i % 4, "language:chinese"],
      description: "desc " + i, stars: i % 6};
  }
  list(from, count) { return Array.from({length: count}, (_, i) => this.one(from + i)); }
  account = {
    login: async (account, password) => { if (password == "bad") throw "Wrong password"; return "ok"; },
    logout: () => {}, registerWebsite: null
  };
  explore = [
    {title: "Multi", type: "multiPartPage", load: async () => [
      {title: "Part A", comics: this.list(1, 6), viewMore: {page: "search", attributes: {text: "abc"}}},
      {title: "Part B", comics: this.list(7, 6)}]},
    {title: "Pages", type: "multiPageComicList", load: async (page) => ({comics: this.list(page * 20, 20), maxPage: 3})},
    {title: "Mixed", type: "mixed", load: async (page) => ({maxPage: 2, data: [this.list(page * 10, 4),
      {title: "Block", comics: this.list(page * 10 + 4, 4), viewMore: {page: "category", attributes: {category: "School", param: "school"}}}]})},
    {title: "Broken", type: "multiPageComicList", load: async () => { throw "Server exploded"; }}
  ];
  category = {title: "Cats", enableRankingPage: true, parts: [
    {name: "Theme", type: "fixed", categories: ["All", "School"], itemType: "category", categoryParams: ["all", "school"]},
    {name: "Random", type: "random", randomNumber: 2, categories: ["a", "b", "c"], itemType: "search"}]};
  categoryComics = {
    load: async (category, param, options, page) => ({comics: this.list(page * 30, 12), maxPage: 3}),
    optionList: [{label: "sort", options: ["new-New", "old-Old"]}],
    ranking: {options: ["day-Day", "week-Week"], load: async (option) => ({comics: this.list(option == "day" ? 100 : 200, 10), maxPage: 1})}
  };
  search = {
    load: async (keyword, options, page) => {
      if (keyword == "empty") return {comics: [], maxPage: 0};
      if (keyword == "error") throw "Search failed";
      return {comics: this.list(page * 40 + 1, 15), maxPage: 4};
    },
    optionList: [
      {type: "select", label: "sort", options: ["0-time", "1-popular"]},
      {type: "multi-select", label: "multi", options: ["a-Multi A", "b-Multi B"]},
      {type: "dropdown", label: "drop", options: ["x-X", "y-Y"]}]
  };
  folders = {f1: ["c1", "c2"], f2: []};
  favorites = {
    multiFolder: true,
    addOrDelFavorite: async (id, folder, adding) => {
      let old = this.folders[folder] ?? [];
      this.folders[folder] = adding ? [...old, id] : old.filter(e => e != id);
      return "ok";
    },
    loadFolders: async (id) => ({folders: {f1: "Folder 1", f2: "Folder 2"},
      favorited: Object.keys(this.folders).filter(e => this.folders[e].includes(id))}),
    addFolder: async () => "ok", deleteFolder: async () => "ok",
    loadComics: async (page, folder) => ({comics: (this.folders[folder] ?? []).map(id => this.one(parseInt(id.slice(1)))), maxPage: 1})
  };
  comment(i, isReply) {
    return {id: "m" + i, userName: "User " + i, avatar: "SITE/avatar/" + i % 12 + ".png", time: "2025-01-0" + (i % 9 + 1),
      content: "Comment <b>bold</b> <a href=\"https://example.com\">link</a> " + i, replyCount: isReply ? 0 : 2, isLiked: false, score: i};
  }
  comic = {
    loadInfo: async (id) => {
      let i = parseInt(id.slice(1)) || 0, comic = this.one(i);
      if (i && i % 13 == 0) throw "Comic removed";
      return {title: comic.title, subtitle: comic.subtitle, cover: comic.cover, description: "A long description. ".repeat(10),
        tags: {Author: [comic.subtitle], Tags: comic.tags},
        chapters: i % 4 == 3 ? null : i % 4 == 2 ? {"Group A": {a1: "A 1", a2: "A 2"}, "Group B": {b1: "B 1"}}
          : {e1: "Ch 1", e2: "Ch 2", e3: "Ch 3 / name: \\ ?"},
        isFavorite: false, subId: "s" + i, recommend: this.list(300, 5), commentCount: 5, likesCount: 3, isLiked: false,
        uploader: "Up", updateTime: "2025-01-01", uploadTime: "2024-01-01", url: "https://example.com/" + id, stars: 3, maxPage: 6};
    },
    loadThumbnails: async () => ({thumbnails: [1, 2, 3, 4, 5, 6].map(n => `SITE/thumbnail/${n}.png`), next: null}),
    loadEp: async (id, episode) => ({images: [1, 2, 3, 4, 5, 6].map(n => `SITE/page/${id}/${episode}/${n}.png`)}),
    starRating: async () => "ok", likeComic: async (id, isLike) => { await Network.get(`SITE/like/${id}/${isLike}`); }, sendComment: async () => "ok", sendChapterComment: async () => "ok",
    loadComments: async (id, subId, page, replyTo) => ({comments: [1, 2, 3, 4, 5].map(n => this.comment(n + page * 5, replyTo)), maxPage: 2}),
    loadChapterComments: async (id, episode, page, replyTo) => ({comments: [1, 2, 3].map(n => this.comment(n, replyTo)), maxPage: 1}),
    likeComment: async (id, subId, commentId, isLike) => isLike ? 1 : 0, voteComment: async () => 3,
    onClickTag: (namespace, tag) => ({page: "search", attributes: {text: tag}}), enableTagsTranslate: true
  };
  settings = {
    select: {title: "S select", type: "select", options: [{value: "o1", text: "O 1"}, {value: "o2"}], default: "o1"},
    toggle: {title: "S switch", type: "switch", default: true},
    input: {title: "S input", type: "input", validator: "^[0-9]*$", default: ""},
    action: {title: "S call", type: "callback", buttonText: "Click me", callback: () => {}}
  };
}
'''


def png(red, green, blue, width=60, height=90):
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    row = b'\0' + bytes([red, green, blue]) * width
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(row * height)) + chunk(b'IEND', b''))


class World:
    """一个网站加一台 NAS。图片颜色就是页码：第 n 页的红色值是 20n。"""

    def __init__(self):
        likes = self.likes = []  # 漫画源收到的点赞：(漫画, 'true' 或 'false')

        class Handler(Dav):
            files, dirs = {}, {'/', '/Venera'}

            def do_GET(self):
                if self.path.startswith('/like/'):
                    likes.append(tuple(self.path.split('/')[2:]))
                    return self.reply(200, b'ok')
                page = re.search(r'/(\d+)\.png$', self.path)
                if page and self.path.split('/')[1] in ('cover', 'page', 'thumbnail', 'avatar'):
                    red = 20 * (int(page.group(1)) % 12)
                    return self.reply(200, png(red, 120, 255 - red), {'Content-Type': 'image/png'})
                return super().do_GET()

        self.files = Handler.files
        self.server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.url = f'http://127.0.0.1:{self.server.server_port}'

    def close(self):
        """网站和 NAS 都断线。"""
        self.server.shutdown()
        self.server.server_close()

    def install(self, app, auto_sync=False):
        """让 App 的漫画源、WebDAV 同步和 NAS 都连到这里。"""
        (app.data / 'comic_source/upgrade_fixture.js').write_text(SOURCE.replace('SITE', self.url))
        path = app.data / 'appdata.json'
        data = json.loads(path.read_text())
        settings = data['settings']
        settings.update(webdav=[self.url + '/', 'user', 'secret'], explore_pages=['Multi', 'Pages', 'Mixed', 'Broken'],
                        categories=['Cats'], favorites=['upgrade_fixture'], comicSourceListUrl=self.url + '/index.json')
        settings['nasConnections'][0]['host'] = self.url
        path.write_text(json.dumps(data, ensure_ascii=False))
        path = app.data / 'implicitData.json'
        path.write_text(json.dumps(json.loads(path.read_text()) | {'webdavAutoSync': auto_sync}))
        app.extra_env['no_proxy'] = '127.0.0.1'
