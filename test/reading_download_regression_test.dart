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
  @override
  String get key => 'reading_fixture';
  @override
  String get name => 'Reading fixture';
  Map<String, List<String>> pages = {};

  @override
  LoadComicPagesFunc get loadComicPages =>
      (id, ep) async => Res(pages[ep ?? ''] ?? const []);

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

  test('only enormous images are scaled down', () {
    final strip = BaseImageProvider.capHugeImage(800, 30000);
    expect((strip.width, strip.height), (800, 30000));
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
