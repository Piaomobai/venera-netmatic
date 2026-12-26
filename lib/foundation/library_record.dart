import 'dart:convert';
import 'dart:io';

import 'comic_source/comic_source.dart';
import 'comic_type.dart';
import 'local.dart';
import 'log.dart';

/// `local_index.json` repeats what local.db lists.
///
/// local.db can be lost while the comic files, favorites and history remain,
/// and the latter two know a comic only by its id and source. With this record,
/// a comic found again in its folder gets back the ones it had.
class LibraryRecord {
  LibraryRecord(String dataPath) : _file = File('$dataPath/local_index.json');

  final File _file;

  List<LocalComic> read() {
    final comics = <LocalComic>[];
    try {
      if (!_file.existsSync()) return comics;
      final json = jsonDecode(_file.readAsStringSync()) as Map;
      for (final entry in json['comics'] as List) {
        try {
          comics.add(_fromJson(entry as Map));
        } catch (e) {
          Log.error('Library record', 'Skipped an entry: $e');
        }
      }
    } catch (e, s) {
      Log.error('Library record', 'Could not read ${_file.path}: $e', s);
    }
    return comics;
  }

  /// Records [comics] and forgets [removed]. Other entries stay, as local.db
  /// lists none of them after it was lost. False when the file is not written.
  bool update(Iterable<LocalComic> comics, Set<(int, String)> removed) {
    final entries = {for (final comic in read()) _key(comic): comic};
    removed.forEach(entries.remove);
    final current = {for (final comic in comics) _key(comic): comic};
    // A folder belongs to the comic that has it now.
    final taken = {for (final comic in current.values) comic.directory};
    entries.removeWhere((_, comic) => taken.contains(comic.directory));
    entries.addAll(current);
    try {
      final temp = File('${_file.path}.tmp');
      temp.writeAsStringSync(
        jsonEncode({
          'comics': [for (final comic in entries.values) _toJson(comic)],
        }),
        flush: true,
      );
      temp.renameSync(_file.path);
      return true;
    } on FileSystemException catch (e, s) {
      Log.error('Library record', 'Could not write ${_file.path}: $e', s);
      return false;
    }
  }

  static (int, String) _key(LocalComic comic) =>
      (comic.comicType.value, comic.id);

  static Map<String, dynamic> _toJson(LocalComic comic) => {
    'id': comic.id,
    'type': comic.comicType.value,
    'sourceKey': comic.originalSourceKey,
    'title': comic.title,
    'subtitle': comic.subtitle,
    'tags': comic.tags,
    'directory': comic.directory,
    'chapters': comic.chapters?.toJson(),
    'cover': comic.cover,
    'downloadedChapters': comic.downloadedChapters,
    'createdAt': comic.createdAt.millisecondsSinceEpoch,
  };

  static LocalComic _fromJson(Map json) => LocalComic(
    id: json['id'] as String,
    comicType: ComicType(json['type'] as int),
    originalSourceKey: json['sourceKey'] as String?,
    title: json['title'] as String,
    subtitle: json['subtitle'] as String,
    tags: List<String>.from(json['tags'] as List),
    directory: json['directory'] as String,
    chapters: ComicChapters.fromJsonOrNull(json['chapters']),
    cover: json['cover'] as String,
    downloadedChapters: List<String>.from(json['downloadedChapters'] as List),
    createdAt: DateTime.fromMillisecondsSinceEpoch(json['createdAt'] as int),
  );
}
