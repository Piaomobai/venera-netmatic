import 'dart:collection';

import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/utils/translations.dart';

import 'remote_library.dart';

/// Komga REST API (tested against the 1.30 OpenAPI description). Series are
/// comics and books are chapters. The POST search endpoints added in 1.19
/// are used first; older servers fall back to the deprecated GET endpoints.
class KomgaLibraryClient extends RemoteLibraryClient {
  KomgaLibraryClient(super.connection);

  static const pageSize = 30;
  bool? _legacyApi;

  String api(String path) => '${connection.url}/api/v1/$path';

  @override
  Future<List<RemoteLibraryCategory>> test() async {
    final libraries = await http.getJson(api('libraries'));
    if (libraries is! List) {
      throw const RemoteLibraryException('Unexpected response from Komga');
    }
    return [
      for (final library in libraries)
        if (library is Map && library['unavailable'] != true)
          RemoteLibraryCategory('${library['name']}', '${library['id']}'),
    ];
  }

  Comic comicOf(Map series) {
    final metadata = series['metadata'] as Map? ?? const {};
    final booksMetadata = series['booksMetadata'] as Map? ?? const {};
    final authors = <String>{
      for (final a in booksMetadata['authors'] as List? ?? const [])
        if (a is Map && a['name'] != null) '${a['name']}',
    }.toList();
    final tags = <String>{
      for (final t in metadata['genres'] as List? ?? const []) '$t',
      for (final t in metadata['tags'] as List? ?? const []) '$t',
      for (final t in booksMetadata['tags'] as List? ?? const []) '$t',
    }.toList();
    return Comic(
      '${metadata['title'] ?? series['name']}',
      api('series/${series['id']}/thumbnail'),
      '${series['id']}',
      authors.isNotEmpty
          ? authors.join(', ')
          : '@n books'.tlParams({'n': series['booksCount'] ?? 0}),
      tags,
      '${metadata['summary'] ?? booksMetadata['summary'] ?? ''}',
      sourceKey,
      null,
      metadata['language'] is String &&
              (metadata['language'] as String).isNotEmpty
          ? metadata['language'] as String
          : null,
    );
  }

  /// Lists series, newest first, optionally limited to a library or matching
  /// a full-text query. [page] starts at 1.
  Future<Res<List<Comic>>> listSeries(
    int page, {
    String? libraryId,
    String? search,
    String sort = 'lastModified,desc',
  }) async {
    try {
      dynamic result;
      final query =
          'page=${page - 1}&size=$pageSize&sort=${Uri.encodeQueryComponent(sort)}';
      if (_legacyApi != true) {
        try {
          result = await http.postJson('${api('series/list')}?$query', {
            if (libraryId != null)
              'condition': {
                'libraryId': {'operator': 'is', 'value': libraryId},
              },
            if (search != null && search.isNotEmpty) 'fullTextSearch': search,
          });
          _legacyApi = false;
        } on RemoteLibraryException catch (e) {
          if (e.statusCode != 404 && e.statusCode != 405) rethrow;
          _legacyApi = true;
        }
      }
      if (_legacyApi == true) {
        result = await http.getJson(
          '${api('series')}?$query'
          '${libraryId == null ? '' : '&library_id=${Uri.encodeQueryComponent(libraryId)}'}'
          '${search == null || search.isEmpty ? '' : '&search=${Uri.encodeQueryComponent(search)}'}',
        );
      }
      if (result is! Map || result['content'] is! List) {
        return const Res.error('Unexpected response from Komga');
      }
      return Res([
        for (final series in result['content'] as List)
          if (series is Map) comicOf(series),
      ], subData: (result['totalPages'] as num?)?.toInt() ?? 1);
    } catch (e) {
      return Res.error(e.toString());
    }
  }

  Future<List<Map>> books(String seriesId) async {
    dynamic result;
    const sort = 'sort=metadata.numberSort,asc&unpaged=true';
    if (_legacyApi != true) {
      try {
        result = await http.postJson('${api('books/list')}?$sort', {
          'condition': {
            'seriesId': {'operator': 'is', 'value': seriesId},
          },
        });
        _legacyApi = false;
      } on RemoteLibraryException catch (e) {
        if (e.statusCode != 404 && e.statusCode != 405) rethrow;
        _legacyApi = true;
      }
    }
    if (_legacyApi == true) {
      result = await http.getJson('${api('series/$seriesId/books')}?$sort');
    }
    if (result is! Map || result['content'] is! List) {
      throw const RemoteLibraryException('Unexpected response from Komga');
    }
    return [
      for (final book in result['content'] as List)
        if (book is Map) book,
    ];
  }

  Future<Res<ComicDetails>> loadInfo(String id) async {
    try {
      final series = await http.getJson(api('series/$id'));
      if (series is! Map) return const Res.error('Series not found');
      final list = await books(id);
      final metadata = series['metadata'] as Map? ?? const {};
      final booksMetadata = series['booksMetadata'] as Map? ?? const {};
      final authors = <String>{};
      final roles = <String, Set<String>>{};
      for (final a in booksMetadata['authors'] as List? ?? const []) {
        if (a is! Map || a['name'] == null) continue;
        authors.add('${a['name']}');
        roles
            .putIfAbsent('${a['role'] ?? 'author'}', () => {})
            .add('${a['name']}');
      }
      final chapters = <String, String>{};
      for (final book in list) {
        final bookMetadata = book['metadata'] as Map? ?? const {};
        var title = '${bookMetadata['title'] ?? book['name']}';
        final number = '${bookMetadata['number'] ?? ''}';
        if (number.isNotEmpty && !title.contains(number)) {
          title = '$number. $title';
        }
        chapters['${book['id']}'] = title;
      }
      String? text(Object? v) => v is String && v.isNotEmpty ? v : null;
      return Res(
        ComicDetails.fromJson({
          'title': '${metadata['title'] ?? series['name']}',
          'subtitle': authors.join(', '),
          'cover': api('series/$id/thumbnail'),
          'description':
              text(metadata['summary']) ?? text(booksMetadata['summary']),
          'tags': {
            if (authors.isNotEmpty) 'Author': authors.toList(),
            for (final role in roles.entries)
              if (role.key != 'writer' && role.key != 'author')
                role.key: role.value.toList(),
            if ((metadata['genres'] as List? ?? const []).isNotEmpty)
              'Genres': [for (final g in metadata['genres']) '$g'],
            if ((metadata['tags'] as List? ?? const []).isNotEmpty ||
                (booksMetadata['tags'] as List? ?? const []).isNotEmpty)
              'Tags': {
                for (final t in metadata['tags'] as List? ?? const []) '$t',
                for (final t in booksMetadata['tags'] as List? ?? const [])
                  '$t',
              }.toList(),
            if (text(metadata['publisher']) != null)
              'Publisher': [metadata['publisher']],
            if (text(metadata['status']) != null)
              'Status': [metadata['status']],
            if (text(metadata['language']) != null)
              'Language': [metadata['language']],
            'Library': [connection.name],
          },
          'chapters': chapters.isEmpty ? null : chapters,
          'sourceKey': sourceKey,
          'comicId': id,
          'updateTime': text(series['lastModified'])?.split('T').first,
          'url': '${connection.url}/series/$id',
        }),
      );
    } catch (e) {
      return Res.error(e.toString());
    }
  }

  Future<Res<List<String>>> loadPages(String id, String? ep) async {
    try {
      var bookId = ep;
      if (bookId == null) {
        final list = await books(id);
        if (list.isEmpty) return const Res.error('This series has no books');
        bookId = '${list.first['id']}';
      }
      final pages = await http.getJson(api('books/$bookId/pages'));
      if (pages is! List) return const Res.error('Unexpected response');
      if (pages.isEmpty) return const Res.error('This book has no pages');
      return Res([
        for (final page in pages)
          if (page is Map) api('books/$bookId/pages/${page['number']}'),
      ]);
    } catch (e) {
      return Res.error(e.toString());
    }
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
              'lastModified,desc': 'Recently updated',
              'createdDate,desc': 'Recently added',
              'metadata.titleSort,asc': 'Title',
            }),
            const [],
            null,
          ),
        ],
        load: (category, param, options, page) => listSeries(
          page,
          libraryId:
              param ??
              connection.categories
                  .where((c) => c.title == category)
                  .firstOrNull
                  ?.value,
          sort: options.firstOrNull ?? 'lastModified,desc',
        ),
      ),
      searchPageData: SearchPageData(
        null,
        (keyword, page, options) =>
            listSeries(page, search: keyword, sort: 'metadata.titleSort,asc'),
        null,
      ),
      loadComicInfo: loadInfo,
      loadComicPages: loadPages,
      translations: remoteLibraryTranslations,
      getImageLoadingConfig: (imageKey, comicId, epId) async => {
        'headers': {...http.headersFor(imageKey), 'Accept': 'image/*'},
      },
      getThumbnailLoadingConfig: (imageKey) async => {
        'headers': {...http.headersFor(imageKey), 'Accept': 'image/*'},
      },
    );
  }
}
