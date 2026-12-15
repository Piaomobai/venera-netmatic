import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/nas/nas_connection.dart';
import 'package:venera_netmatic/foundation/nas/nas_library.dart';
import 'package:venera_netmatic/foundation/nas/nas_manager.dart';

/// Libraries the OPDS server publishes. They read the existing download
/// layout (one image per file, one folder per chapter) directly, so comics
/// downloaded by any earlier version are served without conversion.
abstract class OpdsLibrary {
  /// Path segment: `local` or `nas-<connection id>`.
  String get key;

  String get title;

  Future<List<OpdsComic>> comics({String? query, String sort = 'recent'});

  Future<OpdsComic?> find(String comicId);

  Future<List<OpdsPage>> pages(OpdsComic comic, String? chapterId);

  Future<OpdsPage?> cover(OpdsComic comic);

  /// Whether comics without chapters are listed directly as books. Counting
  /// pages needs a directory listing per entry, which is cheap locally but
  /// slow on a NAS, so NAS comics always open a chapter feed first.
  bool get inlineBooks;
}

class OpdsComic {
  const OpdsComic({
    required this.id,
    required this.title,
    this.author = '',
    this.tags = const [],
    this.updated,
    this.chapters,
    required this.source,
  });

  /// URL-safe id, unique within its library.
  final String id;
  final String title;
  final String author;
  final List<String> tags;
  final DateTime? updated;

  /// Downloaded chapters (id to title). Null for a comic without chapters.
  final Map<String, String>? chapters;

  /// The [LocalComic] or [NasLibraryComic] behind this entry.
  final Object source;
}

class OpdsPage {
  OpdsPage.file(this.name, File this.file) : load = null;

  OpdsPage.lazy(this.name, Future<Uint8List> Function() this.load)
    : file = null;

  final String name;
  final File? file;
  final Future<Uint8List> Function()? load;

  String get mimeType => imageMimeType(name);

  Future<Uint8List> readBytes() async =>
      file != null ? await file!.readAsBytes() : await load!();
}

const _imageExtensions = {
  'jpg',
  'jpeg',
  'jpe',
  'png',
  'webp',
  'gif',
  'bmp',
  'avif',
};

bool isImageName(String name) {
  final dot = name.lastIndexOf('.');
  return dot > 0 &&
      _imageExtensions.contains(name.substring(dot + 1).toLowerCase());
}

String imageMimeType(String name) {
  final ext = name.substring(name.lastIndexOf('.') + 1).toLowerCase();
  return switch (ext) {
    'png' => 'image/png',
    'webp' => 'image/webp',
    'gif' => 'image/gif',
    'bmp' => 'image/bmp',
    'avif' => 'image/avif',
    _ => 'image/jpeg',
  };
}

String encodeOpdsId(String value) =>
    base64Url.encode(utf8.encode(value)).replaceAll('=', '');

/// The author shown in feeds and written to ComicInfo.xml `<Writer>`.
///
/// Comics downloaded from comic sources usually keep the author only as an
/// `Author:` tag (the subtitle is often an uploader or empty), so fall back
/// to the author tags. Komga and Kavita read `<Writer>`, not tags.
@visibleForTesting
String opdsAuthorOf(String subtitle, List<String> tags) {
  const namespaces = {
    'author',
    'authors',
    'artist',
    'artists',
    '作者',
    '画师',
    '畫師',
  };
  final authors = <String>[];
  for (final tag in tags) {
    final i = tag.indexOf(':');
    if (i <= 0) continue;
    final namespace = tag.substring(0, i).trim().toLowerCase();
    if (!namespaces.contains(namespace)) continue;
    final name = tag.substring(i + 1).trim();
    if (name.isNotEmpty && !authors.contains(name)) authors.add(name);
  }
  if (authors.isNotEmpty) return authors.join(', ');
  return subtitle.trim();
}

String? decodeOpdsId(String value) {
  try {
    return utf8.decode(base64Url.decode(base64Url.normalize(value)));
  } catch (_) {
    return null;
  }
}

bool _matches(String query, Iterable<String> fields) {
  final needle = query.toLowerCase();
  return fields.any((f) => f.toLowerCase().contains(needle));
}

List<OpdsComic> _sorted(List<OpdsComic> comics, String sort) {
  if (sort == 'name') {
    comics.sort(
      (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
    );
  } else {
    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    comics.sort((a, b) => (b.updated ?? epoch).compareTo(a.updated ?? epoch));
  }
  return comics;
}

class LocalOpdsLibrary implements OpdsLibrary {
  LocalOpdsLibrary(this.manager);

  final LocalManager manager;

  @override
  String get key => 'local';

  @override
  bool get inlineBooks => true;

  @override
  String get title => 'Local';

  OpdsComic _wrap(LocalComic comic) {
    Map<String, String>? chapters;
    if (comic.chapters != null) {
      final all = comic.chapters!.allChapters;
      chapters = {
        for (final id in all.keys)
          if (comic.downloadedChapters.contains(id)) id: all[id]!,
      };
    }
    return OpdsComic(
      id: encodeOpdsId('${comic.comicType.value}:${comic.id}'),
      title: comic.title,
      author: opdsAuthorOf(comic.subtitle, comic.tags),
      tags: comic.tags,
      updated: comic.createdAt,
      chapters: chapters,
      source: comic,
    );
  }

  @override
  Future<List<OpdsComic>> comics({
    String? query,
    String sort = 'recent',
  }) async {
    final list = query == null || query.trim().isEmpty
        ? manager.getComics(LocalSortType.timeDesc)
        : manager.search(query.trim());
    return _sorted(list.map(_wrap).toList(), sort);
  }

  @override
  Future<OpdsComic?> find(String comicId) async {
    final decoded = decodeOpdsId(comicId);
    if (decoded == null) return null;
    final split = decoded.indexOf(':');
    if (split < 0) return null;
    final type = int.tryParse(decoded.substring(0, split));
    if (type == null) return null;
    final comic = manager.find(decoded.substring(split + 1), ComicType(type));
    return comic == null ? null : _wrap(comic);
  }

  @override
  Future<List<OpdsPage>> pages(OpdsComic comic, String? chapterId) async {
    final local = comic.source as LocalComic;
    if (local.hasChapters &&
        (chapterId == null ||
            !(comic.chapters?.containsKey(chapterId) ?? false))) {
      return const [];
    }
    final images = await manager.getImages(
      local.id,
      local.comicType,
      chapterId ?? 0,
    );
    return [
      for (final path in images)
        if (isImageName(path))
          OpdsPage.file(
            path.split(RegExp(r'[\\/]')).last,
            File(path.replaceFirst('file://', '')),
          ),
    ];
  }

  @override
  Future<OpdsPage?> cover(OpdsComic comic) async {
    final file = (comic.source as LocalComic).coverFile;
    if (!await file.exists()) return null;
    return OpdsPage.file(file.path.split(RegExp(r'[\\/]')).last, file);
  }
}

/// A NAS library synchronized by Venera (`<remote>/library` plus the index
/// written by NAS sync). The index is cached for five minutes and one
/// connection is reused while a reader turns pages.
class NasOpdsLibrary implements OpdsLibrary {
  NasOpdsLibrary(this.connection);

  final NasConnection connection;

  static final _indexCache =
      <String, (DateTime, Future<List<NasLibraryComic>>)>{};
  static final _pageCache = <String, (DateTime, List<String>)>{};
  static final _sessions = <String, (NasLibrarySession, Timer)>{};

  @override
  String get key => 'nas-${connection.id}';

  @override
  bool get inlineBooks => false;

  @override
  String get title => connection.name;

  NasLibraryService get _service => NasLibraryService(connection);

  NasLibrarySession _session() {
    final existing = _sessions[connection.id];
    existing?.$2.cancel();
    final session = existing?.$1 ?? _service.openSession();
    _sessions[connection.id] = (
      session,
      Timer(const Duration(minutes: 2), () {
        _sessions.remove(connection.id);
        session.close();
      }),
    );
    return session;
  }

  static Future<void> closeAll() async {
    // Timers and requests may change the map while sessions close.
    final sessions = _sessions.values.toList();
    _sessions.clear();
    for (final entry in sessions) {
      entry.$2.cancel();
      await entry.$1.close();
    }
    _indexCache.clear();
    _pageCache.clear();
  }

  Future<List<NasLibraryComic>> _index() {
    final cached = _indexCache[connection.id];
    if (cached != null &&
        DateTime.now().difference(cached.$1) < const Duration(minutes: 5)) {
      return cached.$2;
    }
    final future = _service.loadComics();
    _indexCache[connection.id] = (DateTime.now(), future);
    future.catchError((Object _) {
      _indexCache.remove(connection.id);
      return <NasLibraryComic>[];
    });
    return future;
  }

  OpdsComic _wrap(NasLibraryComic comic) {
    Map<String, String>? chapters;
    if (comic.chapters != null) {
      final all = comic.chapters!.allChapters;
      final downloaded = comic.downloadedChapters.toSet();
      chapters = {
        for (final id in all.keys)
          if (downloaded.isEmpty || downloaded.contains(id)) id: all[id]!,
      };
    }
    return OpdsComic(
      id: encodeOpdsId('${comic.sourceKey}\n${comic.id}'),
      title: comic.title,
      author: opdsAuthorOf(comic.subtitle, comic.tags),
      tags: comic.tags,
      updated: comic.createdAt,
      chapters: chapters,
      source: comic,
    );
  }

  @override
  Future<List<OpdsComic>> comics({
    String? query,
    String sort = 'recent',
  }) async {
    var list = (await _index()).map(_wrap);
    if (query != null && query.trim().isNotEmpty) {
      list = list.where(
        (c) => _matches(query.trim(), [c.title, c.author, ...c.tags]),
      );
    }
    return _sorted(list.toList(), sort);
  }

  @override
  Future<OpdsComic?> find(String comicId) async {
    final decoded = decodeOpdsId(comicId);
    if (decoded == null) return null;
    final split = decoded.indexOf('\n');
    if (split < 0) return null;
    final sourceKey = decoded.substring(0, split);
    final id = decoded.substring(split + 1);
    for (final comic in await _index()) {
      if (comic.id == id && comic.sourceKey == sourceKey) return _wrap(comic);
    }
    return null;
  }

  @override
  Future<List<OpdsPage>> pages(OpdsComic comic, String? chapterId) async {
    final nas = comic.source as NasLibraryComic;
    if (nas.hasChapters && chapterId == null) return const [];
    final cacheKey = '${connection.id}\n${comic.id}\n$chapterId';
    final cached = _pageCache[cacheKey];
    List<String> paths;
    if (cached != null &&
        DateTime.now().difference(cached.$1) < const Duration(minutes: 10)) {
      paths = cached.$2;
    } else {
      paths = await _session().imagePaths(nas, chapterId: chapterId);
      _pageCache[cacheKey] = (DateTime.now(), paths);
    }
    return [
      for (final path in paths)
        if (isImageName(path))
          OpdsPage.lazy(path.split('/').last, () async {
            final bytes = await _session().readComicFile(nas, path);
            if (bytes == null) {
              throw const FileSystemException('Page not found on the NAS');
            }
            return bytes;
          }),
    ];
  }

  @override
  Future<OpdsPage?> cover(OpdsComic comic) async {
    final nas = comic.source as NasLibraryComic;
    if (nas.cover.trim().isEmpty) return null;
    final bytes = await _session().readComicFile(nas, nas.cover);
    if (bytes == null) return null;
    return OpdsPage.lazy(nas.cover.split('/').last, () async => bytes);
  }

  static List<NasOpdsLibrary> all() =>
      NasManager.instance.connections.map(NasOpdsLibrary.new).toList();
}
