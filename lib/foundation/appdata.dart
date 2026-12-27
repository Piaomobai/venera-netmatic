import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/utils/data_sync.dart';
import 'package:venera_netmatic/utils/init.dart';
import 'package:venera_netmatic/utils/io.dart';

class Appdata with Init {
  Appdata._create();

  final Settings settings = Settings._create();

  var searchHistory = <String>[];

  Future<void> _writes = Future.value();
  Object? _writeError;
  bool restoring = false;

  /// Neither appdata.json nor its copy could be read.
  bool unreadable = false;

  Future<void> flushPendingData() async {
    while (true) {
      final current = _writes;
      await current;
      if (identical(current, _writes)) break;
    }
    if (_writeError != null) throw StateError('Failed to save app settings.');
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final write = _writes.then((_) async {
      await operation();
      _writeError = null;
    });
    // UI callers do not always await saveData. Preserve the error on the
    // returned future, but keep the queue usable for the next save.
    _writes = write.catchError((Object error, StackTrace stack) {
      _writeError = error;
      Log.error('Appdata', 'Could not persist settings: $error', stack);
    });
    return write;
  }

  Map<String, dynamic> syncSnapshot({int? version, String? revision}) {
    final snapshot = jsonDecode(jsonEncode(toJson())) as Map<String, dynamic>;
    final fields = snapshot['settings'] as Map<String, dynamic>;
    for (final field in [
      ..._disableSync,
      ...splitField(fields['disableSyncFields'] as String),
    ]) {
      fields.remove(field);
    }
    // Revision metadata belongs to the protocol, never to user preferences.
    fields['dataVersion'] = version ?? settings['dataVersion'];
    fields['dataRevision'] = revision ?? settings['dataRevision'];
    return snapshot;
  }

  Future<void> saveData([bool sync = true]) {
    final automatic =
        sync &&
        !App.isHeadless &&
        !restoring &&
        implicitData['webdavAutoSync'] == true;
    return _enqueue(() async {
      final data = jsonEncode(toJson());
      final filtered = jsonEncode(syncSnapshot());
      await _replaceJson('syncdata.json', filtered);
      await _replaceJson('appdata.json', data);
      if (automatic && !restoring && implicitData['webdavAutoSync'] == true) {
        DataSync().onDataChanged();
      }
    });
  }

  Future<void> _replaceJson(String name, String value) async {
    final path = FilePath.join(App.dataPath, name);
    final target = File(path);
    final temp = File('$path.tmp');
    await temp.writeAsString(value, flush: true);
    if (await target.exists()) {
      // A corrupt live file must never replace the last readable copy, nor
      // stop the new one being saved. Bytes that are not UTF-8 fail to read
      // with a FileSystemException rather than a FormatException.
      try {
        final previous = await target.readAsString();
        final parsed = jsonDecode(previous);
        if (parsed is Map &&
            (name == 'implicitData.json' ||
                (parsed['settings'] is Map &&
                    parsed['searchHistory'] is List))) {
          final backup = File('$path.bak.tmp');
          await backup.writeAsString(previous, flush: true);
          await backup.rename('$path.bak');
        }
      } on FormatException {
        // Leave a valid .bak intact.
      } on FileSystemException catch (e, s) {
        Log.error('Appdata', 'Could not read the previous $name: $e', s);
      }
    }
    await temp.rename(path);
  }

  static Future<Map<String, dynamic>?> readSettingsFile(
    File file, {
    bool implicit = false,
  }) async {
    Object? failure;
    for (final candidate in [file, File('${file.path}.bak')]) {
      if (!await candidate.exists()) continue;
      try {
        final parsed = jsonDecode(await candidate.readAsString());
        if (parsed is! Map<String, dynamic> ||
            (!implicit &&
                (parsed['settings'] is! Map ||
                    parsed['searchHistory'] is! List ||
                    (parsed['searchHistory'] as List).any(
                      (e) => e is! String,
                    )))) {
          throw const FormatException('Invalid settings data');
        }
        // A previous preference file can predate the user switching sync off.
        if (implicit && candidate.path != file.path) {
          parsed['webdavAutoSync'] = false;
        }
        return parsed;
      } catch (e) {
        failure = e;
        Log.error('Appdata', 'Could not read ${candidate.name}', e);
      }
    }
    if (failure != null) throw failure;
    return null;
  }

  void addSearchHistory(String keyword) {
    keyword = keyword.trim();
    if (keyword.isEmpty) return;
    if (searchHistory.contains(keyword)) {
      searchHistory.remove(keyword);
    }
    searchHistory.insert(0, keyword);
    if (searchHistory.length > 50) {
      searchHistory.removeLast();
    }
    saveData();
  }

  void removeSearchHistory(String keyword) {
    searchHistory.remove(keyword);
    saveData();
  }

  void clearSearchHistory() {
    searchHistory.clear();
    saveData();
  }

  Map<String, dynamic> toJson() {
    return {'settings': settings._data, 'searchHistory': searchHistory};
  }

  List<String> splitField(String merged) {
    return merged
        .split(',')
        .map((field) => field.trim())
        .where((field) => field.isNotEmpty)
        .toList();
  }

  /// Following fields are related to device-specific data and should not be synced.
  static const _disableSync = [
    "proxy",
    "authorizationRequired",
    "customImageProcessing",
    "webdav",
    "nasConnections",
    "defaultNasConnectionId",
    "nasSyncedComics",
    "nasLocalBooks",
    "remoteLibraries",
    "opdsServer",
    "disableSyncFields",
    "deviceId",
    "taskNotifyWebhook",
  ];

  /// Sync data from another device. Reader settings kept for this device
  /// only are preserved: the other device has at most a stale copy of them.
  /// [restore] is a manual import, where the backup's copy wins if it has one.
  Future<void> syncData(
    Map<String, dynamic> data, {
    bool restore = false,
  }) async {
    final deviceId = settings['deviceId'];
    final previous = settings['deviceSpecificSettings'];
    final own = previous is Map ? previous[deviceId] : null;
    if (data['settings'] is Map) {
      var settings = data['settings'] as Map<String, dynamic>;

      List<String> customDisableSync = splitField(
        this.settings["disableSyncFields"] as String,
      );

      for (var key in settings.keys) {
        if (!_disableSync.contains(key) &&
            (!customDisableSync.contains(key) ||
                key == 'dataVersion' ||
                key == 'dataRevision')) {
          this.settings[key] = settings[key];
        }
      }
      final merged = this.settings['deviceSpecificSettings'];
      if (merged is Map && deviceId is String && deviceId.isNotEmpty) {
        if (own != null && !(restore && merged[deviceId] != null)) {
          merged[deviceId] = own;
        } else if (own == null && !restore) {
          merged.remove(deviceId);
        }
      }
    }
    searchHistory = List<String>.from(data['searchHistory'] ?? [])
      ..removeWhere((e) => e.trim().isEmpty);
    await saveData(false);
  }

  void restoreSnapshot(Map<String, dynamic> data) {
    settings._data
      ..clear()
      ..addAll(data['settings'] as Map<String, dynamic>);
    searchHistory = List<String>.from(data['searchHistory']);
  }

  var implicitData = <String, dynamic>{};

  Future<void> writeImplicitData() => _enqueue(
    () => _replaceJson('implicitData.json', jsonEncode(implicitData)),
  );

  @override
  Future<void> doInit() async {
    final dataPath = App.isInitialized
        ? App.dataPath
        : (await getApplicationSupportDirectory()).path;
    // Read first: a failure below goes on with the defaults, and they must not
    // replace preferences that are still readable.
    try {
      implicitData =
          await readSettingsFile(
            File(FilePath.join(dataPath, 'implicitData.json')),
            implicit: true,
          ) ??
          {};
    } catch (e) {
      // Never opt back into automatic transfers after a broken preference.
      implicitData = {'webdavAutoSync': false};
      Log.error('Appdata', 'Failed to load implicit data', e);
    }
    final file = File(FilePath.join(dataPath, 'appdata.json'));
    final Map<String, dynamic>? json;
    try {
      json = await readSettingsFile(file);
    } catch (_) {
      unreadable = true;
      rethrow;
    }
    if (json != null) {
      for (final entry in (json['settings'] as Map<String, dynamic>).entries) {
        if (entry.value != null) settings[entry.key] = entry.value;
      }
      searchHistory = List.from(json['searchHistory']);
    }
    if ((settings["deviceId"] as String).isEmpty) {
      settings._data["deviceId"] = const Uuid().v4();
      if (App.isInitialized) await saveData(false);
    }
  }
}

final appdata = Appdata._create();

class Settings with ChangeNotifier {
  Settings._create();

  final _data = <String, dynamic>{
    'comicDisplayMode': 'detailed', // detailed, brief
    'comicTileScale': 1.00, // 0.75-1.25
    'color': 'system', // red, pink, purple, green, orange, blue
    'theme_mode': 'system', // light, dark, system
    'newFavoriteAddTo': 'end', // start, end
    'moveFavoriteAfterRead': 'none', // none, end, start
    'proxy': 'system', // direct, system, proxy string
    'explore_pages': [],
    'categories': [],
    'favorites': [],
    'searchSources': null,
    'showFavoriteStatusOnTile': true,
    'showHistoryStatusOnTile': false,
    'blockedWords': [],
    'blockedCommentWords': [],
    'defaultSearchTarget': null,
    'multiTagSearchSynonyms': '', // 多标签搜索自定义同义词，每行一组
    'multiTagSearchFuzzy': true,
    'multiTagSearchMaxQueries': 4, // 1 - 8
    'multiTagSearchPages': 1, // 1 - 3
    'multiTagStartStrategy': 'auto', // 多标签搜索起点：auto / input
    'multiTagPreviewPages': 3, // 多源预览每个源最多扫描的页数：3 / 5 / 10
    'tagFilterStartStrategy': 'auto', // 标签页、分类页筛选起点：current / auto / input
    'tagFilterScanPages': 20, // 每次最多扫描的来源页数：20 / 50 / 100
    'tagFilterShowPartial': true, // 扫描停止后显示部分符合的结果
    'sourceRequestInterval': 300, // 批量扫描时同一漫画源的请求间隔（毫秒）
    'autoPageTurningInterval': 5, // in seconds
    'readerMode': 'galleryLeftToRight', // values of [ReaderMode]
    'readerScreenPicNumberForLandscape': 1, // 1 - 5
    'readerScreenPicNumberForPortrait': 1, // 1 - 5
    'enableTapToTurnPages': true,
    'reverseTapToTurnPages': false,
    'enablePageAnimation': true,
    'language': 'system', // system, zh-CN, zh-TW, en-US
    'cacheSize': 2048, // in MB
    'downloadThreads': 5,
    'enableLongPressToZoom': true,
    'longPressZoomPosition': "press", // press, center
    'checkUpdateOnStart': false,
    'limitImageWidth': true,
    'webdav': [], // empty means not configured
    'nasConnections': [], // device-local NAS credentials and destinations
    'defaultNasConnectionId': null,
    'nasLocalBooks': <String, dynamic>{},
    'nasSyncedComics':
        <String, dynamic>{}, // device-local incremental NAS markers
    'remoteLibraries': [], // device-local OPDS/Komga/Kavita connections
    'opdsServer': <String, dynamic>{
      'enabled': false,
      'port': 8081,
      'username': 'venera',
      'password': '',
      'includeNas': true,
    }, // device-local OPDS catalog server
    "disableSyncFields": "", // "field1, field2, ..."
    'dataVersion': 0,
    'dataRevision': '',
    'quickFavorite': null,
    'enableTurnPageByVolumeKey': true,
    'enableClockAndBatteryInfoInReader': true,
    'quickCollectImage': 'No', // No, DoubleTap, Swipe
    'authorizationRequired': false,
    'onClickFavorite': 'viewDetail', // viewDetail, read
    'enableDnsOverrides': false,
    'dnsOverrides': {},
    'enableCustomImageProcessing': false,
    'customImageProcessing': defaultCustomImageProcessing,
    'sni': true,
    'autoAddLanguageFilter': 'none', // none, chinese, english, japanese
    'comicSourceListUrl': _defaultSourceListUrl,
    'preloadImageCount': 4,
    'followUpdatesFolder': null,
    'initialPage': '0',
    'comicListDisplayMode': 'paging', // paging, continuous
    'showPageNumberInReader': true,
    'showSingleImageOnFirstPage': false,
    'enableDoubleTapToZoom': true,
    'reverseChapterOrder': false,
    'showSystemStatusBar': false,
    'comicSpecificSettings': <String, Map<String, dynamic>>{},
    'deviceSpecificSettings': <String, Map<String, dynamic>>{},
    'deviceId': '',
    'ignoreBadCertificate': false,
    'readerScrollSpeed': 1.0, // 0.5 - 3.0
    'localFavoritesFirst': true,
    'autoCloseFavoritePanel': false,
    'showChapterComments': true, // show chapter comments in reader
    'showChapterCommentsAtEnd':
        false, // show chapter comments at end of chapter
  };

  operator [](String key) {
    return _data[key];
  }

  /// The value a fresh install has.
  dynamic defaultOf(String key) => Settings._create()._data[key];

  operator []=(String key, dynamic value) {
    _data[key] = value;
    if (key != "dataVersion" && key != "dataRevision") {
      notifyListeners();
    }
  }

  void setEnabledComicSpecificSettings(
    String comicId,
    String sourceKey,
    bool enabled,
  ) {
    setReaderSetting(comicId, sourceKey, "enabled", enabled);
  }

  bool isComicSpecificSettingsEnabled(String? comicId, String? sourceKey) {
    if (comicId == null || sourceKey == null) {
      return false;
    }
    return _data['comicSpecificSettings']["$comicId@$sourceKey"]?["enabled"] ==
        true;
  }

  dynamic getReaderSetting(String comicId, String sourceKey, String key) {
    if (isComicSpecificSettingsEnabled(comicId, sourceKey)) {
      var comicValue =
          _data['comicSpecificSettings']["$comicId@$sourceKey"]?[key];
      if (comicValue != null) {
        return comicValue;
      }
    }
    return getDeviceReaderSetting(key);
  }

  void setReaderSetting(
    String comicId,
    String sourceKey,
    String key,
    dynamic value,
  ) {
    (_data['comicSpecificSettings'] as Map<String, dynamic>).putIfAbsent(
      "$comicId@$sourceKey",
      () => <String, dynamic>{},
    )[key] = value;
    notifyListeners();
  }

  void resetComicReaderSettings(String key) {
    (_data['comicSpecificSettings'] as Map).remove(key);
    notifyListeners();
  }

  void setEnabledDeviceSpecificSettings(bool enabled) {
    setDeviceReaderSetting("enabled", enabled);
  }

  bool isDeviceSpecificSettingsEnabled() {
    var deviceId = _data['deviceId'] as String;
    if (deviceId.isEmpty) {
      return false;
    }
    return _data['deviceSpecificSettings'][deviceId]?["enabled"] == true;
  }

  dynamic getDeviceReaderSetting(String key) {
    if (!isDeviceSpecificSettingsEnabled()) {
      return _data[key];
    }
    var deviceId = _data['deviceId'] as String;
    return _data['deviceSpecificSettings'][deviceId]?[key] ?? _data[key];
  }

  void setDeviceReaderSetting(String key, dynamic value) {
    var deviceId = _getOrCreateDeviceId();
    (_data['deviceSpecificSettings'] as Map<String, dynamic>).putIfAbsent(
      deviceId,
      () => <String, dynamic>{},
    )[key] = value;
    notifyListeners();
  }

  void resetDeviceReaderSettings() {
    var deviceId = _data['deviceId'] as String;
    if (deviceId.isEmpty) {
      return;
    }
    (_data['deviceSpecificSettings'] as Map).remove(deviceId);
    notifyListeners();
  }

  String _getOrCreateDeviceId() {
    var deviceId = _data['deviceId'] as String;
    if (deviceId.isNotEmpty) {
      return deviceId;
    }
    var id = const Uuid().v4();
    _data['deviceId'] = id;
    return id;
  }

  @override
  String toString() {
    return _data.toString();
  }
}

const defaultCustomImageProcessing = '''
/**
 * Process an image
 * @param image {ArrayBuffer} - The image to process
 * @param cid {string} - The comic ID
 * @param eid {string} - The episode ID
 * @param page {number} - The page number
 * @param sourceKey {string} - The source key
 * @returns {Promise<ArrayBuffer> | {image: Promise<ArrayBuffer>, onCancel: () => void}} - The processed image
 */
async function processImage(image, cid, eid, page, sourceKey) {
    let futureImage = new Promise((resolve, reject) => {
        resolve(image);
    });
    return futureImage;
}
''';

const _defaultSourceListUrl =
    "https://cdn.jsdelivr.net/gh/venera-app/venera-configs@main/index.json";
