import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/headless/cli.dart';
import 'package:venera_netmatic/headless/commands.dart';
import 'package:venera_netmatic/headless/jobs.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/utils/opencc.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'package:venera_netmatic/utils/tags_translation.dart';

class _MultiSource implements ComicSource {
  _MultiSource(this.key, this.searchPageData);

  @override
  final String key;

  @override
  String get name => key;

  @override
  final SearchPageData? searchPageData;

  @override
  TagSuggestionSelectFunc? get onTagSuggestionSelected => null;

  @override
  bool get enableTagsSuggestions => false;

  @override
  Future<void> ensureInitialized() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Comic _comic(String id, String source, List<String>? tags) =>
    Comic('title $id', '', id, null, tags, '', source, null, null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  final queries = <String>[];

  Future<CliResult> run(List<String> args) => cliGuard(
    () => HeadlessCommands(
      CliRequest.parse(args),
      CliControl(),
      CliJobs(temp.path),
      (_) {},
    ).execute(),
  );

  setUpAll(() async {
    await OpenCC.init();
    await TagsTranslation.readData();
  });

  setUp(() async {
    // 测试中不等待请求间隔，失败重试也只等 1 毫秒。
    appdata.settings['sourceRequestInterval'] = 0;
    SourceRequestThrottle.instance.retryDelay = const Duration(milliseconds: 1);
    temp = await Directory.systemTemp.createTemp('headless-multi-');
    Log.isMuted = true;
    queries.clear();
    ComicSourceManager().add(
      _MultiSource(
        'multi-a',
        SearchPageData(null, (query, page, options) async {
          queries.add(query);
          if (query.contains(' ')) return const Res([]);
          return Res([
            _comic('1', 'multi-a', ['連褲絲襪', '全彩']),
            _comic('2', 'multi-a', ['連褲絲襪']),
            _comic('3', 'multi-a', null),
          ]);
        }, null),
      ),
    );
    ComicSourceManager().add(
      _MultiSource(
        'multi-b',
        SearchPageData(null, (query, page, options) async {
          return const Res(null, errorMessage: 'boom');
        }, null),
      ),
    );
  });

  tearDown(() async {
    ComicSourceManager().remove('multi-a');
    ComicSourceManager().remove('multi-b');
    await temp.delete(recursive: true);
  });

  test('parses multi-search options and rejects invalid values', () {
    final request = CliRequest.parse([
      'multi-search',
      '全彩',
      '連褲襪',
      '--sources',
      '["multi-a"]',
      '--max-queries',
      '2',
      '--no-fuzzy',
    ]);
    expect(request.command, 'multi-search');
    expect(request.arguments, ['全彩', '連褲襪']);
    for (final bad in [
      ['multi-search', 'x', '--max-queries', '9'],
      ['multi-search', 'x', '--pages', '0'],
      ['multi-search', 'x', '--sources', 'multi-a'],
      ['multi-search', 'x', '--no-fuzzy=1'],
      ['multi-search', 'x', '--start', 'current'],
      ['multi-search', '--search-id', 'a', '--resume', 'a'],
    ]) {
      expect(
        () => CliRequest.parse(bad),
        throwsA(isA<CliException>()),
        reason: bad.join(' '),
      );
    }
  });

  test('expands, searches selected sources and filters locally', () async {
    final result = await run([
      'multi-search',
      '連褲襪',
      '全彩',
      '--sources',
      '["multi-a","multi-b"]',
      '--max-queries',
      '3',
      '--start',
      'input',
    ]);
    expect(result.status, 'success', reason: result.message);
    final data = result.data as Map<String, dynamic>;
    final groups = data['groups'] as List;
    expect(groups[0]['role'], 'primary');
    expect(groups[1]['role'], 'filter');
    final variants = (groups[0]['variants'] as List).map((v) => v['text']);
    expect(variants, containsAll(['連褲襪', '连裤袜', '连裤丝袜']));
    // 组合查询 + 3 个扩展查询
    expect(queries.length, 4);
    expect(queries.first, contains(' '));
    expect(data['total'], 1);
    expect((data['items'] as List).single['id'], '1');
    final sources = {
      for (final s in data['sources'] as List) s['sourceKey']: s,
    };
    expect(sources['multi-a']['unverifiedSkipped'], 1);
    expect(sources['multi-b']['state'], 'error');
    expect(sources['multi-b']['errors'], ['boom']);
  });

  test('fails when every source fails and validates sources', () async {
    final failed = await run([
      'multi-search',
      '全彩',
      '--sources',
      '["multi-b"]',
    ]);
    expect(failed.status, 'error');
    expect(failed.code, 'source_error');

    final missing = await run(['multi-search', '全彩', '--sources', '["nope"]']);
    expect(missing.code, 'not_found');

    final excludedOnly = await run(['multi-search', '-全彩']);
    expect(excludedOnly.code, 'invalid_arguments');
  });

  test('multi-search handles quoted tag syntax and contradictions', () async {
    final quoted = await run([
      'multi-search',
      'female:"big breasts"',
      '--sources',
      '["multi-a"]',
    ]);
    final groups = (quoted.data as Map)['groups'] as List;
    expect(groups.single['input'], 'female:"big breasts"');

    queries.clear();
    final contradiction = await run(['multi-search', '全彩', '-全彩']);
    expect(contradiction.code, 'invalid_arguments');
    expect(queries, isEmpty);
  });

  test('search --filter keeps matching comics and reports conflicts', () async {
    final result = await run([
      'search',
      'multi-a',
      '全彩',
      '--filter',
      '["連褲襪", "-全彩", "-ntr"]',
    ]);
    expect(result.status, 'success', reason: result.message);
    final data = result.data as Map<String, dynamic>;
    final ids = (data['items'] as List).map((e) => e['id']).toList();
    // 1、2 都带连裤丝袜；3 没有标签无法校验，略过。
    expect(ids, ['1', '2']);
    final filter = data['filter'] as Map<String, dynamic>;
    expect(filter['terms'], ['連褲襪', '-ntr']);
    expect(filter['rejected'], [
      {'term': '-全彩', 'reason': 'excludesBase', 'conflictsWith': '全彩'},
    ]);
    expect(filter['rawCount'], 3);
    expect(filter['matched'], 2);
    expect(filter['unverified'], 1);
    // 部分符合的总数：当前搜索词“全彩”加上追加的“連褲襪”，排除词不计。
    expect(filter['tagCount'], 2);
  });

  test('multi-search and --filter omit descriptions by default', () async {
    bool hasDescription(Object? item) =>
        (item as Map).containsKey('description');
    final multi = await run([
      'multi-search',
      '連褲襪',
      '--sources',
      '["multi-a"]',
      '--partial',
    ]);
    expect(multi.status, 'success', reason: multi.message);
    final data = multi.data as Map<String, dynamic>;
    expect((data['items'] as List).any(hasDescription), isFalse);
    expect((data['partial'] as List).any(hasDescription), isFalse);

    final filtered = await run([
      'search',
      'multi-a',
      '全彩',
      '--filter',
      '["連褲襪"]',
    ]);
    final filter = filtered.data as Map<String, dynamic>;
    expect((filter['items'] as List).any(hasDescription), isFalse);
    expect(
      ((filter['filter'] as Map)['partial'] as List).any(hasDescription),
      isFalse,
    );

    final full = await run([
      'multi-search',
      '連褲襪',
      '--sources',
      '["multi-a"]',
      '--with-description',
    ]);
    expect(
      ((full.data as Map)['items'] as List).every(hasDescription),
      isTrue,
    );
  });

  test('search without --filter is unchanged', () async {
    final result = await run(['search', 'multi-a', '全彩']);
    final data = result.data as Map<String, dynamic>;
    expect((data['items'] as List).length, 3);
    expect(data.containsKey('filter'), isFalse);
    final bad = await run(['search', 'multi-a', 'x', '--filter', 'abc']);
    expect(bad.status, isNot('success'));
    expect(bad.message, contains('--filter'));
  });

  test('multi-search --start auto begins with the rarest tag', () async {
    ComicSourceManager().add(
      _MultiSource(
        'multi-c',
        SearchPageData(null, (query, page, options) async {
          queries.add(query);
          // “全彩”有 100 页结果，“连裤袜”只有 2 页。
          final rare = query.contains('裤') || query.contains('褲');
          if (query.contains(' ')) return const Res([]);
          return Res([
            _comic('1', 'multi-c', ['連褲絲襪', '全彩']),
            _comic('2', 'multi-c', ['全彩']),
          ], subData: rare ? 2 : 100);
        }, null),
      ),
    );
    addTearDown(() => ComicSourceManager().remove('multi-c'));
    final result = await run([
      'multi-search',
      '全彩',
      '連褲襪',
      '--sources',
      '["multi-c"]',
      '--max-queries',
      '1',
      '--start',
      'auto',
      '--partial',
    ]);
    expect(result.status, 'success', reason: result.message);
    final data = result.data as Map<String, dynamic>;
    expect(data['options']['start'], 'auto');
    final source = (data['sources'] as List).single;
    expect(source['startTag'], '連褲襪');
    expect((data['items'] as List).map((e) => e['id']), ['1']);
    // 2 只有“全彩”，作为部分符合列出。
    final partial = data['partial'] as List;
    expect(partial.single['id'], '2');
    expect(partial.single['matchedTags'], 1);

    final bad = await run(['multi-search', '全彩', '--start', 'x']);
    expect(bad.code, 'invalid_arguments');
  });

  test('multi-search caches results by searchId and pages without requests',
      () async {
    final first = await run([
      'multi-search',
      '連褲襪',
      '--sources',
      '["multi-a"]',
      '--limit',
      '1',
    ]);
    expect(first.status, 'success', reason: first.message);
    final data = first.data as Map<String, dynamic>;
    expect(data['complete'], isTrue);
    expect(data['total'], 3);
    expect(data['nextOffset'], 1);
    final id = data['searchId'] as String;
    final sent = queries.length;
    final next = await run([
      'multi-search',
      '--search-id',
      id,
      '--offset',
      '1',
      '--limit',
      '1',
    ]);
    expect(next.status, 'success', reason: next.message);
    expect((next.data as Map)['items'][0]['id'], '2');
    expect(queries.length, sent, reason: '翻页不再请求漫画源');

    final resumed = await run(['multi-search', '--resume', id]);
    expect(resumed.status, 'success', reason: resumed.message);
    expect((resumed.data as Map)['options']['pages'], 2);
    expect(queries.length, greaterThan(sent));

    final expired = await run(['multi-search', '--search-id', 'nope']);
    expect(expired.code, 'search_expired');
    final mixed = await run(['multi-search', '全彩', '--search-id', id]);
    expect(mixed.code, 'invalid_arguments');
    final empty = await run(['multi-search']);
    expect(empty.code, 'invalid_arguments');
  });

  test('multi-search returns partial results when the budget runs out',
      () async {
    var slow = true;
    ComicSourceManager().add(
      _MultiSource(
        'multi-slow',
        SearchPageData(null, (query, page, options) async {
          if (query.contains('彩') && slow) {
            await Future<void>.delayed(const Duration(seconds: 3));
          }
          return Res([_comic('s$page', 'multi-slow', ['連褲絲襪', '全彩'])]);
        }, null),
      ),
    );
    addTearDown(() => ComicSourceManager().remove('multi-slow'));
    final result = await run([
      'multi-search',
      '連褲襪',
      '全彩',
      '--sources',
      '["multi-slow","multi-a"]',
      '--start',
      'input',
      '--scan-budget',
      '1',
    ]);
    expect(result.status, 'success', reason: result.message);
    final data = result.data as Map<String, dynamic>;
    expect(data['complete'], isFalse);
    expect(data['stopReason'], 'budget');
    slow = false;
    final resumed = await run([
      'multi-search',
      '--resume',
      data['searchId'] as String,
    ]);
    expect(resumed.status, 'success', reason: resumed.message);
    expect((resumed.data as Map)['complete'], isTrue);
    final ids = ((resumed.data as Map)['items'] as List).map((e) => e['id']);
    expect(ids, contains('s1'));
  });

  test(
    'strict filtered limits resume inside page and cursor results',
    () async {
      List<Comic> books(String source, String page) => [
        _comic('${page}a', source, ['全彩']),
        _comic('${page}a', source, ['全彩']),
        _comic('${page}x', source, ['其他']),
        _comic('${page}b', source, ['全彩']),
      ];
      for (final cursorMode in [false, true]) {
        final key = 'scan-$cursorMode';
        ComicSourceManager().add(
          _MultiSource(
            key,
            cursorMode
                ? SearchPageData(null, null, (query, cursor, options) async {
                    expect(cursor, anyOf(isNull, 'next'));
                    return Res(
                      books(key, cursor == null ? '1' : '2'),
                      subData: cursor == null ? 'next' : null,
                    );
                  })
                : SearchPageData(null, (query, page, options) async {
                    expect(page, inInclusiveRange(1, 2));
                    return Res(books(key, '$page'), subData: 2);
                  }, null),
          ),
        );
        addTearDown(() => ComicSourceManager().remove(key));
        final args = ['search', key, 'test', '--filter', '["全彩"]'];
        final all = await run([...args, '--scan-pages', '2']);
        final allIds = ((all.data as Map)['items'] as List).map((e) => e['id']);
        expect(allIds, ['1a', '1b', '2a', '2b']);
        expect((all.data as Map)['filter']['exhausted'], true);

        var continuation = <String>[];
        final ids = <String>[];
        for (var i = 0; i < 4; i++) {
          final result = await run([...args, '--limit', '1', ...continuation]);
          expect(result.status, 'success', reason: result.message);
          final data = result.data as Map;
          final f = data['filter'] as Map;
          expect(f['matched'], 1);
          ids.add((data['items'] as List).single['id'] as String);
          expect(f['exhausted'], i == 3);
          if (i == 3) {
            expect(f['stopReason'], 'exhausted');
            expect(f['nextCursor'], isNull);
            expect(f['nextPage'], isNull);
          } else if (cursorMode) {
            expect(f['nextCursor'], isNotEmpty);
            continuation = ['--cursor', f['nextCursor'] as String];
          } else {
            expect(f['nextPage'], i == 0 ? 1 : 2);
            expect(f['nextOffset'], i == 1 ? 0 : 2);
            continuation = [
              '--page',
              f['nextPage'].toString(),
              '--offset',
              f['nextOffset'].toString(),
            ];
          }
        }
        expect(ids, allIds);
      }
    },
  );

  test('cursor scans follow valid cursors even across empty pages', () async {
    final seen = <String?>[];
    ComicSourceManager().add(
      _MultiSource(
        'cursor-end',
        SearchPageData(null, null, (query, cursor, options) async {
          seen.add(cursor);
          if (cursor == null) return const Res([], subData: 'end');
          return Res([
            _comic('a', 'cursor-end', ['全彩']),
          ], subData: '');
        }),
      ),
    );
    addTearDown(() => ComicSourceManager().remove('cursor-end'));
    final args = [
      'search',
      'cursor-end',
      'test',
      '--filter',
      '["全彩"]',
      '--scan-pages',
      '2',
    ];
    final result = await run(args);
    final data = result.data as Map;
    expect(seen, [null, 'end']);
    expect(data['filter']['exhausted'], true);
    expect(data['filter']['nextCursor'], isNull);
    expect(data['filter']['matched'], 1);
    expect((await run([...args, '--offset', '1'])).code, 'invalid_arguments');
    expect(
      (await run([...args, '--cursor', 'vn-scan-1.bad'])).code,
      'invalid_arguments',
    );
  });

  test('filters scan several pages and report where to continue', () async {
    final pages = <int>[];
    ComicSourceManager().add(
      _MultiSource(
        'scan-a',
        SearchPageData(null, (query, page, options) async {
          pages.add(page);
          return Res([
            _comic('p${page}a', 'scan-a', ['全彩']),
            _comic('p${page}b', 'scan-a', page.isEven ? ['全彩', '連褲絲襪'] : ['全彩']),
          ], subData: 5);
        }, null),
      ),
    );
    addTearDown(() => ComicSourceManager().remove('scan-a'));
    final result = await run([
      'search',
      'scan-a',
      '全彩',
      '--filter',
      '["連褲襪"]',
      '--scan-pages',
      '3',
    ]);
    expect(result.status, 'success', reason: result.message);
    final data = result.data as Map<String, dynamic>;
    expect((data['items'] as List).map((e) => e['id']), ['p2b']);
    final filter = data['filter'] as Map<String, dynamic>;
    expect(filter['scannedPages'], 3);
    expect(filter['nextPage'], 4);
    expect(filter['stopReason'], 'scanLimit');
    expect(pages, [1, 2, 3]);

    pages.clear();
    final rest = await run([
      'search',
      'scan-a',
      '全彩',
      '--filter',
      '["連褲襪"]',
      '--scan-pages',
      '10',
      '--page',
      '4',
    ]);
    final restFilter = (rest.data as Map)['filter'] as Map;
    expect(restFilter['stopReason'], 'exhausted');
    expect(restFilter['nextPage'], isNull);
    expect(((rest.data as Map)['items'] as List).map((e) => e['id']), ['p4b']);

    final limited = await run([
      'search',
      'scan-a',
      '全彩',
      '--filter',
      '["連褲襪"]',
      '--scan-pages',
      '10',
      '--limit',
      '1',
    ]);
    expect(((limited.data as Map)['filter'] as Map)['stopReason'], 'limit');

    final bad = await run(['search', 'scan-a', 'x', '--scan-pages', '2']);
    expect(bad.code, 'invalid_arguments');
  });
}
