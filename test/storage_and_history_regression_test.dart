import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/utils/cbz.dart';

class _StubHistoryModel with HistoryMixin {
  _StubHistoryModel(this.id, this.title, this.historyType);

  @override
  final String id;

  @override
  final String title;

  @override
  final HistoryType historyType;

  @override
  String get subTitle => 'Author';

  @override
  String get cover => 'cover.jpg';
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('venera-storage-reg-');
    App.dataPath = tempDir.path;
    App.cachePath = '${tempDir.path}/cache';
    App.isInitialized = true;
    App.isHeadless = true;
    await Directory(App.cachePath).create(recursive: true);
    await appdata.init();
  });

  tearDown(() async {
    await HistoryManager().closeAsync();
    HistoryManager.cache = null;
    LocalFavoritesManager().close();
    LocalFavoritesManager.cache = null;
    App.isInitialized = false;
    App.isHeadless = false;
    await tempDir.delete(recursive: true);
  });

  test('HistoryManager migrates legacy single-id PK to composite (id, type)', () async {
    final legacyDb = sqlite3.open('${tempDir.path}/history.db');
    legacyDb.execute('''
      create table history (
        id text primary key,
        title text,
        subtitle text,
        cover text,
        time int,
        type int,
        ep int,
        page int,
        readEpisode text,
        max_page int
      );
    ''');
    legacyDb.execute(
      'insert into history values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      ['same-id', 'First Source', 'Sub1', 'c1.jpg', 1000, 0, 1, 2, '1', 10],
    );
    legacyDb.dispose();

    await HistoryManager().init();
    HistoryManager().addHistory(
      History.fromModel(
        model: _StubHistoryModel('same-id', 'Second Source', ComicType(1)),
        ep: 3,
        page: 4,
      ),
    );

    final first = HistoryManager().find('same-id', ComicType(0));
    final second = HistoryManager().find('same-id', ComicType(1));
    expect(first?.title, 'First Source');
    expect(second?.title, 'Second Source');
    expect(HistoryManager().length, 2);
  });

  test('LocalFavoritesManager deduplicates concurrent init calls and resets in clearAll', () async {
    await Future.wait([
      LocalFavoritesManager().init(),
      LocalFavoritesManager().init(),
    ]);
    LocalFavoritesManager().createFolder('TestFolder');
    expect(LocalFavoritesManager().existsFolder('TestFolder'), isTrue);

    await LocalFavoritesManager().clearAll();
    expect(LocalFavoritesManager().existsFolder('TestFolder'), isFalse);
  });

  test('CBZ ComicMetaData serializes and restores multi-chapter page ranges', () {
    final original = ComicMetaData(
      title: 'Volume & One',
      author: 'A <Author>',
      tags: const ['tag1', 'tag2'],
      chapters: [
        ComicChapter(title: 'Ch1', start: 1, end: 5),
        ComicChapter(title: 'Ch2', start: 6, end: 12),
      ],
    );
    final decoded = ComicMetaData.fromJson(original.toJson());
    expect(decoded.title, 'Volume & One');
    expect(decoded.chapters, hasLength(2));
    expect(decoded.chapters![0].start, 1);
    expect(decoded.chapters![0].end, 5);
    expect(decoded.chapters![1].start, 6);
    expect(decoded.chapters![1].end, 12);
  });
}
