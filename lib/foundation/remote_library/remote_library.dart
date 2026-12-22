import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:uuid/uuid.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/network/app_dio.dart';

import 'kavita_source.dart';
import 'komga_source.dart';
import 'opds_source.dart';

/// Server types that can be added as a remote library.
enum RemoteLibraryType {
  /// Any OPDS 1.x catalog (Komga, Kavita, Calibre-Web, Ubooquity, Venera...).
  opds,

  /// Komga REST API.
  komga,

  /// Kavita REST API.
  kavita;

  String get displayName => switch (this) {
    RemoteLibraryType.opds => 'OPDS',
    RemoteLibraryType.komga => 'Komga',
    RemoteLibraryType.kavita => 'Kavita',
  };

  static RemoteLibraryType? tryParse(String? value) {
    for (final type in values) {
      if (type.name == value?.toLowerCase()) return type;
    }
    return null;
  }
}

/// A category (library or catalog section) cached from the server so the
/// category page can be built without a network request at startup.
class RemoteLibraryCategory {
  const RemoteLibraryCategory(this.title, this.value);

  final String title;

  /// Library id (Komga/Kavita) or absolute feed URL (OPDS).
  final String value;

  Map<String, dynamic> toJson() => {'title': title, 'value': value};

  static RemoteLibraryCategory? fromJson(Object? json) {
    if (json is! Map) return null;
    final title = json['title'];
    final value = json['value'];
    if (title is! String || value is! String) return null;
    return RemoteLibraryCategory(title, value);
  }
}

class RemoteLibraryConnection {
  const RemoteLibraryConnection({
    required this.id,
    required this.name,
    required this.type,
    required this.url,
    this.username = '',
    this.password = '',
    this.apiKey = '',
    this.categories = const [],
  });

  factory RemoteLibraryConnection.create({
    required String name,
    required RemoteLibraryType type,
    required String url,
    String username = '',
    String password = '',
    String apiKey = '',
  }) => RemoteLibraryConnection(
    id: const Uuid().v4(),
    name: name.trim(),
    type: type,
    url: normalizeUrl(url),
    username: username.trim(),
    password: password,
    apiKey: apiKey.trim(),
  );

  final String id;
  final String name;
  final RemoteLibraryType type;

  /// Server base URL (Komga/Kavita) or catalog URL (OPDS), without a trailing
  /// slash.
  final String url;
  final String username;
  final String password;
  final String apiKey;
  final List<RemoteLibraryCategory> categories;

  /// Comic source key. It is derived from the server address and account,
  /// not from [id], so adding the same server on another device gives the
  /// same key and synchronized history and favorites still open.
  String get sourceKey {
    final digest = sha1
        .convert(utf8.encode('${url.toLowerCase()}|${username.toLowerCase()}'))
        .toString();
    return '${type.name}_${digest.substring(0, 10)}';
  }

  bool get hasCredentials =>
      apiKey.isNotEmpty || username.isNotEmpty || password.isNotEmpty;

  static String normalizeUrl(String url) {
    var value = url.trim();
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  String? validationError() {
    if (name.trim().isEmpty) return 'Name cannot be empty';
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return 'Address must start with http:// or https://';
    }
    if (type == RemoteLibraryType.kavita && apiKey.isEmpty) {
      return 'Kavita requires an API key';
    }
    if (type == RemoteLibraryType.komga &&
        apiKey.isEmpty &&
        (username.isEmpty || password.isEmpty)) {
      return 'Komga requires an API key or a username and password';
    }
    return null;
  }

  RemoteLibraryConnection copyWith({
    String? name,
    RemoteLibraryType? type,
    String? url,
    String? username,
    String? password,
    String? apiKey,
    List<RemoteLibraryCategory>? categories,
  }) => RemoteLibraryConnection(
    id: id,
    name: name ?? this.name,
    type: type ?? this.type,
    url: url == null ? this.url : normalizeUrl(url),
    username: username ?? this.username,
    password: password ?? this.password,
    apiKey: apiKey ?? this.apiKey,
    categories: categories ?? this.categories,
  );

  factory RemoteLibraryConnection.fromJson(Map<String, dynamic> json) {
    final type = RemoteLibraryType.tryParse(json['type'] as String?);
    if (type == null) throw FormatException('Unknown type ${json['type']}');
    return RemoteLibraryConnection(
      id: json['id'] as String,
      name: json['name'] as String? ?? '',
      type: type,
      url: normalizeUrl(json['url'] as String? ?? ''),
      username: json['username'] as String? ?? '',
      password: json['password'] as String? ?? '',
      apiKey: json['apiKey'] as String? ?? '',
      categories: [
        for (final item in (json['categories'] as List? ?? const []))
          ?RemoteLibraryCategory.fromJson(item),
      ],
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'type': type.name,
    'url': url,
    if (username.isNotEmpty) 'username': username,
    if (password.isNotEmpty) 'password': password,
    if (apiKey.isNotEmpty) 'apiKey': apiKey,
    if (categories.isNotEmpty)
      'categories': categories.map((c) => c.toJson()).toList(),
  };

  /// Safe description for logs, CLI output and the settings list.
  Map<String, dynamic> describe() => {
    'id': id,
    'name': name,
    'type': type.name,
    'url': url,
    'sourceKey': sourceKey,
    'username': username,
    'hasPassword': password.isNotEmpty,
    'hasApiKey': apiKey.isNotEmpty,
    'categories': categories.map((c) => c.title).toList(),
  };
}

/// Tag namespaces and option labels of the remote library sources, used by
/// the details and category pages through [ComicSource.translations].
const remoteLibraryTranslations = <String, Map<String, String>>{
  'zh_CN': {
    'Author': '作者',
    'Penciller': '画师',
    'Genres': '类型',
    'Tags': '标签',
    'Library': '书库',
    'Libraries': '书库',
    'Publisher': '出版商',
    'Translator': '翻译',
    'Status': '状态',
    'Language': '语言',
    'Sort': '排序',
  },
  'zh_TW': {
    'Author': '作者',
    'Penciller': '畫師',
    'Genres': '類型',
    'Tags': '標籤',
    'Library': '書庫',
    'Libraries': '書庫',
    'Publisher': '出版商',
    'Translator': '翻譯',
    'Status': '狀態',
    'Language': '語言',
    'Sort': '排序',
  },
  'zh_HK': {
    'Author': '作者',
    'Penciller': '畫師',
    'Genres': '類型',
    'Tags': '標籤',
    'Library': '書庫',
    'Libraries': '書庫',
    'Publisher': '出版商',
    'Translator': '翻譯',
    'Status': '狀態',
    'Language': '語言',
    'Sort': '排序',
  },
};

/// A remote library implementation. Each one turns a connection into a
/// [ComicSource], so browsing, search (including aggregated and multi-tag
/// search), history, favorites and downloads reuse the existing comic source
/// features on every platform and in Headless.
abstract class RemoteLibraryClient {
  RemoteLibraryClient(this.connection);

  final RemoteLibraryConnection connection;

  late final http = RemoteLibraryHttp(connection);

  String get sourceKey => connection.sourceKey;

  /// Checks the address and credentials and returns the categories
  /// (libraries or catalog sections) to cache.
  Future<List<RemoteLibraryCategory>> test();

  ComicSource buildSource();

  static RemoteLibraryClient create(RemoteLibraryConnection connection) =>
      switch (connection.type) {
        RemoteLibraryType.opds => OpdsLibraryClient(connection),
        RemoteLibraryType.komga => KomgaLibraryClient(connection),
        RemoteLibraryType.kavita => KavitaLibraryClient(connection),
      };
}

class RemoteLibraryException implements Exception {
  const RemoteLibraryException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Small HTTP helper shared by the remote library clients. It adds the
/// connection's credentials, follows redirects within the same scheme and
/// turns HTTP errors into readable messages.
class RemoteLibraryHttp {
  RemoteLibraryHttp(this.connection);

  final RemoteLibraryConnection connection;

  /// Extra headers set by a client after logging in (for example a JWT).
  final extraHeaders = <String, String>{};

  Map<String, String> get authHeaders {
    final headers = <String, String>{...extraHeaders};
    if (connection.type == RemoteLibraryType.komga &&
        connection.apiKey.isNotEmpty) {
      headers['X-API-Key'] = connection.apiKey;
    } else if (connection.type == RemoteLibraryType.kavita &&
        connection.apiKey.isNotEmpty) {
      headers['x-api-key'] = connection.apiKey;
    }
    if (connection.username.isNotEmpty || connection.password.isNotEmpty) {
      if (!headers.containsKey('Authorization')) {
        headers['Authorization'] =
            'Basic ${base64Encode(utf8.encode('${connection.username}:${connection.password}'))}';
      }
    }
    return headers;
  }

  /// Resolves [path] against the connection URL. Absolute URLs are kept.
  String resolve(String path, [String? base]) {
    final uri = Uri.parse(path);
    if (uri.hasScheme) return path;
    final baseUri = Uri.parse(base ?? '${connection.url}/');
    return baseUri.resolveUri(uri).toString();
  }

  /// Only send credentials to the configured server, and never over a
  /// weaker scheme than the one configured.
  bool _sameOrigin(Uri uri) {
    final base = Uri.parse(connection.url);
    return uri.scheme.toLowerCase() == base.scheme.toLowerCase() &&
        uri.host.toLowerCase() == base.host.toLowerCase() &&
        uri.port == base.port;
  }

  bool isSameOrigin(String url) => _sameOrigin(Uri.parse(url));

  /// Error text from the network layer can contain the full request URL,
  /// including keys in the query or path (Kavita). Keep only the host.
  static String redactUrls(String text) => text.replaceAllMapped(
    RegExp(r'''(https?)://([^/\s'"?#]+)[^\s'"]*'''),
    (m) => '${m[1]}://${m[2]}/…',
  );

  Map<String, String> headersFor(String url) =>
      _sameOrigin(Uri.parse(url)) ? authHeaders : const {};

  Future<Response<T>> request<T>(
    String url, {
    String method = 'GET',
    Object? data,
    Map<String, String>? headers,
    ResponseType responseType = ResponseType.plain,
    Duration timeout = const Duration(seconds: 30),
    CancelToken? cancelToken,
  }) async {
    var current = resolve(url);
    for (var redirects = 0; redirects < 5; redirects++) {
      final dio = AppDio(
        BaseOptions(
          responseType: responseType,
          validateStatus: (_) => true,
          receiveTimeout: timeout,
          // Redirects are followed below so that credentials are only
          // re-sent to the configured server.
          followRedirects: false,
        ),
      );
      final Response<T> response;
      try {
        response = await dio.request<T>(
          current,
          data: data,
          cancelToken: cancelToken,
          options: Options(
            method: method,
            headers: {
              'Accept':
                  'application/json, application/atom+xml, application/xml;q=0.9, */*;q=0.8',
              'User-Agent': 'Venera',
              if (method == 'GET') 'cache-time': 'no',
              if (data != null) 'Content-Type': 'application/json',
              ...headersFor(current),
              ...?headers,
            },
          ),
        );
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        throw RemoteLibraryException(
          'Cannot reach ${Uri.parse(current).host}: '
          '${redactUrls('${e.message ?? e.error}')}',
        );
      }
      final status = response.statusCode ?? 0;
      if (status >= 300 && status < 400) {
        final location = response.headers.value('location');
        if (location == null) break;
        current = Uri.parse(current).resolve(location).toString();
        if (status == 303) method = 'GET';
        continue;
      }
      if (status == 401 || status == 403) {
        throw RemoteLibraryException(
          'The server rejected the credentials (HTTP $status)',
          statusCode: status,
        );
      }
      if (status < 200 || status >= 300) {
        throw RemoteLibraryException(
          'HTTP $status from ${Uri.parse(current).path}',
          statusCode: status,
        );
      }
      return response;
    }
    throw const RemoteLibraryException('Too many redirects');
  }

  Future<dynamic> getJson(String url, {Map<String, String>? headers}) async {
    final response = await request<String>(url, headers: headers);
    return decode(response.data);
  }

  Future<dynamic> postJson(
    String url,
    Object? body, {
    Map<String, String>? headers,
  }) async {
    final response = await request<String>(
      url,
      method: 'POST',
      data: jsonEncode(body),
      headers: headers,
    );
    return decode(response.data);
  }

  Future<String> getText(String url) async {
    final response = await request<String>(url);
    return response.data ?? '';
  }

  /// [timeout] limits how long the server may stay silent, not how long the
  /// whole transfer takes.
  Future<List<int>> getBytes(
    String url, {
    Duration timeout = const Duration(minutes: 2),
    CancelToken? cancelToken,
  }) async {
    final response = await request<List<int>>(
      url,
      responseType: ResponseType.bytes,
      timeout: timeout,
      cancelToken: cancelToken,
    );
    return response.data ?? const [];
  }

  /// Streams [url] into [file] without holding the whole body in memory
  /// (archives can be several hundred megabytes).
  Future<void> downloadToFile(
    String url,
    File file, {
    Duration timeout = const Duration(minutes: 2),
    bool Function(String? contentType)? accept,
  }) async {
    final response = await request<ResponseBody>(
      url,
      responseType: ResponseType.stream,
      timeout: timeout,
    );
    final body = response.data;
    if (body == null) {
      throw const RemoteLibraryException('Empty response from the server');
    }
    final type = response.headers.value(Headers.contentTypeHeader);
    if (accept != null && !accept(type)) {
      // Stop before the body is read: the format cannot be opened anyway.
      body.stream.listen(null).cancel().ignore();
      throw RemoteLibraryException(
        'Unsupported book format (${type ?? 'unknown'}). '
        'Venera reads CBZ/ZIP and CB7/7Z archives.',
      );
    }
    final sink = file.openWrite();
    try {
      await sink.addStream(body.stream);
      await sink.flush();
      await sink.close();
    } catch (e) {
      // Closing after a failed stream throws again and would hide the cause.
      try {
        await sink.close();
      } catch (_) {}
      if (e is FileSystemException) rethrow;
      throw RemoteLibraryException(
        'The download from ${Uri.parse(url).host} was interrupted: '
        '${redactUrls('$e')}',
      );
    }
  }

  /// The JSON value of [body], or null when it is empty.
  dynamic decode(String? body) {
    if (body == null || body.trim().isEmpty) return null;
    try {
      return jsonDecode(body);
    } catch (_) {
      throw const RemoteLibraryException(
        'The server did not return JSON. Check the address.',
      );
    }
  }
}

/// Stores remote library connections in device-local settings (like NAS
/// connections, they contain credentials and LAN addresses) and registers
/// one built-in comic source per connection.
class RemoteLibraryManager with ChangeNotifier {
  RemoteLibraryManager._();

  static final RemoteLibraryManager instance = RemoteLibraryManager._();

  static const settingsKey = 'remoteLibraries';

  List<RemoteLibraryConnection> get connections {
    final raw = appdata.settings[settingsKey];
    if (raw is! List) return const [];
    final result = <RemoteLibraryConnection>[];
    for (final item in raw) {
      try {
        if (item is Map) {
          result.add(
            RemoteLibraryConnection.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      } catch (e) {
        Log.error('Remote library', 'Skipped an invalid connection: $e');
      }
    }
    return result;
  }

  RemoteLibraryConnection? find(String idOrKey) {
    for (final connection in connections) {
      if (connection.id == idOrKey || connection.sourceKey == idOrKey) {
        return connection;
      }
    }
    return null;
  }

  /// Builds the sources for [ComicSourceManager]. A broken connection is
  /// logged and skipped so it cannot block the other sources.
  List<ComicSource> buildSources() {
    final sources = <ComicSource>[];
    final keys = <String>{};
    for (final connection in connections) {
      if (!keys.add(connection.sourceKey)) continue;
      try {
        sources.add(RemoteLibraryClient.create(connection).buildSource());
      } catch (e, s) {
        Log.error('Remote library', 'Cannot load ${connection.name}: $e', s);
      }
    }
    return sources;
  }

  Future<List<RemoteLibraryCategory>> test(RemoteLibraryConnection connection) {
    final error = connection.validationError();
    if (error != null) throw RemoteLibraryException(error);
    return RemoteLibraryClient.create(connection).test();
  }

  /// Saves [connection] and reloads the comic sources. Returns the stored
  /// connection, including refreshed categories when [refresh] is true.
  Future<RemoteLibraryConnection> save(
    RemoteLibraryConnection connection, {
    bool refresh = true,
  }) async {
    final error = connection.validationError();
    if (error != null) throw RemoteLibraryException(error);
    var stored = connection;
    if (refresh) {
      stored = connection.copyWith(categories: await test(connection));
    }
    final duplicate = connections.where(
      (c) => c.id != stored.id && c.sourceKey == stored.sourceKey,
    );
    if (duplicate.isNotEmpty) {
      throw RemoteLibraryException(
        'This server and account is already added as "${duplicate.first.name}"',
      );
    }
    // The name is the explore page title, which must be unique.
    final sameName = connections.where(
      (c) => c.id != stored.id && c.name == stored.name,
    );
    if (sameName.isNotEmpty) {
      throw const RemoteLibraryException('Name is already in use');
    }
    final updated = connections;
    final index = updated.indexWhere((c) => c.id == stored.id);
    final previousKey = index < 0 ? null : updated[index].sourceKey;
    // Explore pages are stored and looked up by title, so the name must not
    // be the title of another source's page either (a comic source script
    // or a remote library added on another device and restored).
    final taken = ComicSourceManager().all().where(
      (s) =>
          s.key != stored.sourceKey &&
          s.key != previousKey &&
          s.explorePages.any((p) => p.title == stored.name),
    );
    if (taken.isNotEmpty) {
      throw const RemoteLibraryException('Name is already in use');
    }
    if (index < 0) {
      updated.add(stored);
    } else {
      updated[index] = stored;
    }
    _write(updated);
    await appdata.saveData(false);
    if (previousKey != null) {
      final previous = ComicSourceManager().find(previousKey);
      if (previous != null &&
          (previousKey != stored.sourceKey ||
              previous.explorePages.firstOrNull?.title != stored.name)) {
        ComicSourceManager().remove(previousKey);
        removeComicSourcePages(previous);
      }
    }
    _register(stored);
    notifyListeners();
    return stored;
  }

  Future<void> delete(String id) async {
    final connection = find(id);
    if (connection == null) return;
    _write(connections.where((c) => c.id != connection.id).toList());
    await appdata.saveData(false);
    final source = ComicSourceManager().find(connection.sourceKey);
    ComicSourceManager().remove(connection.sourceKey);
    if (source != null) removeComicSourcePages(source);
    notifyListeners();
  }

  void _write(List<RemoteLibraryConnection> list) {
    appdata.settings[settingsKey] = list.map((c) => c.toJson()).toList();
  }

  void _register(RemoteLibraryConnection connection) {
    final source = RemoteLibraryClient.create(connection).buildSource();
    final manager = ComicSourceManager();
    final isNew = manager.find(source.key) == null;
    manager.remove(source.key);
    manager.add(source);
    if (isNew) addComicSourcePages(source);
  }
}

/// Adds the explore, category and search pages of a new source to the
/// visible page lists, like installing a source script does.
void addComicSourcePages(ComicSource source) {
  List<dynamic> list(String key) =>
      (appdata.settings[key] as List?)?.toList() ?? <dynamic>[];
  final explorePages = list('explore_pages');
  final categoryPages = list('categories');
  final searchPages = list('searchSources');
  for (final page in source.explorePages) {
    if (!explorePages.contains(page.title)) explorePages.add(page.title);
  }
  final categoryKey = source.categoryData?.key;
  if (categoryKey != null && !categoryPages.contains(categoryKey)) {
    categoryPages.add(categoryKey);
  }
  if (source.searchPageData != null && !searchPages.contains(source.key)) {
    searchPages.add(source.key);
  }
  appdata.settings['explore_pages'] = explorePages;
  appdata.settings['categories'] = categoryPages;
  appdata.settings['searchSources'] = searchPages;
  appdata.saveData();
}

/// Removes the pages of a deleted built-in source.
void removeComicSourcePages(ComicSource source) {
  final titles = source.explorePages.map((p) => p.title).toSet();
  List<dynamic> list(String key) =>
      (appdata.settings[key] as List?)?.toList() ?? <dynamic>[];
  appdata.settings['explore_pages'] = list('explore_pages')
    ..removeWhere(titles.contains);
  appdata.settings['categories'] = list('categories')
    ..removeWhere((e) => e == source.categoryData?.key);
  appdata.settings['searchSources'] = list('searchSources')
    ..removeWhere((e) => e == source.key);
  appdata.saveData();
}
