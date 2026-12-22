import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_source/picacg_ranking.dart';

Comic _book(
  String description, {
  String source = 'picacg',
  List<String>? tags,
}) => Comic('Title', '', 'id', 'Author', tags, description, source, null, null);

void main() {
  const cn = Locale('zh', 'CN');
  const tw = Locale('zh', 'TW');
  const en = Locale('en', 'US');

  setUp(() {
    appdata.settings['language'] = 'en-US';
    appdata.settings['showFavoriteStatusOnTile'] = false;
    appdata.settings['showHistoryStatusOnTile'] = false;
  });
  tearDown(() => appdata.settings['language'] = 'system');

  test('large counts are shortened without rounding up a unit', () {
    expect(compactCount(4315, cn), '4315 ');
    expect(compactCount(9999, cn), '9999 ');
    expect(compactCount(10000, cn), '1 万');
    expect(compactCount(17947, cn), '1.7 万');
    expect(compactCount(1235000, tw), '123.5 萬');
    expect(compactCount(99999999, cn), '9999.9 万');
    expect(compactCount(100000000, cn), '1 亿');
    expect(compactCount(1230000000, tw), '12.3 億');
    expect(compactCount(4315, en), '4315');
    expect(compactCount(12345, en), '12.3K');
    expect(compactCount(999999, en), '999.9K');
    expect(compactCount(1200000, en), '1.2M');
    expect(compactCount(29427931000, en), '29.4B');
  });

  test('Chinese locales without a translation use English units', () {
    for (final locale in const [Locale('zh'), Locale('zh', 'HK')]) {
      expect(compactCount(4315, locale), '4315');
      expect(compactCount(17947, locale), '17.9K');
    }
  });

  test('only Picacg leaderboard descriptions are rewritten', () {
    expect(picacgRankingLabel('picacg', '4315 views'), '4315 views');
    expect(picacgRankingLabel('picacg', '35230 views'), '35.2K views');
    for (final text in ['8378 likes', '0 likes', '', 'x 12 views', '1 view']) {
      expect(picacgRankingLabel('picacg', text), isNull);
    }
    expect(picacgRankingLabel('other', '35230 views'), isNull);
  });

  test('both Chinese translations keep the count placeholder', () {
    final all = jsonDecode(File('assets/translation.json').readAsStringSync());
    expect(all['zh_CN']['@n views'], '@n次观看');
    expect(all['zh_TW']['@n views'], '@n次觀看');
  });

  for (final mode in ['brief', 'detailed']) {
    Future<void> pump(WidgetTester tester, Comic comic, double width) {
      appdata.settings['comicDisplayMode'] = mode;
      return tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                height: 160,
                child: ComicTile(comic: comic),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('$mode cards change only for the Picacg leaderboard', (
      tester,
    ) async {
      await pump(tester, _book('35230 views'), 320);
      expect(find.text('35.2K views'), findsOneWidget);
      await pump(tester, _book('8378 likes'), 320);
      expect(find.text('8378 likes'), findsOneWidget);
      for (final text in ['35230 views', '12000 likes', '0 likes']) {
        await pump(tester, _book(text, source: 'other'), 320);
        expect(find.text(text), findsOneWidget);
      }
      // A leaderboard record without views shows no number at all.
      await pump(tester, _book(''), 320);
      expect(find.textContaining(RegExp(r'\d')), findsNothing);
    });

    testWidgets('$mode keeps a huge count on one line in a narrow card', (
      tester,
    ) async {
      for (final width in [70.0, 160.0, 320.0]) {
        if (mode == 'detailed' && width < 160) continue;
        for (final tags in [
          null,
          ['a', 'b', 'c'],
        ]) {
          await pump(
            tester,
            _book('9007199254740991 views', tags: tags),
            width,
          );
          expect(tester.takeException(), isNull);
          final label = find.text('9007199.2B views');
          expect(label, findsOneWidget);
          final text = tester.widget<Text>(label);
          expect(text.maxLines, 1);
          expect(text.overflow, TextOverflow.ellipsis);
          final title = find.textContaining('Title');
          expect(
            tester.getRect(label).overlaps(tester.getRect(title)),
            isFalse,
          );
        }
      }
    });
  }
}
