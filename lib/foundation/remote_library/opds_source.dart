import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/utils/cbz.dart';
import 'package:venera_netmatic/utils/translations.dart';

import 'opds_feed.dart';
import 'remote_library.dart';

/// Comic ids used by the OPDS source:
/// * `f:<url>`: a catalog feed (series, folder). Its books become chapters
///   and its sub-catalogs are listed as related comics.
/// * `b:<base64url json>`: a single book, self-contained so it can be opened
///   again from history without walking the catalog.
class OpdsBookRef {
  const OpdsBookRef({
    required this.title,
    this.pseTemplate,
    this.pageCount,
    this.acquisition,
    this.cover,
    this.authors = const [],
  });

  final String title;
  final String? pseTemplate;
  final int? pageCount;
  final String? acquisition;
  final String? cover;
  final List<String> authors;

  static OpdsBookRef? fromEntry(OpdsEntry entry) {
    final pse = entry.pseLink;
    final links = entry.acquisitionLinks;
    if (pse == null && links.isEmpty) return null;
    // A book only offered as PDF/EPUB stays listed but has no download, so
    // opening it explains the format instead of downloading it first.
    final acquisition = links.where((l) => l.isComicArchive).firstOrNull;
    return OpdsBookRef(
      title: entry.title,
      pseTemplate: pse?.href,
      pageCount: pse?.pseCount,
      acquisition: acquisition?.href,
      cover: entry.image,
      authors: entry.authors,
    );
  }

  String encode() =>
      'b:${base64Url.encode(utf8.encode(jsonEncode({'t': title, if (pseTemplate != null) 'p': pseTemplate, if (pageCount != null) 'n': pageCount, if (acquisition != null) 'a': acquisition, if (cover != null) 'c': cover, if (authors.isNotEmpty) 'w': authors}))).replaceAll('=', '')}';

  static OpdsBookRef? decode(String? id) {
    if (id == null || !id.startsWith('b:')) return null;
    try {
      final json = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(id.substring(2)))),
      );
      if (json is! Map) return null;
      return OpdsBookRef(
        title: json['t'] as String? ?? '',
        pseTemplate: json['p'] as String?,
        pageCount: (json['n'] as num?)?.toInt(),
        acquisition: json['a'] as String?,
        cover: json['c'] as String?,
        authors: [for (final a in json['w'] as List? ?? const []) '$a'],
      );
    } catch (_) {
      return null;
    }
  }
}

class OpdsLibraryClient extends RemoteLibraryClient {
  OpdsLibraryClient(super.connection);

  static const _maxFeedPages = 30;
  static const _maxPages = 100000;
  String? _searchTemplate;
  bool _searchResolved = false;
  late final _archives = RemoteArchiveCache(http);

  Future<OpdsFeed> fetchFeed(String url) async {
    final body = await http.getText(url);
    return OpdsFeed.parse(body, http.resolve(url));
  }

  @override
  Future<List<RemoteLibraryCategory>> test() async {
    final feed = await fetchFeed(connection.url);
    return [
      for (final entry in feed.entries)
        if (entry.navigationLink != null)
          RemoteLibraryCategory(entry.title, entry.navigationLink!.href),
    ];
  }

  Comic comicOf(OpdsEntry entry) {
    final book = OpdsBookRef.fromEntry(entry);
    final nav = entry.navigationLink;
    return Comic(
      entry.title,
      entry.image ?? '',
      book?.encode() ?? 'f:${nav?.href ?? ''}',
      entry.authors.isNotEmpty
          ? entry.authors.join(', ')
          : (book == null ? 'Folder'.tl : ''),
      entry.categories,
      entry.summary,
      sourceKey,
      book?.pageCount,
      null,
    );
  }

  List<Comic> comicsOf(OpdsFeed feed) => [
    for (final entry in feed.entries)
      if (entry.isBook || entry.navigationLink != null) comicOf(entry),
  ];

  /// Feed page URLs by page number, filled as `next` links are followed.
  final _pageUrls = <String, Map<int, String>>{};

  Future<Res<List<Comic>>> loadFeedPage(String url, int page) async {
    try {
      final pages = _pageUrls.putIfAbsent(url, () => {1: url});
      var known = page;
      while (!pages.containsKey(known)) {
        known--;
      }
      // A `next` link back to a page already seen (some servers point the
      // last page at itself or at the first page) ends the list instead of
      // repeating it forever.
      String? nextOf(OpdsFeed feed, int current) {
        final next = feed.nextUrl;
        if (next == null) return null;
        for (var i = 1; i <= current; i++) {
          if (pages[i] == next) return null;
        }
        return next;
      }

      while (known < page) {
        final feed = await fetchFeed(pages[known]!);
        final next = nextOf(feed, known);
        if (next == null) return const Res([], subData: null);
        pages[++known] = next;
      }
      final feed = await fetchFeed(pages[page]!);
      final next = nextOf(feed, page);
      if (next != null) pages[page + 1] = next;
      return Res(comicsOf(feed), subData: next == null ? page : null);
    } catch (e) {
      return Res.error(e.toString());
    }
  }

  Future<String?> searchTemplate() async {
    if (_searchResolved) return _searchTemplate;
    final root = await fetchFeed(connection.url);
    final link = root.searchLink;
    if (link != null) {
      if (link.href.contains('{searchTerms')) {
        _searchTemplate = link.href;
      } else {
        _searchTemplate = parseOpenSearchTemplate(
          await http.getText(link.href),
          link.href,
        );
      }
    }
    _searchResolved = true;
    return _searchTemplate;
  }

  Future<Res<ComicDetails>> loadInfo(String id) async {
    try {
      final book = OpdsBookRef.decode(id);
      if (book != null) {
        return Res(
          ComicDetails.fromJson({
            'title': book.title,
            'cover': book.cover ?? '',
            'tags': {
              if (book.authors.isNotEmpty) 'Author': book.authors,
              'Library': [connection.name],
            },
            'sourceKey': sourceKey,
            'comicId': id,
            'maxPage': book.pageCount,
          }),
        );
      }
      if (!id.startsWith('f:')) return const Res.error('Invalid comic id');
      var url = id.substring(2);
      final chapters = <String, String>{};
      final related = <Comic>[];
      final authors = <String>{};
      final categories = <String>{};
      OpdsFeed? first;
      final visited = <String>{};
      var incomplete = false;
      for (var i = 0; i < _maxFeedPages; i++) {
        if (!visited.add(url)) break;
        OpdsFeed feed;
        try {
          feed = await fetchFeed(url);
        } catch (_) {
          if (first == null) rethrow;
          // A later page: try once more, then show what was loaded rather
          // than nothing. Only the end of the list is missing.
          try {
            feed = await fetchFeed(url);
          } catch (e) {
            Log.warning('Remote library', 'Cannot load a catalog page: $e');
            incomplete = true;
            break;
          }
        }
        first ??= feed;
        for (final entry in feed.entries) {
          final ref = OpdsBookRef.fromEntry(entry);
          if (ref != null) {
            if (chapters.containsKey(ref.encode())) continue;
            var title = entry.title;
            while (chapters.containsValue(title)) {
              title = '$title ';
            }
            chapters[ref.encode()] = title;
            authors.addAll(entry.authors);
            categories.addAll(entry.categories);
          } else if (entry.navigationLink != null) {
            related.add(comicOf(entry));
          }
        }
        final next = feed.nextUrl;
        if (next == null) break;
        url = next;
      }
      final cover =
          first!.entries.map((e) => e.image).nonNulls.firstOrNull ??
          first.icon ??
          '';
      return Res(
        ComicDetails.fromJson({
          'title': first.title,
          'subtitle': authors.join(', '),
          'cover': cover,
          'description': incomplete
              ? '${'Some pages of this catalog could not be loaded, so the list is incomplete. Refresh to try again.'.tl}'
                    '${first.subtitle.isEmpty ? '' : '\n${first.subtitle}'}'
              : first.subtitle.isEmpty
              ? null
              : first.subtitle,
          'tags': {
            if (authors.isNotEmpty) 'Author': authors.toList(),
            if (categories.isNotEmpty) 'Tags': categories.toList(),
            'Library': [connection.name],
          },
          'chapters': chapters.isEmpty ? null : chapters,
          'recommend': related.map((c) => c.toJson()).toList(),
          'sourceKey': sourceKey,
          'comicId': id,
        }),
      );
    } catch (e) {
      return Res.error(e.toString());
    }
  }

  Future<Res<List<String>>> loadPages(String id, String? ep) async {
    try {
      final book = OpdsBookRef.decode(ep) ?? OpdsBookRef.decode(id);
      if (book == null) {
        return Res.error(
          'This entry is a folder. Open one of the items in it.'.tl,
        );
      }
      final pse = book.pseTemplate;
      if ((book.pageCount ?? 0) > _maxPages) {
        // Building a list this long would exhaust the memory.
        return const Res.error('The server reports an invalid page count');
      }
      if (pse != null && (book.pageCount ?? 0) > 0) {
        return Res([
          for (var i = 0; i < book.pageCount!; i++)
            fillUriTemplate(pse, {'pageNumber': '$i', 'maxWidth': '2400'}),
        ]);
      }
      final acquisition = book.acquisition;
      if (acquisition == null) {
        return Res.error(
          'The server offers this book only in formats Venera cannot read (CBZ/ZIP/7Z needed)'
              .tl,
        );
      }
      return Res(await _archives.pageKeys(acquisition));
    } catch (e) {
      return Res.error(e.toString());
    }
  }

  @override
  ComicSource buildSource() {
    final key = sourceKey;
    final source = ComicSource.builtin(
      name: connection.name,
      key: key,
      version: '1.0.0',
      explorePages: [
        ExplorePageData(
          connection.name,
          ExplorePageType.multiPageComicList,
          (page) => loadFeedPage(connection.url, page),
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
                FixedCategoryPart(connection.name, [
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
        load: (category, param, options, page) async {
          final url =
              param ??
              connection.categories
                  .where((c) => c.title == category)
                  .firstOrNull
                  ?.value;
          if (url == null) return const Res.error('Unknown category');
          return loadFeedPage(url, page);
        },
      ),
      searchPageData: SearchPageData(null, (keyword, page, options) async {
        try {
          final template = await searchTemplate();
          if (template == null) {
            return Res.error('This catalog does not support search'.tl);
          }
          final url = fillUriTemplate(template, {
            'searchTerms': keyword,
            'startPage': '$page',
            'startIndex': '${(page - 1) * 20}',
            'count': '20',
          });
          if (page == 1 ||
              template.contains('{startPage') ||
              template.contains('{startIndex')) {
            // The URL already points at the requested page: load it as the
            // first page of its own feed instead of following `next` links
            // from it (which skipped pages).
            final res = await loadFeedPage(url, 1);
            if (res.error || page == 1) return res;
            return Res(res.data, subData: res.subData == null ? null : page);
          }
          return await loadFeedPage(
            fillUriTemplate(template, {'searchTerms': keyword}),
            page,
          );
        } catch (e) {
          return Res.error(e.toString());
        }
      }, null),
      loadComicInfo: loadInfo,
      loadComicPages: loadPages,
      translations: remoteLibraryTranslations,
      getImageLoadingConfig: (imageKey, comicId, epId) async => {
        'headers': http.headersFor(imageKey),
      },
      getThumbnailLoadingConfig: (imageKey) async => {
        'headers': http.headersFor(imageKey),
      },
    );
    source.imageBytesLoader = (imageKey, comicId, epId, {cancelToken}) async {
      if (RemoteArchiveCache.isArchiveKey(imageKey)) {
        // The archive download is shared by every page of the book, so a
        // cancelled page only stops waiting for it.
        final page = _archives.readPage(imageKey);
        if (cancelToken == null) return page;
        return await Future.any([
          page,
          cancelToken.whenCancel.then<Uint8List>((e) => throw e),
        ]);
      }
      return Uint8List.fromList(
        await http.getBytes(imageKey, cancelToken: cancelToken),
      );
    };
    return source;
  }
}

/// Downloads a book archive (CBZ/ZIP/7Z) once, extracts it into the cache
/// and serves its images. Used when a server offers no page streaming.
class RemoteArchiveCache {
  RemoteArchiveCache(this.http);

  final RemoteLibraryHttp http;

  static const _prefix = 'remote-archive:';
  static const _keep = 4;
  static final _pending = <String, Future<Directory>>{};
  static const _imageExtensions = {
    'jpg',
    'jpeg',
    'jpe',
    'png',
    'webp',
    'gif',
    'bmp',
    'avif',
  };

  static bool isArchiveKey(String key) => key.startsWith(_prefix);

  Directory _root() =>
      Directory('${App.cachePath}${Platform.pathSeparator}remote_archives');

  Future<Directory> _extracted(String url) {
    final hash = sha1.convert(utf8.encode(url)).toString().substring(0, 20);
    return _pending.putIfAbsent(hash, () async {
      try {
        final dir = Directory('${_root().path}${Platform.pathSeparator}$hash');
        final done = File('${dir.path}${Platform.pathSeparator}.complete');
        if (await done.exists()) {
          // The marker's time records the last use for eviction.
          await done.setLastModified(DateTime.now()).catchError((_) {});
          return dir;
        }
        if (await dir.exists()) await dir.delete(recursive: true);
        await dir.create(recursive: true);
        final archive = File('${dir.path}.download');
        try {
          await http.downloadToFile(
            url,
            archive,
            accept: (type) => isReadableArchive(type ?? '', url),
          );
          await CBZ.extractArchive(archive, dir);
        } catch (_) {
          // An unfinished book would take up a place in the cache.
          await dir.delete(recursive: true).catchError((_) => dir);
          rethrow;
        } finally {
          await archive.delete().catchError((_) => archive);
        }
        await done.writeAsString(url);
        await _evict(dir);
        return dir;
      } finally {
        // The block body matters: returning the removed future would report a
        // failed download a second time, as an uncaught error.
        unawaited(
          Future(() {
            _pending.remove(hash);
          }),
        );
      }
    });
  }

  Future<void> _evict(Directory keep) async {
    try {
      DateTime used(Directory dir) {
        final marker = File('${dir.path}${Platform.pathSeparator}.complete');
        return marker.existsSync()
            ? marker.lastModifiedSync()
            : dir.statSync().modified;
      }

      final dirs = _root().listSync().whereType<Directory>().toList()
        ..sort((a, b) => used(b).compareTo(used(a)));
      for (final dir in dirs.skip(_keep)) {
        if (dir.path != keep.path) await dir.delete(recursive: true);
      }
      // Left behind when the app was closed during a download.
      final stale = DateTime.now().subtract(const Duration(days: 1));
      for (final file in _root().listSync().whereType<File>()) {
        if (file.lastModifiedSync().isBefore(stale)) await file.delete();
      }
    } catch (_) {
      // Cache cleanup is best effort.
    }
  }

  Future<List<String>> pageKeys(String url) async {
    final dir = await _extracted(url);
    final files = dir
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .where((f) {
          final name = f.uri.pathSegments.last;
          final dot = name.lastIndexOf('.');
          return !name.startsWith('.') &&
              dot > 0 &&
              _imageExtensions.contains(name.substring(dot + 1).toLowerCase());
        })
        .map((f) => f.path.substring(dir.path.length + 1))
        .toList();
    files.sort(compareNatural);
    if (files.isEmpty) throw const RemoteLibraryException('No images found');
    final encoded = base64Url.encode(utf8.encode(url)).replaceAll('=', '');
    return [for (final f in files) '$_prefix$encoded#$f'];
  }

  Future<Uint8List> readPage(String key) async {
    final body = key.substring(_prefix.length);
    final hash = body.indexOf('#');
    final url = utf8.decode(
      base64Url.decode(base64Url.normalize(body.substring(0, hash))),
    );
    final relative = body.substring(hash + 1);
    if (relative.split(RegExp(r'[\\/]')).contains('..')) {
      throw const RemoteLibraryException('Invalid page path');
    }
    final dir = await _extracted(url);
    return File('${dir.path}${Platform.pathSeparator}$relative').readAsBytes();
  }
}

/// Orders `2.jpg` before `10.jpg` and `ch2/1.jpg` before `ch10/1.jpg`.
int compareNatural(String a, String b) {
  final pattern = RegExp(r'(\d+)|(\D+)');
  final x = pattern
      .allMatches(a.toLowerCase())
      .map((m) => m.group(0)!)
      .toList();
  final y = pattern
      .allMatches(b.toLowerCase())
      .map((m) => m.group(0)!)
      .toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final nx = int.tryParse(x[i]);
    final ny = int.tryParse(y[i]);
    final c = nx != null && ny != null
        ? nx.compareTo(ny)
        : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}
