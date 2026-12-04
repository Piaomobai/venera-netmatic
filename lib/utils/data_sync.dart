import 'package:flutter/foundation.dart';
import 'package:venera_netmatic/components/components.dart';
import 'package:venera_netmatic/components/window_frame.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/network/app_dio.dart';
import 'package:venera_netmatic/utils/data.dart';
import 'package:venera_netmatic/utils/ext.dart';
import 'package:webdav_client/webdav_client.dart' hide File;
import 'package:webdav_client/webdav_client.dart' as webdav show File;
import 'package:venera_netmatic/utils/translations.dart';

import 'io.dart';

class DataSync with ChangeNotifier {
  DataSync._() {
    if (isEnabled) {
      downloadData();
    }
    LocalFavoritesManager().addListener(onDataChanged);
    ComicSourceManager().addListener(onDataChanged);
    if (App.isDesktop && !App.isHeadless) {
      Future.delayed(const Duration(seconds: 1), () {
        var controller = WindowFrame.of(App.rootContext);
        controller.addCloseListener(_handleWindowClose);
      });
    }
  }

  void onDataChanged() {
    if (isEnabled && !_isDownloading) {
      uploadData();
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
    exit(0);
  }

  static DataSync? instance;

  factory DataSync() => instance ?? (instance = DataSync._());

  bool _isDownloading = false;

  bool get isDownloading => _isDownloading;

  bool _isUploading = false;

  bool get isUploading => _isUploading;

  bool _waitingUpload = false;
  bool _waitingDownload = false;

  String? _lastError;

  String? get lastError => _lastError;

  bool get isEnabled {
    if (App.isHeadless) return false;
    var config = appdata.settings['webdav'];
    var autoSync = appdata.implicitData['webdavAutoSync'] ?? false;
    return autoSync && config is List && config.isNotEmpty;
  }

  List<String>? _validateConfig() {
    var config = appdata.settings['webdav'];
    if (config is! List) {
      return null;
    }
    if (config.isEmpty) {
      return [];
    }
    if (config.length != 3 || config.whereType<String>().length != 3) {
      return null;
    }
    return List.from(config);
  }

  static (int day, int version)? _parseBackupVersion(String? name) {
    if (name == null) return null;
    final match = RegExp(r'^(\d+)-(\d+)\.venera$').firstMatch(name);
    if (match == null) return null;
    final day = int.tryParse(match.group(1)!);
    final version = int.tryParse(match.group(2)!);
    if (day == null || version == null) return null;
    return (day, version);
  }

  static int _compareBackupAsc(webdav.File a, webdav.File b) {
    final pa = _parseBackupVersion(a.name);
    final pb = _parseBackupVersion(b.name);
    if (pa != null && pb != null) {
      final dayCmp = pa.$1.compareTo(pb.$1);
      if (dayCmp != 0) return dayCmp;
      return pa.$2.compareTo(pb.$2);
    }
    if (pa != null) return -1;
    if (pb != null) return 1;
    return (a.name ?? '').compareTo(b.name ?? '');
  }

  Future<Res<bool>> uploadData() async {
    if (isDownloading) return const Res(true);
    if (_waitingUpload) return const Res(true);
    while (isUploading || isDownloading) {
      _waitingUpload = true;
      await Future.delayed(const Duration(milliseconds: 100));
    }
    _waitingUpload = false;
    _isUploading = true;
    _lastError = null;
    notifyListeners();
    try {
      var config = _validateConfig();
      if (config == null) {
        _lastError = 'Invalid WebDAV configuration';
        return const Res.error('Invalid WebDAV configuration');
      }
      if (config.isEmpty) {
        return const Res(true);
      }
      String url = config[0];
      String user = config[1];
      String pass = config[2];

      var client = newClient(
        url,
        user: user,
        password: pass,
        adapter: RHttpAdapter(),
      );

      File? data;
      try {
        final nextVersion = (appdata.settings['dataVersion'] as int? ?? 0) + 1;
        await appdata.saveData(false);
        data = await exportAppData(true);
        var time = (DateTime.now().millisecondsSinceEpoch ~/ 86400000)
            .toString();
        var filename = '$time-$nextVersion.venera';
        var files = await client.readDir('/');
        files = files
            .where((e) => (e.name ?? '').endsWith('.venera'))
            .toList();

        final bytes = await data.readAsBytes();
        final tempName = '$filename.uploading';
        try {
          await client.write(tempName, bytes);
          await client.rename('/$tempName', '/$filename', true);
        } catch (_) {
          try {
            await client.remove(tempName);
          } catch (_) {}
          await client.write(filename, bytes);
        }

        appdata.settings['dataVersion'] = nextVersion;
        await appdata.saveData(false);

        final toRemove = <String>{};
        final old = files.firstWhereOrNull(
          (e) => (e.name ?? '').startsWith('$time-'),
        );
        if (old?.name != null && old!.name != filename) {
          toRemove.add(old.name!);
        }
        final remaining = files
            .where((e) => e.name != null && !toRemove.contains(e.name))
            .toList()
          ..sort(_compareBackupAsc);
        while (remaining.length >= 10) {
          final oldest = remaining.removeAt(0);
          if (oldest.name != null && oldest.name != filename) {
            toRemove.add(oldest.name!);
          }
        }
        for (final name in toRemove) {
          try {
            await client.remove(name);
          } catch (_) {}
        }

        Log.info("Upload Data", "Data uploaded successfully");
        return const Res(true);
      } catch (e, s) {
        Log.error("Upload Data", e, s);
        _lastError = e.toString();
        return Res.error(e.toString());
      } finally {
        data?.deleteIgnoreError();
      }
    } finally {
      _isUploading = false;
      notifyListeners();
    }
  }

  Future<Res<bool>> downloadData() async {
    if (_waitingDownload) return const Res(true);
    while (isDownloading || isUploading) {
      _waitingDownload = true;
      await Future.delayed(const Duration(milliseconds: 100));
    }
    _waitingDownload = false;
    _isDownloading = true;
    _lastError = null;
    notifyListeners();
    try {
      var config = _validateConfig();
      if (config == null) {
        _lastError = 'Invalid WebDAV configuration';
        return const Res.error('Invalid WebDAV configuration');
      }
      if (config.isEmpty) {
        return const Res(true);
      }
      String url = config[0];
      String user = config[1];
      String pass = config[2];

      var client = newClient(
        url,
        user: user,
        password: pass,
        adapter: RHttpAdapter(),
      );

      File? localFile;
      try {
        var files = await client.readDir('/');
        files = files
            .where((e) => (e.name ?? '').endsWith('.venera'))
            .toList()
          ..sort((a, b) => _compareBackupAsc(b, a));
        var file = files.firstOrNull;
        if (file == null || file.name == null) {
          throw 'No data file found';
        }
        var version = file.name!
            .split('-')
            .elementAtOrNull(1)
            ?.split('.')
            .first;
        if (version != null && int.tryParse(version) != null) {
          var currentVersion = appdata.settings['dataVersion'];
          if (currentVersion != null && int.parse(version) <= currentVersion) {
            Log.info("Data Sync", 'No new data to download');
            return const Res(true);
          }
        }
        Log.info("Data Sync", "Downloading data from WebDAV server");
        localFile = File(
          FilePath.join(
            App.cachePath,
            'webdav_sync_${DateTime.now().microsecondsSinceEpoch}.venera',
          ),
        );
        await client.read2File(file.name!, localFile.path);
        await importAppData(localFile, true);
        Log.info("Data Sync", "Data downloaded successfully");
        return const Res(true);
      } catch (e, s) {
        Log.error("Data Sync", e, s);
        _lastError = e.toString();
        return Res.error(e.toString());
      } finally {
        localFile?.deleteIgnoreError();
      }
    } finally {
      _isDownloading = false;
      notifyListeners();
    }
  }
}
