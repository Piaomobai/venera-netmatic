import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/utils/filtered_pager.dart';
import 'package:venera_netmatic/utils/multi_tag_search.dart';

const _t2s = {'連': '连', '褲': '裤', '襪': '袜', '絲': '丝'};

String _toS(String text) => text.split('').map((c) => _t2s[c] ?? c).join();

String _toT(String text) {
  var s2t = {for (var e in _t2s.entries) e.value: e.key};
  return text.split('').map((c) => s2t[c] ?? c).join();
}

MultiTagQueryExpander _expander() => MultiTagQueryExpander(
  toSimplified: _toS,
  toTraditional: _toT,
  tagData: const {
    'female': {'pantyhose': '连裤袜', 'stockings': '长筒袜'},
    'other': {'full color': '全彩'},
  },
  enableFuzzy: false,
);

Comic _comic(String id, [List<String>? tags]) =>
    Comic('Comic $id', '', id, null, tags, '', 'src', null, null);

/// 模拟一个按页读取的来源：[pages] 中每个元素是一页，超过时返回空页。
class _FakeSource {
  _FakeSource(this.pages, {this.reportMaxPage = true});

  final List<List<Comic>> pages;

  final bool reportMaxPage;

  final List<int> requested = [];

  /// 设置后，请求这一页会失败一次。
  int? failOnce;

  Future<Res<List<Comic>>> load(int page) async {
    requested.add(page);
    await Future<void>.delayed(Duration.zero);
    if (failOnce == page) {
      failOnce = null;
      return const Res(null, errorMessage: 'network');
    }
    var data = page <= pages.length ? pages[page - 1] : <Comic>[];
    return Res(data, subData: reportMaxPage ? pages.length : null);
  }
}

/// 用编号生成一页：编号能被 [every] 整除的漫画带有“连裤袜”标签。
List<Comic> _page(int start, int count, {int every = 2}) => [
  for (var i = start; i < start + count; i++)
    _comic('$i', i % every == 0 ? ['连裤袜', '全彩'] : ['全彩']),
];

LocalTagFilter _filter(List<String> terms) {
  var e = _expander();
  return LocalTagFilter(e.expandAll(terms), e.normalize);
}

void main() {
  group('FilteredPager', () {
    test('a preview scan limit is cumulative and does not pause', () async {
      var source = _FakeSource([
        for (var p = 0; p < 30; p++) _page(p * 10, 10, every: 1000),
      ]);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
        pageSize: 10,
      );
      await pager.loadPage(1, maxScannedPages: 3);
      expect(source.requested, [1, 2, 3]);
      expect(pager.paused, isFalse);
      expect(pager.exhausted, isFalse);

      // 预览重新读取时不会再发请求。
      await pager.loadPage(1, maxScannedPages: 3);
      expect(source.requested, [1, 2, 3]);

      // 调大页数后只补扫差额。
      await pager.loadPage(1, maxScannedPages: 5);
      expect(source.requested, [1, 2, 3, 4, 5]);

      // 打开完整结果页（不带限制）时从暂停位置接着扫描。
      await pager.loadPage(1);
      expect(source.requested.length, greaterThan(5));
      expect(source.requested[5], 6);
    });

    test(
      'fills fixed-size pages and only knows the total at the end',
      () async {
        // 5 个来源页，每页 10 本，其中一半符合 → 共 25 本，每页 10 本 → 3 页。
        var source = _FakeSource([
          for (var p = 0; p < 5; p++) _page(p * 10, 10),
        ]);
        var pager = FilteredPager(
          fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
          pageSize: 10,
        );
        var first = await pager.loadPage(1);
        expect(first.data.length, 10);
        expect(first.subData, isNull, reason: '来源未到底时总页数未知');
        expect(pager.totalPages, isNull);
        expect(source.requested, [1, 2]);

        var third = await pager.loadPage(3);
        expect(third.data.length, 5);
        expect(third.subData, 3);
        expect(pager.exhausted, isTrue);
        expect(pager.matched, 25);
        expect(pager.scannedPages, 5);
        // 已抓取的页直接从缓存读取，不再请求。
        var again = await pager.loadPage(2);
        expect(again.data.first.id, '20');
        expect(again.subData, 3);
        expect(source.requested, [1, 2, 3, 4, 5]);
      },
    );

    test('jumping to an unfetched page fetches everything before it', () async {
      var source = _FakeSource([
        for (var p = 0; p < 10; p++) _page(p * 10, 10, every: 1),
      ]);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
        pageSize: 20,
      );
      var page4 = await pager.loadPage(4);
      expect(page4.data.map((c) => c.id).first, '60');
      expect(page4.data.length, 20);
      expect(source.requested, [1, 2, 3, 4, 5, 6, 7, 8]);
      expect(pager.exhausted, isFalse);
    });

    test(
      'a page beyond the total is empty and reports the real total',
      () async {
        var source = _FakeSource([_page(0, 10), _page(10, 10)]);
        var pager = FilteredPager(
          fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
          pageSize: 4,
        );
        var res = await pager.loadPage(9);
        expect(res.success, isTrue);
        expect(res.data, isEmpty);
        expect(res.subData, 3); // 10 本，每页 4 本
      },
    );

    test('zero matches end with one empty page', () async {
      var source = _FakeSource([_page(0, 10, every: 1000)]);
      // 编号 0 能被 1000 整除，去掉它以确保完全没有符合的结果。
      source.pages[0].removeAt(0);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
      );
      var res = await pager.loadPage(1);
      expect(res.data, isEmpty);
      expect(res.subData, 1);
      expect(pager.exhausted, isTrue);
      expect(pager.matched, 0);
    });

    test('sources without maxPage stop at the first empty page', () async {
      var source = _FakeSource([
        _page(0, 4),
        _page(4, 4),
      ], reportMaxPage: false);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
      );
      var res = await pager.loadPage(1);
      expect(res.data.length, 4);
      expect(res.subData, 1);
      expect(source.requested, [1, 2, 3]);
    });

    test(
      'an error with nothing to show returns the error and can retry',
      () async {
        var source = _FakeSource([
          for (var p = 0; p < 4; p++) _page(p * 10, 10),
        ]);
        source.failOnce = 1;
        var pager = FilteredPager(
          fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
          pageSize: 10,
        );
        var res = await pager.loadPage(1);
        expect(res.error, isTrue);
        expect(pager.lastError, 'network');
        expect(pager.paused, isFalse);
        res = await pager.loadPage(1);
        expect(res.data.length, 10);
        expect(source.requested, [1, 1, 2]);
      },
    );

    test(
      'an error after partial results pauses and resumes in place',
      () async {
        var source = _FakeSource([
          for (var p = 0; p < 4; p++) _page(p * 10, 10),
        ]);
        source.failOnce = 2;
        var pager = FilteredPager(
          fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
          pageSize: 10,
        );
        var res = await pager.loadPage(1);
        // 已找到的 5 本先显示，暂停并提示稍后继续。
        expect(res.success, isTrue);
        expect(res.data.length, 5);
        expect(res.subData, isNull);
        expect(pager.pauseReason, FilterPauseReason.error);
        expect(pager.lastError, 'network');
        // 暂停时不会自动抓取。
        res = await pager.loadPage(2);
        expect(res.data, isEmpty);
        expect(source.requested, [1, 2]);
        pager.resume();
        expect(pager.resumeCount, 1);
        res = await pager.loadPage(1);
        expect(res.data.map((c) => c.id).toSet().length, 10);
        expect(source.requested, [1, 2, 2]);
        expect(pager.lastError, isNull);
      },
    );

    test('duplicates across source pages are removed', () async {
      var source = _FakeSource([_page(0, 4, every: 1), _page(2, 4, every: 1)]);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
      );
      var res = await pager.loadPage(1);
      expect(res.data.map((c) => c.id), ['0', '1', '2', '3', '4', '5']);
    });

    test('pauses after the scan limit and continues on resume', () async {
      var source = _FakeSource([
        _page(0, 10, every: 1),
        for (var p = 1; p < 50; p++)
          [
            for (var i = 0; i < 5; i++) _comic('$p-$i', ['全彩']),
          ],
        [
          _comic('last', ['連褲絲襪']),
        ],
      ]);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
        scanLimit: 3,
      );
      var res = await pager.loadPage(1);
      expect(res.data.length, 10);
      expect(res.subData, isNull, reason: '暂停不等于到底');
      expect(pager.pauseReason, FilterPauseReason.scanLimit);
      expect(pager.exhausted, isFalse);
      expect(source.requested, [1, 2, 3]);
      pager.resume();
      res = await pager.loadPage(1);
      expect(source.requested, [1, 2, 3, 4, 5, 6]);
      expect(pager.paused, isTrue);
      expect(pager.scannedPages, 6);
    });

    test('stop pauses after the current request', () async {
      var source = _FakeSource([
        for (var p = 0; p < 10; p++)
          [
            _comic('$p', ['全彩']),
          ],
      ]);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
      );
      var future = pager.loadPage(1);
      await Future<void>.delayed(Duration.zero);
      pager.stop();
      var res = await future;
      expect(res.data, isEmpty);
      expect(pager.pauseReason, FilterPauseReason.user);
      expect(source.requested.length, lessThanOrEqualTo(2));
    });

    test('collects partial matches sorted by matched tags', () async {
      var source = _FakeSource([
        [
          _comic('a', ['全彩']),
          _comic('b', ['全彩', '连裤袜']),
          _comic('c', ['连裤袜', 'ntr']),
          _comic('d', ['其他']),
        ],
      ]);
      var filter = _filter(['全彩', '連褲襪', '長筒袜', '-ntr']);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, filter),
        termCount: filter.positiveCount,
      );
      var res = await pager.loadPage(1);
      expect(res.data, isEmpty);
      expect(pager.termCount, 3);
      var partial = pager.partialResults;
      // 被排除的 c 与完全不符合的 d 不列入。
      expect(partial.map((e) => e.$1.id), ['b', 'a']);
      expect(partial.map((e) => e.$2), [2, 1]);
    });

    test('itemsForPage shows what has been found so far', () async {
      var source = _FakeSource([_page(0, 10), _page(10, 10)]);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
        pageSize: 4,
      );
      await pager.loadPage(1);
      expect(pager.itemsForPage(1).length, 4);
      expect(pager.itemsForPage(2).length, 1);
      expect(pager.itemsForPage(3), isEmpty);
    });

    test('stops at once when the source list has no tags', () async {
      var source = _FakeSource([
        for (var p = 0; p < 5; p++)
          [for (var i = 0; i < 5; i++) _comic('$p-$i')],
      ]);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
      );
      var res = await pager.loadPage(1);
      expect(res.data, isEmpty);
      expect(res.subData, 1);
      expect(pager.noTagInfo, isTrue);
      expect(pager.unverified, 5);
      expect(source.requested, [1]);
    });

    test('concurrent loads run in order without duplicate requests', () async {
      var source = _FakeSource([for (var p = 0; p < 6; p++) _page(p * 10, 10)]);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
        pageSize: 5,
      );
      var results = await Future.wait([
        pager.loadPage(2),
        pager.loadPage(1),
        pager.loadPage(3),
      ]);
      expect(results[1].data.first.id, '0');
      expect(results[0].data.first.id, '10');
      expect(results[2].data.first.id, '20');
      expect(source.requested, [1, 2, 3]);
    });

    test('cancel stops fetching and calls onCancel', () async {
      var source = _FakeSource([for (var p = 0; p < 5; p++) _page(p * 10, 10)]);
      var cancelled = false;
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
        pageSize: 100,
      )..onCancel = () => cancelled = true;
      var future = pager.loadPage(1);
      pager.cancel();
      var res = await future;
      expect(cancelled, isTrue);
      expect(res.error, isTrue);
      expect(source.requested.length, lessThanOrEqualTo(1));
    });

    test('notifies listeners while scanning', () async {
      var source = _FakeSource([_page(0, 10), _page(10, 10)]);
      var pager = FilteredPager(
        fetch: filteredFetchFromPages(source.load, _filter(['連褲襪'])),
      );
      var states = <bool>[];
      pager.addListener(() => states.add(pager.loading));
      await pager.loadPage(1);
      expect(states, contains(true));
      expect(states.last, isFalse);
      pager.dispose();
    });
  });

  group('LocalTagFilter', () {
    test('requires all tags, removes excluded ones and highlights', () {
      var filter = _filter(['連褲襪', '-ntr']);
      expect(filter.test(_comic('1', ['连裤袜', '全彩'])), isTrue);
      expect(filter.test(_comic('2', ['female:pantyhose'])), isTrue);
      expect(filter.test(_comic('3', ['全彩'])), isFalse);
      expect(filter.test(_comic('4', ['连裤袜', 'NTR'])), isFalse);
      expect(filter.test(_comic('5')), isNull);
      expect(filter.highlight('連褲襪'), isTrue);
      expect(filter.highlight('全彩'), isFalse);
      var r = filter.apply([
        _comic('1', ['连裤袜']),
        _comic('2'),
        _comic('3', ['全彩']),
      ], hasMore: true);
      expect(r.items.map((c) => c.id), ['1']);
      expect(r.rawCount, 3);
      expect(r.unverified, 1);
      expect(r.untagged, 1);
    });
  });

  group('filteredFetchFromPages', () {
    test('uses maxPage to decide whether more pages exist', () async {
      var source = _FakeSource([_page(0, 2), _page(2, 2)]);
      var fetch = filteredFetchFromPages(source.load, _filter(['全彩']));
      expect((await fetch(1)).data.hasMore, isTrue);
      expect((await fetch(2)).data.hasMore, isFalse);
    });
  });

  group('checkTagFilterTerms', () {
    List<TagFilterCheck> check(
      List<String> input, {
      List<String> base = const ['female:pantyhose'],
      List<String> existing = const [],
    }) => checkTagFilterTerms(
      baseTerms: base,
      existing: existing,
      input: input,
      expander: _expander(),
    );

    test('accepts new tags', () {
      var r = check(['全彩', '-ntr']);
      expect(r.every((c) => c.ok), isTrue);
    });

    test('rejects the current tag in another script or language', () {
      var r = check(['連褲襪']);
      expect(r.single.issue, TagFilterIssue.sameAsBase);
      expect(r.single.other, 'female:pantyhose');
    });

    test('rejects excluding the current tag or category', () {
      var r = check(['-连裤袜']);
      expect(r.single.issue, TagFilterIssue.excludesBase);
      var c = check(['-全彩'], base: ['全彩']);
      expect(c.single.issue, TagFilterIssue.excludesBase);
    });

    test('rejects duplicates and contradictions', () {
      var r = check(['full color', '-全彩', '長筒襪'], existing: ['全彩']);
      expect(r[0].issue, TagFilterIssue.duplicate);
      expect(r[1].issue, TagFilterIssue.contradicts);
      expect(r[2].ok, isTrue);
      // 同一次输入中先出现的词也参与检查。
      var s = check(['长筒袜', 'stockings']);
      expect(s[0].ok, isTrue);
      expect(s[1].issue, TagFilterIssue.duplicate);
    });
  });

  group('PartialMatchCounter', () {
    // 在“全彩”分类中追加筛选“连裤袜 长筒袜”。
    PartialMatchCounter counter() {
      var e = _expander();
      return PartialMatchCounter(
        baseGroups: e.expandAll(['全彩']),
        filterGroups: e.expandAll(['連褲襪', '长筒袜']),
        normalize: e.normalize,
      );
    }

    test('counts the current category in the total', () {
      expect(counter().total, 3);
    });

    test('starting from the current list counts the category as met', () async {
      var c = counter();
      var source = _FakeSource([
        [
          _comic('b', ['全彩', '连裤袜']),
          _comic('x', ['全彩']),
        ],
      ]);
      var filter = LocalTagFilter(c.filterGroups, c.normalize);
      var pager = FilteredPager(
        fetch: c.wrap(
          filteredFetchFromPages(source.load, filter),
          baseFromList: true,
        ),
        termCount: c.total,
      );
      await pager.loadPage(1);
      var partial = pager.partialResults;
      // 只缺“长筒袜”：2/3。只有分类本身的 x 不列入。
      expect(partial.map((e) => e.$1.id), ['b']);
      expect(partial.single.$2, 2);
      expect(pager.termCount, 3);
    });

    test('starting from a filter tag checks the category locally', () async {
      var c = counter();
      // 改从追加标签搜索时，来源的计数包含分类，且可能列入只命中分类的漫画。
      Future<Res<FilteredFetchResult>> searched(int page) async => Res(
        FilteredFetchResult(
          items: const [],
          rawCount: 3,
          hasMore: false,
          partial: [
            (_comic('b', ['全彩', '连裤袜']), 2),
            (_comic('y', ['连裤袜']), 1),
            (_comic('x', ['全彩']), 1),
          ],
        ),
      );
      var pager = FilteredPager(
        fetch: c.wrap(searched, baseFromList: false),
        termCount: c.total,
      );
      await pager.loadPage(1);
      var partial = pager.partialResults;
      expect(partial.map((e) => e.$1.id), ['b', 'y']);
      expect(partial.map((e) => e.$2), [2, 1]);
    });

    test('the same comic gets the same count with either start', () {
      var c = counter();
      var comic = _comic('b', ['全彩', '連褲襪']);
      expect(
        c.count(comic, baseFromList: true),
        c.count(comic, baseFromList: false),
      );
    });
  });
}
