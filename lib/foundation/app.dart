import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:venera_netmatic/foundation/history.dart';

import 'appdata.dart';
import 'favorites.dart';
import 'local.dart';
import 'process_lock.dart';

export "widget_utils.dart";
export "context.dart";

/// The locale comic source scripts see. The app and the scripts only have
/// Chinese and English, and some scripts leave titles empty for anything else.
Locale sourceLocale(Locale locale) =>
    const {'zh', 'en'}.contains(locale.languageCode)
    ? locale
    : const Locale('en', 'US');

/// Translations exist for zh_CN and zh_TW only. Systems also report plain
/// `zh`, `zh_Hans`, `zh_SG` or `zh_HK`, which would leave the app in English.
Locale normalizeLocale(Locale device) {
  // No locale configured (a server or container without LANG).
  if (const {
    'C',
    'c',
    'POSIX',
    'posix',
    'und',
    '',
  }.contains(device.languageCode)) {
    return const Locale('en', 'US');
  }
  if (device.languageCode != 'zh') return device;
  final traditional =
      device.scriptCode == 'Hant' ||
      (device.scriptCode == null &&
          const {'TW', 'HK', 'MO'}.contains(device.countryCode));
  return traditional ? const Locale('zh', 'TW') : const Locale('zh', 'CN');
}

class _App {
  /// Public app version used by comic-source compatibility checks and the
  /// About page. Keep this in sync with the version in pubspec.yaml.
  final version = "2.8.11";

  bool get isAndroid => Platform.isAndroid;

  bool get isIOS => Platform.isIOS;

  bool get isWindows => Platform.isWindows;

  bool get isLinux => Platform.isLinux;

  bool get isMacOS => Platform.isMacOS;

  bool get isDesktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  bool get isMobile => Platform.isAndroid || Platform.isIOS;

  // Whether the app has been initialized.
  // If current Isolate is main Isolate, this value is always true.
  bool isInitialized = false;
  bool isHeadless = false;
  String? dataPathOverride;
  String? cachePathOverride;
  AppProcessLock? processLock;

  Locale get locale {
    final deviceLocale = normalizeLocale(PlatformDispatcher.instance.locale);
    if (appdata.settings['language'] != 'system') {
      return Locale(
        appdata.settings['language'].split('-')[0],
        appdata.settings['language'].split('-')[1],
      );
    }
    return deviceLocale;
  }

  late String dataPath;
  late String cachePath;
  String? externalStoragePath;

  final rootNavigatorKey = GlobalKey<NavigatorState>();

  GlobalKey<NavigatorState>? mainNavigatorKey;

  BuildContext get rootContext => rootNavigatorKey.currentContext!;

  final Appdata data = appdata;

  final HistoryManager history = HistoryManager();

  final LocalFavoritesManager favorites = LocalFavoritesManager();

  final LocalManager local = LocalManager();

  void rootPop() {
    rootNavigatorKey.currentState?.maybePop();
  }

  void pop() {
    if (rootNavigatorKey.currentState?.canPop() ?? false) {
      rootNavigatorKey.currentState?.pop();
    } else if (mainNavigatorKey?.currentState?.canPop() ?? false) {
      mainNavigatorKey?.currentState?.pop();
    }
  }

  Future<void> init() async {
    if (isInitialized) return;
    dataPath =
        dataPathOverride ?? (await getApplicationSupportDirectory()).path;
    processLock = await AppProcessLock.acquire(dataPath);
    cachePath =
        cachePathOverride ??
        (dataPathOverride != null
            ? '$dataPath/cache'
            : (await getApplicationCacheDirectory()).path);
    await Directory(cachePath).create(recursive: true);
    if (isAndroid) {
      externalStoragePath = (await getExternalStorageDirectory())!.path;
    }
    isInitialized = true;
  }

  Future<void> initComponents() async {
    await Future.wait([
      data.init(),
      history.init(),
      favorites.init(),
      local.init(),
    ]);
  }

  Function? _forceRebuildHandler;

  void registerForceRebuild(Function handler) {
    _forceRebuildHandler = handler;
  }

  void forceRebuild() {
    _forceRebuildHandler?.call();
  }
}

// ignore: non_constant_identifier_names
final App = _App();
