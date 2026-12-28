"""界面测试里连网漫画源的部分：假网站在本机（gui_world.py），走真正的漫画源脚本和网络请求。

由 gui_test.py 载入，单独运行请用 `gui_test.py --only 联网`。每个情境都要核对网站真正收到了什么，
不能只看画面，否则 App 送错收藏夹、选项或章节时也会通过。
"""
import json
import shutil
import re
import subprocess
import time

from gui_test import GuiError, World, check, expect_colour, go, opened, query, restart, scenario, unpack

SOURCE = 'Upgrade Fixture'


# --- 共用操作 ---------------------------------------------------------------

def site(app, **settings):
    """旧数据加上连到假网站的漫画源，已用 alice 登录。"""
    unpack(app)
    world = World()
    world.install(app)
    if settings:
        path = app.data / 'appdata.json'
        data = json.loads(path.read_text())
        data['settings'].update(settings)
        path.write_text(json.dumps(data, ensure_ascii=False))
    opened(app)
    return world


def asked(app, world, path, times=1, timeout=10):
    """等到网站收到这个路径的请求，次数要刚好。"""
    app.wait_until(lambda: world.requests.count(path) >= times, f'网站收到 {path}', timeout,
                   lambda: f'最近收到 {[p for p in world.requests if not p.startswith("/cover")][-8:]}')
    check(world.requests.count(path) == times, f'{path} 应收到 {times} 次，实际 {world.requests.count(path)} 次')


def missing(app, *texts):
    """画面上不能有这些文本。"""
    shown = [text for text in texts if app.find(text)]
    check(not shown, f'画面上不该有 {shown}')


def shows(app, part, timeout=10):
    """等到某处文本含有 part。"""
    app.wait_until(lambda: any(part in text for text in app.texts()), f'文本「{part}」', timeout,
                   lambda: f'目前文本：{app.texts()[1:30]}')


def scroll(app, clicks=6, x=560, y=400, up=False):
    window = app.window()
    subprocess.run(['xdotool', 'windowactivate', '--sync', window,
                    'mousemove', '--window', window, str(x), str(y)], check=True)
    for _ in range(clicks):
        subprocess.run(['xdotool', 'click', '4' if up else '5'], check=True)
        time.sleep(0.1)
    app.settle()


def scroll_to(app, *texts, x=560, y=400, limit=12):
    """往下卷到看得见为止。画面外的组件不会出现在无障碍树里。"""
    for _ in range(limit):
        if app.find(*texts):
            return
        scroll(app, 3, x, y)
    app.wait_for(*texts, timeout=1)


def back(app):
    app.key('Escape')
    app.settle()


def leave_reader(app):
    """回到打开阅读器的那一页。还没离开就按座标，会变成翻页。"""
    def reading():
        return any(re.search(r' : \d+/\d+$', text, re.M) for text in app.texts())

    app.wait_until(reading, '阅读器')
    app.key('Escape')
    app.wait_until(lambda: not reading(), '离开阅读器')
    app.settle()


def fill(app, x, y, text):
    app.click_at(x, y)
    app.key('ctrl+a')
    app.type(text)


def sources(app):
    go(app, '主页')
    scroll(app)
    app.tap('漫画源')
    app.wait_for('漫画源列表')


def login(app, user, password='secret'):
    sources(app)
    scroll_to(app, '登录')
    app.tap('登录')
    app.wait_for('用户名')
    fill(app, 486, 305, user)
    fill(app, 486, 369, password)
    app.tap('继续')


def network_folder(app, folder='Folder 1'):
    """打开网络收藏夹。同名的本地收藏夹排在前面，所以要先换到网络收藏的页面。"""
    go(app, '收藏')
    app.tap(SOURCE)
    app.wait_for('新建收藏夹')
    same_name = [node for _, name, node in app.nodes() if name == folder]
    check(same_name, f'网络收藏里没有 {folder}')
    same_name[-1].do_action(0)
    app.settle()


def convert(app, folder='Folder 1'):
    """把网络收藏夹转换为本地收藏，返回里面的 (编号, 漫画源)。"""
    network_folder(app, folder)
    before = len(world_folders(app))
    app.click_at(874, 62)
    app.tap('转换为本地')
    app.wait_until(lambda: len(world_folders(app)) > before, '新的本地收藏夹')
    time.sleep(2)  # 结果的窗口会自己关掉
    back(app)
    return query(app, 'local_favorite.db', f'select id, type from "{folder}" order by display_order')


def world_folders(app):
    return query(app, 'local_favorite.db', 'select * from folder_sync')


def source_hash(app):
    """漫画源在数据库里的编号，从升级用的旧数据取得。"""
    return query(app, 'history.db', "select type from history where id = 'net-1'")[0][0]


def local_folder(app, folder='Folder 1'):
    go(app, '收藏')
    app.tap(folder)
    app.settle()


def history(app, comic):
    found = query(app, 'history.db', f"select ep, page from history where id = '{comic}'")
    return found[0] if found else None


def read_to(app, chapter, pages):
    """从详情页打开一章，往后翻 pages 页，再回详情页。"""
    scroll_to(app, chapter)
    app.tap(chapter)
    expect_colour(app, 20, f'{chapter} 第 1 页')
    for page in range(2, pages + 2):
        time.sleep(1.1)
        app.key('Right')
        expect_colour(app, 20 * page, f'{chapter} 第 {page} 页')
    time.sleep(1.1)
    leave_reader(app)


def download_all(app, comic):
    app.tap('下载')
    app.tap('本地存储')
    app.tap('确认')
    app.tap('下载全部')
    app.wait_until(lambda: query(app, 'local.db', f"select 1 from comics where id = '{comic}'"), f'{comic} 下载完成', 60)


def detail(app, title='Comic 1'):
    """从探索页打开一部漫画的详情。"""
    go(app, '发现')
    app.tap(title)
    app.wait_for('收藏')
    app.wait_for('描述')


# --- 网络收藏、本地收藏与原来的漫画源 -----------------------------------------

@scenario('联网：网络收藏转成本地收藏，仍打开原来的详情页并接着看')
def convert_favorites(app, _):
    unpack(app)
    world = World()
    world.favorites['alice']['f2'] = [f'c{n}' for n in range(21, 46)]  # 3 页
    world.install(app)
    opened(app)
    kind = source_hash(app)
    found = convert(app, 'Folder 2')
    check([row[0] for row in found] == [f'c{n}' for n in range(21, 46)], f'三页共 25 本要全部转换，实际 {found}')
    found = convert(app)
    check(found == [('c1', kind), ('c2', kind), ('c3', kind)], f'转换后应是原漫画源的 c1 到 c3，实际 {found}')
    check(('Folder 1', 'upgrade_fixture', 'f1') in world_folders(app), '本地收藏夹没有记住原来的网络收藏夹')
    local_folder(app)
    app.tap('Comic 1')
    app.wait_for('描述')
    asked(app, world, '/api/info/c1')
    read_to(app, 'Ch 2', 3)
    check(history(app, 'c1') == (2, 4), f'应记住第 2 章第 4 页，实际 {history(app, "c1")}')
    restart(app)
    local_folder(app)
    app.tap('Comic 1')
    app.wait_for('上次阅读: Ch 2 P4')
    app.tap('继续')
    expect_colour(app, 80, '没有接着看第 4 页')
    app.wait_for('Ch 2 : 4/6')
    # 网站上多收藏了一本，同步后本地也要有，原有的不能重复。
    back(app)
    back(app)
    world.favorites['alice']['f1'].append('c4')
    local_folder(app)
    app.click_at(756, 62)
    app.tap('更新')
    app.wait_until(lambda: len(query(app, 'local_favorite.db', 'select id from "Folder 1"')) == 4, '同步到新收藏的漫画')


@scenario('联网：下载后断网能看，联网后能从已下载的漫画回到原详情页接着看')
def downloaded_back_to_source(app, _):
    world = site(app)
    detail(app)
    read_to(app, 'Ch 2', 3)
    download_all(app, 'c1')
    found = query(app, 'local.db', "select comic_type, downloadedChapters from comics where id = 'c1'")
    check(found == [(source_hash(app), '["e1","e2","e3"]')], f'书库里应是原漫画源的 c1，实际 {found}')
    world.faults['.'] = 'drop'
    restart(app)
    app.tap('本地')
    app.tap('Comic 1')
    expect_colour(app, 80, '断网后没有接着看第 4 页')
    app.wait_for('Ch 2 : 4/6')
    leave_reader(app)
    # 从历史进去是详情页，网站不通时也要能读已下载的内容。
    go(app, '主页')
    app.tap('历史')
    app.tap('[6P]Comic 1')
    app.wait_for('错误')
    app.tap('阅读')
    expect_colour(app, 80, '详情页打不开时读不到已下载的内容')
    leave_reader(app)
    world.faults.clear()
    go(app, '主页')
    app.tap('本地')
    app.wait_for('Comic 1')
    app.settle()
    app.right_click(*tile_position(app))
    app.tap('详情')
    app.wait_for('上次阅读: Ch 2 P4')
    app.tap('继续')
    expect_colour(app, 80, '从详情页没有接着看第 4 页')


def tile_position(app):
    """「本地」页里排第二的漫画。"""
    return 640, 190


@scenario('联网：下载后网站新增一章，线上看过新章再从本地打开')
def read_newer_chapter_locally(app, _):
    world = site(app)
    detail(app)
    download_all(app, 'c1')
    world.added['c1'] = {'e4': 'Ch 4'}
    detail(app)
    read_to(app, 'Ch 4', 1)
    check(history(app, 'c1') == (4, 2), f'应记住第 4 章第 2 页，实际 {history(app, "c1")}')
    go(app, '主页')
    app.tap('本地')
    app.tap('Comic 1')
    time.sleep(2)
    check(not app.errors(), f'打开时出错：{app.errors()}')
    # 本地没有第 4 章，要能看到内容，不能停在空白或错误页。
    app.wait_until(lambda: any(' : ' in text for text in app.texts()), '阅读器显示章节和页数', 10,
                   lambda: f'目前文本：{app.texts()[1:20]}')


@scenario('联网：注销、换账号后，本地收藏仍是原漫画，网络收藏换成新账号')
def switch_account(app, _):
    world = site(app)
    convert(app)
    sources(app)
    scroll_to(app, '注销')
    app.tap('注销')
    scroll_to(app, '登录')
    go(app, '收藏')
    app.tap(SOURCE)
    shows(app, '尚未登录')
    # 没有登录时同步，原因要留在画面上，不能一闪而过。
    local_folder(app)
    app.click_at(756, 62)
    app.tap('更新')
    shows(app, '尚未登录')
    time.sleep(2)
    shows(app, '尚未登录', 1)
    app.tap('确定')
    app.wait_for('Comic 1')  # 关掉窗口后还在收藏夹里
    app.tap('Comic 1')
    app.wait_for('描述')
    asked(app, world, '/api/info/c1')
    login(app, 'bob', 'bad')
    shows(app, 'Wrong password')
    fill(app, 486, 369, 'secret')
    app.tap('继续')
    app.wait_for('漫画源列表')
    asked(app, world, '/api/login/bob')
    network_folder(app)
    app.wait_until(lambda: any(text.startswith('Comic 5') for text in app.texts()), 'bob 收藏的 Comic 5')
    missing(app, 'Comic 1', 'Comic 2')
    local_folder(app)
    app.wait_for('Comic 1')


@scenario('联网：删掉漫画源再装回，收藏、历史和下载仍对应原漫画')
def reinstall_source(app, _):
    world = site(app)
    world.publish()
    convert(app)
    local_folder(app)
    app.tap('Comic 1')
    app.wait_for('描述')
    read_to(app, 'Ch 2', 1)
    download_all(app, 'c1')
    sources(app)
    app.click_at(856, 288)
    app.tap('确认')
    app.wait_until(lambda: not app.find('重新登录', 'S select'), '漫画源删掉')
    local_folder(app)
    app.tap('Comic 1')
    app.wait_for('找不到漫画源')
    app.tap('阅读')  # 已经下载过，没有漫画源也要能读
    expect_colour(app, 40, '漫画源删掉后读不到已下载的内容')
    leave_reader(app)
    back(app)
    # 没有漫画源时删除历史、加入收藏，也要认得是哪一本。
    go(app, '主页')
    app.tap('本地')
    app.long_press('Comic 1')
    app.click_at(874, 62)
    app.tap('添加到收藏', '收藏', '添加到本地收藏')
    app.tap('文件夹')
    app.tap('預設')
    app.tap('确认')
    kind = source_hash(app)
    app.wait_until(lambda: query(app, 'local_favorite.db', "select type from 預設 where id = 'c1'"), '加入收藏')
    found = query(app, 'local_favorite.db', "select type from 預設 where id = 'c1'")
    check(found == [(kind,)], f'加入收藏的应是原漫画源 {kind} 的漫画，实际 {found}')
    back(app)
    sources(app)
    app.tap('漫画源列表')
    app.wait_for(SOURCE)
    app.click_at(638, 399)
    back(app)
    app.wait_for('检查更新')
    local_folder(app)
    app.tap('Comic 1')
    app.wait_for('上次阅读: Ch 2 P2')
    network_folder(app)  # 账号还在，不用重新登录
    app.wait_for('Comic 3')


@scenario('联网：登录过期时自动重新登录，失败时说明原因')
def expired_login(app, _):
    world = site(app)
    world.expired.add('alice')
    network_folder(app)
    app.wait_for('Comic 1')
    asked(app, world, '/api/login/alice')
    world.expired.add('alice')
    world.faults['login'] = 500
    go(app, '主页')
    go(app, '收藏')
    app.tap('預設')
    app.tap(SOURCE)
    shows(app, '自动重新登录失败')
    world.faults.clear()
    app.tap('重试')
    time.sleep(1)
    if app.find('重试'):  # 登录失败后 30 秒内不再试，免得账号被锁
        time.sleep(30)
        app.tap('重试')
    app.wait_for('Folder 1')


@scenario('联网：在网站的收藏夹加入、移除漫画，新建、删除收藏夹')
def edit_network_favorites(app, _):
    world = site(app)
    mine = world.favorites['alice']
    world.faults['mine'] = 500
    detail(app, 'Comic 4')
    app.tap('收藏')
    app.wait_for('本地收藏')
    app.wait_for('加载失败')  # 网络收藏读不到时说明原因，本地收藏照常可用
    world.faults.clear()
    app.tap('重试')
    app.wait_for('Folder 2')
    folder_button(app, 'Folder 2').do_action(0)
    app.wait_until(lambda: mine['f2'] == ['c4'], '网站的 Folder 2 有 Comic 4', detail=lambda: str(mine))
    back(app)
    network_folder(app)
    app.wait_for('Comic 2')
    app.right_click(560, 140)
    app.tap('移除', '删除')
    app.tap('确认')
    app.wait_until(lambda: mine['f1'] == ['c1', 'c3'], '从网站的 Folder 1 移除 Comic 2', detail=lambda: str(mine))
    app.wait_until(lambda: not app.find('Comic 2'), '画面上移除 Comic 2')
    back(app)
    app.tap('新建收藏夹')
    app.settle()
    app.click_at(450, 300)
    app.type('New')
    app.tap('提交')
    app.wait_for('New')
    check(mine.get('f3') == [], f'网站上应有新的收藏夹，实际 {mine}')
    app.click_at(863, 115)  # Folder 2 的删除按钮
    app.tap('确认')
    app.wait_until(lambda: 'f2' not in mine, '网站删除 Folder 2', detail=lambda: str(mine))
    app.wait_until(lambda: not app.find('Folder 2'), '画面上删除 Folder 2')


def folder_button(app, folder):
    """收藏面板里某个收藏夹右边的「添加」或「移除」。"""
    for _, name, node in app.nodes():
        if name.split('\n')[0] == folder:
            return node
    raise GuiError(f'找不到收藏夹 {folder}')


# --- 排行榜、分类、搜索、探索 --------------------------------------------------

@scenario('联网：排行榜切换类别；一个榜读不到时仍能换到别的榜')
def ranking(app, _):
    world = site(app)
    world.faults['ranking/day'] = 503
    go(app, '分类')
    app.tap('排行')
    shows(app, 'Invalid status code: 503')
    app.tap('周')
    app.wait_for('Comic 201')
    asked(app, world, '/api/ranking/week')
    world.faults.clear()
    app.tap('日')
    app.wait_for('Comic 101')
    missing(app, 'Comic 201')
    app.tap('Comic 101')
    app.wait_for('描述')
    asked(app, world, '/api/info/c101')


@scenario('联网：分类的选项、翻页和跳页')
def category(app, _):
    world = site(app)
    go(app, '分类')
    app.tap('School')
    app.wait_for('Comic 31')
    app.tap('Old')
    asked(app, world, '/api/category/school/old/1')
    app.tap('前进')
    app.wait_for('Comic 61')
    asked(app, world, '/api/category/school/old/2')
    app.tap('Page 2 / 3')
    app.wait_for('跳转到页面')
    app.settle()
    app.click_at(450, 300)
    app.type('3')
    app.tap('跳转')
    app.wait_for('Comic 91')
    asked(app, world, '/api/category/school/old/3')
    app.tap('后退')
    app.wait_for('Comic 61')
    asked(app, world, '/api/category/school/old/2')  # 看过的页不必再要一次


@scenario('联网：分类的选项读不到时能重试')
def category_options(app, _):
    unpack(app)
    world = World()
    world.install(app)
    (app.data / 'comic_source/second_source.js').write_text(world.second())
    path = app.data / 'appdata.json'
    data = json.loads(path.read_text())
    data['settings']['categories'] = ['Second Cats']
    path.write_text(json.dumps(data, ensure_ascii=False))
    world.faults['second/options'] = 500
    opened(app)
    app.click_at(35, 213)
    app.tap('Food')
    shows(app, 'Invalid status code: 500')
    world.faults.clear()
    app.tap('重试')
    app.wait_for('Food asc')
    app.tap('Down')
    app.wait_for('Food desc')


def search(app, keyword):
    go(app, '主页')
    app.tap('搜索')
    app.wait_for('搜索于')
    app.click_at(300, 62)
    app.type(keyword)
    app.key('Return')


@scenario('联网：搜索的筛选、翻页、没有结果、失败重试')
def searching(app, _):
    world = site(app)
    go(app, '主页')
    app.tap('搜索')
    app.wait_for('搜索于')
    app.tap('popular')
    app.tap('Multi B')
    app.click_at(300, 62)
    app.type('abc')
    app.key('Return')
    app.wait_for('Comic 41')
    options = '1,%5B%22b%22%5D,x'
    asked(app, world, f'/api/search/abc/{options}/1')
    app.tap('前进')
    app.wait_for('Comic 81')
    asked(app, world, f'/api/search/abc/{options}/2')
    fill(app, 300, 62, 'empty')
    app.key('Return')
    app.wait_for('未找到搜索结果')
    fill(app, 300, 62, 'error')
    app.key('Return')
    app.wait_for('Search failed')
    world.faults['search/again'] = 'drop'
    fill(app, 300, 62, 'again')
    app.key('Return')
    app.wait_for('错误')
    world.faults.clear()
    app.tap('重试')
    app.wait_for('Comic 41')


@scenario('联网：聚合搜索时一个漫画源失败，不影响另一个')
def aggregated_search(app, _):
    unpack(app)
    world = World()
    world.install(app)
    (app.data / 'comic_source/second_source.js').write_text(world.second())
    path = app.data / 'appdata.json'
    data = json.loads(path.read_text())
    data['settings']['searchSources'] = ['upgrade_fixture', 'second_source']
    path.write_text(json.dumps(data, ensure_ascii=False))
    world.faults['api/search'] = 500
    opened(app)
    go(app, '主页')
    app.tap('搜索')
    app.wait_for('Second Source')
    app.click_at(108, 194)  # 聚合搜索
    app.click_at(300, 62)
    app.type('xyz')
    app.key('Return')
    app.wait_for('Second xyz')
    shows(app, 'Invalid status code: 500')
    world.faults.clear()
    app.tap('Second xyz')
    app.wait_for('Second Comic')
    back(app)
    app.tap(SOURCE)  # 进到这个漫画源自己的搜索结果，就是重试
    app.wait_for('Comic 41')


@scenario('联网：四种探索页，第一页不满一屏也要读下一页')
def explore(app, _):
    world = site(app)
    go(app, '发现')
    app.wait_for('Part A')
    app.tap('查看更多')
    app.wait_for('Comic 41')
    back(app)
    app.tap('Pages')
    app.wait_for('Comic 21')
    app.tap('前进')
    app.wait_for('Comic 41')
    app.tap('Mixed')
    app.wait_for('Comic 11')  # 区块前面的一批漫画
    scroll_to(app, 'Block')
    scroll_to(app, 'Comic 27')  # 第二页最后一本
    time.sleep(1)
    asked(app, world, '/api/explore/mixed/2')
    check('/api/explore/mixed/3' not in world.requests, '最后一页之后还在读')
    world.faults['explore/multi'] = 'drop'
    app.tap('Multi')
    app.wait_for('Part A')
    app.click_at(856, 556)  # 刷新
    app.wait_for('错误')
    world.faults.clear()
    app.tap('重试')
    app.wait_for('Part A')
    app.tap('Broken')
    shows(app, 'Server exploded')


@scenario('联网：连续浏览模式往下卷会读下一页，失败时能重试')
def continuous_list(app, _):
    world = site(app, comicListDisplayMode='continuous')
    world.faults['school/new/2'] = 500
    go(app, '分类')
    app.tap('School')
    app.wait_for('Comic 31')
    scroll_to(app, '重试')
    shows(app, 'Invalid status code: 500')
    world.faults.clear()
    app.tap('重试')
    scroll_to(app, 'Comic 61')
    scroll_to(app, 'Comic 101')  # 第三页最后一本
    time.sleep(1)
    asked(app, world, '/api/category/school/new/3')
    check('/api/category/school/new/4' not in world.requests, '最后一页之后还在读')


# --- 详情页 ------------------------------------------------------------------

@scenario('联网：详情页的标签、评论翻页与回复、发送、评分、相关推荐')
def detail_page(app, _):
    world = site(app)
    detail(app)
    app.tap('5')  # 评论数
    app.wait_for('User 6')
    scroll_to(app, 'User 15', x=650)  # 第二页最后一条
    for page in 1, 2:
        asked(app, world, f'/api/comments/c1/null/{page}')
    scroll(app, 20, x=650, up=True)
    app.click_at(855, 183)  # 第一条的回复数
    app.wait_for('回复')
    asked(app, world, '/api/comments/c1/m6/1')
    app.click_at(600, 572)
    app.type('hello')
    app.click_at(868, 572)
    asked(app, world, '/api/send/c1/m6/hello')
    app.wait_until(lambda: world.requests.count('/api/comments/c1/m6/1') == 2, '发送后重新读评论')
    back(app)
    back(app)
    app.tap('tag1')
    app.wait_for('Comic 41')
    check(any('/search/tag1/' in path for path in world.requests), '按标签没有搜索这个标签')
    back(app)
    scroll_to(app, 'Comic 301')
    app.tap('Comic 301')
    app.wait_for('描述')
    asked(app, world, '/api/info/c301')


@scenario('联网：在详情页评分；看漫画时读章节评论、发送')
def rating_and_chapter_comments(app, _):
    world = site(app)
    detail(app)
    app.click_at(110, 518)  # 星星
    app.wait_for('提交')
    app.settle()
    app.tap('提交')
    asked(app, world, '/api/rate/c1/1')  # 没有动过时送出画面上的分数
    app.wait_until(lambda: not app.find('提交'), '评分窗口关掉')
    scroll_to(app, 'Ch 2')
    app.tap('Ch 2')
    expect_colour(app, 20, 'Ch 2 第 1 页')
    app.click_at(450, 300)
    time.sleep(1)
    app.click_at(842, 75)
    app.wait_for('User 3')
    asked(app, world, '/api/comments/c1/e2/null/1')
    app.click_at(600, 582)
    app.type('nice')
    app.click_at(868, 582)
    asked(app, world, '/api/send/c1/e2/null/nice')
    app.wait_until(lambda: world.requests.count('/api/comments/c1/e2/null/1') == 2, '发送后重新读章节评论')


@scenario('联网：缩略图读不到时能重试，按缩略图从那一页开始看')
def thumbnails(app, _):
    world = site(app)
    world.faults['api/thumbnails'] = 500
    detail(app)
    scroll_to(app, '重试')
    world.faults.clear()
    app.tap('重试')
    scroll_to(app, '4')
    time.sleep(0.5)
    missing(app, '重试')
    app.tap('4')
    expect_colour(app, 80, '没有从第 4 页开始')


@scenario('联网：线上阅读翻到下一章和上一章，图片失败能重试')
def change_chapter(app, _):
    world = site(app)
    detail(app)
    scroll_to(app, 'Ch 1')
    app.tap('Ch 1')
    expect_colour(app, 20, 'Ch 1 第 1 页')
    world.faults['/page/c1/e2/2'] = 404
    for page in range(2, 7):
        app.key('Right')
        expect_colour(app, 20 * page, f'Ch 1 第 {page} 页')
    app.key('Right')
    app.wait_for('Ch 2 : 1/6')
    expect_colour(app, 20, 'Ch 2 第 1 页')
    asked(app, world, '/api/episode/c1/e2')
    app.key('Right')
    app.wait_for('重试', timeout=30)
    world.faults.clear()
    app.tap('重试')
    expect_colour(app, 40, '重试后没有显示第 2 页')
    app.key('Left')
    app.wait_for('Ch 2 : 1/6')
    app.key('Left')
    app.wait_for('Ch 1 : 6/6')
    time.sleep(1.2)
    leave_reader(app)
    app.wait_for('上次阅读: Ch 1 P6')


def progress(app):
    """阅读器角落的章节和页数，例如 Ch 1 : 2/6。"""
    for text in app.texts():
        if match := re.search(r'(?m)^Ch \d+ : \d+/\d+$', text):
            return match[0]


def reading_modes(app, modes):
    """每种阅读方式都从第 1 页看到最后一页，再往回一页，然后换到下一章。"""
    site(app)
    path = app.data / 'appdata.json'
    for mode, forward, backward in modes:
        app.kill()
        data = json.loads(path.read_text())
        data['settings'].update(readerMode=mode)
        path.write_text(json.dumps(data, ensure_ascii=False))
        opened(app)
        detail(app)
        scroll_to(app, 'Ch 1')
        app.tap('Ch 1')
        app.wait_until(lambda: progress(app), f'{mode} 打开阅读器')
        time.sleep(1)

        def press(key, until, what):
            for _ in range(35):
                if progress(app) == until:
                    return
                app.key(key)
            raise GuiError(f'{mode}：{what}，停在 {progress(app)}')

        press(forward, 'Ch 1 : 6/6', '看不到最后一页')
        time.sleep(1.2)
        check(history(app, 'c1') == (1, 6), f'{mode}：看完第 1 章，记录却是 {history(app, "c1")}')
        press(backward, 'Ch 1 : 3/6', '不能往回看')
        press(forward, 'Ch 1 : 6/6', '往回后看不到最后一页')
        if mode.startswith('gallery'):
            app.key(forward)
        elif mode == 'continuousTopToBottom':
            for _ in range(8):  # 滚轮到底不换章，右下角出现“下一章”
                app.click_at(450, 300, '5')
            app.click_at(864, 545)
        else:
            press(forward, 'Ch 2 : 1/6', '在章末按方向键没有换到下一章')
        app.wait_until(lambda: progress(app) == 'Ch 2 : 1/6', f'{mode} 换到下一章', detail=lambda: str(progress(app)))
        if not mode.startswith('gallery'):
            time.sleep(1)
            app.key(backward)  # 章首再往回按，回到上一章末页
            app.wait_until(lambda: progress(app) == 'Ch 1 : 6/6', f'{mode} 换回上一章', detail=lambda: str(progress(app)))
        leave_reader(app)


@scenario('联网：由右到左、由上到下翻页的阅读方式，都能看完一章换到下一章')
def gallery_modes(app, _):
    reading_modes(app, [('galleryRightToLeft', 'Left', 'Right'), ('galleryTopToBottom', 'Down', 'Up')])


@scenario('联网：三种连续卷动的阅读方式，都能看完一章换到下一章，记住最后一页')
def continuous_modes(app, _):
    reading_modes(app, [('continuousTopToBottom', 'Down', 'Up'), ('continuousLeftToRight', 'Right', 'Left'),
                        ('continuousRightToLeft', 'Left', 'Right')])


@scenario('联网：分组章节从第二组开始看，记住组别')
def grouped_chapters(app, _):
    world = site(app)
    detail(app, 'Comic 2')
    scroll_to(app, 'Group B')
    app.tap('Group B')
    scroll_to(app, 'B 1')
    app.tap('B 1')
    expect_colour(app, 20, 'B 1 第 1 页')
    asked(app, world, '/api/episode/c2/b1')
    time.sleep(1.1)
    app.key('Right')
    expect_colour(app, 40, 'B 1 第 2 页')
    time.sleep(1.1)
    leave_reader(app)
    app.wait_for('上次阅读: Group B B 1 P2')
    restart(app)
    detail(app, 'Comic 2')
    app.tap('继续')
    expect_colour(app, 40, '没有接着看第二组')
    asked(app, world, '/api/episode/c2/b1', 2)


@scenario('联网：贴上漫画网址，打开那部漫画的详情')
def open_link(app, _):
    world = site(app)
    go(app, '主页')
    app.tap('搜索')
    app.wait_for('搜索于')
    app.click_at(300, 62)
    app.type('https://example.com/c7')
    app.settle()
    app.tap('打开链接')
    app.wait_for('Comic 7')
    asked(app, world, '/api/info/c7')


# --- 追更、下载 ----------------------------------------------------------------

@scenario('联网：下载中途失败会说明，网站恢复后继续，重开后接着下载')
def resume_download(app, _):
    world = site(app)
    world.faults['/page/c4/e2/4'] = 500
    detail(app, 'Comic 4')
    app.tap('下载')
    app.tap('本地存储')
    app.tap('确认')
    app.tap('下载全部')
    app.wait_until(lambda: '/page/c4/e2/4.png' in world.requests, '下载到第 2 章第 4 页', 30)
    time.sleep(3)
    check(not query(app, 'local.db', "select 1 from comics where id = 'c4' and downloadedChapters like '%e3%'"),
          '有一张图读不到，却记成已下载完')
    before = world.requests.count('/page/c4/e1/1.png')
    world.faults.clear()
    restart(app)
    app.tap('2 个任务')
    app.wait_for('Comic 4')
    app.tap('开始')
    app.wait_until(lambda: query(app, 'local.db', "select 1 from comics where id = 'c4' and downloadedChapters like '%e3%'"),
                   '重开后下载完成', 60)
    check(world.requests.count('/page/c4/e1/1.png') == before, '已经下载好的图又下载了一次')
    world.faults['.'] = 'drop'
    back(app)
    app.tap('本地')
    app.tap('Comic 4')
    expect_colour(app, 20, '下载的漫画读不到')


@scenario('联网：追更发现新章节，看过后不再算更新；网站读不到时原有记录不变')
def follow_updates(app, _):
    world = site(app)

    def record():
        return query(app, 'local_favorite.db', "select last_update_time, has_new_update from 追更 where id = 'net-1'")

    app.tap('追更')
    app.wait_for('立即检查')
    time.sleep(5)  # 启动时检查过一次，5 秒内同一个网址用缓存
    world.faults['info/net-1'] = 500
    before = record()
    app.tap('立即检查')
    asked(app, world, '/api/info/net-1', 2)
    time.sleep(1)
    check(record() == before, f'网站读不到时记录变成 {record()}')
    world.faults.clear()
    # 有的漫画源在日期后面加上章节和语言。
    world.updates['net-1'] = '2025-03-03|e9|zh'
    world.added['net-1'] = {'e4': 'Ch 4'}
    go(app, '主页')
    app.tap('追更')
    app.wait_until(lambda: app.find('立即检查'), '上一次检查结束', 30)
    app.tap('立即检查')
    app.wait_until(lambda: record() == [('2025-3-3', 1)], '记下新的更新日期', 30, lambda: str(record()))
    shows(app, '2025-3-3 | ' + SOURCE)
    app.click_at(330, 380)
    app.wait_for('描述')
    read_to(app, 'Ch 4', 1)
    app.wait_until(lambda: record()[0][1] == 0, '看过后不再算更新', detail=lambda: str(record()))


@scenario('联网：追更发现更新时送出推送通知')
def push_updates(app, _):
    unpack(app)
    world = World()
    world.install(app)
    path = app.data / 'appdata.json'
    data = json.loads(path.read_text())
    data['settings']['taskNotifyWebhook'] = {
        'enabled': True, 'url': world.url + '/hook/updates', 'format': 'generic', 'events': ['updatesFound']}
    path.write_text(json.dumps(data, ensure_ascii=False))
    world.updates['net-1'] = '2025-04-04'
    opened(app)
    app.tap('追更')
    app.wait_for('立即检查')
    if not world.posts:  # 启动时就会检查一次，那次可能已经送出
        time.sleep(5)
        app.tap('立即检查')
    app.wait_until(lambda: world.posts, '收到推送', 30)
    body = json.loads(world.posts[0][1])
    check(world.posts[0][0] == '/hook/updates' and body['event'] == 'updatesFound' and body['data']['count'] == 1,
          f'推送的内容：{world.posts[0]}')
    time.sleep(6)
    app.tap('立即检查')
    time.sleep(4)
    check(len(world.posts) == 1, '同一次更新推送了两次')


@scenario('联网：下载的漫画同步到 NAS，换一台装置从 NAS 取回后，仍能回到原详情页')
def nas_back_to_source(app, _):
    world = site(app)
    kind = source_hash(app)
    detail(app)
    download_all(app, 'c1')
    go(app, 'NAS')
    app.wait_for('此 NAS 上还没有已同步的漫画')
    app.click_at(804, 62)  # 全库同步
    index = '/Venera/_venera/library-index.json'
    app.wait_until(lambda: 'Comic 1' in world.files.get(index, b'').decode(), '上传到 NAS', 60)
    time.sleep(2)
    app.kill()
    shutil.rmtree(app.data / 'local')
    for name in ('local.db', 'local_index.db', 'history.db', 'downloading_tasks.json'):
        for suffix in ('', '-wal', '-shm'):
            (app.data / f'{name}{suffix}').unlink(missing_ok=True)
    opened(app)
    go(app, 'NAS')
    app.tap('Comic 1')
    app.tap('下载到本地')
    app.wait_until(lambda: query(app, 'local.db', "select 1 from comics where id = 'c1'"), '从 NAS 下载', 60)
    found = query(app, 'local.db', "select comic_type from comics where id = 'c1'")
    check(found == [(kind,)], f'从 NAS 取回后认不得漫画源：{found}')
    go(app, '主页')
    app.tap('本地')
    app.tap('Comic 1')
    expect_colour(app, 20, '从 NAS 取回的漫画读不到')
    leave_reader(app)
    go(app, '主页')
    app.tap('历史')
    app.wait_for('[6P]Comic 1')
    world.requests.clear()
    app.tap('[6P]Comic 1')
    app.wait_for('描述')
    check('/api/info/c1' in world.requests, '没有向网站读详情')  # 封面也可能要读一次


# --- 漫画源管理 -----------------------------------------------------------------

@scenario('联网：从列表安装漫画源，更新后登录、设置和收藏都在')
def install_and_update(app, _):
    world = site(app)
    world.publish()
    sources(app)
    app.tap('漫画源列表')
    app.wait_for('Second Source')
    app.click_at(638, 335)
    app.wait_until(lambda: (app.data / 'comic_source/second_source.js').exists(), '安装第二个漫画源')
    back(app)
    world.publish('1.2.0')
    app.tap('检查更新')
    shows(app, 'Second Source: 1.2.0')
    app.click_at(600, 364)  # 窗口的标题也叫「更新」
    script = app.data / 'comic_source/second_source.js'
    app.wait_until(lambda: 'version = "1.2.0"' in script.read_text(), '漫画源更新到 1.2.0')
    app.wait_until(lambda: 'version = "1.2.0"' in (app.data / 'comic_source/upgrade_fixture.js').read_text(),
                   '另一个漫画源也更新')
    data = json.loads((app.data / 'comic_source/upgrade_fixture.data').read_text())
    check(data.get('account') == ['alice', 'secret'], f'更新后登录不见了：{data}')
    network_folder(app)
    app.wait_for('Comic 1')
    search_everywhere = json.loads((app.data / 'appdata.json').read_text())['settings']['searchSources']
    check('second_source' in search_everywhere, '新装的漫画源没有加入搜索')


@scenario('联网：漫画源的设置保存后，重开仍在')
def source_settings(app, _):
    site(app)
    data = app.data / 'comic_source/upgrade_fixture.data'

    def saved(key):
        return json.loads(data.read_text())['settings'].get(key)

    sources(app)
    app.click_at(845, 347)
    app.tap('o2')
    app.wait_until(lambda: saved('select') == 'o2', '保存选项')
    app.click_at(855, 394)
    app.wait_until(lambda: saved('toggle') is False, '保存开关')
    app.click_at(865, 451)
    app.wait_for('确认')
    app.settle()
    app.click_at(450, 300)
    app.type('123')
    app.tap('确认')
    app.wait_until(lambda: saved('input') == '123', '保存文字')
    restart(app)
    sources(app)
    app.wait_for('S select')
    shows(app, 'o2')
    shows(app, '123')


@scenario('联网：新装置第一次从 WebDAV 同步后，画面可用，仍对应原漫画、帐号和进度')
def second_device(app, _):
    world = site(app)
    convert(app)
    local_folder(app)
    app.tap('Comic 1')
    app.wait_for('描述')
    read_to(app, 'Ch 2', 3)
    go(app, '设置')
    app.tap('应用')
    app.tap('数据同步')
    app.wait_for('自动同步数据')
    app.click_at(436, 414)  # 单选“上传”
    app.tap('继续')
    app.wait_until(lambda: any(name.endswith('.venera') for name in world.files), '上传到 WebDAV', 30)
    time.sleep(1)
    app.kill()
    shutil.rmtree(app.data)
    shutil.rmtree(app.cache, ignore_errors=True)
    app.data.mkdir(parents=True)
    webdav = [world.url + '/', 'user', 'secret']
    (app.data / 'appdata.json').write_text(json.dumps({'settings': {'language': 'zh-CN', 'webdav': webdav}, 'searchHistory': []}))
    opened(app)
    app.wait_until(lambda: (app.data / 'comic_source/upgrade_fixture.js').exists(), '下载到漫画源', 30)
    time.sleep(2)
    go(app, '收藏')  # 同步时画面曾经卡死，要重开才能用
    check(not app.errors(), f'同步时出错：{app.errors()}')
    app.tap('Folder 1')
    app.tap('Comic 1')
    app.wait_for('上次阅读: Ch 2 P4')
    app.tap('继续')
    expect_colour(app, 80, '另一台装置没有接着看第 4 页')
    leave_reader(app)
    network_folder(app)  # 帐号也同步了
    app.wait_for('Comic 3')


def third(app):
    """装上第三个漫画源并打开。"""
    unpack(app)
    world = World()
    world.install(app)
    (app.data / 'comic_source/third_source.js').write_text(world.third())
    path = app.data / 'appdata.json'
    data = json.loads(path.read_text())
    data['settings'].update(favorites=['upgrade_fixture', 'third_source'], searchSources=['third_source'])
    path.write_text(json.dumps(data, ensure_ascii=False))
    opened(app)
    return world


@scenario('联网：用 Cookie 登录；只有一个收藏夹、按标记翻页的漫画源，收藏能看能转换')
def cookie_login(app, _):
    world = third(app)
    sources(app)
    scroll(app, 20)
    app.tap('登录')
    app.wait_for('sid')
    fill(app, 500, 347, 'bad')
    app.tap('继续')
    shows(app, 'Cookie 无效')
    time.sleep(5)  # 5 秒内同一个网址用缓存
    world.faults['third/session'] = 500
    fill(app, 500, 347, 'good')
    app.tap('继续')
    shows(app, 'Invalid status code: 500')  # 网站出问题，不能说成 Cookie 无效
    world.faults.clear()
    app.tap('继续')
    app.wait_for('漫画源列表')
    restart(app)
    go(app, '收藏')
    app.tap('預設')
    app.tap('Third Source')
    app.wait_for('Third 1')
    app.tap('前进')
    app.wait_for('Third 3')
    asked(app, world, '/third/favorites/more')
    app.click_at(874, 62)
    app.tap('转换为本地')
    app.wait_until(lambda: ('Third Source', 'third_source') in [row[:2] for row in world_folders(app)], '新的本地收藏夹')
    time.sleep(2)
    found = query(app, 'local_favorite.db', 'select id from "Third Source" order by display_order')
    check(found == [('t1',), ('t2',), ('t3',)], f'应依网站由旧到新的顺序转换三本，实际 {found}')


@scenario('联网：图片有防盗链又被打乱的漫画源，线上看和下载后断网看都正确；搜索按标记翻页、用编号打开')
def guarded_images(app, _):
    world = third(app)
    go(app, '主页')
    app.tap('搜索')
    app.wait_for('搜索于')
    app.tap('Third Source')
    app.click_at(300, 62)
    app.type('word')
    app.key('Return')
    app.wait_for('Third 1')
    app.tap('前进')
    app.wait_for('Third 3')
    asked(app, world, '/third/search/more')
    go(app, '主页')
    app.tap('搜索')
    app.wait_for('搜索于')
    app.click_at(300, 62)
    app.type('t12')
    app.wait_for('打开漫画: Third Source')
    app.tap('打开漫画: Third Source')
    app.wait_for('第三标签')  # 漫画源自己的翻译
    app.tap('开始')
    expect_colour(app, 20, '第 1 页没有还原')
    app.key('Right')
    expect_colour(app, 40, '第 2 页没有还原')
    leave_reader(app)
    download_all(app, 't12')
    world.faults['.'] = 'drop'
    restart(app)
    app.tap('本地')
    app.tap('Third 12')
    expect_colour(app, 40, '下载的第 2 页没有还原')


# --- 网站出问题 ------------------------------------------------------------------

TROUBLE = {
    403: 'Invalid status code: 403', 429: 'Invalid status code: 429', 500: 'Invalid status code: 500',
    'html': '网站返回的是网页，不是数据。', 'empty': '', 'drop': '', 'cloudflare': '需要Cloudflare验证',
}


@scenario('联网：网站拒绝、限流、出错、断线、要验证时说明原因，恢复后重试就好')
def broken_site(app, _):
    world = site(app)
    detail(app)
    download_all(app, 'c1')
    for kind, message in TROUBLE.items():
        world.faults['info/c1$'] = kind
        go(app, '发现')
        time.sleep(5)  # 5 秒内同一个网址用缓存
        app.tap('Comic 1')
        app.wait_for('错误', timeout=30)
        if message:
            shows(app, message)
        app.wait_for('阅读')  # 已下载，任何情况都要能读
        world.faults.clear()
        if kind == 'cloudflare':
            app.wait_for('验证')
            back(app)
            continue
        app.tap('重试')
        app.wait_for('描述')
        back(app)


@scenario('联网：网站接受连线却不回应，等候后说明原因，期间其他页面照常')
def silent_site(app, _):
    world = site(app)
    world.faults['info/c1$'] = 'hang'
    go(app, '发现')
    app.tap('Comic 1')
    time.sleep(1)
    go(app, '分类')  # 等候时可以做别的事
    app.tap('School')
    app.wait_for('Comic 31')
    go(app, '发现')
    app.tap('Comic 1')
    started = time.monotonic()
    app.wait_for('错误', timeout=70)
    check(time.monotonic() - started < 60, '超过一分钟才放弃')
    world.faults.clear()
    app.tap('重试')
    app.wait_for('描述')


@scenario('联网：网址连不上（没有回应连线）时说明原因，App 不能结束')
def unreachable_site(app, _):
    unpack(app)
    world = World()
    world.install(app)
    script = app.data / 'comic_source/upgrade_fixture.js'
    script.write_text(script.read_text().replace(world.url + '/api/', world.unreachable() + '/api/'))
    opened(app)
    go(app, '发现')
    for _ in range(2):
        app.wait_for('错误', timeout=40)
        time.sleep(2)
        check(app.process.poll() is None, f'App 结束了，结束码 {app.process.poll()}')
        app.wait_for('重试')
        app.tap('重试')
        time.sleep(1)
    go(app, '主页')
    app.wait_for('历史')


@scenario('联网：设置了代理时，漫画源的请求和图片都经过代理')
def through_proxy(app, _):
    unpack(app)
    world = World()
    world.install(app)
    script = app.data / 'comic_source/upgrade_fixture.js'
    script.write_text(script.read_text().replace(world.url, 'http://comics.invalid'))  # 只有代理找得到这个网站
    opened(app)
    go(app, '发现')
    app.wait_for('错误', timeout=30)
    go(app, '设置')
    app.tap('网络')
    app.tap('代理')
    app.wait_for('手动')
    app.tap('手动')
    app.settle()
    host, port = world.url.removeprefix('http://').split(':')
    fill(app, 460, 280, host)
    fill(app, 460, 336, port)
    app.tap('保存')
    app.tap('代理')
    app.settle()
    app.tap('保存')  # 再打开时要带出存好的设置，不能存成空的
    time.sleep(1)
    saved = json.loads((app.data / 'appdata.json').read_text())['settings']['proxy']
    check(saved == f'{host}:{port}', f'代理存成了 {saved}')
    go(app, '发现')
    app.tap('重试')
    app.wait_for('Comic 1')
    check('http://comics.invalid/api/explore/multi' in world.requests, f'请求没有经过代理：{world.requests[-3:]}')
    detail(app)
    scroll_to(app, 'Ch 1')
    app.tap('Ch 1')
    expect_colour(app, 20, '经过代理时图片读不到')
    check('http://comics.invalid/page/c1/e1/1.png' in world.requests, '图片没有经过代理')


@scenario('联网：添加内置漫画源，不用仓库地址')
def add_builtin_source(app, _):
    site(app)
    sources(app)
    app.tap('内置漫画源')
    app.wait_for('来源与版权')
    before = set((app.data / 'comic_source').glob('*.js'))
    app.screenshot(app.data / 'builtin-list.png')
    app.tap('添加')
    added = lambda: set((app.data / 'comic_source').glob('*.js')) - before
    app.wait_until(added, '内置漫画源的脚本写进应用数据')
    app.settle()
    check(len(added()) == 1, f'按一次只应添加一个，实际 {sorted(p.name for p in added())}')
    script = added().pop().read_text(encoding='utf-8')
    check(script.startswith('// venera-netmatic: bundled source\n'), f'脚本没有内置标记：{script[:60]!r}')
    check(all(p.exists() for p in before), '原有的漫画源不见了')
    app.screenshot(app.data / 'builtin-added.png')
    # 找不到时要说明，不能整片空白。
    app.tap('搜索')
    app.type('zzzzqq')
    app.wait_for('未找到搜索结果')
