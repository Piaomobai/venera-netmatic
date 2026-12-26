import 'dart:async' show scheduleMicrotask;
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' show max;

import 'package:crypto/crypto.dart' show sha1;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart' show ChangeNotifier;
import 'package:flutter_saf/flutter_saf.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/network/download.dart';
import 'package:venera_netmatic/network/file_downloader.dart';
import 'package:venera_netmatic/pages/reader/reader.dart';
import 'package:venera_netmatic/utils/comic_files.dart';
import 'package:venera_netmatic/utils/io.dart';
import 'package:venera_netmatic/utils/translations.dart';

import 'app.dart';
import 'comic_references.dart';
import 'history.dart';
import 'library_record.dart';

class LocalComic with HistoryMixin implements Comic {
  @override
  final String id;

  @override
  final String title;

  @override
  final String subtitle;

  @override
  final List<String> tags;

  /// The name of the directory where the comic is stored
  final String directory;

  /// key: chapter id, value: chapter title
  ///
  /// chapter id is the name of the directory in `LocalManager.path/$directory`
  final ComicChapters? chapters;

  bool get hasChapters => chapters != null;

  /// [downloadedChapters] in reading order. The stored list is in the order
  /// they were downloaded, which may not be the order of the book.
  List<String> get downloadedChaptersInOrder {
    final downloaded = downloadedChapters.toSet();
    return <String>{
      ...?chapters?.ids.where(downloaded.contains),
      ...downloadedChapters,
    }.toList();
  }

  /// relative path to the cover image
  @override
  final String cover;

  final ComicType comicType;

  /// The source identifier that was used when this comic was downloaded.
  ///
  /// [ComicType] stores a source as a hash for the local database.  That hash
  /// cannot be turned back into `picacg`, `jmcomic`, etc. when the source
  /// script is not installed on the current device.  Keep the original key
  /// alongside the hash so NAS downloads remain portable across platforms.
  final String? originalSourceKey;

  final List<String> downloadedChapters;

  final DateTime createdAt;

  const LocalComic({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.tags,
    required this.directory,
    required this.chapters,
    required this.cover,
    required this.comicType,
    this.originalSourceKey,
    required this.downloadedChapters,
    required this.createdAt,
  });

  LocalComic.fromRow(Row row)
    : id = row[0] as String,
      title = row[1] as String,
      subtitle = row[2] as String,
      tags = List.from(jsonDecode(row[3] as String)),
      directory = row[4] as String,
      chapters = ComicChapters.fromJsonOrNull(jsonDecode(row[5] as String)),
      cover = row[6] as String,
      comicType = ComicType(row[7] as int),
      downloadedChapters = List.from(jsonDecode(row[8] as String)),
      createdAt = DateTime.fromMillisecondsSinceEpoch(row[9] as int),
      originalSourceKey = row['source_key'] as String?;

  File get coverFile => File(FilePath.join(baseDir, cover));

  /// Absolute path of the directory holding this comic.
  ///
  /// [directory] is either absolute -- comics imported from outside the library
  /// root -- or relative to the library root. A relative path may be nested,
  /// e.g. `Source/Author/Title`, so absoluteness is decided by
  /// [FilePath.isAbsolute] rather than by looking for a separator.
  String get baseDir {
    final dir = directory;
    if (FilePath.isAbsolute(dir)) {
      return dir;
    }
    return FilePath.join(LocalManager().path, dir);
  }

  @override
  String get description => "";

  @override
  String get sourceKey {
    if (comicType == ComicType.local) return "local";
    final stored = originalSourceKey?.trim();
    if (stored != null && stored.isNotEmpty) return stored;
    // The comic was downloaded from a source that is no longer installed, in
    // which case [ComicType.sourceKey] would assert. Fall back to the same
    // placeholder [FavoriteItem] uses so the library stays browsable.
    return comicType.comicSource?.key ?? "Unknown:${comicType.value}";
  }

  @override
  Map<String, dynamic> toJson() {
    return {
      "title": title,
      "cover": cover,
      "id": id,
      "subTitle": subtitle,
      "tags": tags,
      "description": description,
      "sourceKey": sourceKey,
      "chapters": chapters?.toJson(),
    };
  }

  @override
  int? get maxPage => null;

  void read() {
    var history = HistoryManager().find(id, comicType);
    int? firstDownloadedChapter;
    int? firstDownloadedChapterGroup;
    if (downloadedChapters.isNotEmpty && chapters != null) {
      final chapters = this.chapters!;
      if (chapters.isGrouped) {
        for (
          int i = 0;
          i < chapters.groupCount && firstDownloadedChapter == null;
          i++
        ) {
          var group = chapters.getGroupByIndex(i);
          var keys = group.keys.toList();
          for (int j = 0; j < keys.length; j++) {
            var chapterId = keys[j];
            if (downloadedChapters.contains(chapterId)) {
              firstDownloadedChapter = j + 1;
              firstDownloadedChapterGroup = i + 1;
              break;
            }
          }
        }
      } else {
        var keys = chapters.allChapters.keys;
        for (int i = 0; i < keys.length; i++) {
          if (downloadedChapters.contains(keys.elementAt(i))) {
            firstDownloadedChapter = i + 1;
            break;
          }
        }
      }
    }
    App.rootContext.to(
      () => Reader(
        type: comicType,
        cid: id,
        name: title,
        chapters: chapters,
        initialChapter: history?.ep ?? firstDownloadedChapter,
        initialPage: history?.page,
        initialChapterGroup: history?.group ?? firstDownloadedChapterGroup,
        history: history ?? History.fromModel(model: this, ep: 0, page: 0),
        author: subtitle,
        tags: tags,
      ),
    );
  }

  @override
  HistoryType get historyType => comicType;

  @override
  String? get subTitle => subtitle;

  @override
  String? get language => null;

  @override
  String? get favoriteId => null;

  @override
  double? get stars => null;
}

/// local.db is unavailable, so a comic added now would be forgotten.
class LibraryUnavailableException implements Exception {
  const LibraryUnavailableException();

  @override
  String toString() =>
      'The local library is unavailable. Restart the app and try again.'.tl;
}

class LocalManager with ChangeNotifier {
  static LocalManager? _instance;

  LocalManager._();

  factory LocalManager() {
    return _instance ??= LocalManager._();
  }

  late Database _db;

  bool _catalogIsStandIn = false;

  LibraryRecord? _record;
  final _removedFromRecord = <(int, String)>{};
  bool _recordPending = false;

  /// Rewrites [LibraryRecord] once the current run of changes is over.
  void _recordLater() {
    if (_recordPending) return;
    _recordPending = true;
    scheduleMicrotask(_writeRecord);
  }

  void _writeRecord() {
    if (!_recordPending) return;
    _recordPending = false;
    final record = _record;
    // A stand-in lives on a disk that is full or behind a locked file.
    if (record == null || _catalogIsStandIn) return;
    try {
      final comics = [
        for (final row in _db.select('SELECT * FROM comics'))
          LocalComic.fromRow(row),
      ];
      if (comics.isEmpty && _removedFromRecord.isEmpty) return;
      if (record.update(comics, _removedFromRecord)) {
        _removedFromRecord.clear();
      }
    } catch (e, s) {
      Log.error('Library record', 'Not updated: $e', s);
    }
  }

  void _forget(String id, ComicType type) {
    _removedFromRecord.add((type.value, id));
    _recordLater();
  }

  /// Comics the library listed before that it no longer does, although nobody
  /// removed them.
  List<LocalComic> lostComics() {
    final registered = registeredDirectoryLookup();
    return [
      for (final comic in _record?.read() ?? const <LocalComic>[])
        if (find(comic.id, comic.comicType) == null &&
            !registered(comic.directory) &&
            !_removedFromRecord.contains((comic.comicType.value, comic.id)))
          comic,
    ];
  }

  /// Call before writing comic files that the catalog has to remember.
  void requireCatalog() {
    if (_catalogIsStandIn) throw const LibraryUnavailableException();
  }

  /// path to the directory where all the comics are stored
  late String path;

  Directory get directory => Directory(path);

  /// The storage folder the user chose, when it could not be opened at launch
  /// and the library fell back to the default one.
  String? unavailablePath;
  bool autoStartDownloads = true;
  Future<void> _queueWrites = Future<void>.value();
  Object? _queueWriteError;
  Object? _queueRestoreError;

  void _checkNoMedia() {
    if (App.isAndroid) {
      var file = File(FilePath.join(path, '.nomedia'));
      if (!file.existsSync()) {
        file.createSync();
      }
    }
  }

  // return error message if failed
  Future<String?> setNewPath(String newPath) async {
    if (_catalogIsStandIn)
      return const LibraryUnavailableException().toString();
    var newDir = Directory(newPath);
    if (!await newDir.exists()) {
      return "Directory does not exist";
    }
    final currCanon = p.canonicalize(directory.absolute.path);
    final nextCanon = p.canonicalize(newDir.absolute.path);
    if (currCanon == nextCanon) {
      return "This folder is already the storage path";
    }
    if (nextCanon.startsWith('$currCanon${Platform.pathSeparator}')) {
      return "Cannot move library inside itself";
    }
    // The folder the library lost access to may be chosen again as it is.
    final lost = unavailablePath;
    final reopen =
        lost != null &&
        (p.canonicalize(lost) == nextCanon || _holdsComics(newDir.path));
    if (!reopen && !await newDir.list().isEmpty) {
      return "Directory is not empty";
    }
    Uint8List? bookmark;
    if (App.isMacOS || App.isIOS) {
      // Without a bookmark the sandbox forgets this folder when the app
      // quits, and the next launch would fall back to an empty library.
      try {
        bookmark = await _bookmarkChannel.invokeMethod<Uint8List>(
          'create',
          newPath,
        );
      } catch (e) {
        return "Could not keep access to this folder: $e";
      }
    }
    if (reopen) return _reopenStorage(newPath, bookmark);
    try {
      await copyDirectoryIsolate(directory, newDir);
      if (bookmark != null) {
        await File(_bookmarkPath).writeAsBytes(bookmark, flush: true);
      }
      await File(
        FilePath.join(App.dataPath, 'local_path'),
      ).writeAsString(newPath);
    } catch (e, s) {
      Log.error("IO", e, s);
      return e.toString();
    }
    final oldPath = path;
    _rebaseStoredPaths(oldPath, newPath);
    await directory.deleteContents(recursive: true);
    path = newPath;
    unavailablePath = null;
    _checkNoMedia();
    await saveCurrentDownloadingTasks();
    return null;
  }

  /// Whether [root] holds the files of a comic in the catalog.
  bool _holdsComics(String root) {
    for (final row in _db.select('SELECT directory FROM comics;')) {
      final dir = row['directory'] as String;
      if (dir.isEmpty || dir == '.' || FilePath.isAbsolute(dir)) continue;
      if (Directory(FilePath.join(root, dir)).existsSync()) return true;
    }
    return false;
  }

  /// Switches back to a folder that already holds the library. Nothing in it
  /// is replaced or removed. Comics saved to the fallback folder meanwhile are
  /// copied over, and the fallback copies are left where they are.
  Future<String?> _reopenStorage(String newPath, Uint8List? bookmark) async {
    final oldPath = path;
    try {
      final probe = File(FilePath.join(newPath, 'venera_test'));
      if (!probe.existsSync()) {
        probe.createSync();
        probe.deleteSync();
      }
      final saved = <String>{
        for (final row in _db.select('SELECT directory FROM comics;'))
          row['directory'] as String,
        for (final task in downloadingTasks)
          if (task.path != null && p.isWithin(oldPath, task.path!))
            p.relative(task.path!, from: oldPath),
      };
      for (final dir in saved) {
        if (dir.isEmpty || dir == '.' || FilePath.isAbsolute(dir)) continue;
        final source = Directory(FilePath.join(oldPath, dir));
        final target = Directory(FilePath.join(newPath, dir));
        if (!source.existsSync() || target.existsSync()) continue;
        await target.create(recursive: true);
        await copyDirectoryIsolate(source, target);
      }
      if (bookmark != null) {
        await File(_bookmarkPath).writeAsBytes(bookmark, flush: true);
      }
      await File(
        FilePath.join(App.dataPath, 'local_path'),
      ).writeAsString(newPath);
    } catch (e, s) {
      Log.error("IO", e, s);
      return e.toString();
    }
    _rebaseStoredPaths(oldPath, newPath);
    path = newPath;
    unavailablePath = null;
    _checkNoMedia();
    await saveCurrentDownloadingTasks();
    notifyListeners();
    return null;
  }

  /// Comics imported with "copy to local" by older versions, and queued
  /// download tasks, store absolute paths inside the library. Rewrite them
  /// before the old copy is deleted, so they keep working after a move.
  void _rebaseStoredPaths(String oldRoot, String newRoot) {
    final rows = _db.select('SELECT id, comic_type, directory FROM comics;');
    for (final row in rows) {
      final dir = row['directory'] as String;
      if (!FilePath.isAbsolute(dir) || !p.isWithin(oldRoot, dir)) continue;
      _db.execute(
        'UPDATE comics SET directory = ? WHERE id = ? AND comic_type = ?;',
        [FilePath.relativeTo(oldRoot, dir), row['id'], row['comic_type']],
      );
    }
    _recordLater();
    for (final task in downloadingTasks) {
      final taskPath = task.path;
      if (taskPath != null && p.isWithin(oldRoot, taskPath)) {
        task.path = p.join(newRoot, p.relative(taskPath, from: oldRoot));
      }
    }
  }

  Future<String> findDefaultPath() async {
    if (App.isAndroid) {
      var external = await getExternalStorageDirectories();
      if (external != null && external.isNotEmpty) {
        return FilePath.join(external.first.path, 'local');
      } else {
        return FilePath.join(App.dataPath, 'local');
      }
    } else if (App.isIOS) {
      var oldPath = FilePath.join(App.dataPath, 'local');
      if (Directory(oldPath).existsSync() &&
          Directory(oldPath).listSync().isNotEmpty) {
        return oldPath;
      } else {
        var directory = await getApplicationDocumentsDirectory();
        return FilePath.join(directory.path, 'local');
      }
    } else {
      return FilePath.join(App.dataPath, 'local');
    }
  }

  Future<void> _checkPathValidation() async {
    var testFile = File(FilePath.join(path, 'venera_test'));
    try {
      testFile.createSync();
      testFile.deleteSync();
    } catch (e) {
      Log.error(
        "IO",
        "Failed to create test file in local path: $e\nUsing default path instead.",
      );
      path = await findDefaultPath();
    }
  }

  Future<void> init() async {
    await openLibrary();
    // Not ensureInit: after a failed load it waits for a retry that nothing
    // starts, and startup would never finish.
    try {
      await ComicSourceManager().init();
    } catch (e, s) {
      // Downloads of sources that did not load are kept for later.
      Log.error('LocalManager', 'Comic sources are not loaded: $e', s);
    }
    restoreDownloadingTasks();
    ComicSourceManager()
      ..removeListener(restoreUnavailableDownloads)
      ..addListener(restoreUnavailableDownloads);
  }

  static const _bookmarkChannel = MethodChannel('venera/storage_bookmark');

  String get _bookmarkPath =>
      FilePath.join(App.dataPath, 'local_path.bookmark');

  /// Re-grants sandbox access to a custom storage folder on macOS and iOS.
  Future<void> _restoreBookmarkedAccess() async {
    if (!App.isMacOS && !App.isIOS) return;
    final file = File(_bookmarkPath);
    if (!file.existsSync()) return;
    try {
      final result = await _bookmarkChannel.invokeMapMethod<String, Object?>(
        'resolve',
        await file.readAsBytes(),
      );
      if (result == null) return;
      final resolved = result['path'];
      // The folder may have been renamed or moved; follow it.
      if (resolved is String && resolved != path) {
        path = resolved;
        await File(
          FilePath.join(App.dataPath, 'local_path'),
        ).writeAsString(resolved);
      }
      final refreshed = result['bookmark'];
      if (refreshed is Uint8List) {
        await file.writeAsBytes(refreshed, flush: true);
      }
    } catch (e) {
      Log.error("IO", "Could not restore storage folder access: $e");
    }
  }

  /// Opens the local catalog independently of JS and the download queue.
  Future<void> openLibrary() async {
    final opened = openUserDatabase(
      '${App.dataPath}/local.db',
      columns: const {
        'comics': {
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
        },
      },
      prepare: _prepare,
    );
    _db = opened.db;
    _catalogIsStandIn = opened.location.isStandIn;
    _record = LibraryRecord(App.dataPath);
    unavailablePath = null;
    String? chosen;
    final record = File(FilePath.join(App.dataPath, 'local_path'));
    var recorded = '';
    var recordLost = false;
    if (record.existsSync()) {
      try {
        recorded = record.readAsStringSync();
      } on FileSystemException catch (e) {
        Log.error("IO", "Could not read the storage path: $e");
      }
      recordLost = recorded.trim().isEmpty || recorded.contains('\u0000');
    }
    if (record.existsSync()) {
      path = recordLost ? '' : recorded;
      // On Apple systems the saved bookmark still names the folder.
      await _restoreBookmarkedAccess();
      recordLost = path.isEmpty;
      if (recordLost) path = await findDefaultPath();
      if (!recordLost) chosen = path;
      if (!directory.existsSync()) {
        Log.error(
          "IO",
          "Storage path $path is not accessible. Using the default path.",
        );
        path = await findDefaultPath();
      }
    } else {
      path = await findDefaultPath();
    }
    try {
      if (!directory.existsSync()) {
        await directory.create();
      }
    } catch (e, s) {
      Log.error("IO", "Failed to create local folder: $e", s);
    }
    await _checkPathValidation();
    if (chosen != null && chosen != path) unavailablePath = chosen;
    // An empty path means the chosen folder is no longer known.
    if (recordLost) unavailablePath = '';
    _checkNoMedia();
    _recordLater();
  }

  static void _prepare(Database db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS comics (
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
    // `source_key` was added after the first database format.  Keep existing
    // libraries readable while preserving the original source for every new
    // NAS download.
    final columns = db.select('PRAGMA table_info(comics);');
    if (!columns.any((column) => column['name'] == 'source_key')) {
      db.execute('ALTER TABLE comics ADD COLUMN source_key TEXT;');
    }
  }

  /// An id that no comic has. For local comics, also one that nothing refers to:
  /// after local.db is lost, favorites and history still hold the old ids, and
  /// a new comic must not take one of them.
  String findValidId(ComicType type) {
    final res = _db.select(
      """
      SELECT MAX(CAST(id AS INTEGER)) FROM comics
      WHERE comic_type = ? AND id NOT GLOB '*[^0-9]*';
      """,
      [type.value],
    );
    var highest = (res.first[0] as int?) ?? 0;
    if (type == ComicType.local) {
      final used = [
        for (final comic in _record?.read() ?? const <LocalComic>[])
          if (comic.comicType == type) comic.id,
        for (final reference in comicReferences())
          if (reference.type == type) reference.id,
      ];
      for (final id in used) {
        highest = max(highest, int.tryParse(id) ?? 0);
      }
    }
    return (highest + 1).toString();
  }

  Future<void> add(LocalComic comic, [String? id]) async {
    var old = find(id ?? comic.id, comic.comicType);
    final downloaded = <String>{
      ...?old?.downloadedChapters,
      ...comic.downloadedChapters,
    }.toList();
    final originalSourceKey =
        comic.originalSourceKey ??
        old?.originalSourceKey ??
        (comic.comicType == ComicType.local
            ? null
            : comic.comicType.comicSource?.key);
    _db.execute(
      '''
      INSERT OR REPLACE INTO comics
        (id, title, subtitle, tags, directory, chapters, cover, comic_type,
         downloadedChapters, created_at, source_key)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      ''',
      [
        id ?? comic.id,
        comic.title,
        comic.subtitle,
        jsonEncode(comic.tags),
        comic.directory,
        jsonEncode(comic.chapters),
        comic.cover,
        comic.comicType.value,
        jsonEncode(downloaded),
        comic.createdAt.millisecondsSinceEpoch,
        originalSourceKey,
      ],
    );
    _removedFromRecord.remove((comic.comicType.value, id ?? comic.id));
    _recordLater();
    notifyListeners();
  }

  void remove(String id, ComicType comicType) async {
    _db.execute('DELETE FROM comics WHERE id = ? AND comic_type = ?;', [
      id,
      comicType.value,
    ]);
    _forget(id, comicType);
    notifyListeners();
  }

  void removeComic(LocalComic comic) {
    remove(comic.id, comic.comicType);
    notifyListeners();
  }

  List<LocalComic> getComics(LocalSortType sortType) {
    var res = _db.select('''
      SELECT * FROM comics
      ORDER BY created_at ${sortType == LocalSortType.timeAsc ? 'ASC' : 'DESC'};
    ''');
    final comics = res.map((row) => LocalComic.fromRow(row)).toList();
    if (sortType == LocalSortType.name) {
      comics.sort((a, b) => compareNatural(a.title, b.title));
    }
    return comics;
  }

  LocalComic? find(String id, ComicType comicType) {
    final res = _db.select(
      'SELECT * FROM comics WHERE id = ? AND comic_type = ?;',
      [id, comicType.value],
    );
    if (res.isEmpty) {
      return null;
    }
    return LocalComic.fromRow(res.first);
  }

  /// Records the source key supplied by a NAS index without downloading any
  /// files.  This upgrades rows created by an older build, which only stored
  /// the source hash and therefore displayed `Source <hash>` on devices that
  /// do not have the source script installed.
  void setOriginalSourceKey(String id, ComicType comicType, String sourceKey) {
    final key = sourceKey.trim();
    if (key.isEmpty || comicType == ComicType.local) return;
    final comic = find(id, comicType);
    if (comic == null || comic.originalSourceKey == key) return;
    _db.execute(
      'UPDATE comics SET source_key = ? WHERE id = ? AND comic_type = ?;',
      [key, id, comicType.value],
    );
    _recordLater();
    notifyListeners();
  }

  @override
  void dispose() {
    _writeRecord();
    super.dispose();
    _db.dispose();
  }

  List<LocalComic> getRecent() {
    final res = _db.select('''
      SELECT * FROM comics
      ORDER BY created_at DESC
      LIMIT 20;
    ''');
    return res.map((row) => LocalComic.fromRow(row)).toList();
  }

  int get count {
    final res = _db.select('''
      SELECT COUNT(*) FROM comics;
    ''');
    return res.first[0] as int;
  }

  // Older imports can use absolute paths for books inside the library.
  String _directoryKey(String dir) {
    final full = FilePath.isAbsolute(dir) ? dir : p.join(path, dir);
    final normalized = p.normalize(full);
    return Platform.isWindows || Platform.isMacOS || Platform.isIOS
        ? normalized.toLowerCase()
        : normalized;
  }

  /// Snapshot for one recovery scan. A registered book owns its whole subtree.
  bool Function(String) registeredDirectoryLookup() => directoryLookup([
    for (final row in _db.select('SELECT directory FROM comics'))
      row['directory'] as String,
  ]);

  /// Whether a directory is one of [directories], however either is written.
  bool Function(String) directoryLookup(Iterable<String> directories) {
    final keys = directories.map(_directoryKey).toSet();
    return (dir) => keys.contains(_directoryKey(dir));
  }

  /// Older scans could register both a book and its chapters as books.
  /// Never recursively delete a directory shared with a remaining record.
  /// Check path components, so "Book" and "Book 2" stay independent.
  List<Directory> _unsharedDirectories(
    List<Directory> candidates, {
    LocalComic? excluding,
  }) {
    if (candidates.isEmpty) return [];
    final roots = <String>{};
    final parents = <String>{};
    for (final row in _db.select(
      'SELECT id, comic_type, directory FROM comics',
    )) {
      if (excluding != null &&
          row['id'] == excluding.id &&
          row['comic_type'] == excluding.comicType.value) {
        continue;
      }
      final root = _directoryKey(row['directory'] as String);
      roots.add(root);
      var parent = p.dirname(root);
      while (parents.add(parent)) {
        parent = p.dirname(parent);
      }
    }
    return candidates.where((directory) {
      var dir = _directoryKey(directory.path);
      if (parents.contains(dir)) return false;
      while (!roots.contains(dir)) {
        final parent = p.dirname(dir);
        if (parent == dir) return true;
        dir = parent;
      }
      return false;
    }).toList();
  }

  LocalComic? findByName(String name) {
    final res = _db.select(
      '''
      SELECT * FROM comics
      WHERE title = ? OR directory = ?;
    ''',
      [name, name],
    );
    if (res.isEmpty) {
      return null;
    }
    return LocalComic.fromRow(res.first);
  }

  List<LocalComic> search(String keyword) {
    // `directory` is searched too: downloads are grouped as
    // `<source>/<author>/<title>`, so matching it lets a user find everything
    // from one source or author by typing that name.
    final res = _db.select(
      '''
      SELECT * FROM comics
      WHERE title LIKE ?1 ESCAPE '\\' OR tags LIKE ?1 ESCAPE '\\'
        OR subtitle LIKE ?1 ESCAPE '\\' OR directory LIKE ?1 ESCAPE '\\'
      ORDER BY created_at DESC;
    ''',
      [likePattern(keyword)],
    );
    return res.map((row) => LocalComic.fromRow(row)).toList();
  }

  Future<List<String>> getImages(String id, ComicType type, Object ep) async {
    if (ep is! String && ep is! int) {
      throw "Invalid ep";
    }
    var comic = find(id, type) ?? (throw "Comic Not Found");
    var directory = Directory(comic.baseDir);
    if (comic.hasChapters) {
      final cid = ep is int
          ? comic.chapters!.ids.elementAt(ep - 1)
          : (ep as String);
      directory = chapterDirectory(comic.baseDir, cid);
    }
    var files = <File>[];
    await for (var entity in directory.list()) {
      if (entity is File) {
        // Do not exclude comic.cover, since it may be the first page of the chapter.
        // A file with name starting with 'cover.' is not a comic page.
        if (entity.name.toLowerCase().startsWith('cover.')) {
          continue;
        }
        // Imported folders also hold text files, Thumbs.db and the like.
        if (!isComicImageFileName(entity.name)) {
          continue;
        }
        files.add(entity);
      }
    }
    files.sort((a, b) => compareComicPages(a.name, b.name));
    return files.map((e) => "file://${e.path}").toList();
  }

  bool isDownloaded(
    String id,
    ComicType type, [
    int? ep,
    ComicChapters? chapters,
  ]) {
    var comic = find(id, type);
    if (comic == null) return false;
    if (comic.chapters == null || ep == null) return true;
    if (chapters != null) {
      if (comic.chapters?.length != chapters.length) {
        // update
        add(
          LocalComic(
            id: comic.id,
            title: comic.title,
            subtitle: comic.subtitle,
            tags: comic.tags,
            directory: comic.directory,
            chapters: chapters,
            cover: comic.cover,
            comicType: comic.comicType,
            originalSourceKey: comic.originalSourceKey,
            downloadedChapters: comic.downloadedChapters,
            createdAt: comic.createdAt,
          ),
        );
      }
    }
    return comic.downloadedChapters.contains(
      (chapters ?? comic.chapters)!.ids.elementAtOrNull(ep - 1),
    );
  }

  List<DownloadTask> downloadingTasks = [];

  /// Directories of cancelled downloads that are still being deleted.
  final _removingDirectories = <String>[];

  void reserveDirectory(String path) => _removingDirectories.add(path);

  void releaseDirectory(String path) => _removingDirectories.remove(path);

  /// Removes [directory] and the source and author folders above it when they
  /// are empty. The library folder itself always stays.
  void removeEmptyDirectories(String directory) {
    final root = p.normalize(path);
    var current = p.normalize(directory);
    while (p.isWithin(root, current)) {
      final inUse = downloadingTasks.any((task) {
        final other = task.path;
        return other != null &&
            (p.equals(current, other) || p.isWithin(current, other));
      });
      if (inUse) return;
      try {
        final dir = Directory(current);
        if (dir.existsSync()) {
          if (dir.listSync().isNotEmpty) return;
          dir.deleteSync();
        }
      } on FileSystemException {
        return;
      }
      current = p.dirname(current);
    }
  }

  bool isDownloading(String id, ComicType type) {
    return downloadingTasks.any(
      (element) => element.id == id && element.comicType == type,
    );
  }

  Future<Directory> findValidDirectory(
    String id,
    ComicType type,
    String name, {
    String? author,
    String? sourceKey,
  }) async {
    var comic = find(id, type);
    if (comic != null) {
      return Directory(comic.baseDir);
    }
    const comicDirectoryMaxLength = 80;
    if (name.length > comicDirectoryMaxLength) {
      name = name.substring(0, comicDirectoryMaxLength);
    }
    // Group downloads as `<source>/<author>/<title>` so the library has a
    // browsable hierarchy instead of one flat pile of folders.
    final parent = Directory(
      FilePath.join(
        path,
        sourceFolderName(type, sourceKey: sourceKey),
        authorFolderName(author),
      ),
    );
    if (!parent.existsSync()) {
      await parent.create(recursive: true);
    }
    bool same(String? other, String candidate) =>
        other != null && p.equals(p.normalize(other), p.normalize(candidate));
    var dir = findValidDirectoryName(
      parent.path,
      name,
      isReserved: (candidate) =>
          downloadingTasks.any((task) => same(task.path, candidate)) ||
          _removingDirectories.any((path) => same(path, candidate)),
    );
    // Recursive: a cancelled download may just have removed the empty parent.
    return Directory(FilePath.join(parent.path, dir)).create(recursive: true);
  }

  /// Top-level folder for a comic source, e.g. `picacg`.
  ///
  /// Uses the source's display name because it is what the user recognises when
  /// browsing the folder. Falls back safely when the source cannot be resolved:
  /// `ComicType.sourceKey` asserts that the source is installed, which is not
  /// guaranteed -- a comic may have been downloaded from a source the user has
  /// since removed.
  static String sourceFolderName(ComicType type, {String? sourceKey}) {
    final key = sourceKey?.trim();
    final source = key == null || key.isEmpty || key == 'local'
        ? type.comicSource
        : ComicSource.find(key) ?? type.comicSource;
    final label = source?.name.trim();
    if (label != null && label.isNotEmpty) {
      return sanitizeFileName(label);
    }
    if (type.value == ComicType.local.value) {
      return 'local';
    }
    // A source script may be unavailable on this device.  The original key
    // is still a better and stable folder/group name than its integer hash.
    if (key != null && key.isNotEmpty && !key.startsWith('Unknown:')) {
      return sanitizeFileName(key);
    }
    return sanitizeFileName('Source ${type.value}');
  }

  /// Folder used when a comic has no author information.
  ///
  /// A fixed ASCII name rather than a translated one, so folder names stay
  /// stable when the app language changes.
  static const String unknownAuthorFolder = 'Unknown Author';

  /// Second-level folder for a comic source, the author bucket.
  static String authorFolderName(String? author) {
    final trimmed = author?.trim() ?? '';
    if (trimmed.isEmpty) {
      return unknownAuthorFolder;
    }
    return sanitizeFileName(trimmed);
  }

  /// The value to persist on [LocalComic.directory] for [absolutePath].
  ///
  /// Stored relative to the library root when the comic lives inside it, so the
  /// root can be relocated later; an absolute path is kept only for comics
  /// outside the root, such as imported ones.
  String relativeDirectoryOf(String absolutePath) {
    final relative = FilePath.relativeTo(path, absolutePath);
    return relative.isEmpty ? absolutePath : relative;
  }

  Future<void> completeTask(DownloadTask task) async {
    await add(task.toLocalComic());
    _refusedUntil.remove(task.comicType);
    downloadingTasks.remove(task);
    notifyListeners();
    await saveCurrentDownloadingTasks();
    if (task is ImagesDownloadTask) await task.deleteCheckpoint();
    if (!autoStartDownloads) return;
    // With only refusing sources left, the first task gets another try.
    final next = downloadingTasks.indexWhere((t) => !_isRefusing(t.comicType));
    _resumeAt(next < 0 ? 0 : next);
  }

  void removeTask(DownloadTask task, {bool startNext = false}) {
    final removed = downloadingTasks.remove(task);
    notifyListeners();
    _serializeWrite(() async {
      await _writePlan();
      if (task is ImagesDownloadTask) await task.deleteCheckpoint();
    });
    if (removed && startNext && autoStartDownloads) _startNextRunnable();
  }

  bool isQueueHead(DownloadTask task) =>
      identical(downloadingTasks.firstOrNull, task);

  /// Moves on when the running task fails, so that one broken comic does not
  /// hold back the others. Each failed task is passed over once; when only
  /// failed tasks are left the queue stops.
  void onTaskFailed(DownloadTask task) {
    // The headless worker advances its own queue.
    if (!autoStartDownloads || isStorageFailure(task.message)) return;
    if (isSourceRefusal(task.message)) {
      _refusedUntil[task.comicType] = DateTime.now().add(refusalPause);
    }
    scheduleMicrotask(() {
      if (isQueueHead(task) && task.isError) {
        _startNextRunnable(avoidRefusing: true);
      }
    });
  }

  /// Sources that rate limited a download or asked for a login. Passing on to
  /// their other comics would only send more requests that are refused.
  final _refusedUntil = <ComicType, DateTime>{};

  static const refusalPause = Duration(minutes: 5);

  bool _isRefusing(ComicType type) =>
      _refusedUntil[type]?.isAfter(DateTime.now()) ?? false;

  /// Resumes the first task that has not failed; the ones in front of it move
  /// to the back of the queue. [avoidRefusing] also passes over sources that
  /// are refusing requests.
  void _startNextRunnable({bool avoidRefusing = false}) {
    final next = downloadingTasks.indexWhere(
      (task) =>
          !task.isError && !(avoidRefusing && _isRefusing(task.comicType)),
    );
    if (next >= 0) _resumeAt(next);
  }

  void _resumeAt(int next) {
    if (next > 0) {
      final passedOver = downloadingTasks.sublist(0, next);
      downloadingTasks.removeRange(0, next);
      downloadingTasks.addAll(passedOver);
      notifyListeners();
      saveCurrentDownloadingTasks().ignore();
    }
    downloadingTasks.firstOrNull?.resume();
  }

  void moveToFirst(DownloadTask task) {
    // The menu stays open while downloads finish, so it may be gone by now.
    if (downloadingTasks.indexOf(task) > 0) {
      var shouldResume = !downloadingTasks.first.isPaused;
      downloadingTasks.first.pause();
      downloadingTasks.remove(task);
      downloadingTasks.insert(0, task);
      notifyListeners();
      saveCurrentDownloadingTasks();
      if (shouldResume) {
        downloadingTasks.first.resume();
      }
    }
  }

  /// Puts [task] at [index] of the queue without starting or stopping it.
  /// For Headless, which runs the queue itself.
  Future<void> moveTask(DownloadTask task, int index) {
    final from = downloadingTasks.indexOf(task);
    if (from < 0 || from == index) return Future.value();
    downloadingTasks
      ..removeAt(from)
      ..insert(index.clamp(0, downloadingTasks.length), task);
    notifyListeners();
    return saveCurrentDownloadingTasks();
  }

  // Serialize plan changes and checkpoints. Build snapshots inside the queue so
  // a failed insertion cannot leak into a later, already scheduled write.
  Future<void> _serializeWrite(Future<void> Function() action) {
    final write = _queueWrites.then((_) async {
      if (_queueRestoreError != null) throw _queueRestoreError!;
      await action();
      _queueWriteError = null;
    });
    _queueWrites = write.catchError((Object error, StackTrace stack) {
      _queueWriteError = error;
      Log.error('Download queue', error, stack);
    });
    return write;
  }

  /// Queue entries whose comic source is not installed. They cannot run, but
  /// are written back unchanged and return once the source is installed again.
  final _unavailableTasks = <Map<String, dynamic>>[];

  List<UnavailableDownload> get unavailableDownloads => [
    for (final json in _unavailableTasks) UnavailableDownload._(json),
  ];

  /// Forgets a queue entry whose source is not installed. Like removing a
  /// stopped task, this keeps the pages already saved in the library folder.
  Future<void> removeUnavailableDownload(UnavailableDownload download) async {
    if (!_unavailableTasks.remove(download._json)) return;
    notifyListeners();
    await saveCurrentDownloadingTasks();
    final json = download._json;
    try {
      if (json['planId'] case final String planId) {
        await File(
          FilePath.join(App.dataPath, 'progress-$planId.json'),
        ).deleteIgnoreError();
      }
      if (json['archiveUrl'] case final String url) {
        await FileDownloader.deletePartialFiles(
          ArchiveDownloadTask.partialArchivePath(
            download.sourceKey,
            download.comicId,
            url,
          ),
        );
      }
    } catch (e, s) {
      Log.error('Download queue', e, s);
    }
  }

  /// Puts entries back in the queue once their source is installed again.
  void restoreUnavailableDownloads() {
    var changed = false;
    for (final json in _unavailableTasks.toList()) {
      if (_isSourceMissing(json)) continue;
      DownloadTask? task;
      try {
        task = DownloadTask.fromJson(json);
      } catch (e, s) {
        Log.error('Download queue', e, s);
      }
      if (task == null) continue;
      _unavailableTasks.remove(json);
      if (!isDownloading(task.id, task.comicType)) downloadingTasks.add(task);
      changed = true;
    }
    if (changed) {
      notifyListeners();
      saveCurrentDownloadingTasks().ignore();
    }
  }

  static bool _isSourceMissing(Map<String, dynamic> json) {
    final key = switch (json['type']) {
      'ImagesDownloadTask' => json['source'],
      'ArchiveDownloadTask' =>
        json['comic'] is Map ? (json['comic'] as Map)['sourceKey'] : null,
      _ => null,
    };
    return key is String && ComicSource.find(key) == null;
  }

  Future<void> _writePlan([DownloadTask? addition]) async {
    // Nothing was restored from the saved queue, so keep it as it is.
    if (_catalogIsStandIn) return;
    final contents = jsonEncode([
      for (final task in downloadingTasks) task.toJson(),
      if (addition != null) addition.toJson(),
      ..._unavailableTasks,
    ]);
    final target = FilePath.join(App.dataPath, 'downloading_tasks.json');
    final temporary = File('$target.tmp');
    await temporary.writeAsString(contents, flush: true);
    await temporary.rename(target);
  }

  Future<void> saveCurrentDownloadingTasks() => _serializeWrite(_writePlan);

  Future<void> checkpoint(ImagesDownloadTask task) => _serializeWrite(() async {
    if (downloadingTasks.any((t) => identical(t, task))) {
      await task.writeCheckpoint();
    }
  });

  Future<void> checkpointActiveDownloads() async {
    for (final task
        in downloadingTasks.whereType<ImagesDownloadTask>().toList()) {
      if (!task.isPaused) await checkpoint(task);
    }
    await flushDownloadingTasks();
  }

  Future<void> flushDownloadingTasks() async {
    while (true) {
      final pending = _queueWrites;
      await pending;
      if (identical(pending, _queueWrites)) break;
    }
    if (_queueWriteError != null) throw _queueWriteError!;
  }

  void restoreDownloadingTasks() {
    // Finished tasks could not be recorded; they wait for the next start.
    if (_catalogIsStandIn) return;
    var file = File(FilePath.join(App.dataPath, 'downloading_tasks.json'));
    if (file.existsSync()) {
      try {
        final restored = <DownloadTask>[];
        final unavailable = <Map<String, dynamic>>[];
        // A file that can't be read at all is left where it is.
        final bytes = file.readAsBytesSync();
        final Object? tasks;
        try {
          tasks = jsonDecode(utf8.decode(bytes));
        } on FormatException catch (e) {
          // No queue is left in it. Keep the file and start an empty queue,
          // so that downloads can be added again.
          Log.error("LocalManager", "The download queue is damaged: $e");
          final keptAs = setAsideDamaged(file.path);
          _queueRestoreError = null;
          DataRecovery.instance.reportDamaged('downloading_tasks.json', keptAs);
          return;
        }
        if (tasks is! List) {
          throw const FormatException('Invalid download queue');
        }
        for (final e in tasks) {
          final json = Map<String, dynamic>.from(e as Map);
          if (_isSourceMissing(json)) {
            // Uninstalling a source must not block the whole queue.
            unavailable.add(json);
            continue;
          }
          final task = DownloadTask.fromJson(json);
          if (task == null) {
            throw const FormatException('Unsupported download task');
          }
          restored.add(task);
        }
        downloadingTasks.addAll(restored);
        _unavailableTasks
          ..clear()
          ..addAll(unavailable);
        _queueRestoreError = null;
      } catch (e) {
        // A missing source or malformed entry must never erase the queue.
        _queueRestoreError = e;
        Log.error("LocalManager", "Failed to restore downloading tasks: $e");
        if (App.isHeadless) rethrow;
      }
    }
  }

  /// A task becomes visible to the UI and ranking monitor only after rename.
  Future<bool> addTask(DownloadTask task) async {
    requireCatalog();
    var inserted = false;
    await _serializeWrite(() async {
      if (isDownloading(task.id, task.comicType)) return;
      await _writePlan(task);
      downloadingTasks.add(task);
      inserted = true;
    });
    if (inserted) {
      notifyListeners();
      if (autoStartDownloads) downloadingTasks.firstOrNull?.resume();
    }
    return inserted;
  }

  void deleteComic(LocalComic c, [bool removeFileOnDisk = true]) {
    if (removeFileOnDisk) {
      // baseDir, not `join(path, c.directory)`: a directory that is already
      // absolute must not be re-joined to the library root.
      final dir = Directory(c.baseDir);
      if (_unsharedDirectories([dir], excluding: c).isNotEmpty) {
        dir
            .deleteIgnoreError(recursive: true)
            .then((_) => removeEmptyDirectories(dir.path));
      }
    }
    // Deleting a local comic means that it's no longer available, thus both favorite and history should be deleted.
    if (c.comicType == ComicType.local) {
      if (HistoryManager().find(c.id, c.comicType) != null) {
        HistoryManager().remove(c.id, c.comicType);
      }
      var folders = LocalFavoritesManager().find(c.id, c.comicType);
      for (var f in folders) {
        LocalFavoritesManager().deleteComicWithId(f, c.id, c.comicType);
      }
    }
    remove(c.id, c.comicType);
    notifyListeners();
  }

  /// The future completes when the files are deleted.
  Future<void> deleteComicChapters(LocalComic c, List<String> chapters) {
    if (chapters.isEmpty) {
      return Future.value();
    }
    var newDownloadedChapters = c.downloadedChapters
        .where((e) => !chapters.contains(e))
        .toList();
    if (newDownloadedChapters.isNotEmpty) {
      _db.execute(
        'UPDATE comics SET downloadedChapters = ? WHERE id = ? AND comic_type = ?;',
        [jsonEncode(newDownloadedChapters), c.id, c.comicType.value],
      );
      _recordLater();
    } else {
      _db.execute('DELETE FROM comics WHERE id = ? AND comic_type = ?;', [
        c.id,
        c.comicType.value,
      ]);
      _forget(c.id, c.comicType);
    }
    var shouldRemovedDirs = <Directory>[];
    for (var chapter in chapters) {
      var dir = chapterDirectory(c.baseDir, chapter);
      if (dir.existsSync()) {
        shouldRemovedDirs.add(dir);
      }
    }
    final deletion = _deleteDirectories(
      _unsharedDirectories(shouldRemovedDirs, excluding: c),
    );
    notifyListeners();
    return deletion;
  }

  /// The future completes when the files are deleted. It completes with
  /// false when the library could not be changed and nothing was deleted.
  Future<bool> batchDeleteComics(
    List<LocalComic> comics, [
    bool removeFileOnDisk = true,
    bool removeFavoriteAndHistory = true,
  ]) {
    if (comics.isEmpty) {
      return Future.value(true);
    }

    var shouldRemovedDirs = <Directory>[];
    _db.execute('BEGIN TRANSACTION;');
    try {
      for (var c in comics) {
        if (removeFileOnDisk) {
          var dir = Directory(c.baseDir);
          if (dir.existsSync()) {
            shouldRemovedDirs.add(dir);
          }
        }
        _db.execute('DELETE FROM comics WHERE id = ? AND comic_type = ?;', [
          c.id,
          c.comicType.value,
        ]);
      }
    } catch (e, s) {
      Log.error("LocalManager", "Failed to batch delete comics: $e", s);
      _db.execute('ROLLBACK;');
      return Future.value(false);
    }
    _db.execute('COMMIT;');
    for (var c in comics) {
      _forget(c.id, c.comicType);
    }

    var comicIDs = comics.map((e) => ComicID(e.comicType, e.id)).toList();

    if (removeFavoriteAndHistory) {
      LocalFavoritesManager().batchDeleteComicsInAllFolders(comicIDs);
      HistoryManager().batchDeleteHistories(comicIDs);
    }

    notifyListeners();

    if (!removeFileOnDisk) return Future.value(true);
    return _deleteDirectories(
      _unsharedDirectories(shouldRemovedDirs),
    ).then((_) => true);
  }

  /// Deletes the directories in a separate isolate to avoid blocking the UI thread.
  Future<void> _deleteDirectories(List<Directory> directories) async {
    if (directories.isEmpty) return;
    await _deleteInIsolate(directories);
    for (final dir in directories) {
      removeEmptyDirectories(dir.path);
    }
  }

  // Static, so that the isolate message does not capture the manager.
  static Future<void> _deleteInIsolate(List<Directory> directories) {
    return Isolate.run(() async {
      await SAFTaskWorker().init();
      for (var dir in directories) {
        try {
          if (dir.existsSync()) {
            await dir.delete(recursive: true);
          }
        } catch (e) {
          continue;
        }
      }
    });
  }

  /// The folder holding the chapter [id] of the comic in [baseDir].
  ///
  /// Downloads use [getChapterDirectoryName]. Imported folders keep their own
  /// names, which may contain characters that method replaces (such as `:`).
  static Directory chapterDirectory(String baseDir, String id) {
    final safe = Directory(FilePath.join(baseDir, getChapterDirectoryName(id)));
    if (safe.existsSync() ||
        id.isEmpty ||
        id == '.' ||
        id == '..' ||
        id.contains('/') ||
        id.contains(Platform.pathSeparator)) {
      return safe;
    }
    try {
      final raw = Directory(FilePath.join(baseDir, id));
      return raw.existsSync() ? raw : safe;
    } on FileSystemException {
      return safe; // Such as a name too long for the file system.
    }
  }

  static String getChapterDirectoryName(String name) {
    var builder = StringBuffer();
    for (var i = 0; i < name.length; i++) {
      var char = name[i];
      if (char == '/' ||
          char == '\\' ||
          char == ':' ||
          char == '*' ||
          char == '?' ||
          char == '"' ||
          char == '<' ||
          char == '>' ||
          char == '|') {
        builder.write('_');
      } else {
        builder.write(char);
      }
    }
    final result = builder.toString();
    // `.` and `..` would address the comic folder or its parent.
    if (result == '.' || result == '..') return result.replaceAll('.', '_');
    // No file system accepts a name over 255 bytes, so such chapters could
    // never be downloaded (OPDS chapter ids encode whole URLs). Shorter
    // names are kept unchanged so existing downloads are still found.
    if (utf8.encode(result).length > 255) {
      final hash = sha1.convert(utf8.encode(name)).toString();
      final prefix = String.fromCharCodes(result.runes.take(40));
      return '${prefix}_$hash';
    }
    return result;
  }
}

/// A `LIKE ? ESCAPE '\\'` pattern matching [text] anywhere, with `%` and `_`
/// in [text] taken literally.
String likePattern(String text) =>
    '%${text.replaceAll('\\', '\\\\').replaceAll('%', '\\%').replaceAll('_', '\\_')}%';

enum LocalSortType {
  name("name"),
  timeAsc("time_asc"),
  timeDesc("time_desc");

  final String value;

  const LocalSortType(this.value);

  static LocalSortType fromString(String value) {
    for (var type in values) {
      if (type.value == value) {
        return type;
      }
    }
    return name;
  }
}

/// A queued download whose comic source is not installed.
class UnavailableDownload {
  UnavailableDownload._(this._json);

  final Map<String, dynamic> _json;

  Map<dynamic, dynamic> get _comic =>
      _json['comic'] is Map ? _json['comic'] as Map : const {};

  String get sourceKey => '${_json['source'] ?? _comic['sourceKey']}';

  String get comicId => '${_json['comicId'] ?? _comic['comicId']}';

  ComicType get comicType => ComicType(sourceKey.hashCode);

  String get title => '${_comic['title'] ?? comicId}';
}
