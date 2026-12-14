import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/local.dart';

import 'nas_connection.dart';

/// Password rotation does not change a library. Changing the user, mount or
/// remote root may expose a completely different set of books.
String nasTarget(NasConnection connection) => sha256
    .convert(
      utf8.encode(
        jsonEncode([
          connection.protocol.name,
          connection.host,
          connection.effectivePort,
          connection.domain,
          connection.username,
          connection.share,
          normalizeRemotePath(connection.remotePath),
        ]),
      ),
    )
    .toString();

/// Legacy indexes have no UUIDs. Namespace the fallback by target and path,
/// so an unrelated device's local numeric ID cannot claim a local book.
String nasBookUuid(NasConnection connection, Map record) {
  final uuid = record['bookUuid'];
  if (uuid is String && uuid.isNotEmpty) return uuid;
  return const Uuid().v5(
    Namespace.url.value,
    jsonEncode([
      nasTarget(connection),
      normalizeRemotePath(record['directory'] as String),
      record['id'].toString(),
      record['createdAt'],
      record['title'],
    ]),
  );
}

/// Device-local bindings. Guard against SQLite reusing an ID after deletion.
/// Kept separate from the sync badge, which can be invalidated independently.
class NasLocalBooks {
  final _items = Map<String, dynamic>.from(
    appdata.settings['nasLocalBooks'] is Map
        ? appdata.settings['nasLocalBooks'] as Map
        : const {},
  );

  String? uuidOf(LocalComic comic) {
    final entry = _items[comic.id];
    if (entry is! Map ||
        entry['directory'] != comic.directory ||
        entry['createdAt'] != comic.createdAt.millisecondsSinceEpoch) {
      return null;
    }
    return entry['uuid'] as String?;
  }

  String assign(LocalComic comic, [String? uuid]) {
    final value = uuid ?? uuidOf(comic) ?? const Uuid().v4();
    _items[comic.id] = {
      'directory': comic.directory,
      'createdAt': comic.createdAt.millisecondsSinceEpoch,
      'uuid': value,
    };
    return value;
  }

  LocalComic? find(String uuid) {
    for (final entry in _items.entries) {
      if (entry.value is! Map || entry.value['uuid'] != uuid) continue;
      final comic = LocalManager().find(entry.key, ComicType.local);
      if (comic != null && uuidOf(comic) == uuid) return comic;
    }
    return null;
  }

  Future<void> save() async {
    appdata.settings['nasLocalBooks'] = _items;
    await appdata.saveData(false);
  }
}
