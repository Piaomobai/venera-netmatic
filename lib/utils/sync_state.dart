import 'dart:convert';

import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/log.dart';

import 'io.dart';

/// What this device knows about its last exchange with the WebDAV server. It is
/// local to the device: never synchronized and not part of backups.
///
/// Losing or damaging the file costs nothing but the two protections below, so
/// no error here may stop a sync.
class SyncState {
  SyncState._(this._data);

  static const fileName = 'webdav_sync_state.json';

  final Map<String, dynamic> _data;

  static String get _path => FilePath.join(App.dataPath, fileName);

  /// The state for [endpoint]. What was recorded for another server or account
  /// says nothing about this one.
  static SyncState load(String endpoint) {
    try {
      final file = File(_path);
      if (file.existsSync()) {
        final data = jsonDecode(file.readAsStringSync());
        if (data is Map<String, dynamic> && data['endpoint'] == endpoint) {
          return SyncState._(data);
        }
      }
    } catch (error, stack) {
      Log.error('Data Sync', 'Could not read the sync state: $error', stack);
    }
    return SyncState._({'endpoint': endpoint});
  }

  void _save() {
    try {
      final temp = File('$_path.tmp');
      temp.writeAsStringSync(jsonEncode(_data), flush: true);
      temp.renameSync(_path);
    } catch (error, stack) {
      Log.error('Data Sync', 'Could not save the sync state: $error', stack);
    }
  }

  static String _key(History item) => '${item.type.value}:${item.id}';

  /// Identifies the reading progress held in [history].
  static Map<String, int> progressOf(List<History> history) => {
    for (final item in history) _key(item): item.time.millisecondsSinceEpoch,
  };

  /// Records an upload before it is sent. The connection can drop after the
  /// server has stored the backup, and this is how it is then recognized.
  void uploading(int version, String revision, Map<String, int>? history) {
    _data['pending'] = {
      'version': version,
      'revision': revision,
      'history': history,
    };
    _save();
  }

  bool get hasPending => _data['pending'] is Map;

  bool isOwnUpload(int version, String revision) {
    final pending = _data['pending'];
    return pending is Map &&
        pending['version'] == version &&
        pending['revision'] == revision;
  }

  /// The server and this device agree on [history].
  void synced(Map<String, int>? history) {
    _data.remove('pending');
    if (history != null) _data['history'] = history;
    _save();
  }

  /// The pending upload turned out to have reached the server.
  void pendingArrived() {
    final pending = _data['pending'];
    final history = pending is Map ? pending['history'] : null;
    synced(history is Map ? history.cast<String, int>() : null);
  }

  /// The entries of [local] read on this device since the last exchange. Empty
  /// when there has been none, so a new device takes what the server has.
  List<History> changedSince(List<History> local) {
    final history = _data['history'];
    if (history is! Map) return const [];
    return [
      for (final item in local)
        if (history[_key(item)] != item.time.millisecondsSinceEpoch) item,
    ];
  }
}
