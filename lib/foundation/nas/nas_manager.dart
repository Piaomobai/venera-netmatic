import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/utils/data.dart';
import 'package:venera_netmatic/utils/io.dart';

import 'nas_connection.dart';
import 'nas_remote_client.dart';

class NasSyncProgress {
  const NasSyncProgress({
    required this.scannedFiles,
    required this.totalFiles,
    required this.uploadedFiles,
    required this.skippedFiles,
    required this.currentPath,
    required this.sentBytes,
    required this.currentFileTotalBytes,
    required this.completedBytes,
    required this.totalBytes,
    required this.uploadedBytes,
    required this.bytesPerSecond,
  });

  final int scannedFiles;
  final int totalFiles;
  final int uploadedFiles;
  final int skippedFiles;
  final String currentPath;

  /// Bytes sent for the current file.
  final int sentBytes;
  final int currentFileTotalBytes;

  /// Bytes accounted for in the overall operation, including skipped files.
  final int completedBytes;
  final int totalBytes;

  /// Bytes sent over the network, excluding skipped files.
  final int uploadedBytes;
  final int bytesPerSecond;

  int get transferredBytes => uploadedBytes + sentBytes;

  double get fraction {
    if (totalBytes > 0) {
      return (completedBytes + sentBytes) / totalBytes;
    }
    if (totalFiles > 0) return scannedFiles / totalFiles;
    return 0;
  }

  Duration? get estimatedRemaining {
    if (bytesPerSecond <= 0 || totalBytes <= 0) return null;
    final remaining = totalBytes - completedBytes - sentBytes;
    if (remaining <= 0) return Duration.zero;
    return Duration(seconds: (remaining / bytesPerSecond).ceil());
  }
}

class NasSyncResult {
  const NasSyncResult({
    required this.uploadedFiles,
    required this.skippedFiles,
    required this.totalBytes,
  });

  final int uploadedFiles;
  final int skippedFiles;
  final int totalBytes;
}

/// Merges comics synchronized by this device into the existing NAS index.
///
/// The NAS is shared by multiple devices, so a device's local library is only
/// an update set. A comic missing locally must never be interpreted as a
/// deletion from the NAS.
@visibleForTesting
Map<String, dynamic> mergeNasLibraryIndex(
  Map<String, dynamic>? existingIndex,
  Iterable<LocalComic> updatedComics,
) {
  if (existingIndex != null) {
    final format = existingIndex['format'];
    if (format != null && format != 1) {
      throw FormatException('Unsupported NAS library index format: $format');
    }
    if (existingIndex['comics'] is! List) {
      throw const FormatException('The NAS library index is invalid');
    }
  }

  final comics = existingIndex == null
      ? <dynamic>[]
      : List<dynamic>.from(existingIndex['comics'] as List);
  final indexesByIdentity = <String, int>{};
  for (var index = 0; index < comics.length; index++) {
    final item = comics[index];
    if (item is Map) {
      final identity = _nasComicIdentity(Map<String, dynamic>.from(item));
      if (identity != null) indexesByIdentity[identity] = index;
    }
  }

  for (final comic in updatedComics) {
    final record = <String, dynamic>{
      ...comic.toJson(),
      'directory': comic.directory.replaceAll('\\', '/'),
      'downloadedChapters': comic.downloadedChapters,
      'createdAt': comic.createdAt.toUtc().toIso8601String(),
    };
    final identity = _nasComicIdentity(record);
    final existingIndex = identity == null ? null : indexesByIdentity[identity];
    if (existingIndex == null) {
      if (identity != null) indexesByIdentity[identity] = comics.length;
      comics.add(record);
    } else {
      comics[existingIndex] = record;
    }
  }

  return {
    ...?existingIndex,
    'format': 1,
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'comics': comics,
  };
}

String? _nasComicIdentity(Map<String, dynamic> comic) {
  final id = comic['id']?.toString().trim() ?? '';
  final directory = (comic['directory']?.toString() ?? '')
      .replaceAll('\\', '/')
      .split('/')
      .where((part) => part.isNotEmpty && part != '.')
      .join('/');
  var sourceKey = comic['sourceKey']?.toString().trim() ?? '';

  if (id.isEmpty) return directory.isEmpty ? null : 'directory:$directory';
  if (sourceKey.isEmpty || sourceKey == 'local') {
    return directory.isEmpty ? null : 'directory:$directory';
  }

  if (sourceKey.startsWith('Unknown:')) {
    final sourceDirectory = directory.isEmpty ? '' : directory.split('/').first;
    for (final source in ComicSource.all()) {
      if (source.key.toLowerCase() == sourceDirectory.toLowerCase() ||
          source.name.toLowerCase() == sourceDirectory.toLowerCase()) {
        sourceKey = source.key;
        break;
      }
    }
    if (sourceKey.startsWith('Unknown:')) {
      if (sourceDirectory.isEmpty ||
          sourceDirectory.toLowerCase().startsWith('source ')) {
        return directory.isEmpty
            ? 'source:$sourceKey|id:$id'
            : 'directory:$directory';
      }
      sourceKey = sourceDirectory.toLowerCase();
    }
  }

  return 'source:${sourceKey.toLowerCase()}|id:$id';
}

class NasManager with ChangeNotifier {
  NasManager._();

  static final NasManager instance = NasManager._();

  static const _syncMarkersSetting = 'nasSyncedComics';
  static const _manifestBatchSize = 25;
  static const _manifestFlushInterval = Duration(seconds: 30);

  bool _isSyncing = false;
  Future<void> _syncQueue = Future<void>.value();
  NasSyncProgress? _progress;
  Object? _lastError;

  bool get isSyncing => _isSyncing;
  NasSyncProgress? get progress => _progress;
  Object? get lastError => _lastError;

  Future<T> _withSyncLock<T>(
    Future<T> Function() action, {
    void Function()? checkCancelled,
  }) async {
    checkCancelled?.call();
    final previous = _syncQueue;
    final gate = Completer<void>();
    _syncQueue = gate.future;
    try {
      await previous;
      checkCancelled?.call();
      return await action();
    } finally {
      gate.complete();
    }
  }

  String _comicMarkerKey(LocalComic comic) =>
      '${comic.comicType.value}|${comic.id}';

  String _comicFingerprint(LocalComic comic) => jsonEncode({
    'id': comic.id,
    'type': comic.comicType.value,
    'title': comic.title,
    'subtitle': comic.subtitle,
    'directory': comic.directory.replaceAll('\\', '/'),
    'cover': comic.cover,
    'chapters': comic.chapters?.toJson(),
    'downloadedChapters': (comic.downloadedChapters.toSet().toList()..sort()),
  });

  Map<String, dynamic> _readSyncMarkers() {
    final raw = appdata.settings[_syncMarkersSetting];
    if (raw is! Map) return <String, dynamic>{};
    return <String, dynamic>{
      for (final entry in raw.entries) entry.key.toString(): entry.value,
    };
  }

  /// Whether this comic was completely synchronized to this NAS and its
  /// inexpensive local metadata fingerprint is still unchanged.
  bool isComicSynced(String connectionId, LocalComic comic) {
    final connectionMarkers = _readSyncMarkers()[connectionId];
    if (connectionMarkers is! Map) return false;
    final marker = connectionMarkers[_comicMarkerKey(comic)];
    return marker is Map && marker['fingerprint'] == _comicFingerprint(comic);
  }

  /// Returns the NAS connections that have a current sync marker for [comic].
  /// The local library uses this to render a cloud badge without contacting
  /// any NAS while the list is being displayed.
  List<NasConnection> syncedConnections(LocalComic comic) => connections
      .where((connection) => isComicSynced(connection.id, comic))
      .toList(growable: false);

  Future<void> markComicsSynced(
    String connectionId,
    Iterable<LocalComic> comics,
  ) async {
    final items = comics.toList(growable: false);
    if (items.isEmpty) return;
    final markers = _readSyncMarkers();
    final rawConnection = markers[connectionId];
    final connectionMarkers = <String, dynamic>{
      if (rawConnection is Map)
        for (final entry in rawConnection.entries)
          entry.key.toString(): entry.value,
    };
    final timestamp = DateTime.now().toUtc().toIso8601String();
    for (final comic in items) {
      connectionMarkers[_comicMarkerKey(comic)] = {
        'fingerprint': _comicFingerprint(comic),
        'syncedAt': timestamp,
      };
    }
    markers[connectionId] = connectionMarkers;
    appdata.settings[_syncMarkersSetting] = markers;
    await appdata.saveData(false);
    notifyListeners();
  }

  Future<void> markComicSynced(String connectionId, LocalComic comic) =>
      markComicsSynced(connectionId, [comic]);

  List<NasConnection> get connections {
    final raw = appdata.settings['nasConnections'];
    if (raw is! List) return const [];
    final result = <NasConnection>[];
    for (final item in raw) {
      try {
        if (item is Map) {
          result.add(NasConnection.fromJson(Map<String, dynamic>.from(item)));
        }
      } catch (_) {
        // One damaged entry must not hide every valid NAS connection.
      }
    }
    return result;
  }

  NasConnection? find(String? id) {
    if (id == null) return null;
    for (final connection in connections) {
      if (connection.id == id) return connection;
    }
    return null;
  }

  String? get defaultConnectionId =>
      appdata.settings['defaultNasConnectionId'] as String?;

  Future<void> saveConnection(NasConnection connection) async {
    final updated = connections;
    final index = updated.indexWhere((item) => item.id == connection.id);
    if (index < 0) {
      updated.add(connection);
    } else {
      updated[index] = connection;
    }
    appdata.settings['nasConnections'] = updated
        .map((item) => item.toJson())
        .toList();
    if (defaultConnectionId == null) {
      appdata.settings['defaultNasConnectionId'] = connection.id;
    }
    await appdata.saveData(false);
    notifyListeners();
  }

  Future<void> deleteConnection(String id) async {
    final updated = connections.where((item) => item.id != id).toList();
    appdata.settings['nasConnections'] = updated
        .map((item) => item.toJson())
        .toList();
    if (defaultConnectionId == id) {
      appdata.settings['defaultNasConnectionId'] = updated.isEmpty
          ? null
          : updated.first.id;
    }
    await appdata.saveData(false);
    notifyListeners();
  }

  Future<void> setDefaultConnection(String? id) async {
    appdata.settings['defaultNasConnectionId'] = id;
    await appdata.saveData(false);
    notifyListeners();
  }

  Future<void> testConnection(NasConnection connection) async {
    final error = connection.validationError();
    if (error != null) throw FormatException(error);
    final client = createNasRemoteClient(connection);
    try {
      await client.connect();
      await client.ensureDirectory(connection.remotePath);
    } finally {
      try {
        await client.close();
      } catch (_) {}
    }
  }

  Future<NasSyncResult> syncAll(
    String connectionId, {
    void Function()? checkCancelled,
  }) => _withSyncLock(
    () => _syncAllLocked(connectionId, checkCancelled: checkCancelled),
    checkCancelled: checkCancelled,
  );

  Future<NasSyncResult> _syncAllLocked(
    String connectionId, {
    void Function()? checkCancelled,
  }) async {
    checkCancelled?.call();
    final connection = find(connectionId);
    if (connection == null) throw StateError('NAS connection not found');
    _isSyncing = true;
    _lastError = null;
    _progress = const NasSyncProgress(
      scannedFiles: 0,
      totalFiles: 0,
      uploadedFiles: 0,
      skippedFiles: 0,
      currentPath: '',
      sentBytes: 0,
      currentFileTotalBytes: 0,
      completedBytes: 0,
      totalBytes: 0,
      uploadedBytes: 0,
      bytesPerSecond: 0,
    );
    notifyListeners();

    final client = createNasRemoteClient(connection);
    try {
      await client.connect();
      checkCancelled?.call();
      final files = await _libraryFiles(checkCancelled: checkCancelled);
      final comics = LocalManager().getComics(LocalSortType.timeDesc);
      final comicsWithFiles = <String, LocalComic>{};
      final stats = <File, FileStat>{};
      var overallBytes = 0;
      for (final file in files) {
        checkCancelled?.call();
        final stat = await file.stat();
        stats[file] = stat;
        overallBytes += stat.size;
      }
      final manifest = await _readRemoteManifest(client, connection);
      final dirtyManifest = <String, _NasManifestEntry>{};
      var lastManifestFlush = DateTime.now();
      var uploaded = 0;
      var skipped = 0;
      var uploadedBytes = 0;
      var completedBytes = 0;
      var scanned = 0;
      final startedAt = DateTime.now();
      _setProgress(
        scanned: 0,
        totalFiles: files.length,
        uploaded: 0,
        skipped: 0,
        path: '',
        sent: 0,
        currentTotal: 0,
        completedBytes: 0,
        totalBytes: overallBytes,
        uploadedBytes: 0,
        startedAt: startedAt,
      );
      try {
        for (final file in files) {
          checkCancelled?.call();
          scanned++;
          final relative = _relativeLocalPath(file.path);
          final stat = stats[file]!;
          final owner = _findOwningComic(file, comics);
          if (owner != null) {
            comicsWithFiles[_comicMarkerKey(owner)] = owner;
          }
          final remote = joinRemotePath([
            connection.remotePath,
            'library',
            relative,
          ]);
          final digest = await computeNasFileSha256(
            file,
            checkCancelled: checkCancelled,
          );
          checkCancelled?.call();
          final remoteSize = await client.fileSize(remote);
          checkCancelled?.call();
          if (manifest[relative]?.matches(digest, stat.size) == true &&
              remoteSize == stat.size) {
            skipped++;
            completedBytes += stat.size;
            _setProgress(
              scanned: scanned,
              totalFiles: files.length,
              uploaded: uploaded,
              skipped: skipped,
              path: relative,
              sent: 0,
              currentTotal: stat.size,
              completedBytes: completedBytes,
              totalBytes: overallBytes,
              uploadedBytes: uploadedBytes,
              startedAt: startedAt,
            );
            continue;
          }
          _setProgress(
            scanned: scanned,
            totalFiles: files.length,
            uploaded: uploaded,
            skipped: skipped,
            path: relative,
            sent: 0,
            currentTotal: stat.size,
            completedBytes: completedBytes,
            totalBytes: overallBytes,
            uploadedBytes: uploadedBytes,
            startedAt: startedAt,
          );
          await client.uploadFile(
            file,
            remote,
            preservePrevious: remoteSize != null,
            onProgress: (sent, total) {
              _setProgress(
                scanned: scanned,
                totalFiles: files.length,
                uploaded: uploaded,
                skipped: skipped,
                path: relative,
                sent: sent,
                currentTotal: total,
                completedBytes: completedBytes,
                totalBytes: overallBytes,
                uploadedBytes: uploadedBytes,
                startedAt: startedAt,
              );
            },
          );
          uploaded++;
          uploadedBytes += stat.size;
          completedBytes += stat.size;
          final entry = _NasManifestEntry(sha256: digest, size: stat.size);
          manifest[relative] = entry;
          dirtyManifest[relative] = entry;
          if (dirtyManifest.length >= _manifestBatchSize ||
              DateTime.now().difference(lastManifestFlush) >=
                  _manifestFlushInterval) {
            await _mergeAndWriteRemoteManifest(
              client,
              connection,
              dirtyManifest,
            );
            lastManifestFlush = DateTime.now();
          }
          checkCancelled?.call();
          _setProgress(
            scanned: scanned,
            totalFiles: files.length,
            uploaded: uploaded,
            skipped: skipped,
            path: relative,
            sent: 0,
            currentTotal: stat.size,
            completedBytes: completedBytes,
            totalBytes: overallBytes,
            uploadedBytes: uploadedBytes,
            startedAt: startedAt,
          );
        }
      } finally {
        if (dirtyManifest.isNotEmpty) {
          try {
            await _mergeAndWriteRemoteManifest(
              client,
              connection,
              dirtyManifest,
            );
          } catch (_) {}
        }
      }

      _setProgress(
        scanned: files.length,
        totalFiles: files.length,
        uploaded: uploaded,
        skipped: skipped,
        path: '_venera',
        sent: 0,
        currentTotal: 0,
        completedBytes: completedBytes,
        totalBytes: overallBytes,
        uploadedBytes: uploadedBytes,
        startedAt: startedAt,
      );
      checkCancelled?.call();
      await _uploadMetadata(
        client,
        connection,
        syncedComics: comicsWithFiles.values,
      );
      checkCancelled?.call();
      await markComicsSynced(connection.id, comicsWithFiles.values);
      return NasSyncResult(
        uploadedFiles: uploaded,
        skippedFiles: skipped,
        totalBytes: uploadedBytes,
      );
    } catch (e) {
      _lastError = e;
      rethrow;
    } finally {
      try {
        await client.close();
      } catch (_) {}
      _isSyncing = false;
      notifyListeners();
    }
  }

  Future<void> uploadComicDirectory(
    String connectionId,
    LocalComic comic, {
    NasProgress? onProgress,
    void Function()? checkCancelled,
  }) => _withSyncLock(
    () => _uploadComicDirectoryLocked(
      connectionId,
      comic,
      onProgress: onProgress,
      checkCancelled: checkCancelled,
    ),
    checkCancelled: checkCancelled,
  );

  String _safeRemoteComicDirectory(LocalComic comic) {
    final candidate = LocalManager().relativeDirectoryOf(comic.baseDir);
    try {
      final normalized = normalizeRemotePath(candidate);
      if (normalized.isNotEmpty) return normalized;
    } catch (_) {}
    return sanitizeFileName(comic.title);
  }

  Future<void> _uploadComicDirectoryLocked(
    String connectionId,
    LocalComic comic, {
    NasProgress? onProgress,
    void Function()? checkCancelled,
  }) async {
    checkCancelled?.call();
    final connection = find(connectionId);
    if (connection == null) throw StateError('NAS connection not found');
    final base = Directory(comic.baseDir);
    if (!await base.exists()) {
      throw StateError('Downloaded comic directory is missing');
    }
    final remoteComicDir = _safeRemoteComicDirectory(comic);
    final remoteComic = LocalComic(
      id: comic.id,
      title: comic.title,
      subtitle: comic.subtitle,
      tags: comic.tags,
      directory: remoteComicDir,
      chapters: comic.chapters,
      cover: comic.cover,
      comicType: comic.comicType,
      originalSourceKey: comic.originalSourceKey,
      downloadedChapters: comic.downloadedChapters,
      createdAt: comic.createdAt,
    );
    final client = createNasRemoteClient(connection);
    _isSyncing = true;
    _lastError = null;
    _progress = const NasSyncProgress(
      scannedFiles: 0,
      totalFiles: 0,
      uploadedFiles: 0,
      skippedFiles: 0,
      currentPath: '',
      sentBytes: 0,
      currentFileTotalBytes: 0,
      completedBytes: 0,
      totalBytes: 0,
      uploadedBytes: 0,
      bytesPerSecond: 0,
    );
    notifyListeners();
    try {
      await client.connect();
      checkCancelled?.call();
      final manifest = await _readRemoteManifest(client, connection);
      final dirtyManifest = <String, _NasManifestEntry>{};
      var lastManifestFlush = DateTime.now();
      final files = <File>[];
      await for (final entity in base.list(
        recursive: true,
        followLinks: false,
      )) {
        checkCancelled?.call();
        if (entity is File && !_isNasTransferArtifact(entity.path)) {
          files.add(entity);
        }
      }
      if (files.isEmpty) {
        throw StateError('Downloaded comic directory contains no files');
      }
      final stats = <File, FileStat>{};
      var overallBytes = 0;
      for (final file in files) {
        checkCancelled?.call();
        final stat = await file.stat();
        stats[file] = stat;
        overallBytes += stat.size;
      }
      var completedBytes = 0;
      var uploadedBytes = 0;
      var uploaded = 0;
      var skipped = 0;
      final startedAt = DateTime.now();
      try {
        for (var index = 0; index < files.length; index++) {
          checkCancelled?.call();
          final entity = files[index];
          final stat = stats[entity]!;
          final relative = entity.path
              .substring(base.path.length)
              .replaceFirst(RegExp(r'^[\\/]'), '')
              .replaceAll('\\', '/');
          final remote = joinRemotePath([
            connection.remotePath,
            'library',
            remoteComicDir,
            relative,
          ]);
          final manifestKey = joinRemotePath([remoteComicDir, relative]);
          final digest = await computeNasFileSha256(
            entity,
            checkCancelled: checkCancelled,
          );
          checkCancelled?.call();
          final remoteSize = await client.fileSize(remote);
          checkCancelled?.call();
          if (manifest[manifestKey]?.matches(digest, stat.size) == true &&
              remoteSize == stat.size) {
            skipped++;
            completedBytes += stat.size;
            _setProgress(
              scanned: index + 1,
              totalFiles: files.length,
              uploaded: uploaded,
              skipped: skipped,
              path: relative,
              sent: 0,
              currentTotal: stat.size,
              completedBytes: completedBytes,
              totalBytes: overallBytes,
              uploadedBytes: uploadedBytes,
              startedAt: startedAt,
            );
            continue;
          }
          _setProgress(
            scanned: index + 1,
            totalFiles: files.length,
            uploaded: uploaded,
            skipped: skipped,
            path: relative,
            sent: 0,
            currentTotal: stat.size,
            completedBytes: completedBytes,
            totalBytes: overallBytes,
            uploadedBytes: uploadedBytes,
            startedAt: startedAt,
          );
          await client.uploadFile(
            entity,
            remote,
            preservePrevious: remoteSize != null,
            onProgress: (sent, total) {
              onProgress?.call(sent, total);
              _setProgress(
                scanned: index + 1,
                totalFiles: files.length,
                uploaded: uploaded,
                skipped: skipped,
                path: relative,
                sent: sent,
                currentTotal: total,
                completedBytes: completedBytes,
                totalBytes: overallBytes,
                uploadedBytes: uploadedBytes,
                startedAt: startedAt,
              );
            },
          );
          uploaded++;
          completedBytes += stat.size;
          uploadedBytes += stat.size;
          final entry = _NasManifestEntry(
            sha256: digest,
            size: stat.size,
          );
          manifest[manifestKey] = entry;
          dirtyManifest[manifestKey] = entry;
          if (dirtyManifest.length >= _manifestBatchSize ||
              DateTime.now().difference(lastManifestFlush) >=
                  _manifestFlushInterval) {
            await _mergeAndWriteRemoteManifest(
              client,
              connection,
              dirtyManifest,
            );
            lastManifestFlush = DateTime.now();
          }
          checkCancelled?.call();
          _setProgress(
            scanned: index + 1,
            totalFiles: files.length,
            uploaded: uploaded,
            skipped: skipped,
            path: relative,
            sent: 0,
            currentTotal: stat.size,
            completedBytes: completedBytes,
            totalBytes: overallBytes,
            uploadedBytes: uploadedBytes,
            startedAt: startedAt,
          );
        }
      } finally {
        if (dirtyManifest.isNotEmpty) {
          try {
            await _mergeAndWriteRemoteManifest(
              client,
              connection,
              dirtyManifest,
            );
          } catch (_) {}
        }
      }
      _setProgress(
        scanned: files.length,
        totalFiles: files.length,
        uploaded: uploaded,
        skipped: skipped,
        path: '_venera',
        sent: 0,
        currentTotal: 0,
        completedBytes: completedBytes,
        totalBytes: overallBytes,
        uploadedBytes: uploadedBytes,
        startedAt: startedAt,
      );
      checkCancelled?.call();
      await _uploadMetadata(client, connection, syncedComics: [remoteComic]);
      checkCancelled?.call();
      await markComicSynced(connection.id, comic);
    } catch (e) {
      _lastError = e;
      rethrow;
    } finally {
      try {
        await client.close();
      } catch (_) {}
      _isSyncing = false;
      notifyListeners();
    }
  }

  Future<List<File>> _libraryFiles({void Function()? checkCancelled}) async {
    final root = Directory(LocalManager().path);
    if (!await root.exists()) return const [];
    final result = <File>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      checkCancelled?.call();
      if (entity is File && !_isNasTransferArtifact(entity.path)) {
        result.add(entity);
      }
    }
    result.sort((a, b) => a.path.compareTo(b.path));
    return result;
  }

  bool _isNasTransferArtifact(String path) => path
      .replaceAll('\\', '/')
      .split('/')
      .any(
        (part) =>
            part.contains('.venera-download-') ||
            part.contains('.venera-backup-'),
      );

  String _relativeLocalPath(String absolutePath) {
    return absolutePath
        .substring(LocalManager().path.length)
        .replaceFirst(RegExp(r'^[\\/]'), '')
        .replaceAll('\\', '/');
  }

  LocalComic? _findOwningComic(File file, List<LocalComic> comics) {
    final path = file.absolute.path.replaceAll('\\', '/').toLowerCase();
    LocalComic? owner;
    var longest = 0;
    for (final comic in comics) {
      final base = comic.baseDir.replaceAll('\\', '/').toLowerCase();
      final prefix = base.endsWith('/') ? base : '$base/';
      if (path.startsWith(prefix) && prefix.length > longest) {
        owner = comic;
        longest = prefix.length;
      }
    }
    return owner;
  }

  Future<void> _uploadMetadata(
    NasRemoteClient client,
    NasConnection connection, {
    required Iterable<LocalComic> syncedComics,
  }) async {
    final updates = syncedComics.toList(growable: false);
    final metadataRoot = joinRemotePath([connection.remotePath, '_venera']);
    if (updates.isNotEmpty) {
      final existingIndex = await _readRemoteLibraryIndex(
        client,
        connection,
        metadataRoot,
      );
      final index = mergeNasLibraryIndex(existingIndex, updates);
      await client.uploadBytes(
        Uint8List.fromList(
          utf8.encode(const JsonEncoder.withIndent('  ').convert(index)),
        ),
        joinRemotePath([metadataRoot, 'library-index.json']),
      );
    }

    await appdata.saveData(false);
    final backup = await exportAppData(true, false);
    try {
      await client.uploadFile(
        backup,
        joinRemotePath([metadataRoot, 'app-data.venera']),
      );
    } finally {
      if (await backup.exists()) await backup.delete();
    }
  }

  Future<Map<String, dynamic>?> _readRemoteLibraryIndex(
    NasRemoteClient client,
    NasConnection connection,
    String metadataRoot,
  ) async {
    final indexPath = joinRemotePath([metadataRoot, 'library-index.json']);
    final bytes = await client.readBytes(indexPath);
    if (bytes != null) {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) {
        throw const FormatException('The NAS library index is invalid');
      }
      final index = Map<String, dynamic>.from(decoded);
      if (index['comics'] is! List) {
        throw const FormatException('The NAS library index is invalid');
      }
      return index;
    }

    // The remote client APIs return null both for a missing file and for some
    // read failures. Check the directory before treating null as a new NAS.
    // If the index is present but unreadable, abort rather than replace it.
    await client.ensureDirectory(metadataRoot);
    final entries = await client.listDirectory(metadataRoot);
    final indexExists = entries.any((entry) {
      final name = entry.name.replaceAll('\\', '/').split('/').last;
      return !entry.isDirectory && name == 'library-index.json';
    });
    if (indexExists) {
      throw StateError(
        'The existing NAS library index could not be read; refusing to overwrite it',
      );
    }
    return null;
  }

  void _setProgress({
    required int scanned,
    required int totalFiles,
    required int uploaded,
    required int skipped,
    required String path,
    required int sent,
    required int currentTotal,
    required int completedBytes,
    required int totalBytes,
    required int uploadedBytes,
    required DateTime startedAt,
  }) {
    final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
    final speed = elapsedMs <= 0
        ? 0
        : ((uploadedBytes + sent) * 1000 / elapsedMs).round();
    _progress = NasSyncProgress(
      scannedFiles: scanned,
      totalFiles: totalFiles,
      uploadedFiles: uploaded,
      skippedFiles: skipped,
      currentPath: path,
      sentBytes: sent,
      currentFileTotalBytes: currentTotal,
      completedBytes: completedBytes,
      totalBytes: totalBytes,
      uploadedBytes: uploadedBytes,
      bytesPerSecond: speed,
    );
    notifyListeners();
  }

  String _manifestPath(NasConnection connection) =>
      joinRemotePath([connection.remotePath, '_venera', 'sync-manifest.json']);

  Future<Map<String, _NasManifestEntry>> _readRemoteManifest(
    NasRemoteClient client,
    NasConnection connection,
  ) async {
    final path = _manifestPath(connection);
    final bytes = await client.readBytes(path);
    if (bytes == null) {
      if (await client.fileSize(path) != null) {
        throw StateError('Could not read the NAS sync manifest');
      }
      return {};
    }
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map || decoded['format'] != 1) {
      throw const FormatException('Unsupported NAS sync manifest');
    }
    final rawFiles = decoded['files'];
    if (rawFiles is! Map) {
      throw const FormatException('Invalid NAS sync manifest');
    }
    final result = <String, _NasManifestEntry>{};
    for (final entry in rawFiles.entries) {
      if (entry.key is! String || entry.value is! Map) continue;
      final value = Map<String, dynamic>.from(entry.value as Map);
      final hash = value['sha256'];
      final size = value['size'];
      if (hash is String && size is num) {
        result[entry.key as String] = _NasManifestEntry(
          sha256: hash,
          size: size.toInt(),
        );
      }
    }
    return result;
  }

  Future<void> _mergeAndWriteRemoteManifest(
    NasRemoteClient client,
    NasConnection connection,
    Map<String, _NasManifestEntry> dirty,
  ) async {
    if (dirty.isEmpty) return;
    final latest = await _readRemoteManifest(client, connection);
    latest.addAll(dirty);
    await _writeRemoteManifest(client, connection, latest);
    dirty.clear();
  }

  Future<void> _writeRemoteManifest(
    NasRemoteClient client,
    NasConnection connection,
    Map<String, _NasManifestEntry> manifest,
  ) async {
    final data = <String, dynamic>{
      'format': 1,
      'hash': 'sha256',
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'files': manifest.map((path, entry) => MapEntry(path, entry.toJson())),
    };
    await client.uploadBytes(
      Uint8List.fromList(utf8.encode(jsonEncode(data))),
      _manifestPath(connection),
    );
  }
}

@visibleForTesting
Future<String> computeNasFileSha256(
  File file, {
  void Function()? checkCancelled,
}) async {
  checkCancelled?.call();
  final chunks = file.openRead().map((chunk) {
    checkCancelled?.call();
    return chunk;
  });
  return (await sha256.bind(chunks).first).toString();
}

class _NasManifestEntry {
  const _NasManifestEntry({required this.sha256, required this.size});

  final String sha256;
  final int size;

  bool matches(String otherHash, int otherSize) =>
      size == otherSize && sha256 == otherHash;

  Map<String, dynamic> toJson() => {'sha256': sha256, 'size': size};
}
