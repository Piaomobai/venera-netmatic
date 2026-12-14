import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_smb2/dart_smb2.dart';
import 'package:ftpconnect/ftpconnect.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;

import 'nas_connection.dart';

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
  Future<void> uploadFile(
    File file,
    String path, {
    NasProgress? onProgress,
    bool preservePrevious = false,
  });
  Future<void> uploadBytes(
    Uint8List data,
    String path, {
    NasProgress? onProgress,
  });
}

/// A write lock must use a single exclusive create operation. A check followed
/// by a normal ensureDirectory permits two clients to enter simultaneously.
abstract interface class NasExclusiveDirectories {
  Future<void> createExclusive(String path);
  Future<void> removeEmpty(String path);
  Future<void> deleteFile(String path);
}

/// Who holds a NAS write lock. Written next to the lock directory, because
/// the lock directory itself must stay empty to be removed atomically.
class NasLockInfo {
  const NasLockInfo({this.device, this.platform, this.startedAt});

  final String? device;
  final String? platform;
  final DateTime? startedAt;

  factory NasLockInfo.fromJson(Object? json) {
    if (json is! Map) return const NasLockInfo();
    final started = json['startedAt'];
    return NasLockInfo(
      device: json['device'] is String ? json['device'] as String : null,
      platform: json['platform'] is String ? json['platform'] as String : null,
      startedAt: started is String ? DateTime.tryParse(started) : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'device': device,
    'platform': platform,
    'startedAt': startedAt?.toUtc().toIso8601String(),
  };

  String describe() {
    final parts = [
      if (device != null) 'device $device',
      if (platform != null) platform!,
      if (startedAt != null) 'since ${startedAt!.toUtc().toIso8601String()}',
    ];
    return parts.isEmpty ? 'unknown holder' : parts.join(', ');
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
  return NasLockInfo(
    device: device,
    platform: Platform.operatingSystem,
    startedAt: DateTime.now(),
  );
}

String nasLockPath(String metadataRoot) =>
    joinRemotePath([metadataRoot, 'write.lock']);

String _lockInfoPath(String metadataRoot) =>
    joinRemotePath([metadataRoot, 'write.lock.json']);

/// Returns null when no lock directory exists. A missing or unreadable holder
/// file still reports a lock, with unknown holder details.
Future<NasLockInfo?> readNasLock(
  NasRemoteClient client,
  String metadataRoot,
) async {
  final List<NasRemoteEntry> entries;
  try {
    entries = await client.listDirectory(metadataRoot);
  } catch (_) {
    // No metadata directory yet means no writer has ever locked this library.
    return null;
  }
  final locked = entries.any(
    (entry) => entry.isDirectory && entry.name.split('/').last == 'write.lock',
  );
  if (!locked) return null;
  final bytes = await client.readBytes(_lockInfoPath(metadataRoot));
  if (bytes == null) return const NasLockInfo();
  try {
    return NasLockInfo.fromJson(jsonDecode(utf8.decode(bytes)));
  } catch (_) {
    return const NasLockInfo();
  }
}

/// Removes a lock left by an interrupted writer. Callers must confirm with the
/// user that no other device is still uploading to this library.
Future<bool> forceRemoveNasLock(
  NasRemoteClient client,
  String metadataRoot,
) async {
  if (client is! NasExclusiveDirectories) {
    throw UnsupportedError('This NAS client does not support exclusive writes');
  }
  final locking = client as NasExclusiveDirectories;
  if (await readNasLock(client, metadataRoot) == null) return false;
  await locking.removeEmpty(nasLockPath(metadataRoot));
  try {
    await locking.deleteFile(_lockInfoPath(metadataRoot));
  } catch (_) {
    // A stale holder file is ignored once the lock directory is gone.
  }
  return true;
}

Future<T> withNasWriter<T>(
  NasRemoteClient client,
  String metadataRoot,
  Future<T> Function() write, {
  NasLockInfo? holder,
}) async {
  if (client is! NasExclusiveDirectories) {
    throw UnsupportedError('This NAS client does not support exclusive writes');
  }
  final locking = client as NasExclusiveDirectories;
  final lock = nasLockPath(metadataRoot);
  await client.ensureDirectory(metadataRoot);
  try {
    await locking.createExclusive(lock);
  } catch (error) {
    NasLockInfo? current;
    try {
      current = await readNasLock(client, metadataRoot);
    } catch (_) {}
    final detail = current == null ? '' : ' Held by ${current.describe()}.';
    throw StateError(
      'Cannot acquire NAS write lock at $lock.$detail Retry after other '
      'clients finish. If the holder was interrupted, stop every writer and '
      'use "Unlock NAS library". $error',
    );
  }
  try {
    final info = holder ?? currentNasLockHolder();
    await client.uploadBytes(
      Uint8List.fromList(utf8.encode(jsonEncode(info.toJson()))),
      _lockInfoPath(metadataRoot),
    );
  } catch (_) {
    // Holder details are diagnostic only. The directory is the lock.
  }
  // Never expire a lock by wall clock. Uploads can run for hours and a
  // disconnected writer can reconnect. Interrupted locks are removed by an
  // explicit, confirmed unlock in the app or Headless.
  // Remove the holder file while the lock is still ours, so it can never
  // delete the details of a device that acquires the lock next.
  Future<void> dropHolder() async {
    try {
      await locking.deleteFile(_lockInfoPath(metadataRoot));
    } catch (_) {
      // A stale holder file is ignored once the lock directory is gone.
    }
  }

  T result;
  try {
    result = await write();
  } catch (_) {
    await dropHolder();
    try {
      await locking.removeEmpty(lock);
    } catch (_) {
      // Report the write failure, not the follow-up release failure.
    }
    rethrow;
  }
  await dropHolder();
  try {
    await locking.removeEmpty(lock);
  } catch (error) {
    throw StateError(
      'Upload finished but the NAS write lock at $lock could not be '
      'released. Use "Unlock NAS library" after checking no other device is '
      'writing. $error',
    );
  }
  return result;
}

NasRemoteClient createNasRemoteClient(NasConnection connection) {
  return switch (connection.protocol) {
    NasProtocol.webdav => _WebDavNasClient(connection),
    NasProtocol.ftp || NasProtocol.ftps => _FtpNasClient(connection),
    NasProtocol.smb => _SmbNasClient(connection),
  };
}

String _parentOf(String path) {
  final normalized = normalizeRemotePath(path);
  final slash = normalized.lastIndexOf('/');
  return slash < 0 ? '' : normalized.substring(0, slash);
}

String _temporaryUploadPath(String path) =>
    '$path.venera-uploading-${DateTime.now().microsecondsSinceEpoch}';

/// Keeps the previous remote file available until the new upload has been
/// promoted. Protocols that cannot rename over an existing target use this
/// backup-and-rollback sequence.
Future<void> replaceRemoteFileKeepingBackup({
  required String temporary,
  required String target,
  bool preservePrevious = false,
  required Future<bool> Function(String path) exists,
  required Future<void> Function(String from, String to) rename,
  required Future<void> Function(String path) delete,
}) async {
  final backup =
      '$target.venera-backup-${DateTime.now().microsecondsSinceEpoch}';
  var hasBackup = false;
  try {
    if (await exists(target)) {
      await rename(target, backup);
      hasBackup = true;
    }
    await rename(temporary, target);
  } catch (error) {
    if (hasBackup) {
      try {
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

  final NasConnection connection;
  late final webdav.Client _client;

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
    await _client.readDir('/');
  }

  String _path(String path) => '/${normalizeRemotePath(path)}';

  @override
  Future<void> close() async {}

  @override
  Future<void> createExclusive(String path) async {
    // Client.mkdir treats 405 (already exists) as success.
    final response = await _client.c.wdMkcol(_client, _path(path));
    if (response.statusCode != 201) {
      throw StateError('MKCOL returned ${response.statusCode}');
    }
  }

  @override
  Future<void> removeEmpty(String path) => _client.remove(_path(path));

  @override
  Future<void> deleteFile(String path) => _client.remove(_path(path));

  final _directories = <String>{};

  @override
  Future<void> ensureDirectory(String path) async {
    if (_directories.contains(path)) return;
    final normalized = normalizeRemotePath(path);
    if (normalized.isNotEmpty) await _client.mkdirAll(_path(normalized));
    _directories.add(path);
  }

  @override
  Future<int?> fileSize(String path) async {
    try {
      return (await _client.readProps(_path(path))).size;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Uint8List?> readBytes(String path) async {
    try {
      return Uint8List.fromList(await _client.read(_path(path)));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<NasRemoteEntry>> listDirectory(String path) async {
    final entries = await _client.readDir(_path(path));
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

  @override
  Future<void> uploadFile(
    File file,
    String path, {
    NasProgress? onProgress,
    bool preservePrevious = false,
  }) async {
    await ensureDirectory(_parentOf(path));
    final temporary = _temporaryUploadPath(path);
    try {
      await _client.writeFromFile(
        file.path,
        _path(temporary),
        onProgress: onProgress,
      );
      if (preservePrevious) {
        await replaceRemoteFileKeepingBackup(
          temporary: _path(temporary),
          target: _path(path),
          preservePrevious: true,
          exists: (remote) async {
            try {
              await _client.readProps(remote);
              return true;
            } catch (_) {
              return false;
            }
          },
          rename: (from, to) => _client.rename(from, to, false),
          delete: _client.remove,
        );
      } else {
        await _client.rename(_path(temporary), _path(path), true);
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
  }) async {
    await ensureDirectory(_parentOf(path));
    final temporary = _temporaryUploadPath(path);
    try {
      await _client.write(_path(temporary), data, onProgress: onProgress);
      await _client.rename(_path(temporary), _path(path), true);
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

  final NasConnection connection;
  late final FTPConnect _client;

  @override
  Future<void> connect() async {
    if (connection.protocol == NasProtocol.ftps &&
        appdata.settings['ignoreBadCertificate'] != true) {
      await _verifyFtpsCertificate(connection.host, connection.effectivePort);
    }
    _client = FTPConnect(
      connection.host,
      port: connection.effectivePort,
      user: connection.username,
      pass: connection.password,
      securityType: connection.protocol == NasProtocol.ftps
          ? SecurityType.ftpes
          : SecurityType.ftp,
      timeout: 30,
    );
    if (!await _client.connect()) throw Exception('FTP connection failed');
  }

  static Future<void> _verifyFtpsCertificate(String host, int port) async {
    final socket = await Socket.connect(
      host,
      port,
      timeout: const Duration(seconds: 15),
    );
    Socket? activeSocket = socket;
    try {
      final iterator = StreamIterator(
        socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter()),
      );
      Future<String> readReply(String expectedPrefix) async {
        while (await iterator.moveNext().timeout(const Duration(seconds: 15))) {
          final line = iterator.current;
          if (line.length >= 4 && RegExp(r'^\d{3} ').hasMatch(line)) {
            if (!line.startsWith(expectedPrefix)) {
              throw TlsException('Unexpected FTPS handshake reply: $line');
            }
            return line;
          }
        }
        throw const TlsException(
          'FTPS server closed connection during TLS setup',
        );
      }

      await readReply('220 ');
      socket.write('AUTH TLS\r\n');
      await socket.flush();
      await readReply('234 ');
      final secure = await SecureSocket.secure(
        socket,
        host: host,
      ).timeout(const Duration(seconds: 15));
      activeSocket = secure;
    } finally {
      activeSocket?.destroy();
    }
  }

  @override
  Future<void> close() async {
    await _client.disconnect();
  }

  @override
  Future<void> createExclusive(String path) async {
    if (!await _client.makeDirectory(_ftpPath(path))) {
      throw StateError('MKD rejected by NAS');
    }
  }

  @override
  Future<void> removeEmpty(String path) async {
    if (!await _client.deleteEmptyDirectory(_ftpPath(path))) {
      throw StateError('Could not release NAS write lock at $path');
    }
  }

  @override
  Future<void> deleteFile(String path) async {
    if (!await _client.deleteFile(_ftpPath(path))) {
      throw StateError('Could not delete NAS file at $path');
    }
  }

  final _directories = <String>{};

  @override
  Future<void> ensureDirectory(String path) async {
    var current = '';
    for (final part in normalizeRemotePath(path).split('/')) {
      if (part.isEmpty) continue;
      current = '$current/$part';
      if (_directories.contains(current)) continue;
      if (!await _client.createFolderIfNotExist(current)) {
        throw Exception('Could not create FTP directory: $current');
      }
      _directories.add(current);
    }
  }

  @override
  Future<int?> fileSize(String path) async {
    try {
      final size = await _client.sizeFile(_ftpPath(path));
      return size < 0 ? null : size;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Uint8List?> readBytes(String path) async {
    try {
      return await _client.downloadToBytes(_ftpPath(path));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<NasRemoteEntry>> listDirectory(String path) async {
    final entries = await _client.listDirectoryContent(_ftpPath(path));
    return entries
        .where((entry) => entry.name != '.' && entry.name != '..')
        .map(
          (entry) => NasRemoteEntry(
            name: entry.name,
            isDirectory: entry.type.name == 'dir',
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
    bool preservePrevious = false,
  }) async {
    await ensureDirectory(_parentOf(path));
    final temporary = _ftpPath(_temporaryUploadPath(path));
    final target = _ftpPath(path);
    try {
      final ok = await _client.uploadFile(
        file,
        sRemoteName: temporary,
        onProgress: onProgress == null
            ? null
            : (_, sent, total) => onProgress(sent, total),
      );
      if (!ok) throw Exception('FTP upload failed: $path');
      await replaceRemoteFileKeepingBackup(
        temporary: temporary,
        target: target,
        preservePrevious: preservePrevious,
        exists: _client.existFile,
        rename: (from, to) async {
          if (!await _client.rename(from, to)) {
            throw StateError('FTP rename failed: $from -> $to');
          }
        },
        delete: _client.deleteFile,
      );
    } catch (_) {
      try {
        await _client.deleteFile(temporary);
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<void> uploadBytes(
    Uint8List data,
    String path, {
    NasProgress? onProgress,
  }) async {
    await ensureDirectory(_parentOf(path));
    final temporary = _ftpPath(_temporaryUploadPath(path));
    final target = _ftpPath(path);
    try {
      final ok = await _client.uploadData(
        data,
        temporary,
        onProgress: onProgress == null
            ? null
            : (_, sent, total) => onProgress(sent, total),
      );
      if (!ok) throw Exception('FTP upload failed: $path');
      await replaceRemoteFileKeepingBackup(
        temporary: temporary,
        target: target,
        exists: _client.existFile,
        rename: (from, to) async {
          if (!await _client.rename(from, to)) {
            throw StateError('FTP rename failed: $from -> $to');
          }
        },
        delete: _client.deleteFile,
      );
    } catch (_) {
      try {
        await _client.deleteFile(temporary);
      } catch (_) {}
      rethrow;
    }
  }

  String _ftpPath(String path) => '/${normalizeRemotePath(path)}';
}

class _SmbNasClient implements NasRemoteClient, NasExclusiveDirectories {
  _SmbNasClient(this.connection);

  final NasConnection connection;
  Smb2Pool? _pool;

  Smb2Pool get pool =>
      _pool ?? (throw StateError('SMB client is not connected'));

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
    _pool = await Smb2Pool.connect(
      host: targetHost,
      share: connection.share,
      user: connection.username,
      password: connection.password,
      domain: connection.domain,
      workers: 1,
      timeoutSeconds: 30,
      seal: connection.smbEncryption,
      signing: true,
      version: connection.smbEncryption ? Smb2Version.any3 : Smb2Version.any,
    );
    await pool.echo();
  }

  @override
  Future<void> close() async {
    await _pool?.disconnect();
    _pool = null;
  }

  @override
  Future<void> createExclusive(String path) =>
      pool.mkdir(normalizeRemotePath(path));

  @override
  Future<void> removeEmpty(String path) =>
      pool.rmdir(normalizeRemotePath(path));

  @override
  Future<void> deleteFile(String path) =>
      pool.deleteFile(normalizeRemotePath(path));

  final _directories = <String>{};

  @override
  Future<void> ensureDirectory(String path) async {
    var current = '';
    for (final part in normalizeRemotePath(path).split('/')) {
      if (part.isEmpty) continue;
      current = current.isEmpty ? part : '$current/$part';
      if (_directories.contains(current)) continue;
      if (!await pool.exists(current)) await pool.mkdir(current);
      _directories.add(current);
    }
  }

  @override
  Future<int?> fileSize(String path) async {
    try {
      return await pool.fileSize(normalizeRemotePath(path));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Uint8List?> readBytes(String path) async {
    try {
      return await pool.readFile(normalizeRemotePath(path));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<NasRemoteEntry>> listDirectory(String path) async {
    final entries = await pool.listDirectory(normalizeRemotePath(path));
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

  @override
  Future<void> uploadFile(
    File file,
    String path, {
    NasProgress? onProgress,
    bool preservePrevious = false,
  }) async {
    await ensureDirectory(_parentOf(path));
    final target = normalizeRemotePath(path);
    final temporary = normalizeRemotePath(_temporaryUploadPath(path));
    var sent = 0;
    final total = await file.length();
    final stream = file.openRead().map((chunk) {
      sent += chunk.length;
      onProgress?.call(sent, total);
      return Uint8List.fromList(chunk);
    });
    try {
      await pool.streamWrite(temporary, stream);
      await replaceRemoteFileKeepingBackup(
        temporary: temporary,
        target: target,
        preservePrevious: preservePrevious,
        exists: pool.exists,
        rename: pool.rename,
        delete: pool.deleteFile,
      );
    } catch (_) {
      try {
        if (await pool.exists(temporary)) await pool.deleteFile(temporary);
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<void> uploadBytes(
    Uint8List data,
    String path, {
    NasProgress? onProgress,
  }) async {
    await ensureDirectory(_parentOf(path));
    final target = normalizeRemotePath(path);
    final temporary = normalizeRemotePath(_temporaryUploadPath(path));
    try {
      await pool.writeFile(temporary, data);
      await replaceRemoteFileKeepingBackup(
        temporary: temporary,
        target: target,
        exists: pool.exists,
        rename: pool.rename,
        delete: pool.deleteFile,
      );
      onProgress?.call(data.length, data.length);
    } catch (_) {
      try {
        if (await pool.exists(temporary)) await pool.deleteFile(temporary);
      } catch (_) {}
      rethrow;
    }
  }
}
