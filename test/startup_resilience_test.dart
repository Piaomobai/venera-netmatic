import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/cache_manager.dart';
import 'package:venera_netmatic/foundation/log.dart';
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
