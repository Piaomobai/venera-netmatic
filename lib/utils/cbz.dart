import 'dart:isolate';
import 'dart:convert';
import 'package:flutter_7zip/flutter_7zip.dart';
import 'package:path/path.dart' as path_util;
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/network/download.dart';
import 'package:venera_netmatic/utils/comic_files.dart';
import 'package:venera_netmatic/utils/ext.dart';
import 'package:venera_netmatic/utils/file_type.dart';
import 'package:venera_netmatic/utils/io.dart';
import 'package:zip_flutter/zip_flutter.dart';

class ComicMetaData {
  final String title;

  final String author;

  final List<String> tags;

  final List<ComicChapter>? chapters;

  Map<String, dynamic> toJson() => {
    'title': title,
    'author': author,
    'tags': tags,
    'chapters': chapters?.map((e) => e.toJson()).toList(),
  };

  ComicMetaData.fromJson(Map<String, dynamic> json)
    : title = json['title'],
      author = json['author'] ?? '',
      tags = List<String>.from(json['tags'] ?? const []),
      chapters = json['chapters'] == null
          ? null
          : List<ComicChapter>.from(
              json['chapters'].map((e) => ComicChapter.fromJson(e)),
            );

  ComicMetaData({
    required this.title,
    required this.author,
    required this.tags,
    this.chapters,
  });
}

class ComicChapter {
  final String title;

  final int start;

  final int end;

  Map<String, dynamic> toJson() => {'title': title, 'start': start, 'end': end};

  ComicChapter.fromJson(Map<String, dynamic> json)
    : title = json['title'],
      start = json['start'],
      end = json['end'];

  ComicChapter({required this.title, required this.start, required this.end});
}

/// Comic Book Archive. Currently supports CBZ, ZIP and 7Z formats.
abstract class CBZ {
  static Future<FileType> checkType(File file) async {
    var header = <int>[];
    await for (var bytes in file.openRead()) {
      header.addAll(bytes);
      if (header.length >= 32) break;
    }
    return detectFileType(header);
  }

  static Future<void> extractArchive(File file, Directory out) async {
    var fileType = await checkType(file);
    if (fileType.mime == 'application/zip') {
      // Synchronous ZIP I/O must not block the UI isolate.
      final archive = file.path;
      final output = out.path;
      await Isolate.run(() => extractComicArchive(archive, output));
    } else if (fileType.mime == "application/x-7z-compressed") {
      // flutter_7zip writes each entry to `out/<name>` without checking the
      // name, so reject unsafe names before anything is written.
      await Isolate.run(() => _check7zEntries(file.path));
      await SZArchive.extractIsolates(file.path, out.path, 4);
      final root = path_util.canonicalize(out.path);
      for (final entity in out.listSync(recursive: true, followLinks: false)) {
        if (entity is Link) {
          throw FormatException('Unsafe archive symlink: ${entity.path}');
        }
        final target = path_util.canonicalize(entity.path);
        if (target != root && !path_util.isWithin(root, target)) {
          throw FormatException('Unsafe archive entry: ${entity.path}');
        }
      }
    } else {
      throw Exception('Unsupported archive type');
    }
  }

  static void _check7zEntries(String archivePath) {
    final archive = SZArchive.open(archivePath);
    try {
      for (var i = 0; i < archive.numFiles; i++) {
        final name = archive.getFile(i).name.replaceAll('\\', '/');
        final parts = name.split('/');
        if (name.startsWith('/') ||
            RegExp(r'^[A-Za-z]:').hasMatch(name) ||
            parts.any((part) => part == '..')) {
          throw FormatException('Unsafe archive entry: $name');
        }
      }
    } finally {
      archive.dispose();
    }
  }

  static List<FileSystemEntity> _visibleEntries(Directory directory) =>
      directory
          .listSync(followLinks: false)
          .where((entry) => !isHiddenComicEntry(entry.name))
          .toList();

  /// The images in [directory] in reading order.
  static List<File> _images(Directory directory, {bool recursive = false}) {
    final files = <File>[];
    final folders = <Directory>[];
    for (final entry in _visibleEntries(directory)) {
      if (entry is File && isComicImageFileName(entry.name)) {
        files.add(entry);
      } else if (entry is Directory) {
        folders.add(entry);
      }
    }
    files.sort((a, b) => compareComicPages(a.name, b.name));
    if (recursive) {
      folders.sort((a, b) => compareNatural(a.name, b.name));
      for (final folder in folders) {
        files.addAll(_images(folder, recursive: true));
      }
    }
    return files;
  }

  static Future<LocalComic> import(File file) async {
    final rootCache = Directory(
      FilePath.join(
        App.cachePath,
        'cbz_import_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    if (rootCache.existsSync()) rootCache.deleteSync(recursive: true);
    rootCache.createSync(recursive: true);
    try {
      await extractArchive(file, rootCache);
      var contentDir = rootCache;
      // Unwrap `Title/Title/...`, ignoring what archivers add on their own.
      while (true) {
        final entries = _visibleEntries(contentDir);
        if (entries.length != 1 || entries.first is! Directory) break;
        contentDir = entries.first as Directory;
      }
      var metaDataFile = File(FilePath.join(contentDir.path, 'metadata.json'));
      ComicMetaData? metaData;
      if (metaDataFile.existsSync()) {
        try {
          metaData = ComicMetaData.fromJson(
            jsonDecode(metaDataFile.readAsStringSync()),
          );
        } catch (_) {}
      }
      final dot = file.name.lastIndexOf('.');
      final fileTitle = dot > 0 ? file.name.substring(0, dot) : file.name;
      metaData ??= ComicMetaData(title: fileTitle, author: "", tags: []);
      if (metaData.title.replaceAll(RegExp(r'[\s.]'), '').isEmpty) {
        metaData = ComicMetaData(
          title: fileTitle,
          author: metaData.author,
          tags: metaData.tags,
          chapters: metaData.chapters,
        );
      }
      var old = LocalManager().findByName(metaData.title);
      if (old != null) {
        throw Exception('Comic with name ${metaData.title} already exists');
      }
      var files = _images(contentDir);
      var coverFile = files.firstWhereOrNull(
        (element) => element.name.toLowerCase().startsWith('cover.'),
      );
      if (coverFile != null) files.remove(coverFile);
      // Without metadata, a folder per chapter (`Chapter 1/001.jpg`) is the
      // usual layout when there are no pages at the top level.
      if (files.isEmpty && metaData.chapters == null) {
        final chapterDirs =
            _visibleEntries(contentDir).whereType<Directory>().toList()
              ..sort((a, b) => compareNatural(a.name, b.name));
        final chapters = <ComicChapter>[];
        for (final directory in chapterDirs) {
          final pages = _images(directory, recursive: true);
          if (pages.isEmpty) continue;
          chapters.add(
            ComicChapter(
              title: directory.name,
              start: files.length + 1,
              end: files.length + pages.length,
            ),
          );
          files.addAll(pages);
        }
        if (chapters.isNotEmpty) {
          metaData = ComicMetaData(
            title: metaData.title,
            author: metaData.author,
            tags: metaData.tags,
            chapters: chapters,
          );
        }
      }
      coverFile ??= files.firstOrNull;
      if (coverFile == null) {
        throw Exception('No images found in the archive');
      }
      // An archive holding only a cover still has that one page.
      if (files.isEmpty) files = [coverFile];
      Map<String, String>? cpMap;
      final dirName = findValidDirectoryName(
        LocalManager().path,
        metaData.title,
      );
      var dest = Directory(FilePath.join(LocalManager().path, dirName));
      dest.createSync(recursive: true);
      try {
        await coverFile.copyMem(
          FilePath.join(dest.path, 'cover.${coverFile.extension}'),
        );
        if (metaData.chapters == null) {
          for (var i = 0; i < files.length; i++) {
            var src = files[i];
            var dst = File(
              FilePath.join(dest.path, '${i + 1}.${src.path.split('.').last}'),
            );
            await src.copyMem(dst.path);
          }
        } else {
          // A list, not a map: grouped comics often repeat chapter titles.
          var chapters = <MapEntry<String, List<File>>>[];
          for (var chapter in metaData.chapters!) {
            if (chapter.start < 1 ||
                chapter.end < chapter.start ||
                chapter.end > files.length) {
              throw RangeError(
                'Invalid chapter range ${chapter.start}-${chapter.end}',
              );
            }
            chapters.add(
              MapEntry(
                chapter.title,
                files.sublist(chapter.start - 1, chapter.end),
              ),
            );
          }
          var chapterIndex = 1;
          cpMap = <String, String>{};
          for (var chapter in chapters) {
            cpMap[chapterIndex.toString()] = chapter.key;
            var chapterDir = Directory(
              FilePath.join(dest.path, chapterIndex.toString()),
            );
            chapterDir.createSync();
            for (
              var pageIndex = 0;
              pageIndex < chapter.value.length;
              pageIndex++
            ) {
              var src = chapter.value[pageIndex];
              var dst = File(
                FilePath.join(
                  chapterDir.path,
                  '${pageIndex + 1}.${src.path.split('.').last}',
                ),
              );
              await src.copyMem(dst.path);
            }
            chapterIndex++;
          }
        }
        var comic = LocalComic(
          id: LocalManager().findValidId(ComicType.local),
          title: metaData.title,
          subtitle: metaData.author,
          tags: metaData.tags,
          comicType: ComicType.local,
          directory: dest.name,
          chapters: ComicChapters.fromJsonOrNull(cpMap),
          downloadedChapters: cpMap?.keys.toList() ?? [],
          cover: 'cover.${coverFile.extension}',
          createdAt: DateTime.now(),
        );
        return comic;
      } catch (_) {
        // Do not leave a half-filled folder that a later restore would
        // pick up as a comic.
        await dest.deleteIgnoreError(recursive: true);
        rethrow;
      }
    } finally {
      await rootCache.deleteIgnoreError(recursive: true);
    }
  }

  static Future<File> export(LocalComic comic, String outFilePath) async {
    var cache = Directory(
      FilePath.join(
        App.cachePath,
        'cbz_export_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    if (cache.existsSync()) cache.deleteSync(recursive: true);
    cache.createSync(recursive: true);
    try {
      List<ComicChapter>? chapters;
      if (comic.chapters == null) {
        var images = await LocalManager().getImages(
          comic.id,
          comic.comicType,
          1,
        );
        int i = 1;
        for (var image in images) {
          var src = File(image.replaceFirst('file://', ''));
          var width = images.length.toString().length;
          var dstName =
              '${i.toString().padLeft(width, '0')}.${image.split('.').last}';
          var dst = File(FilePath.join(cache.path, dstName));
          await src.copyMem(dst.path);
          i++;
        }
      } else {
        chapters = [];
        var allImages = <String>[];
        for (var c in comic.downloadedChaptersInOrder) {
          var chapterName = comic.chapters![c] ?? c;
          var images = await LocalManager().getImages(
            comic.id,
            comic.comicType,
            c,
          );
          if (images.isEmpty) continue;
          final start = allImages.length + 1;
          allImages.addAll(images);
          final end = allImages.length;
          chapters.add(
            ComicChapter(title: chapterName, start: start, end: end),
          );
        }
        int i = 1;
        for (var image in allImages) {
          var src = File(image.replaceFirst('file://', ''));
          var width = allImages.length.toString().length;
          var dstName =
              '${i.toString().padLeft(width, '0')}.${image.split('.').last}';
          var dst = File(FilePath.join(cache.path, dstName));
          await src.copyMem(dst.path);
          i++;
        }
      }
      var cover = comic.coverFile;
      if (cover.existsSync()) {
        await cover.copyMem(
          FilePath.join(cache.path, 'cover.${cover.path.split('.').last}'),
        );
      }
      final metaData = ComicMetaData(
        title: comic.title,
        author: comic.subtitle,
        tags: comic.tags,
        chapters: chapters,
      );
      await File(
        FilePath.join(cache.path, 'metadata.json'),
      ).writeAsString(jsonEncode(metaData));
      await File(
        FilePath.join(cache.path, 'ComicInfo.xml'),
      ).writeAsString(_buildComicInfoXml(metaData));
      var cbz = File(outFilePath);
      if (cbz.existsSync()) cbz.deleteSync();
      await _compress(cache.path, cbz.path);
      return cbz;
    } finally {
      await cache.deleteIgnoreError(recursive: true);
    }
  }

  static String _buildComicInfoXml(ComicMetaData data) {
    final buffer = StringBuffer();
    buffer.writeln('<?xml version="1.0" encoding="utf-8"?>');
    buffer.writeln(
      '<ComicInfo xmlns:xsd="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">',
    );

    buffer.writeln('  <Title>${_escapeXml(data.title)}</Title>');
    buffer.writeln('  <Series>${_escapeXml(data.title)}</Series>');

    if (data.author.isNotEmpty) {
      buffer.writeln('  <Writer>${_escapeXml(data.author)}</Writer>');
    }

    if (data.tags.isNotEmpty) {
      var tags = data.tags;
      if (tags.length > 5) {
        tags = tags.sublist(0, 5);
      }
      buffer.writeln('  <Genre>${_escapeXml(tags.join(', '))}</Genre>');
    }

    if (data.chapters != null && data.chapters!.isNotEmpty) {
      final chaptersInfo = data.chapters!
          .map(
            (chapter) =>
                '${_escapeXml(chapter.title)}: ${chapter.start}-${chapter.end}',
          )
          .join('; ');
      buffer.writeln('  <Notes>Chapters: $chaptersInfo</Notes>');
    }

    buffer.writeln('  <Manga>Unknown</Manga>');
    buffer.writeln('  <BlackAndWhite>Unknown</BlackAndWhite>');

    final now = DateTime.now();
    buffer.writeln('  <Year>${now.year}</Year>');

    buffer.writeln('</ComicInfo>');
    return buffer.toString();
  }

  static String _escapeXml(String text) {
    return text
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  static _compress(String src, String dst) async {
    await ZipFile.compressFolderAsync(src, dst, 4);
  }
}
