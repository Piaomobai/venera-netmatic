import 'dart:convert';
import 'dart:isolate';

import 'package:archive/archive_io.dart' show ZipFileEncoder;
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/scheduler/engine.dart';
import 'package:venera_netmatic/foundation/scheduler/store.dart';
import 'package:venera_netmatic/network/cookie_jar.dart';
import 'package:venera_netmatic/network/download.dart';
import 'package:venera_netmatic/utils/ext.dart';
import 'package:venera_netmatic/utils/restore_journal.dart';

import 'io.dart';

void _snapshotDatabase(String srcPath, String dstPath) {
  final srcFile = File(srcPath);
  if (!srcFile.existsSync()) return;
  final dstFile = File(dstPath);
  if (dstFile.existsSync()) dstFile.deleteSync();
  final db = sqlite3.open(srcPath, mode: OpenMode.readOnly);
  try {
    db.execute('PRAGMA busy_timeout = 5000;');
    db.execute('VACUUM INTO ?;', [dstPath]);
  } finally {
    db.dispose();
  }
}

void _verifyDatabaseIntegrity(String dbPath) {
  final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
  try {
    db.execute('PRAGMA busy_timeout = 5000;');
    final res = db.select('PRAGMA quick_check;');
    if (res.isEmpty ||
        res.first.values.first?.toString().toLowerCase() != 'ok') {
      throw FormatException('Database integrity check failed: $dbPath');
    }
  } finally {
    db.dispose();
  }
}

Future<File> exportAppData([
  bool sync = true,
  bool includeCookies = true,
  int? version,
  String? revision,
]) async {
  if (appdata.restoring) throw StateError('Restore in progress');
  await HistoryManager().flushProgress();
  await appdata.flushPendingData();
  for (final source in ComicSource.all()) {
    await source.flushPendingData();
  }
  if (appdata.restoring) throw StateError('Restore in progress');
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final cacheFilePath = FilePath.join(App.cachePath, '$stamp.venera');
  final cacheFile = File(cacheFilePath);
  final stagingDir = Directory(FilePath.join(App.cachePath, 'export_$stamp'));
  final dataPath = App.dataPath;
  if (await cacheFile.exists()) {
    await cacheFile.delete();
  }
  await stagingDir.create(recursive: true);
  try {
    final snapshot = sync
        ? appdata.syncSnapshot(version: version, revision: revision)
        : appdata.toJson();
    final dataFile = File(FilePath.join(stagingDir.path, 'appdata.json'));
    await dataFile.writeAsString(jsonEncode(snapshot), flush: true);
    await Isolate.run(() async {
      _snapshotDatabase(
        FilePath.join(dataPath, 'history.db'),
        FilePath.join(stagingDir.path, 'history.db'),
      );
      _snapshotDatabase(
        FilePath.join(dataPath, 'local_favorite.db'),
        FilePath.join(stagingDir.path, 'local_favorite.db'),
      );
      if (includeCookies) {
        _snapshotDatabase(
          FilePath.join(dataPath, 'cookie.db'),
          FilePath.join(stagingDir.path, 'cookie.db'),
        );
      }
      // 定时任务（含运行记录与排行榜监控的已见记录），恢复时由导入端决定是否覆盖。
      _snapshotDatabase(
        FilePath.join(dataPath, 'scheduler.db'),
        FilePath.join(stagingDir.path, 'scheduler.db'),
      );

      final zipFile = ZipFileEncoder()..create(cacheFilePath);
      try {
        for (final dbName in [
          'history.db',
          'local_favorite.db',
          if (includeCookies) 'cookie.db',
          'scheduler.db',
        ]) {
          final stagedDb = File(FilePath.join(stagingDir.path, dbName));
          if (stagedDb.existsSync()) {
            await zipFile.addFile(stagedDb, dbName);
          }
        }
        await zipFile.addFile(dataFile, 'appdata.json');
        final sourceDir = Directory(FilePath.join(dataPath, 'comic_source'));
        if (sourceDir.existsSync()) {
          for (var file in sourceDir.listSync()) {
            if (file is File) {
              await zipFile.addFile(file, 'comic_source/${file.name}');
            }
          }
        }
      } finally {
        await zipFile.close();
      }
    });
    return cacheFile;
  } catch (_) {
    cacheFile.deleteIgnoreError();
    rethrow;
  } finally {
    await stagingDir.deleteIgnoreError(recursive: true);
  }
}

enum ImportResult { applied, unchanged, cancelled }

Future<ImportResult> importAppData(
  File file, [
  bool checkVersion = false,
  int? expectedVersion,
  String? expectedRevision,
  bool Function()? allowed,
  Set<String> only = const {},
  Future<void> Function()? beforeReplace,
]) async {
  // Replacing a file that another program holds, or a full disk keeps from
  // being written, could lose it.
  if (DataRecovery.syncedFiles.any(DataRecovery.instance.isUnavailable)) {
    throw StateError('A database is unavailable. Restart the app first.');
  }
  final cacheDir = await Directory(App.cachePath).createTemp('temp_data_');
  try {
    final cachePath = cacheDir.path;
    await Isolate.run(() => extractComicArchive(file.path, cachePath));
    final dataFile = cacheDir.joinFile('appdata.json');
    Map<String, dynamic>? data;
    if (dataFile.existsSync() && only.isEmpty) {
      data = await Appdata.readSettingsFile(dataFile);
      final settings = data!['settings'] as Map;
      final version = settings['dataVersion'];
      final revision = settings['dataRevision'] ?? '';
      if ((version != null && (version is! int || version < 0)) ||
          revision is! String) {
        throw const FormatException('Invalid backup revision');
      }
      if (checkVersion) {
        if (version is! int ||
            (expectedVersion != null && version != expectedVersion) ||
            (expectedRevision != null && revision != expectedRevision)) {
          throw const FormatException(
            'WebDAV filename and backup revision disagree. Keep the backup for manual recovery.',
          );
        }
        if (version <= (appdata.settings['dataVersion'] as int)) {
          return ImportResult.unchanged;
        }
      }
    } else if (checkVersion) {
      throw const FormatException('WebDAV backup has no settings');
    }

    final databases = {
      for (final name in [
        'history.db',
        'local_favorite.db',
        'cookie.db',
        'scheduler.db',
      ])
        if ((only.isEmpty || only.contains(name)) &&
            cacheDir.joinFile(name).existsSync())
          name: cacheDir.joinFile(name),
    };
    if (only.isNotEmpty && databases.isEmpty) {
      throw const FormatException('The backup does not contain this data');
    }
    for (final db in databases.values) {
      _verifyDatabaseIntegrity(db.path);
      _checkSchema(db);
    }
    final scheduler = databases.remove('scheduler.db');
    final tasks = scheduler == null
        ? null
        : SchedulerStore.readTasksFrom(scheduler.path);
    if (scheduler != null) {
      final db = sqlite3.open(scheduler.path, mode: OpenMode.readOnly);
      try {
        if (tasks!.length !=
            db.select('SELECT count(*) FROM scheduled_tasks').first[0]) {
          throw const FormatException('Unreadable scheduled task in backup');
        }
      } finally {
        db.dispose();
      }
    }

    final sourceDir = Directory(FilePath.join(cachePath, 'comic_source'));
    final sources = <File>[];
    if (sourceDir.existsSync() && only.isEmpty) {
      for (final entry in sourceDir.listSync(followLinks: false)) {
        if (entry is! File ||
            entry.name.contains('\\') ||
            entry.name.contains('/')) {
          throw const FormatException('Invalid comic source file');
        }
        sources.add(entry);
      }
    }
    if (data == null && databases.isEmpty && tasks == null && sources.isEmpty) {
      throw const FormatException('Empty backup');
    }
    await HistoryManager().flushProgress();
    await appdata.flushPendingData();
    for (final source in ComicSource.all()) {
      await source.flushPendingData();
    }
    await beforeReplace?.call();
    if (allowed != null && !allowed()) return ImportResult.cancelled;
    final engine = SchedulerEngine();
    if (appdata.restoring || engine.isBusy) {
      throw StateError('Another restore or scheduled task is running');
    }
    final journal = RestoreJournal(App.dataPath);
    final oldSettings =
        jsonDecode(jsonEncode(appdata.toJson())) as Map<String, dynamic>;
    final wasStarted = engine.isStarted;
    final hadTimer = engine.hasTickTimer;
    final hadStore = SchedulerStore().isOpen;
    final schedulerPath = FilePath.join(App.dataPath, 'scheduler.db');
    final hasHistory = databases.containsKey('history.db');
    final hasFavorites = databases.containsKey('local_favorite.db');
    final hasCookie = databases.containsKey('cookie.db');
    final hadCookie = SingleInstanceCookieJar.instance != null;
    var cookieClosed = false;
    var reloadingSources = false;

    void closeDatabases() {
      if (hasHistory) HistoryManager().close();
      if (hasFavorites) LocalFavoritesManager().close();
      if (hasCookie && !cookieClosed && hadCookie) {
        SingleInstanceCookieJar.instance!.dispose();
        cookieClosed = true;
      }
      if (tasks != null) {
        engine.close();
      } else if (wasStarted) {
        engine.stop();
      }
    }

    Future<void> openDatabases() async {
      if (hasHistory) await HistoryManager().init();
      if (hasFavorites) await LocalFavoritesManager().init();
      if (cookieClosed) {
        SingleInstanceCookieJar.instance!.init();
        cookieClosed = false;
      }
    }

    Future<void> resumeScheduler() async {
      if (wasStarted) {
        await engine.init(
          databasePath: schedulerPath,
          startTimer: hadTimer,
          markRunOnStart: false,
          recoverRuns: false,
          strict: true,
        );
      } else if (hadStore) {
        SchedulerStore().open(schedulerPath);
      }
    }

    appdata.restoring = true;
    try {
      closeDatabases();
      journal.begin({
        ...databases.keys,
        if (tasks != null) 'scheduler.db',
        if (sources.isNotEmpty) 'comic_source',
        'appdata.json',
        'syncdata.json',
      });
      for (final db in databases.entries) {
        db.value.copySync(FilePath.join(App.dataPath, db.key));
      }
      // Pages read these databases while they build. Everything since they
      // were closed is synchronous, so no frame is drawn in between: one that
      // is would break the whole interface until the next start.
      await openDatabases();
      if (tasks != null) {
        engine.restoreTasks(
          tasks,
          databasePath: schedulerPath,
          onlyIfEmpty: checkVersion,
        );
      }
      if (sources.isNotEmpty) {
        final target = Directory(FilePath.join(App.dataPath, 'comic_source'));
        target.createSync();
        for (final source in sources) {
          source.copySync(FilePath.join(target.path, source.name));
        }
      }
      if (data != null) {
        if (!checkVersion) {
          // Restoring an old backup must not rewind the sync version, or the
          // next WebDAV download would replace the restored data right away.
          final restored = data['settings'] as Map;
          final version = restored['dataVersion'];
          if (version is! int ||
              version <= (appdata.settings['dataVersion'] as int)) {
            restored
              ..remove('dataVersion')
              ..remove('dataRevision');
          }
        }
        await appdata.syncData(data, restore: !checkVersion);
        // The settings name the folder, so it is only known from here on.
        if (LocalFavoritesManager().isInitialized) {
          LocalFavoritesManager().prepareFollowUpdatesFolder();
        }
      }
      if (sources.isNotEmpty) {
        reloadingSources = true;
        await ComicSourceManager().reload();
        if (ComicSourceManager().loadErrors.isNotEmpty) {
          throw const FormatException('Could not load restored comic sources');
        }
        for (final source in ComicSource.all()) {
          await source.flushPendingData();
        }
      }
      await appdata.flushPendingData();
      await resumeScheduler();
      journal.commit();
      databases.keys.forEach(DataRecovery.instance.dismiss);
      if (data != null) DataRecovery.instance.dismiss('appdata.json');
      return ImportResult.applied;
    } catch (_) {
      closeDatabases();
      journal.recover();
      appdata.restoreSnapshot(oldSettings);
      await openDatabases();
      await resumeScheduler();
      if (reloadingSources) await ComicSourceManager().reload();
      rethrow;
    } finally {
      appdata.restoring = false;
    }
  } finally {
    await cacheDir.deleteIgnoreError(recursive: true);
  }
}

void _checkSchema(File file) {
  final db = sqlite3.open(file.path, mode: OpenMode.readOnly);
  try {
    void requireColumns(String table, List<String> columns) {
      final names = db
          .select('SELECT name FROM pragma_table_info(?)', [table])
          .map((row) => row['name'])
          .toSet();
      if (!names.containsAll(columns)) {
        throw FormatException('Invalid ${file.name} schema');
      }
    }

    switch (file.name) {
      case 'history.db':
        requireColumns('history', [
          'id',
          'type',
          'title',
          'subtitle',
          'cover',
          'ep',
          'page',
          'time',
          'readEpisode',
          'max_page',
        ]);
      case 'cookie.db':
        requireColumns('cookies', [
          'name',
          'value',
          'domain',
          'path',
          'expires',
          'secure',
          'httpOnly',
        ]);
      case 'local_favorite.db':
        final tables = db.select(
          "SELECT name FROM sqlite_master WHERE type='table'",
        );
        if (tables.isEmpty) {
          throw const FormatException('Empty favorites database');
        }
        for (final table in tables) {
          final name = table['name'] as String;
          if (name == 'folder_order' || name == 'folder_sync') continue;
          requireColumns(name, [
            'id',
            'name',
            'type',
            'author',
            'tags',
            'cover_path',
            'time',
            'display_order',
          ]);
        }
    }
  } finally {
    db.dispose();
  }
}

Future<void> importPicaData(File file) async {
  final stamp = DateTime.now().microsecondsSinceEpoch;
  var cacheDirPath = FilePath.join(App.cachePath, 'temp_data_$stamp');
  var cacheDir = Directory(cacheDirPath);
  if (cacheDir.existsSync()) {
    cacheDir.deleteSync(recursive: true);
  }
  cacheDir.createSync(recursive: true);
  try {
    await Isolate.run(() => extractComicArchive(file.path, cacheDirPath));
    var localFavoriteFile = cacheDir.joinFile("local_favorite.db");
    if (localFavoriteFile.existsSync()) {
      var db = sqlite3.open(localFavoriteFile.path);
      try {
        var folderNames = db
            .select("SELECT name FROM sqlite_master WHERE type='table';")
            .map((e) => e["name"] as String)
            .toList();
        folderNames.removeWhere(
          (e) => e == "folder_order" || e == "folder_sync",
        );
        for (var folderSyncValue in db.select("SELECT * FROM folder_sync;")) {
          var folderName = folderSyncValue["folder_name"];
          String sourceKey = folderSyncValue["key"];
          sourceKey = sourceKey.toLowerCase() == "htmanga"
              ? "wnacg"
              : sourceKey;
          // 有值就跳过
          if (LocalFavoritesManager().findLinked(folderName).$1 != null) {
            continue;
          }
          try {
            LocalFavoritesManager().linkFolderToNetwork(
              folderName,
              sourceKey,
              jsonDecode(folderSyncValue["sync_data"])["folderId"],
            );
          } catch (e, stack) {
            Log.error(e.toString(), stack);
          }
        }
        for (var folderName in folderNames) {
          if (!LocalFavoritesManager().existsFolder(folderName)) {
            LocalFavoritesManager().createFolder(folderName);
          }
          for (var comic in db.select("SELECT * FROM \"$folderName\";")) {
            LocalFavoritesManager().addComic(
              folderName,
              FavoriteItem(
                id: comic['target'],
                name: comic['name'],
                coverPath: comic['cover_path'],
                author: comic['author'],
                type: ComicType(switch (comic['type']) {
                  0 => 'picacg'.hashCode,
                  1 => 'ehentai'.hashCode,
                  2 => 'jm'.hashCode,
                  3 => 'hitomi'.hashCode,
                  4 => 'wnacg'.hashCode,
                  6 => 'nhentai'.hashCode,
                  _ => comic['type'],
                }),
                tags: comic['tags'].split(','),
              ),
            );
          }
        }
      } catch (e) {
        Log.error("Import Data", "Failed to import local favorite: $e");
      } finally {
        db.dispose();
      }
    }
    var historyFile = cacheDir.joinFile("history.db");
    if (historyFile.existsSync()) {
      var db = sqlite3.open(historyFile.path);
      try {
        for (var comic in db.select("SELECT * FROM history;")) {
          HistoryManager().addHistory(
            History.fromMap({
              "type": switch (comic['type']) {
                0 => 'picacg'.hashCode,
                1 => 'ehentai'.hashCode,
                2 => 'jm'.hashCode,
                3 => 'hitomi'.hashCode,
                4 => 'wnacg'.hashCode,
                5 => 'nhentai'.hashCode,
                _ => comic['type'],
              },
              "id": comic['target'],
              "max_page": comic["max_page"],
              "ep": comic["ep"],
              "page": comic["page"],
              "time": comic["time"],
              "title": comic["title"],
              "subtitle": comic["subtitle"],
              "cover": comic["cover"],
              "readEpisode": [comic["ep"]],
            }),
          );
        }
        List<ImageFavoritesComic> imageFavoritesComicList =
            ImageFavoriteManager().comics;
        for (var comic in db.select("SELECT * FROM image_favorites;")) {
          String sourceKey = comic["id"].split("-")[0];
          // 换名字了, 绅士漫画
          if (sourceKey.toLowerCase() == "htmanga") {
            sourceKey = "wnacg";
          }
          if (ComicSource.find(sourceKey) == null) {
            continue;
          }
          String id = comic["id"].split("-")[1];
          int page = comic["page"];
          // 章节和page是从1开始的, pica 可能有从 0 开始的, 得转一下
          int ep = comic["ep"] == 0 ? 1 : comic["ep"];
          String title = comic["title"];
          String epName = "";
          ImageFavoritesComic? tempComic = imageFavoritesComicList
              .firstWhereOrNull((e) => e.id == id && e.sourceKey == sourceKey);
          ImageFavorite curImageFavorite = ImageFavorite(
            page,
            "",
            null,
            "",
            id,
            ep,
            sourceKey,
            epName,
          );
          if (tempComic == null) {
            tempComic = ImageFavoritesComic(
              id,
              [],
              title,
              sourceKey,
              [],
              [],
              DateTime.now(),
              "",
              {},
              "",
              1,
            );
            tempComic.imageFavoritesEp = [
              ImageFavoritesEp("", ep, [curImageFavorite], epName, 1),
            ];
            imageFavoritesComicList.add(tempComic);
          } else {
            ImageFavoritesEp? tempEp = tempComic.imageFavoritesEp
                .firstWhereOrNull((e) => e.ep == ep);
            if (tempEp == null) {
              tempComic.imageFavoritesEp.add(
                ImageFavoritesEp("", ep, [curImageFavorite], epName, 1),
              );
            } else {
              // 如果已经有这个page了, 就不添加了
              if (tempEp.imageFavorites.firstWhereOrNull(
                    (e) => e.page == page,
                  ) ==
                  null) {
                tempEp.imageFavorites.add(curImageFavorite);
              }
            }
          }
        }
        for (var temp in imageFavoritesComicList) {
          ImageFavoriteManager().addOrUpdateOrDelete(
            temp,
            temp == imageFavoritesComicList.last,
          );
        }
      } catch (e, stack) {
        Log.error("Import Data", "Failed to import history: $e", stack);
      } finally {
        db.dispose();
      }
    }
  } finally {
    cacheDir.deleteIgnoreError(recursive: true);
  }
}
