import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/pages/aggregated_search_page.dart';
import 'package:venera_netmatic/pages/categories_page.dart';
import 'package:venera_netmatic/pages/multi_tag_search_page.dart';
import 'package:venera_netmatic/pages/search_result_page.dart';
import 'package:venera_netmatic/pages/tag_filter.dart';
import 'package:venera_netmatic/utils/opencc.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'package:venera_netmatic/utils/tags_translation.dart';
import 'package:venera_netmatic/utils/translations.dart';

/// 每个来源页 10 本，只有第一本带“连裤袜”标签，共 1000 页。
class _SparseSource implements ComicSource {
  _SparseSource(this.key);

  @override
  final String key;

  @override
  String get name => key;

  final List<String> queries = [];

  Completer<void>? gate;

  Future<Res<List<Comic>>> _load(String query, int page) async {
    queries.add('$query#$page');
    if (query != '全彩') await gate?.future;
    return Res([
      for (var i = 0; i < 10; i++)
        Comic(
          'Comic ${page * 10 + i}',
          '',
          '${page * 10 + i}',
          null,
          i == 0 ? ['全彩', '连裤袜'] : ['全彩'],
          '',
          key,
          null,
          null,
        ),
    ], subData: query == '全彩' ? 1000 : 5);
  }

  @override
  SearchPageData? get searchPageData =>
      SearchPageData(null, (query, page, options) => _load(query, page), null);

  @override
  CategoryData? get categoryData => null;

  @override
  TagSuggestionSelectFunc? get onTagSuggestionSelected => null;

  @override
  bool get enableTagsSuggestions => false;

  @override
  bool get enableTagsTranslate => false;

  @override
  Map<String, Map<String, String>>? get translations => null;

  @override
  Future<void> ensureInitialized() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  final source = _SparseSource('edge-sparse');

  setUpAll(() async {
    AppTranslation.translations = {
      'zh_CN': <String, String>{},
      'zh_TW': <String, String>{},
    };
    await OpenCC.init();
    await TagsTranslation.readData();
    temp = await Directory.systemTemp.createTemp('search-edge-');
    App.dataPath = temp.path;
    App.cachePath = temp.path;
    App.isHeadless = true;
    appdata.settings['sourceRequestInterval'] = 0;
    SourceRequestThrottle.instance.retryDelay = const Duration(milliseconds: 1);
    ComicSourceManager().add(source);
  });

  tearDownAll(() async {
    App.isHeadless = false;
    ComicSourceManager().remove(source.key);
    await temp.delete(recursive: true);
  });

  setUp(() {
    source.gate = null;
    source.queries.clear();
    appdata.settings['comicListDisplayMode'] = 'paging';
    appdata.settings['tagFilterStartStrategy'] = 'current';
    appdata.settings['tagFilterScanPages'] = 2;
  });

  Future<void> pumpFrames(WidgetTester tester, [int n = 30]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('a paused scan does not keep turning pages in continuous mode', (
    tester,
  ) async {
    appdata.settings['comicListDisplayMode'] = 'continuous';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchResultPage(text: '全彩', sourceKey: source.key),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Filter by tags'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '连裤袜');
    await tester.tap(find.text('Confirm'));
    await pumpFrames(tester);
    expect(find.textContaining('Paused after scanning'), findsOneWidget);
    var pager = tester
        .widget<FilteredComicList>(find.byType(FilteredComicList))
        .pager;
    var page = pager.lastRequestedPage;
    await pumpFrames(tester);
    expect(pager.lastRequestedPage, page, reason: 'no more pages while paused');
    expect(page, lessThanOrEqualTo(2));
    var requests = source.queries.length;
    await tester.tap(find.text('Continue scanning').first);
    await pumpFrames(tester);
    expect(source.queries.length, greaterThan(requests), reason: 'resumes');
    await tester.pumpWidget(const SizedBox());
    await pumpFrames(tester, 5);
  });

  testWidgets('switching source in search settings works without options', (
    tester,
  ) async {
    var other = _SparseSource('edge-other');
    ComicSourceManager().add(other);
    addTearDown(() => ComicSourceManager().remove(other.key));
    appdata.settings['searchSources'] = [source.key, other.key];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchResultPage(text: '全彩', sourceKey: source.key),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('edge-other'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(other.queries, isNotEmpty);
  });

  testWidgets('leaving a multi-tag search stops the rarity estimate', (
    tester,
  ) async {
    appdata.settings['searchSources'] = [source.key];
    appdata.settings['multiTagStartStrategy'] = 'auto';
    source.gate = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MultiTagSearchResultPage(
            text: '连裤袜 女仆 眼镜',
            sources: [source.key],
          ),
        ),
      ),
    );
    await pumpFrames(tester, 3);
    expect(source.queries, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    source.gate!.complete();
    await pumpFrames(tester);
    expect(source.queries, hasLength(1), reason: source.queries.join(', '));
    source.gate = null;
  });

  testWidgets('leaving a filtered tag page stops the rarity estimate', (
    tester,
  ) async {
    appdata.settings['tagFilterStartStrategy'] = 'auto';
    appdata.settings['tagFilterScanPages'] = 20;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchResultPage(text: '全彩', sourceKey: source.key),
        ),
      ),
    );
    await tester.pumpAndSettle();
    source.queries.clear();
    source.gate = Completer<void>();
    await tester.tap(find.byTooltip('Filter by tags'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '连裤袜 女仆');
    await tester.tap(find.text('Confirm'));
    await pumpFrames(tester, 3);
    var sent = source.queries.length;
    await tester.pumpWidget(const SizedBox());
    source.gate!.complete();
    await pumpFrames(tester);
    // The request already sent may finish; nothing new may follow it.
    expect(source.queries.length, lessThanOrEqualTo(sent + 1),
        reason: source.queries.join(', '));
    source.gate = null;
  });

  testWidgets('Stop during the rarity estimate pauses instead of failing', (
    tester,
  ) async {
    appdata.settings['tagFilterStartStrategy'] = 'auto';
    appdata.settings['tagFilterScanPages'] = 20;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchResultPage(text: '全彩', sourceKey: source.key),
        ),
      ),
    );
    await tester.pumpAndSettle();
    source.gate = Completer<void>();
    await tester.tap(find.byTooltip('Filter by tags'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '连裤袜 女仆');
    await tester.tap(find.text('Confirm'));
    await pumpFrames(tester, 3);
    await tester.tap(find.text('Stop'));
    source.gate!.complete();
    await pumpFrames(tester);
    expect(find.textContaining('Cancelled'), findsNothing);
    expect(find.textContaining('Stopped after'), findsOneWidget);
    await tester.tap(find.text('Continue scanning').first);
    await pumpFrames(tester, 60);
    // The estimate is redone, so the scan still starts from a filter tag.
    expect(find.textContaining('Searching from'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await pumpFrames(tester, 5);
  });

  testWidgets('a contradictory multi-tag search sends nothing', (tester) async {
    appdata.settings['searchSources'] = [source.key];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MultiTagSearchResultPage(
            text: '连裤袜 -连裤袜',
            sources: [source.key],
          ),
        ),
      ),
    );
    await pumpFrames(tester, 5);
    expect(source.queries, isEmpty);
    expect(find.textContaining('contradicts'), findsOneWidget);
  });

  testWidgets('aggregated search is remembered in the history', (tester) async {
    appdata.settings['searchSources'] = [source.key];
    appdata.searchHistory.clear();
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: AggregatedSearchPage(keyword: '眼镜')),
      ),
    );
    await pumpFrames(tester, 5);
    expect(appdata.searchHistory, ['眼镜']);
  });

  testWidgets('categories of a removed source do not break the tabs', (
    tester,
  ) async {
    var withCategory = _CategorySource('edge-category');
    ComicSourceManager().add(withCategory);
    addTearDown(() => ComicSourceManager().remove(withCategory.key));
    appdata.settings['categories'] = ['gone', 'edge-category-data'];
    await tester.pumpWidget(const MaterialApp(home: CategoriesPage()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Edge category'), findsOneWidget);
  });
}

class _CategorySource extends _SparseSource {
  _CategorySource(super.key);

  @override
  CategoryData? get categoryData => CategoryData(
    title: 'Edge category',
    categories: const [],
    enableRankingPage: false,
    key: '$key-data',
  );
}
