import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';

void main() {
  test('every Chinese system locale maps to an existing translation', () {
    const cn = Locale('zh', 'CN');
    const tw = Locale('zh', 'TW');
    Locale script(String script, [String? country]) => Locale.fromSubtags(
      languageCode: 'zh',
      scriptCode: script,
      countryCode: country,
    );
    expect(normalizeLocale(const Locale('zh')), cn);
    expect(normalizeLocale(const Locale('zh', 'SG')), cn);
    expect(normalizeLocale(script('Hans')), cn);
    expect(normalizeLocale(script('Hans', 'HK')), cn);
    expect(normalizeLocale(const Locale('zh', 'TW')), tw);
    expect(normalizeLocale(const Locale('zh', 'HK')), tw);
    expect(normalizeLocale(const Locale('zh', 'MO')), tw);
    expect(normalizeLocale(script('Hant')), tw);
    expect(normalizeLocale(script('Hant', 'HK')), tw);
    expect(normalizeLocale(const Locale('ja', 'JP')), const Locale('ja', 'JP'));
  });

  // A server or container without LANG reports the "C" locale; comic sources
  // pick titles by locale and MangaDex returned empty ones for it.
  test('a system without a locale is treated as English', () {
    for (final code in ['C', 'POSIX', 'und']) {
      expect(normalizeLocale(Locale(code)), const Locale('en', 'US'));
    }
  });

  // MangaDex left titles empty for a Japanese or Korean system.
  test('comic sources see English for languages they have no titles for', () {
    for (final code in ['ja', 'ko', 'fr']) {
      expect(sourceLocale(Locale(code, 'XX')), const Locale('en', 'US'));
    }
    for (final locale in const [
      Locale('zh', 'CN'),
      Locale('zh', 'TW'),
      Locale('en', 'GB'),
    ]) {
      expect(sourceLocale(locale), locale);
    }
  });
}
