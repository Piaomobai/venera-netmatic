import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/utils/data.dart';
import 'package:venera_netmatic/utils/io.dart';

import 'nas_connection.dart';
import 'nas_identity.dart';
import 'nas_manifest.dart';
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

/// A full sync skipped some comics. Everything else was synchronized.
class NasPartialSyncError extends StateError {
  NasPartialSyncError(this.skipped, this.result)
    : super(
        '${skipped.length} comics could not be synchronized, the others were. '
        '${_skippedSummary(skipped)}',
      );

  /// Comic title to the reason it was skipped.
  final Map<String, String> skipped;
  final NasSyncResult result;

  String get summary => _skippedSummary(skipped);
}

String _skippedSummary(Map<String, String> skipped) {
  const shown = 5;
  final lines = skipped.entries
      .take(shown)
      .map((entry) => '${entry.key}: ${entry.value}')
      .join('; ');
  final more = skipped.length - shown;
  return more > 0 ? '$lines; +$more' : lines;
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
Map<String, dynamic> mergeNasLibraryIndex(
  Map<String, dynamic>? existingIndex,
  Iterable<LocalComic> updatedComics, {
  Map<String, String> localUuids = const {},
  String? revision,
  void Function(LocalComic comic, String reason)? onRejected,
}) {
  // A full sync skips a conflicting comic; a single upload reports it.
  void reject(LocalComic comic, String reason) {
    if (onRejected == null) throw StateError(reason);
    onRejected(comic, reason);
  }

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
  final byDirectory = <String, int>{};
  for (var index = 0; index < comics.length; index++) {
    final item = comics[index];
    if (item is Map) {
      final identity = _nasComicIdentity(Map<String, dynamic>.from(item));
      if (identity != null) {
        if (indexesByIdentity.containsKey(identity)) {
          throw StateError('Ambiguous NAS identity: $identity');
        }
        indexesByIdentity[identity] = index;
      }
      if (item['directory'] is String) {
        final dir = normalizeRemotePath(
          item['directory'] as String,
        ).toLowerCase();
        if (byDirectory.containsKey(dir)) {
          throw StateError('Ambiguous NAS directory: $dir');
        }
        byDirectory[dir] = index;
      }
    }
  }

  for (final comic in updatedComics) {
    final record = <String, dynamic>{
      ...comic.toJson(),
      if (revision != null) 'revision': revision,
      if (comic.comicType == ComicType.local && localUuids[comic.id] != null)
        'bookUuid': localUuids[comic.id],
      'directory': comic.directory.replaceAll('\\', '/'),
      'downloadedChapters': comic.downloadedChapters,
      'createdAt': comic.createdAt.toUtc().toIso8601String(),
    };
    final identity = _nasComicIdentity(record);
    final existingIndex = identity == null ? null : indexesByIdentity[identity];
    final directory = normalizeRemotePath(comic.directory);
    final key = directory.toLowerCase();
    if (directory.isEmpty ||
        byDirectory[key] != null && byDirectory[key] != existingIndex) {
      reject(
        comic,
        'Another NAS comic owns directory "$directory". Rename the local folder before retrying.',
      );
      continue;
    }
    if (existingIndex == null) {
      if (identity != null) indexesByIdentity[identity] = comics.length;
      byDirectory[key] = comics.length;
      comics.add(record);
    } else {
      final old = Map<String, dynamic>.from(comics[existingIndex] as Map);
      if (normalizeRemotePath(old['directory'] as String) != directory) {
        reject(
          comic,
          'Conflicting NAS directories for ${comic.title}. Refresh the library and retry.',
        );
        continue;
      }
      if (comic.comicType == ComicType.local) record['id'] = old['id'];
      final previous = old['downloadedChapters'];
      record['downloadedChapters'] = <String>{
        if (previous is List) ...previous.map((e) => e.toString()),
        ...comic.downloadedChapters,
      }.toList();
      final oldChapters = old['chapters'];
      if (oldChapters is Map) {
        record['chapters'] = mergeNasChapters(
          ComicChapters.fromJson(oldChapters),
          comic.chapters,
        )?.toJson();
      }
      comics[existingIndex] = {...old, ...record};
    }
  }

  return {
    ...?existingIndex,
    'format': 1,
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'comics': comics,
  };
}

/// Preserve both catalogs and grouped layouts. A chapter moved to a new group
/// must appear once, under the incoming group.
ComicChapters? mergeNasChapters(ComicChapters? old, ComicChapters? incoming) {
  if (old == null || old.length == 0) return incoming;
  if (incoming == null || incoming.length == 0) return old;
  if (!old.isGrouped || !incoming.isGrouped) {
    return ComicChapters({...old.allChapters, ...incoming.allChapters});
  }
  final groups = <String, Map<String, String>>{};
  final newIds = incoming.ids.toSet();
  for (final name in old.groups) {
    final retained = Map<String, String>.from(old.getGroup(name))
      ..removeWhere(
        (id, _) =>
            newIds.contains(id) &&
            (!incoming.groups.contains(name) ||
                !incoming.getGroup(name).containsKey(id)),
      );
    if (retained.isNotEmpty) groups[name] = retained;
  }
  for (final name in incoming.groups) {
    (groups[name] ??= {}).addAll(incoming.getGroup(name));
  }
  return ComicChapters.grouped(groups);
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
    if (comic['bookUuid'] is String) return 'uuid:${comic['bookUuid']}';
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
  NasManager._()
    : _clientFactory = createNasRemoteClient,
      _backup = exportAppData;

  @visibleForTesting
  NasManager.testing(this._clientFactory, this._backup);

  final NasRemoteClient Function(NasConnection) _clientFactory;
  final Future<File> Function(bool, bool) _backup;

  static final NasManager instance = NasManager._();

  static const _syncMarkersSetting = 'nasSyncedComics';

  bool _isSyncing = false;
  Future<void> _syncQueue = Future<void>.value();
  NasSyncProgress? _progress;
  Object? _lastError;

  bool get isSyncing => _isSyncing;
  NasSyncProgress? get progress => _progress;
  Object? get lastError => _lastError;

  Future<T> withSyncLock<T>(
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
  bool isComicSynced(
    String connectionId,
    LocalComic comic, {
    String? revision,
  }) {
    final target = find(connectionId);
    final connectionMarkers = _readSyncMarkers()[connectionId];
    if (connectionMarkers is! Map) return false;
    final marker = connectionMarkers[_comicMarkerKey(comic)];
    return marker is Map &&
        marker['target'] == (target == null ? null : nasTarget(target)) &&
        (revision == null || revision == marker['revision']) &&
        marker['fingerprint'] == _comicFingerprint(comic);
  }

  DateTime? lastSyncedAt(String connectionId, LocalComic comic) {
    if (!isComicSynced(connectionId, comic)) return null;
    final markers = _readSyncMarkers()[connectionId] as Map;
    final timestamp = markers[_comicMarkerKey(comic)]['syncedAt'];
    return timestamp is String ? DateTime.tryParse(timestamp)?.toLocal() : null;
  }

  /// Returns the NAS connections that have a current sync marker for [comic].
  /// The local library uses this to render a cloud badge without contacting
  /// any NAS while the list is being displayed.
  List<NasConnection> syncedConnections(LocalComic comic) => connections
      .where((connection) => isComicSynced(connection.id, comic))
      .toList(growable: false);

  /// Do not retain a previous success if a refresh fails partway through.
  Future<void> invalidateMarkers(
    NasConnection connection,
    Iterable<LocalComic> comics,
  ) async {
    final current = find(connection.id);
    if (current == null || nasTarget(current) != nasTarget(connection)) return;
    final markers = _readSyncMarkers();
    final previous = markers[connection.id];
    if (previous is! Map || previous.isEmpty) return;
    final updated = Map<String, dynamic>.from(previous);
    for (final comic in comics) {
      updated.remove(_comicMarkerKey(comic));
    }
    if (previous.length == updated.length) return;
    markers[connection.id] = updated;
    appdata.settings[_syncMarkersSetting] = markers;
    await appdata.saveData(false);
    notifyListeners();
  }

  Future<void> markComicsSynced(
    String connectionId,
    Iterable<LocalComic> comics, {
    NasConnection? expectedConnection,
    String? revision,
  }) async {
    final current = find(connectionId);
    final target = current == null ? null : nasTarget(current);
    if (expectedConnection != null && target != nasTarget(expectedConnection)) {
      return;
    }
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
        'target': target,
        'revision': revision,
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
      if (nasTarget(updated[index]) != nasTarget(connection)) {
        appdata.settings[_syncMarkersSetting] = _readSyncMarkers()
          ..remove(connection.id);
      }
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
    appdata.settings[_syncMarkersSetting] = _readSyncMarkers()..remove(id);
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
    final client = _clientFactory(connection);
    try {
      await client.connect();
      await client.ensureDirectory(connection.remotePath);
    } finally {
      try {
        await client.close();
      } catch (_) {}
    }
  }

  /// Reports the library's write lock, or null when no writer holds it.
  Future<NasLockInfo?> lockStatus(NasConnection connection) async {
    final client = _clientFactory(connection);
    try {
      await client.connect();
      return await readNasLock(
        client,
        joinRemotePath([connection.remotePath, '_venera']),
      );
    } finally {
      try {
        await client.close();
      } catch (_) {}
    }
  }

  /// Removes a lock left by an interrupted writer. Waits for this process's
  /// own NAS writes, so it can never break a lock that this device holds.
  Future<bool> forceUnlock(NasConnection connection) => withSyncLock(() async {
    final client = _clientFactory(connection);
    try {
      await client.connect();
      return await forceRemoveNasLock(
        client,
        joinRemotePath([connection.remotePath, '_venera']),
      );
    } finally {
      try {
        await client.close();
      } catch (_) {}
    }
  });

  Future<NasSyncResult> syncAll(
    String connectionId, {
    void Function()? checkCancelled,
  }) => withSyncLock(
    () => _sync(connectionId, checkCancelled: checkCancelled),
    checkCancelled: checkCancelled,
  );

  Future<void> uploadComicDirectory(
    String connectionId,
    LocalComic comic, {
    NasProgress? onProgress,
    void Function()? checkCancelled,
  }) => withSyncLock(() async {
    await _sync(
      connectionId,
      comic: comic,
      onProgress: onProgress,
      checkCancelled: checkCancelled,
    );
  }, checkCancelled: checkCancelled);

  String _safeRemoteComicDirectory(LocalComic comic) {
    final candidate = LocalManager().relativeDirectoryOf(comic.baseDir);
    if (!FilePath.isAbsolute(candidate)) {
      final normalized = normalizeRemotePath(candidate);
      if (normalized.isNotEmpty) return normalized;
    }
    return sanitizeFileName(comic.title);
  }

  Future<NasSyncResult> _sync(
    String connectionId, {
    LocalComic? comic,
    NasProgress? onProgress,
    void Function()? checkCancelled,
  }) async {
    checkCancelled?.call();
    final connection = find(connectionId);
    if (connection == null) throw StateError('NAS connection not found');
    _isSyncing = true;
    _lastError = null;
    final startedAt = DateTime.now();
    _setProgress(
      scanned: 0,
      totalFiles: 0,
      uploaded: 0,
      skipped: 0,
      path: '',
      sent: 0,
      currentTotal: 0,
      completedBytes: 0,
      totalBytes: 0,
      uploadedBytes: 0,
      startedAt: startedAt,
    );
    final client = _clientFactory(connection);
    try {
      final root = Directory(comic?.baseDir ?? LocalManager().path);
      final comics = comic != null
          ? [comic]
          : LocalManager()
                .getComics(LocalSortType.timeDesc)
                .where((item) => !FilePath.isAbsolute(item.directory))
                .toList();
      await invalidateMarkers(connection, comics);
      final files = await _libraryFiles(root, checkCancelled: checkCancelled);
      final owners = NasOwnership(comics);
      final grouped = <LocalComic, List<File>>{};
      final sizes = <File, int>{};
      var overallBytes = 0;
      for (final file in files) {
        checkCancelled?.call();
        final size = await file.length();
        sizes[file] = size;
        overallBytes += size;
        final owner = comic ?? owners.owner(file);
        if (owner != null) (grouped[owner] ??= []).add(file);
      }
      // A full sync skips broken comics and reports them at the end, so one
      // of them cannot keep the whole library from being synchronized.
      final skippedComics = <LocalComic, String>{};
      void reject(LocalComic item, String reason) {
        if (comic != null) throw StateError(reason);
        skippedComics[item] = reason;
      }

      for (final item in comics) {
        if (!grouped.containsKey(item)) {
          reject(item, 'Missing or empty comic directory: ${item.directory}');
        }
      }
      await client.connect();
      final metadataRoot = joinRemotePath([connection.remotePath, '_venera']);
      final revision = DateTime.now().toUtc().toIso8601String();
      // A manifest checkpoints files, but only the library index publishes
      // the books. Keep their synced markers only after that step succeeds.
      var indexCommitted = false;
      final NasSyncResult result;
      try {
        result = await withNasWriter(client, metadataRoot, (lease) async {
          checkCancelled?.call();
          try {
            await removeNasUploadLeftovers(
              client,
              metadataRoot,
              await client.listDirectory(metadataRoot),
            );
          } catch (_) {
            // Cleaning up must not stop the upload.
          }
          final previous = await _readRemoteLibraryIndex(client, metadataRoot);
          final legacy = <String, Map>{};
          final remoteDirs = <String, String>{};
          final byIdentity = <String, String>{};
          if (previous != null) {
            for (final record
                in (previous['comics'] as List).whereType<Map>()) {
              final dir = normalizeRemotePath(record['directory'] as String);
              if (record['sourceKey'] == 'local' ||
                  record['sourceKey'] == null) {
                if (record['bookUuid'] == null) {
                  legacy[dir] = record;
                  record['bookUuid'] = nasBookUuid(connection, record);
                }
                remoteDirs[record['bookUuid'] as String] = dir;
              } else {
                final key = _nasComicIdentity(
                  Map<String, dynamic>.from(record),
                );
                if (key != null) byIdentity[key] = dir;
              }
            }
          }
          final books = NasLocalBooks();
          final localUuids = <String, String>{};
          final updates = <LocalComic>[];
          final remotePaths = <File, String>{};
          final plannedPages = <String>{};
          final plannedDirectories = <String, LocalComic>{};
          void plan(LocalComic item, List<File> comicFiles) {
            var directory = _safeRemoteComicDirectory(item);
            if (item.comicType == ComicType.local) {
              final old = legacy[directory];
              String? recovered;
              if (old != null &&
                  books.uuidOf(item) == null &&
                  old['id'] == item.id &&
                  old['title'] == item.title &&
                  DateTime.tryParse(
                        old['createdAt'].toString(),
                      )?.millisecondsSinceEpoch ==
                      item.createdAt.millisecondsSinceEpoch) {
                recovered = old['bookUuid'] as String;
              }
              final uuid = books.assign(item, recovered);
              localUuids[item.id] = uuid;
              directory = remoteDirs[uuid] ?? directory;
            } else {
              final identity = _nasComicIdentity({
                ...item.toJson(),
                'directory': directory,
              });
              if (identity != null) {
                directory = byIdentity[identity] ?? directory;
              }
            }
            // An imported folder may keep a chapter name such as `Why?`. The
            // NAS library looks every chapter up under its safe name.
            final chapterDirs = {
              for (final id in item.chapters?.ids ?? const <String>[])
                LocalManager.chapterDirectory(item.baseDir, id).name:
                    LocalManager.getChapterDirectoryName(id),
            };
            String remoteRelative(String relative) {
              final parts = relative.replaceAll('\\', '/').split('/');
              if (parts.length > 1) {
                parts[0] = chapterDirs[parts[0]] ?? parts[0];
              }
              return normalizeRemotePath(parts.join('/'));
            }

            final cover = item.cover.isEmpty ? '' : remoteRelative(item.cover);
            final paths = <String>{};
            final pageDirs = <String>{};
            final targets = <File, String>{};
            for (final file in comicFiles) {
              final relative = remoteRelative(
                FilePath.relativeTo(item.baseDir, file.path),
              );
              if (!paths.add(relative)) {
                throw StateError('Two files are stored as "$relative"');
              }
              targets[file] = joinRemotePath([directory, relative]);
              if (isNasPage(relative)) {
                if (sizes[file]! <= 0) {
                  throw StateError('Empty page: $relative');
                }
                pageDirs.add(
                  relative.contains('/')
                      ? relative.substring(0, relative.lastIndexOf('/'))
                      : '',
                );
              }
            }
            final chapters = item.downloadedChapters.isNotEmpty
                ? item.downloadedChapters
                : item.chapters?.ids
                          .where(
                            (id) => pageDirs.contains(
                              LocalManager.getChapterDirectoryName(id),
                            ),
                          )
                          .toList() ??
                      <String>[];
            if ((cover.isNotEmpty && !paths.contains(cover)) ||
                (item.chapters == null
                    ? !pageDirs.contains('')
                    : chapters.isEmpty ||
                          chapters.any(
                            (id) => !pageDirs.contains(
                              LocalManager.getChapterDirectoryName(id),
                            ),
                          ))) {
              throw StateError(
                'Missing comic pages or cover for ${item.title}',
              );
            }
            for (final pageDir in pageDirs) {
              plannedDirectories[joinRemotePath([directory, pageDir])] = item;
            }
            remotePaths.addAll(targets);
            plannedPages.addAll(
              targets.values.where((path) => isNasPage(path)),
            );
            updates.add(
              LocalComic(
                id: item.id,
                title: item.title,
                subtitle: item.subtitle,
                tags: item.tags,
                directory: directory,
                chapters: item.chapters,
                cover: cover,
                comicType: item.comicType,
                originalSourceKey: item.originalSourceKey,
                downloadedChapters: chapters,
                createdAt: item.createdAt,
              ),
            );
          }

          for (final entry in grouped.entries) {
            try {
              plan(entry.key, entry.value);
            } on StateError catch (error) {
              reject(entry.key, error.message);
            } on FormatException catch (error) {
              reject(entry.key, error.message);
            }
          }
          // Persist new IDs before an upload can be interrupted.
          if (localUuids.isNotEmpty) await books.save();
          final savedManifest = await readNasManifest(client, connection);
          if (savedManifest == null &&
              previous != null &&
              (previous['comics'] as List).whereType<Map>().any(
                (item) => item['revision'] != null,
              )) {
            throw StateError(
              'The NAS manifest is missing. Restore it before updating the library.',
            );
          }
          final manifest = savedManifest ?? <String, NasDigest>{};
          // A later upload must not mark a locally truncated chapter complete.
          // Other chapters can legitimately be stored only on another device.
          for (final path in manifest.keys) {
            final slash = path.lastIndexOf('/');
            if (slash <= 0 || !isNasPage(path) || plannedPages.contains(path)) {
              continue;
            }
            final owner = plannedDirectories[path.substring(0, slash)];
            if (owner != null) {
              reject(owner, 'Missing local page listed by the NAS: $path');
            }
          }
          updates.removeWhere(
            (update) => skippedComics.keys.any(
              (item) =>
                  item.id == update.id && item.comicType == update.comicType,
            ),
          );
          final index = mergeNasLibraryIndex(
            previous,
            updates,
            localUuids: localUuids,
            revision: revision,
            onRejected: comic != null
                ? null
                : (update, reason) => reject(
                    grouped.keys.firstWhere(
                      (item) =>
                          item.id == update.id &&
                          item.comicType == update.comicType,
                    ),
                    reason,
                  ),
          );
          for (final item in skippedComics.keys) {
            for (final file in grouped.remove(item) ?? const <File>[]) {
              overallBytes -= sizes[file]!;
              files.remove(file);
            }
          }
          if (grouped.isEmpty && skippedComics.isNotEmpty) {
            throw NasPartialSyncError(
              {
                for (final entry in skippedComics.entries)
                  entry.key.title: entry.value,
              },
              const NasSyncResult(
                uploadedFiles: 0,
                skippedFiles: 0,
                totalBytes: 0,
              ),
            );
          }
          final browser = _NasFileSizes(client);
          var dirty = false;
          var uploaded = 0, skipped = 0, uploadedBytes = 0, completedBytes = 0;
          var scanned = 0;
          void progress(String path, int sent, int total) {
            _setProgress(
              scanned: scanned,
              totalFiles: files.length,
              uploaded: uploaded,
              skipped: skipped,
              path: path,
              sent: sent,
              currentTotal: total,
              completedBytes: completedBytes,
              totalBytes: overallBytes,
              uploadedBytes: uploadedBytes,
              startedAt: startedAt,
            );
          }

          progress('', 0, 0);
          try {
            for (final file in files) {
              checkCancelled?.call();
              lease.check();
              final key = remotePaths[file] ?? _orphanKey(file);
              if (key == null) continue;
              final remote = joinRemotePath([
                connection.remotePath,
                'library',
                key,
              ]);
              final size = sizes[file]!;
              final digest = (
                size: size,
                hash: await computeNasFileSha256(
                  file,
                  checkCancelled: checkCancelled,
                ),
              );
              checkCancelled?.call();
              final previousSize = await browser.sizeOf(remote);
              checkCancelled?.call();
              if (manifest[key] == digest && previousSize == size) {
                skipped++;
              } else {
                progress(key, 0, size);
                await client.uploadFile(
                  file,
                  remote,
                  // A file of the same size that the manifest does not list
                  // is what an interrupted upload left: keeping a copy of it
                  // each time would fill the NAS.
                  preservePrevious:
                      previousSize != null &&
                      (manifest[key] != null || previousSize != size),
                  onProgress: (sent, total) {
                    onProgress?.call(sent, total);
                    progress(key, sent, total);
                  },
                );
                if (await file.length() != size) {
                  throw StateError('File changed during NAS upload: $key');
                }
                uploaded++;
                uploadedBytes += size;
                dirty = true;
                manifest[key] = digest;
              }
              completedBytes += size;
              scanned++;
              progress(key, 0, size);
            }
          } catch (_) {
            // On cancellation try to checkpoint, but keep the original cause.
            // A writer that lost its lock must not touch the shared manifest.
            // The heartbeat may not have noticed a takeover yet (a device that
            // slept past the takeover time), so ask the NAS first.
            if (dirty && !lease.lost) {
              try {
                await lease.verify();
                await writeNasManifest(
                  client,
                  connection,
                  manifest,
                  beforeCommit: lease.verify,
                );
              } catch (_) {}
            }
            rethrow;
          }
          // Normal completion requires a successful manifest commit. The lock
          // lets us merge once per transfer rather than every 25 images.
          // Confirm the lock is still ours first: a device that slept past the
          // takeover time would otherwise overwrite the new writer's index.
          await lease.verify();
          if (dirty) {
            await writeNasManifest(
              client,
              connection,
              manifest,
              beforeCommit: lease.verify,
            );
          }
          checkCancelled?.call();
          progress('_venera', 0, 0);
          // A takeover during a slow manifest write may precede the heartbeat.
          if (dirty) await lease.verify();
          lease.check();
          if (updates.isNotEmpty) {
            await client.uploadBytes(
              Uint8List.fromList(utf8.encode(jsonEncode(index))),
              joinRemotePath([metadataRoot, 'library-index.json']),
              beforeCommit: lease.verify,
            );
          }
          indexCommitted = true;
          await appdata.saveData(false);
          // A database that was started over, or an empty stand-in, must not
          // replace the backup already on the NAS.
          if (!DataRecovery.instance.holdsSync) {
            final backup = await _backup(true, false);
            try {
              // Packaging can outlast a lease, especially after system sleep.
              await lease.verify();
              await client.uploadFile(
                backup,
                joinRemotePath([metadataRoot, 'app-data.venera']),
                beforeCommit: lease.verify,
              );
            } finally {
              if (await backup.exists()) await backup.delete();
            }
          }
          return NasSyncResult(
            uploadedFiles: uploaded,
            skippedFiles: skipped,
            totalBytes: uploadedBytes,
          );
        });
      } on NasLockLostError catch (error) {
        if (!indexCommitted || error.indexCommitted) rethrow;
        // The index lists these comics, so keep their synced badges, but say
        // that the app data backup may have overlapped another device.
        await markComicsSynced(
          connection.id,
          grouped.keys,
          expectedConnection: connection,
          revision: revision,
        );
        throw NasLockLostError(nasLockPath(metadataRoot), indexCommitted: true);
      }
      checkCancelled?.call();
      await markComicsSynced(
        connection.id,
        grouped.keys,
        expectedConnection: connection,
        revision: revision,
      );
      if (skippedComics.isNotEmpty) {
        throw NasPartialSyncError({
          for (final entry in skippedComics.entries)
            entry.key.title: entry.value,
        }, result);
      }
      return result;
    } catch (error) {
      _lastError = error;
      rethrow;
    } finally {
      try {
        await client.close();
      } catch (_) {}
      _isSyncing = false;
      notifyListeners();
    }
  }

  Future<List<File>> _libraryFiles(
    Directory root, {
    void Function()? checkCancelled,
  }) async {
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

  /// The NAS path of a file that belongs to no comic, or null when its name
  /// cannot be stored there.
  String? _orphanKey(File file) {
    try {
      return normalizeRemotePath(_relativeLocalPath(file.path));
    } on FormatException {
      return null;
    }
  }

  String _relativeLocalPath(String absolutePath) {
    return absolutePath
        .substring(LocalManager().path.length)
        .replaceFirst(RegExp(r'^[\\/]'), '')
        .replaceAll('\\', '/');
  }

  Future<Map<String, dynamic>?> _readRemoteLibraryIndex(
    NasRemoteClient client,
    String metadataRoot,
  ) async {
    final indexPath = joinRemotePath([metadataRoot, 'library-index.json']);
    final bytes = await readNasMetadata(client, indexPath);
    if (bytes == null) return null;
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

/// Parent lookups scale with path depth, not the size of the library.
class NasOwnership {
  NasOwnership(Iterable<LocalComic> comics) {
    for (final item in comics) {
      _byPath[_normalized(Directory(item.baseDir))] = item;
    }
  }
  final _byPath = <String, LocalComic>{};
  String _normalized(FileSystemEntity entity) {
    final path = entity.absolute.path
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'/+$'), '');
    return Platform.isWindows ? path.toLowerCase() : path;
  }

  LocalComic? owner(File file) {
    var path = _normalized(file);
    while (path.contains('/')) {
      path = path.substring(0, path.lastIndexOf('/'));
      final match = _byPath[path];
      if (match != null) return match;
    }
    return null;
  }
}

/// Fetch sizes for existing directories in one listing. Some servers do not
/// provide sizes or return an error for a missing folder, so retain stat.
class _NasFileSizes {
  _NasFileSizes(this.client);
  final NasRemoteClient client;
  final _directories = <String, Map<String, int?>?>{};
  Future<int?> sizeOf(String path) async {
    final slash = path.lastIndexOf('/');
    final dir = path.substring(0, slash);
    if (!_directories.containsKey(dir)) {
      try {
        await client.ensureDirectory(dir);
        final items = await client.listDirectory(dir);
        // This class is only used while holding the write lock.
        await removeNasUploadLeftovers(client, dir, items);
        _directories[dir] = {
          for (final item in items) item.name.split('/').last: item.size,
        };
      } catch (_) {
        _directories[dir] = null;
      }
    }
    final entries = _directories[dir];
    final name = path.substring(slash + 1);
    if (entries != null && !entries.containsKey(name)) return null;
    return entries?[name] ?? await client.fileSize(path);
  }
}
