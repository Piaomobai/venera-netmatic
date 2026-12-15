import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';

import 'remote_library.dart';

/// Kavita REST API (checked against the 0.9.1 OpenAPI description).
///
/// Authentication uses an Auth Key (API key). It is sent as `x-api-key`
/// (0.9+) and exchanged once for a JWT through `/api/Plugin/authenticate`,
/// which older servers require. Series are comics; volumes, chapters and
/// specials are flattened into chapters in reading order.
class KavitaLibraryClient extends RemoteLibraryClient {
  KavitaLibraryClient(super.connection);

  static const pageSize = 30;
  Future<void>? _login;

  String api(String path) => '${connection.url}/api/$path';

  String get _keyParam => Uri.encodeQueryComponent(connection.apiKey);

  Future<void> _authenticate() {
    return _login ??= () async {
      try {
        final user = await http.postJson(
          '${api('Plugin/authenticate')}?apiKey=$_keyParam&pluginName=Venera',
          null,
        );
        final token = user is Map ? user['token'] : null;
        if (token is String && token.isNotEmpty) {
          http.extraHeaders['Authorization'] = 'Bearer $token';
        }
      } catch (e) {
        _login = null;
        rethrow;
      }
    }();
  }

  /// Runs [action] with a valid session, logging in again once when the
  /// token has expired.
  Future<T> _authed<T>(Future<T> Function() action) async {
    await _authenticate();
    try {
      return await action();
    } on RemoteLibraryException catch (e) {
      if (e.statusCode != 401) rethrow;
      _login = null;
      http.extraHeaders.remove('Authorization');
      await _authenticate();
      return action();
    }
  }

  @override
  Future<List<RemoteLibraryCategory>> test() => _authed(() async {
    final libraries = await http.getJson(api('Library/libraries'));
    if (libraries is! List) {
      throw const RemoteLibraryException('Unexpected response from Kavita');
    }
    return [
      for (final library in libraries)
        if (library is Map)
          RemoteLibraryCategory('${library['name']}', '${library['id']}'),
    ];
  });

  /// Cover and page URLs are stored in favorites, history and command
  /// output, so they never contain the API key. It is added only when the
  /// image is requested (see [_withKey]).
  String coverOf(Object seriesId) =>
      '${api('Image/series-cover')}?seriesId=$seriesId';

  /// Kavita's image endpoints authenticate with the apiKey query parameter.
  String _withKey(String url) {
    if (!http.isSameOrigin(url) || url.contains('apiKey=')) return url;
    return '$url${url.contains('?') ? '&' : '?'}apiKey=$_keyParam';
  }

  Comic comicOf(Map series) {
    final id = series['id'] ?? series['seriesId'];
    final name = '${series['localizedName'] ?? ''}'.trim().isNotEmpty
        ? series['localizedName']
        : series['name'];
    return Comic(
      '$name',
      coverOf(id),
      '$id',
      '${series['libraryName'] ?? ''}',
      const [],
      '',
      sourceKey,
      null,
      null,
    );
  }

  Future<Res<List<Comic>>> listSeries(
    int page, {
    String? libraryId,
    int sortField = 4,
    bool ascending = false,
  }) async {
    try {
      return await _authed(() async {
        final response = await http.request<String>(
          '${api('Series/all-v2')}?PageNumber=$page&PageSize=$pageSize',
          method: 'POST',
          data: jsonEncode({
            'statements': [
              if (libraryId != null)
                {'comparison': 5, 'field': 19, 'value': libraryId},
            ],
            'combination': 1,
            'sortOptions': {'sortField': sortField, 'isAscending': ascending},
            'limitTo': 0,
          }),
        );
        final list = jsonDecode(response.data ?? '[]');
        if (list is! List) return const Res.error('Unexpected response');
        int? totalPages;
        final pagination = response.headers.value('pagination');
        if (pagination != null) {
          try {
            totalPages = (jsonDecode(pagination)['totalPages'] as num?)
                ?.toInt();
          } catch (_) {}
        }
        return Res([
          for (final series in list)
            if (series is Map) comicOf(series),
        ], subData: totalPages ?? (list.length < pageSize ? page : null));
      });
    } catch (e) {
      return Res.error(e.toString());
    }
  }

  Future<Res<List<Comic>>> search(String keyword, int page) async {
    if (page > 1) return const Res([], subData: 1);
    try {
      return await _authed(() async {
        final result = await http.getJson(
          '${api('Search/search')}?queryString=${Uri.encodeQueryComponent(keyword)}&includeChapterAndFiles=false',
        );
        final series = result is Map ? result['series'] : null;
        return Res([
          for (final s in series as List? ?? const [])
            if (s is Map) comicOf(s),
        ], subData: 1);
      });
    } catch (e) {
      return Res.error(e.toString());
    }
  }

  /// Chapter id to display title, in reading order.
  Future<Map<String, String>> chaptersOf(String seriesId) async {
    final detail = await http.getJson(
      '${api('Series/series-detail')}?seriesId=$seriesId',
    );
    if (detail is! Map) {
      throw const RemoteLibraryException('Unexpected response from Kavita');
    }
    final result = <String, String>{};
    String chapterTitle(Map chapter, {String prefix = ''}) {
      final titleName = '${chapter['titleName'] ?? ''}'.trim();
      final range = '${chapter['range'] ?? chapter['number'] ?? ''}'.trim();
      final title = titleName.isNotEmpty
          ? titleName
          : '${chapter['title'] ?? ''}'.trim().isNotEmpty
          ? '${chapter['title']}'.trim()
          : 'Ch. $range';
      return prefix.isEmpty ? title : '$prefix · $title';
    }

    void add(Map chapter, String title) {
      final id = '${chapter['id']}';
      if (result.containsKey(id)) return;
      var unique = title;
      while (result.containsValue(unique)) {
        unique = '$unique ';
      }
      result[id] = unique;
    }

    List<Map> sorted(Object? list, String field) =>
        [
          for (final item in list as List? ?? const [])
            if (item is Map) item,
        ]..sort(
          (a, b) =>
              ((a[field] as num?) ?? 0).compareTo((b[field] as num?) ?? 0),
        );

    for (final volume in sorted(detail['volumes'], 'minNumber')) {
      final chapters = sorted(volume['chapters'], 'sortOrder');
      final name = '${volume['name'] ?? ''}'.trim();
      if (chapters.length == 1) {
        // A volume with one file: show the volume, plus the book's own title
        // from ComicInfo.xml when it has one (e.g. "Volume 1 · Chapter title").
        final only = chapters.first;
        final titleName = '${only['titleName'] ?? ''}'.trim();
        add(
          only,
          name.isEmpty
              ? chapterTitle(only)
              : titleName.isEmpty || titleName == name
              ? name
              : '$name · $titleName',
        );
      } else {
        for (final chapter in chapters) {
          add(chapter, chapterTitle(chapter, prefix: name));
        }
      }
    }
    for (final chapter in sorted(detail['chapters'], 'sortOrder')) {
      add(chapter, chapterTitle(chapter));
    }
    for (final chapter in sorted(detail['specials'], 'sortOrder')) {
      add(chapter, chapterTitle(chapter));
    }
    return result;
  }

  Future<Res<ComicDetails>> loadInfo(String id) async {
    try {
      return await _authed(() async {
        final series = await http.getJson(api('Series/$id'));
        if (series is! Map) return const Res.error('Series not found');
        final metadata =
            await http
                .getJson('${api('Series/metadata')}?seriesId=$id')
                .catchError((_) => null) ??
            const {};
        final chapters = await chaptersOf(id);
        List<String> names(String field, [String key = 'name']) => [
          for (final p in (metadata as Map)[field] as List? ?? const [])
            if (p is Map && p[key] != null) '${p[key]}',
        ];
        final writers = names('writers');
        final summary = '${metadata['summary'] ?? ''}'.trim();
        final language = '${metadata['language'] ?? ''}'.trim();
        return Res(
          ComicDetails.fromJson({
            'title': '${series['localizedName'] ?? ''}'.trim().isNotEmpty
                ? series['localizedName']
                : series['name'],
            'subtitle': writers.join(', '),
            'cover': coverOf(id),
            'description': summary.isEmpty ? null : summary,
            'tags': {
              if (writers.isNotEmpty) 'Author': writers,
              if (names('pencillers').isNotEmpty)
                'Penciller': names('pencillers'),
              if (names('genres', 'title').isNotEmpty)
                'Genres': names('genres', 'title'),
              if (names('tags', 'title').isNotEmpty)
                'Tags': names('tags', 'title'),
              if (names('publishers').isNotEmpty)
                'Publisher': names('publishers'),
              if (names('translators').isNotEmpty)
                'Translator': names('translators'),
              if (language.isNotEmpty) 'Language': [language],
              'Library': [
                '${series['libraryName'] ?? ''}'.trim().isNotEmpty
                    ? series['libraryName']
                    : connection.name,
              ],
            },
            'chapters': chapters.isEmpty ? null : chapters,
            'sourceKey': sourceKey,
            'comicId': id,
            'updateTime': '${series['lastChapterAdded'] ?? ''}'
                .split('T')
                .first,
            'url':
                '${connection.url}/library/${series['libraryId']}/series/$id',
          }),
        );
      });
    } catch (e) {
      return Res.error(e.toString());
    }
  }

  Future<Res<List<String>>> loadPages(String id, String? ep) async {
    try {
      return await _authed(() async {
        var chapterId = ep;
        if (chapterId == null) {
          final chapters = await chaptersOf(id);
          if (chapters.isEmpty) return const Res.error('No chapters');
          chapterId = chapters.keys.first;
        }
        final info = await http.getJson(
          '${api('Reader/chapter-info')}?chapterId=$chapterId&extractPdf=true',
        );
        final pages = info is Map ? (info['pages'] as num?)?.toInt() : null;
        if (pages == null || pages <= 0) {
          return const Res.error('This chapter has no pages');
        }
        return Res([
          for (var i = 0; i < pages; i++)
            '${api('Reader/image')}?chapterId=$chapterId&page=$i'
                '&extractPdf=true',
        ]);
      });
    } catch (e) {
      return Res.error(e.toString());
    }
  }

  Future<Map<String, dynamic>> _imageConfig(String url) async {
    try {
      await _authenticate();
    } catch (_) {
      // The apiKey query parameter added by [_withKey] is enough for images
      // on most versions.
    }
    return {
      'url': _withKey(url),
      'headers': {...http.headersFor(url), 'Accept': 'image/*'},
    };
  }

  @override
  ComicSource buildSource() {
    final key = sourceKey;
    return ComicSource.builtin(
      name: connection.name,
      key: key,
      version: '1.0.0',
      explorePages: [
        ExplorePageData(
          connection.name,
          ExplorePageType.multiPageComicList,
          (page) => listSeries(page),
          null,
          null,
          null,
        ),
      ],
      categoryData: connection.categories.isEmpty
          ? null
          : CategoryData(
              title: connection.name,
              key: 'remote_$key',
              enableRankingPage: false,
              categories: [
                FixedCategoryPart('Libraries', [
                  for (final c in connection.categories)
                    CategoryItem(
                      c.title,
                      PageJumpTarget(key, 'category', {
                        'category': c.title,
                        'param': c.value,
                      }),
                    ),
                ]),
              ],
            ),
      categoryComicsData: CategoryComicsData(
        options: [
          CategoryComicsOptions(
            'Sort',
            LinkedHashMap.of({
              '4': 'Recently updated',
              '2': 'Recently added',
              '1': 'Title',
            }),
            const [],
            null,
          ),
        ],
        load: (category, param, options, page) {
          final sort = int.tryParse(options.firstOrNull ?? '') ?? 4;
          return listSeries(
            page,
            libraryId:
                param ??
                connection.categories
                    .where((c) => c.title == category)
                    .firstOrNull
                    ?.value,
            sortField: sort,
            ascending: sort == 1,
          );
        },
      ),
      searchPageData: SearchPageData(
        null,
        (keyword, page, options) => search(keyword, page),
        null,
      ),
      loadComicInfo: loadInfo,
      loadComicPages: loadPages,
      translations: remoteLibraryTranslations,
      getImageLoadingConfig: (imageKey, comicId, epId) =>
          _imageConfig(imageKey),
      getThumbnailLoadingConfig: (imageKey) async => {
        'url': _withKey(imageKey),
        'headers': {...http.headersFor(imageKey), 'Accept': 'image/*'},
      },
    );
  }
}
