import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/utils/multi_tag_search.dart';

const _t2s = {'連': '连', '褲': '裤', '襪': '袜', '絲': '丝', '彩': '彩'};

String _toS(String text) => text.split('').map((c) => _t2s[c] ?? c).join();

String _toT(String text) {
  var s2t = {for (var e in _t2s.entries) e.value: e.key};
  return text.split('').map((c) => s2t[c] ?? c).join();
}

MultiTagQueryExpander _expander({bool fuzzy = true}) => MultiTagQueryExpander(
  toSimplified: _toS,
  toTraditional: _toT,
  tagData: const {
    'female': {'pantyhose': '连裤袜', 'tights': '厚连裤袜', 'stockings': '长筒袜'},
    'other': {'full color': '全彩'},
    'artist': {'somebody': '某画师'},
  },
  enableFuzzy: fuzzy,
);

Comic _comic(String id, {List<String>? tags, String title = 't'}) =>
    Comic(title, '', id, null, tags, '', 'src', null, null);

void main() {
  group('splitMultiTagInput', () {
    test('splits by common separators and keeps quoted phrases', () {
      expect(splitMultiTagInput('全彩 連褲襪，"full color"、-ntr 全彩'), [
        '全彩',
        '連褲襪',
        'full color',
        '-ntr',
      ]);
    });
  });

  group('MultiTagQueryExpander', () {
    test('expands traditional input with script, synonyms and tags', () {
      var g = _expander().expand('連褲襪');
      var texts = g.variants.map((e) => e.text).toList();
      expect(texts.first, '連褲襪');
      expect(texts, contains('连裤袜'));
      expect(texts, contains('连裤丝袜'));
      expect(texts, contains('連褲絲襪'));
      expect(
        g.variants.map((e) => e.tagRef).whereType<MultiTagRef>(),
        contains(const MultiTagRef('female', 'pantyhose')),
      );
      expect(g.matchKeys, containsAll(['连裤袜', '连裤丝袜', 'pantyhose']));
    });

    test('fuzzy matching adds tags containing the keyword', () {
      var g = _expander().expand('连裤');
      var refs = g.variants.map((e) => e.tagRef).whereType<MultiTagRef>();
      expect(refs, contains(const MultiTagRef('female', 'pantyhose')));
      expect(refs, contains(const MultiTagRef('female', 'tights')));
      var noFuzzy = _expander(fuzzy: false).expand('连裤');
      expect(noFuzzy.variants.where((e) => e.tagRef != null), isEmpty);
    });

    test('custom synonyms and excluded terms', () {
      var e = MultiTagQueryExpander(
        toSimplified: _toS,
        toTraditional: _toT,
        synonyms: parseCustomSynonyms('# comment\nfoo, bar = baz\nsingle'),
      );
      var g = e.expand('-foo');
      expect(g.excluded, isTrue);
      expect(g.input, 'foo');
      expect(g.matchKeys, containsAll(['foo', 'bar', 'baz']));
    });
  });

  group('planQueriesForSource', () {
    test('combined query first, then primary expansions within budget', () {
      var groups = _expander().expandAll(['連褲襪', '全彩']);
      var plain = MultiTagSourceAdapter(
        key: 'a',
        name: 'A',
        search: (_, _) async => const Res([]),
      );
      var plan = planQueriesForSource(
        plain,
        groups,
        const MultiTagSearchOptions(maxQueriesPerTerm: 3),
      );
      expect(plan.first.combined, isTrue);
      expect(plan.first.keyword, '連褲襪 全彩');
      expect(plan.skip(1).map((e) => e.keyword), ['連褲襪', '连裤袜', '连裤丝袜']);

      var tagged = MultiTagSourceAdapter(
        key: 'b',
        name: 'B',
        formatTag: (ref) => '${ref.namespace}:"${ref.tag}\$"',
        search: (_, _) async => const Res([]),
      );
      var plan2 = planQueriesForSource(
        tagged,
        groups,
        const MultiTagSearchOptions(maxQueriesPerTerm: 2),
      );
      expect(plan2.first.keyword, r'female:"pantyhose$" other:"full color$"');
      expect(plan2[1].keyword, r'female:"pantyhose$"');
    });
  });

  group('MultiTagSearchRunner', () {
    test(
      'filters by other tags, excludes, dedupes and limits concurrency',
      () async {
        var groups = _expander(fuzzy: false).expandAll(['連褲襪', '全彩', '-ntr']);
        var running = 0;
        var peak = 0;
        var requested = <String>[];
        Future<Res<List<Comic>>> search(String keyword, int page) async {
          requested.add(keyword);
          running++;
          peak = running > peak ? running : peak;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          running--;
          if (keyword.contains(' ')) return const Res([]); // 组合查询无结果
          return Res([
            _comic('1', tags: ['連褲絲襪', '全彩']),
            _comic('2', tags: ['連褲絲襪']),
            _comic('3', tags: ['连裤袜', 'full color', 'NTR']),
            _comic('4'), // 无标签，无法校验
            _comic('5', title: '[全彩] 标题', tags: ['pantyhose']),
          ]);
        }

        var sources = [
          for (var k in ['a', 'b', 'c'])
            MultiTagSourceAdapter(key: k, name: k, search: search),
        ];
        var runner = MultiTagSearchRunner(
          sources: sources,
          groups: groups,
          normalize: _expander().normalize,
          options: const MultiTagSearchOptions(
            maxQueriesPerTerm: 2,
            maxConcurrency: 2,
          ),
        );
        await runner.run();
        expect(peak, lessThanOrEqualTo(2));
        expect(requested.length, 9); // 3 个源 × (1 组合 + 2 扩展)
        var ids = runner.results.map((e) => '${e.sourceKey}/${e.comic.id}');
        expect(ids.toSet(), {'a/1', 'a/5', 'b/1', 'b/5', 'c/1', 'c/5'});
        expect(runner.results.length, 6);
        expect(runner.results.first.hits, 2);
        expect(runner.statuses['a']!.unverifiedSkipped, 1);
        expect(runner.statuses['a']!.state, MultiTagSourceState.done);
      },
    );

    test('records errors and stops after cancel', () async {
      var groups = _expander().expandAll(['全彩']);
      var calls = 0;
      var runner = MultiTagSearchRunner(
        sources: [
          MultiTagSourceAdapter(
            key: 'x',
            name: 'x',
            search: (_, _) async {
              calls++;
              return const Res(null, errorMessage: 'boom');
            },
          ),
        ],
        groups: groups,
        normalize: _expander().normalize,
      );
      await runner.run();
      expect(runner.statuses['x']!.state, MultiTagSourceState.error);
      expect(runner.statuses['x']!.errors, ['boom']);
      expect(calls, greaterThan(0));

      var cancelled = MultiTagSearchRunner(
        sources: [
          MultiTagSourceAdapter(
            key: 'y',
            name: 'y',
            search: (_, _) async {
              calls++;
              return const Res([]);
            },
          ),
        ],
        groups: groups,
        normalize: _expander().normalize,
      )..cancel();
      var before = calls;
      await cancelled.run();
      expect(calls, before);
      expect(cancelled.results, isEmpty);
    });
  });

  test('startPage reads later pages for result pagination', () async {
    var pages = <int>[];
    var runner = MultiTagSearchRunner(
      sources: [
        MultiTagSourceAdapter(
          key: 'p',
          name: 'p',
          search: (_, page) async {
            pages.add(page);
            return const Res([]);
          },
        ),
      ],
      groups: _expander().expandAll(['全彩']),
      normalize: _expander().normalize,
      options: const MultiTagSearchOptions(maxQueriesPerTerm: 1, startPage: 3),
    );
    await runner.run();
    expect(pages, [3]);
  });

  test('matchedTagsOf returns tags hitting positive groups', () {
    var groups = _expander().expandAll(['連褲襪', '-ntr']);
    var comic = _comic('1', tags: ['連褲絲襪', 'NTR', '其他']);
    expect(matchedTagsOf(comic, groups, _expander().normalize), {'連褲絲襪'});
  });
}
