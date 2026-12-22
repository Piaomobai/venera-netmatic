// Run with flutter test tool/picacg_ranking_js_test.dart after building macOS
// Release, or supply --dart-define=QJS_DIR=<native library directory>.
// Add --dart-define=PICACG_JS=<picacg.js> to check a real source script.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/js_engine.dart';

String _script(String name, String key) =>
    '''
class $name extends ComicSource {
  name = "$name";
  key = "$key";
  version = "1.0.0";
  minAppVersion = "1.0.0";
  search = {load: async () => ({comics: [], maxPage: 1})};
  comic = {
    loadInfo: async id => ({ title: id }),
    loadEp: async () => ({ images: [] })
  };
  parseComic(comic) {
    return new Comic({
      id: comic._id, title: comic.title, cover: '',
      description: `\${comic.totalLikes ?? comic.likesCount} likes`
    });
  }
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('only Picacg leaderboard records switch to views', () async {
    final original = Directory.current;
    const real = String.fromEnvironment('PICACG_JS');
    final picacg = real.isEmpty
        ? _script('Picacg', 'picacg')
        : await File(real).readAsString();
    final profile = await Directory.systemTemp.createTemp('picacg-ranking-');
    addTearDown(() async {
      Directory.current = original;
      await profile.delete(recursive: true);
    });
    App.dataPath = App.cachePath = profile.path;
    final sources = await Directory('${profile.path}/comic_source').create();
    await File('${sources.path}/picacg.js').writeAsString(picacg);
    await File(
      '${sources.path}/other.js',
    ).writeAsString(_script('Other', 'other'));
    Directory.current = Directory(
      const String.fromEnvironment(
        'QJS_DIR',
        defaultValue:
            'build/macos/Build/Products/Release/Venera Netmatic.app/Contents/Frameworks',
      ),
    );
    final engine = JsEngine();
    await engine.init();
    final manager = ComicSourceManager();
    String parse(String key, Map<String, Object?> fields) =>
        engine.runCode(
              'ComicSource.sources.$key.parseComic(${jsonEncode({
                '_id': 'id',
                'title': 'Book',
                'thumb': {'fileServer': '', 'path': ''},
                ...fields,
              })}).description',
            )
            as String;
    // Reloading must not stack the patch or leak function handles.
    for (var i = 0; i < 3; i++) {
      await manager.reload();
      expect(ComicSource.find('picacg'), isNotNull);
      expect(ComicSource.find('other'), isNotNull);
      final ranked = {
        'totalLikes': 0,
        'viewsCount': 4315,
        'leaderboardCount': 4315,
      };
      expect(parse('picacg', ranked), '4315 views');
      expect(parse('other', ranked), '0 likes');
      expect(
        parse('picacg', {'totalLikes': 0, 'leaderboardCount': 12}),
        '12 views',
      );
      for (final missing in [null, 0, -1, '12', 1.5]) {
        expect(
          parse('picacg', {
            'totalLikes': 5,
            'viewsCount': missing,
            'leaderboardCount': missing,
          }),
          '',
        );
      }
      // Search, category, latest and random records have no leaderboardCount.
      expect(
        parse('picacg', {'totalLikes': 8, 'likesCount': 8, 'totalViews': 99}),
        '8 likes',
      );
    }
    manager.remove('picacg');
    manager.remove('other');
    engine.runCode('ComicSource.sources = {}; this.temp = null; void 0');
    expect(engine.dispose, returnsNormally);
  });
}
