import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, visibleForTesting;
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/log.dart';

import 'cbz_stream.dart';
import 'opds_library.dart';

const opdsServerVersion = '1';

class OpdsServerConfig {
  const OpdsServerConfig({
    required this.address,
    required this.port,
    this.username = '',
    this.password = '',
    this.includeNas = true,
  });

  final InternetAddress address;
  final int port;
  final String username;
  final String password;
  final bool includeNas;

  bool get requiresAuth => password.isNotEmpty;

  /// GUI settings. The GUI server listens on every interface so other
  /// devices in the LAN can connect; a password is required to enable it.
  static OpdsServerConfig? fromSettings() {
    final raw = appdata.settings['opdsServer'];
    if (raw is! Map || raw['enabled'] != true) return null;
    final port = (raw['port'] as num?)?.toInt() ?? 8081;
    return OpdsServerConfig(
      address: InternetAddress.anyIPv4,
      port: port,
      username: '${raw['username'] ?? 'venera'}',
      password: '${raw['password'] ?? ''}',
      includeNas: raw['includeNas'] != false,
    );
  }

  /// `HOST:PORT`, `[IPv6]:PORT` or `PORT` (all interfaces).
  static (InternetAddress, int)? parseListen(String value) {
    final port = int.tryParse(value);
    if (port != null) {
      return port > 0 && port < 65536 ? (InternetAddress.anyIPv4, port) : null;
    }
    final match = RegExp(r'^\[?([^\]]+?)\]?:(\d+)$').firstMatch(value.trim());
    if (match == null) return null;
    final p = int.tryParse(match.group(2)!);
    if (p == null || p < 1 || p > 65535) return null;
    final host = match.group(1)!;
    final address = host == 'localhost'
        ? InternetAddress.loopbackIPv4
        : InternetAddress.tryParse(host);
    return address == null ? null : (address, p);
  }
}

/// A read-only OPDS 1.2 catalog with the OPDS Page Streaming Extension.
///
/// KOReader, Panels, Chunky, Librera, Moon+ Reader, Kybook and other OPDS
/// readers can browse the local library and the NAS libraries, stream pages
/// one by one (PSE) or download a chapter as CBZ generated on the fly.
class OpdsServer with ChangeNotifier {
  OpdsServer._();

  static final OpdsServer instance = OpdsServer._();

  HttpServer? _server;
  OpdsServerConfig? _config;
  Object? lastError;

  /// Overrides the libraries in tests.
  @visibleForTesting
  List<OpdsLibrary> Function()? librariesOverride;

  bool get isRunning => _server != null;

  int? get port => _server?.port;

  OpdsServerConfig? get config => _config;

  /// start/stop run one at a time: the start-up call from init and an
  /// Apply in settings may overlap and must not leave a second server bound.
  Future<void> _lifecycle = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final next = _lifecycle.then((_) => action());
    _lifecycle = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  Future<void> start(OpdsServerConfig config) =>
      _serialized(() => _start(config));

  Future<void> stop() => _serialized(_stop);

  Future<void> _start(OpdsServerConfig config) async {
    await _stop();
    try {
      final server = await HttpServer.bind(
        config.address,
        config.port,
        shared: false,
      );
      server.autoCompress = false;
      server.idleTimeout = const Duration(seconds: 30);
      _server = server;
      _config = config;
      lastError = null;
      server.listen(
        (request) => unawaited(_handle(request)),
        onError: (Object e) => Log.error('OPDS', 'Server error: $e'),
        // The system can close the socket of a suspended mobile app; do not
        // keep reporting "running" afterwards.
        onDone: () {
          if (identical(_server, server)) {
            _server = null;
            notifyListeners();
          }
        },
      );
      Log.info('OPDS', 'Listening on ${config.address.address}:${server.port}');
    } catch (e) {
      lastError = e;
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  Future<void> _stop() async {
    final server = _server;
    _server = null;
    _config = null;
    _failures.clear();
    _peerFailures.clear();
    if (server != null) {
      await server.close(force: true);
      await NasOpdsLibrary.closeAll();
      notifyListeners();
    }
  }

  /// Starts or stops the GUI server to match the settings.
  Future<void> applySettings() async {
    final config = OpdsServerConfig.fromSettings();
    if (config == null) {
      await stop();
      return;
    }
    if (!config.requiresAuth) {
      lastError = 'Set a password before enabling the OPDS server';
      await stop();
      notifyListeners();
      return;
    }
    try {
      await start(config);
    } catch (e) {
      Log.error('OPDS', 'Cannot start the OPDS server: $e');
    }
  }

  /// Addresses other devices can use, for display in settings.
  static Future<List<String>> lanUrls(int port) async {
    final urls = <String>[];
    try {
      for (final interface in await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      )) {
        for (final address in interface.addresses) {
          if (!address.isLoopback) {
            urls.add('http://${address.address}:$port/opds');
          }
        }
      }
    } catch (_) {}
    return urls;
  }

  List<OpdsLibrary> _libraries() {
    final override = librariesOverride;
    if (override != null) return override();
    return [
      LocalOpdsLibrary(LocalManager()),
      if (_config?.includeNas ?? true) ...NasOpdsLibrary.all(),
    ];
  }

  OpdsLibrary? _library(String key) =>
      _libraries().where((l) => l.key == key).firstOrNull;

  /// Failed logins per client: 10 within 10 minutes block that client for 5
  /// minutes. Behind a reverse proxy every reader shares the proxy's
  /// address, so the client is the address the proxy reports
  /// ([forwardedClient]). Those headers can be forged, so every connecting
  /// address also has a larger shared budget ([_peerFailures]): 50 failures
  /// within 10 minutes block it as a whole, which bounds guessing even when
  /// an attacker changes the forwarded address on every request.
  final _failures = _LoginFailures(maxFailures: 10);
  final _peerFailures = _LoginFailures(maxFailures: 50);

  /// The client a reverse proxy forwarded the request for: the last entry of
  /// `X-Forwarded-For` (the one the nearest proxy added), otherwise
  /// `X-Real-IP` or the last `for=` of `Forwarded`. Null without such
  /// headers.
  @visibleForTesting
  static String? forwardedClient(HttpHeaders headers) {
    String? clean(String? value) {
      if (value == null) return null;
      var v = value.trim();
      if (v.startsWith('"') && v.endsWith('"') && v.length >= 2) {
        v = v.substring(1, v.length - 1);
      }
      if (v.isEmpty || v.toLowerCase() == 'unknown' || v.length > 100) {
        return null;
      }
      return v.toLowerCase();
    }

    final xff = headers['x-forwarded-for'];
    if (xff != null && xff.isNotEmpty) {
      final parts = xff.last.split(',');
      final last = clean(parts.last);
      if (last != null) return last;
    }
    final real = clean(headers.value('x-real-ip'));
    if (real != null) return real;
    final forwarded = headers['forwarded'];
    if (forwarded != null && forwarded.isNotEmpty) {
      final hops = forwarded.last.split(',');
      for (final pair in hops.last.split(';')) {
        final i = pair.indexOf('=');
        if (i > 0 && pair.substring(0, i).trim().toLowerCase() == 'for') {
          return clean(pair.substring(i + 1));
        }
      }
    }
    return null;
  }

  bool _authorized(HttpRequest request) {
    final config = _config;
    if (config == null || !config.requiresAuth) return true;
    final header = request.headers.value(HttpHeaders.authorizationHeader);
    if (header == null || !header.startsWith('Basic ')) return false;
    String decoded;
    try {
      decoded = utf8.decode(base64.decode(header.substring(6).trim()));
    } catch (_) {
      return false;
    }
    final split = decoded.indexOf(':');
    if (split < 0) return false;
    // Compare digests so the time taken does not depend on matching prefixes.
    bool same(String a, String b) {
      final x = sha256.convert(utf8.encode(a)).bytes;
      final y = sha256.convert(utf8.encode(b)).bytes;
      var diff = 0;
      for (var i = 0; i < x.length; i++) {
        diff |= x[i] ^ y[i];
      }
      return diff == 0;
    }

    return same(decoded.substring(0, split), config.username) &
        same(decoded.substring(split + 1), config.password);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      response.headers.set('X-Content-Type-Options', 'nosniff');
      if (request.method != 'GET' && request.method != 'HEAD') {
        return await _error(response, HttpStatus.methodNotAllowed, 'Read only');
      }
      final peer = request.connectionInfo?.remoteAddress.address ?? '';
      final forwarded = forwardedClient(request.headers);
      final client = forwarded == null ? peer : '$peer>$forwarded';
      final blockedFor =
          _failures.blockedFor(client) ?? _peerFailures.blockedFor(peer);
      if (blockedFor != null) {
        response.headers.set(
          HttpHeaders.retryAfterHeader,
          '${blockedFor.inSeconds + 1}',
        );
        return await _error(
          response,
          HttpStatus.tooManyRequests,
          'Too many failed logins',
        );
      }
      if (!_authorized(request)) {
        // A request without credentials is how readers discover that a
        // catalog needs a login; only wrong credentials count as failures.
        if (request.headers.value(HttpHeaders.authorizationHeader) != null) {
          _failures.record(client);
          _peerFailures.record(peer);
        }
        response.headers.set(
          HttpHeaders.wwwAuthenticateHeader,
          'Basic realm="Venera OPDS", charset="UTF-8"',
        );
        return await _error(response, HttpStatus.unauthorized, 'Unauthorized');
      }
      // Only this client's count is reset: other readers behind the same
      // proxy logging in must not refill the budget of someone guessing.
      _failures.clear(client);
      final segments = request.uri.pathSegments
          .where((s) => s.isNotEmpty)
          .toList();
      if (segments.isEmpty) {
        response.statusCode = HttpStatus.found;
        response.headers.set(HttpHeaders.locationHeader, '/opds');
        await response.close();
        return;
      }
      if (segments.first != 'opds') {
        return await _error(response, HttpStatus.notFound, 'Not found');
      }
      await _route(request, segments.sublist(1));
    } catch (e, s) {
      Log.error('OPDS', '${request.uri.path}: $e', s);
      try {
        // The exception text can contain absolute paths; it is logged.
        await _error(
          response,
          HttpStatus.internalServerError,
          'Internal server error',
        );
      } catch (_) {
        // The response may already be streaming.
        try {
          await response.close();
        } catch (_) {}
      }
    }
  }

  Future<void> _route(HttpRequest request, List<String> path) async {
    final query = request.uri.queryParameters;
    final page = (int.tryParse(query['page'] ?? '') ?? 1).clamp(1, 100000);
    if (path.isEmpty) return _send(request, _rootFeed());
    if (path.length == 1 && path[0] == 'search.xml') {
      return _send(
        request,
        _openSearch(),
        type: 'application/opensearchdescription+xml; charset=utf-8',
      );
    }
    if (path.length == 1 && path[0] == 'search') {
      return _send(request, await _searchFeed(query['q'] ?? '', page));
    }
    final library = _library(path[0]);
    if (library == null) {
      return _error(request.response, HttpStatus.notFound, 'Unknown library');
    }
    if (path.length == 1) {
      return _send(
        request,
        await _libraryFeed(library, query['sort'] ?? 'recent', page),
      );
    }
    final comic = await library.find(path[1]);
    if (comic == null) {
      return _error(request.response, HttpStatus.notFound, 'Unknown comic');
    }
    if (path.length == 2) {
      return _send(request, await _comicFeed(library, comic, page));
    }
    final action = path[2];
    if (action == 'cover' && path.length == 3) {
      final cover = await library.cover(comic);
      if (cover == null) {
        final pages = await library.pages(
          comic,
          comic.chapters?.keys.firstOrNull,
        );
        if (pages.isEmpty) {
          return _error(request.response, HttpStatus.notFound, 'No cover');
        }
        return _sendPage(request, pages.first);
      }
      return _sendPage(request, cover);
    }
    if (path.length < 4) {
      return _error(request.response, HttpStatus.notFound, 'Not found');
    }
    final chapter = path[3] == '-' ? null : decodeOpdsId(path[3]);
    if (path[3] != '-' &&
        (chapter == null || !(comic.chapters?.containsKey(chapter) ?? false))) {
      return _error(request.response, HttpStatus.notFound, 'Unknown chapter');
    }
    final pages = await library.pages(comic, chapter);
    if (action == 'page' && path.length == 5) {
      final index = int.tryParse(path[4]);
      if (index == null || index < 0 || index >= pages.length) {
        return _error(request.response, HttpStatus.notFound, 'No such page');
      }
      return _sendPage(request, pages[index]);
    }
    if (action == 'cbz' && path.length == 5) {
      return _sendCbz(request, comic, chapter, pages);
    }
    return _error(request.response, HttpStatus.notFound, 'Not found');
  }

  // ---- Responses ----------------------------------------------------------

  Future<void> _error(HttpResponse response, int status, String message) async {
    response.statusCode = status;
    response.headers.contentType = ContentType.text;
    response.write(message);
    await response.close();
  }

  Future<void> _send(
    HttpRequest request,
    String body, {
    String type = 'application/atom+xml; charset=utf-8',
  }) async {
    final response = request.response;
    final bytes = utf8.encode(body);
    response.headers.set(HttpHeaders.contentTypeHeader, type);
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    response.contentLength = bytes.length;
    if (request.method != 'HEAD') response.add(bytes);
    await response.close();
  }

  Future<void> _sendPage(HttpRequest request, OpdsPage page) async {
    final response = request.response;
    response.headers.set(HttpHeaders.contentTypeHeader, page.mimeType);
    response.headers.set(
      HttpHeaders.cacheControlHeader,
      'private, max-age=3600',
    );
    if (page.file != null) {
      response.contentLength = await page.file!.length();
      if (request.method != 'HEAD') {
        await response.addStream(page.file!.openRead());
      }
    } else {
      final bytes = await page.readBytes();
      response.contentLength = bytes.length;
      if (request.method != 'HEAD') response.add(bytes);
    }
    await response.close();
  }

  Future<void> _sendCbz(
    HttpRequest request,
    OpdsComic comic,
    String? chapter,
    List<OpdsPage> pages,
  ) async {
    if (pages.isEmpty) {
      return _error(request.response, HttpStatus.notFound, 'No pages');
    }
    final width = pages.length.toString().length.clamp(3, 6);
    final entries = <CbzEntry>[
      CbzEntry.bytes(
        'ComicInfo.xml',
        utf8.encode(
          comicInfoXml(
            title: chapter == null ? comic.title : comic.chapters![chapter]!,
            series: comic.title,
            number: chapter == null
                ? null
                : '${comic.chapters!.keys.toList().indexOf(chapter) + 1}',
            writer: comic.author,
            tags: comic.tags,
            pageCount: pages.length,
          ),
        ),
      ),
      for (var i = 0; i < pages.length; i++)
        if (pages[i].file != null)
          CbzEntry.file(
            '${(i + 1).toString().padLeft(width, '0')}${_ext(pages[i].name)}',
            pages[i].file!,
          )
        else
          CbzEntry.lazy(
            '${(i + 1).toString().padLeft(width, '0')}${_ext(pages[i].name)}',
            pages[i].load!,
          ),
    ];
    final zip = CbzStream(entries);
    final response = request.response;
    final name = _fileName(
      chapter == null
          ? comic.title
          : '${comic.title} - ${comic.chapters![chapter]}',
    );
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/vnd.comicbook+zip',
    );
    response.headers.set(
      'Content-Disposition',
      "attachment; filename=\"${_asciiName(name)}.cbz\"; filename*=UTF-8''${Uri.encodeComponent('$name.cbz')}",
    );
    final length = await zip.contentLength();
    if (length != null) response.contentLength = length;
    if (request.method != 'HEAD') await response.addStream(zip.write());
    await response.close();
  }

  static String _ext(String name) {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '.jpg' : name.substring(dot).toLowerCase();
  }

  static String _fileName(String value) => value
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
      .trim()
      .takeRunes(120);

  static String _asciiName(String value) {
    final ascii = value
        .replaceAll(RegExp(r'[^\x20-\x7e]'), '_')
        .replaceAll('"', '_');
    return ascii.trim().isEmpty ? 'comic' : ascii;
  }

  // ---- Feeds --------------------------------------------------------------

  static const _pageSize = 50;
  static const _navType =
      'application/atom+xml;profile=opds-catalog;kind=navigation';
  static const _acqType =
      'application/atom+xml;profile=opds-catalog;kind=acquisition';

  static String _esc(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll(RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f]'), '');

  static String _now() => DateTime.now().toUtc().toIso8601String();

  String _feed({
    required String id,
    required String title,
    required String self,
    required String kind,
    required List<String> entries,
    String? next,
    String? previous,
    String? up,
  }) {
    final type = kind == 'navigation' ? _navType : _acqType;
    final buffer = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln(
        '<feed xmlns="http://www.w3.org/2005/Atom" '
        'xmlns:opds="http://opds-spec.org/2010/catalog" '
        'xmlns:pse="http://vaemendis.net/opds-pse/ns" '
        'xmlns:dcterms="http://purl.org/dc/terms/" '
        'xmlns:opensearch="http://a9.com/-/spec/opensearch/1.1/">',
      )
      ..writeln('  <id>urn:venera:${_esc(id)}</id>')
      ..writeln('  <title>${_esc(title)}</title>')
      ..writeln('  <updated>${_now()}</updated>')
      ..writeln('  <author><name>Venera</name></author>')
      ..writeln('  <link rel="self" href="${_esc(self)}" type="$type"/>')
      ..writeln('  <link rel="start" href="/opds" type="$_navType"/>')
      ..writeln(
        '  <link rel="search" href="/opds/search.xml" '
        'type="application/opensearchdescription+xml"/>',
      );
    if (up != null) {
      buffer.writeln('  <link rel="up" href="${_esc(up)}" type="$_navType"/>');
    }
    if (next != null) {
      buffer.writeln('  <link rel="next" href="${_esc(next)}" type="$type"/>');
    }
    if (previous != null) {
      buffer.writeln(
        '  <link rel="previous" href="${_esc(previous)}" type="$type"/>',
      );
    }
    entries.forEach(buffer.write);
    buffer.writeln('</feed>');
    return buffer.toString();
  }

  String _navEntry(String id, String title, String href, {String? content}) =>
      '  <entry>\n'
      '    <id>urn:venera:${_esc(id)}</id>\n'
      '    <title>${_esc(title)}</title>\n'
      '    <updated>${_now()}</updated>\n'
      '${content == null ? '' : '    <content type="text">${_esc(content)}</content>\n'}'
      '    <link rel="subsection" href="${_esc(href)}" type="$_navType"/>\n'
      '  </entry>\n';

  String _rootFeed() {
    final entries = <String>[];
    for (final library in _libraries()) {
      final base = '/opds/${library.key}';
      final title = library.key == 'local'
          ? 'Local library'
          : 'NAS: ${library.title}';
      entries
        ..add(_navEntry('${library.key}:recent', '$title (recent)', base))
        ..add(
          _navEntry('${library.key}:name', '$title (A-Z)', '$base?sort=name'),
        );
    }
    return _feed(
      id: 'root',
      title: 'Venera',
      self: '/opds',
      kind: 'navigation',
      entries: entries,
    );
  }

  String _openSearch() =>
      '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">\n'
      '  <ShortName>Venera</ShortName>\n'
      '  <Description>Search the Venera library</Description>\n'
      '  <InputEncoding>UTF-8</InputEncoding>\n'
      '  <OutputEncoding>UTF-8</OutputEncoding>\n'
      '  <Url type="$_acqType" template="/opds/search?q={searchTerms}"/>\n'
      '  <Url type="application/atom+xml" template="/opds/search?q={searchTerms}"/>\n'
      '</OpenSearchDescription>\n';

  Future<String> _searchFeed(String query, int page) async {
    final results = <(OpdsLibrary, OpdsComic)>[];
    if (query.trim().isNotEmpty) {
      for (final library in _libraries()) {
        try {
          for (final comic in await library.comics(query: query)) {
            results.add((library, comic));
          }
        } catch (e) {
          Log.error('OPDS', 'Search in ${library.title} failed: $e');
        }
      }
    }
    final self = '/opds/search?q=${Uri.encodeQueryComponent(query)}';
    final slice = results.skip((page - 1) * _pageSize).take(_pageSize);
    return _feed(
      id: 'search:$query:$page',
      title: query,
      self: '$self&page=$page',
      kind: 'acquisition',
      up: '/opds',
      next: page * _pageSize < results.length ? '$self&page=${page + 1}' : null,
      previous: page > 1 ? '$self&page=${page - 1}' : null,
      entries: [
        for (final (library, comic) in slice) await _comicEntry(library, comic),
      ],
    );
  }

  Future<String> _libraryFeed(
    OpdsLibrary library,
    String sort,
    int page,
  ) async {
    final comics = await library.comics(
      sort: sort == 'name' ? 'name' : 'recent',
    );
    final base =
        '/opds/${library.key}?sort=${sort == 'name' ? 'name' : 'recent'}';
    return _feed(
      id: '${library.key}:$sort:$page',
      title: library.key == 'local' ? 'Local library' : library.title,
      self: '$base&page=$page',
      kind: 'acquisition',
      up: '/opds',
      next: page * _pageSize < comics.length ? '$base&page=${page + 1}' : null,
      previous: page > 1 ? '$base&page=${page - 1}' : null,
      entries: [
        for (final comic in comics.skip((page - 1) * _pageSize).take(_pageSize))
          await _comicEntry(library, comic),
      ],
    );
  }

  /// A comic without chapters is a book; NAS comics and comics with
  /// chapters link to a feed listing their chapters as books.
  Future<String> _comicEntry(OpdsLibrary library, OpdsComic comic) async {
    final base = '/opds/${library.key}/${comic.id}';
    final isBook = comic.chapters == null && library.inlineBooks;
    final buffer = StringBuffer()
      ..writeln('  <entry>')
      ..writeln(
        '    <id>urn:venera:${_esc(library.key)}:${_esc(comic.id)}</id>',
      )
      ..writeln('    <title>${_esc(comic.title)}</title>')
      ..writeln(
        '    <updated>${(comic.updated ?? DateTime.now()).toUtc().toIso8601String()}</updated>',
      );
    if (comic.author.isNotEmpty) {
      buffer.writeln('    <author><name>${_esc(comic.author)}</name></author>');
    }
    for (final tag in comic.tags.take(30)) {
      buffer.writeln(
        '    <category term="${_esc(tag)}" label="${_esc(tag)}"/>',
      );
    }
    if (comic.chapters != null) {
      buffer.writeln(
        '    <content type="text">${_esc('${comic.chapters!.length} chapters')}</content>',
      );
    }
    buffer
      ..writeln(
        '    <link rel="http://opds-spec.org/image" href="$base/cover" type="image/jpeg"/>',
      )
      ..writeln(
        '    <link rel="http://opds-spec.org/image/thumbnail" href="$base/cover" type="image/jpeg"/>',
      );
    if (isBook) {
      // One comic whose folder is missing must not break the whole feed.
      var pageCount = 0;
      try {
        pageCount = (await library.pages(comic, null)).length;
      } catch (e) {
        Log.warning('OPDS', 'Cannot list pages of ${comic.title}: $e');
      }
      buffer.write(_bookLinks(base, '-', comic.title, pageCount));
    } else {
      buffer.writeln(
        '    <link rel="subsection" href="$base" type="$_acqType"/>',
      );
    }
    buffer.writeln('  </entry>');
    return buffer.toString();
  }

  String _bookLinks(String base, String chapter, String title, int pages) {
    final file = Uri.encodeComponent('${_fileName(title)}.cbz');
    return '    <link rel="http://opds-spec.org/acquisition" '
        'href="$base/cbz/$chapter/$file" type="application/vnd.comicbook+zip"/>\n'
        '    <link rel="http://opds-spec.org/acquisition/open-access" '
        'href="$base/cbz/$chapter/$file" type="application/zip"/>\n'
        '    <link rel="http://vaemendis.net/opds-pse/stream" '
        'href="$base/page/$chapter/{pageNumber}?width={maxWidth}" '
        'type="image/jpeg" pse:count="$pages"/>\n';
  }

  Future<String> _comicFeed(
    OpdsLibrary library,
    OpdsComic comic,
    int page,
  ) async {
    final base = '/opds/${library.key}/${comic.id}';
    final chapters =
        comic.chapters?.entries.toList() ??
        [MapEntry<String, String>('', comic.title)];
    const size = 20;
    final entries = <String>[];
    for (final (index, chapter)
        in chapters.indexed.skip((page - 1) * size).take(size)) {
      final id = chapter.key.isEmpty ? '-' : encodeOpdsId(chapter.key);
      List<OpdsPage> pages;
      try {
        pages = await library.pages(
          comic,
          chapter.key.isEmpty ? null : chapter.key,
        );
      } catch (e) {
        Log.warning('OPDS', 'Cannot list pages of ${chapter.value}: $e');
        pages = const [];
      }
      entries.add(
        '  <entry>\n'
        '    <id>urn:venera:${_esc(library.key)}:${_esc(comic.id)}:$id</id>\n'
        '    <title>${_esc(chapter.value)}</title>\n'
        '    <updated>${(comic.updated ?? DateTime.now()).toUtc().toIso8601String()}</updated>\n'
        '${comic.author.isEmpty ? '' : '    <author><name>${_esc(comic.author)}</name></author>\n'}'
        '    <dcterms:extent>${pages.length} pages</dcterms:extent>\n'
        '    <content type="text">${_esc('#${index + 1} · ${pages.length} pages')}</content>\n'
        '    <link rel="http://opds-spec.org/image" href="$base/cover" type="image/jpeg"/>\n'
        '    <link rel="http://opds-spec.org/image/thumbnail" href="$base/cover" type="image/jpeg"/>\n'
        '${_bookLinks(base, id, chapter.key.isEmpty ? comic.title : '${comic.title} - ${chapter.value}', pages.length)}'
        '  </entry>\n',
      );
    }
    return _feed(
      id: '${library.key}:${comic.id}:$page',
      title: comic.title,
      self: '$base?page=$page',
      kind: 'acquisition',
      up: '/opds/${library.key}',
      next: page * size < chapters.length ? '$base?page=${page + 1}' : null,
      previous: page > 1 ? '$base?page=${page - 1}' : null,
      entries: entries,
    );
  }
}

extension on String {
  String takeRunes(int count) =>
      runes.length <= count ? this : String.fromCharCodes(runes.take(count));
}

/// Starts the GUI OPDS server from settings. Not used in Headless, where
/// `service serve --opds-listen` controls the server.
Future<void> initOpdsServer() async {
  if (App.isHeadless) return;
  await OpdsServer.instance.applySettings();
}

class _LoginFailures {
  _LoginFailures({required this.maxFailures});

  final int maxFailures;
  static const _window = Duration(minutes: 10);
  static const _blockTime = Duration(minutes: 5);

  /// (count, first failure, blocked until) per key.
  final _entries = <String, (int, DateTime, DateTime?)>{};

  Duration? blockedFor(String key) {
    final until = _entries[key]?.$3;
    if (until == null) return null;
    final left = until.difference(DateTime.now());
    if (left.isNegative) {
      _entries.remove(key);
      return null;
    }
    return left;
  }

  void record(String key) {
    final now = DateTime.now();
    var entry = _entries[key];
    if (entry == null || now.difference(entry.$2) > _window) {
      entry = (0, now, null);
    }
    final count = entry.$1 + 1;
    _entries.remove(key);
    _entries[key] = (
      count,
      entry.$2,
      count >= maxFailures ? now.add(_blockTime) : null,
    );
    if (_entries.length > 1000) _entries.remove(_entries.keys.first);
  }

  void clear([String? key]) {
    if (key == null) {
      _entries.clear();
    } else {
      _entries.remove(key);
    }
  }
}
