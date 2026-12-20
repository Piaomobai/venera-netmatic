import 'dart:convert';
import 'dart:typed_data';

import 'nas_connection.dart';
import 'nas_remote_client.dart';

typedef NasDigest = ({int size, String hash});

bool isNasPage(String path) {
  final name = path.split('/').last.toLowerCase();
  return !name.startsWith('.') &&
      !name.startsWith('cover.') &&
      name.contains('.') &&
      const {
        'jpg',
        'jpeg',
        'jpe',
        'png',
        'webp',
        'gif',
        'bmp',
        'avif',
        'heic',
      }.contains(name.split('.').last);
}

String _manifestPath(NasConnection connection) =>
    joinRemotePath([connection.remotePath, '_venera', 'sync-manifest.json']);

/// null is reserved for legacy libraries whose directory listing confirms
/// that there is no manifest. A read failure must never mean an empty index.
Future<Map<String, NasDigest>?> readNasManifest(
  NasRemoteClient client,
  NasConnection connection,
) async {
  final path = _manifestPath(connection);
  final bytes = await client.readBytes(path);
  if (bytes == null) {
    final entries = await client.listDirectory(
      joinRemotePath([connection.remotePath, '_venera']),
    );
    if (entries.any(
      (entry) => entry.name.split('/').last == 'sync-manifest.json',
    )) {
      throw StateError('Could not read the existing NAS sync manifest');
    }
    return null;
  }
  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! Map || decoded['format'] != 1 || decoded['files'] is! Map) {
    throw const FormatException('Invalid NAS sync manifest');
  }
  final result = <String, NasDigest>{};
  for (final item in (decoded['files'] as Map).entries) {
    final value = item.value;
    if (value is! Map || value['size'] is! int || value['sha256'] is! String) {
      throw const FormatException('Invalid NAS sync manifest entry');
    }
    result[item.key as String] = (
      size: value['size'] as int,
      hash: value['sha256'] as String,
    );
  }
  return result;
}

Future<void> writeNasManifest(
  NasRemoteClient client,
  NasConnection connection,
  Map<String, NasDigest> manifest, {
  Future<void> Function()? beforeCommit,
}) async {
  final data = {
    'format': 1,
    'hash': 'sha256',
    'updatedAt': DateTime.now().toUtc().toIso8601String(),
    'files': manifest.map(
      (key, entry) => MapEntry(key, {'sha256': entry.hash, 'size': entry.size}),
    ),
  };
  await client.uploadBytes(
    Uint8List.fromList(utf8.encode(jsonEncode(data))),
    _manifestPath(connection),
    beforeCommit: beforeCommit,
  );
}
