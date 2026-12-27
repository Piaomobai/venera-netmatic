import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/utils/import_comic.dart';

final sourceType = ComicType('picacg'.hashCode);

class _Source implements ComicSource {
  @override
  String get key => 'picacg';
  @override
  String get name => 'Picacg';
  @override
  Future<void> ensureInitialized() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

LocalComic comic(
  String id,
  String title,
  String directory, {
  ComicType type = ComicType.local,
  ComicChapters? chapters,
  List<String> downloaded = const [],
}) => LocalComic(
  id: id,
  title: title,
  subtitle: 'Author',
  tags: ['tag:$id'],
  directory: directory,
  chapters: chapters,
  cover: 'cover.jpg',
  comicType: type,
  originalSourceKey: type == ComicType.local ? null : 'picacg',
  downloadedChapters: downloaded,
  createdAt: DateTime.utc(2026, 1, 2),
);

/// What favorites, history and image favorites remember about a comic.
void remember(LocalComic c, {String? title}) {
  LocalFavoritesManager().addComic(
    'fav',
    FavoriteItem(
      id: c.id,
      name: title ?? c.title,
      coverPath: c.cover,
      author: c.subtitle,
      type: c.comicType,
      tags: c.tags,
    ),
  );
  HistoryManager().addHistory(
    History.fromMap({
      'type': c.comicType.value,
      'time': DateTime.utc(2026, 1, 3).millisecondsSinceEpoch,
      'title': title ?? c.title,
      'subtitle': c.subtitle,
      'cover': c.cover,
      'ep': 1,
      'page': 2,
      'id': c.id,
      'readEpisode': <String>[],
      'max_page': 3,
    }),
  );
}

void main() {
  late Directory tmp;
  final local = LocalManager();

  Future<void> start() async {
    tmp = await Directory.systemTemp.createTemp('restore-identity');
    App.dataPath = App.cachePath = tmp.path;
    DataRecovery.instance.load(tmp.path);
    App.isInitialized = true;
    await appdata.init();
    await HistoryManager().init();
    await LocalFavoritesManager().init();
    await local.openLibrary();
    LocalFavoritesManager().createFolder('fav');
  }

  Future<void> stop() async {
    HistoryManager().close();
    LocalFavoritesManager().close();
    await tmp.delete(recursive: true);
  }

  Future<void> store(LocalComic c) async {
    final dir = p.join(local.path, c.directory);
    await File(p.join(dir, 'cover.jpg')).create(recursive: true);
    for (final chapter in c.downloadedChapters) {
      await File(p.join(dir, chapter, '1.jpg')).create(recursive: true);
    }
    await local.add(c);
  }

  /// local.db is found empty at the next start.
  Future<void> damageCatalog({bool withRecord = false}) async {
    File(p.join(tmp.path, 'local.db')).writeAsBytesSync([]);
    if (withRecord) {
      for (final suffix in ['', '-wal', '-shm']) {
        final file = File(p.join(tmp.path, 'local_index.db$suffix'));
        if (file.existsSync()) file.deleteSync();
      }
    }
    await local.openLibrary();
    expect(local.count, 0);
  }

  Future<void> restoreTest(
    WidgetTester tester,
    Future<void> Function() body,
  ) async {
    await tester.pumpWidget(
      MaterialApp(navigatorKey: App.rootNavigatorKey, home: const Scaffold()),
    );
    await tester.runAsync(body);
    await tester.pumpAndSettle();
  }

  setUpAll(() => ComicSourceManager().add(_Source()));
  setUp(start);
  tearDown(stop);

  testWidgets('restore gives every comic its id, type and details back', (
    tester,
  ) async {
    await restoreTest(tester, () async {
      final chapters = ComicChapters({'c1': 'One', 'c2': 'Two', 'c3': 'Three'});
      final books = [
        comic('7', 'Beta', 'Beta'),
        comic('3', 'Zeta', 'Zeta'),
        comic('5', 'Alpha', 'Alpha'),
        // The title differs from the folder name, as with EhViewer imports.
        comic('9', 'Real Title', '1234-abcd'),
        comic(
          '5f3a',
          'Downloaded',
          p.join('Picacg', 'Author', 'Downloaded'),
          type: sourceType,
          chapters: chapters,
          downloaded: ['c1', 'c3'],
        ),
      ];
      for (final c in books) {
        await store(c);
        remember(c);
      }
      final outside = await Directory(p.join(tmp.path, 'outside')).create();
      await File(p.join(outside.path, 'cover.jpg')).create();
      final external = comic('11', 'External', outside.path);
      await local.add(external);
      books.add(external);

      await damageCatalog();
      expect(await const ImportComic().localDownloads(), isTrue);

      expect(local.count, books.length);
      for (final c in books) {
        final found = local.find(c.id, c.comicType);
        expect(found?.title, c.title, reason: c.title);
        expect(found!.directory, c.directory);
        expect(found.originalSourceKey, c.originalSourceKey);
        expect(found.tags, c.tags);
        expect(found.chapters?.toJson(), c.chapters?.toJson());
        expect(found.downloadedChapters, c.downloadedChapters);
        expect(found.createdAt, c.createdAt.toLocal());
      }
    });
  });

  testWidgets('a removed comic is not brought back under its old identity', (
    tester,
  ) async {
    await restoreTest(tester, () async {
      await store(comic('4', 'Kept', 'Kept'));
      await store(comic('8', 'Removed', 'Removed'));
      // Removed from the library; its files stay.
      await local.batchDeleteComics(
        [local.find('8', ComicType.local)!],
        false,
        false,
      );
      // Changes are recorded at once: nothing runs after this but the damage.
      await damageCatalog();
      expect(await const ImportComic().localDownloads(), isTrue);
      expect(local.find('4', ComicType.local)?.title, 'Kept');
      expect(local.findByName('Removed')?.id, isNot('8'));
    });
  });

  testWidgets('without the record, only unambiguous names are matched', (
    tester,
  ) async {
    await restoreTest(tester, () async {
      final alpha = comic('5', 'Alpha', 'Alpha');
      final beta = comic('3', 'Beta', 'Beta');
      final down = comic(
        '5f3a',
        'Downloaded',
        p.join('Picacg', 'Author', 'Downloaded'),
        type: sourceType,
      );
      for (final c in [alpha, beta, down]) {
        await store(c);
        remember(c);
      }
      // Two entries are called "Twin", so neither can be told apart.
      final twin = comic('6', 'Twin', 'Twin');
      await store(twin);
      remember(twin);
      remember(comic('12', 'Twin', 'gone'));
      // A source comic with two versions of the same name.
      final version = comic(
        'v1',
        'Version',
        p.join('Picacg', 'Author', 'Version'),
        type: sourceType,
      );
      await store(version);
      remember(version);
      remember(comic('v2', 'Version', 'gone', type: sourceType));
      // An image favorite of a comic whose folder is gone.
      ImageFavoriteManager().addOrUpdateOrDelete(
        ImageFavoritesComic(
          '20',
          [
            ImageFavoritesEp(
              '1',
              1,
              [ImageFavorite(1, 'k', null, '1', '20', 1, 'local', 'One')],
              'One',
              1,
            ),
          ],
          'Missing',
          'local',
          [],
          [],
          DateTime.utc(2026),
          '',
          const {},
          '',
          1,
        ),
      );
      // Never referenced by anything.
      await store(comic('1', 'Plain', 'Plain'));
      // One of two folders "Pair" and "Pair(1)" is meant, but which?
      final pair = comic('30', 'Pair', 'Pair');
      await store(pair);
      remember(pair);
      await store(comic('31', 'Pair(1)', 'Pair(1)'));
      // A title with characters that a folder name cannot have.
      final odd = comic('32', 'Odd: one?', 'Odd  one');
      await store(odd);
      remember(odd);
      // A download filed under another author than the favorite names.
      final other = comic(
        'o1',
        'Other',
        p.join('Picacg', 'Somebody', 'Other'),
        type: sourceType,
      );
      await store(other);
      remember(other);

      await damageCatalog(withRecord: true);
      expect(await const ImportComic().localDownloads(), isTrue);

      expect(local.find('5', ComicType.local)?.title, 'Alpha');
      expect(local.find('3', ComicType.local)?.title, 'Beta');
      final downloaded = local.find('5f3a', sourceType);
      expect(downloaded?.title, 'Downloaded');
      expect(downloaded?.originalSourceKey, 'picacg');

      // Ambiguous and unknown books get ids that nothing refers to.
      expect(local.find('32', ComicType.local)?.title, 'Odd: one?');
      expect(local.findByName('Other')!.comicType, ComicType.local);
      final referenced = {'3', '5', '6', '12', '20', '30', '32'};
      for (final name in ['Twin', 'Plain', 'Pair', 'Other']) {
        final found = local.findByName(name)!;
        expect(found.comicType, ComicType.local);
        expect(referenced, isNot(contains(found.id)), reason: name);
      }
      expect(local.findByName('Version')!.comicType, ComicType.local);
      expect(referenced, isNot(contains(local.findByName('Version')!.id)));
    });
  });

  testWidgets('a damaged record is started over and filled again', (
    tester,
  ) async {
    await restoreTest(tester, () async {
      await store(comic('7', 'Kept', 'Kept'));
      for (final suffix in ['-wal', '-shm']) {
        final file = File(p.join(tmp.path, 'local_index.db$suffix'));
        if (file.existsSync()) file.deleteSync();
      }
      File(
        p.join(tmp.path, 'local_index.db'),
      ).writeAsStringSync('not a database' * 100);
      await local.openLibrary();
      expect(local.find('7', ComicType.local)?.title, 'Kept');
      await damageCatalog();
      expect(await const ImportComic().localDownloads(), isTrue);
      expect(local.find('7', ComicType.local)?.title, 'Kept');
    });
  });

  testWidgets('a new book does not take the id of a lost one', (tester) async {
    await restoreTest(tester, () async {
      final lost = comic('41', 'Lost', 'Lost');
      await store(lost);
      remember(lost);
      await damageCatalog();
      // Imported before (or instead of) restoring.
      expect(int.parse(local.findValidId(ComicType.local)), greaterThan(41));
      await damageCatalog(withRecord: true);
      expect(int.parse(local.findValidId(ComicType.local)), greaterThan(41));
    });
  });
}
