import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/pages/multi_tag_search_page.dart';
import 'package:venera_netmatic/pages/tag_filter.dart';
import 'package:venera_netmatic/utils/filtered_pager.dart';
import 'package:venera_netmatic/utils/multi_tag_search.dart';
import 'package:venera_netmatic/utils/opencc.dart';

const _tags = {
  'female': {'pantyhose': '连裤袜', 'glasses': '眼镜', 'big breasts': '巨乳'},
  'male': {'glasses': '眼镜'},
};

MultiTagQueryExpander _expander() => MultiTagQueryExpander(
  toSimplified: (s) => s,
  toTraditional: (s) => s,
  tagData: _tags,
);

Comic _comic(String id, List<String>? tags) =>
    Comic('title $id', '', id, null, tags, '', 'fake', null, null);

bool? _keeps(List<String> terms, List<String> tags) {
  var e = _expander();
  return LocalTagFilter(
    e.expandAll(terms),
    e.normalize,
  ).test(_comic('1', tags));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('input', () {
    test('quoted tag syntax stays one tag', () {
      expect(
        splitMultiTagInput(r'female:"big breasts$" language:chinese'),
        [r'female:"big breasts$"', 'language:chinese'],
      );
      expect(splitMultiTagInput("-female:'big breasts' x"), [
        "-female:'big breasts'",
        'x',
      ]);
    });

    test('full-width punctuation from Chinese input methods', () {
      expect(splitMultiTagInput('全彩\u3000－ntr'), ['全彩', '-ntr']);
      expect(splitMultiTagInput('“full color” -“big breasts”'), [
        'full color',
        '-big breasts',
      ]);
      expect(splitMultiTagInput('female：“big breasts”'), [
        'female:"big breasts"',
      ]);
      expect(splitMultiTagInput('--ntr'), ['-ntr']);
      expect(splitMultiTagInput('girl’s - "" ，'), ['girl’s']);
      expect(splitMultiTagInput('Re:Zero'), ['Re:Zero']);
    });

    test('tag syntax matches plain and namespaced comic tags', () {
      for (var term in [r'female:pantyhose$', 'female:pantyhose']) {
        expect(_keeps([term], ['连裤袜']), isTrue, reason: term);
        expect(_keeps([term], ['female:pantyhose']), isTrue, reason: term);
      }
      expect(_keeps([r'female:"big breasts$"'], ['巨乳']), isTrue);
      expect(_keeps(['female:glasses'], ['male:glasses']), isFalse);
      expect(_keeps(['-female:glasses'], ['male:glasses']), isTrue);
      expect(_keeps(['-female:glasses'], ['眼镜']), isFalse);
      expect(plainTagTerm(r'female:"big breasts$"'), 'big breasts');
    });

    test('tag syntax does not widen the queries', () {
      var group = _expander().expand(r'female:pantyhose$');
      expect(group.variants.map((v) => v.text), [
        r'female:pantyhose$',
        'pantyhose',
      ]);
    });

    test('conflicts see through tag syntax', () {
      var e = _expander();
      var checks = checkTagFilterTerms(
        baseTerms: [r'female:pantyhose$'],
        existing: const [],
        input: ['-连裤袜', '-male:pantyhose'],
        expander: e,
      );
      expect(checks[0].issue, TagFilterIssue.excludesBase);
      expect(checks[1].issue, isNull);
    });

    test('a tag both wanted and excluded is a contradiction', () {
      var e = _expander();
      bool conflict(List<String> terms) =>
          findContradiction(e.expandAll(terms), e.normalize) != null;
      expect(conflict(['全彩', '-全彩']), isTrue);
      expect(conflict(['连裤袜', '-pantyhose']), isTrue);
      expect(conflict(['female:glasses', '-眼镜']), isTrue);
      expect(conflict(['female:glasses', '-male:glasses']), isFalse);
      expect(conflict(['眼镜', '-female:glasses']), isFalse);
      expect(conflict(['丝袜', '-黑丝']), isFalse);
      expect(conflict(['-全彩']), isFalse);
    });
  });

  group('requests', () {
    MultiTagSourceAdapter failing(List<String> queries, String error) =>
        MultiTagSourceAdapter(
          key: 'fake',
          name: 'fake',
          search: (keyword, page) async {
            queries.add(keyword);
            return Res(null, errorMessage: error);
          },
        );

    for (var error in ['HTTP 429 Too Many Requests', 'CloudflareException: x']) {
      test('stop asking a source that answers "$error"', () async {
        var e = _expander();
        var groups = e.expandAll(['连裤袜', '眼镜', '巨乳']);
        var queries = <String>[];
        var runner = MultiTagSearchRunner(
          sources: [failing(queries, error)],
          groups: await orderGroupsForSource(
            failing(queries, error),
            groups,
            MultiTagStartStrategy.auto,
          ),
          normalize: e.normalize,
        );
        await runner.run();
        // One estimate, one search query; not every variant of every tag.
        expect(queries, hasLength(2));
        expect(runner.statuses['fake']!.state, MultiTagSourceState.error);
      });
    }

    test('a pasted title does not estimate every word', () async {
      var e = _expander();
      var queries = <String>[];
      await orderGroupsForSource(
        MultiTagSourceAdapter(
          key: 'fake',
          name: 'fake',
          search: (keyword, page) async {
            queries.add(keyword);
            return Res([_comic('1', null)], subData: 3);
          },
        ),
        e.expandAll([for (var i = 0; i < 40; i++) 'word$i']),
        MultiTagStartStrategy.auto,
      );
      expect(queries, hasLength(kMaxEstimatedTags));
    });

    test('an ordinary failure still tries the other queries', () async {
      var e = _expander();
      var queries = <String>[];
      var runner = MultiTagSearchRunner(
        sources: [failing(queries, 'boom')],
        groups: e.expandAll(['连裤袜']),
        normalize: e.normalize,
      );
      await runner.run();
      expect(queries.length, greaterThan(1));
    });

    test('Stop during a fetch pauses and loses no query', () async {
      var e = _expander();
      var stopped = false;
      var gate = Completer<void>();
      var sent = <String>[];
      late FilteredPager pager;
      var fetcher = MultiTagSourceFetcher(
        adapter: MultiTagSourceAdapter(
          key: 'fake',
          name: 'fake',
          isCancelled: () => stopped,
          search: (keyword, page) async {
            // What the throttle answers for a request not yet sent.
            if (stopped) return const Res.error('Cancelled');
            sent.add(keyword);
            await gate.future;
            return Res(page > 1 ? [] : [_comic(keyword, ['连裤袜'])]);
          },
        ),
        groups: e.expandAll(['连裤袜']),
        normalize: e.normalize,
        maxQueries: 4,
      );
      pager = FilteredPager(fetch: fetcher.call);
      var first = pager.loadPage(1);
      await Future<void>.delayed(Duration.zero);
      stopped = true;
      pager.stop();
      gate.complete();
      var res = await first;
      expect(res.error, isFalse, reason: res.errorMessage);
      expect(pager.pauseReason, FilterPauseReason.user);
      expect(pager.scannedPages, 0, reason: 'the page was not fully read');

      stopped = false;
      sent.clear();
      pager.resume();
      res = await pager.loadPage(1);
      expect(res.data.length, greaterThan(1));
      expect(sent.length, greaterThan(1));
    });
  });

  test('OpenCC reads a table with Windows line endings', () async {
    var messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      return ByteData.sublistView(utf8.encode('# x\r\n发發\r\n'));
    });
    addTearDown(
      () => messenger.setMockMessageHandler('flutter/assets', null),
    );
    await OpenCC.init();
    expect(OpenCC.simplifiedToTraditional('发'), '發');
  });
}
