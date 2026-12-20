// Run with flutter test tool/comic_source_reload_test.dart after building
// macOS Release, or supply --dart-define=QJS_DIR=<native library directory>.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/js_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('source reload keeps callbacks in JS and releases the runtime', () async {
    final original = Directory.current;
    final profile = await Directory.systemTemp.createTemp('source-reload-');
    addTearDown(() async {
      Directory.current = original;
      await profile.delete(recursive: true);
    });
    App.dataPath = App.cachePath = profile.path;
    final sources = await Directory('${profile.path}/comic_source').create();
    await File('${sources.path}/sample.js').writeAsString('''
class Sample extends ComicSource {
  name = "Sample";
  key = "sample";
  version = "1.0.0";
  minAppVersion = "1.0.0";
  search = {load: async () => ({comics: [], maxPage: 1})};
  comic = {
    loadInfo: async id => ({ title: id }),
    loadEp: async () => ({ images: [] })
  };
}
''');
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
    for (var i = 0; i < 25; i++) {
      await manager.reload();
      await ComicSource.find('sample')!.ensureInitialized();
      expect(
        await engine.runCode("ComicSource.sources.sample.comic.loadInfo('ok')"),
        {'title': 'ok'},
      );
    }
    manager.remove('sample');
    engine.runCode('ComicSource.sources = {}; this.temp = null; void 0');
    // flutter_qjs reports outstanding function handles as an exception on close.
    expect(engine.dispose, returnsNormally);
  });
}
