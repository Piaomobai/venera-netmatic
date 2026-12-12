import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/cache_manager.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/foundation/scheduler/schedule.dart';
import 'package:venera_netmatic/foundation/scheduler/store.dart';
import 'package:venera_netmatic/foundation/scheduler/task.dart';
import 'package:venera_netmatic/foundation/scheduler/tasks/ranking_monitor.dart';
import 'package:venera_netmatic/network/download.dart';
import 'package:venera_netmatic/utils/translations.dart';

class _RankingSource implements ComicSource {
  @override
  final key = 'fixture';
  @override
  String get name => 'Test';
  final calls = <String>[];
  final fail = <String>{};
  @override
  CategoryData get categoryData => CategoryData(
    title: name,
    categories: const [],
    enableRankingPage: true,
    key: 'books',
  );
  @override
  CategoryComicsData get categoryComicsData => CategoryComicsData(
    load: (_, _, _, _) async => const Res([]),
    rankingData: RankingData(
      {'day': 'Day'},
      (_, _) async => Res([
        for (final id in ['a', 'b', 'c'])
          Comic(id, '', id, null, null, '', key, null, null),
      ], subData: 1),
      null,
    ),
  );
  @override
  LoadComicFunc get loadComicInfo => (id) async {
    calls.add(id);
    if (fail.contains(id)) return const Res.error('unavailable');
    return Res(
      ComicDetails.fromJson({
        'title': id,
        'cover': '',
        'tags': <String, dynamic>{},
        'comicId': id,
        'sourceKey': key,
      }),
    );
  };
  @override
  Future<void> ensureInitialized() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final store = SchedulerStore();
  final local = LocalManager();
  final source = _RankingSource();
  final namespace = RankingMonitorRunner.seenNamespace(source.key);
  late Directory root;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('durable-ranking-');
    App.dataPath = App.cachePath = root.path;
    App.isHeadless = true;
    App.isInitialized = true;
    Log.isMuted = true;
    AppTranslation.translations = {'zh_CN': {}, 'zh_TW': {}};
    ComicSourceManager().add(source);
    await appdata.init();
    await local.openLibrary();
    local.autoStartDownloads = false;
    await LocalFavoritesManager().init();
    store.open('${root.path}/scheduler.db');
  });
  tearDownAll(() async {
    store.close();
    local.dispose();
    LocalFavoritesManager().close();
    await root.delete(recursive: true);
  });
  setUp(() {
    source.calls.clear();
    source.fail.clear();
    store.clearSeen(namespace);
    store.clearSeen(RankingMonitorRunner.favoriteNamespace(source.key));
    store.clearSeen(RankingMonitorRunner.attemptNamespace(source.key));
    local.downloadingTasks.clear();
  });

  Future<TaskRunOutcome> run({bool download = true, int max = 2}) =>
      RankingMonitorRunner().run(
        TaskRunContext(
          task: TaskDefinition(
            id: 'task',
            typeKey: 'rankingMonitor',
            name: 'test',
            schedule: ScheduleSpec.daily(hour: 1, minute: 0),
            createdAt: DateTime(2026),
            config: {
              'autoFavorite': !download,
              'favoriteFolder': 'saved',
              'autoDownload': download,
              'maxNewPerRun': max,
              'throttleMs': 0,
            },
          ),
          log: (_) {},
          isCancelled: () => false,
          reportProgress: ({progress, message}) {},
        ),
      );

  test(
    'favorite-only runs drain the list without consuming downloads',
    () async {
      for (var i = 0; i < 3; i++) {
        expect((await run(download: false)).success, isTrue);
      }
      expect(source.calls, ['a', 'b', 'c']);
      expect(store.countSeen(namespace), 0);
      expect((await run()).summary!['queuedForDownload'], 2);
      expect(store.countSeen(namespace), 2);
    },
  );
  test('unreadable leaders cannot starve the tail after restart', () async {
    source.fail.addAll(['a', 'b']);
    expect((await run()).success, isFalse);
    store.close();
    store.open('${root.path}/scheduler.db');
    await run();
    expect(source.calls.take(3), ['a', 'b', 'c']);
    expect(store.isSeen(namespace, 'c'), isTrue);
  });
  test('failed queue write leaves nothing seen, visible or running', () async {
    final obstruction = await Directory(
      '${root.path}/downloading_tasks.json.tmp',
    ).create();
    final failed = await run();
    expect(failed.requestRetry, isTrue);
    expect(failed.summary!['actionFailures'], 2);
    expect(store.countSeen(namespace), 0);
    expect(local.downloadingTasks, isEmpty);
    await obstruction.delete();
    expect((await run(max: 3)).success, isTrue);
    expect(store.countSeen(namespace), 3);
    local.downloadingTasks.clear();
    local.restoreDownloadingTasks();
    expect(
      local.downloadingTasks.map((t) => t.id),
      unorderedEquals(['a', 'b', 'c']),
    );
  });
  test(
    'a repeated listing refreshes retention without creating unseen rows',
    () {
      final initial = DateTime(2026, 1, 1);
      expect(store.touchSeen(namespace, 'unknown'), isFalse);
      store.markSeen(namespace, 'a');
      store.touchSeen(namespace, 'a', now: initial);
      store.touchSeen(
        namespace,
        'a',
        now: initial.add(const Duration(days: 89)),
      );
      expect(
        store.pruneSeenBefore(namespace, initial.add(const Duration(days: 1))),
        0,
      );
    },
  );
  test(
    'a 1000 page plan stays unchanged during small cursor writes and missing files rewind',
    () async {
      final task = ImagesDownloadTask(source: source, comicId: 'pages');
      final plan = task.toJson()
        ..addAll({
          'path': root.path,
          'images': {
            '': List.generate(1000, (i) => 'https://example.invalid/page/$i'),
          },
          'totalCount': 1000,
        });
      final running = ImagesDownloadTask.fromJson(plan)!;
      expect(await local.addTask(running), isTrue);
      expect(await local.addTask(task), isFalse);
      final saved = File('${root.path}/downloading_tasks.json');
      final before = await saved.readAsString();
      final cursor = File('${root.path}/progress-${plan["planId"]}.json');
      await local.checkpoint(running);
      expect(await cursor.length(), lessThan(64));
      expect(await saved.readAsString(), before);
      for (var i = 0; i < 16; i++) {
        await File('${root.path}/$i.png').writeAsBytes([1]);
      }
      await cursor.writeAsString(jsonEncode({'pages': 16}));
      expect(ImagesDownloadTask.fromJson(plan)!.toJson()['index'], 16);
      await File('${root.path}/8.png').delete();
      expect(ImagesDownloadTask.fromJson(plan)!.toJson()['index'], 8);
      local.removeTask(running);
      await local.flushDownloadingTasks();
      expect(cursor.existsSync(), isFalse);
    },
  );
  test('existing cache gets covering lookup and ordered expiry indexes', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.dispose);
    db.execute(
      'CREATE TABLE cache (key TEXT PRIMARY KEY, dir TEXT, name TEXT, expires INTEGER, type TEXT)',
    );
    CacheManager.ensureIndexes(db);
    CacheManager.ensureIndexes(db);
    String explain(String sql) =>
        db.select('EXPLAIN QUERY PLAN $sql').map((row) => row['detail']).join();
    expect(
      explain("SELECT 1 FROM cache WHERE dir='d' AND name='n'"),
      contains('ix_file'),
    );
    expect(
      explain('SELECT * FROM cache ORDER BY expires LIMIT 10'),
      contains('ix_expiry'),
    );
  });
}
