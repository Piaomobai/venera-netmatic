import 'dart:convert';
import 'dart:isolate';

import 'package:path/path.dart' as path_util;
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/scheduler/engine.dart';
import 'package:venera_netmatic/foundation/scheduler/store.dart';
import 'package:venera_netmatic/network/cookie_jar.dart';
import 'package:venera_netmatic/network/download.dart';
import 'package:venera_netmatic/utils/ext.dart';
import 'package:zip_flutter/zip_flutter.dart';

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
    if (res.isEmpty || res.first.values.first?.toString().toLowerCase() != 'ok') {
      throw FormatException('Database integrity check failed: $dbPath');
    }
  } finally {
    db.dispose();
  }
}

void _backupDatabaseWithSidecars(
  String liveDbPath,
  String backupPrefix,
  List<({String live, String backup})> backups,
) {
  for (final suffix in ['', '-wal', '-shm']) {
    final src = File('$liveDbPath$suffix');
    if (src.existsSync()) {
      final bak = '$backupPrefix$suffix';
      File(bak).deleteIfExistsSync();
      src.renameSync(bak);
      backups.add((live: '$liveDbPath$suffix', backup: bak));
    }
  }
}

Future<File> exportAppData([
  bool sync = true,
  bool includeCookies = true,
]) async {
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
    if (sync && !File(FilePath.join(dataPath, 'syncdata.json')).existsSync()) {
      await appdata.saveData(false);
    }
    await Isolate.run(() {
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

      final zipFile = ZipFile.open(cacheFilePath);
      try {
        for (final dbName in [
          'history.db',
          'local_favorite.db',
          if (includeCookies) 'cookie.db',
          'scheduler.db',
        ]) {
          final stagedDb = File(FilePath.join(stagingDir.path, dbName));
          if (stagedDb.existsSync()) {
            zipFile.addFile(dbName, stagedDb.path);
          }
        }
        final appdataPath = FilePath.join(
          dataPath,
          sync ? 'syncdata.json' : 'appdata.json',
        );
        if (File(appdataPath).existsSync()) {
          zipFile.addFile('appdata.json', appdataPath);
        }
        final sourceDir = Directory(FilePath.join(dataPath, 'comic_source'));
        if (sourceDir.existsSync()) {
          for (var file in sourceDir.listSync()) {
            if (file is File) {
              zipFile.addFile('comic_source/${file.name}', file.path);
            }
          }
        }
      } finally {
        zipFile.close();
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

Future<void> importAppData(File file, [bool checkVersion = false]) async {
  final stamp = DateTime.now().microsecondsSinceEpoch;
  var cacheDirPath = FilePath.join(App.cachePath, 'temp_data_$stamp');
  var cacheDir = Directory(cacheDirPath);
  if (cacheDir.existsSync()) {
    cacheDir.deleteSync(recursive: true);
  }
  cacheDir.createSync(recursive: true);
  try {
    await Isolate.run(() => extractComicArchive(file.path, cacheDirPath));
    var historyFile = cacheDir.joinFile("history.db");
    var localFavoriteFile = cacheDir.joinFile("local_favorite.db");
    var appdataFile = cacheDir.joinFile("appdata.json");
    var cookieFile = cacheDir.joinFile("cookie.db");
    var schedulerFile = cacheDir.joinFile("scheduler.db");

    Map<String, dynamic>? parsedAppdata;
    if (appdataFile.existsSync()) {
      final decoded = jsonDecode(await appdataFile.readAsString());
      if (decoded is! Map) {
        throw const FormatException('Invalid appdata.json in backup');
      }
      parsedAppdata = Map<String, dynamic>.from(decoded);
      if (checkVersion) {
        final settings = parsedAppdata['settings'];
        final version = settings is Map ? settings['dataVersion'] : null;
        if (version is int && version <= (appdata.settings['dataVersion'] as int? ?? 0)) {
          return;
        }
      }
    }

    for (final dbFile in [
      historyFile,
      localFavoriteFile,
      cookieFile,
      schedulerFile,
    ]) {
      if (await dbFile.exists()) {
        _verifyDatabaseIntegrity(dbFile.path);
      }
    }

    var comicSourceDir = Directory(FilePath.join(cacheDirPath, "comic_source"));
    final stagedSources = <File>[];
    if (comicSourceDir.existsSync()) {
      for (final entity in comicSourceDir.listSync(followLinks: false)) {
        if (entity is Link) {
          throw FormatException('Unsafe symlink in comic_source: ${entity.path}');
        }
        if (entity is File) {
          final name = entity.name;
          if (name.isEmpty ||
              name == '.' ||
              name == '..' ||
              name.contains('/') ||
              name.contains('\\')) {
            throw FormatException('Unsafe comic_source file name: $name');
          }
          stagedSources.add(entity);
        }
      }
    }

    final hasHistory = await historyFile.exists();
    final hasFavorites = await localFavoriteFile.exists();
    final hasCookie = await cookieFile.exists();

    final liveHistory = FilePath.join(App.dataPath, 'history.db');
    final liveFavorites = FilePath.join(App.dataPath, 'local_favorite.db');
    final liveCookie = FilePath.join(App.dataPath, 'cookie.db');

    final tmpHistory = '$liveHistory.importing_$stamp';
    final tmpFavorites = '$liveFavorites.importing_$stamp';
    final tmpCookie = '$liveCookie.importing_$stamp';

    if (hasHistory) await historyFile.copy(tmpHistory);
    if (hasFavorites) await localFavoriteFile.copy(tmpFavorites);
    if (hasCookie) await cookieFile.copy(tmpCookie);

    final backups = <({String live, String backup})>[];
    var installed = false;
    try {
      if (hasHistory) await HistoryManager().closeAsync();
      if (hasFavorites) LocalFavoritesManager().close();
      if (hasCookie) SingleInstanceCookieJar.instance?.dispose();

      if (hasHistory) {
        _backupDatabaseWithSidecars(liveHistory, '$liveHistory.bak_$stamp', backups);
        File(tmpHistory).renameSync(liveHistory);
      }
      if (hasFavorites) {
        _backupDatabaseWithSidecars(liveFavorites, '$liveFavorites.bak_$stamp', backups);
        File(tmpFavorites).renameSync(liveFavorites);
      }
      if (hasCookie) {
        _backupDatabaseWithSidecars(liveCookie, '$liveCookie.bak_$stamp', backups);
        File(tmpCookie).renameSync(liveCookie);
      }
      installed = true;
    } catch (_) {
      for (final p in [tmpHistory, tmpFavorites, tmpCookie]) {
        File(p).deleteIfExistsSync();
      }
      for (final entry in backups.reversed) {
        try {
          if (File(entry.live).existsSync()) {
            File(entry.live).deleteSync();
          }
          if (File(entry.backup).existsSync()) {
            File(entry.backup).renameSync(entry.live);
          }
        } catch (_) {}
      }
      rethrow;
    } finally {
      if (installed) {
        for (final entry in backups) {
          File(entry.backup).deleteIfExistsSync();
        }
      }
      if (hasHistory) await HistoryManager().init();
      if (hasFavorites) await LocalFavoritesManager().init();
      if (hasCookie) {
        SingleInstanceCookieJar.instance = SingleInstanceCookieJar(liveCookie)..init();
      }
    }

    if (parsedAppdata != null) {
      appdata.syncData(parsedAppdata);
    }

    // 手动导入时用备份中的定时任务替换现有任务；WebDAV 同步（checkVersion）
    // 只在本机还没有任务时恢复，避免多台设备互相覆盖各自的任务。
    if (await schedulerFile.exists()) {
      final tasks = SchedulerStore.readTasksFrom(schedulerFile.path);
      SchedulerEngine().restoreTasks(
        tasks,
        databasePath: FilePath.join(App.dataPath, 'scheduler.db'),
        onlyIfEmpty: checkVersion,
      );
    }

    if (comicSourceDir.existsSync()) {
      final targetSourceDir = Directory(FilePath.join(App.dataPath, "comic_source"));
      final backupSourceDir = Directory(
        FilePath.join(App.dataPath, "comic_source.bak_$stamp"),
      );
      final hadOldSources = targetSourceDir.existsSync();
      if (hadOldSources) {
        targetSourceDir.renameSync(backupSourceDir.path);
      }
      try {
        targetSourceDir.createSync(recursive: true);
        final canonicalTarget = path_util.canonicalize(targetSourceDir.path);
        for (var file in stagedSources) {
          var targetFile = FilePath.join(targetSourceDir.path, file.name);
          if (!path_util.isWithin(canonicalTarget, path_util.canonicalize(targetFile))) {
            throw FormatException('Unsafe comic_source target: ${file.name}');
          }
          await file.copy(targetFile);
        }
        await ComicSourceManager().reload();
        if (hadOldSources) {
          backupSourceDir.deleteIgnoreError(recursive: true);
        }
      } catch (_) {
        targetSourceDir.deleteIgnoreError(recursive: true);
        if (hadOldSources && backupSourceDir.existsSync()) {
          backupSourceDir.renameSync(targetSourceDir.path);
        }
        rethrow;
      }
    }
  } finally {
    cacheDir.deleteIgnoreError(recursive: true);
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
