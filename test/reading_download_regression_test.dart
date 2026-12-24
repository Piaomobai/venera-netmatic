import 'dart:async';
import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/cache_manager.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/image_provider/base_image_provider.dart';
import 'package:venera_netmatic/foundation/image_provider/image_favorites_provider.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/nas/nas_library.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/network/download.dart';
import 'package:venera_netmatic/utils/cbz.dart';
import 'package:venera_netmatic/utils/comic_files.dart';
import 'package:venera_netmatic/utils/io.dart';
import 'package:venera_netmatic/utils/translations.dart';

/// A 1x1 PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGA'
  'WjR9awAAAABJRU5ErkJggg==',
);

class _Source implements ComicSource {
  _Source([this.key = 'reading_fixture']);
  @override
  final String key;
  @override
  String get name => 'Reading fixture';
  Map<String, List<String>> pages = {};

  /// How often the pages of each comic were requested.
  final requests = <String, int>{};

  /// Ids starting with `bad` have no pages, `slow` never answers and `full`
  /// reports a full disk.
  @override
  LoadComicPagesFunc get loadComicPages => (id, ep) async {
    requests[id] = (requests[id] ?? 0) + 1;
    if (id.startsWith('slow')) await Completer<void>().future;
    if (id.startsWith('full')) return const Res.error('No space left on device');
    if (id.startsWith('limited')) return const Res.error('HTTP 429');
    if (id.startsWith('bad')) return const Res(<String>[]);
    return Res(pages[ep ?? ''] ?? const []);
  };

  @override
  ComicImageBytesLoader get imageBytesLoader =>
      (imageKey, comicId, epId, {cancelToken}) async =>
          Uint8List.fromList(_png);

  @override
  Future<void> ensureInitialized() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ComicDetails _details(String id, {Map<String, String>? chapters}) =>
    ComicDetails.fromJson({
      'title': 'Book $id',
      'cover': '',
      'tags': <String, dynamic>{},
      'chapters': chapters,
      'comicId': id,
      'sourceKey': 'reading_fixture',
    });

void main() {
  final local = LocalManager();
  final source = _Source();
  final type = ComicType('reading_fixture'.hashCode);
  late Directory root;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('reading-regression-');
    App.dataPath = App.cachePath = root.path;
    App.isHeadless = true;
    App.isInitialized = true;
    Log.isMuted = true;
    AppTranslation.translations = {'zh_CN': {}, 'zh_TW': {}};
    ComicSourceManager().add(source);
    await appdata.init();
    await local.openLibrary();
    local.autoStartDownloads = false;
    await LocalFavoritesManager().init();
    await HistoryManager().init();
  });

  tearDownAll(() async {
    HistoryManager().close();
    LocalFavoritesManager().close();
    local.dispose();
    await root.delete(recursive: true);
  });

  Future<void> run(DownloadTask task) async {
    await local.addTask(task);
    task.resume();
    await task.settled;
    await local.flushDownloadingTasks();
  }

  Future<void> waitFor(bool Function() condition) async {
    for (var i = 0; i < 1500 && !condition(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(condition(), isTrue);
  }

  group('file names', () {
    test('numbers in names sort by value', () {
      final names = ['p10.jpg', 'p2.jpg', 'P1.jpg', '10.png', '9.png'];
      names.sort(compareComicPages);
      expect(names, ['9.png', '10.png', 'P1.jpg', 'p2.jpg', 'p10.jpg']);
    });

    test('images are recognized regardless of case', () {
      expect(isComicImageFileName('IMG_1.JPG'), isTrue);
      expect(isComicImageFileName('3.'), isTrue);
      expect(isComicImageFileName('._1.jpg'), isFalse);
      expect(isComicImageFileName('Thumbs.db'), isFalse);
      expect(isComicImageFileName('readme.txt'), isFalse);
    });

    test('long CJK titles fit the byte limit of a file name', () {
      final title = '漫画' * 200;
      final name = sanitizeFileName(title);
      expect(utf8.encode(name).length, lessThanOrEqualTo(255));
      Directory(p.join(root.path, 'long', name)).createSync(recursive: true);
      File(p.join(root.path, 'long', name, '1.jpg')).writeAsBytesSync(_png);
      final next = findValidDirectoryName(p.join(root.path, 'long'), title);
      expect(next, isNot(name));
      expect(next, endsWith('(1)'));
      Directory(p.join(root.path, 'long', next)).createSync();
      expect(
        utf8.encode(sanitizeFileNameWithExtension('$title/EP1_P1.jpg')).length,
        lessThanOrEqualTo(255),
      );
      expect(
        sanitizeFileNameWithExtension('Fate/Zero_P1.jpg'),
        isNot(contains('/')),
      );
    });
  });

  test('a CBZ with one folder per chapter imports in natural order', () async {
    final archive = Archive();
    for (final name in [
      'Title/第10话/1.jpg',
      'Title/第2话/2.JPG',
      'Title/第2话/1.jpg',
      '__MACOSX/Title/第2话/._1.jpg',
    ]) {
      archive.addFile(ArchiveFile.bytes(name, _png));
    }
    final file = File(p.join(root.path, 'Folders.CBZ'))
      ..writeAsBytesSync(ZipEncoder().encode(archive));
    final comic = await CBZ.import(file);
    expect(comic.chapters!.titles.toList(), ['第2话', '第10话']);
    final images = Directory(
      p.join(local.path, comic.directory, '1'),
    ).listSync().length;
    expect(images, 2);
  });

  test('downloaded chapters are listed in reading order', () {
    final comic = LocalComic(
      id: 'order',
      title: 'order',
      subtitle: '',
      tags: [],
      directory: 'order',
      chapters: const ComicChapters({'a': '1', 'b': '2', 'c': '3'}),
      cover: 'cover.jpg',
      comicType: type,
      downloadedChapters: const ['c', 'a', 'gone'],
      createdAt: DateTime.utc(2026),
    );
    expect(comic.downloadedChaptersInOrder, ['a', 'c', 'gone']);
  });

  group('downloads', () {
    setUp(() => local.downloadingTasks.clear());

    test('a comic without any page is an error, not a finished book', () async {
      source.pages = {};
      final task = ImagesDownloadTask(
        source: source,
        comicId: 'empty',
        comic: _details('empty'),
      );
      await run(task);
      expect(task.isError, isTrue);
      expect(local.find('empty', type), isNull);
    });

    test('an empty chapter is not marked as downloaded', () async {
      source.pages = {
        'a': ['1', '2'],
      };
      final task = ImagesDownloadTask(
        source: source,
        comicId: 'partial',
        comic: _details('partial', chapters: {'a': 'A', 'b': 'B'}),
      );
      await run(task);
      expect(task.isError, isFalse, reason: task.message);
      expect(local.find('partial', type)!.downloadedChapters, ['a']);
    });

    test('a removed download folder is created again', () async {
      source.pages = {
        '': ['1'],
      };
      final task = ImagesDownloadTask(
        source: source,
        comicId: 'gone',
        comic: _details('gone'),
      )..path = p.join(local.path, 'deleted', 'gone');
      await run(task);
      expect(task.isError, isFalse, reason: task.message);
      expect(File(p.join(task.path!, '0.png')).existsSync(), isTrue);
    });

    test('an uninstalled source does not block the queue', () async {
      final queue = File(p.join(root.path, 'downloading_tasks.json'));
      final missing = {
        'type': 'ImagesDownloadTask',
        'source': 'uninstalled',
        'comicId': 'x',
      };
      await queue.writeAsString(jsonEncode([missing]));
      local.restoreDownloadingTasks();
      expect(local.downloadingTasks, isEmpty);
      final task = ImagesDownloadTask(source: source, comicId: 'next');
      expect(await local.addTask(task), isTrue);
      final saved = jsonDecode(await queue.readAsString()) as List;
      expect(saved.map((e) => (e as Map)['comicId']), ['next', 'x']);
      await queue.writeAsString('[]');
      local.downloadingTasks.clear();
      local.restoreDownloadingTasks();
    });
  });

  group('download queue', () {
    ImagesDownloadTask task(String id) =>
        ImagesDownloadTask(source: source, comicId: id, comic: _details(id));

    setUp(() {
      local.downloadingTasks.clear();
      source.pages = {
        '': ['1'],
      };
      source.requests.clear();
      local.autoStartDownloads = true;
    });

    tearDown(() async {
      local.autoStartDownloads = false;
      for (final entry in local.downloadingTasks.toList()) {
        entry.pause();
        await entry.settled;
      }
      local.downloadingTasks.clear();
      await local.flushDownloadingTasks();
    });

    test('a failed task makes way for the next one', () async {
      final bad = task('bad-first');
      await local.addTask(bad);
      await local.addTask(task('after-bad'));
      await waitFor(() => local.find('after-bad', type) != null);
      // Finishing the other book gives the failed one another try.
      await waitFor(() => bad.isError);
      expect(local.downloadingTasks, [bad]);
    });

    test('the queue stops once every task has failed', () async {
      final first = task('bad-a');
      final second = task('bad-b');
      await local.addTask(first);
      await local.addTask(second);
      await waitFor(() => first.isError && second.isError);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(local.downloadingTasks, hasLength(2));
      expect(source.requests['bad-a'], lessThanOrEqualTo(2));
      expect(source.requests['bad-b'], 1);
    });

    test('a rate limited source is left alone, others go on', () async {
      final other = _Source('other_fixture')
        ..pages = {
          '': ['1'],
        };
      ComicSourceManager().add(other);
      addTearDown(() => ComicSourceManager().remove(other.key));
      final limited = [for (var i = 0; i < 4; i++) task('limited-$i')];
      for (final entry in limited.take(2)) {
        await local.addTask(entry);
      }
      await local.addTask(
        ImagesDownloadTask(
          source: other,
          comicId: 'elsewhere',
          comic: _details('elsewhere'),
        ),
      );
      for (final entry in limited.skip(2)) {
        await local.addTask(entry);
      }
      final otherType = ComicType(other.key.hashCode);
      await waitFor(() => local.find('elsewhere', otherType) != null);
      await waitFor(
        () => limited.any((t) => t.isError) && limited.every((t) => t.isPaused || t.isError),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(local.downloadingTasks, unorderedEquals(limited));
      // At most the first one and one more try after the other book.
      expect(source.requests.keys.length, lessThanOrEqualTo(2));
    });

    test('a full disk keeps the queue stopped', () async {
      final full = task('full-disk');
      await local.addTask(full);
      final next = task('after-full');
      await local.addTask(next);
      await waitFor(() => full.isError);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(local.downloadingTasks.first, full);
      expect(next.isPaused, isTrue);
      expect(source.requests['after-full'], isNull);
    });

    test('cancelling the running task starts the next one', () async {
      final slow = task('slow-cancel');
      await local.addTask(slow);
      await local.addTask(task('after-cancel'));
      await waitFor(() => source.requests['slow-cancel'] != null);
      slow.cancel();
      await waitFor(() => local.find('after-cancel', type) != null);
      expect(local.downloadingTasks, isEmpty);
    });

    test('cancelling leaves no empty source or author folders', () async {
      final slow = ImagesDownloadTask(
        source: source,
        comicId: 'slow-folders',
        comic: ComicDetails.fromJson({
          'title': 'Book slow-folders',
          'subtitle': 'Only here',
          'cover': '',
          'tags': <String, dynamic>{},
          'comicId': 'slow-folders',
          'sourceKey': 'reading_fixture',
        }),
      );
      await local.addTask(slow);
      await waitFor(() => source.requests['slow-folders'] != null);
      final folder = Directory(slow.path!);
      final author = folder.parent;
      expect(p.basename(author.path), 'Only here');
      final shared = File(p.join(author.parent.path, 'keep', 'note.txt'));
      await shared.create(recursive: true);
      slow.cancel();
      await waitFor(() => !author.existsSync());
      expect(shared.existsSync(), isTrue);
      expect(Directory(local.path).existsSync(), isTrue);
    });

    test('cancelling an archive download leaves no empty folders', () async {
      final folder = Directory(p.join(local.path, 'arc', 'Arc author', 'Book'));
      await File(p.join(folder.path, 'part')).create(recursive: true);
      final archive = ArchiveDownloadTask(
        'http://127.0.0.1:9/book.zip',
        _details('arc-cancel'),
      )..path = folder.path;
      await local.addTask(archive);
      archive.cancel();
      await waitFor(() => local.downloadingTasks.isEmpty);
      await waitFor(() => !folder.parent.parent.existsSync());
      expect(Directory(local.path).existsSync(), isTrue);
    });

    test('cancelling a paused task leaves the queue paused', () async {
      final slow = task('slow-paused');
      await local.addTask(slow);
      final next = task('after-paused');
      await local.addTask(next);
      await waitFor(() => source.requests['slow-paused'] != null);
      slow.pause();
      slow.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(local.downloadingTasks, [next]);
      expect(next.isPaused, isTrue);
    });
  });

  test('a task of a removed source can be listed, removed or restored', () async {
    final queue = File(p.join(root.path, 'downloading_tasks.json'));
    Map<String, dynamic> entry(String id, String key) => {
      'type': 'ImagesDownloadTask',
      'planId': 'plan-$id',
      'source': key,
      'comicId': id,
      'downloadedCount': 0,
      'totalCount': 0,
      'index': 0,
      'chapter': 0,
    };
    await queue.writeAsString(
      jsonEncode([entry('drop', 'later_source'), entry('keep', 'later_source')]),
    );
    local.downloadingTasks.clear();
    local.restoreDownloadingTasks();
    expect(local.unavailableDownloads.map((e) => e.comicId), ['drop', 'keep']);
    final checkpoint = File(p.join(root.path, 'progress-plan-drop.json'))
      ..writeAsStringSync('{}');
    await local.removeUnavailableDownload(local.unavailableDownloads.first);
    expect(checkpoint.existsSync(), isFalse);
    expect(local.unavailableDownloads.single.comicId, 'keep');
    expect(jsonDecode(queue.readAsStringSync()) as List, hasLength(1));

    ComicSourceManager().add(_Source('later_source'));
    addTearDown(() => ComicSourceManager().remove('later_source'));
    local.restoreUnavailableDownloads();
    expect(local.unavailableDownloads, isEmpty);
    expect(local.downloadingTasks.single.id, 'keep');
    local.downloadingTasks.clear();
    await local.saveCurrentDownloadingTasks();
  });

  group('archives with folders', () {
    test('several folders are numbered in reading order', () {
      expect(
        planArchiveLayout([
          'Ch 10/1.jpg',
          'Ch 2/2.png',
          'Ch 2/1.jpg',
          'Ch 2/cover.jpg',
          '__MACOSX/Ch 2/._1.jpg',
          'info.txt',
        ]),
        {
          'Ch 2/1.jpg': '0001.jpg',
          'Ch 2/2.png': '0002.png',
          'Ch 10/1.jpg': '0003.jpg',
          'Ch 2/cover.jpg': 'cover.jpg',
          'info.txt': 'info.txt',
        },
      );
    });

    test('a single folder keeps its names, a flat archive is unchanged', () {
      expect(planArchiveLayout(['cover.jpg', 'Title\\p2.jpg']), {
        'Title\\p2.jpg': 'p2.jpg',
        'cover.jpg': 'cover.jpg',
      });
      final flat = ['cover.jpg', '1.jpg', 'extra/readme.txt'];
      expect(planArchiveLayout(flat).keys, flat);
      expect(planArchiveLayout(flat).values, flat);
      final thumbs = ['1.jpg', '2.jpg', 'thumbs/1.jpg', 'thumbs/2.jpg'];
      expect(planArchiveLayout(thumbs).values, thumbs);
    });

    test('the pages of a nested archive are readable', () async {
      final staging = Directory(p.join(root.path, 'staging'));
      final files = [p.join('A', 'B', '1.png'), p.join('A', 'B', '2.png')];
      for (final file in files) {
        File(p.join(staging.path, file))
          ..createSync(recursive: true)
          ..writeAsBytesSync(_png);
      }
      final target = Directory(p.join(local.path, 'nested'));
      final layout = planArchiveLayout(files);
      final install = await NasFileInstall.begin(
        staging,
        target,
        layout.keys.toList(),
        targetPaths: layout,
      );
      await install.finish();
      expect(
        target.listSync().map((e) => p.basename(e.path)).toList()..sort(),
        ['1.png', '2.png'],
      );
    });
  });

  test('images longer than a GPU texture keep their shape', () {
    final strip = BaseImageProvider.capHugeImage(800, 30000);
    expect(strip.height, BaseImageProvider.maxTextureSide);
    expect(strip.width! / strip.height!, closeTo(800 / 30000, 0.0001));
  });

  test('only enormous images are scaled down', () {
    final page = BaseImageProvider.capHugeImage(800, 12000);
    expect((page.width, page.height), (800, 12000));
    final huge = BaseImageProvider.capHugeImage(12000, 16000);
    expect(
      huge.width! * huge.height!,
      lessThanOrEqualTo(BaseImageProvider.hugeImagePixel),
    );
    expect(huge.width! / huge.height!, closeTo(0.75, 0.001));
  });

  test('a collected image of a downloaded comic is read from disk', () async {
    for (final page in [1, 2]) {
      File(p.join(local.path, 'collected', 'c2', '$page.png'))
        ..createSync(recursive: true)
        ..writeAsBytesSync([..._png, page]);
    }
    await local.add(
      LocalComic(
        id: 'collected',
        title: 'collected',
        subtitle: '',
        tags: [],
        directory: 'collected',
        chapters: const ComicChapters({'c1': '1', 'c2': '2'}),
        cover: 'cover.png',
        comicType: type,
        downloadedChapters: const ['c2'],
        createdAt: DateTime.utc(2026),
      ),
    );
    final favorite = ImageFavorite(
      2,
      '',
      null,
      'c2',
      'collected',
      2,
      source.key,
      '2',
    );
    final data = await ImageFavoritesProvider(favorite).getImageFromLocal();
    expect(data!.last, 2);
  });

  test('a full or unwritable cache does not fail the image', () async {
    final cache = Directory(CacheManager.cachePath);
    CacheManager();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (cache.existsSync()) cache.deleteSync(recursive: true);
    final obstruction = File(cache.path)..createSync(recursive: true);
    await CacheManager().writeCache('key', _png);
    expect(await CacheManager().findCache('key'), isNull);
    obstruction.deleteSync();
    cache.createSync();
    await CacheManager().writeCache('key', _png);
    expect(await CacheManager().findCache('key'), isNotNull);
  });

  group('favorites', () {
    final favorites = LocalFavoritesManager();

    test('names that SQLite would refuse are rejected or renamed', () {
      favorites.createFolder('Read');
      expect(() => favorites.createFolder('read'), throwsException);
      expect(() => favorites.createFolder('folder_order'), throwsException);
      expect(favorites.createFolder('READ', true), 'READ0');
      favorites.rename('Read', 'READ');
      expect(favorites.folderNames, contains('READ'));
    });

    test('search applies every word before stopping', () {
      favorites.createFolder('many');
      favorites.createFolder('later');
      FavoriteItem item(String id, String name) => FavoriteItem(
        id: id,
        name: name,
        coverPath: '',
        author: '',
        type: type,
        tags: [],
      );
      for (var i = 0; i < 205; i++) {
        favorites.addComic('many', item('$i', 'common $i'));
      }
      favorites.addComic('later', item('rare', 'common rare'));
      expect(favorites.search('common rare').map((e) => e.id), ['rare']);
    });
  });

  test('a removed history entry stays removed', () async {
    final history = History.fromMap({
      'type': type.value,
      'time': 0,
      'title': 't',
      'subtitle': '',
      'cover': '',
      'ep': 1,
      'page': 1,
      'id': 'h',
    });
    HistoryManager().scheduleProgress(history);
    HistoryManager().remove('h', type);
    await HistoryManager().flushProgress();
    expect(HistoryManager().find('h', type), isNull);
  });
}
