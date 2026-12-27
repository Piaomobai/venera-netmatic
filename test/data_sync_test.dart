import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/scheduler/engine.dart';
import 'package:venera_netmatic/foundation/scheduler/store.dart';
import 'package:venera_netmatic/utils/data.dart';
import 'package:venera_netmatic/utils/data_sync.dart';
import 'package:venera_netmatic/utils/restore_journal.dart';
import 'package:webdav_client/webdav_client.dart' as dav;

class _Client extends Fake implements dav.Client {
  final remote = <String, Uint8List>{};
  bool fail = false;
  void Function()? beforePut;
  void Function()? afterMove;
  bool offlineAfterMove = false;
  bool offline = false;
  int writes = 0;

  @override
  Future<List<dav.File>> readDir(String path, [Object? cancelToken]) async {
    beforePut?.call();
    if (offline) throw const FileSystemException('Offline');
    return remote.keys.map((name) => dav.File(name: name)).toList();
  }

  @override
  Future<void> write(
    String path,
    Uint8List data, {
    void Function(int, int)? onProgress,
    Object? cancelToken,
  }) async {
    writes++;
    if (fail) throw const FileSystemException('Offline');
    remote[path] = data;
  }

  @override
  Future<void> remove(String path, [Object? cancelToken]) async {
    remote.remove(path);
  }

  @override
  Future<void> rename(
    String oldPath,
    String newPath,
    bool overwrite, [
    Object? cancelToken,
  ]) async {
    expect(overwrite, isFalse);
    remote[newPath.substring(1)] = remote.remove(oldPath.substring(1))!;
    afterMove?.call();
    if (offlineAfterMove) {
      offline = true;
      throw const FileSystemException('Connection lost');
    }
  }

  @override
  Future<void> read2File(
    String path,
    String savePath, {
    void Function(int, int)? onProgress,
    Object? cancelToken,
  }) async {
    await File(savePath).writeAsBytes(remote[path]!);
  }
}

History _item(int page, {String id = '1', int time = 123}) => History.fromMap({
  'id': id,
  'type': 0,
  'time': time,
  'title': 'Comic',
  'subtitle': '',
  'cover': '',
  'ep': 1,
  'page': page,
});

void main() {
  late Directory root;
  late _Client client;
  late DataSync sync;
  File local(String name) => File('${root.path}/$name');

  setUp(() async {
    Log.isMuted = true;
    root = await Directory.systemTemp.createTemp('venera-sync-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    App.isHeadless = false;
    appdata.settings['webdav'] = ['https://example.invalid', '', ''];
    appdata.settings['dataVersion'] = 0;
    appdata.settings['dataRevision'] = '';
    appdata.implicitData['webdavAutoSync'] = false;
    appdata.searchHistory = [];
    client = _Client();
    sync = DataSync.forTesting(client);
    DataSync.instance = sync;
  });

  tearDown(() async {
    await appdata.flushPendingData();
    await HistoryManager().closeAsync();
    SchedulerEngine().close();
    DataSync.instance = null;
    await root.delete(recursive: true);
    Log.isMuted = false;
  });

  test('disabled automatic sync never writes or downloads', () async {
    var started = false;
    sync.addListener(() => started |= sync.isUploading || sync.isDownloading);
    appdata.addSearchHistory('private search');
    await appdata.saveData();
    sync.onDataChanged();
    expect((await sync.downloadData(automatic: true)).data, isFalse);
    expect(started, isFalse);
    expect(client.writes, 0);
    expect((await sync.uploadData()).data, isTrue);
    expect(client.writes, 1);
  });

  test('automatic upload checks the switch again before PUT', () async {
    appdata.implicitData['webdavAutoSync'] = true;
    client.beforePut = () => appdata.implicitData['webdavAutoSync'] = false;
    expect((await sync.uploadData(automatic: true)).data, isFalse);
    expect(client.writes, 0);
    expect(appdata.settings['dataVersion'], 0);
  });

  for (final base in [0, 7]) {
    test(
      'WebDAV $base → ${base + 1} applies real content once without echo',
      () async {
        appdata.settings['dataVersion'] = base;
        appdata.searchHistory = ['source'];
        await HistoryManager().init();
        HistoryManager().scheduleProgress(_item(2));
        HistoryManager().scheduleProgress(_item(8));
        final result = await sync.uploadData();
        expect(result.data, isTrue);
        expect(appdata.settings['dataVersion'], base + 1);
        expect(client.remote.keys.single, contains('-${base + 1}-'));
        appdata.settings['dataVersion'] = base;
        appdata.settings['dataRevision'] = '';
        appdata.searchHistory = ['target'];
        HistoryManager().addHistory(_item(3));
        expect((await sync.downloadData()).data, isTrue);
        expect(appdata.settings['dataVersion'], base + 1);
        expect(appdata.searchHistory, ['source']);
        expect(HistoryManager().getAll().single.page, 8);
        expect((await sync.downloadData()).data, isFalse);
        expect(client.writes, 1);
      },
    );
  }

  test(
    'upload failure keeps local revision, conflicts preserve both copies',
    () async {
      client.fail = true;
      expect((await sync.uploadData()).error, isTrue);
      expect(appdata.settings['dataVersion'], 0);
      client.fail = false;
      for (final revision in ['0', '1']) {
        client.remote['123-1-$revision${'0' * 7}-0000-0000-0000-${'0' * 12}'
            '.venera'] = Uint8List(
          0,
        );
      }
      expect((await sync.downloadData()).error, isTrue);
      expect((await sync.uploadData()).error, isTrue);
      expect(client.remote.length, 2);
      expect(client.writes, 1);
    },
  );

  test(
    'legacy filename/content mismatch is reported without mutation',
    () async {
      appdata.searchHistory = ['A'];
      final backup = await exportAppData();
      client.remote['20000-1.venera'] = await backup.readAsBytes();
      appdata.searchHistory = ['B'];
      expect((await sync.downloadData()).error, isTrue);
      expect(appdata.searchHistory, ['B']);
      expect(appdata.settings['dataVersion'], 0);
    },
  );

  test(
    'recovering an older preference file never silently re-enables sync',
    () async {
      final prefs = local('implicitData.json');
      await prefs.writeAsString('{');
      await local(
        'implicitData.json.bak',
      ).writeAsString('{"webdavAutoSync":true,"other":1}');
      final restored = await Appdata.readSettingsFile(prefs, implicit: true);
      expect(restored, {'webdavAutoSync': false, 'other': 1});
    },
  );

  test('settings retain a readable copy on malformed live data', () async {
    appdata.searchHistory = ['A'];
    await appdata.saveData(false);
    appdata.searchHistory = ['B'];
    await appdata.saveData(false);
    final file = local('appdata.json');
    file.writeAsStringSync('{');
    expect((await Appdata.readSettingsFile(file))!['searchHistory'], ['A']);
    await appdata.saveData(false);
    expect(
      jsonDecode(local('appdata.json.bak').readAsStringSync())['searchHistory'],
      ['A'],
    );
  });

  test('recovery restores every component after an interrupted install', () {
    local('history.db').writeAsStringSync('old');
    local('history.db-wal').writeAsStringSync('wal');
    local('comic_source/a.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('old');
    RestoreJournal(
      root.path,
    ).begin({'history.db', 'comic_source', 'appdata.json'});
    local('history.db').writeAsStringSync('new');
    local('appdata.json').writeAsStringSync('new');
    local('comic_source/b.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('new');
    RestoreJournal(root.path).recover();
    RestoreJournal(root.path).recover();
    expect(local('history.db').readAsStringSync(), 'old');
    expect(local('history.db-wal').readAsStringSync(), 'wal');
    expect(local('comic_source/a.js').readAsStringSync(), 'old');
    expect(local('comic_source/b.js').existsSync(), isFalse);
    expect(local('appdata.json').existsSync(), isFalse);
  });

  test(
    'late scheduler failure rolls back history and settings on disk and in memory',
    () async {
      await HistoryManager().init();
      HistoryManager().addHistory(_item(7));
      appdata.searchHistory = ['remote'];
      final path = local('scheduler.db').path;
      SchedulerStore().open(path);
      final backup = await exportAppData();
      HistoryManager().addHistory(_item(5));
      appdata.searchHistory = ['local'];
      await appdata.saveData(false);
      final db = sqlite3.open(path);
      db.execute('DROP TABLE task_runs');
      db.execute('CREATE VIEW task_runs AS SELECT 1');
      db.dispose();
      await expectLater(importAppData(backup), throwsA(anything));
      expect(appdata.searchHistory, ['local']);
      expect(HistoryManager().getAll().single.page, 5);
      expect(
        jsonDecode(local('appdata.json').readAsStringSync())['searchHistory'],
        ['local'],
      );
    },
  );

  test('pages can read the databases at any moment of a restore', () async {
    App.isInitialized = true;
    addTearDown(() => App.isInitialized = false);
    await appdata.init();
    await HistoryManager().init();
    await LocalFavoritesManager().init();
    addTearDown(LocalFavoritesManager().close);
    HistoryManager().addHistory(_item(7));
    if (!LocalFavoritesManager().existsFolder('updates')) {
      LocalFavoritesManager().createFolder('updates');
    }
    appdata.settings['followUpdatesFolder'] = 'updates';
    addTearDown(() => appdata.settings['followUpdatesFolder'] = null);
    final backup = await exportAppData(false);
    LocalFavoritesManager().deleteFolder('updates');
    appdata.settings['followUpdatesFolder'] = null;

    // Stands for the frames drawn meanwhile. A page that fails to build
    // leaves the interface dead until the next start.
    var reads = 0;
    final failures = <Object>[];
    final frames = Timer.periodic(Duration.zero, (_) {
      try {
        HistoryManager().count();
        HistoryManager().getRecent();
        LocalFavoritesManager().folderNames;
        reads++;
      } catch (e) {
        failures.add(e);
      }
    });
    await importAppData(backup);
    frames.cancel();

    expect(reads, greaterThan(0));
    expect(failures, isEmpty);
    // The folder comes with the backup, its name with the settings.
    expect(appdata.settings['followUpdatesFolder'], 'updates');
    expect(LocalFavoritesManager().countUpdates('updates'), 0);
  });

  test('restoring an old backup does not rewind the sync version', () async {
    appdata.settings['dataVersion'] = 3;
    appdata.settings['dataRevision'] = 'old';
    appdata.searchHistory = ['before'];
    final backup = await exportAppData(false);
    appdata.settings['dataVersion'] = 9;
    appdata.settings['dataRevision'] = 'current';
    appdata.searchHistory = ['after'];

    await importAppData(backup);

    expect(appdata.searchHistory, ['before']);
    // Otherwise the next launch downloads version 9 over the restored data.
    expect(appdata.settings['dataVersion'], 9);
    expect(appdata.settings['dataRevision'], 'current');
  });

  test('a fresh device takes the version of an imported backup', () async {
    appdata.settings['dataVersion'] = 4;
    appdata.settings['dataRevision'] = 'four';
    final backup = await exportAppData(false);
    appdata.settings['dataVersion'] = 0;
    appdata.settings['dataRevision'] = '';

    await importAppData(backup);

    expect(appdata.settings['dataVersion'], 4);
    expect(appdata.settings['dataRevision'], 'four');
  });

  test('a download keeps the settings made for this device only', () async {
    final previous = appdata.settings['deviceSpecificSettings'];
    final id = appdata.settings['deviceId'];
    addTearDown(() {
      appdata.settings['deviceSpecificSettings'] = previous;
      appdata.settings['deviceId'] = id;
    });
    appdata.settings['deviceId'] = 'this-device';
    appdata.settings['deviceSpecificSettings'] = <String, dynamic>{
      'other-device': {'enabled': true, 'readerMode': 'a'},
    };
    appdata.settings['dataVersion'] = 1;
    final backup = await exportAppData(true);
    appdata.settings['deviceSpecificSettings'] = <String, dynamic>{
      'this-device': {'enabled': true, 'readerMode': 'mine'},
    };
    appdata.settings['dataVersion'] = 0;

    await importAppData(backup, true);

    final settings = appdata.settings['deviceSpecificSettings'] as Map;
    expect(settings['this-device'], {'enabled': true, 'readerMode': 'mine'});
    expect(settings['other-device'], {'enabled': true, 'readerMode': 'a'});
  });

  test('two devices uploading at once do not block later syncs', () async {
    // Another device commits the same version while this one uploads.
    const rival = '123-1-00000000-0000-0000-0000-000000000000.venera';
    client.afterMove = () => client.remote[rival] = Uint8List(0);
    expect((await sync.uploadData()).error, isTrue);
    expect(appdata.settings['dataVersion'], 0);
    expect(client.remote.keys, [rival]);
  });

  /// Reading progress as page numbers by comic id.
  Map<String, int> pages() => {
    for (final item in HistoryManager().getAll()) item.id: item.page,
  };

  /// Puts a backup from another device on the server: its history, one
  /// revision newer.
  Future<void> uploadFromOtherDevice(List<History> history) async {
    final version = appdata.settings['dataVersion'] as int;
    final revision = appdata.settings['dataRevision'] as String;
    final mine = HistoryManager().getAll();
    HistoryManager().clearHistory();
    for (final item in history) {
      HistoryManager().addHistory(item);
    }
    final state = local('webdav_sync_state.json');
    final saved = state.existsSync() ? state.readAsStringSync() : null;
    expect((await sync.uploadData()).data, isTrue);
    if (saved != null) {
      state.writeAsStringSync(saved);
    } else if (state.existsSync()) {
      state.deleteSync();
    }
    appdata.settings['dataVersion'] = version;
    appdata.settings['dataRevision'] = revision;
    HistoryManager().clearHistory();
    for (final item in mine) {
      HistoryManager().addHistory(item);
    }
  }

  test(
    'an upload whose answer was lost is not downloaded over newer progress',
    () async {
      await HistoryManager().init();
      HistoryManager().addHistory(_item(2, time: 100));
      client.offlineAfterMove = true;
      expect((await sync.uploadData()).error, isTrue);
      expect(client.remote.length, 1);
      client
        ..offlineAfterMove = false
        ..offline = false;
      HistoryManager().addHistory(_item(9, time: 200));

      expect((await sync.downloadData()).data, isFalse);
      expect(pages(), {'1': 9});
      expect(appdata.settings['dataVersion'], 1);
      expect((await sync.uploadData()).data, isTrue);
      expect(appdata.settings['dataVersion'], 2);
    },
  );

  test('the next upload goes through after an answer was lost', () async {
    client.offlineAfterMove = true;
    expect((await sync.uploadData()).error, isTrue);
    client
      ..offlineAfterMove = false
      ..offline = false;
    expect((await sync.uploadData()).data, isTrue);
    expect(appdata.settings['dataVersion'], 2);
  });

  test('a download keeps the progress that was never uploaded', () async {
    await HistoryManager().init();
    for (final id in ['both', 'deleted', 'mine']) {
      HistoryManager().addHistory(_item(1, id: id, time: 100));
    }
    expect((await sync.uploadData()).data, isTrue);
    // The other device reads on, and drops one entry.
    await uploadFromOtherDevice([
      _item(5, id: 'both', time: 300),
      _item(1, id: 'mine', time: 100),
      _item(7, id: 'theirs', time: 300),
    ]);
    // This one reads offline meanwhile.
    HistoryManager().addHistory(_item(3, id: 'both', time: 200));
    HistoryManager().addHistory(_item(8, id: 'mine', time: 400));
    HistoryManager().addHistory(_item(4, id: 'new', time: 400));

    expect((await sync.downloadData()).data, isTrue);
    expect(pages(), {'both': 5, 'mine': 8, 'theirs': 7, 'new': 4});

    // What was kept survives the next download too, until it is uploaded.
    await uploadFromOtherDevice([_item(5, id: 'both', time: 300)]);
    expect((await sync.downloadData()).data, isTrue);
    expect(pages(), {'both': 5, 'mine': 8, 'new': 4});
  });

  test('a device that never synced takes the server history', () async {
    await HistoryManager().init();
    await uploadFromOtherDevice([_item(5, id: 'theirs')]);
    HistoryManager().addHistory(_item(2, id: 'mine'));
    expect((await sync.downloadData()).data, isTrue);
    expect(pages(), {'theirs': 5});
  });

  test('a damaged sync state does not stop syncing', () async {
    await HistoryManager().init();
    local('webdav_sync_state.json').writeAsStringSync('{"endpoint":');
    expect((await sync.uploadData()).data, isTrue);
    await uploadFromOtherDevice([_item(5, id: 'theirs')]);
    expect((await sync.downloadData()).data, isTrue);
    expect(pages(), {'theirs': 5});
  });

  test('uploads abandoned days ago are removed from the server', () async {
    final today = DateTime.now().millisecondsSinceEpoch ~/ 86400000;
    String leftover(int day) =>
        '$day-1-00000000-0000-0000-0000-000000000000.venera.uploading';
    client.remote[leftover(today - 3)] = Uint8List(0);
    client.remote[leftover(today)] = Uint8List(0);
    client.remote['notes.uploading'] = Uint8List(0);
    expect((await sync.uploadData()).data, isTrue);
    expect(client.remote, isNot(contains(leftover(today - 3))));
    expect(client.remote, contains(leftover(today)));
    expect(client.remote, contains('notes.uploading'));
  });
}
