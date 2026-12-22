import 'dart:ui';

import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/utils/translations.dart';

/// Picacg's leaderboard API reports `totalLikes: 0` for most books and stale
/// values for others. Only the detail API has the real count, and one detail
/// request per card risks rate limits. The leaderboard does carry the views of
/// its own period, which is what it ranks by, so show those instead.
///
/// `leaderboardCount` exists only in leaderboard records. Latest, random,
/// category and search results never have it, so they keep their like counts.
///
/// Applied after the source script is loaded, so a source update cannot undo
/// it. `void` keeps function handles in JS.
const picacgRankingPatch = '''
void (() => {
  const source = ComicSource.sources.picacg;
  const parseComic = source.parseComic;
  if (typeof parseComic !== 'function') return;
  source.parseComic = function (comic) {
    const result = parseComic.call(this, comic);
    if (result && comic?.leaderboardCount !== undefined) {
      const views = comic.viewsCount ?? comic.leaderboardCount;
      result.description =
        Number.isSafeInteger(views) && views > 0 ? views + ' views' : '';
    }
    return result;
  };
})();
''';

final _views = RegExp(r'^(\d{1,16}) views$');

/// The localized, abbreviated text for a Picacg leaderboard card, or null when
/// [description] is anything else and must be shown as it is.
String? picacgRankingLabel(String sourceKey, String description) {
  if (sourceKey != 'picacg') return null;
  final match = _views.firstMatch(description);
  if (match == null) return null;
  return '@n views'.tlParams({
    'n': compactCount(int.parse(match.group(1)!), App.locale),
  });
}

/// Shortens counts from 10,000 up, e.g. `1.2万` or `12.3K`. Truncates instead
/// of rounding, so a value never shows as `10000万` or `1000K`.
String compactCount(int count, Locale locale) {
  // Other Chinese locales have no translation, so the word stays English there.
  final chinese =
      locale.languageCode == 'zh' &&
      (locale.countryCode == 'CN' || locale.countryCode == 'TW');
  // Chinese puts a space between a plain number and the following word.
  if (count < 10000) return chinese ? '$count ' : '$count';
  final traditional = locale.countryCode == 'TW';
  final units = chinese
      ? [
          (100000000, traditional ? ' 億' : ' 亿'),
          (10000, traditional ? ' 萬' : ' 万'),
        ]
      : [(1000000000, 'B'), (1000000, 'M'), (1000, 'K')];
  final (size, suffix) = units.firstWhere((unit) => count >= unit.$1);
  final tenths = count ~/ (size ~/ 10);
  final decimal = tenths % 10 == 0 ? '' : '.${tenths % 10}';
  return '${tenths ~/ 10}$decimal$suffix';
}
