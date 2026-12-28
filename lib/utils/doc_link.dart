import 'dart:ui';

import 'package:venera_netmatic/foundation/app.dart';

const _repository = 'https://github.com/Piaomobai/venera-netmatic/blob/main';
const _docRoot = '$_repository/doc';

/// The address of a document in `doc/` in the interface language.
///
/// Every document exists as `name.md` (Simplified Chinese) and `name.en.md`
/// (English). Both Chinese variants open the Chinese one.
String docUrl(String name, {Locale? locale}) {
  final isChinese = (locale ?? App.locale).languageCode == 'zh';
  return '$_docRoot/$name${isChinese ? '' : '.en'}.md';
}

/// The page listing where each built-in comic source comes from.
String sourceOriginsUrl({Locale? locale}) {
  final isChinese = (locale ?? App.locale).languageCode == 'zh';
  return '$_repository/comic_sources/README${isChinese ? '' : '.en'}.md';
}
