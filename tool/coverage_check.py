"""「功能 × 是否有测试」对照表，以及检查它有没有漏。

漫画源接口的每项能力（从 parser.dart 取得）和 lib/pages 的每个文件都要列在这里，写上由哪些测试负责、
还缺什么。新增能力或页面而没有补这张表时，tool/test_all.py 会失败。

    python3 tool/coverage_check.py              # 检查
    python3 tool/coverage_check.py --markdown 文件  # 另外写成 Markdown
"""
import argparse
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

# 名称: (说明, 测试, 还缺什么)。测试写界面情境名称的开头，或测试文件的路径。
CAPABILITIES = {
    'account': ('账号设定', ['联网：注销、换账号后'], ''),
    'account.login': ('用帐号密码登录，密码错误时说明', ['联网：注销、换账号后', '联网：登录过期时', 'tool/headless_auth_smoke.py'], ''),
    'account.loginWithCookies?.fields': ('用 Cookie 登录的栏位', ['联网：用 Cookie 登录'], ''),
    'account.loginWithCookies?.validate': ('核对 Cookie；网站出问题时不能说成 Cookie 无效', ['联网：用 Cookie 登录'], ''),
    'account.loginWithWebview': ('在内置浏览器登录', [], '高：Linux 测试机上没有真实网页可登录，各平台的浏览器也不同，要在实机用真实网站确认'),
    'account.loginWithWebview.onLoginSuccess': ('浏览器登录成功后保存帐号', [], '高：同上'),
    'account.loginWithWebview?.url': ('浏览器登录的网址', [], '高：同上'),
    'account.logout': ('注销', ['联网：注销、换账号后', 'tool/headless_auth_smoke.py'], ''),
    'account.registerWebsite': ('注册网址', [], '低：只有一个打开浏览器的按钮'),
    'account.validateSession': ('Headless 登录后核对账号', ['test/headless_source_auth_test.dart'], ''),
    'category': ('分类页', ['联网：分类的选项、翻页和跳页'], ''),
    'categoryComics': ('分类里的漫画', ['联网：分类的选项、翻页和跳页', '联网：连续浏览模式'], ''),
    'categoryComics.optionList': ('分类的选项', ['联网：分类的选项、翻页和跳页'], ''),
    'categoryComics.optionLoader': ('选项由网站提供，读不到时能重试', ['联网：分类的选项读不到时能重试'], ''),
    'categoryComics.ranking': ('排行榜', ['联网：排行榜切换类别', 'test/ranking_monitor_test.dart', 'test/picacg_ranking_test.dart'], ''),
    'categoryComics.ranking.load': ('排行榜的漫画', ['联网：排行榜切换类别', 'test/durable_ranking_test.dart'], '中：按标记翻页（loadWithNext）的排行榜只有定时任务测过，画面上没有'),
    'categoryComics.ranking.options': ('排行榜的类别', ['联网：排行榜切换类别', 'test/comic_source_robustness_test.dart'], ''),
    'comic.archive': ('下载网站提供的整本压缩档', ['test/file_downloader_test.dart', 'test/archive_extraction_test.dart'], '中：选择压缩档的窗口没有在画面上测过'),
    'comic.enableTagsTranslate': ('标签翻译', ['联网：详情页的标签'], ''),
    'comic.idMatch': ('输入编号直接打开漫画', ['联网：图片有防盗链'], ''),
    'comic.likeComic': ('点赞', ['流程：详情页点赞与取消', 'tool/headless_account_smoke.py'], ''),
    'comic.likeComment': ('给评论点赞', ['tool/headless_account_smoke.py'], '低：画面上没有按过'),
    'comic.link': ('贴上网址打开漫画', ['联网：贴上漫画网址'], ''),
    'comic.link.domains': ('认得的网域', ['联网：贴上漫画网址'], '中：从其他 App 分享网址过来，只有手机有，没有自动测'),
    'comic.loadChapterComments': ('章节评论', ['联网：在详情页评分', 'tool/headless_account_smoke.py'], ''),
    'comic.loadComments': ('评论、回复与翻页', ['联网：详情页的标签', 'tool/headless_account_smoke.py'], ''),
    'comic.loadThumbnails': ('缩略图，读不到时能重试', ['联网：缩略图读不到时能重试'], '低：分很多批的缩略图没有测'),
    'comic.onClickTag': ('按标签搜索', ['联网：详情页的标签'], ''),
    'comic.onImageLoad': ('图片的标头与还原（防盗链、打乱的图）', ['联网：图片有防盗链'], '中：onResponse 解密与 onLoadFailed 换网址只在真实漫画源看过'),
    'comic.onThumbnailLoad': ('封面的标头', ['联网：图片有防盗链'], ''),
    'comic.sendChapterComment': ('发送章节评论', ['联网：在详情页评分', 'tool/headless_account_smoke.py'], ''),
    'comic.sendComment': ('发送评论', ['联网：详情页的标签', 'tool/headless_account_smoke.py'], ''),
    'comic.starRating': ('评分', ['联网：在详情页评分', 'tool/headless_account_smoke.py'], ''),
    'comic.voteComment': ('给评论投票', ['tool/headless_account_smoke.py'], '低：画面上没有按过'),
    'explore': ('探索页', ['联网：四种探索页'], ''),
    'explore[$i].load': ('四种探索页的内容与翻页', ['联网：四种探索页', 'test/headless_browse_test.dart'], ''),
    'explore[$i].title': ('探索页的名称', ['联网：四种探索页'], ''),
    'explore[$i].type': ('探索页的类型', ['联网：四种探索页'], ''),
    'favorites': ('网络收藏', ['联网：网络收藏转成本地收藏', '联网：在网站的收藏夹'], ''),
    'favorites.addFolder': ('在网站新建收藏夹', ['联网：在网站的收藏夹', 'tool/headless_account_smoke.py'], ''),
    'favorites.deleteFolder': ('在网站删除收藏夹', ['联网：在网站的收藏夹', 'tool/headless_account_smoke.py'], ''),
    'favorites.isOldToNewSort': ('由旧到新排列的收藏，转换后顺序正确', ['联网：用 Cookie 登录'], '低：只更新最后几页的情况没有测'),
    'favorites.loadComics': ('按页数读收藏', ['联网：网络收藏转成本地收藏'], ''),
    'favorites.loadNext': ('按标记读收藏', ['联网：用 Cookie 登录', 'test/headless_account_test.dart'], ''),
    'favorites.multiFolder': ('多个或单一收藏夹', ['联网：在网站的收藏夹', '联网：用 Cookie 登录'], ''),
    'favorites.singleFolderForSingleComic': ('一本只能放一个收藏夹的网站', ['test/headless_account_test.dart'], '低：画面上没有测'),
    'init': ('漫画源的初始化', ['test/comic_source_robustness_test.dart'], ''),
    'search': ('搜索', ['联网：搜索的筛选', '联网：聚合搜索时'], ''),
    'search.enableTagsSuggestions': ('输入时建议标签', ['test/search_edge_cases_page_test.dart'], ''),
    'search.load': ('按页数或标记读搜索结果', ['联网：搜索的筛选', '联网：图片有防盗链'], ''),
    'search.onTagSuggestionSelected': ('选了建议的标签后填入什么', ['test/search_edge_cases_page_test.dart', 'test/tag_filter_page_test.dart'], ''),
    'search.optionList': ('搜索的筛选', ['联网：搜索的筛选', 'test/search_edge_cases_page_test.dart'], ''),
    'settings': ('漫画源自己的设置', ['联网：漫画源的设置保存后', 'test/headless_settings_test.dart'], ''),
    'translation': ('漫画源自己的翻译', ['联网：图片有防盗链'], ''),
}

PAGES = {
    'aggregated_search_page': ('聚合搜索', ['联网：聚合搜索时', 'test/search_edge_cases_page_test.dart'], ''),
    'auth_page': ('打开 App 前验证身分', [], '中：要用装置的指纹或密码，只能在实机测'),
    'categories_page': ('分类', ['联网：分类的选项', '全新安装'], ''),
    'category_comics_page': ('分类里的漫画', ['联网：分类的选项'], ''),
    'comic_details_page/actions': ('详情页的按钮', ['联网：详情页的标签', '联网：在详情页评分', '联网：在网站的收藏夹'], '低：分享没有测'),
    'comic_details_page/chapters': ('章节与分组', ['联网：分组章节', 'test/long_chapter_name_test.dart'], '低：章节反向排列没有测'),
    'comic_details_page/comic_page': ('详情页', ['联网：详情页的标签', '联网：网站拒绝'], ''),
    'comic_details_page/comments_page': ('评论', ['联网：详情页的标签'], ''),
    'comic_details_page/comments_preview': ('详情页里的评论预览', [], '低：假漫画源没有提供预览的评论'),
    'comic_details_page/cover_viewer': ('看封面大图', [], '低'),
    'comic_details_page/favorite': ('收藏面板', ['联网：在网站的收藏夹'], ''),
    'comic_details_page/thumbnails': ('缩略图', ['联网：缩略图读不到时能重试'], ''),
    'comic_source_page': ('漫画源的安装、更新、删除、登录、设置，以及内置漫画源', ['联网：从列表安装漫画源', '联网：删掉漫画源再装回', '联网：漫画源的设置保存后', 'test/bundled_sources_test.dart'], '低：编辑漫画源脚本没有测；内置漫画源的画面没有自动操作'),
    'data_problems_card': ('资料损坏的提示', ['损坏：'], ''),
    'downloading_page': ('下载中的任务', ['联网：下载中途失败会说明'], '低：调整顺序与删除任务只有 Headless 测过'),
    'explore_page': ('探索', ['联网：四种探索页'], ''),
    'favorites/favorite_actions': ('转换、同步网络收藏', ['联网：网络收藏转成本地收藏', '联网：注销、换账号后'], ''),
    'favorites/favorites_page': ('收藏', ['联网：网络收藏转成本地收藏'], ''),
    'favorites/local_favorites_page': ('本地收藏', ['联网：网络收藏转成本地收藏', '联网：删掉漫画源再装回'], '中：排序、搜索、多选移动没有在画面上测'),
    'favorites/network_favorites_page': ('网络收藏', ['联网：在网站的收藏夹', '联网：登录过期时'], ''),
    'favorites/side_bar': ('收藏夹列表', ['联网：注销、换账号后'], ''),
    'follow_updates_page': ('追更', ['联网：追更发现新章节'], '低：更改追更的文件夹没有测'),
    'history_page': ('历史', ['历史：从阅读器返回后', '联网：下载后断网能看'], ''),
    'home_page': ('主页', ['全新安装', '损坏：'], ''),
    'image_favorites_page/image_favorites_item': ('图片收藏', ['tool/headless_library_smoke.py'], '中：画面上没有测过'),
    'image_favorites_page/image_favorites_page': ('图片收藏', ['tool/headless_library_smoke.py'], '中：同上'),
    'image_favorites_page/image_favorites_photo_view': ('看收藏的图片', [], '中：同上'),
    'image_favorites_page/type': ('图片收藏的排序', [], '低'),
    'local_comics_page': ('本地漫画', ['删除：', '联网：下载后断网能看'], '中：导出漫画没有在画面上测'),
    'main_page': ('侧栏与各页', ['侧栏：每个图标有名称', '全新安装'], ''),
    'multi_tag_search_page': ('多标签搜索', ['test/multi_tag_search_page_test.dart'], ''),
    'nas_download_target_dialog': ('选择下载位置', ['流程：搜索、下载到 NAS', 'test/download_destination_test.dart'], ''),
    'nas_library_page': ('NAS 漫画库', ['流程：整库同步到 NAS', 'test/nas_library_test.dart'], ''),
    'nas_sync_progress': ('NAS 同步进度', ['流程：整库同步到 NAS'], ''),
    'ranking_page': ('排行榜', ['联网：排行榜切换类别'], ''),
    'reader/chapter_comments': ('章节评论', ['联网：在详情页评分'], ''),
    'reader/chapters': ('阅读器里选章节', [], '中：从阅读器的章节列表换章没有测'),
    'reader/comic_image': ('显示图片', ['在线阅读：', 'test/reader_external_image_test.dart'], ''),
    'reader/gesture': ('点击与手势', ['联网：在详情页评分'], '中：触控、双击放大、长按没有测'),
    'reader/images': ('翻页与换章', ['联网：线上阅读翻到下一章', '联网：由右到左', '联网：三种连续卷动'], '中：一个画面放两页以上、看完最后一章没有测'),
    'reader/loading': ('阅读器载入中', ['联网：下载后断网能看'], ''),
    'reader/reader': ('阅读器', ['联网：线上阅读翻到下一章', '重开：'], ''),
    'reader/scaffold': ('阅读器的工具列', ['联网：在详情页评分'], '低：自动翻页、保存图片没有测'),
    'scheduler/scheduler_home_card': ('主页的定时任务', ['全新安装', '升级：'], ''),
    'scheduler/scheduler_page': ('定时任务', ['test/ui_widgets_test.dart'], '中：画面上没有真的执行一次'),
    'scheduler/task_editor_page': ('编辑定时任务', ['test/ui_widgets_test.dart', 'test/scheduler_fixes_test.dart'], '中：同上'),
    'scheduler/webhook_settings': ('推送设置', ['流程：设置结果推送'], ''),
    'search_page': ('搜索', ['联网：搜索的筛选', '联网：贴上漫画网址', 'test/search_edge_cases_page_test.dart'], ''),
    'search_result_page': ('搜索结果', ['联网：搜索的筛选'], ''),
    'settings/about': ('关于', [], '低：检查 App 更新没有测'),
    'settings/app': ('应用设置', ['流程：导出应用数据', '流程：WebDAV 上传'], ''),
    'settings/appearance': ('外观', ['全新安装'], '低：切换主题没有按过'),
    'settings/debug': ('调试', [], '低'),
    'settings/explore_settings': ('浏览设置', [], '中：选择要显示的探索页、分类、网络收藏没有在画面上测'),
    'settings/library_interop': ('与其他 App 交换书库', ['导入：'], ''),
    'settings/local_favorites': ('收藏设置', [], '低'),
    'settings/nas': ('NAS 设置', ['网络：NAS 与 WebDAV', 'test/nas_connection_test.dart'], ''),
    'settings/network': ('代理、DNS、下载线程', ['联网：设置了代理时', 'test/proxy_test.dart'], '低：DNS 覆写没有测'),
    'settings/reader': ('阅读设置', [], '中：改设置后阅读器跟着变没有测'),
    'settings/setting_components': ('设置的元件', ['联网：漫画源的设置保存后'], ''),
    'settings/settings_page': ('设置', ['全新安装', '流程：导出应用数据'], ''),
    'storage_manager_page': ('文件管理', ['删除：只删一个章节', 'test/ui_widgets_test.dart'], ''),
    'tag_filter': ('按标签筛选结果', ['test/tag_filter_page_test.dart'], ''),
    'webview': ('内置浏览器、Cloudflare 验证', [], '高：各平台的浏览器不同，要在实机用真实网站确认'),
}

# 不属于某一个文件，而是串起几个功能的流程。
FLOWS = {
    '网络收藏 → 本地收藏 → 原详情页 → 接着上次的页': ('', ['联网：网络收藏转成本地收藏'], ''),
    '已下载的漫画 → 原详情页 → 接着上次的页': ('', ['联网：下载后断网能看'], ''),
    '断网时读已下载的漫画，也能从历史进去': ('', ['联网：下载后断网能看'], ''),
    '注销或换账号后，本地收藏仍是原漫画': ('', ['联网：注销、换账号后'], ''),
    '删掉漫画源再装回，收藏、历史、下载、帐号都对应': ('', ['联网：删掉漫画源再装回'], ''),
    '另一台装置同步后打开原漫画，接着上次的页': ('', ['联网：新装置第一次从 WebDAV 同步后', 'test/data_sync_test.dart'], ''),
    '从 NAS 取回到另一台装置后，仍能回到原详情页': ('', ['联网：下载的漫画同步到 NAS'], ''),
    '网站断线、403、429、500、回传网页、Cloudflare': ('', ['联网：网站拒绝'], ''),
    '网站不回应，或根本连不上': ('', ['联网：网站接受连线却不回应', '联网：网址连不上'], ''),
    '下载中断后继续，重开后接着下载': ('', ['联网：下载中途失败会说明', 'test/headless_download_session_test.dart'], ''),
    '追更发现更新后推送通知，同一次更新只推送一次': ('', ['联网：追更发现更新时送出推送'], ''),
}


def scenarios():
    names = []
    for file in ('tool/gui_test.py', 'tool/gui_online.py'):
        names += re.findall(r"@scenario\('([^']+)'", (ROOT / file).read_text(encoding='utf-8'))
    return names


def check_coverage():
    """列出对照表漏了、多了，或指到不存在的测试的地方。"""
    parser = (ROOT / 'lib/foundation/comic_source/parser.dart').read_text(encoding='utf-8')
    capabilities = set(re.findall(r"""_(?:checkExists|getValue)\(\s*['"]([^'"]+)""", parser))
    pages = {str(path.relative_to(ROOT / 'lib/pages').with_suffix('')) for path in ROOT.glob('lib/pages/**/*.dart')}
    problems = []
    for what, found, table in (('漫画源能力', capabilities, CAPABILITIES), ('页面', pages, PAGES)):
        if missing := sorted(found - table.keys()):
            problems.append(f'对照表漏了{what} {"、".join(missing)}')
        if gone := sorted(table.keys() - found):
            problems.append(f'对照表里的{what} {"、".join(gone)} 已经不存在')
    names = scenarios()
    for table in (CAPABILITIES, PAGES, FLOWS):
        for key, (_, tests, gap) in table.items():
            for test in tests:
                exists = (ROOT / test).exists() if '/' in test and '.' in test else any(n.startswith(test) for n in names)
                if not exists:
                    problems.append(f'{key} 写的测试「{test}」不存在')
            if not tests and not gap:
                problems.append(f'{key} 没有测试，也没有说明原因')
            if gap and gap[0] not in '高中低':
                problems.append(f'{key} 的缺口没有写优先顺序')
    return problems


def markdown():
    tables = (('一、串起几个功能的流程', FLOWS), ('二、漫画源接口的每项能力', CAPABILITIES), ('三、App 的每个页面', PAGES))
    gaps = sorted(((gap, key) for _, table in tables for key, (_, _, gap) in table.items() if gap),
                  key=lambda item: '高中低'.index(item[0][0]))
    counts = [(sum(1 for _, tests, gap in t.values() if tests and not gap), sum(1 for _, tests, gap in t.values() if tests and gap),
               sum(1 for _, tests, _ in t.values() if not tests)) for _, t in tables]
    lines = ['# 功能 × 是否有测试', '',
             '由 `tool/coverage_check.py` 产生，不要直接改这个文件。新增功能时先改那里的表，否则固定测试会失败。', '',
             '| | 有测试 | 有测试但有缺口 | 没有测试 |', '|---|---|---|---|']
    lines += [f'| {title[2:]} | {full} | {part} | {none} |' for (title, _), (full, part, none) in zip(tables, counts)]
    lines += ['', '## 还缺的，依用户遇到的机会排', '', '| 优先 | 哪里 | 缺什么 |', '|---|---|---|']
    lines += [f'| {gap[0]} | `{key}` | {gap[2:] or "没有测试"} |' for gap, key in gaps]
    for title, table in tables:
        lines += ['', f'## {title}', '', '| 功能 | 说明 | 由哪些测试负责 | 状态 |', '|---|---|---|---|']
        for key, (text, tests, gap) in table.items():
            state = '有' if tests and not gap else '有缺口' if tests else '没有'
            lines.append(f'| {key if table is FLOWS else f"`{key}`"} | {text} | {"；".join(tests)} | {state} |')
    return '\n'.join(lines) + '\n'


if __name__ == '__main__':
    options = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    options.add_argument('--markdown', type=pathlib.Path)
    options = options.parse_args()
    if options.markdown:
        options.markdown.write_text(markdown(), encoding='utf-8')
    if found := check_coverage():
        sys.exit('\n'.join(found))
    print('对照表没有遗漏')
