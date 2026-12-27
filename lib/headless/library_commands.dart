import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/cache_manager.dart';
import 'package:venera_netmatic/foundation/consts.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/network/download.dart';
import 'package:venera_netmatic/utils/cbz.dart';
import 'package:venera_netmatic/utils/comic_files.dart';
import 'package:venera_netmatic/utils/epub.dart';
import 'package:venera_netmatic/utils/import_comic.dart';
import 'package:venera_netmatic/utils/io.dart'
    show FileExtension, FileSystemEntityExt, sanitizeFileName;
import 'package:venera_netmatic/utils/pdf.dart';
import 'package:venera_netmatic/utils/tags_translation.dart';
import 'cli.dart';
import 'commands.dart';
import 'manage_commands.dart';

/// Commands that manage what is already on this device: the local library,
/// queued downloads, reading history and image favorites.
extension HeadlessLibraryCommands on HeadlessCommands {
  static const commands = {
    'history clear',
    'library size',
    'library delete',
    'library import',
    'library restore',
    'library export',
    'image-favorites list',
    'image-favorites add',
    'image-favorites remove',
    'downloads pause',
    'downloads unpause',
    'downloads move',
  };

  Future<CliResult> manageLibrary() async {
    switch (request.command) {
      case 'history clear':
        return historyClear();
      case 'library size':
        return librarySize();
      case 'library delete':
        return libraryDelete();
      case 'library import':
        return libraryImport();
      case 'library restore':
        return libraryRestore();
      case 'library export':
        return libraryExport();
      case 'image-favorites list':
        return imageFavoritesList();
      case 'image-favorites add':
        return imageFavoritesAdd();
      case 'image-favorites remove':
        return imageFavoritesRemove();
      case 'downloads pause':
      case 'downloads unpause':
        return pauseDownload(pause: request.command == 'downloads pause');
      case 'downloads move':
        return moveDownload();
      default:
        throw const CliException(
          'invalid_arguments',
          'Unknown command.',
          exitCode: 2,
        );
    }
  }

  LocalComic localComic(String sourceKey, String comicId) {
    final comic = local
        .getComics(LocalSortType.timeDesc)
        .where((c) => c.sourceKey == sourceKey && c.id == comicId)
        .firstOrNull;
    if (comic == null) {
      throw const CliException(
        'not_found',
        'Comic not found in the local library. See "library list".',
      );
    }
    return comic;
  }

  void requireYes(String consequence) {
    if (request.options.containsKey('yes')) return;
    throw CliException(
      'confirmation_required',
      '$consequence Rerun with --yes.',
      exitCode: 2,
    );
  }

  // -- disk usage ------------------------------------------------------------

  Future<int> directoryBytes(Directory directory) async {
    var total = 0;
    try {
      if (!await directory.exists()) return 0;
      await for (final entry in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        control.check();
        if (entry is File) total += await entry.length();
      }
    } on FileSystemException {
      // A folder that vanished or cannot be read counts as far as it was read.
    }
    return total;
  }

  Future<CliResult> librarySize() async {
    if (args.isNotEmpty) return comicSize(localComic(args[0], args[1]));
    final comics = local.getComics(LocalSortType.timeDesc);
    final sizes = <String, int>{};
    final items = <Map<String, dynamic>>[];
    for (var i = 0; i < comics.length; i++) {
      control.check();
      final comic = comics[i];
      final directory = p.normalize(comic.baseDir);
      final bytes = sizes[directory] ??= await directoryBytes(
        Directory(directory),
      );
      items.add({
        'id': comic.id,
        'sourceKey': comic.sourceKey,
        'title': comic.title,
        'tags': comic.tags,
        'bytes': bytes,
      });
      if (i % 20 == 19) report({'current': i + 1, 'total': comics.length});
    }
    items.sort((a, b) => (b['bytes'] as int).compareTo(a['bytes'] as int));
    // A folder inside another comic's folder is already part of its size.
    var total = 0;
    String? counted;
    for (final directory in sizes.keys.toList()..sort()) {
      if (counted != null && p.isWithin(counted, directory)) continue;
      counted = directory;
      total += sizes[directory]!;
    }
    final result = page(items);
    for (final item in result['items'] as List<Map<String, dynamic>>) {
      item.remove('tags');
    }
    return CliResult({
      'libraryPath': local.path,
      'comics': comics.length,
      'libraryBytes': total,
      'cacheBytes': await directoryBytes(Directory(CacheManager.cachePath)),
      ...result,
    });
  }

  Future<CliResult> comicSize(LocalComic comic) async {
    final chapters = <Map<String, dynamic>>[];
    for (final id in comic.downloadedChaptersInOrder) {
      control.check();
      chapters.add({
        'id': id,
        'title': comic.chapters?[id] ?? id,
        'bytes': await directoryBytes(
          LocalManager.chapterDirectory(comic.baseDir, id),
        ),
      });
    }
    return CliResult({
      'id': comic.id,
      'sourceKey': comic.sourceKey,
      'title': comic.title,
      'directory': comic.baseDir,
      'bytes': await directoryBytes(Directory(comic.baseDir)),
      if (comic.hasChapters) 'chapters': chapters,
    });
  }

  // -- delete ----------------------------------------------------------------

  Future<CliResult> libraryDelete() async {
    final comic = localComic(args[0], args[1]);
    final chapters = request.strings('chapters');
    final keepFiles = request.options.containsKey('keep-files');
    final keepRecords = request.options.containsKey('keep-records');
    if (chapters != null) {
      if (chapters.isEmpty ||
          chapters.any((c) => !comic.downloadedChapters.contains(c))) {
        throw const CliException(
          'invalid_arguments',
          'Specify downloaded chapter IDs in a non-empty array. '
              'See "library size <sourceKey> <comicId>".',
          exitCode: 2,
        );
      }
      if (keepFiles || keepRecords) {
        throw const CliException(
          'invalid_arguments',
          '--keep-files and --keep-records apply to whole comics only.',
          exitCode: 2,
        );
      }
    }
    requireYes(
      chapters != null
          ? 'This deletes the files of ${chapters.length} chapter(s) of '
                '"${comic.title}".'
          : keepFiles
          ? 'This removes "${comic.title}" from the library.'
          : 'This deletes "${comic.title}" and the folder ${comic.baseDir}.',
    );
    if (local.isDownloading(comic.id, comic.comicType)) {
      throw const CliException(
        'download_queued',
        'This comic is in the download queue. Remove it first with '
            '"downloads remove".',
      );
    }
    local.requireCatalog();
    final directory = comic.baseDir;
    if (chapters != null) {
      await local.deleteComicChapters(comic, chapters);
    } else if (!await local.batchDeleteComics(
      [comic],
      !keepFiles,
      !keepRecords,
    )) {
      throw const CliException(
        'persistence_failed',
        'Could not update the local library. Nothing was deleted.',
      );
    }
    return CliResult({
      'sourceKey': args[0],
      'comicId': args[1],
      'removed': local.find(comic.id, comic.comicType) == null,
      'deletedChapters': ?chapters,
      'directory': directory,
      // A folder shared with another comic is kept.
      'directoryExists': Directory(directory).existsSync(),
    });
  }

  // -- import ----------------------------------------------------------------

  static const _archiveExtensions = ['cbz', 'zip', '7z', 'cb7'];

  bool _isArchive(File file) =>
      !file.name.startsWith('.') &&
      _archiveExtensions.contains(file.extension.toLowerCase());

  Map<String, dynamic> _importedComic(LocalComic comic) => {
    'sourceKey': comic.sourceKey,
    'id': comic.id,
    'title': comic.title,
    'chapters': comic.downloadedChapters.length,
    'directory': comic.baseDir,
  };

  Future<CliResult> libraryImport() async {
    final path = p.normalize(File(args[0]).absolute.path);
    final entity = await FileSystemEntity.type(path);
    if (entity == FileSystemEntityType.notFound) {
      throw CliException('not_found', 'No file or folder at $path.');
    }
    final folder = request.options['folder'];
    if (folder != null && !LocalFavoritesManager().existsFolder(folder)) {
      throw const CliException('not_found', 'Favorites folder not found.');
    }
    final database = request.options['ehviewer-db'];
    if (database != null) {
      if (request.options.containsKey('type') || folder != null) {
        throw const CliException(
          'invalid_arguments',
          '--ehviewer-db chooses the folders itself; drop --type and --folder.',
          exitCode: 2,
        );
      }
      if (entity != FileSystemEntityType.directory ||
          !await File(database).exists()) {
        throw const CliException(
          'invalid_arguments',
          'Give the EhViewer download folder and its exported database file.',
          exitCode: 2,
        );
      }
    }
    local.requireCatalog();
    final copy = !request.options.containsKey('no-copy');
    final importer = ImportComic(copyToLocal: copy);
    final imported = <Map<String, dynamic>>[];
    final failed = <Map<String, dynamic>>[];

    void onFailed(String path, Object error) =>
        failed.add({'path': path, 'message': error.toString()});

    Future<void> register(
      Map<String?, List<LocalComic>> comics,
      bool copy,
    ) async {
      final added = await importer.register(comics, copy, onFailed: onFailed);
      imported.addAll(added.map(_importedComic));
    }

    if (database != null) {
      await register(
        await importer.readEhViewer(
          File(database),
          Directory(path),
          onFailed: onFailed,
          isCancelled: () => control.cancelled || control.timedOut,
        ),
        copy,
      );
    } else {
      final type = await _importType(path, entity);
      if (type == 'archive' || type == 'archives') {
        final List<File> files;
        if (type == 'archive') {
          files = [File(path)];
        } else {
          files = [
            await for (final e in Directory(path).list())
              if (e is File && _isArchive(e)) e,
          ]..sort((a, b) => compareNatural(a.name, b.name));
        }
        for (var i = 0; i < files.length; i++) {
          control.check();
          report({'current': i + 1, 'total': files.length});
          try {
            // The library keeps its own copy of the pages.
            await register({
              folder: [await CBZ.import(files[i])],
            }, false);
          } catch (e) {
            onFailed(files[i].path, e);
          }
        }
      } else {
        final found = await importer.scanDirectory(
          Directory(path),
          single: type == 'folder',
          onFailed: onFailed,
          isCancelled: () => control.cancelled || control.timedOut,
        );
        control.check();
        await register({folder: found}, copy);
      }
    }
    control.check();
    final data = {'imported': imported, 'failed': failed};
    if (failed.isNotEmpty) return _importFailed(data);
    if (imported.isEmpty) {
      return CliResult(
        data,
        status: 'skipped',
        message:
            'Nothing new to import: no comic was found, or comics with these '
            'names are already in the library.',
      );
    }
    return CliResult(data, message: 'Imported ${imported.length} comic(s).');
  }

  CliResult _importFailed(Map<String, List<Map<String, dynamic>>> data) =>
      CliResult(
        data,
        status: 'error',
        code: data['imported']!.isEmpty ? 'import_failed' : 'partial_failure',
        message: data['failed']!.first['message'] as String,
        exitCode: 1,
      );

  /// `--type`, or what the path can only be. A folder of folders may be one
  /// comic with chapters or many comics, so it is never guessed.
  Future<String> _importType(String path, FileSystemEntityType entity) async {
    final chosen = request.options['type'] ?? 'auto';
    final isFile = entity == FileSystemEntityType.file;
    if (chosen != 'auto') {
      if ((chosen == 'archive') != isFile) {
        throw CliException(
          'invalid_arguments',
          '--type $chosen needs ${chosen == 'archive' ? 'a file' : 'a folder'}.',
          exitCode: 2,
        );
      }
      if (chosen == 'archive' && !_isArchive(File(path))) {
        throw const CliException(
          'unsupported_format',
          'Only CBZ, ZIP, 7Z and CB7 files can be imported.',
        );
      }
      return chosen;
    }
    if (isFile) {
      if (_isArchive(File(path))) return 'archive';
      throw const CliException(
        'unsupported_format',
        'Only CBZ, ZIP, 7Z and CB7 files can be imported.',
      );
    }
    var archives = false;
    await for (final entry in Directory(path).list()) {
      if (entry is! File) continue;
      if (isComicImageFileName(entry.name)) return 'folder';
      if (_isArchive(entry)) archives = true;
    }
    if (archives) return 'archives';
    throw const CliException(
      'invalid_arguments',
      'Pass --type folder (one comic whose subfolders are chapters) or '
          '--type folders (each subfolder is a comic).',
      exitCode: 2,
    );
  }

  Future<CliResult> libraryRestore() async {
    local.requireCatalog();
    final importer = const ImportComic(copyToLocal: false);
    final found = <LocalComic>[];
    final failed = <Map<String, dynamic>>[];
    void onFailed(String path, Object error) =>
        failed.add({'path': path, 'message': error.toString()});
    await importer.scanUnregistered(
      found,
      onFailed: onFailed,
      isCancelled: () => control.cancelled || control.timedOut,
    );
    control.check();
    final added = await importer.register(
      {null: found},
      false,
      onFailed: onFailed,
      restore: true,
    );
    final data = {
      'imported': added.map(_importedComic).toList(),
      'failed': failed,
    };
    if (failed.isNotEmpty) return _importFailed(data);
    return CliResult(
      data,
      message: 'Added ${added.length} comic(s) found in ${local.path}.',
    );
  }

  // -- export ----------------------------------------------------------------

  Future<CliResult> libraryExport() async {
    final comic = localComic(args[0], args[1]);
    final format = request.options['format'] ?? 'cbz';
    var name = sanitizeFileName(comic.title, maxLength: 100);
    if (name.isEmpty) name = 'comic';
    final chosen = request.options['output'];
    var output = chosen ?? p.join(App.dataPath, 'exports');
    final intoFolder = chosen == null || await Directory(output).exists();
    output = p.normalize(
      File(intoFolder ? p.join(output, '$name.$format') : output).absolute.path,
    );
    final replace = request.options.containsKey('replace');
    // API clients cannot name the file, so comics with the same title must
    // not collide in the default folder.
    if (chosen == null && !replace) {
      final folder = p.dirname(output);
      for (var n = 2; await File(output).exists(); n++) {
        output = p.join(folder, '$name ($n).$format');
      }
    }
    // The extension check also keeps a mistyped path from replacing a file of
    // another kind.
    if (!output.toLowerCase().endsWith('.$format')) {
      throw CliException(
        'invalid_arguments',
        '--output must be a folder or a file ending in .$format.',
        exitCode: 2,
      );
    }
    if (!replace && await File(output).exists()) {
      throw CliException(
        'already_exists',
        '$output exists. Choose another --output or add --replace.',
      );
    }
    await Directory(p.dirname(output)).create(recursive: true);
    control.check();
    report({'state': 'exporting', 'path': output});
    final partial = File('$output.part');
    try {
      switch (format) {
        case 'cbz':
          await CBZ.export(comic, partial.path);
        case 'pdf':
          await createPdfFromComicIsolate(comic, partial.path);
        case 'epub':
          await createEpubWithLocalComic(comic, partial.path);
      }
      control.check();
      await partial.rename(output);
    } finally {
      if (await partial.exists()) await partial.delete();
    }
    return CliResult({
      'path': output,
      'format': format,
      'bytes': await File(output).length(),
    });
  }

  // -- reading history -------------------------------------------------------

  CliResult historyClear() {
    final unfavorited = request.options.containsKey('unfavorited');
    requireYes(
      unfavorited
          ? 'This deletes the reading history of comics not in a favorites '
                'folder.'
          : 'This deletes all reading history.',
    );
    final manager = HistoryManager();
    final before = manager.length;
    if (unfavorited) {
      manager.clearUnfavoritedHistory();
    } else {
      manager.clearHistory();
    }
    return CliResult({
      'removed': before - manager.length,
      'remaining': manager.length,
    });
  }

  // -- image favorites -------------------------------------------------------

  Map<String, dynamic> _imageFavoriteJson(ImageFavoritesComic comic) => {
    'id': comic.id,
    'sourceKey': comic.sourceKey,
    'title': comic.title,
    'author': comic.author,
    'tags': comic.tags,
    'images': [
      for (final image in comic.images)
        {
          'chapter': image.ep,
          'chapterId': image.eid,
          'chapterTitle': image.epName,
          'page': image.page,
          'imageKey': image.imageKey,
          // Added together with the first favorite of a chapter.
          'cover': image.isAutoFavorite == true,
        },
    ],
  };

  CliResult imageFavoritesList() {
    final comics = ImageFavoriteManager().getAll()
      ..sort((a, b) => b.time.compareTo(a.time));
    return CliResult(page(comics.map(_imageFavoriteJson)));
  }

  Future<CliResult> imageFavoritesAdd() async {
    final sourceKey = args[0];
    final comicId = args[1];
    final number = int.tryParse(args[2]);
    if (number == null || number < 1) {
      throw const CliException(
        'invalid_arguments',
        'The page must be a number from 1.',
        exitCode: 2,
      );
    }
    final s = await source(sourceKey);
    if (s.loadComicPages == null) {
      throw const CliException(
        'unsupported',
        'This source cannot load comic pages.',
      );
    }
    final comic = await details(sourceKey, comicId);
    final chapters = comic.chapters;
    final (chapterId, eid) = chapterOf(chapters);
    final chapter = chapterId == null
        ? 1
        : chapters!.ids.toList().indexOf(chapterId) + 1;
    final pages = checked(
      await sourceRead(s.key, () => s.loadComicPages!(comicId, chapterId)),
      s.key,
    );
    if (number > pages.length) {
      throw CliException(
        'invalid_arguments',
        'This chapter has ${pages.length} page(s).',
        exitCode: 2,
      );
    }
    final manager = ImageFavoriteManager();
    final favorite =
        manager.find(comicId, s.key) ??
        ImageFavoritesComic(
          comicId,
          [],
          comic.title,
          s.key,
          comic.plainTags,
          comic.plainTags.map((e) => e.translateTagsToCN).toList(),
          DateTime.now(),
          comic.findAuthor() ?? '',
          {},
          comic.subTitle ?? '',
          pages.length,
        );
    final title = chapters?.titles.elementAtOrNull(chapter - 1) ?? 'E$chapter';
    final image = ImageFavorite(
      number,
      pages[number - 1],
      null,
      eid,
      comicId,
      chapter,
      s.key,
      title,
    );
    final existing = favorite.imageFavoritesEp
        .where((e) => e.ep == chapter)
        .firstOrNull;
    if (existing == null) {
      favorite.imageFavoritesEp.add(
        ImageFavoritesEp(
          eid,
          chapter,
          [
            // The app shows the first page as the cover of the chapter.
            if (number != firstPage)
              image.copyWith(
                page: firstPage,
                isAutoFavorite: true,
                imageKey: pages.first,
              ),
            image,
          ],
          title,
          pages.length,
        ),
      );
    } else {
      // An empty ID was imported from another app.
      if (existing.eid != eid && existing.eid != '') {
        throw const CliException(
          'chapter_changed',
          'The chapter order of this comic has changed since the last '
              'favorite; it cannot be added.',
        );
      }
      existing.eid = eid;
      final same = existing.imageFavorites
          .where((e) => e.page == number)
          .firstOrNull;
      if (same != null) {
        if (same.isAutoFavorite != true) {
          return CliResult(
            _imageFavoriteJson(favorite),
            status: 'skipped',
            message: 'This image is already a favorite.',
          );
        }
        existing.imageFavorites.remove(same);
      }
      existing.imageFavorites.add(image);
    }
    control.check();
    manager.addOrUpdateOrDelete(favorite);
    return CliResult(_imageFavoriteJson(manager.find(comicId, s.key)!));
  }

  CliResult imageFavoritesRemove() {
    final manager = ImageFavoriteManager();
    final comic = manager.find(args[1], args[0]);
    final chapter = request.options['chapter'];
    final number = request.options.containsKey('page')
        ? request.integer('page', 1, min: 1)
        : null;
    final matches = comic?.images
        .where(
          (e) =>
              (chapter == null || e.eid == chapter) &&
              (number == null || e.page == number),
        )
        .toList();
    if (matches == null || matches.isEmpty) {
      throw const CliException(
        'not_found',
        'No matching image favorite. See "image-favorites list".',
      );
    }
    if (number == null) {
      requireYes('This removes ${matches.length} image favorite(s).');
    } else if (chapter == null && matches.length > 1) {
      throw const CliException(
        'invalid_arguments',
        'Several chapters have this page; add --chapter.',
        exitCode: 2,
      );
    }
    manager.deleteImageFavorite(matches);
    return CliResult({
      'removed': matches.length,
      'remaining': manager.find(args[1], args[0])?.images.length ?? 0,
    });
  }

  // -- download queue --------------------------------------------------------

  DownloadTask queuedTask(String sourceKey, String comicId) {
    final task = local.downloadingTasks
        .where((t) => t.comicType.sourceKey == sourceKey && t.id == comicId)
        .firstOrNull;
    if (task == null) {
      throw const CliException(
        'not_found',
        'Download not found. See "downloads list".',
      );
    }
    return task;
  }

  Future<CliResult> pauseDownload({required bool pause}) async {
    final task = queuedTask(args[0], args[1]);
    if (task.held == pause) {
      return CliResult(
        {'task': queueItem(task)},
        status: 'skipped',
        message: pause ? 'Already paused.' : 'This download is not paused.',
      );
    }
    // Stopped here, not when the running queue next looks: by then a nearly
    // finished comic would be complete. The queue goes on with the next one.
    task.held = pause;
    if (pause && !task.isPaused) task.pause();
    await local.saveCurrentDownloadingTasks();
    await local.flushDownloadingTasks();
    // A new start gets all its attempts again.
    if (!pause) await downloadSession?.forget(args[0], args[1]);
    return CliResult(
      {'task': queueItem(task)},
      message: pause
          ? 'Paused. Other downloads go on.'
          : 'Unpaused. It downloads when the queue reaches it.',
    );
  }

  Future<CliResult> moveDownload() async {
    final task = queuedTask(args[0], args[1]);
    final tasks = local.downloadingTasks;
    final from = tasks.indexOf(task);
    final position = int.tryParse(args[2]);
    final to = switch (args[2]) {
      'top' => 0,
      'bottom' => tasks.length - 1,
      'up' => from - 1,
      'down' => from + 1,
      _ when position != null && position >= 1 => position - 1,
      _ => throw const CliException(
        'invalid_arguments',
        'The position must be top, bottom, up, down or a number from 1.',
        exitCode: 2,
      ),
    };
    await local.moveTask(task, to.clamp(0, tasks.length - 1));
    await local.flushDownloadingTasks();
    return CliResult({
      'task': queueItem(task),
      'queue': [
        for (final t in local.downloadingTasks.take(50))
          {'sourceKey': t.comicType.sourceKey, 'comicId': t.id},
      ],
    });
  }
}
