import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('shell variables before non-ASCII text are braced', () {
    // The bash 3.2 that comes with macOS reads the first bytes of a following
    // full-width character as part of the name, so `$sdk）` stops a `set -u`
    // script with "unbound variable". Write `${sdk}）`.
    final unbraced = RegExp(r'\$[A-Za-z_][A-Za-z0-9_]*(?=[^\x00-\x7F])');
    final found = <String>[];
    for (final file in Directory('tool').listSync().whereType<File>()) {
      if (!file.path.endsWith('.sh')) continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        for (final match in unbraced.allMatches(lines[i])) {
          found.add('${file.path}:${i + 1}: ${match[0]}');
        }
      }
    }
    expect(found, isEmpty);
  });
}
