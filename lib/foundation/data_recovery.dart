import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import 'log.dart';

/// Why one of the user's data files is not in use.
enum DataProblemKind {
  /// The content can't be read. The file was set aside and a new one started.
  damaged,

  /// Another program holds the file. It is left alone.
  busy,

  /// No space left. The file is left alone.
  diskFull,

  /// It can't be opened for another reason. It is left alone.
  unreadable,
}

class DataProblem {
  const DataProblem(this.file, this.kind, [this.keptAs]);

  /// Name inside the data folder, such as `history.db`.
  final String file;
  final DataProblemKind kind;

  /// Name of the preserved original inside the data folder.
  final String? keptAs;
}

/// A file that is only unavailable, so nothing was started in its place.
class DataUnavailableException implements Exception {
  const DataUnavailableException(this.problems);

  /// For a single file that failed to open with [error].
  DataUnavailableException.of(String file, Object error)
    : problems = [DataProblem(file, _kindOf(error))];

  final List<DataProblem> problems;

  @override
  String toString() => [
    for (final problem in problems)
      switch (problem.kind) {
        DataProblemKind.busy => '${problem.file} is in use by another program.',
        DataProblemKind.diskFull => 'Storage is full: ${problem.file}.',
        _ => '${problem.file} could not be opened.',
      },
    'Nothing was changed. Resolve this and try again.',
  ].join(' ');
}

/// What startup found wrong with the user's data.
///
/// Damaged files stay listed, also across restarts, until the user restores or
/// dismisses them. Files that could not be opened are listed for this run only.
class DataRecovery with ChangeNotifier {
  DataRecovery._();

  static final DataRecovery instance = DataRecovery._();

  /// Files that WebDAV sync and the app data backup on a NAS carry. A new,
  /// empty one must not replace the good copy stored there.
  static const syncedFiles = {'history.db', 'local_favorite.db'};

  static const _recordName = 'data_recovery.json';

  String? _root;
  final _damaged = <String, DataProblem>{};
  final _unavailable = <String, DataProblem>{};

  /// Reads what earlier runs recorded. Call before opening any database.
  void load(String dataPath) {
    _root = dataPath;
    _damaged.clear();
    _unavailable.clear();
    final file = File('$dataPath/$_recordName');
    try {
      if (!file.existsSync()) return;
      final list = jsonDecode(file.readAsStringSync()) as List;
      for (final entry in list) {
        final name = entry['file'] as String;
        _damaged[name] = DataProblem(
          name,
          DataProblemKind.damaged,
          entry['keptAs'] as String?,
        );
      }
    } catch (e, s) {
      Log.error('Data', 'Could not read $_recordName: $e', s);
    }
  }

  List<DataProblem> get problems => [
    ..._unavailable.values,
    ..._damaged.values,
  ];

  bool isUnavailable(String file) => _unavailable.containsKey(file);

  bool get hasUnavailable => _unavailable.isNotEmpty;

  /// Whether [file] is not in use, so what it lists cannot be taken to be gone.
  bool holds(String file) =>
      _damaged.containsKey(file) || _unavailable.containsKey(file);

  /// Whether syncing now could replace a good copy elsewhere with a new file.
  bool get holdsSync => syncedFiles.any(holds);

  /// Damaged files that a WebDAV backup can bring back.
  Set<String> get restorable => _unavailable.keys.any(syncedFiles.contains)
      ? const {}
      : _damaged.keys.where(syncedFiles.contains).toSet();

  void reportDamaged(String file, String keptAs) {
    _damaged[file] = DataProblem(file, DataProblemKind.damaged, keptAs);
    _save();
    notifyListeners();
  }

  void reportUnavailable(String file, DataProblemKind kind) {
    _unavailable[file] = DataProblem(file, kind);
    notifyListeners();
  }

  void reportAvailable(String file) {
    if (_unavailable.remove(file) != null) notifyListeners();
  }

  /// The user has dealt with a damaged file, or wants to go on without it.
  void dismiss(String file) {
    if (_damaged.remove(file) == null) return;
    _save();
    notifyListeners();
  }

  void _save() {
    final root = _root;
    if (root == null) return;
    final file = File('$root/$_recordName');
    try {
      if (_damaged.isEmpty) {
        if (file.existsSync()) file.deleteSync();
        return;
      }
      final temp = File('${file.path}.tmp');
      temp.writeAsStringSync(
        jsonEncode([
          for (final problem in _damaged.values)
            {'file': problem.file, 'keptAs': problem.keptAs},
        ]),
        flush: true,
      );
      temp.renameSync(file.path);
    } on FileSystemException catch (e, s) {
      Log.error('Data', 'Could not write $_recordName: $e', s);
    }
  }
}

/// Where a database is, in a form that another isolate can open.
class DatabaseLocation {
  const DatabaseLocation(this.path, [this.vfs]);

  final String path;

  /// `memdb` for the in-memory stand-in of a file that is unavailable.
  final String? vfs;

  bool get isStandIn => vfs != null;

  Database open({OpenMode mode = OpenMode.readWriteCreate}) =>
      sqlite3.open(path, vfs: vfs, mode: mode);
}

class OpenedDatabase {
  const OpenedDatabase(this.db, this.location);

  final Database db;
  final DatabaseLocation location;
}

class _Damaged implements Exception {
  const _Damaged(this.reason);

  final String reason;

  @override
  String toString() => reason;
}

/// Opens a database that holds the user's own data. It never deletes or empties
/// one:
///
/// - Content that can't be read is renamed to `<name>.damaged-<time>` and a new
///   database is started in its place.
/// - A file that is locked, or that a full disk keeps from opening, is not
///   touched. An in-memory copy (empty if the file can't be read) stands in
///   until the next start, and nothing is written back.
///
/// [columns] lists the columns that existing tables must have. [prepare] creates
/// and upgrades tables.
OpenedDatabase openUserDatabase(
  String path, {
  required Map<String, Set<String>> columns,
  required void Function(Database db) prepare,
}) {
  final name = File(path).uri.pathSegments.last;
  final recovery = DataRecovery.instance;
  recovery.reportAvailable(name);
  try {
    try {
      return _openChecked(path, columns, prepare);
    } on _Damaged catch (e) {
      Log.error('Data', '$name is damaged: $e');
      final keptAs = setAsideDamaged(path);
      final opened = _openChecked(path, columns, prepare);
      recovery.reportDamaged(name, keptAs);
      return opened;
    }
  } catch (e, s) {
    Log.error('Data', 'Could not open $name: $e', s);
    final kind = _kindOf(e);
    recovery.reportUnavailable(name, kind);
    return _standIn(path, kind, prepare);
  }
}

OpenedDatabase _openChecked(
  String path,
  Map<String, Set<String>> columns,
  void Function(Database db) prepare,
) {
  final file = File(path);
  if (!file.existsSync()) {
    _create(path, prepare);
  } else if (file.lengthSync() == 0) {
    // SQLite would take this for a new database.
    throw const _Damaged('the file is empty');
  }
  Database? db;
  try {
    db = sqlite3.open(path);
    db.execute('PRAGMA busy_timeout = 5000;');
    _check(db, columns);
    prepare(db);
    return OpenedDatabase(db, DatabaseLocation(path));
  } on SqliteException catch (e) {
    db?.dispose();
    // 11: SQLITE_CORRUPT, 26: SQLITE_NOTADB.
    if (e.resultCode == 11 || e.resultCode == 26) throw _Damaged(e.toString());
    rethrow;
  } catch (_) {
    db?.dispose();
    rethrow;
  }
}

/// Builds a new database beside [path] and renames it into place, so that an
/// empty file at [path] always means that its content was lost, never that the
/// app was closed while creating it.
void _create(String path, void Function(Database db) prepare) {
  // Without the database itself, SQLite decides what to do with its journal.
  if (File('$path-wal').existsSync() || File('$path-journal').existsSync()) {
    return;
  }
  final temp = '$path.new';
  void discard() {
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      final file = File('$temp$suffix');
      if (file.existsSync()) file.deleteSync();
    }
  }

  discard(); // Left by a run that was stopped here.
  try {
    final db = sqlite3.open(temp);
    try {
      prepare(db);
    } finally {
      db.dispose();
    }
    File(temp).renameSync(path);
  } catch (_) {
    discard();
    rethrow;
  }
}

String _quoted(String name) => '"${name.replaceAll('"', '""')}"';

void _check(Database db, Map<String, Set<String>> columns) {
  final report = db.select('PRAGMA quick_check;');
  if (report.length != 1 || report.first.values.first != 'ok') {
    // quick_check also reports harmless bookkeeping errors, so only give up
    // when the rows can't be read or the indexes can't be rebuilt.
    final tables = db.select(
      "SELECT name FROM sqlite_master WHERE type = 'table';",
    );
    for (final table in tables) {
      db.select('SELECT * FROM ${_quoted(table['name'] as String)};');
    }
    db.execute('REINDEX;');
  }
  for (final entry in columns.entries) {
    final found = {
      for (final row in db.select('SELECT name FROM pragma_table_info(?);', [
        entry.key,
      ]))
        (row['name'] as String).toLowerCase(),
    };
    if (found.isEmpty) continue; // Not created yet.
    if (entry.value.any((c) => !found.contains(c.toLowerCase()))) {
      throw _Damaged('unexpected columns in ${entry.key}');
    }
  }
}

/// Renames a damaged data file, and for a database the files SQLite keeps beside
/// it, so that it survives. Returns the new name of the file.
String setAsideDamaged(String path) {
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final stamp =
      '${now.year}${two(now.month)}${two(now.day)}-'
      '${two(now.hour)}${two(now.minute)}${two(now.second)}';
  var target = '$path.damaged-$stamp';
  for (var i = 2; File(target).existsSync(); i++) {
    target = '$path.damaged-$stamp-$i';
  }
  File(path).renameSync(target);
  try {
    // A journal left behind would be applied to the new database.
    for (final suffix in ['-wal', '-journal']) {
      final file = File('$path$suffix');
      if (file.existsSync()) file.renameSync('$target$suffix');
    }
  } catch (_) {
    File(target).renameSync(path);
    rethrow;
  }
  try {
    final index = File('$path-shm');
    if (index.existsSync()) index.deleteSync();
  } on FileSystemException {
    // Only a cache of the journal; SQLite rebuilds it.
  }
  return File(target).uri.pathSegments.last;
}

DataProblemKind _kindOf(Object error) {
  if (error is SqliteException) {
    // 5: SQLITE_BUSY, 6: SQLITE_LOCKED, 15: SQLITE_PROTOCOL.
    if (const {5, 6, 15}.contains(error.resultCode)) return DataProblemKind.busy;
    // 13: SQLITE_FULL. The rest are the I/O errors of a write, a sync or
    // growing the WAL index, which is how a full disk shows up.
    if (error.resultCode == 13 ||
        const {778, 1034, 4874}.contains(error.extendedResultCode)) {
      return DataProblemKind.diskFull;
    }
  }
  if (error is FileSystemException && error.osError?.errorCode == 28) {
    return DataProblemKind.diskFull;
  }
  return DataProblemKind.unreadable;
}

int _standIns = 0;

OpenedDatabase _standIn(
  String path,
  DataProblemKind kind,
  void Function(Database db) prepare,
) {
  final name = File(path).uri.pathSegments.last;
  // Names starting with "/" are shared by every connection in the process.
  var location = DatabaseLocation('/venera-stand-in-${_standIns++}-$name', 'memdb');
  Database db;
  try {
    db = location.open();
  } on SqliteException catch (e, s) {
    // A system SQLite without memdb: background reads of this file will fail.
    Log.error('Data', 'No shared in-memory database: $e', s);
    location = const DatabaseLocation(':memory:', 'default');
    db = sqlite3.openInMemory();
  }
  // Waiting for a locked file once was enough.
  if (kind != DataProblemKind.busy) _copyInto(path, db);
  prepare(db);
  return OpenedDatabase(db, location);
}

/// Shows what can still be read. Exclusive locking needs no WAL index file, so
/// this also works on a full disk.
void _copyInto(String path, Database target) {
  if (!File(path).existsSync()) return;
  Database? source;
  try {
    source = sqlite3.open(path);
    source.execute('PRAGMA locking_mode = EXCLUSIVE;');
    final objects = source.select(
      'SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL '
      "AND name NOT LIKE 'sqlite~_%' ESCAPE '~' ORDER BY type != 'table';",
    );
    target.execute('BEGIN;');
    for (final object in objects) {
      target.execute(object['sql'] as String);
      if (object['type'] != 'table') continue;
      final table = _quoted(object['name'] as String);
      final rows = source.select('SELECT * FROM $table;');
      if (rows.isEmpty) continue;
      final insert = target.prepare(
        'INSERT INTO $table (${rows.columnNames.map(_quoted).join(',')}) '
        'VALUES (${rows.columnNames.map((_) => '?').join(',')});',
      );
      try {
        for (final row in rows) {
          insert.execute(row.values);
        }
      } finally {
        insert.dispose();
      }
    }
    target.execute('COMMIT;');
  } catch (e, s) {
    if (!target.autocommit) target.execute('ROLLBACK;');
    Log.error('Data', 'Could not copy $path: $e', s);
  } finally {
    source?.dispose();
  }
}
