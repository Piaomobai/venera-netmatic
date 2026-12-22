import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/utils/multi_tag_search.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';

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

  group('offline or failing source', () {
    test('a search stops after two consecutive network failures', () async {
      var sent = <String>[];
      var source = MultiTagSourceAdapter(
        key: 's',
        name: 's',
        search: (keyword, page) async {
          sent.add(keyword);
          return const Res(null, errorMessage: 'Connection refused');
        },
      );
      var runner = MultiTagSearchRunner(
        sources: [source],
        groups: _expander().expandAll(['連褲襪', '全彩']),
        normalize: _expander().normalize,
      );
      await runner.run();
      expect(sent.length, 2);
      expect(runner.statuses['s']!.state, MultiTagSourceState.error);
    });

    test('a success between failures keeps the remaining spellings', () async {
      var calls = 0;
      var source = MultiTagSourceAdapter(
        key: 's',
        name: 's',
        search: (keyword, page) async {
          if (calls++ % 2 == 0) {
            return const Res(null, errorMessage: 'HTTP 500');
          }
          return Res([
            _comic('$calls', tags: ['全彩']),
          ]);
        },
      );
      var groups = _expander().expandAll(['連褲襪', '全彩']);
      var runner = MultiTagSearchRunner(
        sources: [source],
        groups: groups,
        normalize: _expander().normalize,
      );
      await runner.run();
      expect(calls, greaterThan(3));
      expect(runner.finishedRequests, calls);
    });

    test('the estimate gives up on a source that keeps failing', () async {
      var calls = 0;
      var source = MultiTagSourceAdapter(
        key: 's',
        name: 's',
        search: (keyword, page) async {
          calls++;
          return const Res(null, errorMessage: 'Connection timed out');
        },
      );
      var sizes = await estimateGroupSizes(
        source,
        _expander().expandAll(['連褲襪', '全彩']),
      );
      expect(sizes, isNull);
      expect(calls, 2);
    });
  });

  group('local verification', () {
    test('ignores the description when the comic has tags', () {
      var g = _expander().expand('全彩');
      var described = Comic(
        't',
        '',
        '1',
        null,
        ['黑白'],
        '本作为全彩',
        'src',
        null,
        null,
      );
      expect(comicMatchesGroup(described, g, _expander().normalize), isFalse);
      var untagged = Comic(
        't',
        '',
        '2',
        null,
        null,
        '本作为全彩',
        'src',
        null,
        null,
      );
      expect(comicMatchesGroup(untagged, g, _expander().normalize), isTrue);
    });

    test('excluding AI art also excludes AI generated titles', () {
      var e = _expander();
      var g = e.expand('-AI作画');
      var titled = _comic('1', title: '[AI生成] 标题', tags: ['全彩']);
      expect(comicMatchesGroup(titled, g, e.normalize), isTrue);
      // 不会因为单独的 ai 字母误伤 maid 之类的标签。
      var maid = _comic('2', tags: ['maid']);
      expect(comicMatchesGroup(maid, g, e.normalize), isFalse);
    });

    test('the primary tag is verified and misses become partial', () async {
      var e = _expander();
      var runner = MultiTagSearchRunner(
        sources: [
          MultiTagSourceAdapter(
            key: 's',
            name: 's',
            search: (keyword, page) async => Res([
              _comic('1', tags: ['全彩', '连裤袜']),
              // 只因简介提到“全彩”而被来源返回。
              Comic('t', '', '2', null, ['黑白', '连裤袜'], '全彩', 's', null, null),
              _comic('3'),
            ]),
          ),
        ],
        groups: e.expandAll(['全彩', '連褲襪']),
        normalize: e.normalize,
        options: const MultiTagSearchOptions(maxQueriesPerTerm: 1),
      );
      await runner.run();
      // 3 没有标签，来自组合查询，按原规则保留。
      expect(runner.results.map((r) => r.comic.id), ['1', '3']);
      expect(runner.partial.values.map((p) => (p.$1.id, p.$2)), [('2', 1)]);
    });

    test('reorders matched tags first and removes duplicates', () {
      var e = _expander();
      var comic = _comic('1', tags: ['其他', '全彩', '連褲絲襪', '全彩']);
      var r = reorderMatchedTags(comic, e.expandAll(['全彩']), e.normalize);
      expect(r.tags, ['全彩', '其他', '連褲絲襪']);
    });
  });

  group('start strategy', () {
    test('pickRarest ignores unknown and empty sizes', () {
      expect(pickRarest([100, 2, null, 0]), 1);
      expect(pickRarest([null, 0]), isNull);
    });

    test('auto moves the rarest tag to the front', () async {
      var e = _expander();
      var groups = e.expandAll(['全彩', '連褲襪', '-ntr']);
      var probed = <String>[];
      var source = MultiTagSourceAdapter(
        key: 's',
        name: 's',
        search: (keyword, page) async {
          probed.add(keyword);
          return Res([_comic('1')], subData: keyword == '全彩' ? 500 : 3);
        },
      );
      var ordered = await orderGroupsForSource(
        source,
        groups,
        MultiTagStartStrategy.auto,
      );
      expect(ordered.map((g) => g.input), ['連褲襪', '全彩', 'ntr']);
      expect(probed.first, '全彩');
      expect(probed, contains('連褲襪'));
      expect(probed, isNot(contains('ntr')));
      var input = await orderGroupsForSource(
        source,
        groups,
        MultiTagStartStrategy.input,
      );
      expect(input.first.input, '全彩');
    });
  });

  group('estimateGroupSize', () {
    test('adds up every spelling the scan would query', () async {
      var e = _expander();
      var groups = e.expandAll(['连裤丝袜', '处女']);
      var source = MultiTagSourceAdapter(
        key: 's',
        name: 's',
        search: (keyword, page) async {
          // 简体只有 1 页，繁体却有 248 页。
          var pages = switch (keyword) {
            '连裤丝袜' => 1,
            '連褲絲襪' => 248,
            '处女' => 10,
            _ => 1,
          };
          return Res([_comic(keyword)], subData: pages);
        },
      );
      expect(await estimateGroupSize(source, groups[0]), greaterThan(248));
      var ordered = await orderGroupsForSource(
        source,
        groups,
        MultiTagStartStrategy.auto,
      );
      expect(ordered.first.input, '处女');
    });

    test('returns 0 only when every spelling is empty', () async {
      var group = _expander().expand('连裤丝袜');
      var source = MultiTagSourceAdapter(
        key: 's',
        name: 's',
        search: (keyword, page) async => const Res(<Comic>[], subData: 0),
      );
      expect(await estimateGroupSize(source, group), 0);
    });
  });

  group('SourceRequestThrottle', () {
    test('spaces requests to the same source and retries errors', () async {
      var throttle = SourceRequestThrottle.instance;
      var oldInterval = throttle.interval;
      var oldDelay = throttle.retryDelay;
      var oldCooldown = throttle.rateLimitCooldown;
      addTearDown(() {
        throttle.interval = oldInterval;
        throttle.retryDelay = oldDelay;
        throttle.rateLimitCooldown = oldCooldown;
        throttle.resetForTesting();
      });
      throttle.rateLimitCooldown = const Duration(milliseconds: 1);
      throttle.interval = const Duration(milliseconds: 40);
      throttle.retryDelay = const Duration(milliseconds: 1);
      var starts = <DateTime>[];
      Future<Res<int>> req() async {
        starts.add(DateTime.now());
        return const Res(1);
      }

      await Future.wait([
        throttle.run('t', req),
        throttle.run('t', req),
        throttle.run('t', req),
      ]);
      for (var i = 1; i < starts.length; i++) {
        expect(
          starts[i].difference(starts[i - 1]).inMilliseconds,
          greaterThanOrEqualTo(35),
        );
      }

      throttle.interval = Duration.zero;
      var calls = 0;
      var res = await throttle.run('u', () async {
        calls++;
        return calls < 3
            ? const Res<int>(null, errorMessage: '429')
            : const Res(7);
      });
      expect(res.data, 7);
      expect(calls, 3);

      calls = 0;
      res = await throttle.run('v', () async {
        calls++;
        return const Res<int>(null, errorMessage: 'CloudflareException');
      });
      expect(res.error, isTrue);
      expect(calls, 1, reason: 'Cloudflare 验证需要用户操作，不重试');

      calls = 0;
      res = await throttle.run('w', () async {
        calls++;
        return const Res<int>(null, errorMessage: 'HTTP 404 not found');
      });
      expect(calls, 1, reason: '找不到资源时重试没有意义');
    });

    test('rate limits put the source into a cooldown', () async {
      var throttle = SourceRequestThrottle.instance;
      var oldInterval = throttle.interval;
      var oldDelay = throttle.retryDelay;
      var oldCooldown = throttle.rateLimitCooldown;
      addTearDown(() {
        throttle.interval = oldInterval;
        throttle.retryDelay = oldDelay;
        throttle.rateLimitCooldown = oldCooldown;
        throttle.resetForTesting();
      });
      throttle.interval = Duration.zero;
      throttle.retryDelay = const Duration(milliseconds: 1);
      throttle.rateLimitCooldown = const Duration(milliseconds: 120);
      var res = await throttle.run(
        'rl',
        () async => const Res<int>(null, errorMessage: 'Too Many Requests'),
        maxRetries: 0,
      );
      expect(res.error, isTrue);
      expect(throttle.cooldownRemaining('rl'), greaterThan(Duration.zero));
      var stats = throttle.snapshot()['rl']!;
      expect(stats['rateLimited'], 1);
      expect(stats['cooldownRemainingMs'], greaterThan(0));
      var started = DateTime.now();
      res = await throttle.run('rl', () async => const Res(1));
      expect(res.data, 1);
      expect(
        DateTime.now().difference(started).inMilliseconds,
        greaterThanOrEqualTo(80),
      );
      // 单次调用只能把间隔调大。
      var starts = <DateTime>[];
      await Future.wait([
        for (var i = 0; i < 2; i++)
          throttle.run('slow', () async {
            starts.add(DateTime.now());
            return const Res(1);
          }, minInterval: const Duration(milliseconds: 60)),
      ]);
      expect(
        starts[1].difference(starts[0]).inMilliseconds,
        greaterThanOrEqualTo(50),
      );
      expect(SourceRequestThrottle.retryAfter('Retry-After: 30'),
          const Duration(seconds: 30));
    });
  });

  group('word boundaries for latin match keys', () {
    test('short keys do not match inside other words', () {
      final e = _expander(fuzzy: false);
      final ntr = e.expand('-ntr');
      final bl = e.expand('-耽美');
      for (final tag in ['mind control', 'country', 'contract']) {
        expect(
          comicMatchesGroup(_comic('1', tags: [tag]), ntr, e.normalize),
          isFalse,
          reason: tag,
        );
      }
      for (final tag in ['blowjob', 'blindfold', 'blonde']) {
        expect(
          comicMatchesGroup(_comic('1', tags: [tag]), bl, e.normalize),
          isFalse,
          reason: tag,
        );
      }
      expect(
        comicMatchesGroup(_comic('1', tags: ['NTR']), ntr, e.normalize),
        isTrue,
      );
      expect(
        comicMatchesGroup(_comic('1', tags: ['other:ntr']), ntr, e.normalize),
        isTrue,
      );
      expect(
        comicMatchesGroup(
          _comic('1', tags: ['x'], title: '[NTR]某某'),
          ntr,
          e.normalize,
        ),
        isTrue,
      );
    });

    test('multi-word and plural tags still match', () {
      final e = _expander(fuzzy: false);
      final color = e.expand('全彩');
      expect(
        comicMatchesGroup(_comic('1', tags: ['full_color']), color, e.normalize),
        isTrue,
      );
      final maid = e.expand('女仆');
      expect(
        comicMatchesGroup(_comic('1', tags: ['maids']), maid, e.normalize),
        isTrue,
      );
      expect(
        comicMatchesGroup(_comic('1', tags: ['连裤袜控']), e.expand('连裤袜'), e.normalize),
        isTrue,
      );
    });
  });
}
