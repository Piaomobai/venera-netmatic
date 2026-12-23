import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/utils/doc_link.dart';

void main() {
  test('help links open the document in the interface language', () {
    const root =
        'https://github.com/Piaomobai/venera-netmatic/blob/main/doc/import_comic';
    String url(Locale locale) => docUrl('import_comic', locale: locale);
    expect(url(const Locale('zh', 'CN')), '$root.md');
    expect(url(const Locale('zh', 'TW')), '$root.md');
    expect(url(const Locale('en', 'US')), '$root.en.md');
    expect(url(const Locale('ja', 'JP')), '$root.en.md');
  });

  test('every linked document exists in both languages', () {
    final names = <String>{};
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      for (final match in RegExp(
        r"docUrl\(\s*'([^']+)'",
      ).allMatches(file.readAsStringSync())) {
        names.add(match.group(1)!);
      }
    }
    expect(names, containsAll(['import_comic', 'comic_source']));
    for (final name in names) {
      expect(File('doc/$name.md').existsSync(), isTrue, reason: name);
      expect(File('doc/$name.en.md').existsSync(), isTrue, reason: name);
    }
  });
}
