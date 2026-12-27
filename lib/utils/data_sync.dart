import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/components/window_frame.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/network/app_dio.dart';
import 'package:venera_netmatic/utils/data.dart';
import 'package:venera_netmatic/utils/sync_state.dart';
import 'package:uuid/uuid.dart';
import 'package:webdav_client/webdav_client.dart' hide File;
import 'package:venera_netmatic/utils/webdav_paths.dart';

import 'package:venera_netmatic/utils/translations.dart';

import 'io.dart';

class DataSync with ChangeNotifier {
  DataSync._() {
    if (isEnabled) downloadData(automatic: true);
    LocalFavoritesManager().addListener(onDataChanged);
    ComicSourceManager().addListener(onDataChanged);
    if (App.isDesktop && !App.isHeadless) {
      Future.delayed(const Duration(seconds: 1), () {
        if (App.rootNavigatorKey.currentContext == null) return;
        var controller = WindowFrame.of(App.rootContext);
        controller.addCloseListener(_handleWindowClose);
      });
    }
  }

  @visibleForTesting
  DataSync.forTesting(Client client)
    : _client = client,
      _move = ((client, from, to) => client.rename(from, to, false)),
      _put = ((client, name, data) => client.write(name, data));

  Client? _client;

  /// Renames without overwriting. The client's own MOVE encodes the
  /// destination twice, which breaks base URLs that contain `%`.
  Future<void> Function(Client client, String from, String to) _move =
      (client, from, to) => webDavMove(client, from, to, overwrite: false);

  /// See [webDavPut]: the client's own write gives up on servers that do not
  /// answer OPTIONS with 200 for a file that does not exist yet.
  Future<void> Function(Client client, String name, Uint8List data) _put =
      (client, name, data) =>
          webDavPut(client, '/$name', () => Stream.value(data), data.length);
  int _generation = 0;

  /// Invalidates queued automatic work, including work for another endpoint.
  void configurationChanged() {
    _generation++;
    _lastError = null;
    notifyListeners();
  }

  void onDataChanged() {
    if (isEnabled && !_isDownloading && !appdata.restoring) {
      uploadData(automatic: true);
    }
  }

  bool _handleWindowClose() {
    if (_isUploading) {
      _showWindowCloseDialog();
      return false;
    }
    return true;
  }

  void _showWindowCloseDialog() async {
    showLoadingDialog(
      App.rootContext,
      cancelButtonText: "Shut Down".tl,
      onCancel: () => exit(0),
      barrierDismissible: false,
      message: "Uploading data...".tl,
    );
    while (_isUploading) {
      await Future.delayed(const Duration(milliseconds: 50));
    }
    try {
      // A stuck disk or network mount must not keep the window open.
      await Future.wait([
        App.history.flushProgress(),
        App.local.checkpointActiveDownloads(),
      ]).timeout(const Duration(seconds: 5));
    } catch (error, stack) {
      Log.error('Progress on exit', error, stack);
    }
    exit(0);
  }

  static DataSync? instance;

  factory DataSync() => instance ?? (instance = DataSync._());

  bool _isDownloading = false;

  bool get isDownloading => _isDownloading;

  bool _isUploading = false;

  bool get isUploading => _isUploading;

  Future<void> _queue = Future.value();
  bool _waitingAuto = false;
  String? _lastError;

  String? get lastError => _lastError;

  bool get isEnabled =>
      !App.isHeadless &&
      appdata.implicitData['webdavAutoSync'] == true &&
      _config != null;

  List<String>? get _config {
    final config = appdata.settings['webdav'];
    if (config is! List ||
        config.length != 3 ||
        config.any((item) => item is! String) ||
        (config.first as String).trim().isEmpty) {
      return null;
    }
    return List<String>.from(config);
  }

  Future<Res<bool>> uploadData({bool automatic = false}) =>
      _schedule(upload: true, automatic: automatic);

  Future<Res<bool>> downloadData({bool automatic = false}) =>
      _schedule(upload: false, automatic: automatic);

  Future<Res<bool>> _schedule({required bool upload, required bool automatic}) {
    final config = _config;
    final generation = _generation;
    bool allowed() =>
        !appdata.restoring &&
        generation == _generation &&
        listEquals(config, _config) &&
        (!automatic || isEnabled);

    if (automatic && (!allowed() || (upload && _waitingAuto))) {
      return Future.value(const Res(false));
    }
    if (config == null) {
      return Future.value(const Res.error('Invalid WebDAV configuration'));
    }
    // A database that was started over must not replace the backup, and a
    // download could overwrite a file that is only unavailable. Downloading
    // is still how the user brings damaged data back.
    final recovery = DataRecovery.instance;
    final restore = upload || automatic
        ? const <String>{}
        : recovery.restorable;
    if (recovery.holdsSync && restore.isEmpty) {
      if (automatic) return Future.value(const Res(false));
      _lastError = App.isHeadless
          ? 'Sync is paused while a data file is damaged or unavailable. See "data status".'
          : 'Sync is paused until the data problem on the home page is resolved.'
                .tl;
      notifyListeners();
      return Future.value(Res.error(_lastError!));
    }
    if (automatic && upload) _waitingAuto = true;
    final operation = _queue.then((_) async {
      if (automatic && upload) _waitingAuto = false;
      if (!allowed()) return const Res(false);
      _isUploading = upload;
      _isDownloading = !upload;
      _lastError = null;
      notifyListeners();
      try {
        final client = _client ?? _newClient(config);
        final state = SyncState.load('${config[0]}\n${config[1]}');
        final changed = upload
            ? await _upload(client, allowed, state)
            : await _download(client, allowed, restore, state);
        return Res(changed);
      } catch (error, stack) {
        Log.error(upload ? 'Upload Data' : 'Download Data', error, stack);
        _lastError = error.toString();
        return Res<bool>.error(_lastError!);
      } finally {
        _isUploading = false;
        _isDownloading = false;
        notifyListeners();
      }
    });
    _queue = operation.then<void>((_) {});
    return operation;
  }

  static Client _newClient(List<String> config) =>
      newClient(
          config[0],
          user: config[1],
          password: config[2],
          adapter: RHttpAdapter(),
        )
        ..setConnectTimeout(30000)
        ..setSendTimeout(120000)
        ..setReceiveTimeout(120000);

  /// Lists [config] as `[url, user, password]` without changing anything, and
  /// returns how many backups it holds.
  static Future<int> checkServer(List<String> config) async =>
      (await _read(_newClient(config))).length;

  /// The backups on the server, newest first.
  static Future<List<_Backup>> _read(Client client) async {
    final files = await client.readDir('/');
    return [
      for (final file in files)
        if (file.isDir != true)
          if (_Backup.parse(file.name) case final backup?) backup,
    ]..sort((a, b) => b.version.compareTo(a.version));
  }

  static Future<List<_Backup>> _list(Client client) async {
    final backups = await _read(client);
    if (backups.isNotEmpty) {
      final latest = backups.first;
      final local = appdata.settings['dataVersion'] as int;
      final revision = appdata.settings['dataRevision'] as String?;
      if ((backups.length > 1 && backups[1].version == latest.version) ||
          (latest.version == local && latest.revision != (revision ?? ''))) {
        throw StateError(
          'Conflicting WebDAV revisions. Keep both backups and resolve the conflict before syncing.',
        );
      }
    }
    return backups;
  }

  /// An upload whose answer was lost is on the server, and this device has to
  /// take its version. Otherwise it counts as another device's newer backup,
  /// and downloading it would undo everything done here since.
  Future<void> _adoptOwnUpload(Client client, SyncState state) async {
    if (!state.hasPending) return;
    final backups = await _read(client);
    if (backups.isEmpty) return;
    final latest = backups.first;
    if (latest.version <= (appdata.settings['dataVersion'] as int) ||
        !state.isOwnUpload(latest.version, latest.revision) ||
        (backups.length > 1 && backups[1].version == latest.version)) {
      return;
    }
    appdata.settings['dataVersion'] = latest.version;
    appdata.settings['dataRevision'] = latest.revision;
    await appdata.saveData(false);
    state.pendingArrived();
    Log.info('Data Sync', 'Revision ${latest.version} was already uploaded');
  }

  /// The reading progress on this device, or null when it cannot be read.
  static Future<List<History>?> _localHistory() async {
    try {
      final history = HistoryManager();
      await history.init();
      await history.flushProgress();
      return history.getAll();
    } catch (error, stack) {
      Log.error('Data Sync', 'Could not read the history: $error', stack);
      return null;
    }
  }

  Future<bool> _upload(
    Client client,
    bool Function() allowed,
    SyncState state,
  ) async {
    await _adoptOwnUpload(client, state);
    final current = appdata.settings['dataVersion'] as int;
    final nextVersion = current + 1;
    final revision = const Uuid().v4();
    final day = DateTime.now().millisecondsSinceEpoch ~/ 86400000;
    final name = '$day-$nextVersion-$revision.venera';
    final temporary = '$name.uploading';
    // Taken before the export, so that progress made meanwhile still counts as
    // not uploaded.
    final history = await _localHistory();
    final progress = history == null ? null : SyncState.progressOf(history);
    final data = await exportAppData(true, true, nextVersion, revision);
    try {
      final bytes = await data.readAsBytes();
      final files = await _list(client);
      if (files.isNotEmpty && files.first.version > current) {
        throw StateError(
          'WebDAV has a newer backup. Download it before uploading.',
        );
      }
      if (!allowed()) return false;
      state.uploading(nextVersion, revision, progress);
      try {
        await _put(client, temporary, bytes);
        if (!allowed()) {
          // Auto sync was turned off meanwhile: do not leave the partial
          // upload behind on the server.
          try {
            await client.remove(temporary);
          } catch (_) {}
          return false;
        }
        // Never fall back to overwriting another device's backup. Unique
        // names preserve both revisions even on servers ignoring Overwrite.
        await _move(client, '/$temporary', '/$name');
      } catch (_) {
        if (allowed()) {
          try {
            await client.remove(temporary);
          } catch (_) {}
        }
        rethrow;
      }
      final committed = await _read(client);
      // Another device uploaded the same version meanwhile. Keeping both
      // would block every later sync of every device, so withdraw this one.
      // Only the own file is removed.
      if (committed.any(
        (backup) => backup.version == nextVersion && backup.name != name,
      )) {
        await client.remove(name);
        throw StateError(
          'Another device uploaded to WebDAV at the same time. Download its '
          'backup, then upload again.',
        );
      }
      final confirmed = await _list(client);
      if (confirmed.isEmpty || confirmed.first.name != name || !allowed()) {
        throw StateError('WebDAV commit could not be confirmed.');
      }
      final previousRevision = appdata.settings['dataRevision'];
      appdata.settings['dataVersion'] = nextVersion;
      appdata.settings['dataRevision'] = revision;
      try {
        await appdata.saveData(false);
      } catch (_) {
        appdata.settings['dataVersion'] = current;
        appdata.settings['dataRevision'] = previousRevision;
        rethrow;
      }
      state.synced(progress);
      await _removeAbandonedUploads(client, day, allowed);
      for (final old in confirmed.skip(10)) {
        if (!allowed()) break;
        try {
          await client.remove(old.name);
        } catch (_) {}
      }
      Log.info('Upload Data', 'Committed WebDAV revision $nextVersion');
      return true;
    } finally {
      await data.deleteIgnoreError();
    }
  }

  /// The download replaced the history. What was read here and never reached
  /// the server is put back, the newer entry winning, and then uploaded.
  Future<void> _keepProgress(List<History> unsent, SyncState state) async {
    final history = await _localHistory();
    if (history == null) return;
    state.synced(SyncState.progressOf(history));
    final downloaded = SyncState.progressOf(history);
    var kept = 0;
    for (final item in unsent) {
      final time = downloaded['${item.type.value}:${item.id}'];
      if (time != null && time >= item.time.millisecondsSinceEpoch) continue;
      HistoryManager().addHistory(item);
      kept++;
    }
    if (kept == 0) return;
    Log.info('Data Sync', 'Kept $kept reading records not uploaded before');
    // Queued behind this download; does nothing unless auto sync is on.
    unawaited(uploadData(automatic: true));
  }

  /// Uploads cut off by a lost connection stay behind under their temporary
  /// name. Ones from before yesterday cannot still be in progress.
  Future<void> _removeAbandonedUploads(
    Client client,
    int today,
    bool Function() allowed,
  ) async {
    try {
      for (final file in await client.readDir('/')) {
        final match = _abandonedUpload.firstMatch(file.name ?? '');
        if (file.isDir == true || match == null) continue;
        if (int.parse(match[1]!) >= today - 1 || !allowed()) continue;
        await client.remove(file.name!);
      }
    } catch (error, stack) {
      Log.error('Upload Data', 'Could not remove old uploads: $error', stack);
    }
  }

  static final _abandonedUpload = RegExp(
    r'^(\d{1,9})-\d+-[\da-f-]{36}\.venera\.uploading$',
  );

  /// With [restore], only those databases are taken from the newest backup,
  /// whatever its version.
  Future<bool> _download(
    Client client,
    bool Function() allowed,
    Set<String> restore,
    SyncState state,
  ) async {
    if (restore.isEmpty) await _adoptOwnUpload(client, state);
    final files = await _list(client);
    if (files.isEmpty) throw StateError('No WebDAV backup found');
    final latest = files.first;
    if (restore.isEmpty &&
        latest.version <= (appdata.settings['dataVersion'] as int)) {
      return false;
    }
    if (!allowed()) return false;
    final localFile = File(
      FilePath.join(App.cachePath, 'webdav_sync_${const Uuid().v4()}.venera'),
    );
    try {
      await client.read2File(latest.name, localFile.path);
      if (!allowed()) return false;
      // A damaged database has nothing worth keeping.
      var unsent = const <History>[];
      final result = await importAppData(
        localFile,
        restore.isEmpty,
        latest.version,
        latest.revision,
        allowed,
        restore,
        restore.isNotEmpty
            ? null
            : () async {
                final history = await _localHistory();
                if (history != null) unsent = state.changedSince(history);
              },
      );
      if (result == ImportResult.applied) {
        Log.info('Data Sync', 'Applied WebDAV revision ${latest.version}');
        await _keepProgress(unsent, state);
        return true;
      }
      return false;
    } finally {
      await localFile.deleteIgnoreError();
    }
  }
}

class _Backup {
  const _Backup(this.name, this.version, this.revision);
  final String name;
  final int version;
  final String revision;

  static final _pattern = RegExp(
    r'^\d+-(\d+)(?:-([\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}))?\.venera$',
  );

  static _Backup? parse(String? name) {
    if (name == null) return null;
    final match = _pattern.firstMatch(name);
    if (match == null) return null;
    final version = int.tryParse(match[1]!);
    if (version == null) return null;
    return _Backup(name, version, match[2] ?? '');
  }
}
