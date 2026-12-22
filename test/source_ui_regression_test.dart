import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/image_provider/history_image_provider.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/pages/ranking_page.dart';

ComicSource _source({
  Map<String, Map<String, String>>? translations,
  LoadComicFunc? loadInfo,
}) => ComicSource.builtin(
  name: 'demo',
  key: 'demo',
  version: '1',
  translations: translations,
  loadComicInfo: loadInfo ?? (_) async => const Res.error('unused'),
  loadComicPages: (_, _) async => const Res.error('unused'),
  categoryData: const CategoryData(
    title: 'demo',
    categories: [],
    enableRankingPage: true,
    key: 'demo',
  ),
  categoryComicsData: CategoryComicsData(
    load: (_, _, _, _) async => const Res([]),
    rankingData: RankingData(
      const {'H24': 'Day', 'D7': 'Week', 'x': 'Untranslated'},
      (_, _) async => const Res([], subData: 1),
      null,
    ),
  ),
);

void main() {
  late Directory temp;

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('venera-source-ui-');
    App.dataPath = temp.path;
    App.cachePath = temp.path;
    await LocalManager().openLibrary();
  });
  tearDownAll(() async {
    LocalManager().dispose();
    await temp.delete(recursive: true);
  });
  tearDown(() {
    ComicSourceManager().remove('demo');
    appdata.settings['language'] = 'system';
  });

  testWidgets('ranking options use the translations of their source', (
    tester,
  ) async {
    ComicSourceManager().add(
      _source(
        translations: {
          'zh_CN': {'Day': '日', 'Week': '周'},
          'zh_TW': {'Day': '日', 'Week': '週'},
        },
      ),
    );
    appdata.settings['language'] = 'zh-TW';
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: const RankingPage(categoryKey: 'demo'),
      ),
    );
    await tester.pump();
    expect(find.text('日'), findsOneWidget);
    expect(find.text('週'), findsOneWidget);
    expect(find.text('Untranslated'), findsOneWidget);
    expect(find.text('Day'), findsNothing);

    appdata.settings['language'] = 'en-US';
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: const RankingPage(categoryKey: 'demo'),
      ),
    );
    await tester.pump();
    expect(find.text('Day'), findsOneWidget);
  });

  testWidgets('leaving a list while it loads raises no error', (tester) async {
    final page = Completer<Res<List<Comic>>>();
    final errors = <Object>[];
    await runZonedGuarded(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicList(
              enablePageStorage: true,
              loadPage: (_) => page.future,
            ),
          ),
        ),
      );
      await tester.pumpWidget(const SizedBox());
      page.complete(const Res([]));
      await tester.pump();
    }, (error, _) => errors.add(error));
    expect(errors, isEmpty);
    expect(tester.takeException(), isNull);
  });

  group('history cover', () {
    Future<List<int>> load(History history) => HistoryImageProvider(
      history,
    ).load(StreamController<ImageChunkEvent>(), () {});

    LocalComic comic(ComicType type, String id) => LocalComic(
      id: id,
      title: 'book',
      subtitle: '',
      tags: const [],
      directory: 'book$id',
      chapters: null,
      cover: '第1話/0.jpg',
      comicType: type,
      downloadedChapters: const [],
      createdAt: DateTime(2026),
    );

    test('uses the first page of a local comic without a cover', () async {
      final book = comic(ComicType.local, '1');
      await book.coverFile.parent.create(recursive: true);
      await book.coverFile.writeAsBytes([1, 2, 3]);
      await LocalManager().add(book);
      expect(await load(History.fromModel(model: book, ep: 1, page: 1)), [
        1,
        2,
        3,
      ]);
    });

    test('asks the source once the downloaded comic is gone', () async {
      var asked = 0;
      ComicSourceManager().add(
        _source(
          loadInfo: (_) async {
            asked++;
            return const Res.error('offline');
          },
        ),
      );
      final book = comic(ComicType.fromKey('demo'), 'gone');
      await expectLater(
        load(History.fromModel(model: book, ep: 1, page: 1)),
        throwsA(anything),
      );
      expect(asked, 1);
    });
  });
}
