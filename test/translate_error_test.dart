import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/network/app_dio.dart';

void main() {
  test('every explanation of a network error is translated', () {
    final table =
        jsonDecode(File('assets/translation.json').readAsStringSync()) as Map;
    for (final language in ['zh_CN', 'zh_TW']) {
      for (final text in MyLogInterceptor.explanations) {
        expect((table[language] as Map)[text], isNotNull, reason: text);
      }
    }
  });

  test('what the website said is kept', () {
    expect(
      translateError(
        'DioException [bad response]: Invalid Status Code: 418. x',
      ),
      'Invalid Status Code: 418. x',
    );
  });
}
