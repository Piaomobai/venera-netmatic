import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/bundled.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/notify/webhook_notifier.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/network/images.dart';
import 'package:venera_netmatic/pages/comic_source_page.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'cli.dart';
import 'commands.dart';
import 'credentials.dart';
import 'package:venera_netmatic/utils/file_type.dart';

/// 收藏、漫画源安装、探索页、章节图片和追更总览等管理命令。
///
/// 与 GUI 使用同一套数据与函数：收藏写入同一个收藏数据库，漫画源安装复用
/// [ComicSourcePage] 的安装逻辑，图片读取复用阅读器的 [ImageDownloader]
/// （含源脚本的请求头与图片解扰），已下载的章节直接读取本地文件。
extension HeadlessManageCommands on HeadlessCommands {
  static const commands = {
    'sources available',
    'sources install',
    'sources update',
    'sources remove',
    'explore list',
    'explore get',
    'comic pages',
    'comic image',
    'favorites add',
    'favorites remove',
    'favorites move',
    'favorites find',
    'favorites create-folder',
    'favorites delete-folder',
    'favorites rename-folder',
    'history remove',
    'updates status',
    'updates mark-read',
    'notify get',
    'notify set',
    'notify test',
    'notify clear',
  };

  Future<CliResult> manage() async {
    switch (request.command) {
      case 'sources available':
        return sourcesAvailable();
      case 'sources install':
        return sourcesInstall();
      case 'sources update':
        return sourcesUpdate();
      case 'sources remove':
        return sourcesRemove();
      case 'explore list':
        return exploreList();
      case 'explore get':
        return exploreGet();
      case 'comic pages':
        return comicPages();
      case 'comic image':
        return comicImage();
      case 'favorites add':
        return favoritesAdd();
      case 'favorites remove':
        return favoritesRemove();
      case 'favorites move':
        return favoritesMove();
      case 'favorites find':
        return favoritesFind();
      case 'favorites create-folder':
        return favoritesCreateFolder();
      case 'favorites delete-folder':
        return favoritesDeleteFolder();
      case 'favorites rename-folder':
        return favoritesRenameFolder();
      case 'history remove':
        return historyRemove();
      case 'updates status':
        return updatesStatus();
      case 'updates mark-read':
        return updatesMarkRead();
      case 'notify get':
        return CliResult(WebhookNotifier.describe());
      case 'notify set':
        return notifySet();
      case 'notify test':
        return notifyTest();
      case 'notify clear':
        appdata.settings[WebhookNotifier.settingsKey] = null;
        await appdata.saveData(false);
        return CliResult(
          WebhookNotifier.describe(),
          message: 'Webhook removed.',
        );
    }
    throw const CliException(
      'invalid_arguments',
      'Unknown command.',
      exitCode: 2,
    );
  }

  // --- 漫画源 -------------------------------------------------------------

  Future<List<Map<String, dynamic>>> sourceList() async {
    try {
      return await network(ComicSourcePage.fetchSourceList());
    } on CliException {
      rethrow;
    } on TimeoutException {
      rethrow;
    } catch (e) {
      throw CliException(
        'network_error',
        'Could not read the comic source list: $e',
      );
    }
  }

  static bool newerVersion(String? available, String installed) {
    if (available == null) return false;
    try {
      return compareSemVer(available, installed);
    } catch (_) {
      return false;
    }
  }

  Future<CliResult> sourcesAvailable() async {
    final builtin = request.options.containsKey('builtin');
    final list = builtin ? await BundledSources.list() : await sourceList();
    // Newer copies in the app, for sources that were installed from it.
    final shippedUpdates = await ComicSourcePage.bundledUpdates();
    control.check();
    final updates = <String, String>{...shippedUpdates};
    final items = <Map<String, dynamic>>[];
    for (final entry in list) {
      final key = entry['key'] as String;
      final version = entry['version']?.toString();
      final installed = ComicSource.find(key);
      final shipped = shippedUpdates[key];
      final listed =
          !builtin &&
          installed != null &&
          newerVersion(version, installed.version);
      final update = listed || shipped != null;
      if (listed && (shipped == null || newerVersion(version, shipped))) {
        updates[key] = version!;
      }
      items.add({
        'key': key,
        'name': entry['name']?.toString() ?? key,
        'version': version,
        if (entry['description'] != null)
          'description': entry['description'].toString(),
        'installed': installed != null,
        if (installed != null) 'installedVersion': installed.version,
        'updateAvailable': update,
        // False: the app only links to the author's file and downloads it.
        if (builtin) 'shipped': BundledSources.isShipped(entry),
      });
    }
    // Also clears updates that were installed or withdrawn since. The app's
    // own list only knows about its own copies, so it leaves them alone.
    if (!builtin) ComicSourceManager().updateAvailableUpdates(updates);
    return CliResult({
      'listUrl': builtin ? null : appdata.settings['comicSourceListUrl'],
      if (builtin) 'builtin': true,
      'installedCount': items.where((e) => e['installed'] == true).length,
      'updateCount': updates.length,
      ...page(items),
    });
  }

  CliException sourceFailure(Object error) {
    if (error is CliException) return error;
    if (error is ComicSourceParseException) {
      return CliException('invalid_source', error.toString());
    }
    final message = error.toString();
    if (message.contains('already exists')) {
      return CliException('already_installed', message);
    }
    return CliException('source_install_failed', message);
  }

  Future<CliResult> sourcesInstall() async {
    final url = request.options['url'];
    final builtin = request.options.containsKey('builtin');
    if (builtin && url != null) {
      throw const CliException(
        'invalid_arguments',
        '--builtin takes a source key, not --url.',
        exitCode: 2,
      );
    }
    if ((url == null) == args.isEmpty) {
      throw const CliException(
        'invalid_arguments',
        'Give a source key from sources available, or --url (local CLI only).',
        exitCode: 2,
      );
    }
    String scriptUrl = '';
    // Set for a script taken from the app itself.
    Map<String, dynamic>? shipped;
    if (url != null) {
      final uri = Uri.tryParse(url);
      if (uri == null ||
          !['http', 'https'].contains(uri.scheme) ||
          uri.host.isEmpty) {
        throw const CliException(
          'invalid_arguments',
          '--url must be an http(s) address of a source script.',
          exitCode: 2,
        );
      }
      scriptUrl = url;
    } else {
      final key = args[0];
      final installed = ComicSource.find(key);
      if (installed != null) {
        return CliResult(
          {
            'sourceKey': key,
            'name': installed.name,
            'version': installed.version,
          },
          status: 'skipped',
          message: 'Already installed. Use sources update to update it.',
        );
      }
      final entry = builtin
          ? await BundledSources.find(key)
          : (await sourceList()).where((e) => e['key'] == key).firstOrNull;
      if (entry == null) {
        throw CliException(
          'not_found',
          builtin
              ? 'Source $key is not built in. Run sources available --builtin.'
              : 'Source $key is not in the comic source list. Run sources '
                    'available, or sources available --builtin.',
        );
      }
      if (builtin && BundledSources.isShipped(entry)) shipped = entry;
      final resolved = builtin
          ? entry['url'] as String? ?? ''
          : ComicSourcePage.resolveSourceUrl(
              appdata.settings['comicSourceListUrl'] as String,
              entry,
            );
      if (resolved == null) {
        throw CliException(
          'invalid_source',
          'The source list has no download address for $key.',
        );
      }
      scriptUrl = resolved;
    }
    control.check();
    ComicSource installed;
    try {
      installed = await network(
        shipped != null
            ? ComicSourcePage.installBundled(shipped)
            : ComicSourcePage.installFromUrl(scriptUrl),
      );
    } on TimeoutException {
      rethrow;
    } catch (e) {
      throw sourceFailure(e);
    }
    await appdata.saveData(false);
    if (args.isNotEmpty && installed.key != args[0]) {
      return CliResult({
        'sourceKey': installed.key,
        'name': installed.name,
        'version': installed.version,
      }, message: 'Installed; the script uses key ${installed.key}.');
    }
    return CliResult({
      'sourceKey': installed.key,
      'name': installed.name,
      'version': installed.version,
    }, message: 'Source installed.');
  }

  /// An installed script. Remote libraries are listed as sources too, but have
  /// no script and are managed with the `libraries` commands.
  ComicSource installedScript(String key) {
    final s = ComicSource.find(key);
    if (s == null) {
      throw const CliException('not_found', 'Comic source not found.');
    }
    if (s.isBuiltin) {
      throw const CliException(
        'unsupported',
        'This source is a remote library. Use the libraries commands.',
      );
    }
    return s;
  }

  Future<CliResult> sourcesUpdate() async {
    final s = installedScript(args[0]);
    final before = s.version;
    try {
      await network(ComicSourcePage.update(s, false));
    } on TimeoutException {
      rethrow;
    } catch (e) {
      throw sourceFailure(e);
    }
    final after = ComicSource.find(args[0]);
    return CliResult({
      'sourceKey': args[0],
      'previousVersion': before,
      'version': after?.version,
    }, message: 'Source updated.');
  }

  Future<CliResult> sourcesRemove() async {
    final s = installedScript(args[0]);
    await ComicSourcePage.uninstall(s);
    await appdata.saveData(false);
    return CliResult({
      'sourceKey': s.key,
      'name': s.name,
    }, message: 'Source removed. Favorites, history and downloads are kept.');
  }

  // --- 探索页 -------------------------------------------------------------

  Future<CliResult> exploreList() async {
    final s = await source(args[0]);
    return CliResult({
      'sourceKey': s.key,
      'pages': [
        for (final p in s.explorePages)
          {
            'title': p.title,
            'type': p.type.name,
            'pagination': p.loadMultiPart != null
                ? 'none'
                : p.loadPage != null
                ? 'page'
                : p.loadNext != null
                ? 'cursor'
                : 'page',
          },
      ],
    });
  }

  Map<String, dynamic> explorePart(ExplorePagePart part) => {
    'title': part.title,
    'items': part.comics.map(listComicJson).toList(),
    if (part.viewMore != null) 'viewMore': jumpTarget(part.viewMore!),
  };

  Future<CliResult> exploreGet() async {
    final s = await source(args[0]);
    final data = s.explorePages.where((p) => p.title == args[1]).firstOrNull;
    if (data == null) {
      throw const CliException(
        'not_found',
        'Explore page not found. Run explore list first.',
      );
    }
    final base = {'sourceKey': s.key, 'title': data.title};
    if (data.loadMultiPart != null) {
      if (request.options.containsKey('page') ||
          request.options.containsKey('cursor')) {
        throw const CliException(
          'invalid_arguments',
          'This explore page has a single page.',
          exitCode: 2,
        );
      }
      final parts = checked(
        await sourceRead(s.key, () => data.loadMultiPart!()),
        s.key,
      );
      return CliResult({
        ...base,
        'pagination': 'none',
        'parts': parts.map(explorePart).toList(),
      });
    }
    if (data.loadPage != null || data.loadNext != null) {
      final useCursor =
          request.options.containsKey('cursor') || data.loadPage == null;
      if (useCursor && data.loadNext == null) {
        throw const CliException(
          'invalid_arguments',
          'This explore page uses --page.',
          exitCode: 2,
        );
      }
      if (useCursor && request.options.containsKey('page')) {
        throw const CliException(
          'invalid_arguments',
          'This explore page uses --cursor.',
          exitCode: 2,
        );
      }
      final number = request.integer('page', 1, min: 1);
      final result = await sourceRead(
        s.key,
        () => useCursor
            ? data.loadNext!(request.options['cursor'])
            : data.loadPage!(number),
      );
      return CliResult({
        ...base,
        'items': checked(result, s.key).map(listComicJson).toList(),
        'pagination': useCursor ? 'cursor' : 'page',
        if (useCursor) 'nextCursor': result.subData,
        if (!useCursor) ...{'page': number, 'maxPage': result.subData},
      });
    }
    if (data.loadMixed != null) {
      if (request.options.containsKey('cursor')) {
        throw const CliException(
          'invalid_arguments',
          'This explore page uses --page.',
          exitCode: 2,
        );
      }
      final number = request.integer('page', 1, min: 1);
      final result = await sourceRead(s.key, () => data.loadMixed!(number));
      final parts = <Map<String, dynamic>>[];
      for (final element in checked(result, s.key)) {
        if (element is ExplorePagePart) {
          parts.add(explorePart(element));
        } else if (element is List<Comic>) {
          parts.add({
            'title': null,
            'items': element.map(listComicJson).toList(),
          });
        } else {
          throw const CliException(
            'source_error',
            'The source returned invalid explore data.',
          );
        }
      }
      return CliResult({
        ...base,
        'pagination': 'page',
        'page': number,
        'maxPage': result.subData,
        'parts': parts,
      });
    }
    throw const CliException('unsupported', 'This explore page has no loader.');
  }

  // --- 章节图片 -----------------------------------------------------------

  /// 解析要读取的章节：未指定时使用第一章；无章节的漫画使用 null。
  (String?, String) chapterOf(ComicChapters? chapters) {
    final requested = request.options['chapter'];
    if (chapters == null || chapters.length == 0) {
      if (requested != null) {
        throw const CliException(
          'invalid_arguments',
          'This comic has no chapters; omit --chapter.',
          exitCode: 2,
        );
      }
      return (null, '0');
    }
    if (requested == null) {
      final first = chapters.ids.first;
      return (first, first);
    }
    if (!chapters.ids.contains(requested)) {
      throw const CliException(
        'invalid_arguments',
        'Unknown chapter ID. Run comic chapters first.',
        exitCode: 2,
      );
    }
    return (requested, requested);
  }

  /// 本地已下载的章节返回本地图片；否则请求漫画源的图片列表。
  /// 同一章节的列表在进程内缓存 10 分钟，逐页读取时不重复请求漫画源。
  Future<ChapterPageList> pageList() async {
    final sourceKey = args[0];
    final id = args[1];
    final type = ComicType.fromKey(sourceKey);
    final local = LocalManager().find(id, type);
    ComicChapters? chapters;
    ComicSource? s;
    if (sourceKey != 'local') {
      s = ComicSource.find(sourceKey);
      if (s == null && local == null) {
        throw CliException('not_found', 'Comic source not found: $sourceKey');
      }
    }
    if (local == null && sourceKey == 'local') {
      throw const CliException('not_found', 'Local comic not found.');
    }
    final requested = request.options['chapter'];
    final downloaded =
        local != null &&
        (local.chapters == null ||
            local.chapters!.length == 0 ||
            (requested == null
                ? local.downloadedChapters.isNotEmpty
                : local.downloadedChapters.contains(requested)));
    if (downloaded) {
      chapters = local.chapters;
      var (chapter, eid) = chapterOf(chapters);
      if (requested == null &&
          chapters != null &&
          chapters.length > 0 &&
          !local.downloadedChapters.contains(chapter)) {
        chapter = chapters.ids.firstWhere(local.downloadedChapters.contains);
        eid = chapter;
      }
      final images = await LocalManager().getImages(id, type, chapter ?? 1);
      return ChapterPageList(
        sourceKey: sourceKey,
        comicId: id,
        chapter: chapter,
        eid: eid,
        images: images,
        local: true,
      );
    }
    if (s == null) {
      // An imported comic has no source to ask: name the wrong argument.
      if (sourceKey == 'local') chapterOf(local!.chapters);
      throw const CliException(
        'not_found',
        'The chapter is not downloaded and the source is not installed.',
      );
    }
    if (s.loadComicPages == null) {
      throw const CliException(
        'unsupported',
        'This source does not expose comic pages.',
      );
    }
    final comic = await details(s.key, id);
    chapters = comic.chapters;
    final (chapter, eid) = chapterOf(chapters);
    final cacheKey = '${s.key}\u0000$id\u0000$eid';
    final cached = ChapterPageList.cached(cacheKey);
    if (cached != null) return cached;
    final source = s;
    final images = checked(
      await sourceRead(source.key, () => source.loadComicPages!(id, chapter)),
      source.key,
    );
    if (images.isEmpty) {
      throw const CliException(
        'source_error',
        'The source returned no pages for this chapter.',
      );
    }
    final list = ChapterPageList(
      sourceKey: source.key,
      comicId: id,
      chapter: chapter,
      eid: eid,
      images: images,
      local: false,
    );
    ChapterPageList.store(cacheKey, list);
    return list;
  }

  Future<CliResult> comicPages() async {
    final list = await pageList();
    return CliResult({
      'sourceKey': list.sourceKey,
      'comicId': list.comicId,
      'chapter': list.chapter,
      'local': list.local,
      'totalPages': list.images.length,
      'pages': [
        for (var i = 0; i < list.images.length; i++)
          {'page': i + 1, if (!list.local) 'imageKey': list.images[i]},
      ],
    });
  }

  /// 图片超过此大小时自动缩小，保证 base64 结果能通过 worker 的 2 MiB IPC。
  static const maxImageBytes = 1200 * 1024;

  /// Some AI models refuse a picture with a side longer than this.
  static const maxImageSide = 8000;

  Future<CliResult> comicImage() async {
    final list = await pageList();
    final number = request.integer('page', 1, min: 1);
    if (number > list.images.length) {
      throw CliException(
        'invalid_arguments',
        'Page $number is out of range (1-${list.images.length}).',
        exitCode: 2,
      );
    }
    final key = list.images[number - 1];
    Uint8List bytes;
    if (list.local) {
      final path = key.startsWith('file://') ? key.substring(7) : key;
      bytes = await File(path).readAsBytes();
    } else {
      final res = await network(
        SourceRequestThrottle.instance.run<Uint8List>(
          list.sourceKey,
          () => _downloadImage(key, list),
          isCancelled: () => control.cancelled || control.timedOut,
          minInterval: requestInterval,
        ),
      );
      bytes = checked(res, list.sourceKey);
    }
    control.check();
    final maxWidth = request.options.containsKey('max-width')
        ? request.integer('max-width', 1600, min: 64, max: 8192)
        : null;
    var (data, width, height, resized) = await _fitImage(bytes, maxWidth);
    final mimeType = resized ? 'image/png' : detectFileType(data).mime;
    if (!mimeType.startsWith('image/')) {
      throw const CliException(
        'source_error',
        'The page is not a recognizable image.',
      );
    }
    final info = {
      'sourceKey': list.sourceKey,
      'comicId': list.comicId,
      'chapter': list.chapter,
      'page': number,
      'totalPages': list.images.length,
      'local': list.local,
      'mimeType': mimeType,
      'bytes': data.length,
      'originalBytes': bytes.length,
      'width': width,
      'height': height,
      'resized': resized,
    };
    final output = request.options['output'];
    if (output != null) {
      final file = File(output);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data, flush: true);
      return CliResult({...info, 'output': file.absolute.path});
    }
    return CliResult({
      ...info,
      'image': {'mimeType': mimeType, 'base64': base64Encode(data)},
    });
  }

  Future<Res<Uint8List>> _downloadImage(
    String key,
    ChapterPageList list,
  ) async {
    try {
      await for (final p in ImageDownloader.loadComicImageUnwrapped(
        key,
        list.sourceKey,
        list.comicId,
        list.eid,
      )) {
        if (p.imageBytes != null) return Res(p.imageBytes!);
      }
      return const Res(null, errorMessage: 'Empty image response.');
    } catch (e) {
      return Res(null, errorMessage: e.toString());
    }
  }

  /// 读取尺寸；需要时等比缩小并转为 PNG，直到宽高不超过 [maxImageSide]、
  /// 大小不超过 [maxImageBytes]。
  Future<(Uint8List, int?, int?, bool)> _fitImage(
    Uint8List data,
    int? maxWidth,
  ) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(data);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
    } catch (_) {
      buffer?.dispose();
      if (maxWidth != null || data.length > maxImageBytes) {
        throw const CliException(
          'source_error',
          'The page could not be decoded for resizing.',
        );
      }
      return (data, null, null, false);
    }
    try {
      final width = descriptor.width;
      final height = descriptor.height;
      if ((maxWidth == null || width <= maxWidth) &&
          width <= maxImageSide &&
          height <= maxImageSide &&
          data.length <= maxImageBytes) {
        return (data, width, height, false);
      }
      var target = maxWidth == null || maxWidth > width ? width : maxWidth;
      if (maxWidth == null && target > 1600) target = 1600;
      // The widest this picture can be while its height still fits.
      final widest = (width * maxImageSide / height).floor();
      if (target > widest) target = widest < 1 ? 1 : widest;
      // A long strip starts out narrow, so it may need to go below 400 too.
      final narrowest = target ~/ 2 < 400 ? target ~/ 2 : 400;
      while (true) {
        final targetHeight = (height * target / width).round().clamp(
          1,
          maxImageSide,
        );
        final codec = await descriptor.instantiateCodec(
          targetWidth: target,
          targetHeight: targetHeight,
        );
        final frame = await codec.getNextFrame();
        codec.dispose();
        final encoded = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        frame.image.dispose();
        if (encoded == null) {
          throw const CliException(
            'source_error',
            'The page could not be resized.',
          );
        }
        final png = encoded.buffer.asUint8List(
          encoded.offsetInBytes,
          encoded.lengthInBytes,
        );
        if (png.length <= maxImageBytes) {
          return (png, target, targetHeight, true);
        }
        if (target <= narrowest) {
          throw const CliException(
            'image_too_large',
            'The page is too large even after resizing. Use --output in the local CLI.',
          );
        }
        target = (target * 0.75).round();
      }
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  // --- 收藏 ---------------------------------------------------------------

  ComicType typeOf(String sourceKey) => ComicType.fromKey(sourceKey);

  /// 收藏夹名称用于数据库表名，拒绝空名、引号、保留名和过长名称。
  String folderName(String value) {
    final name = value.trim();
    if (name.isEmpty ||
        name.contains('"') ||
        name.length > 100 ||
        LocalFavoritesManager.isReservedFolderName(name)) {
      throw const CliException(
        'invalid_arguments',
        'Folder names must be 1-100 characters without double quotes, and not '
            'a name reserved by the database.',
        exitCode: 2,
      );
    }
    return name;
  }

  /// 表名不区分 ASCII 大小写，`abc` 不能与 `ABC` 并存。
  void checkFolderNameFree(String name) {
    if (LocalFavoritesManager().isFolderNameTaken(name)) {
      throw const CliException(
        'already_exists',
        'A folder whose name differs only in letter case already exists.',
      );
    }
  }

  String existingFolder(String? value, {String option = 'folder'}) {
    if (value == null) {
      throw CliException(
        'invalid_arguments',
        'Provide --$option.',
        exitCode: 2,
      );
    }
    final manager = LocalFavoritesManager();
    if (!manager.existsFolder(value)) {
      throw CliException(
        'not_found',
        'Favorites folder not found: $value. Existing folders: '
            '${manager.folderNames.join(', ')}.',
      );
    }
    return value;
  }

  Future<CliResult> favoritesAdd() async {
    final manager = LocalFavoritesManager();
    final requested =
        request.options['folder'] ??
        (appdata.settings['quickFavorite'] is String
            ? appdata.settings['quickFavorite'] as String
            : null);
    if (requested == null) {
      throw CliException(
        'invalid_arguments',
        'Provide --folder. Existing folders: ${manager.folderNames.join(', ')}.',
        exitCode: 2,
      );
    }
    final folder = folderName(requested);
    final create = request.options.containsKey('create-folder');
    if (!manager.existsFolder(folder) && !create) {
      existingFolder(folder);
    }
    final sourceKey = args[0];
    final id = args[1];
    FavoriteItem item;
    String? updateTime;
    if (sourceKey == 'local') {
      final comic = LocalManager().find(id, ComicType.local);
      if (comic == null) {
        throw const CliException('not_found', 'Local comic not found.');
      }
      item = FavoriteItem(
        id: comic.id,
        name: comic.title,
        coverPath: comic.cover,
        author: comic.subtitle,
        type: ComicType.local,
        tags: comic.tags,
      );
    } else {
      final comic = await details(sourceKey, id);
      final tags = <String>[];
      for (final e in comic.tags.entries) {
        tags.addAll(e.value.map((tag) => '${e.key}:$tag'));
      }
      item = FavoriteItem(
        id: comic.id,
        name: comic.title,
        coverPath: comic.cover,
        author: comic.subTitle ?? comic.uploader ?? '',
        type: comic.comicType,
        tags: tags,
      );
      updateTime = comic.findUpdateTime();
    }
    control.check();
    final created = !manager.existsFolder(folder);
    if (created) {
      checkFolderNameFree(folder);
      manager.createFolder(folder);
    }
    if (appdata.settings['followUpdatesFolder'] == folder) {
      manager.prepareTableForFollowUpdates(folder, false);
    }
    final added = manager.addComic(folder, item, null, updateTime);
    final result = {
      'folder': folder,
      'folderCreated': created,
      'sourceKey': sourceKey,
      'comicId': item.id,
      'title': item.name,
      'folders': manager.find(item.id, item.type),
    };
    if (!added) {
      return CliResult(
        result,
        status: 'skipped',
        message: 'The comic is already in this folder.',
      );
    }
    return CliResult(result, message: 'Added to favorites.');
  }

  Future<CliResult> favoritesRemove() async {
    final manager = LocalFavoritesManager();
    final type = typeOf(args[0]);
    final folder = request.options['folder'];
    final containing = manager.find(args[1], type);
    final targets = folder == null
        ? containing
        : [if (containing.contains(existingFolder(folder))) folder];
    if (targets.isEmpty) {
      throw const CliException(
        'not_found',
        'The comic is not in the given favorites.',
      );
    }
    for (final f in targets) {
      manager.deleteComicWithId(f, args[1], type);
    }
    return CliResult({
      'sourceKey': args[0],
      'comicId': args[1],
      'removedFrom': targets,
      'folders': manager.find(args[1], type),
    }, message: 'Removed from favorites.');
  }

  Future<CliResult> favoritesMove() async {
    final manager = LocalFavoritesManager();
    final type = typeOf(args[0]);
    final from = existingFolder(request.options['folder']);
    final to = existingFolder(request.options['to'], option: 'to');
    if (from == to) {
      throw const CliException(
        'invalid_arguments',
        '--folder and --to must differ.',
        exitCode: 2,
      );
    }
    if (!manager.comicExists(from, args[1], type)) {
      throw const CliException(
        'not_found',
        'The comic is not in the --folder favorites.',
      );
    }
    // Keeps the translated tags, and an entry the target already has.
    manager.batchMoveFavorites(from, to, [
      manager.getComic(from, args[1], type),
    ]);
    if (manager.comicExists(from, args[1], type)) {
      // The manager rolls back and only logs the reason.
      throw const CliException('operation_failed', 'Could not move the comic.');
    }
    return CliResult({
      'sourceKey': args[0],
      'comicId': args[1],
      'folders': manager.find(args[1], type),
    }, message: 'Moved.');
  }

  Future<CliResult> favoritesFind() async {
    final folders = LocalFavoritesManager().find(args[1], typeOf(args[0]));
    return CliResult({
      'sourceKey': args[0],
      'comicId': args[1],
      'favorited': folders.isNotEmpty,
      'folders': folders,
    });
  }

  Future<CliResult> favoritesCreateFolder() async {
    final manager = LocalFavoritesManager();
    final name = folderName(args[0]);
    if (manager.existsFolder(name)) {
      return CliResult(
        {'folder': name, 'folders': manager.folderNames},
        status: 'skipped',
        message: 'The folder already exists.',
      );
    }
    checkFolderNameFree(name);
    manager.createFolder(name);
    return CliResult({
      'folder': name,
      'folders': manager.folderNames,
    }, message: 'Folder created.');
  }

  Future<CliResult> favoritesDeleteFolder() async {
    final manager = LocalFavoritesManager();
    final name = existingFolder(args[0]);
    if (!request.options.containsKey('yes')) {
      throw const CliException(
        'confirmation_required',
        'Deleting a folder removes the favorites in it. Add --yes to confirm.',
        exitCode: 2,
      );
    }
    final count = manager.folderComics(name);
    manager.deleteFolder(name);
    var settingsChanged = false;
    for (final key in ['quickFavorite', 'followUpdatesFolder']) {
      if (appdata.settings[key] == name) {
        appdata.settings[key] = null;
        settingsChanged = true;
      }
    }
    if (settingsChanged) await appdata.saveData(false);
    return CliResult({
      'folder': name,
      'removedComics': count,
      'folders': manager.folderNames,
    }, message: 'Folder deleted.');
  }

  Future<CliResult> favoritesRenameFolder() async {
    final manager = LocalFavoritesManager();
    final before = existingFolder(args[0]);
    final after = folderName(args[1]);
    if (manager.existsFolder(after)) {
      throw const CliException(
        'already_exists',
        'A folder with the new name already exists.',
      );
    }
    // 只改大小写是允许的。
    if (before.toLowerCase() != after.toLowerCase()) checkFolderNameFree(after);
    manager.rename(before, after);
    var settingsChanged = false;
    for (final key in ['quickFavorite', 'followUpdatesFolder']) {
      if (appdata.settings[key] == before) {
        appdata.settings[key] = after;
        settingsChanged = true;
      }
    }
    if (settingsChanged) await appdata.saveData(false);
    return CliResult({
      'folder': after,
      'previousName': before,
      'folders': manager.folderNames,
    }, message: 'Folder renamed.');
  }

  // --- 历史 ---------------------------------------------------------------

  Future<CliResult> historyRemove() async {
    final history = HistoryManager();
    final type = typeOf(args[0]);
    if (history.find(args[1], type) == null) {
      throw const CliException('not_found', 'History entry not found.');
    }
    history.remove(args[1], type);
    return CliResult({
      'sourceKey': args[0],
      'comicId': args[1],
    }, message: 'History entry removed.');
  }

  // --- 追更 ---------------------------------------------------------------

  String followFolder() {
    final folder =
        request.options['folder'] ?? appdata.settings['followUpdatesFolder'];
    if (folder is! String || !LocalFavoritesManager().existsFolder(folder)) {
      throw const CliException(
        'not_configured',
        'Select an existing subscription folder with --folder.',
      );
    }
    return folder;
  }

  Future<CliResult> updatesStatus() async {
    final manager = LocalFavoritesManager();
    final folder = followFolder();
    manager.prepareTableForFollowUpdates(folder, false);
    final now = DateTime.now();
    final comics = manager.getComicsWithUpdatesInfo(folder);
    var withUpdates = 0;
    var neverChecked = 0;
    var stale = 0;
    var missingSource = 0;
    DateTime? oldest;
    DateTime? newest;
    final items = <Map<String, dynamic>>[];
    for (final c in comics) {
      final checked = c.lastCheckTime;
      final source = c.type.comicSource;
      if (c.hasNewUpdate) withUpdates++;
      if (checked == null) {
        neverChecked++;
      } else {
        if (now.difference(checked).inDays >= 1) stale++;
        if (oldest == null || checked.isBefore(oldest)) oldest = checked;
        if (newest == null || checked.isAfter(newest)) newest = checked;
      }
      if (source == null) missingSource++;
      if (request.options.containsKey('only-new') && !c.hasNewUpdate) continue;
      items.add({
        'id': c.id,
        'sourceKey': c.sourceKey,
        'title': c.name,
        'author': c.author,
        'tags': c.tags,
        'updateTime': c.updateTime,
        'hasNewUpdate': c.hasNewUpdate,
        'lastCheckTime': checked?.toUtc().toIso8601String(),
        'sourceInstalled': source != null,
        'state': source == null
            ? 'sourceMissing'
            : c.hasNewUpdate
            ? 'updated'
            : checked == null
            ? 'neverChecked'
            : now.difference(checked).inDays >= 1
            ? 'due'
            : 'upToDate',
      });
    }
    items.sort((a, b) {
      final x = (a['hasNewUpdate'] as bool) ? 0 : 1;
      final y = (b['hasNewUpdate'] as bool) ? 0 : 1;
      if (x != y) return x.compareTo(y);
      return ((b['updateTime'] as String?) ?? '').compareTo(
        (a['updateTime'] as String?) ?? '',
      );
    });
    return CliResult({
      'folder': folder,
      'summary': {
        'total': comics.length,
        'withNewUpdates': withUpdates,
        'neverChecked': neverChecked,
        'due': stale,
        'sourceMissing': missingSource,
        'oldestCheck': oldest?.toUtc().toIso8601String(),
        'newestCheck': newest?.toUtc().toIso8601String(),
      },
      ...page(items),
    });
  }

  Future<CliResult> updatesMarkRead() async {
    final manager = LocalFavoritesManager();
    final folder = followFolder();
    manager.prepareTableForFollowUpdates(folder, false);
    final targets = manager
        .getUpdates(folder)
        .where(
          (c) => args.isEmpty || (c.id == args[1] && c.sourceKey == args[0]),
        )
        .toList();
    for (final c in targets) {
      manager.markAsRead(c.id, c.type, folder);
    }
    return CliResult({
      'folder': folder,
      'marked': targets.length,
      'remaining': manager.countUpdates(folder),
    }, message: 'Marked as read.');
  }

  // --- 任务结果推送 -------------------------------------------------------

  Future<CliResult> notifySet() async {
    final current = WebhookNotifier.config;
    final secrets = await readSecrets(request, control);
    final secret = secrets?['webhook'];
    if (secrets != null &&
        (secrets.length != 1 ||
            secret is! String ||
            secret.trim().isEmpty ||
            request.options.containsKey('webhook'))) {
      throw const CliException(
        'invalid_credentials',
        'The secrets of notify set are {"webhook":"https://..."}, without '
            '--webhook.',
        exitCode: 2,
      );
    }
    final given = secret as String? ?? request.options['webhook'];
    final url = given ?? current?['url'] as String?;
    if (url == null) {
      throw const CliException(
        'invalid_arguments',
        'Provide the webhook address: --webhook in the CLI, or the secrets '
            'object {"webhook":"https://..."} over the service.',
        exitCode: 2,
      );
    }
    final keepOld = given == null;
    Map<String, dynamic> value;
    try {
      value = WebhookNotifier.normalize(
        url: url,
        format:
            request.options['format'] ??
            (keepOld ? (current?['format'] as String?) : null) ??
            'generic',
        chatId:
            request.options['chat-id'] ??
            (keepOld ? (current?['chatId'] as String?) : null),
        subscribedEvents:
            request.strings('events') ??
            (current?['events'] as List?)?.whereType<String>().toList(),
        enabled: !request.options.containsKey('disabled'),
      );
    } on ArgumentError catch (e) {
      throw CliException('invalid_arguments', '${e.message}', exitCode: 2);
    }
    appdata.settings[WebhookNotifier.settingsKey] = value;
    await appdata.saveData(false);
    return CliResult(
      WebhookNotifier.describe(value),
      message: 'Webhook saved.',
    );
  }

  Future<CliResult> notifyTest() async {
    final c = WebhookNotifier.config;
    if (c == null || c['url'] is! String) {
      throw const CliException(
        'not_configured',
        'Set a webhook with notify set first.',
      );
    }
    try {
      await network(
        WebhookNotifier.send(
          c,
          'test',
          'Venera Netmatic',
          'Webhook test',
          data: {'test': true},
        ),
      );
    } on TimeoutException {
      rethrow;
    } on CliException {
      rethrow;
    } catch (e) {
      throw CliException('network_error', 'The webhook failed: $e');
    }
    return CliResult(WebhookNotifier.describe(c), message: 'Test sent.');
  }
}

/// 一个章节的图片列表。
class ChapterPageList {
  ChapterPageList({
    required this.sourceKey,
    required this.comicId,
    required this.chapter,
    required this.eid,
    required this.images,
    required this.local,
  });

  final String sourceKey;
  final String comicId;
  final String? chapter;
  final String eid;
  final List<String> images;
  final bool local;

  static const _ttl = Duration(minutes: 10);
  static const _max = 32;
  static final Map<String, (DateTime, ChapterPageList)> _cache = {};

  static ChapterPageList? cached(String key) {
    final now = DateTime.now();
    _cache.removeWhere((_, v) => now.difference(v.$1) > _ttl);
    return _cache[key]?.$2;
  }

  static void store(String key, ChapterPageList list) {
    _cache[key] = (DateTime.now(), list);
    while (_cache.length > _max) {
      _cache.remove(_cache.keys.first);
    }
  }
}
