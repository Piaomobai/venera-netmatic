import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/bundled.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/js_engine.dart';
import 'package:venera_netmatic/network/cookie_jar.dart';
import 'package:venera_netmatic/pages/comic_source_page.dart';
import 'package:venera_netmatic/utils/doc_link.dart';

/// Loading real scripts needs the native QuickJS library of flutter_qjs, which
/// `flutter test` does not build. On Linux, build it and set LD_LIBRARY_PATH.
String? get engineUnavailable {
  try {
    DynamicLibrary.open(
      Platform.isWindows
          ? 'flutter_qjs_plugin.dll'
          : Platform.isMacOS
          ? 'flutter_qjs.framework/flutter_qjs'
          : 'libflutter_qjs_plugin.so',
    );
    return null;
  } catch (_) {
    return 'QuickJS library not available';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every listed source is in the app or links to its author', () async {
    final entries = await BundledSources.list();
    expect(entries.length, greaterThan(100));
    final keys = <String>{};
    for (final entry in entries) {
      final key = entry['key'] as String;
      expect(keys.add(key), isTrue, reason: 'duplicate key $key');
      expect(entry['name'], isA<String>(), reason: key);
      expect(entry['version'], isA<String>(), reason: key);
      if (!BundledSources.isShipped(entry)) {
        expect(entry['url'], startsWith('https://'), reason: key);
        continue;
      }
      final script = await BundledSources.script(entry);
      expect(BundledSources.isMarked(script), isTrue, reason: key);
      expect(script, contains('extends ComicSource'), reason: key);
    }
    // The author of this one does not allow copies.
    final linked = await BundledSources.find('zerobyw');
    expect(BundledSources.isShipped(linked!), isFalse);
  });

  test('the licences and origins travel with the scripts', () async {
    for (final file in [
      'README.md',
      'README.en.md',
      'licenses/lz-string.txt',
      'licenses/keiyoushi_extensions-source.txt',
    ]) {
      final text = await rootBundle.loadString('comic_sources/$file');
      expect(text, isNotEmpty, reason: file);
    }
    expect(
      sourceOriginsUrl(locale: const Locale('zh', 'TW')),
      endsWith('/comic_sources/README.md'),
    );
    expect(
      sourceOriginsUrl(locale: const Locale('en', 'US')),
      endsWith('/comic_sources/README.en.md'),
    );
  });

  test('where an update of a built-in source comes from', () {
    BundledUpdate from(String installed, String shipped, String? listed) =>
        BundledSources.updateFrom(
          installed: installed,
          shipped: shipped,
          listed: listed,
        );
    // A fix shipped here is not replaced by an older or equal original.
    expect(from('1.2.1', '1.2.1', '1.2.0'), BundledUpdate.shipped);
    expect(from('1.2.1', '1.2.1', '1.2.1'), BundledUpdate.shipped);
    expect(from('1.2.1', '1.2.1', null), BundledUpdate.shipped);
    // A newer app brings a newer copy.
    expect(from('1.0.0', '1.1.0', '1.1.0'), BundledUpdate.shipped);
    // The list has moved past the app.
    expect(from('1.1.0', '1.1.0', '1.2.0'), BundledUpdate.download);
    // An older app must not take a source back.
    expect(from('1.3.0', '1.1.0', null), BundledUpdate.keep);
    expect(from('1.3.0', '1.1.0', '1.2.0'), BundledUpdate.keep);
  });

  group('installing built-in sources', () {
    late Directory dir;
    late Directory cookies;
    final manager = ComicSourceManager();

    Directory sources() => Directory('${dir.path}/comic_source');

    setUpAll(() async {
      if (engineUnavailable != null) return;
      // Gives the engine a cookie jar; the profile itself stays uninitialized.
      cookies = await Directory.systemTemp.createTemp('bundled-cookies-');
      App.dataPath = cookies.path;
      App.isInitialized = true;
      await JsEngine().init();
      App.isInitialized = false;
      // No list to ask: what the app ships is all there is.
      appdata.settings['comicSourceListUrl'] = '';
      appdata.settings['searchSources'] = <String>[];
    });

    tearDownAll(() async {
      if (engineUnavailable != null) return;
      SingleInstanceCookieJar.instance!.dispose();
      SingleInstanceCookieJar.instance = null;
      await cookies.delete(recursive: true);
    });

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('bundled-load-');
      App.dataPath = dir.path;
      await sources().create();
    });

    tearDown(() async {
      if (engineUnavailable == null) {
        await for (final file in sources().list()) {
          await file.delete();
        }
        await manager.reload();
      }
      // Settings are written in the background.
      await appdata.saveData(false);
      for (var attempt = 0; ; attempt++) {
        try {
          await dir.delete(recursive: true);
          break;
        } on FileSystemException {
          // A script's start-up hook may still be writing its data.
          if (attempt == 20) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    });

    test(
      'every shipped script loads under the key it is listed with',
      () async {
        final failures = <String>[];
        var count = 0;
        for (final entry in await BundledSources.list()) {
          if (!BundledSources.isShipped(entry)) continue;
          final key = entry['key'] as String;
          try {
            final source = await ComicSourcePage.installBundled(entry);
            if (source.key != key) failures.add('$key: loads as ${source.key}');
            if (source.version != entry['version']) {
              failures.add('$key: version ${source.version}');
            }
            count++;
          } catch (e) {
            failures.add('$key: $e');
          }
        }
        expect(failures, isEmpty);
        expect(ComicSource.all().length, count);
        await manager.reload();
        expect(manager.loadErrors, isEmpty);
        expect(ComicSource.all().length, count);
      },
    );

    test('an installed source is not overwritten', () async {
      final entry = (await BundledSources.find('baozi'))!;
      final own = '''
class Own extends ComicSource {
    name = "my own"
    key = "baozi"
    version = "0.0.1"
    url = ""
}
''';
      final file = File('${sources().path}/baozi.js');
      await file.writeAsString(own);
      await manager.reload();
      await expectLater(
        ComicSourcePage.installBundled(entry),
        throwsA(isA<ComicSourceParseException>()),
      );
      expect(await file.readAsString(), own);
      expect(await sources().list().length, 1);
      // Not installed from the app, so the app has no update for it.
      expect(await ComicSourcePage.bundledUpdates(), isEmpty);
    });

    test('an outdated built-in source is updated from the app, keeping its '
        'login and settings', () async {
      final entry = (await BundledSources.find('baozi'))!;
      final shipped = await BundledSources.script(entry);
      final installed = await ComicSourcePage.installBundled(entry);
      // The same script as an earlier app would have shipped it.
      final older = shipped.replaceFirst(
        RegExp('version *= *[\'"]${entry['version']}[\'"]'),
        'version = "0.0.1"',
      );
      expect(older, isNot(shipped));
      await File(installed.filePath).writeAsString(older);
      installed.data['account'] = ['user', 'password'];
      await installed.saveData();
      await manager.reload();

      expect(await ComicSourcePage.bundledUpdates(), {
        'baozi': entry['version'],
      });
      expect(await ComicSourcePage.checkComicSourceUpdate(), 1);
      expect(manager.availableUpdates, {'baozi': entry['version']});

      await ComicSourcePage.update(ComicSource.find('baozi')!, false);
      final updated = ComicSource.find('baozi')!;
      expect(updated.version, entry['version']);
      expect(updated.data['account'], ['user', 'password']);
      expect(await File(updated.filePath).readAsString(), shipped);
      expect(manager.availableUpdates, isEmpty);
    });

    test('a patched source is not updated back to the original', () async {
      final entry = (await BundledSources.find('manga_dex'))!;
      expect(entry['description'], contains('(patched)'));
      final source = await ComicSourcePage.installBundled(entry);
      // Its url is the unpatched upstream file.
      expect(source.url, startsWith('https://'));
      await ComicSourcePage.update(source, false);
      expect(
        await File(ComicSource.find('manga_dex')!.filePath).readAsString(),
        await BundledSources.script(entry),
      );
    });

    test('every script declares the version the list gives', () async {
      for (final entry in await BundledSources.list()) {
        if (!BundledSources.isShipped(entry)) continue;
        expect(
          BundledSources.versionOf(await BundledSources.script(entry)),
          entry['version'],
          reason: entry['key'],
        );
      }
    });

    test('the list file is the one the script installer reads', () async {
      final raw = jsonDecode(
        File('comic_sources/index.json').readAsStringSync(),
      );
      expect((raw as List).length, (await BundledSources.list()).length);
    });
  }, skip: engineUnavailable);
}
