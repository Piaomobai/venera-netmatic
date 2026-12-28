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
import contextlib
import fcntl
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
import zipfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from gui_driver import App, GuiError
from gui_world import World, png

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
    '发现': ('没有探索页面', 'No Explore Pages', 'Multi'),
    '分类': ('没有分类页面', 'No Category Pages', 'Cats'),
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
SOURCE_TYPE = 665936411  # 旧数据里的漫画源 upgrade_fixture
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
        app.wait_until(lambda: folder in app.texts(), f'收藏夹 {folder!r}', detail=lambda: f'画面有 {app.texts()}')
    go(app, '主页')
    app.wait_until(lambda: any('已配置 1 个任务' in text for text in app.texts()), '定时任务')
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


@scenario('阅读器：连续模式按方向键能换到下一章、上一章')
def continuous_arrows(app, _):
    unpack(app)
    path = app.data / 'appdata.json'
    data = json.loads(path.read_text())
    data['settings']['readerMode'] = 'continuousTopToBottom'
    path.write_text(json.dumps(data))
    (app.data / 'appdata.json.bak').unlink(missing_ok=True)
    opened(app)

    def read(key, chapter):
        app.tap('本地')
        app.tap('本機章節漫畫')
        time.sleep(1)
        for _ in range(8):  # 每按一次滚四分之一屏；到章末（章首）再按才换章
            app.key(key)
        app.key('Escape')
        app.key('Escape')
        app.wait_for(*HOME)
        progress = query(app, 'history.db', "SELECT ep FROM history WHERE id = 'local-chapters'")
        check(progress == [(chapter,)], f'按 {key} 后应在第 {chapter} 个章节，实际 {progress}')

    read('Down', 3)  # 旧资料停在第 2 章最后一页，第 3 章是最后一章
    read('Up', 2)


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


def downloaded_library(app):
    """两本导入的漫画（甲、乙）和一本从漫画源下载的（丙）。

    编号有空缺、书名与文件夹同名，跟删过几本、用过一阵子的书库一样。丙放在 App 下载时用的
    「漫画源/作者/书名」里。
    """
    unpack(app)
    local, source = app.data / 'local', 'Upgrade Fixture/作者/丙'
    (local / 'chapters').rename(local / '甲')
    (local / 'single').rename(local / '乙')
    put_images(local / source, 'cover.png', '1.png', '2.png', red=200)
    put_images(local / '乙', '5.png', red=230)  # 颜色与甲的每一页都不同，才看得出打开的是哪一本
    with contextlib.closing(sqlite3.connect(app.data / 'local.db')) as db, db:
        db.execute("update comics set id = '2', title = '甲', directory = '甲' where id = 'local-chapters'")
        db.execute("update comics set id = '7', title = '乙', directory = '乙' where id = 'local-single'")
        db.execute('insert into comics (id, title, subtitle, tags, directory, chapters, cover, comic_type,'
                   " downloadedChapters, created_at, source_key) values ('net-1', '丙', '作者', '[]', ?, 'null',"
                   " 'cover.png', ?, '[]', 1793664000000, 'upgrade_fixture')", (source, SOURCE_TYPE))
    with contextlib.closing(sqlite3.connect(app.data / 'history.db')) as db, db:
        db.execute("update history set id = '2', title = '甲' where id = 'local-chapters'")
        db.execute("update history set title = '丙', ep = 1, page = 1 where id = 'net-1'")
        db.execute('insert into history (id, title, subtitle, cover, time, type, ep, page, readEpisode, max_page)'
                   " values ('7', '乙', '', '', 1793404800000, 0, 0, 5, '', 12)")
    with contextlib.closing(sqlite3.connect(app.data / 'local_favorite.db')) as db, db:
        db.execute("update 預設 set id = '2', name = '甲' where id = 'local-chapters'")
        for folder in ('預設', '追更'):
            db.execute(f"update {folder} set name = '丙' where id = 'net-1'")
        db.execute("insert into 預設 (id, name, author, type, tags, cover_path, time, display_order, translated_tags)"
                   " values ('7', '乙', '', 0, '', '', '2026-11-03 00:00:00', 3, '')")


def owners(app, database, table):
    """收藏或历史里每一本，在书库中对应到哪个文件夹。"""
    name = 'title' if database == 'history.db' else 'name'
    folders = {(number, kind): folder for number, kind, folder in
               query(app, 'local.db', 'select id, comic_type, directory from comics')}
    return {title: folders.get((number, kind), '书库里没有')
            for title, number, kind in query(app, database, f'select {name}, id, type from "{table}"')}


@scenario('损坏：书库记录坏了，找回漫画后，收藏与历史仍指向原来那本')
def restore_library_keeps_links(app, _):
    downloaded_library(app)
    expected = {'甲': '甲', '乙': '乙', '丙': 'Upgrade Fixture/作者/丙'}
    tables = (('local_favorite.db', '預設'), ('history.db', 'history'))
    check(all(owners(app, *table) == expected for table in tables), '测试资料本身不对')
    garbage(app.data / 'local.db')
    opened(app)
    app.tap('恢复本地下载')
    app.wait_until(lambda: count(app, '本地', 'Local') == 3, '三部漫画回到书库')
    app.tap('历史')
    app.tap('[12P]乙')
    expect_colour(app, 230, '从历史打开的不是乙的第 5 页')
    app.key('Escape')
    app.key('Escape')
    go(app, '收藏')
    app.tap('預設')
    app.tap('乙')
    expect_colour(app, 230, '从收藏打开的不是乙的第 5 页')
    app.key('Escape')
    app.key('Escape')
    # 阅读会更新历史，所以重开后再逐本核对收藏与历史指到哪个文件夹。
    restart(app)
    for database, table in tables:
        found = owners(app, database, table)
        check(found == expected, f'{database} 指到的漫画不对：{found}')


@scenario('损坏：正常用过再坏掉，找回的漫画和原来一模一样，删掉的不回来')
def restore_library_from_record(app, _):
    """App 平时会把书库另记在 local_index.db，坏掉时照它找回；同名的、放在别处的也分得清。"""
    downloaded_library(app)
    outside = app.home / '别处/丁'
    put_images(outside, 'cover.png', '1.png')
    put_images(app.data / 'local/甲(1)', 'cover.png', '1.png')
    put_images(app.data / 'local/删掉的', 'cover.png', '1.png')
    with contextlib.closing(sqlite3.connect(app.data / 'local.db')) as db, db:
        for number, title, folder in (('9', '丁', str(outside)), ('11', '甲', '甲(1)'), ('12', '删掉的', '删掉的')):
            db.execute('insert into comics (id, title, subtitle, tags, directory, chapters, cover, comic_type,'
                       " downloadedChapters, created_at) values (?, ?, '', '[]', ?, 'null', 'cover.png', 0, '[]', ?)",
                       (number, title, folder, 1793577600000 + int(number)))
    opened(app)
    app.tap('本地')
    app.long_press('删掉的')
    app.click_at(874, 62)  # 右上角的更多
    app.tap('删除')
    app.wait_for('同时删除磁盘上的文件')
    app.tap('确认')
    app.wait_until(lambda: not (app.data / 'local/删掉的').exists(), '文件夹删掉')
    app.close()
    columns = 'id, title, subtitle, tags, directory, chapters, cover, comic_type, downloadedChapters, created_at'
    everything = f'select {columns} from comics order by comic_type, id'
    before = query(app, 'local.db', everything)
    check(len(before) == 5, f'损坏前应有 5 本：{before}')
    garbage(app.data / 'local.db')
    opened(app)
    app.tap('恢复本地下载')
    app.wait_until(lambda: count(app, '本地', 'Local') == 5, '五部漫画回到书库')
    restart(app)
    after = query(app, 'local.db', everything)
    check(after == before, f'找回的与原来不同：{set(before) ^ set(after)}')


def damaged_record(how):
    def run(app, _):
        downloaded_library(app)
        opened(app)
        app.close()
        record = app.data / 'local_index.db'
        entries = 'select * from comics order by comic_type, id'

        def spoil():
            for suffix in ('-wal', '-shm'):
                pathlib.Path(f'{record}{suffix}').unlink(missing_ok=True)
            how(record)

        def read_record():  # 关掉时 WAL 里的内容并入主文件，之后才能只弄坏主文件
            with contextlib.closing(sqlite3.connect(record)) as db:
                return db.execute(entries).fetchall()

        good = read_record()
        check(len(good) == 3, f'书库的备用记录应有 3 本：{good}')
        spoil()
        opened(app)
        visit_every_page(app)
        expect_notice(app)
        restart(app)
        check(read_record() == good, '备用记录坏了以后没有重新写好')
        # 两个一起坏，也要能打开并找回漫画。
        app.close()
        spoil()
        garbage(app.data / 'local.db')
        opened(app)
        app.tap('恢复本地下载')
        app.wait_until(lambda: count(app, '本地', 'Local') == 3, '三部漫画回到书库')
    return run


for _kind, _how in {'乱码': garbage, '空文件': empty, '写到一半': half,
                    '别的表结构': other_schema, '中间页损坏': one_bad_page}.items():
    SCENARIOS[f'损坏：local_index.db（{_kind}），以及和书库一起坏'] = damaged_record(_how)


@scenario('损坏：找回漫画时有两本同名，分不清就不能指到另一本')
def restore_library_same_title(app, _):
    unpack(app)
    # 书名相同时，第二本的文件夹会加上编号；用作者分辨收藏里的哪一笔是哪一本。
    books = {'作者一': ('2', '同名'), '作者二': ('3', '同名(1)')}
    for database, table in (('local.db', 'comics'), ('history.db', 'history'), ('local_favorite.db', '預設')):
        with contextlib.closing(sqlite3.connect(app.data / database)) as db, db:
            db.execute(f'delete from "{table}"')
    for order, (author, (number, folder)) in enumerate(books.items()):
        put_images(app.data / 'local' / folder, 'cover.png', '1.png')
        with contextlib.closing(sqlite3.connect(app.data / 'local_favorite.db')) as db, db:
            db.execute('insert into 預設 (id, name, author, type, tags, cover_path, time, display_order,'
                       " translated_tags) values (?, '同名', ?, 0, '', '', '2026-11-03 00:00:00', ?, '')",
                       (number, author, order))
    garbage(app.data / 'local.db')
    opened(app)
    app.tap('恢复本地下载')
    app.wait_until(lambda: count(app, '本地', 'Local') == 4, '四部漫画回到书库')
    folders = dict(query(app, 'local.db', 'select id, directory from comics where comic_type = 0'))
    for author, number in query(app, 'local_favorite.db', 'select author, id from 預設'):
        found = folders.get(number)
        check(found in (None, books[author][1]), f'{author} 的收藏指到了 {found}，应是 {books[author][1]}')


@scenario('损坏：设定坏了也没有备份时，没坏的 implicitData.json 不受影响')
def damaged_settings_keep_other_file(app, _):
    unpack(app)
    path = app.data / 'implicitData.json'
    kept = {'local_sort': 'time_desc', 'local_group_by_source': False}
    path.write_text(json.dumps(json.loads(path.read_text()) | kept))
    garbage(app.data / 'appdata.json')
    (app.data / 'appdata.json.bak').unlink()
    opened(app)
    visit_every_page(app)
    restart(app)
    now = json.loads(path.read_text())
    check({key: now.get(key) for key in kept} == kept, f'被改成了 {now}')


@scenario('历史：从阅读器返回后，列表显示刚读到的页')
def history_list_follows_reading(app, _):
    unpack(app)
    opened(app)
    app.tap('历史')
    app.wait_for('第 2 章 - 第 3 页')
    app.tap('本機章節漫畫', '[3P]本機章節漫畫')
    expect_colour(app, 60, '没有接着上次的第 3 页')
    # 一页看一会儿再翻：每一页都会存一次进度，列表要跟到最后一页。
    for red in (40, 20):
        app.key('Left')
        expect_colour(app, red, f'往回翻没有到第 {red // 20} 页')
        time.sleep(1.5)
    app.key('Escape')
    app.wait_for('第 2 章 - 第 1 页', timeout=5)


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


@scenario('被其他程序锁住：local_index.db，放开后记录会补齐')
def locked_record(app, _):
    with_more_comics(app)
    opened(app)
    app.close()
    db = sqlite3.connect(app.data / 'local_index.db', isolation_level=None)
    try:
        db.execute('PRAGMA locking_mode = EXCLUSIVE')
        db.execute('BEGIN EXCLUSIVE')
        opened(app, timeout=30)
        expect_library(app, 2, 4)
        expect_notice(app)
        app.tap('本地')
        app.long_press('第三本')
        app.click_at(874, 62)  # 右上角的更多
        app.tap('删除')
        app.tap('确认')
        app.wait_until(lambda: '第三本' not in library(app), '占用期间也能删漫画')
        app.close()
    finally:
        db.close()
    opened(app)
    app.close()
    titles = {title for title, in query(app, 'local_index.db', 'select title from comics')}
    # 占用期间删掉的那本，文件夹已经没有了，留在记录里也不会被找回来。
    check(titles - {'第三本'} == {'本機章節漫畫', '本機單本', '第四本'}, f'记录里是 {titles}')
    garbage(app.data / 'local.db')
    opened(app)
    app.tap('恢复本地下载')
    app.wait_until(lambda: count(app, '本地', 'Local') == 3, '三部漫画回到书库')
    check('第三本' not in library(app), '删掉的漫画又回来了')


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
    app.wait_until(app.dialogs, '文件窗口', timeout=20)  # 系统的窗口，读不到内容，只能按位置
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
    app.wait_until(app.dialogs, '文件窗口', timeout=20)
    app.click_screen(250, 55)  # “最近使用”的第一个，就是刚才导出的文件
    app.click_screen(1047, 771)
    app.wait_until(lambda: user_settings(app)['followUpdatesFolder'], '导入完成')
    time.sleep(1)
    go(app, '主页')
    expect_library(app)
    # NAS 与 WebDAV 连线只属于原来的装置，不跟着导入。
    expect_settings(app, before | {'nasConnections': [], 'defaultNasConnectionId': None, 'webdav': []})


# --- 导入与删除 ---------------------------------------------------------------

def unpack_library(app):
    """旧资料里本地漫画的编号是文字；真正的 App 只会用数字，导入时要靠它算出下一个编号。"""
    unpack(app)
    for number, old in (('1', 'local-chapters'), ('2', 'local-single')):
        for database, table in (('local.db', 'comics'), ('history.db', 'history'), ('local_favorite.db', '預設')):
            with contextlib.closing(sqlite3.connect(app.data / database)) as db, db:
                db.execute(f'update "{table}" set id = ? where id = ?', (number, old))


def put_images(folder, *names, red=20):
    for name in names:
        (folder / name).parent.mkdir(parents=True, exist_ok=True)
        (folder / name).write_bytes(png(red, 120, 255 - red))


def pick(app, name):
    """在系统的文件窗口里选个人文件夹下的 name。读不到窗口内容，只能按位置：文件夹在前，各自按名称排。"""
    app.wait_until(app.dialogs, '文件窗口', timeout=20)
    [dialog] = app.dialogs()
    shown = sorted((entry for entry in app.home.iterdir() if entry.is_dir() or entry.suffix in ('.db', '.cbz')),
                   key=lambda entry: (entry.is_file(), entry.name))
    app.click_screen(57, 79)  # 个人文件夹
    app.click_screen(250, 103 + 23 * [entry.name for entry in shown].index(name))
    app.click_screen(1047, 771)
    app.wait_until(lambda: dialog not in app.dialogs(), f'文件窗口选好 {name} 后关闭')


def import_from(app, method, *names):
    """从主页的“导入”选一种方式，在依序跳出的文件窗口里选 names。"""
    go(app, '主页')
    app.tap('导入')
    app.tap(method)
    app.tap('选择')
    for name in names:
        pick(app, name)


def library(app):
    """书库里的 {书名: 文件夹}。"""
    root = pathlib.Path((app.data / 'local_path').read_text()) if (app.data / 'local_path').exists() else app.data / 'local'
    return {title: root / folder for title, folder in query(app, 'local.db', 'select title, directory from comics')}


def images_in(folder):
    return sorted(str(path.relative_to(folder)) for path in folder.rglob('*.png'))


@scenario('导入：单个与多个漫画文件夹，其中有不是漫画的')
def import_folders(app, _):
    unpack_library(app)
    put_images(app.home / '0單本 中文', '1.png', '2.png', '10.png')
    many = app.home / '1多本'
    put_images(many / '分章 漫畫', '第1話/1.png', '第1話/2.png', '第2話/1.png')
    put_images(many / "無章 'quotes' 100%", '1.png', '2.png')
    (many / '不是漫畫').mkdir()
    (many / '不是漫畫/readme.txt').write_text('no images')
    opened(app)
    import_from(app, '单个漫画', '0單本 中文')
    app.wait_until(lambda: len(library(app)) == 3, '导入单个漫画')
    import_from(app, '多个漫画', '1多本')
    app.wait_until(lambda: len(library(app)) == 5, '导入多个漫画')
    found = library(app)
    for title, names in {'0單本 中文': ['1.png', '10.png', '2.png'],
                         '分章 漫畫': ['第1話/1.png', '第1話/2.png', '第2話/1.png'],
                         "無章 'quotes' 100%": ['1.png', '2.png']}.items():
        check(found[title].is_relative_to(app.data), f'{title} 没有复制进书库：{found[title]}')
        check(images_in(found[title]) == names, f'{title} 的图片：{images_in(found[title])}')
    check(len(images_in(app.home / '0單本 中文')) == 3 and len(images_in(many)) == 5, '原来的文件夹少了文件')
    restart(app)
    expect_library(app, 2, 5)
    app.tap('本地')
    app.tap('分章 漫畫')
    expect_colour(app, 20, '导入的漫画读不到')


def ehviewer_export(app):
    """EhViewer 导出的资料：一本在标签「稍後看」，一本没有标签，一本没下载完。"""
    put_images(app.home / '0eh/1-gallery', '1.png', '2.png')
    put_images(app.home / '0eh/2-gallery', '1.png')
    put_images(app.home / '0eh/3-unfinished', '1.png')
    db = sqlite3.connect(app.home / 'export.db')
    db.executescript("""
        CREATE TABLE DOWNLOAD_LABELS (LABEL TEXT, TIME INTEGER);
        CREATE TABLE DOWNLOAD_DIRNAME (GID INTEGER, DIRNAME TEXT);
        CREATE TABLE DOWNLOADS (GID INTEGER, TITLE TEXT, TITLE_JPN TEXT, TIME INTEGER, CATEGORY INTEGER,
                                LABEL TEXT, STATE INTEGER);
        INSERT INTO DOWNLOAD_LABELS VALUES ('稍後看', 1);
        INSERT INTO DOWNLOAD_DIRNAME VALUES (1, '1-gallery'), (2, '2-gallery'), (3, '3-unfinished');
        INSERT INTO DOWNLOADS VALUES (1, 'Eh One', '日文名', 0, 4, '稍後看', 3), (2, 'Eh Two', NULL, 0, 2, NULL, 3),
                                     (3, 'Eh Three', '', 0, 2, NULL, 1);""")
    db.close()


@scenario('导入：EhViewer 的下载，分标签放进收藏')
def import_ehviewer(app, _):
    unpack_library(app)
    ehviewer_export(app)
    opened(app)
    import_from(app, 'EhViewer下载', 'export.db', '0eh')
    app.wait_until(lambda: len(library(app)) == 4, '导入 EhViewer 的下载')
    found = library(app)
    check(images_in(found['日文名']) == ['1.png', '2.png'] and images_in(found['Eh Two']) == ['1.png'],
          f'导入的图片不对：{found}')
    for folder, title in (('(EhViewer)稍後看', '日文名'), ('(EhViewer)默认', 'Eh Two')):
        rows = query(app, 'local_favorite.db', f'select name from "{folder}"')
        check(rows == [(title,)], f'收藏夹 {folder} 里是 {rows}')
    restart(app)
    expect_library(app, 2, 4)


@scenario('导入：一批归档文件，其中一个是坏的')
def import_archives(app, _):
    unpack_library(app)
    folder = app.home / '0归档'
    folder.mkdir()
    for title in ('第一本', '第二本'):
        with zipfile.ZipFile(folder / f'{title}.cbz', 'w') as archive:
            for page in (1, 2, 10):
                archive.writestr(f'{page}.png', png(20 * page, 120, 255 - 20 * page))
    (folder / '坏的.cbz').write_bytes(b'not a zip')
    opened(app)
    import_from(app, '多个归档文件', '0归档')
    app.wait_until(lambda: len(library(app)) == 4, '导入两个好的归档文件')
    found = library(app)
    for title in ('第一本', '第二本'):
        check(len([name for name in images_in(found[title]) if 'cover' not in name]) == 3,
              f'{title} 的图片：{images_in(found[title])}')
    check(len(list(folder.iterdir())) == 3, '原来的归档文件少了')
    restart(app)
    expect_library(app, 2, 4)
    app.tap('本地')
    app.tap('第一本')
    expect_colour(app, 20, '导入的归档文件读不到')


@contextlib.contextmanager
def unreadable(app, *paths):
    """让 App 读不了这些文件夹或文件。"""
    if os.geteuid() == 0:
        # root 不受权限限制，要拿掉这个特权才测得到。
        wrapper = app.home / 'app.sh'
        wrapper.write_text('#!/bin/sh\nexec setpriv --bounding-set=-dac_override,-dac_read_search '
                           f'--inh-caps=-dac_override,-dac_read_search "{app.executable}"\n')
        wrapper.chmod(0o755)
        app.executable = str(wrapper)
    for path in paths:
        path.chmod(0)
    try:
        yield
    finally:
        for path in paths:
            path.chmod(0o755)


@scenario('导入：多个漫画里有两本没有权限，其他的照样导入')
def import_unreadable(app, _):
    unpack_library(app)
    many = app.home / '0多本'
    for name in ('甲', '乙', '丙', '丁'):
        put_images(many / name, '1.png')
    put_images(many / '打不开/第1話', '1.png')
    put_images(many / '复制不了', '1.png', '2.png')
    with unreadable(app, many / '打不开/第1話', many / '复制不了/2.png'):
        opened(app)
        import_from(app, '多个漫画', '0多本')
        app.wait_until(lambda: set('甲乙丙丁') <= set(library(app)), '导入其他四本')
        check(not (app.data / 'local/复制不了').exists(), '复制到一半的文件夹留下来了')


@scenario('导入：EhViewer 的下载有一本没有权限，其他的照样导入')
def import_ehviewer_unreadable(app, _):
    unpack_library(app)
    ehviewer_export(app)
    with unreadable(app, app.home / '0eh/1-gallery'):
        opened(app)
        import_from(app, 'EhViewer下载', 'export.db', '0eh')
        app.wait_until(lambda: 'Eh Two' in library(app), '导入另一本')
        app.wait_for('1 本漫画导入失败')


@scenario('导入：EhViewer 的下载有一本文件夹不见了，要说明少了一本')
def import_ehviewer_missing(app, _):
    unpack_library(app)
    ehviewer_export(app)
    shutil.rmtree(app.home / '0eh/1-gallery')
    opened(app)
    import_from(app, 'EhViewer下载', 'export.db', '0eh')
    app.wait_for('1 本漫画导入失败')
    check(set(library(app)) == {'本機章節漫畫', '本機單本', 'Eh Two'}, f'书库里是 {set(library(app))}')


def with_more_comics(app):
    """旧资料的两本，再加没有章节的第三本、第四本。"""
    unpack_library(app)
    with contextlib.closing(sqlite3.connect(app.data / 'local.db')) as db, db:
        for number, title in ((3, '第三本'), (4, '第四本')):
            put_images(app.data / 'local' / title, 'cover.png', '1.png')
            db.execute('insert into comics (id, title, subtitle, tags, directory, chapters, cover, comic_type,'
                       " downloadedChapters, created_at) values (?, ?, '', '[]', ?, 'null', 'cover.png', 0, '[]', ?)",
                       (str(number), title, title, 1793577600000 + number))


@scenario('删除：在本地页多选删除，收藏与历史一起清掉，没选的不受影响')
def delete_selected(app, _):
    with_more_comics(app)
    opened(app)
    expect_library(app, 2, 4)
    app.tap('本地')
    app.long_press('本機章節漫畫')
    app.tap('第三本')
    app.click_at(874, 62)  # 右上角的更多
    app.tap('删除')
    app.wait_for('同时删除磁盘上的文件')
    app.tap('确认')
    app.wait_until(lambda: set(library(app)) == {'本機單本', '第四本'}, '两本从书库移除')
    local = app.data / 'local'
    app.wait_until(lambda: sorted(entry.name for entry in local.iterdir()) == ['single', '第四本'], '两本的文件夹删掉')
    check(len(images_in(local / 'single')) == 13, f'没选的漫画少了图片：{images_in(local / "single")}')
    check(query(app, 'history.db', 'select id from history') == [('net-1',)], '历史没有跟着删，或多删了')
    check(query(app, 'local_favorite.db', 'select id from "預設"') == [('net-1',)], '收藏没有跟着删，或多删了')
    # 只从书库移除，文件留着。
    app.long_press('第四本')
    app.click_at(874, 62)
    app.tap('删除')
    app.tap('同时删除磁盘上的文件')
    app.tap('确认')
    app.wait_until(lambda: set(library(app)) == {'本機單本'}, '第四本从书库移除')
    restart(app)
    expect_library(app, 1, 1)
    check(len(images_in(local / '第四本')) == 2, '选了保留文件，文件却不见了')


@scenario('删除：只删一个章节，再在文件管理全选删除')
def delete_chapter_then_all(app, _):
    with_more_comics(app)
    opened(app)
    app.tap('本地')
    app.long_press('本機章節漫畫')
    app.click_at(874, 62)
    app.tap('删除')
    app.tap('删除章节')
    app.tap('第2章')
    app.tap('提交')
    chapters = app.data / 'local/chapters'
    app.wait_until(lambda: not (chapters / '2').exists(), '第2章的文件夹删掉')
    check(len(images_in(chapters)) == 7, f'其他章节少了图片：{images_in(chapters)}')
    check(query(app, 'local.db', 'select downloadedChapters from comics where id = 1') == [('["1","10"]',)],
          '书库里的章节不对')
    app.key('Escape')
    go(app, '文件管理')
    app.wait_for('4 部漫画')
    app.long_press('第三本')
    app.wait_for('已选择 1 项')
    app.click_at(804, 62)  # 全选
    app.wait_for('已选择 4 项')
    app.click_at(840, 62)  # 删除
    app.tap('确认')
    app.wait_until(lambda: not library(app) and not list((app.data / 'local').iterdir()), '全部删掉')
    restart(app)
    expect_library(app, 1, 0)
    app.tap('本地')
    app.wait_for('还没有本地漫画')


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


# 连网漫画源的情境另放一个文件，用同一份登记表。
sys.modules['gui_test'] = sys.modules[__name__]
import gui_online  # noqa: E402,F401  要在上面的共用函数都定义之后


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


BLOCK = 200  # 每批测试占用的屏幕编号数，要比情境多


def free_displays():
    """自己分配屏幕编号：同时跑很多个 xvfb-run -a 会抢到同一个。跳过别的程序或另一批测试在用的。"""
    first = 200
    while True:
        # 锁会一直拿到这批测试结束，同时开始的另一批就不会选到同一段编号。
        held = open(f'/tmp/venera-gui-displays-{first}.lock', 'w')
        try:
            fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
            if not any(pathlib.Path(f'/tmp/.X{first + index}-lock').exists() for index in range(BLOCK)):
                return first, held
        except BlockingIOError:
            pass
        first += BLOCK


def launch(name, options):
    display = str(options.first_display + list(SCENARIOS).index(name))
    command = ['xvfb-run', '-n', display, '-s', '-screen 0 1280x800x24 -noreset', 'dbus-run-session', '--config-file', options.bus_config, '--',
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
    options.first_display, _held = free_displays()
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
