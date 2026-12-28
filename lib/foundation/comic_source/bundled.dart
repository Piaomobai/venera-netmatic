import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';

/// Where the update of a source installed from the app's copy comes from.
enum BundledUpdate {
  /// The source list has something newer than the app: its `url`, as usual.
  download,

  /// The installed script is newer than the app's: nothing to replace it with.
  keep,

  /// The app's copy.
  shipped,
}

/// The comic sources shipped inside the app: `comic_sources/` in the
/// repository, declared as assets so every platform carries the same files.
///
/// Nothing is installed by itself. An entry of `index.json` with a `fileName`
/// is a script in the app; one with a `url` is only a link to its author's file.
abstract final class BundledSources {
  static const directory = 'comic_sources';

  /// First line of a script installed from the app's own copy. It stays with
  /// the file, data sync included, and keeps updates on that copy.
  static const marker = '// venera-netmatic: bundled source';

  static List<Map<String, dynamic>>? _list;

  static Future<List<Map<String, dynamic>>> list() async =>
      _list ??= List.unmodifiable([
        for (final entry
            in jsonDecode(await rootBundle.loadString('$directory/index.json'))
                as List)
          Map<String, dynamic>.unmodifiable(entry as Map),
      ]);

  static Future<Map<String, dynamic>?> find(String key) async {
    for (final entry in await list()) {
      if (entry['key'] == key) return entry;
    }
    return null;
  }

  /// Whether the script of [entry] is in the app.
  static bool isShipped(Map<String, dynamic> entry) => entry['url'] == null;

  /// The marked script of a shipped [entry].
  static Future<String> script(Map<String, dynamic> entry) async {
    final js = await rootBundle.loadString(
      '$directory/${entry['fileName']}',
      cache: false,
    );
    // A byte order mark must not end up in the middle of the file.
    return '$marker\n${js.startsWith('\uFEFF') ? js.substring(1) : js}';
  }

  /// The version a script declares, without running it.
  static String? versionOf(String script) => RegExp(
    r'''^\s*version\s*=\s*["']([^"']+)["']''',
    multiLine: true,
  ).firstMatch(script)?.group(1);

  static bool isMarked(String script) => script.startsWith(marker);

  /// The app's copy wins unless the source list has something newer than it,
  /// so a fix made to a shipped script is not replaced by the unfixed
  /// original. An app older than the installed script must not take it back.
  static BundledUpdate updateFrom({
    required String installed,
    required String shipped,
    String? listed,
  }) {
    if (listed != null &&
        compareSemVer(listed, shipped) &&
        compareSemVer(listed, installed)) {
      return BundledUpdate.download;
    }
    return compareSemVer(installed, shipped)
        ? BundledUpdate.keep
        : BundledUpdate.shipped;
  }
}
