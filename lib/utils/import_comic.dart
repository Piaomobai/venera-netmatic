import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:sqlite3/sqlite3.dart' as sql;
import 'package:venera_netmatic/utils/ext.dart';
import 'package:venera_netmatic/utils/translations.dart';
import 'cbz.dart';
import 'comic_files.dart';
import 'io.dart';

class ImportComic {
  final String? selectedFolder;
  final bool copyToLocal;

  const ImportComic({this.selectedFolder, this.copyToLocal = true});

  Future<bool> cbz() async {
    var file = await selectFile(ext: ['cbz', 'zip', '7z', 'cb7']);
    Map<String?, List<LocalComic>> imported = {};
    String? problem;
    if (file == null) {
      return false;
    }
    var controller = showLoadingDialog(App.rootContext, allowCancel: false);
    try {
      var comic = await CBZ.import(File(file.path));
      imported[selectedFolder] = [comic];
    } catch (e, s) {
      Log.error("Import Comic", e.toString(), s);
      problem = e.toString();
    }
    controller.close();
    return registerComics(imported, false, problem: problem);
  }

  Future<bool> multipleCbz() async {
    var picker = DirectoryPicker();
    var dir = await picker.pickDirectory(directAccess: true);
    if (dir != null) {
      var files = (await dir.list().toList()).whereType<File>().toList();
      const supportedExtensions = ['cbz', 'zip', '7z', 'cb7'];
      files.removeWhere(
        (e) =>
            e.name.startsWith('.') ||
            !supportedExtensions.contains(e.extension.toLowerCase()),
      );
      files.sort((a, b) => compareNatural(a.name, b.name));
      Map<String?, List<LocalComic>> imported = {};
      var controller = showLoadingDialog(App.rootContext, allowCancel: false);
      var comics = <LocalComic>[];
      var failed = 0;
      for (var file in files) {
        try {
          var comic = await CBZ.import(file);
          comics.add(comic);
        } catch (e, s) {
          failed++;
          Log.error("Import Comic", e.toString(), s);
        }
      }
      final problem = failed > 0
          ? "Failed to import @a files".tlParams({'a': failed})
          : comics.isEmpty
          ? "No valid comics found".tl
          : null;
      imported[selectedFolder] = comics;
      controller.close();
      return registerComics(imported, false, problem: problem);
    }
    return false;
  }

  Future<bool> ehViewer() async {
    var dbFile = await selectFile(ext: ['db']);
    final picker = DirectoryPicker();
    final comicSrc = await picker.pickDirectory();
    Map<String?, List<LocalComic>> imported = {};
    if (dbFile == null || comicSrc == null) {
      return false;
    }

    bool cancelled = false;
    String? problem;
    var controller = showLoadingDialog(
      App.rootContext,
      onCancel: () {
        cancelled = true;
      },
    );

    try {
      imported = await readEhViewer(
        File(dbFile.path),
        comicSrc,
        isCancelled: () => cancelled,
      );

      //Android specific
      var cache = FilePath.join(App.cachePath, dbFile.name);
      await File(cache).deleteIgnoreError();
    } catch (e, s) {
      Log.error("Import Comic", e.toString(), s);
      problem = e.toString();
    }
    controller.close();
    if (cancelled) return false;
    return registerComics(imported, copyToLocal, problem: problem);
  }

  /// The finished downloads of an EhViewer export, by favorites folder.
  Future<Map<String?, List<LocalComic>>> readEhViewer(
    File dbFile,
    Directory comicSrc, {
    bool Function()? isCancelled,
  }) async {
    bool cancelled() => isCancelled?.call() ?? false;
    final imported = <String?, List<LocalComic>>{};
    var db = sql.sqlite3.open(dbFile.path);

    Future<List<LocalComic>> validateComics(List<sql.Row> comics) async {
      List<LocalComic> imported = [];
      for (var comic in comics) {
        if (cancelled()) {
          return imported;
        }
        var comicDir = Directory(
          FilePath.join(comicSrc.path, comic['DIRNAME'] as String),
        );
        String titleJP = comic['TITLE_JPN'] == null
            ? ""
            : comic['TITLE_JPN'] as String;
        String title = titleJP == "" ? comic['TITLE'] as String : titleJP;
        int timeStamp = comic['TIME'] as int;
        DateTime downloadTime = timeStamp != 0
            ? DateTime.fromMillisecondsSinceEpoch(timeStamp)
            : DateTime.now();
        var comicObj = await _checkSingleComic(
          comicDir,
          title: title,
          tags: [
            //1 >> x
            [
              "MISC",
              "DOUJINSHI",
              "MANGA",
              "ARTISTCG",
              "GAMECG",
              "IMAGE SET",
              "COSPLAY",
              "ASIAN PORN",
              "NON-H",
              "WESTERN",
            ][(log(max(comic['CATEGORY'] as int, 1)) / ln2).floor().clamp(
              0,
              9,
            )],
          ],
          createTime: downloadTime,
        );
        if (comicObj == null) {
          continue;
        }
        imported.add(comicObj);
      }
      return imported;
    }

    var tags = <String>[""];
    tags.addAll(
      db
          .select("""
            SELECT * FROM DOWNLOAD_LABELS LB
            ORDER BY  LB.TIME DESC;
          """)
          .map((r) => r['LABEL'] as String)
          .toList(),
    );

    for (var tag in tags) {
      if (cancelled()) {
        break;
      }
      var folderName = tag == '' ? '(EhViewer)Default'.tl : '(EhViewer)$tag';
      var comicList = db
          .select(
            """
              SELECT * 
              FROM DOWNLOAD_DIRNAME DN
              LEFT JOIN DOWNLOADS DL
              ON DL.GID = DN.GID
              WHERE DL.LABEL ${tag == '' ? 'IS NULL' : '= ?'} AND DL.STATE = 3
              ORDER BY DL.TIME DESC
            """,
            [if (tag != '') tag],
          )
          .toList();

      var validComics = await validateComics(comicList);
      imported[folderName] = validComics;
      if (validComics.isNotEmpty &&
          !LocalFavoritesManager().existsFolder(folderName)) {
        LocalFavoritesManager().createFolder(folderName);
      }
    }
    db.dispose();
    return imported;
  }

  Future<bool> directory(bool single) async {
    final picker = DirectoryPicker();
    final path = await picker.pickDirectory();
    if (path == null) {
      return false;
    }
    Map<String?, List<LocalComic>> imported = {selectedFolder: []};
    String? problem;
    try {
      final found = await scanDirectory(path, single: single);
      if (single && found.isEmpty) {
        App.rootContext.showMessage(message: "Invalid Comic".tl);
        return false;
      }
      imported[selectedFolder]!.addAll(found);
    } catch (e, s) {
      Log.error("Import Comic", e.toString(), s);
      problem = e.toString();
    }
    return registerComics(imported, copyToLocal, problem: problem);
  }

  Future<bool> localDownloads() async {
    var localDir = LocalManager().directory;
    Map<String?, List<LocalComic>> imported = {null: []};
    bool cancelled = false;
    String? problem;
    var controller = showLoadingDialog(
      App.rootContext,
      onCancel: () {
        cancelled = true;
      },
    );
    try {
      if (!await localDir.exists()) {
        App.rootContext.showMessage(message: "Local path not found".tl);
        controller.close();
        return false;
      }
      await scanUnregistered(imported[null]!, isCancelled: () => cancelled);
      if (!cancelled && imported[null]!.isEmpty) {
        problem = "No valid comics found".tl;
      }
    } catch (e, s) {
      Log.error("Import Comic", e.toString(), s);
      problem = e.toString();
    }
    controller.close();
    if (cancelled) return false;
    return registerComics(imported, false, problem: problem);
  }

  /// Adds to [found] the comics in the storage folder that the library does
  /// not list.
  Future<void> scanUnregistered(
    List<LocalComic> found, {
    bool Function()? isCancelled,
  }) async {
    // Downloads are stored as `<source>/<author>/<title>`; older libraries
    // keep titles at the top level. A folder with images at its root is a
    // comic (downloads always write the cover there); any other folder is
    // searched one level deeper.
    final registered = LocalManager().registeredDirectoryLookup();
    Future<void> scan(Directory dir, int depth) async {
      await for (var entry in dir.list(followLinks: false)) {
        if (isCancelled?.call() ?? false) return;
        if (entry is! Directory || registered(entry.path)) continue;
        var stat = await entry.stat();
        var result = await _checkSingleComic(
          entry,
          createTime: stat.modified,
          useRelativePath: true,
          requireRootImage: true,
        );
        if (result != null) {
          found.add(result);
        } else if (depth < 2 && !await _hasRootImage(entry)) {
          await scan(entry, depth + 1);
        }
      }
    }

    await scan(LocalManager().directory, 0);
  }

  /// The comic in [directory], or every comic in its subfolders when [single]
  /// is false. Comics the library already has are left out.
  Future<List<LocalComic>> scanDirectory(
    Directory directory, {
    required bool single,
    bool Function()? isCancelled,
  }) async {
    if (single) {
      final result = await _checkSingleComic(directory);
      return [?result];
    }
    final found = <LocalComic>[];
    await for (var entry in directory.list()) {
      if (isCancelled?.call() ?? false) break;
      if (entry is Directory) {
        final result = await _checkSingleComic(entry);
        if (result != null) found.add(result);
      }
    }
    return found;
  }

  static Future<bool> _hasRootImage(Directory directory) async {
    await for (var entry in directory.list()) {
      if (entry is File && isComicImageFileName(entry.name)) {
        return true;
      }
    }
    return false;
  }

  /// The image names directly inside [directory].
  static Future<List<String>> _imageNames(Directory directory) async => [
    await for (var entry in directory.list())
      if (entry is File && isComicImageFileName(entry.name)) entry.name,
  ];

  //Automatically search for cover image and chapters
  Future<LocalComic?> _checkSingleComic(
    Directory directory, {
    String? id,
    String? title,
    String? subtitle,
    List<String>? tags,
    DateTime? createTime,
    bool useRelativePath = false,
    bool requireRootImage = false,
  }) async {
    if (!(await directory.exists())) return null;
    var name = title ?? directory.name;
    // Restored downloads are stored relative to the library root, which may
    // be nested (`<source>/<author>/<title>`).
    var directoryPath = useRelativePath
        ? LocalManager().relativeDirectoryOf(directory.path)
        : directory.path;
    if (LocalManager().findByName(name) != null ||
        (useRelativePath && LocalManager().findByName(directoryPath) != null)) {
      Log.info("Import Comic", "Comic already exists: $name");
      return null;
    }
    bool hasChapters = false;
    var chapters = <String>[];
    var coverPath = ''; // relative path to the cover image
    var fileList = <String>[];
    await for (var entry in directory.list()) {
      if (isHiddenComicEntry(entry.name)) continue;
      if (entry is Directory) {
        var hasImages = false;
        await for (var file in entry.list()) {
          if (file is Directory && !isHiddenComicEntry(file.name)) {
            Log.info(
              "Import Comic",
              "Invalid Chapter: ${entry.name}\nA directory is found in the chapter directory.",
            );
            return null;
          }
          if (file is File && isComicImageFileName(file.name)) {
            hasImages = true;
          }
        }
        // A folder without pages (notes, extras) is not a chapter.
        if (hasImages) {
          hasChapters = true;
          chapters.add(entry.name);
        }
      } else if (entry is File) {
        if (isComicImageFileName(entry.name)) {
          fileList.add(entry.name);
        }
      }
    }

    if (fileList.isEmpty && (!hasChapters || requireRootImage)) {
      return null;
    }

    chapters.sort(compareNatural);
    if (fileList.isNotEmpty) {
      fileList.sort(compareComicPages);
      coverPath =
          fileList.firstWhereOrNull(
            (l) => l.toLowerCase().startsWith('cover'),
          ) ??
          fileList.first;
    } else {
      // The cover is optional: use the first image of the first chapter.
      for (var chapter in chapters) {
        final images = await _imageNames(
          Directory(FilePath.join(directory.path, chapter)),
        );
        if (images.isNotEmpty) {
          images.sort(compareComicPages);
          coverPath = '$chapter/${images.first}';
          break;
        }
      }
    }
    if (coverPath == '') {
      Log.info("Import Comic", "Invalid Comic: $name\nNo cover image found.");
      return null;
    }
    return LocalComic(
      id: id ?? '0',
      title: name,
      subtitle: subtitle ?? '',
      tags: tags ?? [],
      directory: directoryPath,
      chapters: hasChapters
          ? ComicChapters(Map.fromIterables(chapters, chapters))
          : null,
      cover: coverPath,
      comicType: ComicType.local,
      downloadedChapters: chapters,
      createdAt: createTime ?? DateTime.now(),
    );
  }

  static Future<Map<String, String>> _copyDirectories(
    Map<String, dynamic> data,
  ) async {
    return overrideIO(() async {
      var toBeCopied = data['toBeCopied'] as List<String>;
      var destination = data['destination'] as String;
      Map<String, String> result = {};
      for (var dir in toBeCopied) {
        var source = Directory(dir);
        var dest = Directory("$destination/${source.name}");
        if (dest.existsSync()) {
          // The destination directory already exists, and it is not managed by the app.
          // Rename the old directory to avoid conflicts.
          Log.info(
            "Import Comic",
            "Directory already exists: ${source.name}\nRenaming the old directory.",
          );
          final backupName = findValidDirectoryName(
            dest.parent.path,
            "${dest.name}_old",
          );
          dest.renameSync(FilePath.join(dest.parent.path, backupName));
        }
        dest.createSync();
        await copyDirectory(source, dest);
        result[source.path] = dest.path;
      }
      return result;
    });
  }

  Future<Map<String?, List<LocalComic>>> _copyComicsToLocalDir(
    Map<String?, List<LocalComic>> comics,
    void Function(Object error) onCopyError,
  ) async {
    var destPath = LocalManager().path;
    Map<String?, List<LocalComic>> result = {};
    for (var favoriteFolder in comics.keys) {
      result[favoriteFolder] = comics[favoriteFolder]!
          .where((c) => c.directory.startsWith(destPath))
          .toList();
      comics[favoriteFolder]!.removeWhere(
        (c) => c.directory.startsWith(destPath),
      );

      if (comics[favoriteFolder]!.isEmpty) {
        continue;
      }

      try {
        // copy the comics to the local directory
        var pathMap = await compute<Map<String, dynamic>, Map<String, String>>(
          _copyDirectories,
          {
            'toBeCopied': comics[favoriteFolder]!
                .map((e) => e.directory)
                .toList(),
            'destination': destPath,
          },
        );
        //Construct a new object since LocalComic.directory is a final String
        for (var c in comics[favoriteFolder]!) {
          result[favoriteFolder]!.add(
            LocalComic(
              id: c.id,
              title: c.title,
              subtitle: c.subtitle,
              tags: c.tags,
              // Relative to the library root, so moving the library (or a
              // changed iOS container path) keeps these comics readable.
              directory: LocalManager().relativeDirectoryOf(
                pathMap[c.directory]!,
              ),
              chapters: c.chapters,
              cover: c.cover,
              comicType: c.comicType,
              downloadedChapters: c.downloadedChapters,
              createdAt: c.createdAt,
            ),
          );
        }
      } catch (e, s) {
        onCopyError(e);
        Log.error("Import Comic", e.toString(), s);
        return result;
      }
    }
    return result;
  }

  /// Adds [importedComics] to the library and to their favorites folders,
  /// first copying them into the storage folder when [copy] is true. Returns
  /// the added comics with their new ids.
  Future<List<LocalComic>> register(
    Map<String?, List<LocalComic>> importedComics,
    bool copy, {
    required void Function(Object error) onCopyError,
  }) async {
    LocalManager().requireCatalog();
    if (copy) {
      importedComics = await _copyComicsToLocalDir(importedComics, onCopyError);
    }
    final added = <LocalComic>[];
    for (var folder in importedComics.keys) {
      for (var comic in importedComics[folder]!) {
        var id = LocalManager().findValidId(ComicType.local);
        LocalManager().add(comic, id);
        added.add(LocalManager().find(id, comic.comicType)!);
        if (folder != null) {
          LocalFavoritesManager().addComic(
            folder,
            FavoriteItem(
              id: id,
              name: comic.title,
              coverPath: comic.cover,
              author: comic.subtitle,
              type: comic.comicType,
              tags: comic.tags,
              favoriteTime: comic.createdAt,
            ),
          );
        }
      }
    }
    return added;
  }

  /// [problem] says why something was not imported. It is shown in the same
  /// message as the count, so that neither covers the other.
  Future<bool> registerComics(
    Map<String?, List<LocalComic>> importedComics,
    bool copy, {
    String? problem,
  }) async {
    try {
      final added = await register(
        importedComics,
        copy,
        onCopyError: (_) =>
            App.rootContext.showMessage(message: "Failed to copy comics".tl),
      );
      final importedCount = added.length;
      final nothing = importedCount == 0 && problem != null;
      App.rootContext.showMessage(
        message: [
          if (!nothing) "Imported @a comics".tlParams({'a': importedCount}),
          ?problem,
        ].join('\n'),
      );
      if (nothing) return false;
    } on LibraryUnavailableException catch (e) {
      App.rootContext.showMessage(message: e.toString());
      return false;
    } catch (e, s) {
      App.rootContext.showMessage(message: "Failed to register comics".tl);
      Log.error("Import Comic", e.toString(), s);
      return false;
    }
    return true;
  }
}
