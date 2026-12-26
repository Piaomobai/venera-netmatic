#!/usr/bin/env python3
"""启动打包好的 Linux 版 App，用旧版数据、损坏数据和各种故障情境检查它开得起来。

    python3 tool/gui_test.py --executable <bundle>/venera_netmatic

选项：
    --previous-executable  上一个公开版的运行档；先用它开一次数据，再换新版
    --only 文本            只跑名称含这段文本的情境，可重复
    --report 文件          把结果写成 JSON
    --keep 文件夹          失败情境的数据、日志与截屏放在这里

不连外网，也不碰用户的数据。每个情境都有自己的暂存文件夹、屏幕与 D-Bus。
"""
import argparse
import concurrent.futures
import http.server
import json
import os
import pathlib
import shutil
import signal
import socket
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import traceback

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from gui_driver import App, GuiError
from gui_world import World

ROOT = pathlib.Path(__file__).resolve().parent.parent
PROFILES = ROOT / 'test' / 'fixtures' / 'profiles'
LATEST_PUBLIC = 'v2.8.10'

# 2.8.10 以前侧栏图标没有名称，所以按窗口内的座标，新旧版都能测。
NAV_X = 35
NAV = {'主页': 75, '收藏': 121, '发现': 167, '分类': 213, 'NAS': 469, '文件管理': 515, '设置': 561}
SIDEBAR = ['主页', '收藏', '发现', '分类', 'NAS 漫画库', '文件管理', '设置']
# 每一页至少要看到的文本（简体、英文接口都算）。不能用侧栏上也有的字，包括鼠标停在图标上时的提示，
# 否则页面没打开也会通过。NAS 页看的是连线按钮，或没有连线时的说明。
PAGE_TEXT = {
    '主页': ('历史', 'History'),
    '收藏': ('网络', 'Network'),
    '发现': ('没有探索页面', 'No Explore Pages'),
    '分类': ('没有分类页面', 'No Category Pages'),
    'NAS': ('家裡 NAS · WEBDAV', '尚未添加 NAS 连接', 'No NAS connections yet'),
    '文件管理': ('清除缓存', 'Clear Cache'),
    '设置': ('外观', 'Appearance'),
}
HOME = PAGE_TEXT['主页']
STORAGE_WARNING = '无法访问存储文件夹'
# 主页提示里对各个文件的称呼。设定坏了会变回系统语言，测试环境里是英文。
DATA_NAMES = {'history.db': '阅读历史与图片收藏', 'local.db': '本地书库记录',
              'local_favorite.db': '收藏', 'appdata.json': 'Settings',
              'downloading_tasks.json': '下载队列'}
DAMAGED = ('无法读取', ' could not be read')
KEPT_AS = ('原文件保留在 ', 'The original file is kept as ')
SCENARIOS = {}


def scenario(name):
    def register(function):
        SCENARIOS[name] = function
        return function
    return register


# --- 共用步骤 ---------------------------------------------------------------

def unpack(app, tag=LATEST_PUBLIC):
    with tarfile.open(PROFILES / f'{tag}.tar.gz') as archive:
        archive.extractall(app.data, filter='data')


def opened(app, timeout=20):
    app.start()
    title, _ = app.wait_for(*HOME, STORAGE_WARNING, timeout=timeout)
    if title == STORAGE_WARNING:
        app.key('Escape')  # 提示要关得掉，关掉后 App 照常可用
        app.wait_for(*HOME)
    time.sleep(1)  # 刚开窗口时侧栏还在展开，这时按侧栏会按到主页上的漫画


def restart(app):
    app.close()
    opened(app)


def check(condition, message):
    if not condition:
        raise GuiError(message)


def count(app, *titles):
    """主页卡片标题旁的数字。"""
    go(app, '主页')
    name, _ = app.wait_for(*titles)
    return int(name.split('\n')[1])


def expect_library(app, history=2, local=2):
    found = count(app, '历史', 'History'), count(app, '本地', 'Local')
    check(found == (history, local), f'历史、本地应为 {(history, local)}，实际 {found}')


def go(app, page):
    """按侧栏图标。版面还在变时会按偏，所以按 Esc 退回再试。"""
    for timeout in (3, 5, 10):
        app.click_at(NAV_X, NAV[page])
        try:
            return app.wait_for(*PAGE_TEXT[page], timeout=timeout)
        except GuiError:
            if timeout == 10:
                raise
            app.key('Escape')


def visit_every_page(app):
    for page in [*NAV, '主页']:
        go(app, page)


def notices(app):
    """主页上关于用户数据的提示标题。"""
    return {text for text in app.texts() if text.endswith((*DAMAGED, '暂时无法使用'))}


def expect_notice(app, *titles):
    go(app, '主页')
    app.wait_until(lambda: notices(app) == set(titles), f'提示 {set(titles) or "（应该没有）"}', 5,
                   lambda: f'实际 {notices(app) or "没有提示"}')


def expect_colour(app, red, what):
    """阅读器中央的颜色就是页码：第 n 页的红色值是 20n。"""
    deadline = time.monotonic() + 10
    while True:
        shot = subprocess.run(
            ['import', '-window', app.window(), '-crop', '1x1+450+300', '-depth', '8', 'rgb:-'],
            capture_output=True).stdout
        if shot == bytes([red, 120, 255 - red]):
            return
        if time.monotonic() > deadline:
            raise GuiError(f'{what}：画面中央应是 {(red, 120, 255 - red)}，实际 {tuple(shot)}')
        time.sleep(0.3)


def query(app, database, sql):
    with sqlite3.connect(f'file:{app.data / database}?mode=ro', uri=True) as db:
        return db.execute(sql).fetchall()


# --- 正常使用 ---------------------------------------------------------------

@scenario('全新安装')
def fresh(app, _):
    opened(app)
    expect_library(app, 0, 0)
    visit_every_page(app)
    restart(app)
    expect_library(app, 0, 0)


def check_upgraded(app):
    expect_library(app)
    visit_every_page(app)
    go(app, '收藏')
    for folder in ('預設\n2', '追更\n1'):
        check(folder in app.texts(), f'收藏夹不见了：{folder!r}，画面有 {app.texts()}')
    go(app, '主页')
    app.wait_for('定时任务')
    check(any('已配置 1 个任务' in text for text in app.texts()), '定时任务不见了')
    # 接着上次的第 2 章第 3 页读，往回翻一页，关掉重开要停在新的位置。
    app.tap('本地')
    app.tap('本機章節漫畫')
    expect_colour(app, 60, '没有接着上次的第 3 页')
    app.key('Left')
    expect_colour(app, 40, '往回翻没有到第 2 页')
    app.key('Escape')
    app.key('Escape')
    app.wait_for(*HOME)
    restart(app)
    expect_library(app)
    progress = query(app, 'history.db', "SELECT ep, page FROM history WHERE id = 'local-chapters'")
    check(progress == [(2, 2)], f'重开后阅读进度应为 (2, 2)，实际 {progress}')
    app.tap('本地')
    app.tap('本機章節漫畫')
    expect_colour(app, 40, '重开后没有停在第 2 页')


def upgrade_from(tag):
    def run(app, _):
        unpack(app, tag)
        opened(app)
        check_upgraded(app)
    return run


for _profile in sorted(PROFILES.glob('*.tar.gz')):
    _tag = _profile.name.removesuffix('.tar.gz')
    SCENARIOS[f'升级：{_tag} 的数据'] = upgrade_from(_tag)


@scenario('升级：先用上一版开过，再换新版')
def upgrade_binary(app, options):
    if not options.previous_executable:
        return '没有给 --previous-executable'
    unpack(app)
    current, app.executable = app.executable, options.previous_executable
    opened(app)
    time.sleep(2)
    app.close()
    app.executable = current
    opened(app)
    check_upgraded(app)


@scenario('升级：iOS 覆盖安装后数据文件夹换了位置')
def container_moved(app, _):
    """iOS 覆盖安装后，App 的数据可能整个搬到新的绝对路径。"""
    unpack(app)
    opened(app)
    app.close()
    moved = app.home.with_name(app.home.name + '-moved')
    app.home.rename(moved)
    app.move_to(moved)
    opened(app)
    expect_library(app)
    app.tap('本地')
    app.tap('本機章節漫畫')
    expect_colour(app, 60, '搬到新位置后读不到漫画')


@scenario('重开：强制结束后再开')
def killed(app, _):
    unpack(app)
    for _ in range(3):
        opened(app)
        app.kill()
    opened(app)
    expect_library(app)


@scenario('侧栏：每个图标有名称，能用屏幕阅读器按')
def sidebar_names(app, _):
    unpack(app)
    opened(app)
    for name in SIDEBAR:
        app.wait_for(name, timeout=5)
    for name, text in (('收藏', '网络'), ('发现', '没有探索页面'), ('分类', '没有分类页面'),
                       ('文件管理', '清除缓存'), ('设置', '外观'), ('主页', '历史')):
        app.tap(name)
        app.wait_for(text)


@scenario('阅读：Linux 没有系统总线，读不到电量')
def no_system_bus(app, _):
    unpack(app)
    app.extra_env['DBUS_SYSTEM_BUS_ADDRESS'] = 'unix:path=/nonexistent/bus'
    opened(app)
    app.tap('本地')
    app.tap('本機章節漫畫')
    expect_colour(app, 60, '没有接着上次的第 3 页')
    time.sleep(2)  # 例外是异步出现的；有的话 run_one 会从日志读到


# --- 损坏的数据 -------------------------------------------------------------

# 用户自己的数据：坏了也不能被悄悄清掉，原档要留得住。
USER_FILES = ['history.db', 'local.db', 'local_favorite.db', 'appdata.json']
# 旧数据里改过、不是默认值的设定。
USER_SETTINGS = ['nasConnections', 'defaultNasConnectionId', 'webdav', 'language', 'color',
                 'cacheSize', 'searchSources', 'followUpdatesFolder']
OTHER_FILES = ['cache.db', 'cookie.db', 'scheduler.db', 'implicitData.json', 'syncdata.json',
               'downloading_tasks.json', 'comic_source/upgrade_fixture.js',
               'comic_source/upgrade_fixture.data', 'local_path', 'window_placement']


def garbage(path):
    path.write_bytes(b'\xff\x00not a real file\n' * 512)


def empty(path):
    path.write_bytes(b'')


def half(path):
    path.write_bytes(path.read_bytes()[: max(1, path.stat().st_size // 2)] if path.exists() else b'{')


def other_schema(path):
    path.unlink(missing_ok=True)
    with sqlite3.connect(path) as db:
        for table in ('cache', 'history', 'comics', 'cookies', 'scheduled_tasks', 'folder_order'):
            db.execute(f'CREATE TABLE {table} (unexpected TEXT)')


def one_bad_page(path):
    """档头正常、中间坏掉：能打开，查到那一页才出错。"""
    data = bytearray(path.read_bytes())
    data[4096:] = b'\x5a' * (len(data) - 4096)
    path.write_bytes(data)


def user_settings(app):
    settings = json.loads((app.data / 'appdata.json').read_text())['settings']
    return {key: settings.get(key) for key in USER_SETTINGS}


def expect_settings(app, before):
    """改一项无关的设定，让 App 把整份设定写回磁盘，再看其他设定有没有被一起改掉。"""
    go(app, '设置')
    app.tap('外观')
    app.tap('主题模式')
    app.tap('深色')
    app.wait_until(lambda: json.loads((app.data / 'appdata.json').read_text())['settings']['theme_mode'] == 'dark',
                   '设定存档')
    after = user_settings(app)
    changed = {key: (before[key], after[key]) for key in before if before[key] != after[key]}
    check(not changed, f'设定被一起改掉（原来，现在）：{changed}')


def damage(name, how, with_backup=True):
    def run(app, _):
        unpack(app)
        path = app.data / name
        for suffix in ('-wal', '-shm'):
            pathlib.Path(f'{path}{suffix}').unlink(missing_ok=True)
        backup = pathlib.Path(f'{path}.bak')
        saved = None
        if name == 'appdata.json':
            # 设定档有上一次存档的备份，坏了要从备份接回来，不能变回默认值。
            backup.unlink(missing_ok=True)
            if with_backup:
                shutil.copy(path, backup)
                saved = json.loads(backup.read_text())
        settings = user_settings(app)
        how(path)
        broken = path.read_bytes()
        opened(app)
        visit_every_page(app)
        if name.endswith('.db') and name in USER_FILES:
            expect_settings(app, settings)
        # 用户自己的数据换成了空白的，要说清楚哪个坏了、原档在哪；重开后提示还在。
        # 下载队列读不出来时不会丢漫画，但要说清楚，让用户重新添加。
        lost = name in USER_FILES + ['downloading_tasks.json'] and not saved
        titles = [DATA_NAMES[name] + DAMAGED[name == 'appdata.json']] if lost else []
        for again in (False, True):
            if again:
                restart(app)
            expect_notice(app, *titles)
            if lost:
                where = [text.removeprefix(prefix) for text in app.texts() for prefix in KEPT_AS
                         if text.startswith(prefix)]
                check(len(where) == 1 and pathlib.Path(where[0]).read_bytes() == broken,
                      f'提示里的原文件位置不对：{where}')
        if saved:
            now = json.loads(path.read_text())
            lost = [key for key in USER_SETTINGS if now['settings'].get(key) != saved['settings'][key]]
            check(not lost, f'设定没有从备份接回来：{lost}')
            check(now['searchHistory'] == saved['searchHistory'], '搜索记录没有从备份接回来')
        elif name in USER_FILES and broken:
            kept = any(item.is_file() and item.read_bytes() == broken
                       for item in app.data.iterdir())
            check(kept, f'{name} 损坏后原档没有保留，用户无法救回数据')
    return run


for _name in USER_FILES + OTHER_FILES:
    _kinds = {'乱码': garbage, '空文件': empty, '写到一半': half}
    if _name.endswith('.db'):
        _kinds |= {'别的表结构': other_schema, '中间页损坏': one_bad_page}
    for _kind, _how in _kinds.items():
        SCENARIOS[f'损坏：{_name}（{_kind}）'] = damage(_name, _how)
        if _name == 'appdata.json':
            SCENARIOS[f'损坏：{_name}（{_kind}，也没有备份）'] = damage(_name, _how, with_backup=False)


@scenario('损坏：书库记录坏了，用提示里的按钮把漫画找回来')
def restore_library(app, _):
    unpack(app)
    garbage(app.data / 'local.db')
    opened(app)
    expect_library(app, local=0)
    app.tap('恢复本地下载')
    app.wait_until(lambda: count(app, '本地', 'Local') == 2, '两部漫画回到书库')
    expect_notice(app)
    app.tap('本地')
    app.tap('chapters')  # 书名来自文件夹名称
    expect_colour(app, 20, '找回来的漫画读不到')


@scenario('提示：漫画文件夹的位置记录是空的')
def storage_record_empty(app, _):
    unpack(app)
    (app.data / 'local_path').write_bytes(b'')
    app.start()
    app.wait_for(STORAGE_WARNING)
    check(any('读不到漫画文件夹的位置记录' in text for text in app.texts()),
          f'没有说明位置记录读不到：{app.texts()}')


# --- 缓存不可用 -------------------------------------------------------------

class Site(http.server.BaseHTTPRequestHandler):
    """给假漫画源用的图片服务器；图片直接拿旧数据里的第 5 页。"""
    image = b''
    hang = False

    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.hang:
            time.sleep(300)
        self.send_response(200)
        self.send_header('Content-Type', 'image/png')
        self.send_header('Content-Length', str(len(self.image)))
        self.end_headers()
        self.wfile.write(self.image)


def online_source(app):
    """把旧数据里的漫画源改指向本机图片服务器。"""
    Site.image = (app.data / 'local/single/5.png').read_bytes()
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Site)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    script = app.data / 'comic_source/upgrade_fixture.js'
    pages = ', '.join(f'"http://127.0.0.1:{server.server_port}/{n}.png"' for n in range(1, 9))
    script.write_text(script.read_text().replace('({images: []})', f'({{images: [{pages}]}})'))
    app.extra_env['no_proxy'] = '127.0.0.1'


def read_online(app):
    app.tap('历史')
    app.tap("Net ' \" 100%_")
    app.wait_for('继续', '继续阅读', '阅读')
    app.tap('继续', '继续阅读', '阅读')
    expect_colour(app, 100, '在线图片没有显示')


@scenario('在线阅读：缓存正常')
def online(app, _):
    unpack(app)
    online_source(app)
    opened(app)
    read_online(app)


@scenario('在线阅读：缓存数据库和文件夹都不能用')
def online_without_cache(app, _):
    unpack(app)
    online_source(app)
    (app.data / 'cache.db').unlink()
    (app.data / 'cache.db').mkdir()
    (app.data / 'cache.db/keep').write_text('x')
    app.cache.mkdir(parents=True)
    (app.cache / 'cache').write_text('a file where the folder should be')
    opened(app)
    read_online(app)


@scenario('缓存：很大（30 万笔）')
def huge_cache(app, _):
    unpack(app)
    with sqlite3.connect(app.data / 'cache.db') as db:
        db.executemany(
            'INSERT INTO cache (key, dir, name, expires) VALUES (?, ?, ?, ?)',
            ((f'https://example.invalid/{i}/' + 'x' * 80, str(i % 100), f'{i:032x}', 4 * 10**12)
             for i in range(300_000)))
    opened(app, timeout=10)


def locked_database(name):
    def run(app, _):
        unpack(app)
        # 先读再上锁：同一个进程里开关这个文件，会把 SQLite 的锁一起放掉。
        before = (app.data / name).read_bytes()
        settings = user_settings(app)
        db = sqlite3.connect(app.data / name, isolation_level=None)
        db.execute('PRAGMA locking_mode = EXCLUSIVE')
        db.execute('BEGIN EXCLUSIVE')
        try:
            opened(app, timeout=30)
            if name in USER_FILES:
                expect_notice(app, f'{DATA_NAMES[name]}暂时无法使用')
            visit_every_page(app)
            if name in USER_FILES:
                expect_settings(app, settings)
            app.close()
            # 只是被占用，不是损坏：不能改动，也不能换成新的空档。
            check((app.data / name).read_bytes() == before, f'{name} 被占用时被改动了')
        finally:
            db.close()
        opened(app)
        expect_library(app)
        expect_notice(app)
    return run


for _name in ('cache.db', 'history.db', 'local.db', 'local_favorite.db', 'cookie.db', 'scheduler.db'):
    SCENARIOS[f'被其他程序锁住：{_name}'] = locked_database(_name)


# --- 完整流程：假网站加假 NAS -------------------------------------------------

def find_comic(app, keyword='abc'):
    go(app, '主页')
    app.tap('搜索')
    app.wait_for('搜索于')
    # 各种搜索选项都要显示得出来，包括没有写 default 的多选。
    for option in ('popular', 'Multi A', 'X'):
        app.wait_for(option, timeout=5)
    app.click_at(300, 62)
    app.type(keyword)
    app.key('Return')
    app.tap('Comic 41')
    app.wait_for('章节')


@scenario('流程：搜索、下载到 NAS、断网后离线读')
def download_flow(app, _):
    unpack(app)
    world = World()
    world.install(app)
    opened(app)
    find_comic(app)
    app.tap('下载')
    app.wait_for('下载目标')
    app.tap('确认')  # 缺省选中 NAS
    app.tap('下载全部')
    index = '/Venera/_venera/library-index.json'
    app.wait_until(lambda: 'Comic 41' in world.files.get(index, b'').decode(), '上传到 NAS', 60)
    pages = [name for name in world.files if '/Comic 41/' in name and not name.endswith('cover.png')]
    check(len(pages) == 18, f'NAS 上应有 3 章共 18 页，实际 {len(pages)}')
    # 索引写完后任务还要放开写锁才算完成，这时断网会让它停在队列里。
    app.wait_until(lambda: query(app, 'local.db', "select 1 from comics where title = 'Comic 41'"),
                   '下载任务完成', 30)
    world.close()
    restart(app)
    app.tap('本地')
    app.tap('Comic 41')
    expect_colour(app, 20, '下载的漫画断网后读不到')


@scenario('流程：详情页点赞与取消，方向和漫画源文档一致')
def like_flow(app, _):
    unpack(app)
    world = World()
    world.install(app)
    opened(app)
    find_comic(app)
    app.tap('3')  # 点赞数；点了会加一
    app.wait_for('4')
    app.tap('4')
    app.wait_for('3')
    # doc/comic_source.md：第二个参数 true 为点赞，false 为取消。
    check(world.likes == [('c41', 'true'), ('c41', 'false')], f'漫画源收到的是 {world.likes}')


@scenario('流程：整库同步到 NAS，另一台设备下载并阅读')
def nas_flow(app, _):
    unpack(app)
    world = World()
    world.install(app)
    opened(app)
    go(app, 'NAS')
    app.wait_for('此 NAS 上还没有已同步的漫画')
    time.sleep(1)  # 换页动画期间按了没有反应
    app.click_at(804, 62)  # 全库同步按钮只有图标
    index = '/Venera/_venera/library-index.json'
    app.wait_until(lambda: '本機章節漫畫' in world.files.get(index, b'').decode(), '上传到 NAS', 60)
    app.kill()
    # 第二台设备：同一个漫画源和 NAS，没有任何漫画。
    shutil.rmtree(app.data / 'local')
    for name in ('local.db', 'history.db', 'downloading_tasks.json'):
        (app.data / name).unlink()
    opened(app)
    expect_library(app, 0, 0)
    go(app, 'NAS')
    app.tap('本機章節漫畫')
    app.tap('下载到本地')
    app.wait_until(lambda: len(list((app.data / 'local').rglob('*.png'))) == 10, '从 NAS 下载', 60)
    world.close()
    restart(app)
    expect_library(app, 0, 1)
    app.tap('本地')
    app.tap('本機章節漫畫')
    expect_colour(app, 20, '从 NAS 下载的漫画读不到')


@scenario('流程：WebDAV 上传，数据库坏了再从 WebDAV 恢复')
def webdav_flow(app, _):
    unpack(app)
    world = World()
    world.install(app)
    settings = user_settings(app)
    opened(app)
    go(app, '设置')
    app.tap('应用')
    app.tap('数据同步')
    app.wait_for('自动同步数据')
    app.click_at(436, 414)  # 单选“上传”
    app.tap('继续')
    app.wait_until(lambda: any(name.endswith('.venera') for name in world.files), '上传到 WebDAV', 30)
    app.kill()
    for name in ('history.db', 'local_favorite.db'):
        for suffix in ('-wal', '-shm'):
            (app.data / f'{name}{suffix}').unlink(missing_ok=True)
        garbage(app.data / name)
    opened(app)
    expect_notice(app, *(f'{DATA_NAMES[name]}无法读取' for name in ('history.db', 'local_favorite.db')))
    app.tap('从 WebDAV 恢复')
    app.wait_until(lambda: not notices(app), '恢复完成', 30)
    restart(app)
    expect_notice(app)
    expect_library(app)
    go(app, '收藏')
    app.wait_for('預設')
    expect_settings(app, settings)


@scenario('流程：设置结果推送，测试、保存，重开后仍在')
def webhook_flow(app, _):
    received = []

    class Hook(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            received.append(json.loads(self.rfile.read(int(self.headers['Content-Length']))))
            self.send_response(204)
            self.end_headers()

        def log_message(self, *_):
            pass

    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Hook)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f'http://127.0.0.1:{server.server_port}/hook'
    unpack(app)
    before = user_settings(app)
    opened(app)
    app.tap('定时任务')
    app.wait_for('空闲')
    time.sleep(1)  # 换页动画还没结束时会按不到
    app.click_at(802, 62)  # 铃铛；Linux 读不到这类图标的提示文字
    app.wait_for('任务失败')
    app.click_at(450, 197)  # 地址栏
    app.type(url)
    app.tap('任务成功')
    app.tap('测试')
    app.wait_until(lambda: received, '收到测试通知')
    check(received[0]['event'] == 'test', f'收到的内容：{received[0]}')
    app.tap('保存')

    def saved():
        value = json.loads((app.data / 'appdata.json').read_text())['settings'].get('taskNotifyWebhook')
        return value and value['url'] == url and set(value['events']) == {
            'taskFailed', 'taskSucceeded', 'updatesFound'}
    app.wait_until(saved, '设置写入文件')
    check('taskNotifyWebhook' not in json.loads((app.data / 'syncdata.json').read_text())['settings'],
          '地址里有密钥，不能进入同步的设置')
    restart(app)
    check(saved(), '重开后推送设置不见了')
    expect_settings(app, before)


@scenario('流程：导出应用数据，再导入到新装的 App')
def export_flow(app, _):
    unpack(app)
    before = user_settings(app)
    opened(app)
    go(app, '设置')
    app.tap('应用')
    app.tap('导出应用数据')
    time.sleep(4)  # 系统的文件窗口，读不到内容，只能按位置
    app.click_screen(1047, 771)  # 保存到个人文件夹，缺省名称 data.venera
    app.wait_until(lambda: (app.home / 'data.venera').exists(), '导出的文件')
    app.wait_until(lambda: not list(app.cache.glob('*.venera')), '缓存里的暂存档删掉')
    app.wait_for('导入应用数据')
    time.sleep(1)
    app.kill()
    for name in ('history.db', 'local_favorite.db', 'appdata.json', 'appdata.json.bak'):
        for suffix in ('', '-wal', '-shm'):
            (app.data / f'{name}{suffix}').unlink(missing_ok=True)
    (app.data / 'appdata.json').write_text(json.dumps({'settings': {'language': 'zh-CN'}, 'searchHistory': []}))
    opened(app)
    expect_library(app, 0, 2)
    go(app, '设置')
    app.tap('应用')
    app.tap('导入应用数据')
    time.sleep(4)
    app.click_screen(250, 55)  # “最近使用”的第一个，就是刚才导出的文件
    app.click_screen(1047, 771)
    app.wait_until(lambda: user_settings(app)['followUpdatesFolder'], '导入完成')
    time.sleep(1)
    go(app, '主页')
    expect_library(app)
    # NAS 与 WebDAV 连线只属于原来的装置，不跟着导入。
    expect_settings(app, before | {'nasConnections': [], 'defaultNasConnectionId': None, 'webdav': []})


# --- 磁盘、文件夹、网络 -----------------------------------------------------

@scenario('磁盘满：数据与缓存都写不进去')
def disk_full(app, _):
    """需要能挂载 tmpfs；在用户命名空间里也行。"""
    size = '3m'
    if subprocess.run(['mount', '-t', 'tmpfs', '-o', f'size={size}', 'tmpfs', str(app.home)],
                      capture_output=True).returncode:
        return '这台机器不能挂载 tmpfs'
    app.data.mkdir(parents=True)
    unpack(app)
    before = {name: (app.data / name).read_bytes() for name in ('appdata.json', 'local.db')}
    filler = app.home / 'filler'
    with open(filler, 'wb', buffering=0) as out:
        try:
            while True:
                out.write(b'\0' * 4096)
        except OSError:
            pass
    opened(app)
    app.wait_for('存储空间已满。请清出空间，然后重启 App。')
    visit_every_page(app)
    app.close()
    filler.unlink()
    for name, data in before.items():
        check((app.data / name).stat().st_size > 0, f'磁盘满之后 {name} 变成空档')
    opened(app)
    expect_library(app)
    expect_notice(app)


@scenario('文件夹：自选的漫画文件夹不见了，接回来后要恢复')
def library_missing(app, _):
    unpack(app)
    external = app.home / '外置硬盘' / '漫画'
    external.parent.mkdir()
    shutil.move(app.data / 'local', external)
    (app.data / 'local_path').write_text(str(external))
    opened(app)
    expect_library(app)
    app.close()
    away = external.with_name('拔掉')
    external.rename(away)
    opened(app)
    visit_every_page(app)
    app.close()
    away.rename(external)
    opened(app)
    app.tap('本地')
    app.tap('本機章節漫畫')
    expect_colour(app, 60, '文件夹接回来后读不到漫画')


@scenario('网络：NAS 与 WebDAV 接受连接但不回应')
def hanging_nas(app, _):
    unpack(app)
    silent = socket.socket()
    silent.bind(('127.0.0.1', 0))
    silent.listen(50)
    address = f'http://127.0.0.1:{silent.getsockname()[1]}'
    path = app.data / 'appdata.json'
    path.write_text(path.read_text().replace('http://127.0.0.1:9', address))
    opened(app)
    expect_library(app)
    visit_every_page(app)
    app.close()


# --- 运行 -------------------------------------------------------------------

def run_one(options):
    """在 xvfb 与 dbus 里面跑单一情境，把结果印成一行 JSON。"""
    app = App(options.executable, tempfile.mkdtemp(prefix='venera-gui-'))
    manager = subprocess.Popen(['openbox'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    began = time.monotonic()
    result = {'name': options.worker, 'state': 'passed'}
    try:
        skipped = SCENARIOS[options.worker](app, options)
        if skipped:
            result.update(state='skipped', detail=skipped)
        elif app.errors():
            result.update(state='failed', detail='日志有未处理的例外：' + app.errors()[0][:600])
    except Exception as error:  # noqa: BLE001 任何失败都要回报，不能让整批中断
        detail = str(error) if isinstance(error, GuiError) else traceback.format_exc()
        result.update(state='failed', detail=detail)
    if result['state'] == 'failed' and options.keep:
        app.screenshot(app.home / 'screenshot.png')
    app.kill()
    manager.terminate()
    home = app.home
    if result['state'] == 'failed' and options.keep:
        target = pathlib.Path(options.keep) / options.worker.replace('/', '_')
        shutil.rmtree(target, ignore_errors=True)
        shutil.copytree(home, target, ignore=shutil.ignore_patterns('mesa_shader_cache', 'at-spi2-socket*'))
        result['kept'] = str(target)
    subprocess.run(['umount', '-l', str(home)], capture_output=True)  # 磁盘满情境挂的
    shutil.rmtree(home, ignore_errors=True)
    result['seconds'] = round(time.monotonic() - began, 1)
    print('RESULT ' + json.dumps(result, ensure_ascii=False), flush=True)


BUS_CONFIG = """<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:tmpdir=/tmp</listen>
  <servicedir>{services}</servicedir>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
"""


def write_bus_config(folder):
    """只提供无障碍服务的 D-Bus。缺省设置会为每个情境启动 xdg-document-portal，
    它们结束不掉、又各自挂载同一个 FUSE 文件夹，累积几十个后 App 会卡住。"""
    services = folder / 'services'
    services.mkdir()
    shutil.copy('/usr/share/dbus-1/services/org.a11y.Bus.service', services)
    config = folder / 'session.conf'
    config.write_text(BUS_CONFIG.format(services=services))
    return str(config)


def free_displays():
    """自己分配屏幕编号：同时跑很多个 xvfb-run -a 会抢到同一个。跳过别的程序或另一批测试在用的。"""
    first = 200
    while any(pathlib.Path(f'/tmp/.X{first + index}-lock').exists() for index in range(len(SCENARIOS))):
        first += len(SCENARIOS)
    return first


def launch(name, options):
    display = str(options.first_display + list(SCENARIOS).index(name))
    command = ['xvfb-run', '-n', display, '-s', '-screen 0 1280x800x24', 'dbus-run-session', '--config-file', options.bus_config, '--',
               options.python, sys.argv[0], '--worker', name, '--executable', options.executable]
    if options.previous_executable:
        command += ['--previous-executable', options.previous_executable]
    if options.keep:
        command += ['--keep', options.keep]
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               text=True, start_new_session=True)
    try:
        output, _ = process.communicate(timeout=240)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)  # 连同它的屏幕和 App 一起结束
        return {'name': name, 'state': 'failed', 'detail': '240 秒内没有跑完', 'seconds': 240}
    for line in output.splitlines():
        if line.startswith('RESULT '):
            return json.loads(line.removeprefix('RESULT '))
    return {'name': name, 'state': 'failed', 'seconds': 0,
            'detail': '测试程序自己出错：' + output[-1500:]}


def find_python():
    """python3-pyatspi 只装给系统的 Python，不一定是 PATH 里那一个。"""
    for candidate in (sys.executable, '/usr/bin/python3', *sorted(map(str, pathlib.Path('/usr/bin').glob('python3.??')))):
        code = "import gi; gi.require_version('Atspi', '2.0'); from gi.repository import Atspi"
        if subprocess.run([candidate, '-c', code], capture_output=True).returncode == 0:
            return candidate
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--executable', required=True)
    parser.add_argument('--previous-executable')
    parser.add_argument('--only', action='append')
    parser.add_argument('--report')
    parser.add_argument('--keep')
    parser.add_argument('--jobs', type=int, default=os.cpu_count() or 2)
    parser.add_argument('--worker', help=argparse.SUPPRESS)
    options = parser.parse_args()
    if options.worker:
        return run_one(options)

    missing = [tool for tool in ('xvfb-run', 'dbus-run-session', 'openbox', 'xdotool', 'import')
               if not shutil.which(tool)]
    options.python = find_python()
    if missing or not options.python:
        sys.exit('缺少工具。Ubuntu 上运行：apt install xvfb dbus-x11 openbox xdotool imagemagick '
                 'python3-pyatspi at-spi2-core\n缺：' + ', '.join(missing or ['python3-pyatspi']))
    options.executable = str(pathlib.Path(options.executable).resolve())
    names = [n for n in SCENARIOS if not options.only or any(text in n for text in options.only)]
    results = []
    shared = tempfile.TemporaryDirectory(prefix='venera-gui-bus-')
    options.bus_config = write_bus_config(pathlib.Path(shared.name))
    options.first_display = free_displays()
    with shared, concurrent.futures.ThreadPoolExecutor(options.jobs) as pool:
        for result in pool.map(lambda name: launch(name, options), names):
            results.append(result)
            mark = {'passed': '通过', 'failed': '失败', 'skipped': '略过'}[result['state']]
            print(f"[{mark}] {result['name']}（{result['seconds']} 秒）", flush=True)
            if result.get('detail'):
                print('       ' + result['detail'].replace('\n', '\n       '), flush=True)
    failed = [r for r in results if r['state'] == 'failed']
    skipped = [r for r in results if r['state'] == 'skipped']
    print(f'\n共 {len(results)} 项：{len(results) - len(failed) - len(skipped)} 通过，'
          f'{len(failed)} 失败，{len(skipped)} 略过')
    if options.report:
        pathlib.Path(options.report).write_text(json.dumps(results, ensure_ascii=False, indent=2))
    return 1 if failed or not results else 0


if __name__ == '__main__':
    sys.exit(main())
