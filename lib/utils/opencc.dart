import 'dart:convert';

import 'package:flutter/services.dart';

abstract class OpenCC {
  static late final Map<int, int> _s2t;
  static late final Map<int, int> _t2s;

  static Future<void> init() async {
    var data = await rootBundle.load("assets/opencc.txt");
    var txt = utf8.decode(data.buffer.asUint8List());
    _s2t = <int, int>{};
    _t2s = <int, int>{};
    for (var line in txt.split('\n')) {
      // A Windows checkout may have turned the line endings into CRLF.
      line = line.trimRight();
      if (line.isEmpty || line.startsWith('#') || line.length != 2) continue;
      var s = line.runes.elementAt(0);
      var t = line.runes.elementAt(1);
      _s2t[s] = t;
      _t2s[t] = s;
    }
    // The table maps each simplified character to one traditional form, so
    // other traditional forms of the same character would stay unconverted
    // (頭髮, 乾淨, 這裡, 著名). Add them for traditional-to-simplified only.
    const extra = {
      '髮': '发', '乾': '干', '幹': '干', '裡': '里', '裏': '里', '著': '着',
      '鬆': '松', '麵': '面', '鬍': '胡', '臺': '台', '檯': '台', '颱': '台',
      '隻': '只', '祇': '只', '製': '制', '複': '复', '鍾': '钟', '鐘': '钟',
      '餘': '余', '佔': '占', '彆': '别', '噁': '恶', '畫': '画', '劃': '划',
    };
    extra.forEach((t, s) => _t2s.putIfAbsent(t.runes.first, () => s.runes.first));
  }

  static bool hasChineseSimplified(String text) {
    for (var rune in text.runes) {
      if (_s2t.containsKey(rune)) {
        return true;
      }
    }
    return false;
  }

  static bool hasChineseTraditional(String text) {
    for (var rune in text.runes) {
      if (_t2s.containsKey(rune)) {
        return true;
      }
    }
    return false;
  }

  static String simplifiedToTraditional(String text) {
    var sb = StringBuffer();
    for (var rune in text.runes) {
      if (_s2t.containsKey(rune)) {
        sb.write(String.fromCharCodes([_s2t[rune]!]));
      } else {
        sb.write(String.fromCharCodes([rune]));
      }
    }
    return sb.toString();
  }

  static String traditionalToSimplified(String text) {
    var sb = StringBuffer();
    for (var rune in text.runes) {
      if (_t2s.containsKey(rune)) {
        sb.write(String.fromCharCodes([_t2s[rune]!]));
      } else {
        sb.write(String.fromCharCodes([rune]));
      }
    }
    return sb.toString();
  }
}
