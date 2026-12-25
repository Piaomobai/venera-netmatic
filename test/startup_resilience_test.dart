import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/cache_manager.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/network/cookie_jar.dart';
import 'package:venera_netmatic/utils/init.dart';

class _Flaky with Init {
  int attempts = 0;
  bool broken = true;

  @override
  Future<void> doInit() async {
    attempts++;
    if (broken) throw const FormatException('unreadable');
  }
}

/// Breaks the record of one row and leaves every page intact, as the app before
/// the index could keep running over. With [indexed], the damage happens after
/// the indexes exist, so it only shows when that row is read.
String damageOneRow(String path, {bool indexed = false}) {
  String keyOf(int i) => 'key-$i-${'x' * 60}';
  final db = sqlite3.open(path);
  db.execute(
    'CREATE TABLE cache (key TEXT PRIMARY KEY NOT NULL, dir TEXT NOT NULL,'
    ' name TEXT NOT NULL, expires INTEGER NOT NULL, type TEXT)',
  );
  if (indexed) CacheManager.ensureIndexes(db);
  for (var i = 0; i < 500; i++) {
    db.execute(
      'INSERT INTO cache (key, dir, name, expires) VALUES (?, ?, ?, ?)',
      [keyOf(i), '1', 'name-$i', i],
    );
  }
  final pageSize = db.select('PRAGMA page_size').first.values.first as int;
  db.dispose();
  final file = File(path);
  final bytes = file.readAsBytesSync();
  // The table's copy of the key, not the one in the primary key index: only
  // table leaf pages start with 0x0d.
  final text = String.fromCharCodes(bytes);
  var key = text.indexOf('key-250-');
  while (key >= 0 && bytes[key ~/ pageSize * pageSize] != 0x0d) {
    key = text.indexOf('key-250-', key + 1);
  }
  expect(key, greaterThan(0));
  bytes.fillRange(key - 6, key, 0xff);
  file.writeAsBytesSync(bytes);
  return keyOf(250);
}

void main() {
  late Directory directory;
  late String path;

  setUp(() async {
    Log.clear();
    directory = await Directory.systemTemp.createTemp('venera-startup-');
    path = '${directory.path}/cache.db';
  });

  tearDown(() => directory.delete(recursive: true));

  void expectUsable(Database db) {
    db.execute(
      'INSERT INTO cache (key, dir, name, expires) VALUES (?, ?, ?, ?)',
      ['k', '1', 'n', 1],
    );
    expect(db.select('SELECT dir, name FROM cache'), hasLength(1));
    db.dispose();
  }

  test('a cache index with damaged pages is replaced', () {
    final db = sqlite3.open(path);
    db.execute(
      'CREATE TABLE cache (key TEXT PRIMARY KEY NOT NULL, dir TEXT NOT NULL,'
      ' name TEXT NOT NULL, expires INTEGER NOT NULL, type TEXT)',
    );
    for (var i = 0; i < 2000; i++) {
      db.execute(
        'INSERT INTO cache (key, dir, name, expires) VALUES (?, ?, ?, ?)',
        ['key-$i-${'x' * 80}', '1', 'name-$i', i],
      );
    }
    final pageSize = db.select('PRAGMA page_size').first.values.first as int;
    db.dispose();
    final file = File(path);
    final bytes = file.readAsBytesSync();
    final middle = bytes.length ~/ pageSize ~/ 2;
    bytes.fillRange(middle * pageSize, (middle + 3) * pageSize, 0x5a);
    file.writeAsBytesSync(bytes);

    final opened = CacheManager.openDatabase(path);
    expect(opened.select('SELECT * FROM cache'), isEmpty);
    expectUsable(opened);
  });

  test('a cache index with another layout is replaced', () {
    sqlite3.open(path)
      ..execute('CREATE TABLE cache (key TEXT PRIMARY KEY, value TEXT)')
      ..dispose();
    expectUsable(CacheManager.openDatabase(path));
  });

  test('a healthy cache index keeps its entries', () {
    final first = CacheManager.openDatabase(path);
    first.execute(
      'INSERT INTO cache (key, dir, name, expires) VALUES (?, ?, ?, ?)',
      ['kept', '1', 'n', 1],
    );
    first.dispose();
    final again = CacheManager.openDatabase(path);
    expect(again.select('SELECT key FROM cache').single['key'], 'kept');
    again.dispose();
  });

  test('one damaged row is enough to need a new cache index', () {
    damageOneRow(path);
    final broken = sqlite3.open(path);
    expect(
      () => CacheManager.ensureIndexes(broken),
      throwsA(isA<SqliteException>()),
    );
    broken.dispose();

    expectUsable(CacheManager.openDatabase(path));
  });

  test('a locked cache index is neither deleted nor fatal', () {
    final holder = sqlite3.open(path)
      ..execute('PRAGMA journal_mode = WAL')
      ..execute(
        'CREATE TABLE cache (key TEXT PRIMARY KEY NOT NULL, dir TEXT NOT NULL,'
        ' name TEXT NOT NULL, expires INTEGER NOT NULL, type TEXT)',
      )
      ..execute("INSERT INTO cache VALUES ('kept', '1', 'n', 1, NULL)")
      ..execute('BEGIN IMMEDIATE');
    final opened = CacheManager.openDatabase(path);
    expect(opened.select('SELECT key FROM cache').single['key'], 'kept');
    opened.dispose();
    holder
      ..execute('COMMIT')
      ..dispose();
  });

  void useCache({required String cachePath}) {
    App.dataPath = directory.path;
    App.cachePath = cachePath;
    addTearDown(() => CacheManager.instance = null);
  }

  test('a cache that cannot be used at all is not an error', () async {
    // Neither the folder nor the index can be created.
    File('${directory.path}/blocked').writeAsStringSync('');
    Directory(path).createSync();
    useCache(cachePath: '${directory.path}/blocked');
    final cache = CacheManager();
    expect(await cache.findCache('page'), isNull);
    await cache.writeCache('page', [1, 2, 3]);
    expect(await cache.findCache('page'), isNull);
    await cache.delete('page');
    await cache.checkCache();
    await cache.clear();
  });

  test('cache damage found while reading is not passed on', () async {
    final key = damageOneRow(path, indexed: true);
    useCache(cachePath: directory.path);
    final cache = CacheManager();
    expect(await cache.findCache(key), isNull);
    await cache.writeCache(key, [1, 2, 3]);
    expect((await cache.findCache(key))!.readAsBytesSync(), [1, 2, 3]);
  });

  test('startup does not depend on the image cache', () {
    // The app reads comics from the network, so nothing on the way to the first
    // screen may open the cache. It opens when an image first needs it.
    for (final source in [
      'lib/main.dart',
      'lib/init.dart',
      'lib/foundation/app.dart',
      'lib/headless.dart',
    ]) {
      final code = File(source).readAsStringSync();
      expect(code, isNot(contains('CacheManager()')), reason: source);
      expect(code, isNot(contains("cache_manager.dart")), reason: source);
    }
  });

  test('an unreadable synced settings file does not stop saving', () async {
    File('${directory.path}/syncdata.json').writeAsBytesSync([0xff, 0xfe, 0]);
    App.dataPath = directory.path;
    await appdata.saveData(false);
    for (final name in ['syncdata.json', 'appdata.json']) {
      expect(
        jsonDecode(File('${directory.path}/$name').readAsStringSync()),
        containsPair('settings', isA<Map>()),
        reason: name,
      );
    }
  });

  test('an unusable cookie database does not stop the app', () async {
    Directory('${directory.path}/cookie.db').createSync();
    App.dataPath = directory.path;
    App.isInitialized = true;
    addTearDown(() {
      SingleInstanceCookieJar.instance?.dispose();
      SingleInstanceCookieJar.instance = null;
      App.isInitialized = false;
    });
    final jar = await SingleInstanceCookieJar.createInstance();
    final uri = Uri.parse('https://source.example/');
    jar.saveFromResponse(uri, [Cookie('session', 'kept')]);
    expect(jar.loadForRequestCookieHeader(uri), 'session=kept');
  });

  test('waiting after a failed init does not wait forever', () async {
    final flaky = _Flaky();
    await expectLater(flaky.init(), throwsFormatException);
    await expectLater(
      flaky.ensureInit().timeout(const Duration(seconds: 1)),
      throwsFormatException,
    );
    flaky.broken = false;
    await flaky.ensureInit().timeout(const Duration(seconds: 1));
    expect(flaky.isInitialized, isTrue);
    expect(flaky.attempts, 3);
  });
}
