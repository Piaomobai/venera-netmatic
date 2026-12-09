import 'dart:collection';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/pages/category_comics_page.dart';
import 'package:venera_netmatic/pages/multi_tag_search_page.dart';
import 'package:venera_netmatic/pages/search_result_page.dart';
import 'package:venera_netmatic/utils/opencc.dart';
import 'package:venera_netmatic/utils/tags_translation.dart';
import 'package:venera_netmatic/utils/translations.dart';

/// 每个来源页 10 本，偶数编号带“連褲絲襪”标签，共 [pages] 页。
List<Comic> _sourcePage(String sourceKey, int page, int pages) {
  if (page > pages) return const [];
  return [
    for (var i = 0; i < 10; i++)
      Comic(
        'Comic ${(page - 1) * 10 + i}',
        '',
        '${(page - 1) * 10 + i}',
        null,
        i.isEven ? ['全彩', '連褲絲襪'] : ['全彩'],
        '',
        sourceKey,
        null,
        null,
      ),
  ];
}

class _FakeSource implements ComicSource {
  _FakeSource(this.key, this.name, {this.pages = 6});

  @override
  final String key;

  @override
  final String name;

  int pages;

  bool withTags = true;

  final List<int> requested = [];

  Future<Res<List<Comic>>> _load(int page) async {
    requested.add(page);
    var data = _sourcePage(key, page, pages);
    if (!withTags) {
      data = [
        for (var c in data)
          Comic(c.title, '', c.id, null, null, '', key, null, null),
      ];
    }
    return Res(data, subData: pages);
  }

  @override
  SearchPageData? get searchPageData =>
      SearchPageData(null, (query, page, options) => _load(page), null);

  @override
  CategoryData? get categoryData => CategoryData(
    title: name,
    categories: const [],
    enableRankingPage: false,
    key: '$key-category',
  );

  @override
  CategoryComicsData? get categoryComicsData => CategoryComicsData(
    options: [
      CategoryComicsOptions(
        'Sort',
        LinkedHashMap.of({'new': 'Newest', 'hot': 'Popular'}),
        const [],
        null,
      ),
    ],
    load: (category, param, options, page) => _load(page),
  );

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

void _ignoreCoverErrors() {
  final original = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.library == 'image resource service') return;
    original?.call(details);
  };
  addTearDown(() => FlutterError.onError = original);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  final a = _FakeSource('filter-a', 'SourceA');
  final b = _FakeSource('filter-b', 'SourceB', pages: 1);

  setUpAll(() async {
    AppTranslation.translations = {
      'zh_CN': <String, String>{},
      'zh_TW': <String, String>{},
    };
    await OpenCC.init();
    await TagsTranslation.readData();
    temp = await Directory.systemTemp.createTemp('tag-filter-');
    App.dataPath = temp.path;
    App.isHeadless = true;
    ComicSourceManager().add(a);
    ComicSourceManager().add(b);
    appdata.settings['comicListDisplayMode'] = 'paging';
  });

  tearDownAll(() async {
    App.isHeadless = false;
    ComicSourceManager().remove(a.key);
    ComicSourceManager().remove(b.key);
    await temp.delete(recursive: true);
  });

  setUp(() {
    a.pages = 6;
    a.withTags = true;
    a.requested.clear();
    appdata.settings['searchSources'] = [a.key];
  });

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    _ignoreCoverErrors();
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: Scaffold(body: page),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
  }

  /// 在真实异步环境中等待分页器抓取完成。
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
  }

  Future<void> addFilter(WidgetTester tester, String text) async {
    await tester.tap(find.byIcon(Icons.filter_alt_outlined).first);
    await tester.pumpAndSettle();
    expect(find.text('Filter by tags'), findsWidgets);
    await tester.enterText(find.byType(TextField).last, text);
    await tester.tap(find.text('Confirm'));
    await settle(tester);
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  const sizes = [Size(320, 640), Size(768, 1024), Size(1280, 800)];

  for (final size in sizes) {
    testWidgets('tag page filter at ${size.width.toInt()}px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpPage(tester, SearchResultPage(text: '全彩', sourceKey: a.key));
      expect(find.text('Comic 1'), findsOneWidget);
      await addFilter(tester, '連褲絲襪');
      expect(find.text('連褲絲襪'), findsWidgets);
      expect(find.text('Comic 0'), findsOneWidget);
      expect(find.text('Comic 1'), findsNothing);
      // 20 本一页，来源还没到底，总页数未知。
      expect(find.text('Page 1 / ?'), findsWidgets);
      expect(find.byIcon(Icons.filter_alt), findsWidgets);
      expect(tester.takeException(), isNull);
      await dispose(tester);
    });

    testWidgets('category page filter at ${size.width.toInt()}px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpPage(
        tester,
        CategoryComicsPage(category: '全彩', categoryKey: '${a.key}-category'),
      );
      expect(find.text('Comic 1'), findsOneWidget);
      await addFilter(tester, '連褲絲襪');
      expect(find.text('Comic 0'), findsOneWidget);
      expect(find.text('Comic 1'), findsNothing);
      // 原有的排序选项仍然显示。
      expect(find.text('Newest'), findsWidgets);
      expect(tester.takeException(), isNull);
      await dispose(tester);
    });

    testWidgets('aggregated multi-tag results at ${size.width.toInt()}px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      appdata.settings['searchSources'] = [a.key, b.key];
      await pumpPage(tester, const MultiTagSearchResultPage(text: '全彩 連褲絲襪'));
      await settle(tester);
      // 每个漫画源一行预览。
      expect(find.text('SourceA'), findsOneWidget);
      expect(find.text('SourceB'), findsOneWidget);
      expect(find.text('Comic 0'), findsWidgets);
      expect(tester.takeException(), isNull);
      // 点进某个漫画源查看分页结果。
      await tester.tap(find.text('SourceB'));
      await settle(tester);
      expect(find.text('SourceB'), findsWidgets);
      expect(find.text('Comic 0'), findsOneWidget);
      expect(find.text('Comic 1'), findsNothing);
      expect(tester.takeException(), isNull);
      await dispose(tester);
    });
  }

  testWidgets('next is disabled at the end and the total appears', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpPage(tester, SearchResultPage(text: '全彩', sourceKey: a.key));
    await addFilter(tester, '連褲絲襪');
    expect(find.text('Page 1 / ?'), findsWidgets);
    await tester.tap(find.text('Next').first);
    await settle(tester);
    // 6 个来源页共 30 本符合，每页 20 本 → 2 页。
    expect(find.text('Page 2 / 2'), findsWidgets);
    expect(find.text('Comic 40'), findsOneWidget);
    var next = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Next').first,
        matching: find.byType(FilledButton),
      ),
    );
    expect(next.onPressed, isNull);
    await tester.tap(find.text('Back').first);
    await settle(tester);
    expect(find.text('Page 1 / 2'), findsWidgets);
    // 第一个 1 来自加筛选前的原始结果；返回上一页直接使用缓存，不再请求。
    expect(a.requested, [1, 1, 2, 3, 4, 5, 6]);
    await dispose(tester);
  });

  testWidgets('jumping past the end lands on the last page', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpPage(tester, SearchResultPage(text: '全彩', sourceKey: a.key));
    await addFilter(tester, '連褲絲襪');
    await tester.tap(find.text('Page 1 / ?').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '9');
    await tester.tap(find.text('Jump'));
    await settle(tester);
    expect(find.text('Page 2 / 2'), findsWidgets);
    expect(find.text('Comic 40'), findsOneWidget);
    // 总页数确定后，超出范围的页码会被拒绝。
    await tester.tap(find.text('Page 2 / 2').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '3');
    await tester.tap(find.text('Jump'));
    await tester.pumpAndSettle();
    expect(find.text('Page 2 / 2'), findsWidgets);
    expect(tester.takeException(), isNull);
    await dispose(tester);
  });

  testWidgets('zero matches show the empty state without a page selector', (
    tester,
  ) async {
    a.pages = 2;
    await pumpPage(tester, SearchResultPage(text: '全彩', sourceKey: a.key));
    await addFilter(tester, '不存在的標籤');
    expect(find.text('No comics match all tags'), findsOneWidget);
    expect(find.textContaining('Page 1'), findsNothing);
    expect(find.text('Use Multi-tag Fuzzy Search'), findsOneWidget);
    await dispose(tester);
  });

  testWidgets('sources without tags explain why filtering stops', (
    tester,
  ) async {
    a.withTags = false;
    await pumpPage(tester, SearchResultPage(text: '全彩', sourceKey: a.key));
    await addFilter(tester, '連褲絲襪');
    expect(
      find.text("This source's list has no tag info, so it cannot be filtered"),
      findsWidgets,
    );
    expect(a.requested.where((p) => p == 2), isEmpty);
    await dispose(tester);
  });

  testWidgets('conflicting filters are rejected with a reason', (tester) async {
    await pumpPage(tester, SearchResultPage(text: '全彩', sourceKey: a.key));
    await tester.tap(find.byIcon(Icons.filter_alt_outlined).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '-全彩 連褲絲襪');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      find.text('@tag would exclude the current tag or category @other'),
      findsNothing,
    );
    expect(
      find.textContaining('would exclude the current tag or category'),
      findsOneWidget,
    );
    // 可接受的词仍然加入。
    expect(find.text('連褲絲襪'), findsWidgets);
    await tester.tap(find.text('Confirm'));
    await settle(tester);
    expect(find.text('Comic 1'), findsNothing);
    // 移除筛选标签后恢复原来的结果。
    await tester.tap(find.byTooltip('Remove').first);
    await settle(tester);
    expect(find.text('Comic 1'), findsOneWidget);
    expect(find.byIcon(Icons.filter_alt_outlined), findsWidgets);
    await dispose(tester);
  });

  testWidgets('continuous mode keeps loading until the source ends', (
    tester,
  ) async {
    appdata.settings['comicListDisplayMode'] = 'continuous';
    addTearDown(() => appdata.settings['comicListDisplayMode'] = 'paging');
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpPage(tester, SearchResultPage(text: '全彩', sourceKey: a.key));
    a.requested.clear();
    await addFilter(tester, '連褲絲襪');
    for (var i = 0; i < 20 && find.text('Comic 58').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
      await settle(tester);
    }
    expect(find.text('Comic 58'), findsOneWidget);
    expect(a.requested, [1, 2, 3, 4, 5, 6]);
    expect(
      find.textContaining('Scanned all 6 pages, 30 matched'),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);
    await dispose(tester);
  });
}
