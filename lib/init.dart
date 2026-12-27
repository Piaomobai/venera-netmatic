import 'dart:async';

import 'package:display_mode/display_mode.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_saf/flutter_saf.dart';
import 'package:rhttp/rhttp.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/js_engine.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/opds_server/opds_server.dart';
import 'package:venera_netmatic/network/cookie_jar.dart';
import 'package:venera_netmatic/pages/comic_source_page.dart';
import 'package:venera_netmatic/pages/follow_updates_page.dart';
import 'package:venera_netmatic/foundation/scheduler/engine.dart';
import 'package:venera_netmatic/pages/settings/settings_page.dart';
import 'package:venera_netmatic/utils/app_links.dart';
import 'package:venera_netmatic/utils/handle_text_share.dart';
import 'package:venera_netmatic/utils/io.dart';
import 'package:venera_netmatic/utils/opencc.dart';
import 'package:venera_netmatic/utils/restore_journal.dart';
import 'package:venera_netmatic/utils/startup_trace.dart';
import 'package:venera_netmatic/utils/tags_translation.dart';
import 'package:venera_netmatic/utils/translations.dart';
import 'foundation/appdata.dart';

extension _FutureInit<T> on Future<T> {
  /// Prevent unhandled exception
  ///
  /// A unhandled exception occurred in init() will cause the app to crash.
  Future<void> wait() async {
    try {
      await this;
    } catch (e, s) {
      Log.error("init", "$e\n$s");
    }
  }
}

/// Loading settings failed, so the app continues with defaults and will save
/// them over the files. Keep a copy of every settings file first: the data may
/// only be temporarily unreadable, or fixable by hand. Returns the name of the
/// copy of appdata.json.
Future<String?> preserveUnreadableSettings(String dataPath) async {
  String? kept;
  final stamp = DateTime.now().millisecondsSinceEpoch;
  for (final name in ['appdata.json', 'implicitData.json']) {
    for (final candidate in [name, '$name.bak']) {
      final file = File(FilePath.join(dataPath, candidate));
      try {
        if (await file.exists()) {
          await file.copy('${file.path}.unreadable-$stamp');
          if (name == 'appdata.json') kept ??= '$candidate.unreadable-$stamp';
        }
      } catch (e, s) {
        Log.error('init', 'Could not keep a copy of $candidate: $e', s);
      }
    }
  }
  return kept;
}

Future<void> _loadSettings() async {
  try {
    await appdata.init();
  } catch (e, s) {
    Log.error('init', 'Could not load settings: $e', s);
    final kept = await preserveUnreadableSettings(App.dataPath);
    if (appdata.unreadable && kept != null) {
      DataRecovery.instance.reportDamaged('appdata.json', kept);
    }
  }
}

/// Like the app, a headless run goes on with the defaults when neither settings
/// file holds settings, after moving both out of the way. A file that can't
/// even be read may be fine, so then nothing is changed.
Future<void> _loadHeadlessSettings() async {
  try {
    await appdata.init();
    return;
  } catch (e, s) {
    if (!appdata.unreadable) rethrow;
    Log.error('init', 'Could not load settings: $e', s);
  }
  final files = <File>[];
  try {
    for (final name in ['appdata.json', 'appdata.json.bak']) {
      final file = File(FilePath.join(App.dataPath, name));
      if (!await file.exists()) continue;
      await file.readAsBytes();
      files.add(file);
    }
  } on FileSystemException catch (e) {
    throw DataUnavailableException.of('appdata.json', e);
  }
  final stamp = DateTime.now().millisecondsSinceEpoch;
  String? kept;
  for (final file in files) {
    final target = '${file.path}.unreadable-$stamp';
    await file.rename(target);
    kept ??= File(target).name;
  }
  if (kept != null) {
    DataRecovery.instance.reportDamaged('appdata.json', kept);
  }
  await appdata.init();
}

Future<void> init() async {
  // Lock errors must stop startup before another process opens the databases.
  await StartupTrace.track('app folders', App.init());
  StartupTrace.add('restore journal');
  RestoreJournal(App.dataPath).recover();
  DataRecovery.instance.load(App.dataPath);
  try {
    await StartupTrace.track(
      'cookie database',
      SingleInstanceCookieJar.createInstance(),
    );
  } catch (e) {
    // Only a headless run gets here; the app goes on without saved logins.
    throw DataUnavailableException.of('cookie.db', e);
  }
  if (App.isHeadless) {
    await Rhttp.init();
    await _loadHeadlessSettings();
    await AppTranslation.init();
    await TagsTranslation.readData();
    await OpenCC.init();
    await JsEngine().init();
    await ComicSourceManager().init();
    await App.history.init();
    await App.favorites.init();
    await App.local.init();
    // A command line run cannot show a warning next to made up empty data.
    final unavailable = DataRecovery.instance.problems
        .where((p) => p.kind != DataProblemKind.damaged)
        .toList();
    if (unavailable.isNotEmpty) throw DataUnavailableException(unavailable);
    App.local.autoStartDownloads = false;
    await _checkOldConfigs();
    return;
  }
  try {
    await Future.wait([
      StartupTrace.track('network', Rhttp.init()).wait(),
      StartupTrace.track('settings', _loadSettings()),
      if (App.isAndroid)
        StartupTrace.track('storage worker', SAFTaskWorker().init()).wait(),
      StartupTrace.track('translations', AppTranslation.init()).wait(),
      StartupTrace.track('tag translations', TagsTranslation.readData()).wait(),
      StartupTrace.track('text conversion', OpenCC.init()).wait(),
      StartupTrace.track('script engine', JsEngine().init()).wait(),
    ]);
    await StartupTrace.track(
      'comic sources',
      ComicSourceManager().init(),
    ).wait();
    await Future.wait([
      StartupTrace.track('history', App.history.init()).wait(),
      StartupTrace.track('favorites', App.favorites.init()).wait(),
      StartupTrace.track('local library', App.local.init()).wait(),
    ]);
  } catch (e, s) {
    Log.error("init", "$e\n$s");
  }
  // The image cache is deliberately not opened here: it is optional, and opens
  // when the first image needs it (test/startup_resilience_test.dart).
  await StartupTrace.track('old settings', _checkOldConfigs()).wait();
  unawaited(initOpdsServer().wait());
  if (App.isAndroid) {
    handleLinks();
    handleTextShare();
    try {
      await FlutterDisplayMode.setHighRefreshRate();
    } catch (e) {
      Log.error("Display Mode", "Failed to set high refresh rate: $e");
    }
  }
  FlutterError.onError = (details) {
    Log.error("Unhandled Exception", "${details.exception}\n${details.stack}");
  };
  if (App.isWindows) {
    // Report to the monitor thread that the app is running
    // https://github.com/venera-app/venera/issues/343
    Timer.periodic(const Duration(seconds: 1), (_) {
      const methodChannel = MethodChannel('venera/method_channel');
      methodChannel.invokeMethod("heartBeat");
    });
  }
}

Future<void> _checkOldConfigs() async {
  // NAS credentials are device-local and must never be included in the normal
  // WebDAV/AppData synchronization bundle.
  final disabledFields = (appdata.settings['disableSyncFields'] as String)
      .split(',')
      .map((value) => value.trim())
      .where((value) => value.isNotEmpty)
      .toSet();
  if (disabledFields.add('nasConnections') |
      disabledFields.add('defaultNasConnectionId')) {
    appdata.settings['disableSyncFields'] = disabledFields.join(',');
    await appdata.saveData(!App.isHeadless);
  }
  if (appdata.settings['searchSources'] == null) {
    appdata.settings['searchSources'] = ComicSource.all()
        .where((e) => e.searchPageData != null)
        .map((e) => e.key)
        .toList();
  }

  if (appdata.implicitData['webdavAutoSync'] == null) {
    var webdavConfig = appdata.settings['webdav'];
    if (webdavConfig is List &&
        webdavConfig.length == 3 &&
        webdavConfig.whereType<String>().length == 3) {
      appdata.implicitData['webdavAutoSync'] = true;
    } else {
      appdata.implicitData['webdavAutoSync'] = false;
    }
    appdata.writeImplicitData();
  }

  if (appdata.settings['comicSourceListUrl'].toString().contains(
    "git.nyne.dev",
  )) {
    // migrate to jsdelivr cdn
    appdata.settings['comicSourceListUrl'] =
        "https://cdn.jsdelivr.net/gh/venera-app/venera-configs@main/index.json";
    await appdata.saveData(!App.isHeadless);
  }
}

Future<void> _checkAppUpdates() async {
  var lastCheck = appdata.implicitData['lastCheckUpdate'] ?? 0;
  var now = DateTime.now().millisecondsSinceEpoch;
  if (now - lastCheck < 24 * 60 * 60 * 1000) {
    return;
  }
  appdata.implicitData['lastCheckUpdate'] = now;
  appdata.writeImplicitData();
  ComicSourcePage.checkComicSourceUpdate();
  if (appdata.settings['checkUpdateOnStart']) {
    await checkUpdateUi(false, true);
  }
}

void checkUpdates() {
  _checkAppUpdates();
  FollowUpdatesService.initChecker();
  _startScheduler();
}

/// Starts the scheduled-task engine.
///
/// Deliberately fire-and-forget: `SchedulerEngine.init` catches and logs every
/// failure internally, so a broken or unreadable task store degrades to "no
/// scheduled tasks" instead of preventing the app from starting.
void _startScheduler() {
  unawaited(SchedulerEngine().initWithDataPath(App.dataPath));
}
