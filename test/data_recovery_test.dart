import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/scheduler/engine.dart';
import 'package:venera_netmatic/utils/data.dart';
import 'package:venera_netmatic/utils/data_sync.dart';
import 'package:webdav_client/webdav_client.dart' as dav;

class _Client extends Fake implements dav.Client {
  final remote = <String, Uint8List>{};
  int writes = 0;

  @override
  Future<List<dav.File>> readDir(String path, [Object? cancelToken]) async =>
      remote.keys.map((name) => dav.File(name: name)).toList();

  @override
  Future<void> write(
    String path,
    Uint8List data, {
    void Function(int, int)? onProgress,
    Object? cancelToken,
  }) async {
    writes++;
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
    remote[newPath.substring(1)] = remote.remove(oldPath.substring(1))!;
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

History _item(int page) => History.fromMap({
  'id': '1',
  'type': 0,
  'time': 123,
  'title': 'Comic',
  'subtitle': '',
  'cover': '',
  'ep': 1,
  'page': page,
});

const _columns = {
  'notes': {'id', 'text'},
};

void _prepare(Database db) {
  db.execute('CREATE TABLE IF NOT EXISTS notes (id INTEGER, text TEXT);');
}

List<String> _notes(Database db) => [
  for (final row in db.select('SELECT text FROM notes ORDER BY id;'))
    row['text'] as String,
];

void main() {
  late Directory root;
  final recovery = DataRecovery.instance;
  String at(String name) => '${root.path}/$name';

  setUp(() async {
    Log.isMuted = true;
    root = await Directory.systemTemp.createTemp('venera-recovery-');
    recovery.load(root.path);
    App.dataPath = root.path;
    App.cachePath = root.path;
    App.isHeadless = false;
  });

  tearDown(() async {
    await appdata.flushPendingData();
    await HistoryManager().closeAsync();
    SchedulerEngine().close();
    DataSync.instance = null;
    recovery.load(at('none'));
    await root.delete(recursive: true);
    Log.isMuted = false;
  });

  void create(String name, [List<String> texts = const ['one', 'two']]) {
    final db = sqlite3.open(at(name));
    _prepare(db);
    for (var i = 0; i < texts.length; i++) {
      db.execute('INSERT INTO notes VALUES (?, ?);', [i, texts[i]]);
    }
    db.dispose();
  }

  OpenedDatabase open([String name = 'history.db']) =>
      openUserDatabase(at(name), columns: _columns, prepare: _prepare);

  /// The new database is empty and the old bytes are kept as they were.
  void expectStartedOver(List<int> original) {
    final opened = open();
    addTearDown(opened.db.dispose);
    expect(_notes(opened.db), isEmpty);
    expect(opened.location.isStandIn, isFalse);
    final problem = recovery.problems.single;
    expect(problem.kind, DataProblemKind.damaged);
    expect(problem.keptAs, startsWith('history.db.damaged-'));
    expect(File(at(problem.keptAs!)).readAsBytesSync(), original);
    expect(recovery.holdsSync, isTrue);
    expect(recovery.restorable, {'history.db'});
  }

  test('a file that is not a database is kept and started over', () {
    final garbage = List.filled(8192, 0x5a);
    File(at('history.db')).writeAsBytesSync(garbage);
    expectStartedOver(garbage);
  });

  test('a truncated database is kept and started over', () {
    create('history.db', List.generate(2000, (i) => 'note $i ${'x' * 50}'));
    final bytes = File(at('history.db')).readAsBytesSync();
    final half = bytes.sublist(0, bytes.length ~/ 2);
    File(at('history.db')).writeAsBytesSync(half);
    expectStartedOver(half);
  });

  test('an empty file is kept and started over', () {
    File(at('history.db')).createSync();
    expectStartedOver(Uint8List(0));
  });

  test('a new database is complete as soon as it exists', () {
    // A run stopped while creating it leaves only the temporary file.
    File(at('history.db.new')).createSync();
    final opened = open();
    opened.db.dispose();
    expect(recovery.problems, isEmpty);
    expect(File(at('history.db')).lengthSync(), greaterThan(0));
    expect(File(at('history.db.new')).existsSync(), isFalse);
  });

  test('a table with other columns is kept and started over', () {
    final db = sqlite3.open(at('history.db'));
    db.execute('CREATE TABLE notes (unexpected TEXT);');
    db.dispose();
    expectStartedOver(File(at('history.db')).readAsBytesSync());
  });

  test('the warning stays until it is dismissed', () {
    File(at('history.db')).writeAsStringSync('not a database ' * 100);
    open().db.dispose();
    final kept = recovery.problems.single.keptAs;

    recovery.load(root.path); // The next start.
    open().db.dispose();
    expect(recovery.problems.single.keptAs, kept);
    expect(recovery.holdsSync, isTrue);

    recovery.dismiss('history.db');
    expect(recovery.problems, isEmpty);
    expect(recovery.holdsSync, isFalse);
    recovery.load(root.path);
    expect(recovery.problems, isEmpty);
    expect(File(at(kept!)).existsSync(), isTrue);
  });

  test('importing a backup with settings clears their warning', () async {
    await HistoryManager().init();
    await appdata.saveData(false);
    final backup = await exportAppData(false);
    recovery.reportDamaged('appdata.json', 'appdata.json.unreadable-1');
    await importAppData(backup);
    expect(recovery.problems, isEmpty);
  });

  test('a locked database is left alone', () {
    create('history.db');
    final other = sqlite3.open(at('history.db'));
    addTearDown(other.dispose);
    other.execute('BEGIN EXCLUSIVE;');

    final opened = open();
    addTearDown(opened.db.dispose);
    expect(opened.location.isStandIn, isTrue);
    expect(_notes(opened.db), isEmpty);
    opened.db.execute("INSERT INTO notes VALUES (9, 'lost on purpose');");
    expect(recovery.problems.single.kind, DataProblemKind.busy);
    expect(recovery.holdsSync, isTrue);
    expect(recovery.restorable, isEmpty);
    expect(root.listSync().where((e) => e.path.contains('damaged')), isEmpty);

    other.execute('COMMIT;');
    expect(_notes(other), ['one', 'two']);
    recovery.load(root.path); // Nothing is remembered about a lock.
    expect(recovery.problems, isEmpty);
  });

  test('on a full disk the data is shown from a copy', () async {
    create('history.db');
    final opened = openUserDatabase(
      at('history.db'),
      columns: _columns,
      prepare: (db) {
        // Only the real file is on the full disk.
        final file = db.select('PRAGMA database_list;').first['file'] as String;
        if (file.startsWith(root.resolveSymbolicLinksSync())) {
          throw SqliteException(13, 'database or disk is full');
        }
        _prepare(db);
      },
    );
    addTearDown(opened.db.dispose);
    expect(recovery.problems.single.kind, DataProblemKind.diskFull);
    expect(opened.location.isStandIn, isTrue);
    expect(_notes(opened.db), ['one', 'two']);
    opened.db.execute("INSERT INTO notes VALUES (9, 'not saved');");

    // Background isolates see the same stand-in.
    final location = opened.location;
    final count = await Isolate.run(() {
      final db = location.open(mode: OpenMode.readOnly);
      try {
        return _notes(db).length;
      } finally {
        db.dispose();
      }
    });
    expect(count, 3);

    final real = sqlite3.open(at('history.db'));
    addTearDown(real.dispose);
    expect(_notes(real), ['one', 'two']);
  });

  test(
    'a damaged download queue is kept and new downloads can be saved',
    () async {
      final local = LocalManager();
      await local.openLibrary();
      final queue = File(at('downloading_tasks.json'));
      // Nothing, half a list, and bytes that are not text.
      for (final damaged in [
        <int>[],
        '[{"type":'.codeUnits,
        [0xff, 0x00, 0x5a],
      ]) {
        recovery.load(at('none'));
        recovery.load(root.path);
        queue.writeAsBytesSync(damaged);
        local.restoreDownloadingTasks();
        final problem = recovery.problems.single;
        expect(problem.file, 'downloading_tasks.json');
        expect(problem.kind, DataProblemKind.damaged);
        expect(File(at(problem.keptAs!)).readAsBytesSync(), damaged);
        await local.saveCurrentDownloadingTasks();
        expect(queue.readAsStringSync(), '[]');
        recovery.dismiss(problem.file);
      }
    },
  );

  test('a library that is in use accepts no new downloads', () async {
    final db = sqlite3.open(at('local.db'));
    db.execute('CREATE TABLE comics (id TEXT);');
    db.execute('BEGIN EXCLUSIVE;');
    addTearDown(db.dispose);
    await LocalManager().openLibrary();
    expect(recovery.problems.single.file, 'local.db');
    expect(recovery.holdsSync, isFalse);
    expect(
      () => LocalManager().requireCatalog(),
      throwsA(isA<LibraryUnavailableException>()),
    );
  });

  group('WebDAV', () {
    late _Client client;
    late DataSync sync;

    setUp(() async {
      appdata.settings['webdav'] = ['https://example.invalid', '', ''];
      appdata.settings['dataVersion'] = 0;
      appdata.settings['dataRevision'] = '';
      appdata.implicitData['webdavAutoSync'] = true;
      appdata.searchHistory = ['in the backup'];
      client = _Client();
      sync = DataSync.forTesting(client);
      DataSync.instance = sync;
      await HistoryManager().init();
      HistoryManager().addHistory(_item(7));
      expect((await sync.uploadData()).data, isTrue);
      HistoryManager().close();
      File(at('history.db')).writeAsStringSync('not a database ' * 100);
      for (final suffix in ['-wal', '-shm']) {
        final file = File(at('history.db$suffix'));
        if (file.existsSync()) file.deleteSync();
      }
      await HistoryManager().init();
      appdata.searchHistory = ['newer on this device'];
    });

    test('nothing is uploaded or applied while history is new', () async {
      expect(HistoryManager().getAll(), isEmpty);
      expect((await sync.uploadData(automatic: true)).data, isFalse);
      expect((await sync.downloadData(automatic: true)).data, isFalse);
      expect((await sync.uploadData()).error, isTrue);
      expect(sync.lastError, isNotNull);
      expect(client.writes, 1);
    });

    test('a manual download brings back only the damaged database', () async {
      // The backup is not newer than this device, and is still used.
      final result = await sync.downloadData();
      expect(result.errorMessage, isNull);
      expect(HistoryManager().getAll().single.page, 7);
      expect(appdata.searchHistory, ['newer on this device']);
      expect(appdata.settings['dataVersion'], 1);
      expect(recovery.problems, isEmpty);
      expect((await sync.uploadData()).data, isTrue);
    });

    test('after dismissing, sync goes on with the new data', () async {
      recovery.dismiss('history.db');
      expect((await sync.uploadData()).data, isTrue);
      expect(client.writes, 2);
    });
  });
}
