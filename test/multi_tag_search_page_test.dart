import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/pages/multi_tag_search_page.dart';
import 'package:venera_netmatic/pages/search_page.dart';
import 'package:venera_netmatic/utils/opencc.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'package:venera_netmatic/utils/tags_translation.dart';
import 'package:venera_netmatic/utils/translations.dart';

class _FakeSource implements ComicSource {
  _FakeSource(this.searchPageData, {this.key = 'ui-multi'});

  @override
  final String key;

  @override
  String get name => key == 'ui-multi' ? 'UiSource' : key;

  @override
  final SearchPageData? searchPageData;

  @override
  TagSuggestionSelectFunc? get onTagSuggestionSelected => null;

  @override
  bool get enableTagsSuggestions => false;

  @override
  bool get enableTagsTranslate => false;

  @override
  Future<void> ensureInitialized() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Comic _comic(String id, List<String> tags) =>
    Comic('Comic $id', '', id, null, tags, '', 'ui-multi', null, null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  var empty = false;

  setUpAll(() async {
    AppTranslation.translations = {
      'zh_CN': <String, String>{},
      'zh_TW': <String, String>{},
    };
    await OpenCC.init();
    await TagsTranslation.readData();
    temp = await Directory.systemTemp.createTemp('multi-ui-');
    App.dataPath = temp.path;
    App.cachePath = temp.path;
    // 测试中不启动桌面窗口与云同步，只验证页面布局和搜索逻辑。
    App.isHeadless = true;
    // 测试中不等待请求间隔，失败重试也只等 1 毫秒。
    appdata.settings['sourceRequestInterval'] = 0;
    SourceRequestThrottle.instance.retryDelay = const Duration(milliseconds: 1);
    ComicSourceManager().add(
      _FakeSource(
        SearchPageData(null, (query, page, options) async {
          if (empty || page > 1 || query.contains(' ')) return const Res([]);
          return Res([
            _comic('1', ['其他', '連褲絲襪', '全彩']),
            _comic('2', ['連褲絲襪']),
          ]);
        }, null),
      ),
    );
    appdata.settings['searchSources'] = ['ui-multi'];
  });

  tearDownAll(() async {
    App.isHeadless = false;
    ComicSourceManager().remove('ui-multi');
    await temp.delete(recursive: true);
  });

  // 手机竖屏、平板和桌面窗口宽度下都应能正常布局。
  const sizes = [Size(320, 640), Size(768, 1024), Size(1280, 800)];

  for (final size in sizes) {
    testWidgets('preview settings at ${size.width.toInt()}px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: MultiTagScanSettingsView())),
      );
      expect(MultiTagSearchSettings.previewPages, 3);
      final ten = find.text('10 pages, up to 54 requests per source');
      await tester.scrollUntilVisible(
        ten,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('3 pages, up to 19 requests per source'), findsOneWidget);
      expect(find.text('5 pages, up to 29 requests per source'), findsOneWidget);
      await tester.ensureVisible(ten);
      await tester.runAsync(() async {
        await tester.tap(ten);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(MultiTagSearchSettings.previewPages, 10);
      expect(tester.takeException(), isNull);
      appdata.settings['multiTagPreviewPages'] = 3;
    });
  }

  testWidgets('multi-source preview stops after the configured pages', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final requests = <String, List<int>>{'ui-a': [], 'ui-b': []};
    for (final key in requests.keys) {
      ComicSourceManager().add(
        _FakeSource(
          // 只有单个标签的漫画，组合很稀有：每页都凑不满预览。
          SearchPageData(null, (query, page, options) async {
            requests[key]!.add(page);
            return Res([
              // 标题里不能带查询词，否则会按标题命中。
              _comic('${requests[key]!.length}', ['全彩']),
            ], subData: 1000);
          }, null),
          key: key,
        ),
      );
      addTearDown(() => ComicSourceManager().remove(key));
    }
    appdata.settings['searchSources'] = requests.keys.toList();
    addTearDown(() => appdata.settings['searchSources'] = ['ui-multi']);

    await tester.runAsync(() async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: MultiTagSearchResultPage(text: '連褲襪 全彩')),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pumpAndSettle();
    // 设置页标出的上限：3 页 × (组合查询 + 4 种写法) + 自动起点的 4 个估算请求。
    const limit = 19;
    for (final list in requests.values) {
      expect(list, isNotEmpty);
      expect(list.length, lessThanOrEqualTo(limit));
      expect(list.reduce((a, b) => a > b ? a : b), lessThanOrEqualTo(3));
    }
    expect(find.text('No matches yet. Tap to keep searching.'), findsNWidgets(2));
    expect(find.text('No comics match all tags'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  for (final size in sizes) {
    testWidgets('results page at ${size.width.toInt()}px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      empty = false;
      // 搜索历史写入使用真实文件 IO，需要在真实异步环境中完成。
      await tester.runAsync(() async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: MultiTagSearchResultPage(text: '連褲襪 全彩')),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
      expect(find.text('Comic 1'), findsOneWidget);
      // Comic 2 只符合“连裤袜”，列在部分符合中，并以黄色标记。
      expect(find.text('Comic 2'), findsOneWidget);
      expect(find.text('Partial match 1/2'), findsOneWidget);
      // 只有一个漫画源时直接显示分页结果，并显示扫描进度。
      expect(find.textContaining('matched'), findsWidgets);
      expect(appdata.searchHistory.first, '連褲襪 全彩');
      expect(tester.takeException(), isNull);

      await tester.tap(find.byIcon(Icons.tune));
      await tester.pumpAndSettle();
      expect(find.text('Queries per tag'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('synonym dialog at ${size.width.toInt()}px', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showMultiTagSynonymsDialog(context, '連褲襪'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Current search'), findsOneWidget);
      expect(find.text('连裤丝袜'), findsOneWidget);
      expect(find.text('Manage custom synonyms'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in sizes) {
    testWidgets('search page multi-tag mode at ${size.width.toInt()}px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      appdata.settings['defaultSearchTarget'] = '_multi_tag_';
      addTearDown(() => appdata.settings['defaultSearchTarget'] = null);
      await tester.pumpWidget(const MaterialApp(home: SearchPage()));
      await tester.pumpAndSettle();
      expect(find.text('Multi-tag Fuzzy Search'), findsOneWidget);
      // The options are one row until opened.
      expect(find.text('Matching'), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('multi-tag-options')));
      await tester.tap(find.byKey(const Key('multi-tag-options')));
      await tester.pumpAndSettle();
      expect(find.text('Matching'), findsOneWidget);
      expect(find.text('Queries per tag'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in sizes) {
    testWidgets('synonym manager add/edit/delete at ${size.width.toInt()}px', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      appdata.settings['multiTagSearchSynonyms'] = '';
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(body: MultiTagSynonymsManager()),
          ),
        );
      });
      await tester.pumpAndSettle();
      expect(find.text('No custom synonyms yet'), findsOneWidget);

      Future<void> submit(String text) async {
        await tester.enterText(find.byType(TextField).last, text);
        await tester.runAsync(() async {
          await tester.tap(find.text('Save'));
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pumpAndSettle();
      }

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      await submit('only-one');
      expect(find.text('Enter at least two words'), findsOneWidget);
      await submit('全彩, 彩漫, 彩页');
      expect(find.text('全彩 = 彩漫 = 彩页'), findsOneWidget);
      expect(MultiTagSearchSettings.customGroups, [
        ['全彩', '彩漫', '彩页'],
      ]);

      await tester.tap(find.byIcon(Icons.edit_outlined));
      await tester.pumpAndSettle();
      await submit('女仆, maid');
      expect(find.text('女仆 = maid'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.byIcon(Icons.delete_outline));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
      expect(find.text('No custom synonyms yet'), findsOneWidget);
      expect(appdata.settings['multiTagSearchSynonyms'], '');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('shows empty state when nothing matches', (tester) async {
    empty = true;
    await tester.runAsync(() async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: MultiTagSearchResultPage(text: '全彩 不存在')),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    expect(find.text('No comics match all tags'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  test('blank search history entries are ignored', () {
    appdata.addSearchHistory('   ');
    expect(appdata.searchHistory.where((e) => e.trim().isEmpty), isEmpty);
  });
}
