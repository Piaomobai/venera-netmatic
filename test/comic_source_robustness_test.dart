import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/js_engine.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/network/cookie_jar.dart';
import 'package:venera_netmatic/pages/comic_source_page.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';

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

/// The tests share one engine, and the file's `const` cannot be declared twice.
Future<void> _loadHeadlessRuntime() async {
  await JsEngine().init();
  if (JsEngine().runCode('typeof HeadlessSourceRuntime') == 'undefined') {
    JsEngine().runCode(File('assets/headless_source.js').readAsStringSync());
  }
}

String script(String key, {String version = '1.0.0', String body = ''}) =>
    '''
class Fixture_$key extends ComicSource {
    name = "$key"
    key = "$key"
    version = "$version"
    url = ""
    $body
}
''';

/// A source with only the parts re-login touches.
ComicSource accountSource(LoginFunction? login, Object? account) {
  final source = ComicSource(
    'fixture',
    'fixture',
    AccountConfig(login, null, null, () {}, null, null, null, null),
    null,
    null,
    null,
    const [],
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    'fixture.js',
    '',
    '1.0.0',
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    false,
    false,
    null,
    null,
    false,
  );
  if (account != null) source.data['account'] = account;
  return source;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('source options keep every value', () {
    expect(parseSourceOptions(['-All', 'a-A-1', 'none', '']), {
      '': 'All',
      'a': 'A-1',
    });
    // "-views" sorts descending. Read as an empty value, only the last stays.
    expect(parseSourceOptions(['-update-New', '-views-Hot', 'views-Cold']), {
      '-update': 'New',
      '-views': 'Hot',
      'views': 'Cold',
    });
    expect(parseSourceOptions(null), isEmpty);
  });

  test('the update date is found when more follows it', () {
    String? found(String? time) => ComicDetails.fromJson({
      'title': 't',
      'cover': '',
      'tags': <String, dynamic>{},
      'sourceKey': 's',
      'comicId': 'c',
      'updateTime': time,
    }).findUpdateTime();
    expect(found('2025-03-04'), '2025-3-4');
    expect(found('2025-03-04 12:30'), '2025-3-4');
    expect(found('2025-03-04T12:30:00Z'), '2025-3-4');
    expect(found('2025-03-04|chapter-id|zh'), '2025-3-4');
    expect(found('3 days ago'), isNull);
    expect(found('2025-13-04'), isNull);
  });

  group('versions from scripts and source lists', () {
    test('short, prefixed or empty versions do not throw', () {
      expect(compareSemVer('1.1', '1.0.0'), isTrue);
      expect(compareSemVer('1.0', '1.0.0'), isFalse);
      expect(compareSemVer('v2', '1.9.9'), isTrue);
      expect(compareSemVer('', '1.0.0'), isFalse);
      expect(compareSemVer('abc', '1.0.0'), isFalse);
      expect(compareSemVer('1.0.0', '1.0.0-beta'), isTrue);
    });

    test('a source list skips broken entries and rejects junk', () {
      final list = ComicSourcePage.parseSourceList(
        jsonEncode([
          {'key': 'a', 'name': 'A', 'version': 1},
          {'key': 'b', 'name': 'B'},
          {'name': 'no key', 'version': '1.0.0'},
          'text',
          null,
        ]),
      );
      expect(list.map((e) => e['key']), ['a']);
      expect(list.single['version'], '1');
      for (final junk in ['<html>502</html>', '{"error":1}', '']) {
        expect(
          () => ComicSourcePage.parseSourceList(junk),
          throwsFormatException,
        );
      }
    });

    test('relative entries resolve against the list on screen', () {
      expect(
        ComicSourcePage.resolveSourceUrl('https://h/new/index.json', {
          'fileName': 'a.js',
        }),
        'https://h/new/a.js',
      );
      expect(
        ComicSourcePage.resolveSourceUrl('https://h/new/index.json', {}),
        isNull,
      );
    });

    test('script file names are loadable and writable', () {
      expect(ComicSourceParser.scriptFileName('a.js?token=1'), 'a.js');
      expect(ComicSourceParser.scriptFileName('abcjs'), 'abcjs.js');
      expect(ComicSourceParser.scriptFileName('a:b*c'), 'a_b_c.js');
      expect(ComicSourceParser.scriptFileName('..'), 'source.js');
    });
  });

  group('re-login', () {
    test('requests expiring together share one login', () async {
      var logins = 0;
      final gate = Completer<void>();
      final source = accountSource((_, _) async {
        logins++;
        await gate.future;
        return const Res(true);
      }, ['user', 'password']);
      final all = Future.wait([for (var i = 0; i < 5; i++) source.reLogin()]);
      gate.complete();
      expect(await all, everyElement(isTrue));
      expect(logins, 1);
    });

    test('a failed re-login is not repeated straight away', () async {
      var logins = 0;
      final source = accountSource((_, _) async {
        logins++;
        return const Res.error('wrong password');
      }, ['user', 'password']);
      expect(await source.reLogin(), isFalse);
      expect(await source.reLogin(), isFalse);
      expect(logins, 1);
    });

    test('cookie and webview logins have nothing to replay', () async {
      var logins = 0;
      final source = accountSource((_, _) async {
        logins++;
        return const Res(true);
      }, 'ok');
      expect(await source.reLogin(), isFalse);
      expect(await accountSource(null, 'ok').reLogin(), isFalse);
      expect(logins, 0);
    });
  });

  test('an expired session (401) is not retried', () {
    expect(
      SourceRequestThrottle.isRetryable('Invalid status code: 401'),
      isFalse,
    );
    expect(
      SourceRequestThrottle.isRetryable('Invalid status code: 502'),
      isTrue,
    );
  });

  group('cookies', () {
    test('a value browsers allow but dart:io rejects is skipped', () {
      expect(tryCreateCookie('consent', 'a b'), isNull);
      expect(tryCreateCookie('session', 'abc')?.value, 'abc');
    });

    test('a damaged database is set aside instead of blocking start', () async {
      final dir = await Directory.systemTemp.createTemp('cookie-damaged-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/cookie.db';
      await File(path).writeAsString('this is not a database' * 100);
      final jar = CookieJarSql(path);
      addTearDown(jar.dispose);
      jar.saveFromResponseCookieHeader(Uri.parse('https://example.com/'), [
        'a=1',
      ]);
      expect(
        jar.loadForRequestCookieHeader(Uri.parse('https://example.com/')),
        'a=1',
      );
      expect(File('$path.corrupt').existsSync(), isTrue);
    });
  });

  group('loading scripts', () {
    late Directory dir;
    late Directory cookies;
    final manager = ComicSourceManager();

    File sourceFile(String name) => File('${dir.path}/comic_source/$name');
    List<String> keys() => (ComicSource.all().map((e) => e.key).toList()..sort());

    setUpAll(() async {
      if (engineUnavailable != null) return;
      // Gives the engine a cookie jar; the profile itself stays uninitialized.
      cookies = await Directory.systemTemp.createTemp('source-cookies-');
      App.dataPath = cookies.path;
      App.isInitialized = true;
      await JsEngine().init();
      App.isInitialized = false;
    });

    tearDownAll(() async {
      if (engineUnavailable != null) return;
      SingleInstanceCookieJar.instance!.dispose();
      SingleInstanceCookieJar.instance = null;
      await cookies.delete(recursive: true);
    });

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('source-load-');
      App.dataPath = dir.path;
      await Directory('${dir.path}/comic_source').create();
    });

    tearDown(() async {
      if (engineUnavailable == null) {
        await for (final file in Directory('${dir.path}/comic_source').list()) {
          await file.delete();
        }
        await manager.reload();
      }
      await dir.delete(recursive: true);
    });

    // Scripts in these tests reach the server with Dart's own client; the
    // app's client needs a native library that tests do not load.
    Future<HttpServer> website(
      Future<void> Function(HttpRequest request) answer,
    ) async {
      // The test binding would answer every request with 400 by itself.
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = overrides);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen(answer);
      return server;
    }

    test('an unusual status carries what the website said', () async {
      var body = '{"message": "Please update the app.\\n"}';
      var status = 210;
      final server = await website((request) async {
        request.response.statusCode = status;
        request.response.headers.contentType = ContentType.json;
        request.response.add(utf8.encode(body));
        await request.response.close();
      });
      await sourceFile('a.js').writeAsString(
        script(
          'a',
          body:
              'comic = {loadEp: async () => { '
              'let res = await Network.get('
              '"http://127.0.0.1:${server.port}/", {http_client: "dart:io"}); '
              'throw `Invalid status code: \${res.status}` }}',
        ),
      );
      await manager.reload();
      expect(manager.loadErrors, isEmpty);
      final load = ComicSource.find('a')!.loadComicPages!;
      var result = await load('1', '1');
      expect(
        result.errorMessage,
        'Invalid status code: 210 (website: Please update the app.)',
      );
      // The website's words do not change whether the request is retried.
      expect(
        SourceRequestThrottle.isRetryable(
          'Invalid status code: 502 (website: 404 login)',
        ),
        isTrue,
      );
      expect(
        SourceRequestThrottle.isRateLimited(
          'Invalid status code: 210 (website: rate limit)',
        ),
        isFalse,
      );
      // A later answer without a message must not repeat the old one.
      body = '<html></html>';
      result = await load('1', '1');
      expect(result.errorMessage, 'Invalid status code: 210');
    });

    test('a start-up request that failed is made again later', () async {
      var online = false;
      final server = await website((request) async {
        request.response.statusCode = online ? 200 : 503;
        request.response.write(online ? 'fresh' : '');
        await request.response.close();
      });
      await sourceFile('a.js').writeAsString(
        script(
          'a',
          body:
              'domain = "built-in"\n    runs = 0\n    '
              'async init() { this.runs++; let res = await Network.get('
              '"http://127.0.0.1:${server.port}/", {http_client: "dart:io"}); '
              'if (res.status === 200) this.domain = res.body }',
        ),
      );
      final delay = ComicSource.initRefreshDelay;
      addTearDown(() => ComicSource.initRefreshDelay = delay);
      await manager.reload();
      final source = ComicSource.find('a')!;
      Object? value(String name) =>
          JsEngine().runCode('ComicSource.sources.a.$name');
      await source.ensureInitialized();
      expect(value('domain'), 'built-in');
      online = true;
      // Callers right after it are not held up by another attempt.
      await source.ensureInitialized();
      expect(value('runs'), 1);
      ComicSource.initRefreshDelay = Duration.zero;
      await source.ensureInitialized();
      expect(value('domain'), 'fresh');
      expect(value('runs'), 2);
      await source.ensureInitialized();
      expect(value('runs'), 2);
    });

    test('a source may omit sections and minAppVersion', () async {
      await sourceFile('a.js').writeAsString(script('a'));
      await sourceFile('b.js').writeAsString(
        script(
          'b',
          body:
              'category = {title: "b", parts: [{name: "x", type: "fixed", '
              'categories: []}]}\n    favorites = {loadComics: () => null}',
        ),
      );
      await manager.reload();
      expect(manager.loadErrors, isEmpty);
      expect(keys(), ['a', 'b']);
    });

    test('removing a favorite passes the favorite id to the source', () async {
      await sourceFile('a.js').writeAsString(
        script(
          'a',
          body:
              'account = {login: () => true}\n    '
              'favorites = {addOrDelFavorite: (...args) => '
              '{ ComicSource.sources.a.received = args }, '
              'loadComics: () => null}',
        ),
      );
      await manager.reload();
      final source = ComicSource.find('a')!;
      source.data['account'] = ['user', 'password'];
      final res = await source.favoriteData!.addOrDelFavorite!(
        'comic',
        'folder',
        false,
        'favorite',
      );
      expect(res.error, isFalse);
      expect(
        JsEngine().runCode('ComicSource.sources.a.received'),
        ['comic', 'folder', false, 'favorite'],
      );
    });

    test('a page count that is not a number counts as unknown', () async {
      await sourceFile('a.js').writeAsString(
        script(
          'a',
          body:
              'search = {load: () => ({comics: [], maxPage: 0 / 0}), '
              'optionList: []}',
        ),
      );
      await manager.reload();
      final res = await ComicSource.find('a')!.searchPageData!.loadPage!(
        'x',
        1,
        const [],
      );
      expect(res.error, isFalse, reason: res.errorMessage);
      // Headless encodes this value as JSON, which has no NaN.
      expect(res.subData, isNull);
    });

    test('an element node converts to an element', () {
      expect(
        JsEngine().runCode('''
(() => {
  const doc = new HtmlDocument('<div>text<b>bold</b></div>');
  const nodes = doc.querySelector('div').nodes;
  const result = nodes.map((n) => n.toElement()?.localName ?? n.type);
  doc.dispose();
  return result;
})()'''),
        ['text', 'b'],
      );
    });

    test('overlapping reloads register each source once', () async {
      await sourceFile('a.js').writeAsString(script('a'));
      await sourceFile('b.js').writeAsString(script('b'));
      await Future.wait([manager.reload(), manager.reload(), manager.reload()]);
      expect(keys(), ['a', 'b']);
      expect(manager.loadErrors, isEmpty);
    });

    test('a failed init is not rerun by every caller', () async {
      await sourceFile('a.js').writeAsString(
        script(
          'a',
          body:
              'init() { this.calls = (this.calls || 0) + 1; '
              'throw new Error("offline") }',
        ),
      );
      await manager.reload();
      final source = ComicSource.find('a')!;
      int calls() =>
          JsEngine().runCode('ComicSource.sources.a.calls') as int;
      await expectLater(source.ensureInitialized(), throwsA(anything));
      await expectLater(source.ensureInitialized(), throwsA(anything));
      expect(calls(), 1);
      // Saving data, as a login does, allows the next attempt at once.
      await source.saveData();
      await expectLater(source.ensureInitialized(), throwsA(anything));
      expect(calls(), 2);
    });

    test('logging out revokes the cookies a source used', () async {
      // Redeclaring `fetch` must still be allowed next to the scoped one.
      for (final (key, extra) in [('a', ''), ('b', 'var fetch = null;')]) {
        await sourceFile('$key.js').writeAsString(
          '$extra\n${script(key, body: """
    signIn() {
      Network.setCookies("https://$key.example/", [
        new Cookie({name: "session", value: "$key", domain: "$key.example"}),
      ]);
    }
    account = {logout: () => { Network.deleteCookies("bare.example"); }}
""")}',
        );
      }
      await manager.reload();
      expect(keys(), ['a', 'b']);
      final jar = SingleInstanceCookieJar.instance!;
      String sent(String host) =>
          jar.loadForRequestCookieHeader(Uri.parse('https://$host/'));
      for (final key in ['a', 'b']) {
        JsEngine().runCode('ComicSource.sources.$key.signIn()');
        expect(sent('$key.example'), 'session=$key');
      }

      jar.deleteForSource('a');
      expect(sent('a.example'), isEmpty);
      expect(sent('b.example'), 'session=b');

      // Scripts may pass a host without `https://`.
      jar.saveFromResponse(Uri.parse('https://bare.example/'), [
        Cookie('session', 'bare'),
      ]);
      ComicSource.find('a')!.account!.logout();
      expect(sent('bare.example'), isEmpty);
      jar.deleteAll();
    });

    test('a script may overwrite a setting with a plain value', () async {
      await sourceFile('a.js').writeAsString(
        script(
          'a',
          body:
              'settings = {url: {type: "input", title: "URL", default: "x"}, '
              'on: {type: "switch", title: "On", default: true}}',
        ),
      );
      await manager.reload();
      final source = ComicSource.find('a')!;
      JsEngine().runCode(
        'ComicSource.sources.a.settings.url = "y";'
        'ComicSource.sources.a.settings.on.default = false; void 0',
      );
      final settings = source.getSettingsDynamic()!;
      expect(settings['url'], source.settings!['url']);
      expect(settings['on']!['default'], isFalse);
      expect(settings.keys, ['url', 'on']);
    });

    test('a damaged data file does not take the source with it', () async {
      await sourceFile('a.js').writeAsString(script('a'));
      for (final damaged in ['', '{"account": ["u",', '[1]']) {
        await sourceFile('a.data').writeAsString(damaged);
        await manager.reload();
        expect(keys(), ['a'], reason: damaged);
        expect(sourceFile('a.data.corrupt').readAsStringSync(), damaged);
      }
    });

    test('a restore still fails on a damaged data file', () async {
      await sourceFile('a.js').writeAsString(script('a'));
      await sourceFile('a.data').writeAsString('{');
      appdata.restoring = true;
      addTearDown(() => appdata.restoring = false);
      await manager.reload();
      expect(manager.loadErrors, isNotEmpty);
      expect(sourceFile('a.data').existsSync(), isTrue);
    });

    test('a reload keeps data that is still being written', () async {
      await sourceFile('a.js').writeAsString(script('a'));
      await manager.reload();
      final source = ComicSource.find('a')!;
      source.data['account'] = ['user', 'password'];
      unawaited(source.saveData());
      await manager.reload();
      expect(ComicSource.find('a')!.isLogged, isTrue);
    });

    test('an update to another key keeps the installed source', () async {
      await sourceFile('a.js').writeAsString(script('a'));
      await manager.reload();
      final source = ComicSource.find('a')!;
      await expectLater(
        ComicSourcePage.installUpdate(source, script('other')),
        throwsA(isA<ComicSourceParseException>()),
      );
      expect(keys(), ['a']);
      expect(sourceFile('a.js').readAsStringSync(), script('a'));

      await expectLater(
        ComicSourcePage.installUpdate(source, '<html>503</html>'),
        throwsA(isA<ComicSourceParseException>()),
      );
      expect(keys(), ['a']);

      await ComicSourcePage.installUpdate(
        ComicSource.find('a')!,
        script('a', version: '1.1.0'),
      );
      expect(ComicSource.find('a')!.version, '1.1.0');
    });
  }, skip: engineUnavailable);

  test('a rate limited login is not reported as a wrong password', () async {
    await _loadHeadlessRuntime();
    String failure(String error) => JsEngine().runCode(
      'HeadlessSourceRuntime.failure(${jsonEncode(error)}, null).message',
    );
    expect(failure('Invalid status code: 429'), 'auth_rate_limited');
    expect(failure('Too Many Requests'), 'auth_rate_limited');
    expect(failure('Invalid status code: 503'), 'auth_network_error');
    expect(failure('Request timed out'), 'auth_network_error');
    expect(failure('Invalid password'), 'authentication_failed');
  }, skip: engineUnavailable);

  test('an unreachable source says which host and why', () async {
    await _loadHeadlessRuntime();
    String message(String url, String error) => JsEngine().runCode(
      'HeadlessSourceRuntime.unreachable('
      '${jsonEncode(url)}, ${jsonEncode(error)}).message',
    );
    // The address can carry a token, so only the host is kept.
    const url = 'https://user:secret@api.example.com:8443/a/token123?key=abc';
    expect(
      message(
        url,
        'DioException: [RhttpConnectionException] Connection error. '
        'URL: $url (error sending request for url ($url): client error '
        '(Connect): dns error: failed to lookup address information)',
      ),
      'auth_network_error {api.example.com:8443: DNS lookup failed}',
    );
    for (final (raw, reason) in [
      ('tcp connect error: Connection refused (os error 111)',
          'connection refused'),
      ('[RhttpTimeoutException] Request timed out. URL: $url', 'timed out'),
      ('DioException [receive timeout]', 'timed out'),
      ('[RhttpInvalidCertificateException] Invalid certificate. bad URL: $url',
          'certificate not accepted'),
      ('something else at $url', 'connection failed'),
    ]) {
      expect(
        message(url, raw),
        'auth_network_error {api.example.com:8443: $reason}',
      );
    }
    expect(message('', 'x'), 'auth_network_error {connection failed}');
  }, skip: engineUnavailable);
}
