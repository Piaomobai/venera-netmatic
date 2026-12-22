import 'dart:async' show Completer, Future;
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:venera_netmatic/foundation/nas/nas_library.dart';

import 'base_image_provider.dart';
import 'nas_cover_image.dart' as image_provider;

/// The cover of a comic in a NAS library, read from the NAS itself.
class NasCoverImageProvider
    extends BaseImageProvider<image_provider.NasCoverImageProvider> {
  const NasCoverImageProvider(this.comic, this.service);

  final NasLibraryComic comic;
  final NasLibraryService service;

  /// Recently shown covers, so scrolling back does not fetch them again.
  static final LinkedHashMap<String, Uint8List> _bytes = LinkedHashMap();
  static const int _maxEntries = 128;

  /// Every cover is read over a connection of its own, and many servers limit
  /// how many one device may open.
  static const int _maxConnections = 3;
  static int _connections = 0;
  static final Queue<Completer<void>> _waiting = Queue();

  static Future<T> _limited<T>(Future<T> Function() action) async {
    if (_connections < _maxConnections) {
      _connections++;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    try {
      return await action();
    } finally {
      if (_waiting.isEmpty) {
        _connections--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  @override
  Future<Uint8List> load(chunkEvents, checkStop) async {
    final cached = _bytes.remove(key);
    if (cached != null) {
      return _bytes[key] = cached;
    }
    final data = await _limited(() {
      checkStop();
      return service.readComicFile(comic, comic.cover);
    });
    if (data == null || data.isEmpty) {
      throw "Error: Cover not found.";
    }
    _bytes[key] = data;
    while (_bytes.length > _maxEntries) {
      _bytes.remove(_bytes.keys.first);
    }
    return data;
  }

  @override
  Future<NasCoverImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  String get key =>
      'nas:${service.connection.id}:${comic.directory}:${comic.cover}:'
      '${comic.revision}';
}
