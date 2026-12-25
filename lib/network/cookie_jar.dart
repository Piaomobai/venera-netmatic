import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/app.dart';

/// [Cookie] throws on characters browsers accept, such as a space. One such
/// cookie must not abort a whole webview login.
Cookie? tryCreateCookie(String name, String value) {
  try {
    return Cookie(name, value);
  } on FormatException {
    Log.warning("Network", "Skipped a cookie with invalid characters");
    return null;
  }
}

class CookieJarSql {
  late Database _db;

  final String path;

  CookieJarSql(this.path) {
    init();
  }

  void init() {
    try {
      _open();
    } on SqliteException catch (e) {
      // 11: SQLITE_CORRUPT, 26: SQLITE_NOTADB. The app cannot start without a
      // cookie database, so keep the damaged file and begin a new one.
      if (e.resultCode != 11 && e.resultCode != 26) rethrow;
      Log.error("Network", "Cookie database is damaged: ${e.message}");
      _db.dispose();
      File(path).renameSync('$path.corrupt');
      _open();
    }
  }

  void _open() {
    _db = sqlite3.open(path);
    if ((Platform.isMacOS || Platform.isLinux) && path != ':memory:') {
      final permissions = Process.runSync('chmod', ['600', path]);
      if (permissions.exitCode != 0) {
        _db.dispose();
        throw StateError('Could not protect cookie storage.');
      }
    }
    _db.execute('''
      CREATE TABLE IF NOT EXISTS cookies (
        name TEXT NOT NULL,
        value TEXT NOT NULL,
        domain TEXT NOT NULL,
        path TEXT,
        expires INTEGER,
        secure INTEGER,
        httpOnly INTEGER,
        PRIMARY KEY (name, domain, path)
      );
    ''');
    _db.execute('''CREATE TABLE IF NOT EXISTS source_cookies (
      source_key TEXT NOT NULL, name TEXT NOT NULL, domain TEXT NOT NULL,
      path TEXT NOT NULL, PRIMARY KEY(source_key, name, domain, path)
    )''');
  }

  static const _multiTenantSuffixes = {
    'github.io',
    'githubusercontent.com',
    'pages.dev',
    'workers.dev',
    'vercel.app',
    'netlify.app',
    'herokuapp.com',
    'appspot.com',
    'web.app',
    'firebaseapp.com',
    'cloudfront.net',
    'azurewebsites.net',
    'blogspot.com',
    's3.amazonaws.com',
  };

  void saveFromResponse(Uri uri, List<Cookie> cookies, {String? sourceKey}) {
    final host = uri.host.toLowerCase();
    final isIp = InternetAddress.tryParse(host) != null;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    for (var cookie in cookies) {
      final rawDomain = cookie.domain?.toLowerCase().replaceFirst(
        RegExp(r'^\.'),
        '',
      );
      final domain = rawDomain ?? host;
      if (domain.isEmpty) continue;
      String storedDomain;
      if (isIp) {
        if (rawDomain != null && rawDomain != host) continue;
        storedDomain = host;
      } else {
        if ((host != domain && !host.endsWith('.$domain')) ||
            _isPublicSuffix(domain)) {
          continue;
        }
        storedDomain = cookie.domain == null ? host : '.$domain';
      }
      final storedPath = cookie.path ?? '/';
      int? expiresMs;
      if (cookie.maxAge != null) {
        if (cookie.maxAge! <= 0) {
          _db.execute(
            'DELETE FROM cookies WHERE name = ? AND domain = ? AND path = ?;',
            [cookie.name, storedDomain, storedPath],
          );
          continue;
        }
        expiresMs = nowMs + cookie.maxAge! * 1000;
      } else if (cookie.expires != null) {
        expiresMs = cookie.expires!.millisecondsSinceEpoch;
        if (expiresMs <= nowMs) {
          _db.execute(
            'DELETE FROM cookies WHERE name = ? AND domain = ? AND path = ?;',
            [cookie.name, storedDomain, storedPath],
          );
          continue;
        }
      }
      cookie.domain = storedDomain;
      _db.execute(
        '''
        INSERT OR REPLACE INTO cookies (name, value, domain, path, expires, secure, httpOnly)
        VALUES (?, ?, ?, ?, ?, ?, ?);
      ''',
        [
          cookie.name,
          cookie.value,
          cookie.domain,
          storedPath,
          expiresMs,
          cookie.secure ? 1 : 0,
          cookie.httpOnly ? 1 : 0,
        ],
      );
      _own(cookie, sourceKey);
    }
  }

  void _own(Cookie cookie, String? sourceKey) {
    if (sourceKey == null) return;
    _db.execute('INSERT OR IGNORE INTO source_cookies VALUES (?, ?, ?, ?)', [
      sourceKey,
      cookie.name,
      cookie.domain,
      cookie.path ?? '/',
    ]);
  }

  /// Revoke cookies observed or created by this source, including after a
  /// worker restart. Other hosts' cookies and source data stay intact.
  void deleteForSource(String sourceKey) {
    _db.execute(
      '''DELETE FROM cookies WHERE (name, domain, path) IN
      (SELECT name, domain, path FROM source_cookies WHERE source_key = ?)''',
      [sourceKey],
    );
    _db.execute('DELETE FROM source_cookies WHERE source_key = ?', [sourceKey]);
  }

  /// Whether cookies may not be scoped to [domain] (an IP address or a
  /// public suffix such as `co.uk`).
  bool isPublicSuffix(String domain) => _isPublicSuffix(domain);

  bool _isPublicSuffix(String domain) {
    if (InternetAddress.tryParse(domain) != null) return true;
    if (_multiTenantSuffixes.contains(domain)) return true;
    final labels = domain.split('.');
    if (labels.length < 2) return true;
    const commonSecondLevel = {
      'ac',
      'co',
      'com',
      'edu',
      'go',
      'gov',
      'mil',
      'ne',
      'net',
      'or',
      'org',
    };
    return labels.length == 2 &&
        labels.last.length == 2 &&
        commonSecondLevel.contains(labels.first);
  }

  List<Cookie> _loadWithDomain(String domain) {
    var rows = _db.select(
      '''
      SELECT name, value, domain, path, expires, secure, httpOnly
      FROM cookies
      WHERE domain = ?;
    ''',
      [domain],
    );

    return rows
        .map(
          (row) => Cookie(row["name"] as String, row["value"] as String)
            ..domain = row["domain"] as String
            ..path = row["path"] as String
            ..expires = row["expires"] == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(row["expires"] as int)
            ..secure = row["secure"] == 1
            ..httpOnly = row["httpOnly"] == 1,
        )
        .toList();
  }

  List<String> _getAcceptedDomains(String host) {
    if (InternetAddress.tryParse(host) != null) {
      return <String>[host];
    }
    var acceptedDomains = <String>[host];
    var hostParts = host.split(".");
    for (var i = 0; i < hostParts.length - 1; i++) {
      acceptedDomains.add(".${hostParts.sublist(i).join(".")}");
    }
    return acceptedDomains;
  }

  List<Cookie> loadForRequest(Uri uri, {String? sourceKey}) {
    // if uri.host is example.example.com, acceptedDomains will be [".example.example.com", ".example.com", "example.com"]
    var acceptedDomains = _getAcceptedDomains(uri.host);

    var cookies = <Cookie>[];
    for (var domain in acceptedDomains) {
      cookies.addAll(_loadWithDomain(domain));
    }

    // check expires
    var expires = cookies.where(
      (cookie) =>
          cookie.expires != null && cookie.expires!.isBefore(DateTime.now()),
    );
    for (var cookie in expires) {
      _db.execute(
        '''
        DELETE FROM cookies
        WHERE name = ? AND domain = ? AND path = ?;
      ''',
        [cookie.name, cookie.domain, cookie.path],
      );
    }

    final accepted = cookies
        .where(
          (element) =>
              !expires.contains(element) &&
              (!element.secure || uri.scheme == 'https') &&
              _checkPathMatch(uri, element.path),
        )
        .toList();
    for (final cookie in accepted) {
      _own(cookie, sourceKey);
    }
    return accepted;
  }

  bool _checkPathMatch(Uri uri, String? cookiePath) {
    if (cookiePath == null) {
      return true;
    }

    if (cookiePath == uri.path) {
      return true;
    }

    if (cookiePath == "/") {
      return true;
    }

    if (cookiePath.endsWith("/")) {
      return uri.path.startsWith(cookiePath);
    }

    return uri.path.startsWith('$cookiePath/');
  }

  void saveFromResponseCookieHeader(
    Uri uri,
    List<String> cookieHeader, {
    String? sourceKey,
  }) {
    var cookies = <Cookie>[];
    for (var header in cookieHeader) {
      try {
        var cookie = Cookie.fromSetCookieValue(header);
        cookies.add(cookie);
      } catch (_) {
        Log.warning("Network", "Invalid Set-Cookie header");
        continue;
      }
    }
    saveFromResponse(uri, cookies, sourceKey: sourceKey);
  }

  String loadForRequestCookieHeader(Uri uri, {String? sourceKey}) {
    var cookies = loadForRequest(uri, sourceKey: sourceKey);
    var map = <String, Cookie>{};
    for (var cookie in cookies) {
      if (map.containsKey(cookie.name)) {
        if (cookie.domain![0] != '.' && map[cookie.name]!.domain![0] == '.') {
          map[cookie.name] = cookie;
        } else if (cookie.domain!.length > map[cookie.name]!.domain!.length) {
          map[cookie.name] = cookie;
        }
      } else {
        map[cookie.name] = cookie;
      }
    }
    return map.entries
        .map((cookie) => "${cookie.value.name}=${cookie.value.value}")
        .join("; ");
  }

  void delete(Uri uri, String name) {
    var acceptedDomains = _getAcceptedDomains(uri.host);
    for (var domain in acceptedDomains) {
      _db.execute(
        '''
        DELETE FROM cookies
        WHERE name = ? AND domain = ? AND path = ?;
      ''',
        [name, domain, uri.path],
      );
    }
  }

  void deleteUri(Uri uri) {
    var acceptedDomains = _getAcceptedDomains(uri.host);
    for (var domain in acceptedDomains) {
      _db.execute(
        '''
        DELETE FROM cookies
        WHERE domain = ?;
      ''',
        [domain],
      );
    }
  }

  void deleteAll() {
    _db.execute('''
      DELETE FROM cookies;
    ''');
    _db.execute('DELETE FROM source_cookies');
  }

  void dispose() {
    _db.dispose();
  }
}

class SingleInstanceCookieJar extends CookieJarSql {
  factory SingleInstanceCookieJar(String path) =>
      instance ??= SingleInstanceCookieJar._create(path);

  SingleInstanceCookieJar._create(super.path);

  static SingleInstanceCookieJar? instance;

  static Future<SingleInstanceCookieJar> createInstance() async {
    if (instance != null) {
      return instance!;
    }
    var dataPath = App.isInitialized
        ? App.dataPath
        : (await getApplicationSupportDirectory()).path;
    try {
      instance = SingleInstanceCookieJar("$dataPath/cookie.db");
    } catch (e, s) {
      // Headless reports the failure; the app is still usable without saved
      // logins, so it starts and keeps cookies for this run only.
      if (App.isHeadless) rethrow;
      Log.error("Network", "Cannot open the cookie database: $e", s);
      instance = SingleInstanceCookieJar(':memory:');
    }
    return instance!;
  }
}

class CookieManagerSql extends Interceptor {
  final CookieJarSql cookieJar;

  CookieManagerSql(this.cookieJar);

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    var cookies = cookieJar.loadForRequestCookieHeader(
      options.uri,
      sourceKey: options.extra['source_key'] as String?,
    );
    if (cookies.isNotEmpty) {
      if (options.headers["cookie"] != null) {
        cookies = "${options.headers["cookie"]}; $cookies";
      }
      options.headers["cookie"] = cookies;
    }
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    cookieJar.saveFromResponseCookieHeader(
      response.realUri,
      response.headers["set-cookie"] ?? [],
      sourceKey: response.requestOptions.extra['source_key'] as String?,
    );
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    handler.next(err);
  }
}
