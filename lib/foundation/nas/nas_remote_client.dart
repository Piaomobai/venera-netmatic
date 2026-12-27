import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dart_smb2/dart_smb2.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/utils/webdav_paths.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;

import 'ftp_client.dart';
import 'nas_connection.dart';
import 'smb_guard.dart';

typedef NasProgress = void Function(int sent, int total);

/// A direct child returned when browsing a remote NAS directory.
class NasRemoteEntry {
  const NasRemoteEntry({
    required this.name,
    required this.isDirectory,
    this.size,
  });

  final String name;
  final bool isDirectory;
  final int? size;
}

abstract interface class NasRemoteClient {
  Future<void> connect();
  Future<void> close();
  Future<void> ensureDirectory(String path);
  Future<int?> fileSize(String path);
  Future<Uint8List?> readBytes(String path);
  Future<List<NasRemoteEntry>> listDirectory(String path);

  /// If supplied, validate ownership after staging the upload and immediately
  /// before replacing the shared destination. Applies to uploadBytes as well.
  Future<void> uploadFile(
    File file,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
    bool preservePrevious = false,
  });
  Future<void> uploadBytes(
    Uint8List data,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
  });
}

/// A write lock must use a single exclusive create operation. A check followed
/// by a normal ensureDirectory permits two clients to enter simultaneously.
abstract interface class NasExclusiveDirectories {
  Future<void> createExclusive(String path);
  Future<void> removeEmpty(String path);
  Future<void> deleteFile(String path);

  /// A separate client for the same connection. Heartbeats use it so they
  /// never share a control connection with a running upload (FTP).
  NasRemoteClient spawn();
}

/// How often a writer refreshes its lock, and when other devices may take
/// over a lock whose writer stopped refreshing it.
const nasLockHeartbeat = Duration(minutes: 1);
const nasLockStaleAfter = Duration(minutes: 10);

/// Who holds a NAS write lock. Written next to the lock directory, because
/// the lock directory itself must stay empty to be removed atomically.
class NasLockInfo {
  const NasLockInfo({
    this.lockId,
    this.device,
    this.platform,
    this.startedAt,
    this.heartbeatAt,
  });

  final String? lockId;
  final String? device;
  final String? platform;
  final DateTime? startedAt;
  final DateTime? heartbeatAt;

  factory NasLockInfo.fromJson(Object? json) {
    if (json is! Map) return const NasLockInfo();
    DateTime? time(String key) {
      final value = json[key];
      return value is String ? DateTime.tryParse(value) : null;
    }

    String? text(String key) =>
        json[key] is String ? json[key] as String : null;
    return NasLockInfo(
      lockId: text('lockId'),
      device: text('device'),
      platform: text('platform'),
      startedAt: time('startedAt'),
      heartbeatAt: time('heartbeatAt'),
    );
  }

  Map<String, dynamic> toJson() => {
    'lockId': lockId,
    'device': device,
    'platform': platform,
    'startedAt': startedAt?.toUtc().toIso8601String(),
    'heartbeatAt': heartbeatAt?.toUtc().toIso8601String(),
  };

  NasLockInfo refreshed(DateTime now) => NasLockInfo(
    lockId: lockId,
    device: device,
    platform: platform,
    startedAt: startedAt,
    heartbeatAt: now,
  );

  /// Last time the writer proved it was alive.
  DateTime? get lastActive => heartbeatAt ?? startedAt;

  /// Only locks written by a heartbeat-capable writer can expire. A lock
  /// without an id or time (older clients, or a writer that was cut off
  /// before writing its details) still needs a confirmed manual unlock.
  bool isStale(DateTime now, [Duration after = nasLockStaleAfter]) {
    final last = lastActive;
    if (lockId == null || last == null) return false;
    return now.difference(last) > after;
  }

  String describe() {
    final parts = [
      if (device != null) 'device $device',
      if (platform != null) platform!,
      if (startedAt != null) 'since ${startedAt!.toUtc().toIso8601String()}',
      if (heartbeatAt != null)
        'last active ${heartbeatAt!.toUtc().toIso8601String()}',
    ];
    return parts.isEmpty ? 'unknown holder' : parts.join(', ');
  }
}

/// Another writer holds the NAS write lock. [autoExpires] is false for locks
/// from older clients that need a confirmed manual unlock.
class NasLockBusyError extends StateError {
  NasLockBusyError(super.message, {this.holder});

  final NasLockInfo? holder;

  bool get autoExpires => holder?.lockId != null;
}

/// This writer stopped refreshing its lock long enough for another device to
/// take it over. Nothing more may be written under the old lock.
class NasLockLostError extends StateError {
  NasLockLostError(String lock, {this.indexCommitted = false})
    : super(
        indexCommitted
            ? 'Another device took over the NAS write lock at $lock after '
                  'this device had updated the library index. The comics are '
                  'in the index, but the app data backup may have been '
                  'written while the other device held the lock. Upload '
                  'again if you need a current app data backup.'
            : 'Another device took over the NAS write lock at $lock after '
                  'this device stopped refreshing it. Upload again to make '
                  'sure the library index includes these files.',
      );

  /// The manifest and library index were already committed under a lock
  /// this device had confirmed.
  final bool indexCommitted;
}

/// Lets a running writer confirm it still owns the lock. Call [check] before
/// each file and [verify] right before committing shared metadata.
class NasWriteLease {
  NasWriteLease._(
    this._client,
    this._metadataRoot,
    this._lockId,
    this._settleFor,
  );

  final NasRemoteClient _client;
  final String _metadataRoot;
  final String? _lockId;

  /// How long an unclear lock may take to settle before it counts as lost.
  final Duration _settleFor;
  var _lost = false;

  /// The running heartbeat, which never completes with an error.
  Future<void>? _beating;

  /// The last holder update failed part-way and may have moved it aside.
  var _interrupted = false;
  late final Future<void> Function() _beat;

  bool get lost => _lost;

  String get _lock => nasLockPath(_metadataRoot);

  void _markLost() => _lost = true;

  /// Throws once a heartbeat has seen another lock id.
  void check() {
    if (_lost) throw NasLockLostError(_lock);
  }

  /// Reads the lock on the server. The heartbeat runs only once a minute, so
  /// a writer that was suspended (a sleeping phone, a stalled mount) must not
  /// commit before checking it was not taken over meanwhile.
  Future<void> verify() async {
    check();
    // Unlike readNasLock, a failed listing is an error here, not "unlocked".
    final state = await _readSettled(_client);
    check();
    if (state.unreadable) {
      throw StateError('Could not read the NAS write lock at $_lock.');
    }
    if (!state.mine(_lockId)) _markLost();
    check();
  }

  /// FTP and SMB cannot rename over an existing file, so this device's own
  /// heartbeat moves the holder file aside for a moment. A holder that is
  /// missing or unreadable is therefore read again before it means anything;
  /// a released lock or another lock id is conclusive at once.
  Future<_LockState> _readSettled(
    NasRemoteClient client, {
    bool inBeat = false,
  }) async {
    final poll = _settleFor ~/ 10;
    var waited = Duration.zero;
    while (true) {
      final state = await _readLockState(client, _metadataRoot);
      if (_lost || !state.unclear(_lockId)) return state;
      if (!inBeat) {
        final running = _beating;
        if (running != null) {
          await running;
          continue;
        }
        if (_interrupted) {
          await _beat();
          if (!_interrupted) continue;
        }
      }
      if (waited >= _settleFor) return state;
      await Future<void>.delayed(poll);
      waited += poll;
    }
  }

  /// Refreshes the holder file. An update that was cut off can leave only the
  /// backup of our own holder. Another device deletes the holder instead of
  /// moving it, so that backup proves nobody took over and the holder can be
  /// written again.
  Future<void> _refresh(NasRemoteClient client, NasLockInfo me) async {
    var state = await _readLockState(client, _metadataRoot);
    var backups = const <String>[];
    if (state.unclear(_lockId)) {
      if (_interrupted) backups = await _ownBackups(client);
      if (backups.isEmpty) state = await _readSettled(client, inBeat: true);
    }
    if (backups.isEmpty) {
      // An unreadable holder is retried next time, never overwritten.
      if (state.unreadable) return;
      if (!state.mine(_lockId)) {
        _markLost();
        return;
      }
    }
    _interrupted = true;
    await _writeHolder(client, _metadataRoot, me.refreshed(DateTime.now()));
    _interrupted = false;
    for (final path in backups) {
      try {
        await _locking(client).deleteFile(path);
      } catch (_) {}
    }
  }

  Future<List<String>> _ownBackups(NasRemoteClient client) async {
    final prefix =
        '${_lockInfoPath(_metadataRoot).split('/').last}$_backupMark';
    final found = <String>[];
    for (final entry in await client.listDirectory(_metadataRoot)) {
      final name = entry.name.split('/').last;
      if (entry.isDirectory || !name.startsWith(prefix)) continue;
      final path = joinRemotePath([_metadataRoot, name]);
      final bytes = await client.readBytes(path);
      if (bytes == null) continue;
      try {
        final info = NasLockInfo.fromJson(jsonDecode(utf8.decode(bytes)));
        if (_lockId != null && info.lockId == _lockId) found.add(path);
      } catch (_) {}
    }
    return found;
  }
}

/// What the server shows about a lock this device believes it holds.
class _LockState {
  const _LockState._(this.locked, this.holder, {this.unreadable = false});

  final bool locked;
  final NasLockInfo? holder;

  /// The holder file is listed but could not be read just now.
  final bool unreadable;

  /// Another device removes the holder file before taking over a stale lock,
  /// so a missing holder also means this writer lost the lock.
  bool mine(String? lockId) =>
      locked && holder != null && holder!.lockId == lockId;

  /// The lock directory exists but does not say who holds it.
  bool unclear(String? lockId) =>
      locked && !mine(lockId) && holder?.lockId == null;
}

/// Throws when the listing fails, so callers never mistake a network error
/// for a lost or missing lock.
Future<_LockState> _readLockState(
  NasRemoteClient client,
  String metadataRoot,
) async {
  final entries = await client.listDirectory(metadataRoot);
  bool listed(String name, bool directory) => entries.any(
    (entry) =>
        entry.isDirectory == directory && entry.name.split('/').last == name,
  );
  if (!listed('write.lock', true)) return const _LockState._(false, null);
  if (!listed('write.lock.json', false)) return const _LockState._(true, null);
  final bytes = await client.readBytes(_lockInfoPath(metadataRoot));
  if (bytes == null) return const _LockState._(true, null, unreadable: true);
  try {
    return _LockState._(
      true,
      NasLockInfo.fromJson(jsonDecode(utf8.decode(bytes))),
    );
  } catch (_) {
    return const _LockState._(true, NasLockInfo());
  }
}

/// Identifies this device in the lock holder file.
NasLockInfo currentNasLockHolder() {
  String device;
  try {
    device = Platform.localHostname;
  } catch (_) {
    device = 'unknown';
  }
  final id = appdata.settings['deviceId'];
  if (id is String && id.length >= 8) {
    device = '$device (${id.substring(0, 8)})';
  }
  final now = DateTime.now();
  return NasLockInfo(
    lockId: _newLockId(),
    device: device,
    platform: Platform.operatingSystem,
    startedAt: now,
    heartbeatAt: now,
  );
}

final _random = Random.secure();

String _newLockId() => List.generate(
  16,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

String nasLockPath(String metadataRoot) =>
    joinRemotePath([metadataRoot, 'write.lock']);

String _lockInfoPath(String metadataRoot) =>
    joinRemotePath([metadataRoot, 'write.lock.json']);

Future<NasLockInfo> _readHolder(
  NasRemoteClient client,
  String metadataRoot,
) async {
  final bytes = await client.readBytes(_lockInfoPath(metadataRoot));
  if (bytes == null) return const NasLockInfo();
  try {
    return NasLockInfo.fromJson(jsonDecode(utf8.decode(bytes)));
  } catch (_) {
    return const NasLockInfo();
  }
}

Future<void> _writeHolder(
  NasRemoteClient client,
  String metadataRoot,
  NasLockInfo info,
) => client.uploadBytes(
  Uint8List.fromList(utf8.encode(jsonEncode(info.toJson()))),
  _lockInfoPath(metadataRoot),
);

/// Returns null when no lock directory exists. A missing or unreadable holder
/// file still reports a lock, with unknown holder details. A missing metadata
/// directory means no writer has ever locked this library; any other listing
/// failure is thrown, so it is never reported as "not locked".
Future<NasLockInfo?> readNasLock(
  NasRemoteClient client,
  String metadataRoot,
) async {
  final entries = await _listIfExists(client, metadataRoot);
  if (entries == null) return null;
  final locked = entries.any(
    (entry) => entry.isDirectory && entry.name.split('/').last == 'write.lock',
  );
  if (!locked) return null;
  // The holder file is briefly missing while its writer refreshes it over FTP
  // or SMB. Do not report a live lock as one that needs a manual unlock.
  var holder = await _readHolder(client, metadataRoot);
  for (var n = 0; n < 3 && holder.lastActive == null; n++) {
    await Future<void>.delayed(const Duration(milliseconds: 700));
    holder = await _readHolder(client, metadataRoot);
  }
  return holder;
}

/// Lists [path], or returns null when its parent lists fine without it.
Future<List<NasRemoteEntry>?> _listIfExists(
  NasRemoteClient client,
  String path,
) async {
  try {
    return await client.listDirectory(path);
  } catch (error, stack) {
    final normalized = normalizeRemotePath(path);
    if (normalized.isEmpty) rethrow;
    final name = normalized.split('/').last;
    final List<NasRemoteEntry>? siblings;
    try {
      // A new library may not even have its parent folder yet.
      siblings = await _listIfExists(client, _parentOf(normalized));
    } catch (_) {
      Error.throwWithStackTrace(error, stack);
    }
    if (siblings == null) return null;
    if (siblings.any((entry) => entry.name.split('/').last == name)) {
      Error.throwWithStackTrace(error, stack);
    }
    return null;
  }
}

NasExclusiveDirectories _locking(NasRemoteClient client) {
  if (client is! NasExclusiveDirectories) {
    throw UnsupportedError('This NAS client does not support exclusive writes');
  }
  return client as NasExclusiveDirectories;
}

/// Removes a lock left by an interrupted writer. Callers must confirm with the
/// user that no other device is still uploading to this library.
Future<bool> forceRemoveNasLock(
  NasRemoteClient client,
  String metadataRoot,
) async {
  final locking = _locking(client);
  if (await readNasLock(client, metadataRoot) == null) return false;
  await locking.removeEmpty(nasLockPath(metadataRoot));
  try {
    await locking.deleteFile(_lockInfoPath(metadataRoot));
  } catch (_) {
    // A stale holder file is ignored once the lock directory is gone.
  }
  return true;
}

/// When this device first saw each heartbeat value of a lock held elsewhere.
/// Writer clocks can be wrong: a heartbeat that never changes for the stale
/// period of local time is stale even if its timestamp looks recent.
final _heartbeatFirstSeen = <String, DateTime>{};

/// Tells which NAS locks belong to writers of this device that have ended, so
/// the next upload may clear them at once instead of waiting for them to
/// expire.
///
/// A running writer keeps a local marker file locked. The operating system
/// drops that file lock when the process ends for any reason, so a marker
/// that can be locked again was left behind by a writer that no longer runs.
@visibleForTesting
class NasLockMarkers {
  NasLockMarkers._();

  /// Replaced by tests. The default is inside the application data folder,
  /// which is not part of backups or data synchronization.
  static Directory? Function() directory = () {
    try {
      return Directory('${App.dataPath}${Platform.pathSeparator}nas_locks');
    } catch (_) {
      return null; // The data folder is not set up.
    }
  };

  /// Open file locks of this process, which the operating system would grant
  /// to this process a second time.
  static final _held = <String, RandomAccessFile?>{};

  /// Writers of this process that ended without releasing their lock.
  static final _abandoned = <String>{};

  static final _validId = RegExp(r'^[A-Za-z0-9-]+$');

  static File? _file(String id) {
    final folder = directory();
    if (folder == null || !_validId.hasMatch(id)) return null;
    return File('${folder.path}${Platform.pathSeparator}$id');
  }

  /// Distinguishes a copy of the data folder used on another machine.
  static String _owner(File file) =>
      '${Platform.localHostname}\n${file.absolute.path}';

  static Future<void> hold(String id) async {
    _held[id] = null;
    RandomAccessFile? handle;
    try {
      final file = _file(id);
      if (file == null) return;
      await file.parent.create(recursive: true);
      await file.writeAsString(_owner(file), flush: true);
      handle = await file.open(mode: FileMode.append);
      await handle.lock(FileLock.exclusive);
      _held[id] = handle;
    } catch (_) {
      // Without a marker the lock only expires as it always did.
      await handle?.close().catchError((_) {});
    }
  }

  /// The writer ended but its NAS lock may still exist.
  static Future<void> abandon(String id) async {
    _abandoned.add(id);
    await _held.remove(id)?.close().catchError((_) {});
  }

  /// Removes the marker of a NAS lock that no longer exists. Does nothing
  /// for a writer that was abandoned.
  static Future<void> release(String id) async {
    if (!_held.containsKey(id)) return;
    await _held.remove(id)?.close().catchError((_) {});
    await forget(id);
  }

  static Future<void> forget(String id) async {
    _abandoned.remove(id);
    try {
      await _file(id)?.delete();
    } catch (_) {}
  }

  static Future<bool> isLeftover(String id) async {
    if (_held.containsKey(id)) return false;
    if (_abandoned.contains(id)) return true;
    RandomAccessFile? handle;
    try {
      final file = _file(id);
      if (file == null || !await file.exists()) return false;
      if (await file.readAsString() != _owner(file)) return false;
      handle = await file.open(mode: FileMode.append);
      await handle.lock(FileLock.exclusive);
      return true;
    } catch (_) {
      return false;
    } finally {
      await handle?.close().catchError((_) {});
    }
  }
}

bool _looksStale(NasLockInfo lock, Duration staleAfter) {
  if (lock.lockId == null) return false;
  final now = DateTime.now();
  if (lock.isStale(now, staleAfter)) return true;
  if (_heartbeatFirstSeen.length > 64) _heartbeatFirstSeen.clear();
  final seen = _heartbeatFirstSeen.putIfAbsent(
    '${lock.lockId}@${lock.lastActive?.toIso8601String()}',
    () => now,
  );
  return now.difference(seen) > staleAfter;
}

/// Takes over a lock whose writer stopped sending heartbeats. A live writer
/// refreshes its holder file within one heartbeat whatever its clock says, so
/// the holder is read again after that long and must be unchanged. The holder
/// file is removed before the lock directory: a device racing for the same
/// stale lock then sees a changed holder and backs off.
Future<NasLockInfo?> _takeOverStaleLock(
  NasRemoteClient client,
  String metadataRoot,
  Duration staleAfter,
  Duration heartbeat,
) async {
  final locking = _locking(client);
  final first = await readNasLock(client, metadataRoot);
  if (first == null || !_looksStale(first, staleAfter)) return first;
  await Future<void>.delayed(heartbeat + heartbeat ~/ 4);
  final again = await readNasLock(client, metadataRoot);
  if (again == null) return null;
  if (again.lockId != first.lockId ||
      again.lastActive != first.lastActive ||
      !_looksStale(again, staleAfter)) {
    return again;
  }
  await locking.deleteFile(_lockInfoPath(metadataRoot));
  await locking.removeEmpty(nasLockPath(metadataRoot));
  return null;
}

Future<T> withNasWriter<T>(
  NasRemoteClient client,
  String metadataRoot,
  Future<T> Function(NasWriteLease lease) write, {
  NasLockInfo? holder,
  Duration heartbeat = nasLockHeartbeat,
  Duration staleAfter = nasLockStaleAfter,
}) async {
  final locking = _locking(client);
  final lock = nasLockPath(metadataRoot);
  final me = holder ?? currentNasLockHolder();
  await client.ensureDirectory(metadataRoot);
  try {
    await locking.createExclusive(lock);
  } catch (error, stack) {
    NasLockInfo? current;
    try {
      current = await readNasLock(client, metadataRoot);
    } catch (_) {
      // The lock cannot be read either: report the original failure rather
      // than claim that another device holds the lock.
      Error.throwWithStackTrace(error, stack);
    }
    var acquired = false;
    if (current == null) {
      // No lock exists, so the create failed for another reason (permission,
      // full disk, network) or the previous writer just released it.
      try {
        await locking.createExclusive(lock);
        acquired = true;
      } catch (_) {
        current = await readNasLock(
          client,
          metadataRoot,
        ).catchError((_) => null);
        if (current == null) Error.throwWithStackTrace(error, stack);
      }
    } else if (current.lockId != null &&
        await NasLockMarkers.isLeftover(current.lockId!)) {
      try {
        await locking.deleteFile(_lockInfoPath(metadataRoot));
        await locking.removeEmpty(lock);
        await locking.createExclusive(lock);
        acquired = true;
        await NasLockMarkers.forget(current.lockId!);
      } catch (_) {}
    } else {
      try {
        current = await _takeOverStaleLock(
          client,
          metadataRoot,
          staleAfter,
          heartbeat,
        );
        if (current == null) {
          // The stale lock is gone. Another device may race for it as well;
          // exclusive creation still lets only one of them in.
          await locking.createExclusive(lock);
          acquired = true;
        }
      } catch (_) {}
    }
    if (!acquired) {
      final detail = current == null ? '' : ' Held by ${current.describe()}.';
      throw NasLockBusyError(
        'Cannot acquire NAS write lock at $lock.$detail Retry after other '
        'clients finish. A lock expires ${staleAfter.inMinutes} minutes after '
        'its writer stops; older or interrupted locks without details need '
        '"Unlock NAS library". $error',
        holder: current,
      );
    }
  }
  // Marked before the holder is written, so that a process ending at any
  // later point can be recognized.
  final lockId = me.lockId;
  if (lockId != null) await NasLockMarkers.hold(lockId);
  // The holder file proves ownership to the heartbeat and lets the lock
  // expire, so a lock without one must not be kept.
  try {
    try {
      await _writeHolder(client, metadataRoot, me);
    } catch (_) {
      await _writeHolder(client, metadataRoot, me);
    }
  } catch (error) {
    try {
      await locking.removeEmpty(lock);
    } catch (_) {}
    if (lockId != null) await NasLockMarkers.release(lockId);
    throw StateError('Could not record the NAS write lock holder. $error');
  }

  // Refresh the lock while writing, from a separate connection. A writer that
  // finds another lock id has been taken over after losing contact.
  final lease = NasWriteLease._(
    client,
    metadataRoot,
    me.lockId,
    heartbeat ~/ 6,
  );
  var released = false;
  NasRemoteClient? beatClient;
  Future<void> dropBeatClient() async {
    final dead = beatClient;
    beatClient = null;
    if (dead != null && !identical(dead, client)) {
      try {
        await dead.close();
      } catch (_) {}
    }
  }

  Future<void> beatOnce() async {
    try {
      var current = beatClient;
      if (current == null) {
        current = locking.spawn();
        await current.connect();
        beatClient = current;
      }
      if (released) return;
      await lease._refresh(current, me);
    } catch (_) {
      // A missed beat is retried next time on a new connection, because an
      // FTP or SMB control connection may have dropped. Ten in a row let
      // others take over.
      await dropBeatClient();
    }
  }

  lease._beat = () =>
      lease._beating ??= beatOnce().whenComplete(() => lease._beating = null);
  final timer = Timer.periodic(heartbeat, (_) {
    if (lease._beating == null && !lease.lost) unawaited(lease._beat());
  });
  Future<void> stopHeartbeat() async {
    timer.cancel();
    // A beat uses client timeouts, but never let a stuck one hold the lock.
    await lease._beating?.timeout(
      const Duration(minutes: 3),
      onTimeout: () => lease._beating = null,
    );
  }

  Future<void> abandon() async {
    if (lockId != null) await NasLockMarkers.abandon(lockId);
  }

  // Remove the holder file while the lock is still ours, so it can never
  // delete the details of a device that acquires the lock next. If the lock
  // directory then cannot be removed, write the holder back with a fresh
  // heartbeat so the leftover lock still expires on its own.
  Future<void> release({bool reachable = true}) async {
    released = true;
    try {
      await locking.deleteFile(_lockInfoPath(metadataRoot));
    } catch (_) {
      // Without a connection every further step only waits for a timeout.
      if (!reachable) {
        await abandon();
        return;
      }
      // A stale holder file is ignored once the lock directory is gone.
    }
    try {
      await locking.removeEmpty(lock);
    } catch (error) {
      var expires = false;
      await abandon();
      try {
        await _writeHolder(client, metadataRoot, me.refreshed(DateTime.now()));
        expires = true;
      } catch (_) {}
      throw StateError(
        'Upload finished but the NAS write lock at $lock could not be '
        'released. '
        '${expires ? 'It expires ${staleAfter.inMinutes} minutes later, or use ' : 'Use '}'
        '"Unlock NAS library" after checking no other device is writing. '
        '$error',
      );
    }
  }

  // Never release a lock another device has taken over. A failed read keeps
  // the earlier behaviour of releasing our own lock. Returns whether the NAS
  // answered.
  Future<bool> confirmOwnership() async {
    try {
      await lease.verify();
      return true;
    } on NasLockLostError {
      rethrow;
    } catch (_) {
      return false;
    }
  }

  try {
    T result;
    try {
      result = await write(lease);
    } catch (_) {
      await stopHeartbeat();
      var reachable = false;
      try {
        reachable = await confirmOwnership();
      } catch (_) {}
      await dropBeatClient();
      if (!lease.lost) {
        try {
          await release(reachable: reachable);
        } catch (_) {
          // Report the write failure, not the follow-up release failure.
        }
      }
      rethrow;
    }
    await stopHeartbeat();
    try {
      await confirmOwnership();
    } finally {
      await dropBeatClient();
    }
    await release();
    return result;
  } finally {
    // Released, or taken over by another device.
    if (lockId != null) await NasLockMarkers.release(lockId);
  }
}

/// SMB does not allow these characters in names. macOS and Linux store them
/// as private-use characters (the "Services for Mac" mapping), so the files
/// keep their real names when browsed from those systems. Every protocol
/// stores them this way: one NAS is often used over SMB at home and over
/// WebDAV elsewhere, and both must find the same files.
const _reservedNames = {
  '"': '\uf020',
  '*': '\uf021',
  '<': '\uf023',
  '>': '\uf024',
  '?': '\uf025',
  '|': '\uf027',
};
final _reservedChars = RegExp(r'["*<>?|\x01-\x1f]');
final _mappedChars = RegExp('[\uf001-\uf025\uf027]');

/// The name stored on the server for [path].
@visibleForTesting
String portableRemotePath(String path) =>
    normalizeRemotePath(path).replaceAllMapped(_reservedChars, (match) {
      final char = match[0]!;
      return _reservedNames[char] ??
          String.fromCharCode(0xf000 + char.codeUnitAt(0));
    });

/// The real name of an entry listed by a server.
@visibleForTesting
String portableLocalName(String name) =>
    name.replaceAllMapped(_mappedChars, (match) {
      final code = match[0]!.codeUnitAt(0);
      if (code <= 0xf01f) return String.fromCharCode(code - 0xf000);
      for (final entry in _reservedNames.entries) {
        if (entry.value == match[0]) return entry.key;
      }
      return match[0]!;
    });

/// Applies the stored names (see [portableRemotePath]) to a protocol client.
/// Files that an earlier version stored under their real names are still found
/// where the protocol can express those names.
@visibleForTesting
class PortableNamesNasClient
    implements NasRemoteClient, NasExclusiveDirectories {
  PortableNamesNasClient(this._inner);

  final NasRemoteClient _inner;

  NasExclusiveDirectories get _locks => _inner as NasExclusiveDirectories;

  @override
  NasRemoteClient spawn() => PortableNamesNasClient(_locks.spawn());

  @override
  Future<void> connect() => _inner.connect();

  @override
  Future<void> close() => _inner.close();

  @override
  Future<void> ensureDirectory(String path) =>
      _inner.ensureDirectory(portableRemotePath(path));

  /// Runs [read] on the stored name, then on the real one when they differ.
  Future<T?> _either<T>(String path, Future<T?> Function(String) read) async {
    final stored = portableRemotePath(path);
    final found = await read(stored);
    final real = normalizeRemotePath(path);
    return found != null || stored == real ? found : await read(real);
  }

  @override
  Future<int?> fileSize(String path) => _either(path, _inner.fileSize);

  @override
  Future<Uint8List?> readBytes(String path) => _either(path, _inner.readBytes);

  @override
  Future<List<NasRemoteEntry>> listDirectory(String path) async {
    final stored = portableRemotePath(path);
    final real = normalizeRemotePath(path);
    final entries = <String, NasRemoteEntry>{};
    (Object, StackTrace)? failure;
    var listed = false;
    for (final directory in {stored, real}) {
      try {
        for (final entry in await _inner.listDirectory(directory)) {
          final name = portableLocalName(entry.name);
          entries.putIfAbsent(
            name,
            () => NasRemoteEntry(
              name: name,
              isDirectory: entry.isDirectory,
              size: entry.size,
            ),
          );
        }
        listed = true;
      } catch (error, stack) {
        failure ??= (error, stack);
      }
    }
    if (!listed) Error.throwWithStackTrace(failure!.$1, failure.$2);
    return entries.values.toList();
  }

  @override
  Future<void> uploadFile(
    File file,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
    bool preservePrevious = false,
  }) => _inner.uploadFile(
    file,
    portableRemotePath(path),
    onProgress: onProgress,
    beforeCommit: beforeCommit,
    preservePrevious: preservePrevious,
  );

  @override
  Future<void> uploadBytes(
    Uint8List data,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
  }) => _inner.uploadBytes(
    data,
    portableRemotePath(path),
    onProgress: onProgress,
    beforeCommit: beforeCommit,
  );

  @override
  Future<void> createExclusive(String path) =>
      _locks.createExclusive(portableRemotePath(path));

  @override
  Future<void> removeEmpty(String path) =>
      _locks.removeEmpty(portableRemotePath(path));

  @override
  Future<void> deleteFile(String path) =>
      _locks.deleteFile(portableRemotePath(path));
}

NasRemoteClient createNasRemoteClient(NasConnection connection) =>
    PortableNamesNasClient(switch (connection.protocol) {
      NasProtocol.webdav => _WebDavNasClient(connection),
      NasProtocol.ftp || NasProtocol.ftps => _FtpNasClient(connection),
      NasProtocol.smb => _SmbNasClient(connection),
    });

String _parentOf(String path) {
  final normalized = normalizeRemotePath(path);
  final slash = normalized.lastIndexOf('/');
  return slash < 0 ? '' : normalized.substring(0, slash);
}

const _backupMark = '.venera-backup-';

/// Reads a shared metadata file. FTP and SMB cannot replace a file in one
/// step (see [replaceRemoteFileKeepingBackup]), so an interruption between the
/// two renames leaves only the previous version under its backup name. Reading
/// that keeps the next writer from treating the library as new and dropping
/// the comics of other devices.
///
/// null means the file does not exist. A file that exists but cannot be read
/// is an error.
Future<Uint8List?> readNasMetadata(NasRemoteClient client, String path) async {
  final bytes = await client.readBytes(path);
  if (bytes != null) return bytes;
  final directory = _parentOf(path);
  final name = normalizeRemotePath(path).split('/').last;
  final entries = await _listIfExists(client, directory);
  if (entries == null) return null;
  final names = [
    for (final entry in entries)
      if (!entry.isDirectory) entry.name.split('/').last,
  ];
  if (names.contains(name)) {
    throw StateError('The existing NAS file $path could not be read');
  }
  // The timestamps have the same length, so the newest one sorts last.
  final backups =
      names.where((entry) => entry.startsWith('$name$_backupMark')).toList()
        ..sort();
  if (backups.isEmpty) return null;
  final backup = await client.readBytes(
    joinRemotePath([directory, backups.last]),
  );
  if (backup == null) {
    throw StateError('The NAS backup of $path could not be read');
  }
  return backup;
}

String _temporaryUploadPath(String path) =>
    '$path.venera-uploading-${DateTime.now().microsecondsSinceEpoch}';

final _uploadLeftover = RegExp(r'\.venera-uploading-\d+$');

/// Deletes the temporary files of uploads that were cut off. Only call this
/// while holding the write lock, so that no other upload can be using them.
/// [entries] is the listing of [directory].
Future<void> removeNasUploadLeftovers(
  NasRemoteClient client,
  String directory,
  Iterable<NasRemoteEntry> entries,
) async {
  if (client is! NasExclusiveDirectories) return;
  for (final entry in entries) {
    final name = entry.name.split('/').last;
    // The lock holder has its own writer, the heartbeat.
    if (entry.isDirectory ||
        name.startsWith('write.lock') ||
        !_uploadLeftover.hasMatch(name)) {
      continue;
    }
    try {
      await (client as NasExclusiveDirectories).deleteFile(
        joinRemotePath([directory, name]),
      );
    } catch (_) {
      // Tried again by the next upload.
    }
  }
}

/// Keeps the previous remote file available until the new upload has been
/// promoted. Protocols that cannot rename over an existing target use this
/// backup-and-rollback sequence.
Future<void> replaceRemoteFileKeepingBackup({
  required String temporary,
  Future<void> Function()? beforeCommit,
  required String target,
  bool preservePrevious = false,
  required Future<bool> Function(String path) exists,
  required Future<void> Function(String from, String to) rename,
  required Future<void> Function(String path) delete,
}) async {
  final backup = '$target$_backupMark${DateTime.now().microsecondsSinceEpoch}';
  var hasBackup = false;
  try {
    final hadTarget = await exists(target);
    if (beforeCommit != null) await beforeCommit();
    if (hadTarget) {
      await rename(target, backup);
      hasBackup = true;
    }
    await rename(temporary, target);
  } catch (error) {
    if (hasBackup) {
      try {
        // A failed move may have taken long enough for another writer to
        // take over. Do not remove its destination during rollback.
        if (beforeCommit != null) await beforeCommit();
        if (await exists(target)) await delete(target);
        await rename(backup, target);
      } catch (restoreError) {
        throw StateError(
          'Could not restore the old NAS file. It remains at $backup. '
          'Upload error: $error; restore error: $restoreError',
        );
      }
    }
    rethrow;
  }
  if (hasBackup && !preservePrevious) {
    try {
      await delete(backup);
    } catch (_) {
      // A leftover backup is safer than reporting a failed, completed upload.
    }
  }
}

class _WebDavNasClient implements NasRemoteClient, NasExclusiveDirectories {
  _WebDavNasClient(this.connection);

  @override
  NasRemoteClient spawn() => _WebDavNasClient(connection);

  final NasConnection connection;
  late final webdav.Client _client;

  /// Lower bound for how fast an upload must progress before it is treated
  /// as stalled. The send timeout covers the whole request body.
  static const _minUploadBytesPerSecond = 32 * 1024;
  static const _minSendTimeout = Duration(minutes: 2);

  @override
  Future<void> connect() async {
    var baseUrl = connection.host.replaceFirst(RegExp(r'/+$'), '');
    final parsed = Uri.tryParse(baseUrl);
    if (connection.port != null && parsed != null && !parsed.hasPort) {
      baseUrl = parsed.replace(port: connection.port).toString();
    }
    _client = webdav.newClient(
      baseUrl,
      user: connection.username,
      password: connection.password,
    );
    // Without timeouts a half-open connection (a rebooted NAS, a Wi-Fi
    // roam) stalls the sync forever while the heartbeat keeps the lock.
    _client
      ..setConnectTimeout(30000)
      ..setSendTimeout(_minSendTimeout.inMilliseconds)
      ..setReceiveTimeout(120000);
    // Negotiate authentication with a request that has no body. A server that
    // answers 401 without reading the PROPFIND body can reset the connection
    // while it is still being sent, which fails with "Broken pipe".
    try {
      await _client.ping();
    } catch (_) {
      // Some servers reject OPTIONS; the listing below reports real errors.
    }
    await _client.readDir('/');
  }

  String _path(String path) => encodeWebDavPath(normalizeRemotePath(path));

  /// Collections need the trailing slash: nginx answers MKCOL and DELETE on
  /// a collection without it with 409.
  String _dirPath(String path) =>
      encodeWebDavPath(normalizeRemotePath(path), directory: true);

  void _sendTimeoutFor(int bytes) {
    final seconds = bytes ~/ _minUploadBytesPerSecond;
    final timeout = Duration(seconds: seconds);
    _client.setSendTimeout(
      (timeout > _minSendTimeout ? timeout : _minSendTimeout).inMilliseconds,
    );
  }

  @override
  Future<void> close() async {}

  @override
  Future<void> createExclusive(String path) async {
    // Client.mkdir treats 405 (already exists) as success.
    final response = await _client.c.wdMkcol(_client, _dirPath(path));
    if (response.statusCode != 201) {
      throw StateError('MKCOL returned ${response.statusCode}');
    }
  }

  @override
  Future<void> removeEmpty(String path) => _client.remove(_dirPath(path));

  @override
  Future<void> deleteFile(String path) => _client.remove(_path(path));

  final _directories = <String>{};

  @override
  Future<void> ensureDirectory(String path) async {
    if (_directories.contains(path)) return;
    final normalized = normalizeRemotePath(path);
    if (normalized.isNotEmpty) await _client.mkdirAll(_dirPath(normalized));
    _directories.add(path);
  }

  @override
  Future<int?> fileSize(String path) => _fileSizeOf(path);

  /// The size of a remote file, or null when it does not exist. Client
  /// readProps appends the trailing slash used for folders, and strict servers
  /// such as Apache mod_dav answer `file.jpg/` with 404, so read the parent
  /// listing instead.
  Future<int?> _fileSizeOf(String path) async {
    final normalized = normalizeRemotePath(path);
    final slash = normalized.lastIndexOf('/');
    final parent = slash < 0 ? '' : normalized.substring(0, slash);
    final name = normalized.substring(slash + 1);
    final List<webdav.File> entries;
    try {
      entries = await _client.readDir(_dirPath(parent));
    } catch (_) {
      return null;
    }
    for (final entry in entries) {
      if (entry.isDir != true && entry.name == name) return entry.size ?? 0;
    }
    return null;
  }

  @override
  Future<Uint8List?> readBytes(String path) async {
    try {
      return Uint8List.fromList(await webDavGet(_client, _path(path)));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<NasRemoteEntry>> listDirectory(String path) async {
    final entries = await _client.readDir(_dirPath(path));
    return entries
        .where((entry) => entry.name != null && entry.name!.isNotEmpty)
        .map(
          (entry) => NasRemoteEntry(
            name: entry.name!,
            isDirectory: entry.isDir ?? false,
            size: entry.size,
          ),
        )
        .toList();
  }

  Future<void> _rename(String from, String to, bool overwrite) =>
      webDavMove(_client, from, to, overwrite: overwrite);

  @override
  Future<void> uploadFile(
    File file,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
    bool preservePrevious = false,
  }) async {
    await ensureDirectory(_parentOf(path));
    final temporary = _temporaryUploadPath(path);
    try {
      final length = await file.length();
      _sendTimeoutFor(length);
      await webDavPut(
        _client,
        _path(temporary),
        file.openRead,
        length,
        onProgress: onProgress,
      );
      if (preservePrevious) {
        await replaceRemoteFileKeepingBackup(
          beforeCommit: beforeCommit,
          temporary: temporary,
          target: path,
          preservePrevious: true,
          exists: (remote) async => await _fileSizeOf(remote) != null,
          rename: (from, to) => _rename(_path(from), _path(to), false),
          delete: (remote) => _client.remove(_path(remote)),
        );
      } else {
        if (beforeCommit != null) await beforeCommit();
        await _rename(_path(temporary), _path(path), true);
      }
    } catch (_) {
      try {
        await _client.remove(_path(temporary));
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<void> uploadBytes(
    Uint8List data,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
  }) async {
    await ensureDirectory(_parentOf(path));
    final temporary = _temporaryUploadPath(path);
    try {
      _sendTimeoutFor(data.length);
      await webDavPut(
        _client,
        _path(temporary),
        () => Stream.value(data),
        data.length,
        onProgress: onProgress,
      );
      if (beforeCommit != null) await beforeCommit();
      await _rename(_path(temporary), _path(path), true);
    } catch (_) {
      try {
        await _client.remove(_path(temporary));
      } catch (_) {}
      rethrow;
    }
  }
}

class _FtpNasClient implements NasRemoteClient, NasExclusiveDirectories {
  _FtpNasClient(this.connection);

  @override
  NasRemoteClient spawn() => _FtpNasClient(connection);

  final NasConnection connection;
  late FtpClient _client;

  /// The control connection dropped or a reply timed out. A late reply would
  /// then answer the next command, so the connection must not be used again.
  var _broken = false;
  var _closed = false;

  /// Reconnecting failed. Every further command would only wait for another
  /// timeout, which used to keep a failed upload running for minutes.
  Object? _gone;

  /// Runs one step on a usable connection. The step that notices a broken
  /// connection fails; later ones, such as cleaning up and releasing the
  /// write lock, get one new connection.
  Future<T> _run<T>(Future<T> Function(FtpClient client) step) async {
    if (_gone != null) throw StateError('FTP connection lost. $_gone');
    if (_broken) {
      try {
        await _open();
      } catch (error) {
        _gone = error;
        rethrow;
      }
    }
    try {
      return await step(_client);
    } on FtpReplyException {
      // The server refused the command; the connection is still in step.
      rethrow;
    } catch (_) {
      _drop();
      rethrow;
    }
  }

  void _drop() {
    if (_broken) return;
    _broken = true;
    _client.destroy();
  }

  @override
  Future<void> connect() => _open();

  Future<void> _open() async {
    if (_closed) throw StateError('FTP client is closed');
    _client = FtpClient(
      host: connection.host,
      port: connection.effectivePort,
      username: connection.username,
      password: connection.password,
      secure: connection.protocol == NasProtocol.ftps,
      allowBadCertificate: appdata.settings['ignoreBadCertificate'] == true,
    );
    await _client.connect();
    _broken = false;
  }

  @override
  Future<void> close() async {
    _closed = true;
    if (!_broken) await _client.close();
  }

  @override
  Future<void> createExclusive(String path) =>
      _run((c) => c.makeDirectory(_ftpPath(path)));

  @override
  Future<void> removeEmpty(String path) =>
      _run((c) => c.removeDirectory(_ftpPath(path)));

  @override
  Future<void> deleteFile(String path) => _run((c) => c.delete(_ftpPath(path)));

  final _directories = <String>{};

  @override
  Future<void> ensureDirectory(String path) async {
    var current = '';
    for (final part in normalizeRemotePath(path).split('/')) {
      if (part.isEmpty) continue;
      current = '$current/$part';
      if (_directories.contains(current)) continue;
      await _run((c) async {
        if (await c.directoryExists(current)) return;
        try {
          await c.makeDirectory(current);
        } on FtpReplyException {
          // Another device may have created it in between.
          if (!await c.directoryExists(current)) rethrow;
        }
      });
      _directories.add(current);
    }
  }

  @override
  Future<int?> fileSize(String path) async {
    try {
      return await _size(_ftpPath(path));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Uint8List?> readBytes(String path) async {
    try {
      return await _run((c) => c.download(_ftpPath(path)));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<NasRemoteEntry>> listDirectory(String path) async {
    final entries = await _run((c) => c.list(_ftpPath(path)));
    return entries
        .map(
          (entry) => NasRemoteEntry(
            name: entry.name,
            isDirectory: entry.isDirectory,
            size: entry.size,
          ),
        )
        .toList();
  }

  @override
  Future<void> uploadFile(
    File file,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
    bool preservePrevious = false,
  }) async {
    final length = await file.length();
    await _upload(
      file.openRead,
      length,
      path,
      onProgress: onProgress,
      beforeCommit: beforeCommit,
      preservePrevious: preservePrevious,
    );
  }

  @override
  Future<void> uploadBytes(
    Uint8List data,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
  }) => _upload(
    () => Stream.value(data),
    data.length,
    path,
    onProgress: onProgress,
    beforeCommit: beforeCommit,
  );

  Future<void> _upload(
    Stream<List<int>> Function() body,
    int length,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
    bool preservePrevious = false,
  }) async {
    await ensureDirectory(_parentOf(path));
    final temporary = _ftpPath(_temporaryUploadPath(path));
    try {
      await _run(
        (c) => c.upload(temporary, body(), length, onProgress: onProgress),
      );
      await replaceRemoteFileKeepingBackup(
        beforeCommit: beforeCommit,
        temporary: temporary,
        target: _ftpPath(path),
        preservePrevious: preservePrevious,
        exists: (remote) async => await _size(remote) != null,
        rename: (from, to) => _run((c) => c.rename(from, to)),
        delete: (remote) => _run((c) => c.delete(remote)),
      );
    } catch (_) {
      try {
        await _run((c) => c.delete(temporary));
      } catch (_) {}
      rethrow;
    }
  }

  /// A lost connection must not look like a missing file: an existing target
  /// would then be treated as absent.
  Future<int?> _size(String path) => _run((c) => c.size(path));

  String _ftpPath(String path) => '/${normalizeRemotePath(path)}';
}

class _SmbNasClient implements NasRemoteClient, NasExclusiveDirectories {
  _SmbNasClient(this.connection);

  @override
  NasRemoteClient spawn() => _SmbNasClient(connection);

  final NasConnection connection;

  NasCallGuard<Smb2Pool>? _guard;

  /// Long enough for one whole file over a slow network.
  static const _transferLimit = Duration(minutes: 2);
  static const _minBytesPerSecond = 32 * 1024;

  NasCallGuard<Smb2Pool> get _smb =>
      _guard ?? (throw StateError('SMB client is not connected'));

  Future<T> _run<T>(
    Future<T> Function(Smb2Pool pool) step, {
    Duration limit = const Duration(minutes: 1),
  }) => _smb.run((pool, _) => step(pool), limit: limit);

  @override
  Future<void> connect() async {
    var targetHost = connection.host;
    if (connection.port != null && connection.port != 445) {
      if (targetHost.contains(':') && !targetHost.startsWith('[')) {
        // Bare IPv6 address literal
        targetHost = '[$targetHost]:${connection.port}';
      } else if (!targetHost.contains(':')) {
        targetHost = '$targetHost:${connection.port}';
      }
    }
    final guard = NasCallGuard<Smb2Pool>(
      () async {
        final pool = await Smb2Pool.connect(
          host: targetHost,
          share: connection.share,
          user: connection.username,
          password: connection.password,
          domain: connection.domain,
          workers: 1,
          // libsmb2's own timeout frees the request twice and takes the whole
          // app down, for example when a phone leaves the home network while
          // connected. NasCallGuard limits every call instead.
          timeoutSeconds: 0,
          seal: connection.smbEncryption,
          signing: true,
          version: connection.smbEncryption
              ? Smb2Version.any3
              : Smb2Version.any,
        );
        await pool.echo();
        return pool;
      },
      (pool) => pool.disconnect(),
      isConnectionError: (error) =>
          error is Smb2Exception && error.isConnectionError,
    );
    await guard.open();
    _guard = guard;
  }

  @override
  Future<void> close() async {
    await _guard?.close();
    _guard = null;
  }

  @override
  Future<void> createExclusive(String path) =>
      _run((pool) => pool.mkdir(normalizeRemotePath(path)));

  @override
  Future<void> removeEmpty(String path) =>
      _run((pool) => pool.rmdir(normalizeRemotePath(path)));

  @override
  Future<void> deleteFile(String path) =>
      _run((pool) => pool.deleteFile(normalizeRemotePath(path)));

  final _directories = <String>{};

  Future<bool> _exists(String path) => _run((pool) => pool.exists(path));

  @override
  Future<void> ensureDirectory(String path) async {
    var current = '';
    for (final part in normalizeRemotePath(path).split('/')) {
      if (part.isEmpty) continue;
      current = current.isEmpty ? part : '$current/$part';
      if (_directories.contains(current)) continue;
      if (!await _exists(current)) {
        try {
          await _run((pool) => pool.mkdir(current));
        } catch (_) {
          // Another device may have created it in between.
          if (!await _exists(current)) rethrow;
        }
      }
      _directories.add(current);
    }
  }

  @override
  Future<int?> fileSize(String path) async {
    try {
      return await _run((pool) => pool.fileSize(normalizeRemotePath(path)));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Uint8List?> readBytes(String path) async {
    try {
      return await _run(
        (pool) => pool.readFile(normalizeRemotePath(path)),
        limit: _transferLimit,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<NasRemoteEntry>> listDirectory(String path) async {
    final entries = await _run(
      (pool) => pool.listDirectory(normalizeRemotePath(path)),
      limit: _transferLimit,
    );
    return entries
        .where((entry) => entry.name != '.' && entry.name != '..')
        .map(
          (entry) => NasRemoteEntry(
            name: entry.name,
            isDirectory: entry.isDirectory,
            size: entry.size,
          ),
        )
        .toList();
  }

  Future<void> _commit(
    String temporary,
    String target,
    Future<void> Function()? beforeCommit, {
    bool preservePrevious = false,
  }) => replaceRemoteFileKeepingBackup(
    beforeCommit: beforeCommit,
    temporary: temporary,
    target: target,
    preservePrevious: preservePrevious,
    exists: _exists,
    rename: (from, to) => _run((pool) => pool.rename(from, to)),
    delete: (path) => _run((pool) => pool.deleteFile(path)),
  );

  Future<void> _discard(String temporary) async {
    try {
      if (await _exists(temporary)) {
        await _run((pool) => pool.deleteFile(temporary));
      }
    } catch (_) {}
  }

  @override
  Future<void> uploadFile(
    File file,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
    bool preservePrevious = false,
  }) async {
    await ensureDirectory(_parentOf(path));
    final target = normalizeRemotePath(path);
    final temporary = normalizeRemotePath(_temporaryUploadPath(path));
    final total = await file.length();
    try {
      await _smb.run((pool, alive) {
        var sent = 0;
        final stream = file.openRead().map((chunk) {
          alive();
          sent += chunk.length;
          onProgress?.call(sent, total);
          return Uint8List.fromList(chunk);
        });
        return pool.streamWrite(temporary, stream);
      }, limit: _transferLimit);
      await _commit(
        temporary,
        target,
        beforeCommit,
        preservePrevious: preservePrevious,
      );
    } catch (_) {
      await _discard(temporary);
      rethrow;
    }
  }

  @override
  Future<void> uploadBytes(
    Uint8List data,
    String path, {
    NasProgress? onProgress,
    Future<void> Function()? beforeCommit,
  }) async {
    await ensureDirectory(_parentOf(path));
    final target = normalizeRemotePath(path);
    final temporary = normalizeRemotePath(_temporaryUploadPath(path));
    try {
      await _run(
        (pool) => pool.writeFile(temporary, data),
        limit:
            _transferLimit +
            Duration(seconds: data.length ~/ _minBytesPerSecond),
      );
      await _commit(temporary, target, beforeCommit);
      onProgress?.call(data.length, data.length);
    } catch (_) {
      await _discard(temporary);
      rethrow;
    }
  }
}
