import 'dart:convert';

import 'io.dart';

/// Directory rename is the commit point. Until that point any interruption
/// restores the original files, including databases that did not yet exist.
class RestoreJournal {
  RestoreJournal(this.root);
  final String root;
  Directory get _stage => Directory(FilePath.join(root, '.restore-stage'));
  Directory get _pending => Directory(FilePath.join(root, '.restore-pending'));
  Directory get _done => Directory(FilePath.join(root, '.restore-complete'));
  FileSystemEntity _entry(String directory, String name) {
    final path = FilePath.join(directory, name);
    return name == 'comic_source' ? Directory(path) : File(path);
  }

  static final _allowed = {
    'comic_source',
    for (final settings in ['appdata.json', 'syncdata.json']) ...[
      settings,
      '$settings.bak',
    ],
    for (final db in ['history', 'cookie', 'local_favorite', 'scheduler'])
      for (final suffix in ['', '-wal', '-shm', '-journal']) '$db.db$suffix',
  };

  /// Called after taking the process lock, before opening any database.
  void recover() {
    for (final stale in [_stage, _done]) {
      if (stale.existsSync()) stale.deleteSync(recursive: true);
    }
    if (!_pending.existsSync()) return;
    final inventory =
        jsonDecode(
              File(
                FilePath.join(_pending.path, 'inventory.json'),
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    for (final entry in inventory.entries) {
      if (!_allowed.contains(entry.key) || entry.value is! bool) {
        throw const FormatException('Invalid restore journal');
      }
      final live = _entry(root, entry.key);
      final old = _entry(_pending.path, entry.key);
      // Missing backup + originally present means either not moved yet or
      // already restored during an earlier interrupted rollback.
      if (entry.value == true && !old.existsSync()) continue;
      if (live.existsSync()) live.deleteSync(recursive: true);
      if (old.existsSync()) old.renameSync(live.path);
    }
    commit();
  }

  void begin(Set<String> names) {
    if (_pending.existsSync()) throw StateError('Restore already pending');
    if (_done.existsSync()) _done.deleteSync(recursive: true);
    final inventory = <String, bool>{};
    for (final name in names) {
      if (!_allowed.contains(name)) throw ArgumentError.value(name);
      final suffixes = name.endsWith('.db')
          ? ['', '-wal', '-shm', '-journal']
          : name.endsWith('.json')
          ? ['', '.bak']
          : [''];
      for (final suffix in suffixes) {
        final key = '$name$suffix';
        inventory[key] = _entry(root, key).existsSync();
      }
    }
    _stage.createSync();
    File(
      FilePath.join(_stage.path, 'inventory.json'),
    ).writeAsStringSync(jsonEncode(inventory), flush: true);
    _stage.renameSync(_pending.path);
    for (final name in inventory.keys) {
      if (inventory[name] != true) continue;
      final live = _entry(root, name);
      final old = _entry(_pending.path, name);
      live.renameSync(old.path);
      // Settings and scheduler are merged in place. Preserve their existing
      // contents in the live directory as well as the rollback directory.
      if (name.startsWith('scheduler.db') || name.contains('.json')) {
        File(old.path).copySync(live.path);
      }
    }
  }

  void commit() {
    _pending.renameSync(_done.path);
    // Once committed, cleanup errors must never roll back live databases.
    try {
      _done.deleteSync(recursive: true);
    } on FileSystemException {
      // Startup retries cleanup before the next restore.
    }
  }
}
