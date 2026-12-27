library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/widgets.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/remote_library/remote_library.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/network/cache.dart';
import 'package:venera_netmatic/pages/category_comics_page.dart';
import 'package:venera_netmatic/pages/search_result_page.dart';
import 'package:venera_netmatic/utils/data_sync.dart';
import 'package:venera_netmatic/utils/ext.dart';
import 'package:venera_netmatic/utils/init.dart';
import 'package:venera_netmatic/utils/io.dart';
import 'package:venera_netmatic/utils/translations.dart';

import '../js_engine.dart';
import '../log.dart';
import 'picacg_ranking.dart';

part 'category.dart';

part 'favorites.dart';

part 'parser.dart';

part 'models.dart';

part 'types.dart';

class ComicSourceManager with ChangeNotifier, Init {
  final List<ComicSource> _sources = [];
  final Map<String, String> _loadErrors = {};
  Map<String, String> get loadErrors => Map.unmodifiable(_loadErrors);

  static ComicSourceManager? _instance;

  ComicSourceManager._create();

  factory ComicSourceManager() => _instance ??= ComicSourceManager._create();

  List<ComicSource> all() => List.from(_sources);

  ComicSource? find(String key) =>
      _sources.firstWhereOrNull((element) => element.key == key);

  ComicSource? fromIntKey(int key) =>
      _sources.firstWhereOrNull((element) => element.key.hashCode == key);

  Future<void> _loading = Future<void>.value();

  /// Loading is one at a time: two overlapping runs would both pass the
  /// duplicate-key check and register every source twice.
  Future<void> _serialized(Future<void> Function() load) {
    final run = _loading.then((_) => load());
    _loading = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  @override
  @protected
  Future<void> doInit() => _serialized(_loadAll);

  Future<void> _loadAll() async {
    _loadErrors.clear();
    await JsEngine().ensureInit();
    final path = "${App.dataPath}/comic_source";
    // Remote libraries (OPDS, Komga, Kavita) are built-in sources configured
    // in settings; they do not depend on the script directory.
    for (final source in RemoteLibraryManager.instance.buildSources()) {
      add(source);
    }
    if (!(await Directory(path).exists())) {
      Directory(path).create();
      return;
    }
    await for (var entity in Directory(path).list()) {
      if (entity is File && entity.path.endsWith(".js")) {
        try {
          var source = await ComicSourceParser().parse(
            await entity.readAsString(),
            entity.absolute.path,
          );
          add(source);
        } catch (e, s) {
          _loadErrors[entity.name] = e.toString();
          Log.error("ComicSource", "$e\n$s");
        }
      }
    }
  }

  Future reload() => _serialized(() async {
    // A new instance reads the data file, so pending writes of the old one
    // (a login right before an update) have to reach the disk first.
    for (final source in all()) {
      try {
        await source.flushPendingData();
      } catch (e) {
        Log.error("ComicSource", "Failed to save ${source.key} data: $e");
      }
    }
    _sources.clear();
    JsEngine().runCode("ComicSource.sources = {};");
    await _loadAll();
    notifyListeners();
  });

  void add(ComicSource source) {
    _sources.add(source);
    // A source's JavaScript init hook may perform network requests. Start it
    // as soon as the source becomes discoverable (loadSetting depends on
    // ComicSource.find), while allowing callers that need the source to await
    // [ComicSource.ensureInitialized] instead of guessing a startup delay.
    unawaited(
      source.ensureInitialized().catchError((Object error, StackTrace stack) {
        Log.error(
          'ComicSource',
          'Failed to initialize ${source.key}: $error',
          stack,
        );
      }),
    );
    notifyListeners();
  }

  void remove(String key) {
    _sources.removeWhere((element) => element.key == key);
    notifyListeners();
  }

  bool get isEmpty => _sources.isEmpty;

  /// Key is the source key, value is the version.
  final _availableUpdates = <String, String>{};

  /// Replaces the result of the previous check, so sources that were updated or
  /// deleted since then are no longer offered.
  void updateAvailableUpdates(Map<String, String> updates) {
    _availableUpdates
      ..clear()
      ..addAll(updates);
    notifyListeners();
  }

  Map<String, String> get availableUpdates => Map.from(_availableUpdates);

  void removeAvailableUpdate(String key) {
    if (_availableUpdates.remove(key) != null) notifyListeners();
  }

  void notifyStateChange() {
    notifyListeners();
  }
}

class ComicSource {
  static List<ComicSource> all() => ComicSourceManager().all();

  static ComicSource? find(String key) => ComicSourceManager().find(key);

  static ComicSource? fromIntKey(int key) =>
      ComicSourceManager().fromIntKey(key);

  static bool get isEmpty => ComicSourceManager().isEmpty;

  /// Name of this source.
  final String name;

  /// Identifier of this source.
  final String key;

  int get intKey {
    return key.hashCode;
  }

  /// Account config.
  final AccountConfig? account;

  /// Category data used to build a static category tags page.
  final CategoryData? categoryData;

  /// Category comics data used to build a comics page with a category tag.
  final CategoryComicsData? categoryComicsData;

  /// Favorite data used to build favorite page.
  final FavoriteData? favoriteData;

  /// Explore pages.
  final List<ExplorePageData> explorePages;

  /// Search page.
  final SearchPageData? searchPageData;

  /// Load comic info.
  final LoadComicFunc? loadComicInfo;

  final ComicThumbnailLoader? loadComicThumbnail;

  /// Load comic pages.
  final LoadComicPagesFunc? loadComicPages;

  final GetImageLoadingConfigFunc? getImageLoadingConfig;

  final GetThumbnailLoadingConfigFunc? getThumbnailLoadingConfig;

  var data = <String, dynamic>{};

  bool get isLogged => data["account"] != null;

  final String filePath;

  final String url;

  final String version;

  final CommentsLoader? commentsLoader;

  final SendCommentFunc? sendCommentFunc;

  final ChapterCommentsLoader? chapterCommentsLoader;

  final SendChapterCommentFunc? sendChapterCommentFunc;

  final RegExp? idMatcher;

  final LikeOrUnlikeComicFunc? likeOrUnlikeComic;

  final VoteCommentFunc? voteCommentFunc;

  final LikeCommentFunc? likeCommentFunc;

  final Map<String, Map<String, dynamic>>? settings;

  final Map<String, Map<String, String>>? translations;

  final HandleClickTagEvent? handleClickTagEvent;

  /// Callback when a tag suggestion is selected in search.
  final TagSuggestionSelectFunc? onTagSuggestionSelected;

  final LinkHandler? linkHandler;

  final bool enableTagsSuggestions;

  final bool enableTagsTranslate;

  final StarRatingFunc? starRatingFunc;

  final ArchiveDownloader? archiveDownloader;

  final bool _hasInitHook;

  Future<void>? _initialization;

  /// How long a failed `init` hook is not run again.
  static Duration initRetryDelay = const Duration(seconds: 30);

  (DateTime, Object, StackTrace)? _initFailure;

  /// How long a hook that finished without reaching its website is kept before
  /// it is run again.
  static Duration initRefreshDelay = const Duration(minutes: 5);

  /// Set when the hook finished but a request in it failed. Scripts fall back
  /// to built-in values then, such as a list of domains that may be outdated.
  DateTime? _incompleteSince;

  /// Waits for the optional JavaScript `init()` hook exactly once.
  ///
  /// Source hooks are started when the source is registered with
  /// [ComicSourceManager]. Network-backed consumers such as scheduled tasks
  /// must await this before calling a source loader.
  Future<void> ensureInitialized() {
    if (accountCleanupFailed) {
      return Future<void>.error(
        StateError(
          'source_cleanup_failed: Restart the worker before using this source.',
        ),
      );
    }
    final existing = _initialization;
    final incomplete = _incompleteSince;
    if (existing != null) {
      if (incomplete == null ||
          DateTime.now().difference(incomplete) < initRefreshDelay) {
        return existing;
      }
      _incompleteSince = null;
      // The source already works with its fallbacks, so another failure here
      // is not the caller's.
      return _initialization = _runInitHook().catchError((
        Object error,
        StackTrace stack,
      ) {
        _incompleteSince = DateTime.now();
        Log.error('ComicSource', 'Failed to initialize $key: $error', stack);
      });
    }
    final failure = _initFailure;
    if (failure != null &&
        DateTime.now().difference(failure.$1) < initRetryDelay) {
      return Future<void>.error(failure.$2, failure.$3);
    }
    if (!_hasInitHook) return _initialization = Future<void>.value();
    final attempt = _runInitHook();
    _initialization = attempt;
    // A failed hook (offline at start-up, a timeout, Cloudflare) must not
    // disable the source until restart, but callers that arrive right after,
    // such as a follow check asking once per comic, must not rerun it each.
    attempt.catchError((Object error, StackTrace stack) {
      if (identical(_initialization, attempt)) {
        _initialization = null;
        _initFailure = (DateTime.now(), error, stack);
      }
    });
    return attempt;
  }

  Future<void> _runInitHook() async {
    final failed = JsEngine().failedRequests(key);
    await JsEngine().runCode('ComicSource.sources.$key.init()');
    if (JsEngine().failedRequests(key) > failed) {
      _incompleteSince = DateTime.now();
    }
  }

  Future<void> loadData() async {
    var file = File("${App.dataPath}/comic_source/$key.data");
    if (!await file.exists()) return;
    final bytes = await file.readAsBytes();
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) throw const FormatException('Not a JSON object');
      data = Map.from(decoded);
    } on FormatException catch (e) {
      // A restore must still fail and roll back.
      if (appdata.restoring) rethrow;
      // An empty or half-written file would otherwise make the source fail to
      // load forever, even after deleting and adding it again. Keep a copy.
      Log.error("ComicSource", "Corrupt data of $key: ${e.message}");
      await file.rename('${file.path}.corrupt');
    }
  }

  /// Account changes stage script writes in memory until commit/rollback.
  bool accountMutationInProgress = false;
  bool accountCleanupFailed = false;
  Future<void> _pendingSave = Future<void>.value();
  Object? _saveError;

  Future<void> flushPendingData() async {
    while (true) {
      final pending = _pendingSave;
      await pending;
      if (identical(pending, _pendingSave)) break;
    }
    if (_saveError != null) throw StateError('Could not save source data.');
  }

  Future<void> saveData() {
    // A login or settings change may be what `init` was missing.
    _initFailure = null;
    if (accountMutationInProgress) return Future<void>.value();
    final contents = jsonEncode(data);
    final automatic =
        !App.isHeadless &&
        !appdata.restoring &&
        appdata.implicitData['webdavAutoSync'] == true;
    final write = _pendingSave.then((_) async {
      var file = File("${App.dataPath}/comic_source/$key.data");
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      // Mobile app sandboxes provide isolation and do not support spawning
      // chmod (notably iOS). Desktop profiles need explicit POSIX permissions.
      if (Platform.isMacOS || Platform.isLinux) {
        final permissions = await Process.run('chmod', [
          '700',
          file.parent.path,
        ]);
        if (permissions.exitCode != 0) {
          throw StateError('Could not protect source directory.');
        }
      }
      if (await FileSystemEntity.type(temp.path, followLinks: false) ==
          FileSystemEntityType.link) {
        await temp.delete();
      }
      await temp.create();
      if (Platform.isMacOS || Platform.isLinux) {
        final permissions = await Process.run('chmod', ['600', temp.path]);
        if (permissions.exitCode != 0) {
          throw StateError('Could not protect source data.');
        }
      }
      await temp.writeAsString(contents, flush: true);
      await temp.rename(file.path);
      _saveError = null;
      if (automatic && !appdata.restoring) DataSync().onDataChanged();
    });
    // JS saveData is synchronous. Observe failures even when its caller cannot
    // await them; headless's final flush still reports a persistence failure.
    _pendingSave = write.catchError((Object e) {
      _saveError = e;
    });
    return write;
  }

  Future<bool>? _reLoginAttempt;
  DateTime? _reLoginFailedAt;

  /// After a failed re-login, further expired requests do not log in again for
  /// this long, so a changed password cannot turn into a stream of logins.
  static const reLoginCooldown = Duration(seconds: 30);

  /// Requests that expire at the same time share one login.
  Future<bool> reLogin() {
    final running = _reLoginAttempt;
    if (running != null) return running;
    final failedAt = _reLoginFailedAt;
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < reLoginCooldown) {
      return Future<bool>.value(false);
    }
    return _reLoginAttempt = _doReLogin().whenComplete(() {
      _reLoginAttempt = null;
    });
  }

  Future<bool> _doReLogin() async {
    final accountData = data["account"];
    final login = account?.login;
    // Cookie and webview logins keep no password ("ok").
    if (login == null || accountData is! List || accountData.length < 2) {
      return false;
    }
    var res = await login(accountData[0], accountData[1]);
    if (res.error) {
      _reLoginFailedAt = DateTime.now();
      Log.error("Failed to re-login", res.errorMessage ?? "Error");
    } else {
      _reLoginFailedAt = null;
    }
    return !res.error;
  }

  /// Get settings dynamically from JavaScript source.
  /// This allows sources to use getters for dynamic settings that can change at runtime.
  Map<String, Map<String, dynamic>>? getSettingsDynamic() {
    try {
      var value = JsEngine().runCode("ComicSource.sources.$key.settings");
      if (value is Map) {
        var newMap = <String, Map<String, dynamic>>{};
        for (var e in value.entries) {
          if (e.key is! String) {
            continue;
          }
          if (e.value is! Map) {
            // Some scripts overwrite a whole setting with a plain value. The
            // definition read when the script was loaded still applies.
            final loaded = settings?[e.key];
            if (loaded != null) newMap[e.key] = loaded;
            continue;
          }
          var v = <String, dynamic>{};
          for (var e2 in e.value.entries) {
            if (e2.key is! String) {
              continue;
            }
            var v2 = e2.value;
            if (v2 is JSInvokable) {
              v2 = JSAutoFreeFunction(v2);
            }
            v[e2.key] = v2;
          }
          newMap[e.key] = v;
        }
        return newMap;
      }
      return null;
    } catch (e) {
      Log.error("ComicSource", "Failed to get dynamic settings: $e");
      return settings;
    }
  }

  ComicSource(
    this.name,
    this.key,
    this.account,
    this.categoryData,
    this.categoryComicsData,
    this.favoriteData,
    this.explorePages,
    this.searchPageData,
    this.settings,
    this.loadComicInfo,
    this.loadComicThumbnail,
    this.loadComicPages,
    this.getImageLoadingConfig,
    this.getThumbnailLoadingConfig,
    this.filePath,
    this.url,
    this.version,
    this.commentsLoader,
    this.sendCommentFunc,
    this.chapterCommentsLoader,
    this.sendChapterCommentFunc,
    this.likeOrUnlikeComic,
    this.voteCommentFunc,
    this.likeCommentFunc,
    this.idMatcher,
    this.translations,
    this.handleClickTagEvent,
    this.onTagSuggestionSelected,
    this.linkHandler,
    this.enableTagsSuggestions,
    this.enableTagsTranslate,
    this.starRatingFunc,
    this.archiveDownloader,
    this._hasInitHook,
  );

  /// A source implemented in Dart instead of a JavaScript file, such as a
  /// remote library (OPDS, Komga, Kavita). It is managed by the app itself,
  /// so it has no script file, update URL, comments or account flow.
  ComicSource.builtin({
    required this.name,
    required this.key,
    required this.version,
    this.categoryData,
    this.categoryComicsData,
    this.explorePages = const [],
    this.searchPageData,
    required this.loadComicInfo,
    required this.loadComicPages,
    this.getImageLoadingConfig,
    this.getThumbnailLoadingConfig,
    this.imageBytesLoader,
    this.linkHandler,
    this.translations,
  }) : account = null,
       favoriteData = null,
       settings = null,
       loadComicThumbnail = null,
       filePath = '$builtinPathPrefix$key',
       url = '',
       commentsLoader = null,
       sendCommentFunc = null,
       chapterCommentsLoader = null,
       sendChapterCommentFunc = null,
       likeOrUnlikeComic = null,
       voteCommentFunc = null,
       likeCommentFunc = null,
       idMatcher = null,
       handleClickTagEvent = null,
       onTagSuggestionSelected = null,
       enableTagsSuggestions = false,
       enableTagsTranslate = false,
       starRatingFunc = null,
       archiveDownloader = null,
       _hasInitHook = false;

  static const builtinPathPrefix = 'builtin:';

  /// Whether the app created this source in Dart. Built-in sources are
  /// configured on their own settings page and never edited as files.
  bool get isBuiltin => filePath.startsWith(builtinPathPrefix);

  /// Loads an image whose bytes cannot be fetched with a plain HTTP request,
  /// for example a page inside a remote archive. When set, it replaces the
  /// HTTP request for comic images (reader and downloads).
  ComicImageBytesLoader? imageBytesLoader;
}

/// Loads image bytes directly (built-in sources such as remote libraries).
/// [cancelToken] is cancelled when the download or reader no longer needs
/// the image.
typedef ComicImageBytesLoader =
    Future<Uint8List> Function(
      String imageKey,
      String comicId,
      String epId, {
      CancelToken? cancelToken,
    });

class AccountConfig {
  final LoginFunction? login;

  final String? loginWebsite;

  final String? registerWebsite;

  final void Function() logout;

  final List<AccountInfoItem> infoItems;

  final bool Function(String url, String title)? checkLoginStatus;

  final void Function()? onLoginWithWebviewSuccess;

  final List<String>? cookieFields;

  final Future<bool> Function(List<String>)? validateCookies;

  final Future<void> Function()? logoutAsync;
  final Future<bool> Function()? validateSession;
  final Future<void> Function()? waitForIdle;

  const AccountConfig(
    this.login,
    this.loginWebsite,
    this.registerWebsite,
    this.logout,
    this.checkLoginStatus,
    this.onLoginWithWebviewSuccess,
    this.cookieFields,
    this.validateCookies, {
    this.logoutAsync,
    this.validateSession,
    this.waitForIdle,
  }) : infoItems = const [];
}

class AccountInfoItem {
  final String title;
  final String Function()? data;
  final void Function()? onTap;
  final WidgetBuilder? builder;

  AccountInfoItem({required this.title, this.data, this.onTap, this.builder});
}

class LoadImageRequest {
  String url;

  Map<String, String> headers;

  LoadImageRequest(this.url, this.headers);
}

class ExplorePageData {
  final String title;

  final ExplorePageType type;

  final ComicListBuilder? loadPage;

  final ComicListBuilderWithNext? loadNext;

  final Future<Res<List<ExplorePagePart>>> Function()? loadMultiPart;

  /// return a `List` contains `List<Comic>` or `ExplorePagePart`
  final Future<Res<List<Object>>> Function(int index)? loadMixed;

  ExplorePageData(
    this.title,
    this.type,
    this.loadPage,
    this.loadNext,
    this.loadMultiPart,
    this.loadMixed,
  );
}

class ExplorePagePart {
  final String title;

  final List<Comic> comics;

  /// If this is not null, the [ExplorePagePart] will show a button to jump to new page.
  ///
  /// Value of this field should match the following format:
  ///   - search:keyword
  ///   - category:categoryName
  ///
  /// End with `@`+`param` if the category has a parameter.
  final PageJumpTarget? viewMore;

  const ExplorePagePart(this.title, this.comics, this.viewMore);
}

enum ExplorePageType {
  multiPageComicList,
  singlePageWithMultiPart,
  mixed,
  override,
}

typedef SearchFunction =
    Future<Res<List<Comic>>> Function(
      String keyword,
      int page,
      List<String> searchOption,
    );

typedef SearchNextFunction =
    Future<Res<List<Comic>>> Function(
      String keyword,
      String? next,
      List<String> searchOption,
    );

class SearchPageData {
  /// If this is not null, the default value of search options will be first element.
  final List<SearchOptions>? searchOptions;

  final SearchFunction? loadPage;

  final SearchNextFunction? loadNext;

  const SearchPageData(this.searchOptions, this.loadPage, this.loadNext);
}

class SearchOptions {
  final LinkedHashMap<String, String> options;

  final String label;

  final String type;

  final String? defaultVal;

  const SearchOptions(this.options, this.label, this.type, this.defaultVal);

  /// A multi-select value is a JSON list, and none selected is valid. The
  /// other types always have one value selected.
  String get defaultValue =>
      defaultVal ??
      (type == 'multi-select' ? '[]' : options.keys.firstOrNull ?? "");
}

typedef CategoryComicsLoader =
    Future<Res<List<Comic>>> Function(
      String category,
      String? param,
      List<String> options,
      int page,
    );

typedef CategoryOptionsLoader =
    Future<Res<List<CategoryComicsOptions>>> Function(
      String category,
      String? param,
    );

class CategoryComicsData {
  /// options
  final List<CategoryComicsOptions>? options;

  final CategoryOptionsLoader? optionsLoader;

  /// [category] is the one clicked by the user on the category page.
  ///
  /// if [BaseCategoryPart.categoryParams] is not null, [param] will be not null.
  ///
  /// [Res.subData] should be maxPage or null if there is no limit.
  final CategoryComicsLoader load;

  final RankingData? rankingData;

  const CategoryComicsData({
    this.options,
    this.optionsLoader,
    required this.load,
    this.rankingData,
  });
}

class RankingData {
  final Map<String, String> options;

  final Future<Res<List<Comic>>> Function(String option, int page)? load;

  final Future<Res<List<Comic>>> Function(String option, String? next)?
  loadWithNext;

  const RankingData(this.options, this.load, this.loadWithNext);
}

class CategoryComicsOptions {
  // The label will not be displayed if it is empty.
  final String label;

  /// Use a [LinkedHashMap] to describe an option list.
  /// key is for loading comics, value is the name displayed on screen.
  /// Default value will be the first of the Map.
  final LinkedHashMap<String, String> options;

  /// If [notShowWhen] contains category's name, the option will not be shown.
  final List<String> notShowWhen;

  final List<String>? showWhen;

  const CategoryComicsOptions(
    this.label,
    this.options,
    this.notShowWhen,
    this.showWhen,
  );
}

class LinkHandler {
  final List<String> domains;

  final String? Function(String url) linkToId;

  const LinkHandler(this.domains, this.linkToId);
}

class ArchiveDownloader {
  final Future<Res<List<ArchiveInfo>>> Function(String cid) getArchives;

  final Future<Res<String>> Function(String cid, String aid) getDownloadUrl;

  const ArchiveDownloader(this.getArchives, this.getDownloadUrl);
}
