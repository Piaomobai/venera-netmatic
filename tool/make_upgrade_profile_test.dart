// 用「某个旧版本自己的代码」产生一份旧数据，给升级测试当输入。
//
// 不要用目前版本产生再改名：升级测试的意义就在于数据真的是旧版写的。
// 由 tool/make_upgrade_profile.sh <标签> 调用；直接跑时要设 VENERA_PROFILE_OUT。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/cache_manager.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/scheduler/schedule.dart';
import 'package:venera_netmatic/foundation/scheduler/store.dart';
import 'package:venera_netmatic/foundation/scheduler/task.dart';
import 'package:venera_netmatic/network/cookie_jar.dart';

const sourceKey = 'upgrade_fixture';

const _sourceScript = '''
class UpgradeFixture extends ComicSource {
  name = "Upgrade Fixture";
  key = "upgrade_fixture";
  version = "1.0.0";
  minAppVersion = "1.0.0";
  url = "http://127.0.0.1:9/source.js";
  explore = [];
  search = { load: async (query, options, page) => ({comics: [], maxPage: 1}) };
  comic = {
    loadInfo: async (id) => ({title: id, cover: "", tags: {}, chapters: {one: "One"}}),
    loadEp: async (id, ep) => ({images: []})
  };
}
''';

/// 40x60 单色 PNG。每页颜色不同，翻页后画面看得出变化。
List<int> _png(int red) {
  final rows = BytesBuilder();
  for (var y = 0; y < 60; y++) {
    rows.addByte(0);
    for (var x = 0; x < 40; x++) {
      rows.add([red, 120, 255 - red]);
    }
  }
  List<int> word(int value) =>
      [24, 16, 8, 0].map((shift) => value >> shift & 0xff).toList();
  List<int> chunk(String type, List<int> body) {
    final data = [...ascii.encode(type), ...body];
    return [...word(body.length), ...data, ...word(getCrc32(data))];
  }

  return [
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, //
    ...chunk('IHDR', [...word(40), ...word(60), 8, 2, 0, 0, 0]),
    ...chunk('IDAT', zlib.encode(rows.takeBytes())),
    ...chunk('IEND', const []),
  ];
}

class _Model with HistoryMixin {
  _Model(this.id, this.title, this.historyType, this.cover);

  @override
  final String id;
  @override
  final String title;
  @override
  final HistoryType historyType;
  @override
  final String cover;
  @override
  String get subTitle => '作者';
}

void main() {
  final output = Platform.environment['VENERA_PROFILE_OUT'];

  test('write a profile with this version', () async {
    final root = Directory(output!)..createSync(recursive: true);
    App.dataPath = root.path;
    App.cachePath = '${root.path}/cache';
    App.isInitialized = true;
    App.isHeadless = true;
    Directory(App.cachePath).createSync();
    final networkType = ComicType(sourceKey.hashCode);

    // 设置、搜索纪录。地址都指向本机没有服务的端口，启动时的自动同步会失败。
    await appdata.init();
    appdata.settings['language'] = 'zh-CN';
    appdata.settings['color'] = 'green';
    appdata.settings['cacheSize'] = 512;
    appdata.settings['checkUpdateOnStart'] = false;
    appdata.settings['webdav'] = ['http://127.0.0.1:9/', 'user', 'secret'];
    appdata.settings['defaultNasConnectionId'] = 'nas-1';
    appdata.settings['nasConnections'] = [
      {
        'id': 'nas-1',
        'name': '家裡 NAS',
        'protocol': 'webdav',
        'host': 'http://127.0.0.1:9',
        'username': 'user',
        'password': 'secret',
        'remotePath': 'Venera',
      },
    ];
    appdata.settings['searchSources'] = [sourceKey];
    appdata.settings['followUpdatesFolder'] = '追更';
    appdata.searchHistory = ['big breasts', '测试'];
    await appdata.saveData(false);
    appdata.implicitData['webdavAutoSync'] = true;
    appdata.implicitData['lastCheckUpdate'] =
        DateTime(2099).millisecondsSinceEpoch;
    appdata.writeImplicitData();
    await Future<void>.delayed(const Duration(milliseconds: 200));

    // 历史与图片收藏。
    await HistoryManager().init();
    final history = HistoryManager();
    history.addHistory(
      History.fromModel(
        model: _Model('local-chapters', '本機章節漫畫', ComicType.local, ''),
        ep: 2,
        page: 3,
        readChapters: {'1', '2'},
        time: DateTime(2026, 11, 1),
      )..maxPage = 3,
    );
    history.addHistory(
      History.fromModel(
        model: _Model('net-1', "Net ' \" 100%_", networkType, 'http://127.0.0.1:9/c.png'),
        ep: 1,
        page: 7,
        group: 2,
        readChapters: {'2-1'},
        time: DateTime(2026, 11, 2),
      ),
    );
    ImageFavoriteManager().addOrUpdateOrDelete(
      ImageFavoritesComic(
        'net-1',
        [
          ImageFavoritesEp(
            'one',
            1,
            [ImageFavorite(1, 'http://127.0.0.1:9/1.png', null, 'one', 'net-1', 1, sourceKey, 'One')],
            'One',
            7,
          ),
        ],
        'Net',
        sourceKey,
        ['tag:a'],
        ['標籤:甲'],
        DateTime(2026, 11, 2),
        '作者',
        {},
        '作者',
        7,
      ),
      false,
    );

    // 收藏夹。
    await LocalFavoritesManager().init();
    final favorites = LocalFavoritesManager();
    favorites.createFolder('預設');
    favorites.createFolder('追更');
    favorites.prepareTableForFollowUpdates('追更');
    for (final (folder, id, type) in [
      ('預設', 'local-chapters', ComicType.local),
      ('預設', 'net-1', networkType),
      ('追更', 'net-1', networkType),
    ]) {
      favorites.addComic(
        folder,
        FavoriteItem(
          id: id,
          name: '收藏 $id',
          coverPath: '',
          author: '作者',
          type: type,
          tags: ['female:glasses'],
          favoriteTime: DateTime(2026, 11, 3),
        ),
      );
    }
    favorites.linkFolderToNetwork('追更', sourceKey, 'remote-folder');

    // 漫画源与登录数据。
    final sources = Directory('${root.path}/comic_source')..createSync();
    File('${sources.path}/$sourceKey.js').writeAsStringSync(_sourceScript);
    File('${sources.path}/$sourceKey.data').writeAsStringSync(
      jsonEncode({
        'account': ['user', 'secret'],
        'token': 'token-1',
      }),
    );

    // 本地书库：分章的一本、不分章的一本。
    final library = Directory('${root.path}/local')..createSync();
    void image(String path, int page) => File('${library.path}/$path')
      ..createSync(recursive: true)
      ..writeAsBytesSync(_png(page * 20));
    image('chapters/cover.png', 0);
    for (final chapter in ['1', '2', '10']) {
      for (var page = 1; page <= 3; page++) {
        image('chapters/$chapter/$page.png', page);
      }
    }
    image('single/cover.png', 0);
    for (var page = 1; page <= 12; page++) {
      image('single/$page.png', page);
    }
    // init 会等漫画源加载；这里只需要数据库，所以不等它完成。
    ComicSourceManager();
    LocalManager().init().ignore();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    LocalManager().path = library.path;
    await LocalManager().add(
      LocalComic(
        id: 'local-chapters',
        title: '本機章節漫畫',
        subtitle: '作者',
        tags: const ['Author:作者'],
        directory: 'chapters',
        chapters: const ComicChapters({'1': '第1章', '2': '第2章', '10': '第10章'}),
        cover: 'cover.png',
        comicType: ComicType.local,
        downloadedChapters: const ['1', '2', '10'],
        createdAt: DateTime(2026, 11, 1),
      ),
    );
    await LocalManager().add(
      LocalComic(
        id: 'local-single',
        title: '本機單本',
        subtitle: '',
        tags: const [],
        directory: 'single',
        chapters: null,
        cover: 'cover.png',
        comicType: ComicType.local,
        downloadedChapters: const [],
        createdAt: DateTime(2026, 11, 2),
      ),
    );
    // 一个下载到一半的任务，一个漫画源已经不在的任务。
    File('${root.path}/downloading_tasks.json').writeAsStringSync(
      jsonEncode([
        for (final source in [sourceKey, 'removed_source'])
          {
            'type': 'ImagesDownloadTask',
            'source': source,
            'comicId': 'pending-1',
            'comic': null,
            'chapters': null,
            'path': null,
            'cover': null,
            'images': null,
            'downloadedCount': 0,
            'totalCount': 0,
            'index': 0,
            'chapter': 0,
          },
      ]),
    );

    // Cookie。
    final cookies = CookieJarSql('${root.path}/cookie.db');
    cookies.saveFromResponse(Uri.parse('http://127.0.0.1/'), [
      Cookie('session', 'abc')..expires = DateTime(2099),
    ]);

    // 定时任务。
    final store = SchedulerStore()..open('${root.path}/scheduler.db');
    store.saveTask(
      TaskDefinition(
        id: 'task-1',
        typeKey: 'ranking_monitor',
        name: '每日榜单',
        enabled: false,
        schedule: ScheduleSpec.daily(hour: 3, minute: 0),
        createdAt: DateTime(2026, 11, 1),
      ),
    );
    store.close();

    // 图片缓存：有效的一笔、文件不见的一笔。
    final cache = CacheManager();
    await cache.writeCache('kept', _png(0), 100 * 365 * 24 * 3600 * 1000);
    await cache.writeCache('missing', _png(0), 100 * 365 * 24 * 3600 * 1000);
    (await cache.findCache('missing'))!.deleteSync();
    await Future<void>.delayed(const Duration(milliseconds: 300));

    await HistoryManager().closeAsync();
    LocalFavoritesManager().close();
  }, skip: output == null ? 'VENERA_PROFILE_OUT is not set' : false);
}
