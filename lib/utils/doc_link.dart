import 'dart:ui';

import 'package:venera_netmatic/foundation/app.dart';

const _docRoot = 'https://github.com/Piaomobai/venera-netmatic/blob/main/doc';

/// The address of a document in `doc/` in the interface language.
///
/// Every document exists as `name.md` (Simplified Chinese) and `name.en.md`
/// (English). Both Chinese variants open the Chinese one.
String docUrl(String name, {Locale? locale}) {
  final isChinese = (locale ?? App.locale).languageCode == 'zh';
  return '$_docRoot/$name${isChinese ? '' : '.en'}.md';
}
