import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/notify/webhook_notifier.dart';

void main() {
  final translations = Map<String, dynamic>.from(
    jsonDecode(File('assets/translation.json').readAsStringSync()) as Map,
  );

  for (final language in ['zh_CN', 'zh_TW']) {
    final texts = translations[language] as Map;

    test('$language: the damaged library notice names its button', () {
      const notice =
          'Your comic files are still there. Restore local downloads to list them again.';
      expect(texts[notice], contains(texts['Restore local downloads']));
    });

    test('$language: what is wrong with a webhook is translated', () {
      for (final (url, format) in [
        ('ftp://example.com', 'generic'),
        ('https://example.com', 'telegram'),
        ('https://example.com', 'ntfy'),
      ]) {
        try {
          WebhookNotifier.normalize(url: url, format: format);
          fail('$url was accepted for $format');
        } on ArgumentError catch (e) {
          expect(texts, contains(e.message));
        }
      }
    });
  }
}
