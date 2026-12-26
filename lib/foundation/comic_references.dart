import 'package:path/path.dart' as p;

import '../utils/io.dart';
import 'comic_type.dart';
import 'favorites.dart';
import 'history.dart';
import 'local.dart';
import 'log.dart';

/// What favorites, history or image favorites remember about a comic.
class ComicReference {
  const ComicReference(
    this.id,
    this.type,
    this.title,
    this.author, [
    this.tags = const [],
  ]);

  final String id;
  final ComicType type;
  final String title;
  final String author;
  final List<String> tags;
}

List<ComicReference> comicReferences() {
  final references = <ComicReference>[];
  void collect(String from, Iterable<ComicReference> Function() read) {
    try {
      references.addAll(read());
    } catch (e, s) {
      Log.error('Local library', 'Could not read $from: $e', s);
    }
  }

  if (LocalFavoritesManager().isInitialized) {
    collect(
      'favorites',
      () => LocalFavoritesManager().getAllComics().map(
        (c) => ComicReference(c.id, c.type, c.name, c.author, c.tags),
      ),
    );
  }
  if (HistoryManager().isInitialized) {
    collect(
      'history',
      () => HistoryManager().getAll().map(
        (c) => ComicReference(c.id, c.type, c.title, c.subtitle),
      ),
    );
    collect(
      'image favorites',
      () => ImageFavoriteManager().getAll().map(
        (c) => ComicReference(
          c.id,
          ComicType.fromKey(c.sourceKey),
          c.title,
          c.author,
          c.tags,
        ),
      ),
    );
  }
  return references;
}

/// For comics found in the storage folder that have no record: gives each the
/// identity [references] know it by, where only one comic can be meant.
///
/// [found] is returned in the same order, unchanged where the name does not
/// match or could stand for more than one comic. [others] are the directories of
/// the other comics in the library, and [taken] the ids some of them are about
/// to get.
List<LocalComic> matchReferences(
  List<LocalComic> found, {
  required Iterable<String> others,
  required List<ComicReference> references,
  required Set<(int, String)> taken,
}) {
  final places = [for (final comic in found) _Place.of(comic.directory)];
  final all = [
    ...places.nonNulls,
    for (final directory in others) ?_Place.of(directory),
  ];
  final matches = List<List<ComicReference>>.filled(found.length, const []);
  final claims = <(int, String), int>{};
  for (var i = 0; i < found.length; i++) {
    final place = places[i];
    if (place == null) continue;
    // "Name(1)" is what a second comic called "Name" is stored as.
    final copy = RegExp('^${RegExp.escape(place.name)}\\(\\d+\\)\$');
    final namesakes = all.where(
      (o) =>
          o.source == place.source &&
          (o.name == place.name || copy.hasMatch(o.name)),
    );
    if (namesakes.length > 1) continue;
    final named = references
        .where((r) => place.holds(r.type) && _isFolderOf(place.name, r.title))
        .toList();
    final keys = {for (final r in named) (r.type.value, r.id)};
    if (keys.length != 1) continue;
    final key = keys.single;
    final same = references
        .where((r) => (r.type.value, r.id) == key)
        .toList(growable: false);
    if (!place.isByOneOf(same) || taken.contains(key)) continue;
    if (LocalManager().find(key.$2, named.first.type) != null) continue;
    // The one the folder is named after comes first: it names the comic.
    matches[i] = [...named, ...same];
    claims.update(key, (n) => n + 1, ifAbsent: () => 1);
  }
  return [
    for (var i = 0; i < found.length; i++)
      if (matches[i].isEmpty ||
          claims[(matches[i].first.type.value, matches[i].first.id)] != 1)
        found[i]
      else
        _identified(found[i], matches[i]),
  ];
}

LocalComic _identified(LocalComic comic, List<ComicReference> references) {
  final first = references.first;
  String? author;
  var tags = const <String>[];
  for (final reference in references) {
    if (reference.author.isNotEmpty) author ??= reference.author;
    if (tags.isEmpty) tags = reference.tags;
  }
  return LocalComic(
    id: first.id,
    comicType: first.type,
    originalSourceKey: first.type.comicSource?.key,
    title: first.title,
    subtitle: author ?? comic.subtitle,
    tags: List.of(tags),
    directory: comic.directory,
    chapters: comic.chapters,
    cover: comic.cover,
    downloadedChapters: comic.downloadedChapters,
    createdAt: comic.createdAt,
  );
}

/// Whether a comic called [title] is stored in a folder called [name].
bool _isFolderOf(String name, String title) {
  if (title == name) return true;
  // Downloads cut long titles before cleaning them.
  if (title.length > 80) title = title.substring(0, 80);
  try {
    return sanitizeFileName(title) == name;
  } catch (_) {
    return false; // No folder can be named after it.
  }
}

/// Where a folder is in the storage folder.
class _Place {
  const _Place(this.source, this.author, this.name);

  /// The comic source folder of a download, null for other comics.
  final String? source;
  final String? author;
  final String name;

  static _Place? of(String directory) {
    if (p.isAbsolute(directory)) return null;
    final parts = p.split(directory);
    if (parts.length == 1) return _Place(null, null, parts[0]);
    if (parts.length != 3) return null;
    final source = parts[0] == 'local' ? null : parts[0];
    return _Place(source, parts[1], parts[2]);
  }

  bool holds(ComicType type) {
    if (source == null) return type == ComicType.local;
    return type != ComicType.local &&
        type.comicSource != null &&
        LocalManager.sourceFolderName(type) == source;
  }

  /// A download is filed under its author, so that has to agree when both
  /// sides name one.
  bool isByOneOf(List<ComicReference> references) {
    if (source == null || author == LocalManager.unknownAuthorFolder) {
      return true;
    }
    const namespaces = {'author', 'authors', 'artist', 'artists', '作者', '画师'};
    final authors = [
      for (final reference in references) ...[
        reference.author,
        for (final tag in reference.tags)
          if (tag.indexOf(':') case final colon when colon > 0)
            if (namespaces.contains(tag.substring(0, colon).toLowerCase()))
              tag.substring(colon + 1),
      ],
    ].where((a) => a.trim().isNotEmpty);
    return authors.isEmpty ||
        authors.any((a) => LocalManager.authorFolderName(a) == author);
  }
}
