import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/components/picacg_ranking.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/picacg_ranking_likes.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/pages/explore_page.dart';
import 'package:venera_netmatic/pages/ranking_page.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'package:visibility_detector/visibility_detector.dart';

ComicSource _source() {
  Future<Res<List<Comic>>> page(int index) async =>
      Res([_book('fixture')], subData: 1);
  return ComicSource.builtin(
    name: 'Picacg',
    key: 'picacg',
    version: '1.0.6',
    loadComicInfo: null,
    loadComicPages: null,
    explorePages: [
      for (final name in ['Picacg H24', 'Picacg Latest'])
        ExplorePageData(
          name,
          ExplorePageType.multiPageComicList,
          page,
          null,
          null,
          null,
        ),
    ],
    categoryData: const CategoryData(
      title: 'Picacg',
      categories: [],
      enableRankingPage: true,
      key: 'category_key',
    ),
    categoryComicsData: CategoryComicsData(
      load: (_, _, _, i) => page(i),
      rankingData: RankingData(
        const {'H24': 'Day', 'D7': 'Week', 'D30': 'Month'},
        (_, i) => page(i),
        null,
      ),
    ),
  );
}

Comic _book(
  String id, [
  String description = '0 likes',
  String source = 'picacg',
]) =>
    Comic('Book $id', '', id, 'Author', null, description, source, null, null);

Widget _tile(Comic book, {VoidCallback? onTap}) => SizedBox(
  width: 320,
  height: 160,
  child: ComicTile(comic: book, onTap: onTap),
);

Widget _wrap(PicacgRankingLikes likes, Widget child) => MaterialApp(
  home: Scaffold(
    body: PicacgRanking(likes: likes, child: child),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final throttle = SourceRequestThrottle.instance;
  final visibility = VisibilityDetectorController.instance;

  setUp(() {
    appdata.settings['comicDisplayMode'] = 'detailed';
    appdata.settings['showFavoriteStatusOnTile'] = false;
    appdata.settings['showHistoryStatusOnTile'] = false;
    visibility.updateInterval = Duration.zero;
    throttle.resetForTesting();
    throttle.interval = Duration.zero;
  });

  tearDown(() {
    visibility.notifyNow();
    visibility.updateInterval = const Duration(milliseconds: 500);
    throttle.interval = const Duration(milliseconds: 300);
    throttle.resetForTesting();
  });

  test('only the three Picacg leaderboard pages opt in and share a cache', () {
    final source = _source();
    ComicSourceManager().add(source);
    addTearDown(() => ComicSourceManager().remove(source.key));
    const list = SizedBox();
    for (final title in ['Picacg H24', 'Picacg D7', 'Picacg D30']) {
      final scope = PicacgRanking.wrap('picacg', title, list) as PicacgRanking;
      expect(scope.likes, same(PicacgRankingLikes.forSource(source)));
      expect(PicacgRanking.wrap('other', title, list), same(list));
    }
    for (final title in ['Picacg Random', 'Picacg Latest', 'ld', 'Picacg']) {
      expect(PicacgRanking.wrap('picacg', title, list), same(list));
    }
    expect(
      PicacgRankingLikes.forSource(_source()),
      isNot(same(PicacgRankingLikes.forSource(source))),
    );
  });

  testWidgets('category rankings opt in for day, week and month', (
    tester,
  ) async {
    final source = _source();
    ComicSourceManager().add(source);
    addTearDown(() => ComicSourceManager().remove(source.key));
    await tester.pumpWidget(
      const MaterialApp(home: RankingPage(categoryKey: 'category_key')),
    );
    for (final name in ['Day', 'Week', 'Month']) {
      if (name != 'Day') await tester.tap(find.text(name));
      await tester.pumpAndSettle();
      expect(find.text('Book fixture'), findsOneWidget);
      expect(find.byType(VisibilityDetector), findsOneWidget);
      expect(find.text('0 likes'), findsNothing);
    }
  });

  testWidgets('explore opts in on daily ranking but not Latest', (
    tester,
  ) async {
    final source = _source();
    ComicSourceManager().add(source);
    addTearDown(() => ComicSourceManager().remove(source.key));
    appdata.settings['explore_pages'] = ['Picacg H24', 'Picacg Latest'];
    await tester.pumpWidget(
      MaterialApp(
        home: NaviPane(
          paneItems: [
            PaneItemEntry(
              label: 'Explore',
              icon: Icons.explore,
              activeIcon: Icons.explore,
            ),
          ],
          paneActions: const [],
          pageBuilder: (_) => const ExplorePage(),
          observer: NaviObserver(),
          navigatorKey: GlobalKey<NavigatorState>(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Book fixture'), findsOneWidget);
    expect(find.byType(VisibilityDetector), findsOneWidget);
    expect(find.text('0 likes'), findsNothing);
    await tester.tap(find.text('Picacg Latest'));
    await tester.pumpAndSettle();
    expect(find.text('0 likes'), findsOneWidget);
  });

  test('malformed id never reaches JavaScript', () async {
    expect((await loadPicacgRankingLikes('../bad')).error, isTrue);
  });

  for (final mode in ['brief', 'detailed']) {
    testWidgets(
      '$mode replaces zero and stale nonzero without changing order or actions',
      (tester) async {
        appdata.settings['comicDisplayMode'] = mode;
        final a = _book('a');
        final b = _book('b', '247 likes');
        final requests = <String>[];
        final pending = Completer<Res<int>>();
        final likes = PicacgRankingLikes(
          load: (id) async {
            requests.add(id);
            return id == 'a' ? pending.future : const Res(5133);
          },
        );
        var taps = 0;
        await tester.pumpWidget(
          _wrap(
            likes,
            Column(
              children: [
                _tile(a, onTap: () => taps++),
                _tile(b),
              ],
            ),
          ),
        );
        await tester.pump();
        expect(find.text('0 likes'), findsNothing);
        expect(find.text('247 likes'), findsNothing);
        expect(requests, ['a']);
        final top = tester.getTopLeft(find.text('Book a'));
        final bottom = tester.getTopLeft(find.text('Book b'));
        pending.complete(const Res(4313));
        await tester.pumpAndSettle();
        expect(requests, ['a', 'b']);
        expect(find.text('4313 likes'), findsOneWidget);
        expect(find.text('5133 likes'), findsOneWidget);
        expect(tester.getTopLeft(find.text('Book a')), top);
        expect(tester.getTopLeft(find.text('Book b')), bottom);
        expect(a.description, '0 likes');
        expect(b.description, '247 likes');
        await tester.tap(find.text('Book a'));
        await tester.pumpAndSettle();
        expect(taps, 1);
      },
    );
  }

  testWidgets(
    'ordinary lists, other sources and custom descriptions pass through',
    (tester) async {
      final requests = <String>[];
      final likes = PicacgRankingLikes(
        load: (id) async {
          requests.add(id);
          return const Res(11);
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                _tile(_book('a', '500 likes')),
                PicacgRanking(
                  likes: likes,
                  child: _tile(_book('b', '0 likes', 'another')),
                ),
                PicacgRanking(
                  likes: likes,
                  child: _tile(_book('c', 'Custom text')),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final value in ['500 likes', '0 likes', 'Custom text']) {
        expect(find.text(value), findsOneWidget);
      }
      expect(requests, isEmpty);
    },
  );

  testWidgets(
    'only visible tiles load, late answers cannot leak into recycled cells',
    (tester) async {
      final requests = <String>[];
      final pending = Completer<Res<int>>();
      final likes = PicacgRankingLikes(
        load: (id) async {
          requests.add(id);
          return id == 'a' ? pending.future : const Res(5);
        },
      );
      final controller = ScrollController();
      addTearDown(controller.dispose);
      Widget viewport(String id) => _wrap(
        likes,
        SizedBox(
          width: 320,
          height: 160,
          child: SingleChildScrollView(
            controller: controller,
            child: Column(
              children: [_tile(_book(id)), _tile(_book('offscreen'))],
            ),
          ),
        ),
      );
      await tester.pumpWidget(viewport('a'));
      await tester.pump();
      expect(requests, ['a']);
      await tester.pumpWidget(viewport('b'));
      await tester.pump();
      pending.complete(const Res(77));
      await tester.pumpAndSettle();
      expect(requests, ['a', 'b']);
      expect(find.text('77 likes'), findsNothing);
      expect(find.text('5 likes'), findsOneWidget);
      controller.jumpTo(160);
      await tester.pumpAndSettle();
      expect(requests, ['a', 'b', 'offscreen']);
      controller.jumpTo(0);
      await tester.pumpAndSettle();
      expect(requests.length, 3);
    },
  );

  testWidgets(
    'a failed lookup hides the stale count while a real zero is shown',
    (tester) async {
      final likes = PicacgRankingLikes(
        load: (id) async {
          if (id == 'b') throw Exception('network offline');
          return const Res(0);
        },
      );
      await tester.pumpWidget(
        _wrap(
          likes,
          Column(children: [_tile(_book('a')), _tile(_book('b', '101 likes'))]),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('0 likes'), findsOneWidget);
      expect(find.text('101 likes'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'duplicate reads share one request and obsolete queued work is skipped',
    () async {
      final requests = <String>[];
      final first = Completer<Res<int>>();
      final likes = PicacgRankingLikes(
        load: (id) {
          requests.add(id);
          return first.future;
        },
      );
      final received = Completer<int?>();
      final cancel = likes.watch('a', (_) => fail('removed listener'));
      likes.watch('a', received.complete);
      cancel();
      final hide = likes.watch('b', (_) => fail('hidden row'));
      hide();
      await Future<void>.delayed(Duration.zero);
      expect(requests, ['a']);
      first.complete(const Res(511));
      expect(await received.future, 511);
      await Future<void>.delayed(Duration.zero);
      expect(requests, ['a']);
    },
  );

  test(
    'success and failure caches expire, failures are retried on re-entry',
    () async {
      var now = DateTime.utc(2026);
      var calls = 0;
      final likes = PicacgRankingLikes(
        now: () => now,
        load: (id) async {
          calls++;
          return calls == 1 ? const Res.error('Offline') : Res(calls);
        },
      );
      Future<int?> read() {
        final result = Completer<int?>();
        likes.watch('book', result.complete);
        return result.future;
      }

      expect(await read(), isNull);
      expect(await read(), isNull);
      expect(calls, 1);
      now = now.add(const Duration(seconds: 31));
      expect(await read(), 2);
      expect(await read(), 2);
      now = now.add(const Duration(minutes: 6));
      expect(await read(), 3);
    },
  );
}
