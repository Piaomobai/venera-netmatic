import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/utils/io.dart';

import 'app.dart';
import 'appdata.dart';
import 'log.dart';

void _configureCacheDb(Database db) {
  try {
    db.execute('PRAGMA journal_mode = WAL;');
  } catch (_) {}
  db.execute('PRAGMA busy_timeout = 5000;');
}

/// Keeps downloaded images so they need not be fetched again. It is optional:
/// the app reads comics from the network with or without it, so startup must
/// not open it, and no failure here may reach a caller.
class CacheManager {
  static String get cachePath => '${App.cachePath}/cache';

  static CacheManager? instance;

  late final String _dbPath;

  late Database _db;

  int? _currentSize;

  /// size in bytes
  int get currentSize => _currentSize ?? 0;

  int dir = 0;

  int _limitSize = 2 * 1024 * 1024 * 1024;

  static Future<int> _scanDir(String dbPath, String dir) async {
    var res = await Isolate.run(() async {
      int totalSize = 0;
      List<String> unmanagedFiles = [];
      final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
      try {
        db.execute('PRAGMA busy_timeout = 5000;');
        await for (var file in Directory(dir).list(recursive: true)) {
          if (file is File) {
            var size = await file.length();
            var segments = file.uri.pathSegments;
            var name = segments.last;
            var dirName = segments.elementAtOrNull(segments.length - 2) ?? "*";
            var res = db.select(
              '''
              SELECT 1 FROM cache
              WHERE dir = ? AND name = ?
            ''',
              [dirName, name],
            );
            if (res.isEmpty) {
              unmanagedFiles.add(file.path);
            } else {
              totalSize += size;
            }
          }
        }
      } finally {
        db.dispose();
      }
      return {'totalSize': totalSize, 'unmanagedFiles': unmanagedFiles};
    });
    // delete unmanaged files
    // Only modify the database in the main isolate to avoid deadlock
    var totalSize = res['totalSize'] as int;
    for (var filePath in res['unmanagedFiles'] as List<String>) {
      var file = File(filePath);
      var segments = file.uri.pathSegments;
      var name = segments.last;
      var dirName = segments.elementAtOrNull(segments.length - 2) ?? "*";
      final existsInDb = CacheManager()._db.select(
        '''
        SELECT 1 FROM cache
        WHERE dir = ? AND name = ?
      ''',
        [dirName, name],
      );
      if (existsInDb.isNotEmpty) {
        if (await file.exists()) {
          totalSize += await file.length();
        }
        continue;
      }
      if (await file.exists()) {
        await file.delete();
      }
      CacheManager()._db.execute(
        '''
        DELETE FROM cache
        WHERE dir = ? AND name = ?
      ''',
        [dirName, name],
      );
    }
    return totalSize;
  }

  CacheManager._create() {
    _dbPath = '${App.dataPath}/cache.db';
    try {
      Directory(cachePath).createSync(recursive: true);
    } catch (e, s) {
      Log.error('Cache', 'Cannot create the cache folder: $e', s);
    }
    _db = openDatabase(_dbPath);
    final limit = appdata.settings['cacheSize'];
    if (limit is int) setLimitSize(limit);
    _scanDir(_dbPath, cachePath)
        .then((value) {
          _currentSize = value;
          return checkCache();
        })
        .catchError((Object e, StackTrace s) {
          Log.error('Cache', 'Cannot measure the cache: $e', s);
        });
  }

  static const _schema = '''
    CREATE TABLE IF NOT EXISTS cache (
      key TEXT PRIMARY KEY NOT NULL,
      dir TEXT NOT NULL,
      name TEXT NOT NULL,
      expires INTEGER NOT NULL,
      type TEXT
    )
  ''';

  /// SQLITE_ERROR (another table layout), SQLITE_CORRUPT and SQLITE_NOTADB.
  static const _damagedCodes = {1, 11, 26};

  /// Opens the cache index. It only describes files that can be fetched again,
  /// so a damaged one is replaced, and if none can be opened it is kept in
  /// memory for this run.
  static Database openDatabase(String path) {
    Database open(String target) {
      final db = sqlite3.open(target);
      try {
        _configureCacheDb(db);
        db.execute(_schema);
        try {
          ensureIndexes(db);
        } on SqliteException catch (e, s) {
          if (_damagedCodes.contains(e.resultCode)) rethrow;
          // Such as a full disk or a lock: lookups are only slower without.
          Log.error('Cache', 'Cannot index the cache: $e', s);
        }
        return db;
      } catch (_) {
        db.dispose();
        rethrow;
      }
    }

    try {
      try {
        return open(path);
      } on SqliteException catch (e, s) {
        if (!_damagedCodes.contains(e.resultCode)) rethrow;
        Log.error('Cache', 'Replacing the damaged cache index: $e', s);
      }
      _deleteDatabase(path);
      return open(path);
    } catch (e, s) {
      Log.error('Cache', 'Cannot open the cache index: $e', s);
      return open(':memory:');
    }
  }

  static void _deleteDatabase(String path) {
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      final file = File('$path$suffix');
      if (file.existsSync()) file.deleteSync();
    }
  }

  void _onError(Object error, StackTrace stack) {
    Log.error('Cache', 'Cache failed: $error', stack);
    if (error is SqliteException &&
        (error.resultCode == 11 || error.resultCode == 26)) {
      try {
        _db.dispose();
        _deleteDatabase(_dbPath);
      } catch (e, s) {
        Log.error('Cache', 'Cannot replace the cache index: $e', s);
      }
      _db = openDatabase(_dbPath);
    }
  }

  /// Apply to pre-existing caches as well as newly created databases.
  static void ensureIndexes(Database db) {
    db.execute('CREATE INDEX IF NOT EXISTS ix_file ON cache(dir, name)');
    db.execute('CREATE INDEX IF NOT EXISTS ix_expiry ON cache(expires)');
  }

  /// Get the singleton instance of CacheManager.
  factory CacheManager() => instance ??= CacheManager._create();

  /// set cache size limit in MB
  void setLimitSize(int size) {
    _limitSize = size * 1024 * 1024;
  }

  /// Write cache to disk.
  ///
  /// A failure (such as a full disk) is logged, not thrown: the caller already
  /// has the bytes, so the image can still be shown.
  Future<void> writeCache(
    String key,
    List<int> data, [
    int duration = 7 * 24 * 60 * 60 * 1000,
  ]) async {
    await delete(key);
    this.dir++;
    this.dir %= 100;
    var dir = this.dir;
    var name = md5.convert(utf8.encode(key)).toString();
    var file = File('$cachePath/$dir/$name');
    var expires = DateTime.now().millisecondsSinceEpoch + duration;
    try {
      await file.create(recursive: true);
      await file.writeAsBytes(data);
    } catch (e, s) {
      Log.error('Cache', 'Failed to write cache: $e', s);
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
      return;
    }
    // Only listed once complete, so a concurrent reader (or the next launch
    // after being killed mid-write) never sees half a file.
    try {
      _db.execute(
        '''
        INSERT OR REPLACE INTO cache (key, dir, name, expires) VALUES (?, ?, ?, ?)
      ''',
        [key, dir.toString(), name, expires],
      );
    } catch (e, s) {
      _onError(e, s);
      return;
    }
    if (_currentSize != null) {
      _currentSize = _currentSize! + data.length;
    }
    checkCacheIfRequired();
  }

  /// Find cache by key.
  /// If cache is expired, it will be deleted and return null.
  /// If cache is not found, it will return null.
  /// If cache is found, it will return the file, and update the expires time.
  Future<File?> findCache(String key) async {
    try {
      return await _findCache(key);
    } catch (e, s) {
      _onError(e, s);
      return null;
    }
  }

  Future<File?> _findCache(String key) async {
    var res = _db.select(
      '''
      SELECT * FROM cache
      WHERE key = ?
    ''',
      [key],
    );
    if (res.isEmpty) {
      return null;
    }
    var row = res.first;
    var dir = row[1] as String;
    var name = row[2] as String;
    var expires = row[3] as int;
    var file = File('$cachePath/$dir/$name');
    var now = DateTime.now().millisecondsSinceEpoch;
    if (expires < now) {
      // expired
      _db.execute(
        '''
        DELETE FROM cache
        WHERE key = ?
      ''',
        [key],
      );
      if (await file.exists()) {
        final size = await file.length();
        await file.delete();
        if (_currentSize != null) {
          _currentSize = (_currentSize! - size).clamp(0, 1 << 62);
        }
      }
      return null;
    }
    if (await file.exists()) {
      // update time
      var expires = now + 7 * 24 * 60 * 60 * 1000;
      _db.execute(
        '''
        UPDATE cache
        SET expires = ?
        WHERE key = ?
      ''',
        [expires, key],
      );
      return file;
    } else {
      _db.execute(
        '''
        DELETE FROM cache
        WHERE key = ?
      ''',
        [key],
      );
    }
    return null;
  }

  bool _isChecking = false;

  /// Check cache size and delete expired cache.
  /// Only check cache if current size is greater than limit size.
  void checkCacheIfRequired() {
    if (_currentSize != null && _currentSize! > _limitSize) {
      checkCache();
    }
  }

  /// Check cache size and delete expired cache.
  /// If current size is greater than limit size,
  /// delete cache until current size is less than limit size.
  Future<void> checkCache() async {
    if (_isChecking) {
      return;
    }
    _isChecking = true;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      var res = _db.select(
        '''
        SELECT * FROM cache
        WHERE expires < ?
      ''',
        [now],
      );
      for (var row in res) {
        var dir = row[1] as String;
        var name = row[2] as String;
        var file = File('$cachePath/$dir/$name');
        if (await file.exists()) {
          var size = await file.length();
          if (_currentSize != null) {
            _currentSize = (_currentSize! - size).clamp(0, 1 << 62);
          }
          await file.delete();
        }
      }
      if (res.isNotEmpty) {
        _db.execute(
          '''
        DELETE FROM cache
        WHERE expires < ?
      ''',
          [now],
        );
      }

      while (_currentSize != null && _currentSize! > _limitSize) {
        var res = _db.select('''
          SELECT * FROM cache
          ORDER BY expires ASC
          limit 10
        ''');
        if (res.isEmpty) {
          // There are many files unmanaged by the cache manager.
          // Clear all cache.
          await Directory(cachePath).delete(recursive: true);
          Directory(cachePath).createSync(recursive: true);
          _currentSize = 0;
          break;
        }
        for (var row in res) {
          var key = row[0] as String;
          var dir = row[1] as String;
          var name = row[2] as String;
          var file = File('$cachePath/$dir/$name');
          if (await file.exists()) {
            var size = await file.length();
            await file.delete();
            _db.execute(
              '''
              DELETE FROM cache
              WHERE key = ?
            ''',
              [key],
            );
            if (_currentSize != null) {
              _currentSize = (_currentSize! - size).clamp(0, 1 << 62);
              if (_currentSize! <= _limitSize) {
                break;
              }
            }
          } else {
            _db.execute(
              '''
              DELETE FROM cache
              WHERE key = ?
            ''',
              [key],
            );
          }
        }
      }
    } catch (e, s) {
      _onError(e, s);
    } finally {
      _isChecking = false;
    }
  }

  /// Delete cache by key.
  Future<void> delete(String key) async {
    try {
      await _delete(key);
    } catch (e, s) {
      _onError(e, s);
    }
  }

  Future<void> _delete(String key) async {
    var res = _db.select(
      '''
      SELECT * FROM cache
      WHERE key = ?
    ''',
      [key],
    );
    if (res.isEmpty) {
      return;
    }
    var row = res.first;
    var dir = row[1] as String;
    var name = row[2] as String;
    var file = File('$cachePath/$dir/$name');
    var fileSize = 0;
    if (await file.exists()) {
      fileSize = await file.length();
      await file.delete();
    }
    _db.execute(
      '''
      DELETE FROM cache
      WHERE key = ?
    ''',
      [key],
    );
    if (_currentSize != null) {
      _currentSize = _currentSize! - fileSize;
    }
  }

  /// Delete all cache.
  Future<void> clear() async {
    try {
      final directory = Directory(cachePath);
      if (await directory.exists()) await directory.delete(recursive: true);
      directory.createSync(recursive: true);
      _db.execute('DELETE FROM cache');
      _currentSize = 0;
    } catch (e, s) {
      _onError(e, s);
    }
  }
}
