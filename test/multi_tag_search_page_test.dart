import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/pages/multi_tag_search_page.dart';
import 'package:venera_netmatic/utils/opencc.dart';
import 'package:venera_netmatic/utils/tags_translation.dart';
import 'package:venera_netmatic/utils/translations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    AppTranslation.translations = {
      'zh_CN': <String, String>{},
      'zh_TW': <String, String>{},
    };
    await OpenCC.init();
    await TagsTranslation.readData();
  });

  // 手机竖屏、平板和桌面窗口宽度下都应能正常布局，且展开后无溢出。
  for (final size in const [Size(320, 640), Size(768, 1024), Size(1280, 800)]) {
    testWidgets('lays out at ${size.width.toInt()}px wide', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(home: MultiTagSearchPage(initialText: '全彩 連褲襪 -ntr')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Multi-tag Fuzzy Search'), findsOneWidget);
      await tester.tap(find.text('Expanded keywords'));
      await tester.pumpAndSettle();
      expect(find.textContaining('连裤丝袜'), findsWidgets);
      await tester.scrollUntilVisible(
        find.text('Search Options'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Search Options'));
      await tester.pumpAndSettle();
      expect(find.text('Fuzzy matching'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
