"""界面测试用的假网站与假 NAS：本机的漫画源、图片服务器和 WebDAV，不连外网。"""
import http.server
import json
import re
import socket
import struct
import threading
import time
import urllib.parse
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
  // 每次加载都真的向网站要一次，才测得到断线、拒绝连线这类情况。
  async visit(what) {
    let res = await Network.get("SITE/api/" + what);
    if (res.status === 401) throw "Login expired";
    if (res.status !== 200) throw "Invalid status code: " + res.status;
    return JSON.parse(res.body);
  }
  // 每个账号在网站上有自己的收藏；登录过期由网站决定。
  account = {
    login: async (account, password) => {
      if (password == "bad") throw "Wrong password";
      let res = await Network.post("SITE/api/login/" + account, {}, "");
      if (res.status !== 200) throw "Invalid status code: " + res.status;
      this.saveData("user", account);
      return "ok";
    },
    logout: () => this.deleteData("user"), registerWebsite: null
  };
  async mine(what) {
    let user = this.loadData("user");
    if (!user) throw "Login expired";
    return await this.visit(`mine/${user}/${what}`);
  }
  explore = [
    {title: "Multi", type: "multiPartPage", load: async () => await this.visit("explore/multi") && [
      {title: "Part A", comics: this.list(1, 6), viewMore: {page: "search", attributes: {text: "abc"}}},
      {title: "Part B", comics: this.list(7, 6)}]},
    {title: "Pages", type: "multiPageComicList", load: async (page) => await this.visit("explore/pages/" + page) && ({comics: this.list(page * 20, 20), maxPage: 3})},
    {title: "Mixed", type: "mixed", load: async (page) => await this.visit("explore/mixed/" + page) && ({maxPage: 2, data: [this.list(page * 10, 4),
      {title: "Block", comics: this.list(page * 10 + 4, 4), viewMore: {page: "category", attributes: {category: "School", param: "school"}}}]})},
    {title: "Broken", type: "multiPageComicList", load: async () => { throw "Server exploded"; }}
  ];
  category = {title: "Cats", enableRankingPage: true, parts: [
    {name: "Theme", type: "fixed", categories: ["All", "School"], itemType: "category", categoryParams: ["all", "school"]},
    {name: "Random", type: "random", randomNumber: 2, categories: ["a", "b", "c"], itemType: "search"}]};
  categoryComics = {
    load: async (category, param, options, page) => await this.visit(`category/${param}/${options}/${page}`) && ({comics: this.list(page * 30, 12), maxPage: 3}),
    optionList: [{label: "sort", options: ["new-New", "old-Old"]}],
    ranking: {options: ["day-Day", "week-Week"], load: async (option) => await this.visit("ranking/" + option) && ({comics: this.list(option == "day" ? 100 : 200, 10), maxPage: 1})}
  };
  search = {
    load: async (keyword, options, page) => {
      await this.visit(`search/${encodeURIComponent(keyword)}/${options}/${page}`);
      if (keyword == "empty") return {comics: [], maxPage: 0};
      if (keyword == "error") throw "Search failed";
      return {comics: this.list(page * 40 + 1, 15), maxPage: 4};
    },
    optionList: [
      {type: "select", label: "sort", options: ["0-time", "1-popular"]},
      {type: "multi-select", label: "multi", options: ["a-Multi A", "b-Multi B"]},
      {type: "dropdown", label: "drop", options: ["x-X", "y-Y"]}]
  };
  favorites = {
    multiFolder: true,
    addOrDelFavorite: async (id, folder, adding) => { await this.mine(`${adding ? "add" : "remove"}/${folder}/${id}`); return "ok"; },
    loadFolders: async (id) => await this.mine("folders/" + (id ?? "")),
    addFolder: async (name) => { await this.mine("create/" + encodeURIComponent(name)); return "ok"; },
    deleteFolder: async (folder) => { await this.mine("delete/" + folder); return "ok"; },
    loadComics: async (page, folder) => {
      let result = await this.mine(`favorites/${folder}/${page}`);
      return {comics: result.ids.map(id => this.one(parseInt(id.slice(1)))), maxPage: result.maxPage};
    }
  };
  comment(i, isReply) {
    return {id: "m" + i, userName: "User " + i, avatar: "SITE/avatar/" + i % 12 + ".png", time: "2025-01-0" + (i % 9 + 1),
      content: "Comment <b>bold</b> <a href=\"https://example.com\">link</a> " + i, replyCount: isReply ? 0 : 2, isLiked: false, score: i};
  }
  comic = {
    loadInfo: async (id) => {
      let i = parseInt(id.slice(1)) || 0, comic = this.one(i);
      let info = await this.visit("info/" + id);
      if (i && i % 13 == 0) throw "Comic removed";
      return {title: comic.title, subtitle: comic.subtitle, cover: comic.cover, description: "A long description. ".repeat(10),
        tags: {Author: [comic.subtitle], Tags: comic.tags},
        chapters: i % 4 == 3 ? null : i % 4 == 2 ? {"Group A": {a1: "A 1", a2: "A 2"}, "Group B": {b1: "B 1"}}
          : {e1: "Ch 1", e2: "Ch 2", e3: "Ch 3 / name: \\ ?", ...info.added},
        isFavorite: false, subId: "s" + i, recommend: this.list(300, 5), commentCount: 5, likesCount: 3, isLiked: false,
        uploader: "Up", updateTime: info.updateTime ?? "2025-01-01", uploadTime: "2024-01-01", url: "https://example.com/" + id, stars: 3, maxPage: 6};
    },
    loadThumbnails: async (id) => await this.visit("thumbnails/" + id) && ({thumbnails: [1, 2, 3, 4, 5, 6].map(n => `SITE/thumbnail/${n}.png`), next: null}),
    loadEp: async (id, episode) => await this.visit(`episode/${id}/${episode}`) && ({images: [1, 2, 3, 4, 5, 6].map(n => `SITE/page/${id}/${episode}/${n}.png`)}),
    starRating: async (id, rating) => await this.visit(`rate/${id}/${rating}`), likeComic: async (id, isLike) => { await Network.get(`SITE/like/${id}/${isLike}`); }, 
    sendComment: async (id, subId, content, replyTo) => await this.visit(`send/${id}/${replyTo}/${encodeURIComponent(content)}`),
    sendChapterComment: async (id, episode, content, replyTo) => await this.visit(`send/${id}/${episode}/${replyTo}/${encodeURIComponent(content)}`),
    link: {domains: ["example.com"], linkToId: (url) => url.split("/").pop()},
    loadComments: async (id, subId, page, replyTo) => await this.visit(`comments/${id}/${replyTo}/${page}`) && ({comments: [1, 2, 3, 4, 5].map(n => this.comment(n + page * 5, replyTo)), maxPage: 2}),
    loadChapterComments: async (id, episode, page, replyTo) => await this.visit(`comments/${id}/${episode}/${replyTo}/${page}`) && ({comments: [1, 2, 3].map(n => this.comment(n, replyTo)), maxPage: 1}),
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


def png(red, green, blue, width=60, height=90, swapped=False):
    """单色图片。swapped：上面三分之一是这个颜色，其余是黄色，对调上、中两段后中央才是这个颜色。"""
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    row = b'\0' + bytes([red, green, blue]) * width
    rows = row * height
    if swapped:
        rows = row * (height // 3) + (b'\0' + bytes([250, 250, 0]) * width) * (height - height // 3)
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b''))


# 第二个漫画源：用来测多个漫画源一起搜索，以及安装和更新。分类的选项要向网站要。
SECOND = r'''class SecondSource extends ComicSource {
  name = "Second Source";
  key = "second_source";
  version = "1.0.0";
  minAppVersion = "1.0.0";
  url = "SITE/second_source.js";
  async visit(what) {
    let res = await Network.get("SITE/second/" + what);
    if (res.status !== 200) throw "Invalid status code: " + res.status;
  }
  search = {load: async (keyword, options, page) => {
    await this.visit("search/" + page);
    return {comics: [{id: "x1", title: "Second " + keyword, cover: "SITE/cover/7.png"}], maxPage: 1};
  }};
  category = {title: "Second Cats", parts: [
    {name: "Kind", type: "fixed", categories: ["Food"], itemType: "category", categoryParams: ["food"]}]};
  categoryComics = {
    optionLoader: async () => { await this.visit("options"); return [{label: "order", options: ["asc-Up", "desc-Down"]}]; },
    load: async (category, param, options, page) => {
      await this.visit(`category/${options}/${page}`);
      return {comics: [{id: "x2", title: "Food " + options, cover: "SITE/cover/8.png"}], maxPage: 1};
    }
  };
  comic = {
    loadInfo: async (id) => { await this.visit("info"); return {title: "Second Comic", cover: "SITE/cover/7.png", tags: {}, chapters: {e1: "Only"}}; },
    loadEp: async () => ({images: ["SITE/page/x1/e1/1.png"]})
  };
}
'''


# 第三个漫画源：用 Cookie 登录；收藏只有一个文件夹，按标记翻页，由旧到新排列；
# 图片要带 Referer，而且上、中两段对调，要用 modifyImage 还原。
THIRD = r'''class ThirdSource extends ComicSource {
  name = "Third Source";
  key = "third_source";
  version = "1.0.0";
  minAppVersion = "1.0.0";
  url = "";
  async visit(what) {
    let res = await Network.get("SITE/third/" + what);
    if (res.status === 401) throw "Login expired";
    if (res.status !== 200) throw "Invalid status code: " + res.status;
    return JSON.parse(res.body);
  }
  account = {
    loginWithCookies: {fields: ["sid"], validate: async (values) => {
      Network.setCookies("SITE/", [new Cookie({name: "sid", value: values[0], domain: "127.0.0.1"})]);
      return (await this.visit("session")).ok;
    }},
    logout: () => Network.deleteCookies("SITE/")
  };
  one(i) { return {id: "t" + i, title: "Third " + i, cover: `SITE/guard/cover/${i}.png`}; }
  favorites = {
    multiFolder: false,
    isOldToNewSort: true,
    addOrDelFavorite: async (id, folder, isAdding, favId) => { await this.visit(`favorite/${id}/${isAdding}`); return "ok"; },
    loadNext: async (next) => {
      let result = await this.visit("favorites/" + (next ?? "start"));
      return {comics: result.ids.map(i => this.one(i)), next: result.next};
    }
  };
  search = {loadNext: async (keyword, options, next) => {
    let result = await this.visit(`search/${next ?? "start"}`);
    return {comics: result.ids.map(i => this.one(i)), next: result.next};
  }};
  comic = {
    idMatch: "^t[0-9]+$",
    loadInfo: async (id) => ({title: "Third " + id.slice(1), cover: "SITE/guard/cover/1.png", tags: {"Third Tag": ["x"]},
      chapters: {e1: "Only"}, isFavorite: false}),
    loadEp: async () => ({images: [1, 2, 3].map(n => `SITE/guard/page/${n}.png`)}),
    onImageLoad: (url) => ({headers: {Referer: "third"}, modifyImage: `
      function modifyImage(image) {
        let third = Math.floor(image.height / 3), result = Image.empty(image.width, image.height);
        result.fillImageRangeAt(0, 0, image, 0, 0, image.width, image.height);
        result.fillImageRangeAt(0, 0, image, 0, third, image.width, third);
        result.fillImageRangeAt(0, third, image, 0, 0, image.width, third);
        return result;
      }`}),
    onThumbnailLoad: (url) => ({headers: {Referer: "third"}})
  };
  translation = {"zh_CN": {"Third Tag": "第三标签"}};
}
'''


class World:
    """一个网站加一台 NAS。图片颜色就是页码：第 n 页的红色值是 20n。"""

    def __init__(self):
        likes = self.likes = []  # 漫画源收到的点赞：(漫画, 'true' 或 'false')
        requests = self.requests = []  # 收到的每个请求的路径，依先后排
        posts = self.posts = []  # 收到的推送：(路径, 内容)
        # 让某些路径出问题：{路径的正则: 状态码，或 trouble() 认得的一种}。清空就恢复正常。
        faults = self.faults = {}
        updates = self.updates = {}  # 有更新的漫画：{编号: 更新时间}
        added = self.added = {}  # 新增的章节：{漫画编号: {章节编号: 名称}}
        # 每个账号在网站上的收藏夹：{账号: {收藏夹编号: 漫画编号}}，每页 10 本；放进 expired 的账号要重新登录。
        favorites = self.favorites = {'alice': {'f1': ['c1', 'c2', 'c3'], 'f2': []}, 'bob': {'f1': ['c5'], 'f2': []}}
        expired = self.expired = set()
        names = {'f1': 'Folder 1', 'f2': 'Folder 2'}

        def mine(user, action, folder='', comic=''):
            """一个账号对自己收藏的操作；没有登录时是 None。"""
            if user in expired:
                return None
            folders = favorites[user]
            if action == 'folders':
                return {'folders': {key: names[key] for key in folders},
                        'favorited': [key for key, ids in folders.items() if folder in ids]}
            if action == 'favorites':
                page = int(comic)
                return {'ids': folders[folder][page * 10 - 10:page * 10], 'maxPage': max(1, -(-len(folders[folder]) // 10))}
            if action == 'create':
                key = f'f{len(names) + 1}'
                names[key] = urllib.parse.unquote(folder)
                folders[key] = []
            elif action == 'delete':
                del folders[folder]
            elif action == 'add':
                folders[folder].append(comic)
            else:
                assert action == 'remove', action
                folders[folder].remove(comic)
            return {}

        class Handler(Dav):
            files, dirs = {}, {'/', '/Venera'}

            def trouble(self, kind):
                if isinstance(kind, int):
                    return self.reply(kind, b'<html>Blocked</html>', {'Content-Type': 'text/html'})
                if kind == 'cloudflare':
                    return self.reply(403, b'<html>Just a moment...</html>', {'cf-mitigated': 'challenge'})
                if kind == 'html':  # 登录页或公告代替了原本的内容
                    return self.reply(200, b'<html>Please log in</html>', {'Content-Type': 'text/html'})
                if kind == 'empty':
                    return self.reply(200, b'')
                self.close_connection = True
                if kind == 'cut':  # 传到一半断线
                    self.send_response(200)
                    self.send_header('Content-Length', '100000')
                    self.end_headers()
                    self.wfile.write(png(1, 2, 3)[:40])
                elif kind == 'hang':  # 接受连接但不回应
                    while kind in faults.values():
                        time.sleep(0.2)
                else:
                    assert kind == 'drop', kind  # 不回应就断线

            def do_POST(self):
                body = self.rfile.read(int(self.headers.get('Content-Length') or 0))
                if self.path.startswith('/hook/'):
                    posts.append((self.path, body))
                    return self.reply(200, b'ok')
                self.do_GET()

            def do_GET(self):
                requests.append(self.path)
                self.path = re.sub(r'^http://comics\.invalid', '', self.path)  # 当代理用时，收到的是完整网址
                for pattern, kind in list(faults.items()):
                    if re.search(pattern, self.path):
                        return self.trouble(kind)
                if self.path.startswith('/api/'):
                    parts = self.path.split('/')[2:]
                    answer = {'added': added.get(parts[-1], {})}
                    if parts[-1] in updates:
                        answer['updateTime'] = updates[parts[-1]]
                    if parts[0] == 'mine':
                        answer = mine(*parts[1:])
                    elif parts[0] == 'login':
                        expired.discard(parts[1])
                    return self.reply(200 if answer is not None else 401, json.dumps(answer).encode())
                if self.path.startswith('/second/'):
                    return self.reply(200, b'{}')
                if self.path.startswith('/third/'):
                    parts = self.path.split('/')[2:]
                    if 'sid=good' not in (self.headers.get('Cookie') or '') and parts[0] != 'search':
                        return self.reply(200 if parts[0] == 'session' else 401, b'{"ok": false}')
                    first = parts[-1] == 'start'
                    return self.reply(200, json.dumps(
                        {'ok': True, 'ids': [1, 2] if first else [3], 'next': 'more' if first else None}).encode())
                if self.path.startswith('/guard/'):  # 防盗链
                    if self.headers.get('Referer') != 'third':
                        return self.trouble(403)
                    page = int(re.search(r'(\d+)\.png$', self.path)[1])
                    return self.reply(200, png(20 * page, 120, 255 - 20 * page, swapped='page' in self.path),
                                      {'Content-Type': 'image/png'})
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
        (app.data / 'comic_source/upgrade_fixture.data').write_text(
            json.dumps({'account': ['alice', 'secret'], 'user': 'alice'}))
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

    def unreachable(self):
        """一个网址，向它连线永远没有回应：等候接受的连线已经占满。"""
        listener = socket.socket()
        listener.bind(('127.0.0.1', 0))
        listener.listen(0)
        self.pending = [listener]
        for _ in range(4):
            client = socket.socket()
            client.setblocking(False)
            client.connect_ex(listener.getsockname())
            self.pending.append(client)
        return f'http://127.0.0.1:{listener.getsockname()[1]}'

    def second(self, version='1.0.0'):
        """第二个漫画源的脚本，指定版本。"""
        return SECOND.replace('SITE', self.url).replace('version = "1.0.0"', f'version = "{version}"', 1)

    def third(self):
        return THIRD.replace('SITE', self.url)

    def publish(self, version='1.0.0'):
        """把两个漫画源放上网站的漫画源列表。"""
        scripts = {'second_source': ('Second Source', self.second(version)),
                   'upgrade_fixture': ('Upgrade Fixture', re.sub(r'(?m)^  version = .*', f'  version = "{version}";',
                                                                 SOURCE.replace('SITE', self.url), count=1))}
        for key, (_, script) in scripts.items():
            self.files[f'/{key}.js'] = script.encode()
        self.files['/source.js'] = self.files['/upgrade_fixture.js']
        self.files['/index.json'] = json.dumps([
            {'name': name, 'fileName': key + '.js', 'key': key, 'version': version}
            for key, (name, _) in scripts.items()]).encode()
