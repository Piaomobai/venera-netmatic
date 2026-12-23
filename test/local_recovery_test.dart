import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/utils/import_comic.dart';

LocalComic book(String id, String directory, {bool chapters = false}) =>
    LocalComic(
      id: id,
      title: 'Title $id',
      subtitle: '',
      tags: [],
      directory: directory,
      chapters: chapters ? ComicChapters({'01': '01', '02': '02'}) : null,
      cover: chapters ? p.join('01', '1.jpg') : '1.jpg',
      comicType: ComicType.local,
      downloadedChapters: chapters ? ['01', '02'] : [],
      createdAt: DateTime.utc(2026),
    );

void main() {
  test('local comics sort by name in natural order', () async {
    final tmp = await Directory.systemTemp.createTemp('local-sort');
    App.dataPath = App.cachePath = tmp.path;
    final local = LocalManager();
    await local.openLibrary();
    try {
      for (final id in ['10', '1', '2']) {
        await local.add(book(id, 'Book $id'));
      }
      expect(
        local.getComics(LocalSortType.name).map((c) => c.title),
        ['Title 1', 'Title 2', 'Title 10'],
      );
    } finally {
      for (final id in ['10', '1', '2']) {
        local.remove(id, ComicType.local);
      }
      await tmp.delete(recursive: true);
    }
  });

  testWidgets('recovery skips registered chapter trees and finds other books', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(navigatorKey: App.rootNavigatorKey, home: const Scaffold()),
    );
    await tester.runAsync(() async {
      final tmp = await Directory.systemTemp.createTemp('local-recovery');
      App.dataPath = App.cachePath = tmp.path;
      final local = LocalManager();
      await local.openLibrary();
      try {
        for (final dir in ['Book', 'Older']) {
          for (final ch in ['01', '02']) {
            final file = File(p.join(local.path, dir, ch, '1.jpg'));
            await file.create(recursive: true);
          }
        }
        await local.add(book('1', 'Book', chapters: true));
        await local.add(book('2', p.join(local.path, 'Older'), chapters: true));
        final other = File(
          p.join(local.path, 'Source', 'Author', 'Other', 'cover.jpg'),
        );
        await other.create(recursive: true);
        expect(await const ImportComic().localDownloads(), isTrue);
        expect(local.findByName('01'), isNull);
        expect(local.findByName('02'), isNull);
        expect(local.findByName('Other')?.baseDir, other.parent.path);

        // Simulate a duplicate already created by an older client. Remove it
        // and an unrelated book with disk deletion enabled.
        final child = book('8', p.join(local.path, 'Book', '01'));
        await local.add(child);
        final original = local.find('1', ComicType.local)!;
        expect(child.coverFile.path, original.coverFile.path);
        local.batchDeleteComics(
          [child, local.findByName('Other')!],
          true,
          false,
        );
        for (int n = 0; n < 100 && other.existsSync(); n++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(other.existsSync(), isFalse);
        expect(local.find('8', ComicType.local), isNull);
        expect(original.coverFile.existsSync(), isTrue);

        // Inverse overlap and duplicate roots also retain the stored files.
        await local.add(child);
        await local.add(book('9', 'Older', chapters: true));
        local.batchDeleteComics(
          [original, local.find('9', ComicType.local)!],
          true,
          false,
        );
        expect(child.coverFile.existsSync(), isTrue);
        expect(
          local.find('2', ComicType.local)!.coverFile.existsSync(),
          isTrue,
        );
      } finally {
        local.dispose();
        await tmp.delete(recursive: true);
      }
    });
    await tester.pumpAndSettle();
  });
}
