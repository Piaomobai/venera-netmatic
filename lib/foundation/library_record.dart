import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'local.dart';
import 'log.dart';

/// `local_index.db` repeats what local.db lists.
///
/// local.db can be lost while the comic files, favorites and history remain,
/// and the latter two know a comic only by its id and source. With this record,
/// a comic found again in its folder gets back the ones it had.
///
/// It is attached to the library's connection and written one comic at a time,
/// so it costs little however large the library is. Entries of comics that
/// local.db does not list stay, unless removed: after local.db is lost it lists
/// none. Nothing here throws; the library works without its record.
class LibraryRecord {
  LibraryRecord._(this._db);

  /// The library's connection.
  final Database _db;

  static const _columns = [
    'id',
    'title',
    'subtitle',
    'tags',
    'directory',
    'chapters',
    'cover',
    'comic_type',
    'downloadedChapters',
    'created_at',
    'source_key',
  ];

  static final String _list = _columns.join(', ');

  /// Copies the rows of `c` that the record does not already hold.
  static final String _copy =
      '''
    INSERT OR REPLACE INTO record.comics ($_list)
    SELECT $_list FROM main.comics AS c
    WHERE NOT EXISTS (
      SELECT 1 FROM record.comics AS r
      WHERE ${_columns.map((name) => 'r.$name IS c.$name').join(' AND ')}
    )''';

  /// The record's comic is not one that local.db lists.
  static const _unlisted = '''
    NOT EXISTS (
      SELECT 1 FROM main.comics AS m
      WHERE m.id = record.comics.id AND m.comic_type = record.comics.comic_type
    )''';

  /// Attaches the record to [db] and brings it up to date. One that cannot be
  /// read is started over. Null when it cannot be used.
  static LibraryRecord? open(Database db, String dataPath) {
    final path = '$dataPath/local_index.db';
    for (var again = false; ; again = true) {
      try {
        db.execute('ATTACH DATABASE ? AS record;', [path]);
        try {
          final found = {
            for (final row in db.select('PRAGMA record.table_info(comics);'))
              (row['name'] as String).toLowerCase(),
          };
          if (found.isNotEmpty &&
              _columns.any((name) => !found.contains(name.toLowerCase()))) {
            throw const _OtherStructure();
          }
          // No sync to disk for every comic; closing the app loses nothing.
          db.execute('PRAGMA record.journal_mode = WAL;');
          db.execute('PRAGMA record.synchronous = NORMAL;');
          db.execute('''
            CREATE TABLE IF NOT EXISTS record.comics (
              id TEXT NOT NULL,
              title TEXT NOT NULL,
              subtitle TEXT NOT NULL,
              tags TEXT NOT NULL,
              directory TEXT NOT NULL,
              chapters TEXT NOT NULL,
              cover TEXT NOT NULL,
              comic_type INTEGER NOT NULL,
              downloadedChapters TEXT NOT NULL,
              created_at INTEGER,
              source_key TEXT,
              PRIMARY KEY (id, comic_type)
            );
          ''');
          db.execute(
            'CREATE INDEX IF NOT EXISTS record.comics_directory '
            'ON comics (directory);',
          );
          db.execute(_copy);
          if (db.updatedRows > 0) {
            // A folder belongs to the comic that has it now.
            db.execute('''
              DELETE FROM record.comics
              WHERE directory IN (SELECT directory FROM main.comics)
              AND $_unlisted''');
            // Not left in the log, which would double the space it takes.
            db.execute('PRAGMA record.wal_checkpoint(TRUNCATE);');
          }
          return LibraryRecord._(db);
        } catch (_) {
          db.execute('DETACH DATABASE record;');
          rethrow;
        }
      } catch (e, s) {
        Log.error('Library record', 'Could not open $path: $e', s);
        // 11: SQLITE_CORRUPT, 26: SQLITE_NOTADB.
        final damaged =
            e is _OtherStructure ||
            e is SqliteException &&
                (e.resultCode == 11 || e.resultCode == 26);
        if (again || !damaged || !_delete(path)) return null;
      }
    }
  }

  static bool _delete(String path) {
    try {
      for (final suffix in ['', '-wal', '-shm', '-journal']) {
        final file = File('$path$suffix');
        if (file.existsSync()) file.deleteSync();
      }
      return true;
    } on FileSystemException catch (e, s) {
      Log.error('Library record', 'Could not delete $path: $e', s);
      return false;
    }
  }

  /// Takes over what local.db says about the comic with [id] and [type].
  void save(String id, int type) => _guard(() {
    _db.execute('$_copy AND c.id = ? AND c.comic_type = ?', [id, type]);
    if (_db.updatedRows == 0) return;
    _db.execute(
      '''
      DELETE FROM record.comics
      WHERE directory = (
        SELECT directory FROM main.comics WHERE id = ? AND comic_type = ?
      )
      AND $_unlisted''',
      [id, type],
    );
  });

  /// Takes over every comic, after a change to many of them.
  void saveAll() => _guard(() => _db.execute(_copy));

  void remove(String id, int type) => _guard(() {
    _db.execute('DELETE FROM record.comics WHERE id = ? AND comic_type = ?;', [
      id,
      type,
    ]);
  });

  /// Comics the record holds and local.db does not list.
  List<LocalComic> lost() {
    final comics = <LocalComic>[];
    _guard(() {
      final rows = _db.select(
        'SELECT $_list FROM record.comics WHERE $_unlisted',
      );
      for (final row in rows) {
        try {
          comics.add(LocalComic.fromRow(row));
        } catch (e) {
          Log.error('Library record', 'Skipped an entry: $e');
        }
      }
    });
    return comics;
  }

  /// The highest numeric id the record holds for comics of [type].
  int highestId(int type) {
    var highest = 0;
    _guard(() {
      final rows = _db.select(
        '''
        SELECT MAX(CAST(id AS INTEGER)) FROM record.comics
        WHERE comic_type = ? AND id NOT GLOB '*[^0-9]*';''',
        [type],
      );
      highest = (rows.first[0] as int?) ?? 0;
    });
    return highest;
  }

  void _guard(void Function() run) {
    try {
      run();
    } catch (e, s) {
      Log.error('Library record', e, s);
    }
  }
}

/// The record's table lacks columns, so it is as unusable as a damaged one.
class _OtherStructure implements Exception {
  const _OtherStructure();

  @override
  String toString() => 'unexpected columns in comics';
}
