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
import 'package:venera_netmatic/utils/request_throttle.dart';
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
    // 测试中不等待请求间隔，失败重试也只等 1 毫秒。
    appdata.settings['sourceRequestInterval'] = 0;
    SourceRequestThrottle.instance.retryDelay = const Duration(milliseconds: 1);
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
      // 完整结果页与单源搜索结果页一样使用搜索栏。
      expect(find.textContaining('SourceB'), findsWidgets);
      expect(find.text('全彩 連褲絲襪'), findsWidgets);
      expect(find.text('Comic 0'), findsOneWidget);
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
    // 依次为：加筛选前的原始结果、自动模式比较当前列表与“連褲絲襪”的结果量
    // （当前列表读第一页；“連褲絲襪”的每种写法各读第一页，共 4 种，加总估算），
    // 之后按页扫描；返回上一页直接使用缓存，不再请求。
    expect(a.requested, [1, 1, 1, 1, 1, 1, 2, 3, 4, 5, 6]);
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
    // 估算：当前列表 1 次 +“連褲絲襪”4 种写法各 1 次，之后按页扫描。
    expect(a.requested, [1, 1, 1, 1, 1, 2, 3, 4, 5, 6]);
    expect(
      find.textContaining('Scanned all 6 pages, 30 matched'),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);
    await dispose(tester);
  });

  testWidgets('removing a filter reuses pages already fetched', (tester) async {
    appdata.settings['tagFilterStartStrategy'] = 'current';
    addTearDown(() => appdata.settings['tagFilterStartStrategy'] = 'auto');
    await pumpPage(tester, SearchResultPage(text: '全彩', sourceKey: a.key));
    await addFilter(tester, '連褲絲襪 -ntr');
    var before = a.requested.length;
    await tester.tap(find.byTooltip('Remove').last);
    await settle(tester);
    expect(find.text('連褲絲襪'), findsWidgets);
    expect(a.requested.length, before, reason: '修改筛选词后直接用已抓取的页重新筛选');
    await dispose(tester);
  });

  testWidgets('scanning pauses at the limit and continues on demand', (
    tester,
  ) async {
    appdata.settings['tagFilterStartStrategy'] = 'current';
    appdata.settings['tagFilterScanPages'] = 2;
    addTearDown(() {
      appdata.settings['tagFilterStartStrategy'] = 'auto';
      appdata.settings['tagFilterScanPages'] = 20;
    });
    a.pages = 10;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpPage(tester, SearchResultPage(text: '全彩', sourceKey: a.key));
    a.requested.clear();
    await addFilter(tester, '連褲絲襪');
    // 每次最多扫描 2 页：先显示已找到的 10 本，并提示暂停。
    expect(a.requested, [1, 2]);
    expect(find.text('Comic 0'), findsOneWidget);
    expect(find.textContaining('Paused after scanning 2 pages'), findsWidgets);
    expect(find.text('Continue scanning'), findsWidgets);
    await tester.tap(find.text('Continue scanning').first);
    await settle(tester);
    expect(a.requested, [1, 2, 3, 4]);
    // 第一页补满 20 本，暂停提示消失。
    expect(find.textContaining('Paused after scanning'), findsNothing);
    expect(find.textContaining('20 matched'), findsWidgets);
    expect(tester.takeException(), isNull);
    await dispose(tester);
  });

  testWidgets('input order starts the online search from the filter tag', (
    tester,
  ) async {
    appdata.settings['tagFilterStartStrategy'] = 'input';
    addTearDown(() => appdata.settings['tagFilterStartStrategy'] = 'auto');
    await pumpPage(
      tester,
      CategoryComicsPage(category: '全彩', categoryKey: '${a.key}-category'),
    );
    await addFilter(tester, '連褲絲襪');
    expect(find.textContaining('Searching from 連褲絲襪'), findsWidgets);
    expect(find.text('Comic 0'), findsOneWidget);
    expect(find.text('Comic 1'), findsNothing);
    expect(tester.takeException(), isNull);
    await dispose(tester);
  });

  for (final size in sizes) {
    testWidgets(
      'filter dialog keeps Confirm in place at ${size.width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await pumpPage(tester, SearchResultPage(text: '全彩', sourceKey: a.key));
        await tester.tap(find.byIcon(Icons.filter_alt_outlined).first);
        await tester.pumpAndSettle();
        var before = tester.getCenter(find.text('Confirm'));
        await tester.enterText(find.byType(TextField).last, '連褲絲襪 處女 -全彩');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(tester.getCenter(find.text('Confirm')), before);
        expect(find.text('Start from'), findsWidgets);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Confirm'));
        await settle(tester);
        await dispose(tester);
      },
    );

    testWidgets('scan settings page at ${size.width.toInt()}px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(() {
        appdata.settings['tagFilterScanPages'] = 20;
        appdata.settings['sourceRequestInterval'] = 0;
      });
      await pumpPage(tester, const MultiTagScanSettingsView());
      // 设置写入使用真实文件 IO，需要在真实异步环境中点击。
      Future<void> tapReal(String text) async {
        await tester.scrollUntilVisible(find.text(text), 100);
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -80));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(find.text(text));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pumpAndSettle();
      }

      await tapReal('50');
      expect(appdata.settings['tagFilterScanPages'], 50);
      await tapReal('0.8s');
      expect(appdata.settings['sourceRequestInterval'], 800);
      expect(
        SourceRequestThrottle.instance.interval,
        const Duration(milliseconds: 800),
      );
      expect(tester.takeException(), isNull);
      await dispose(tester);
    });
  }
}
