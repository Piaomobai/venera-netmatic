import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show ChangeNotifier;
import 'package:sqlite3/sqlite3.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/data_recovery.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/image_provider/image_favorites_provider.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/utils/channel.dart';
import 'package:venera_netmatic/utils/ext.dart';
import 'package:venera_netmatic/utils/translations.dart';

import 'app.dart';
import 'consts.dart';

part "image_favorites.dart";

typedef HistoryType = ComicType;

abstract mixin class HistoryMixin {
  String get title;

  String? get subTitle;

  String get cover;

  String get id;

  int? get maxPage => null;

  HistoryType get historyType;
}

class History implements Comic {
  HistoryType type;

  DateTime time;

  @override
  String title;

  @override
  String subtitle;

  @override
  String cover;

  /// index of chapters. 1-based.
  int ep;

  /// index of pages. 1-based.
  int page;

  /// index of chapter groups. 1-based.
  /// If [group] is not null, [ep] is the index of chapter in the group.
  int? group;

  @override
  String id;

  /// readEpisode is a set of episode numbers that have been read.
  /// For normal chapters, it is a set of chapter numbers.
  /// For grouped chapters, it is a set of strings in the format of "group_number-chapter_number".
  /// 1-based.
  Set<String> readEpisode;

  @override
  int? maxPage;

  History.fromModel(
      {required HistoryMixin model,
      required this.ep,
      required this.page,
      this.group,
      Set<String>? readChapters,
      DateTime? time})
      : type = model.historyType,
        title = model.title,
        subtitle = model.subTitle ?? '',
        cover = model.cover,
        id = model.id,
        readEpisode = readChapters ?? <String>{},
        time = time ?? DateTime.now();

  History.fromMap(Map<String, dynamic> map)
      : type = HistoryType(map["type"]),
        time = DateTime.fromMillisecondsSinceEpoch(map["time"]),
        title = map["title"],
        subtitle = map["subtitle"],
        cover = map["cover"],
        ep = map["ep"],
        page = map["page"],
        id = map["id"],
        readEpisode = Set<String>.from(
            (map["readEpisode"] as List<dynamic>?)?.toSet() ??
                const <String>{}),
        maxPage = map["max_page"];

  @override
  String toString() {
    return 'History{type: $type, time: $time, title: $title, subtitle: $subtitle, cover: $cover, ep: $ep, page: $page, id: $id}';
  }

  History.fromRow(Row row)
      : type = HistoryType(row["type"]),
        time = DateTime.fromMillisecondsSinceEpoch(row["time"]),
        title = row["title"],
        subtitle = row["subtitle"],
        cover = row["cover"],
        ep = row["ep"],
        page = row["page"],
        id = row["id"],
        readEpisode = Set<String>.from((row["readEpisode"] as String)
            .split(',')
            .where((element) => element != "")),
        maxPage = row["max_page"],
        group = row["chapter_group"];

  @override
  bool operator ==(Object other) {
    return other is History && type == other.type && id == other.id;
  }

  @override
  int get hashCode => Object.hash(id, type);

  @override
  String get description {
    var res = "";
    if (group != null){
      res += "${"Group @group".tlParams({
        "group": group!,
      })} - ";
    }
    if (ep >= 1) {
      res += "Chapter @ep".tlParams({
        "ep": ep,
      });
    }
    if (page >= 1) {
      if (ep >= 1) {
        res += " - ";
      }
      res += "Page @page".tlParams({
        "page": page,
      });
    }
    return res;
  }

  @override
  String? get favoriteId => null;

  @override
  String? get language => null;

  @override
  String get sourceKey => type == ComicType.local
      ? 'local'
      : type.comicSource?.key ?? "Unknown:${type.value}";

  @override
  double? get stars => null;

  @override
  List<String>? get tags => null;

  @override
  Map<String, dynamic> toJson() {
    throw UnimplementedError();
  }
}

class HistoryManager with ChangeNotifier {
  static HistoryManager? cache;

  HistoryManager.create();

  factory HistoryManager() =>
      cache == null ? (cache = HistoryManager.create()) : cache!;

  /// Where the database is, for isolates that open it themselves.
  late DatabaseLocation location;

  late Database _db;

  int _generation = 0;

  int get length => _db.select("select count(*) from history;").first[0] as int;

  /// Cache of history keys (`<type>:<id>`). Improve the performance of find operation.
  Map<String, bool>? _cachedHistoryIds;

  /// Cache records recently modified by the app. Improve the performance of listeners.
  final cachedHistories = <String, History>{};

  static String _cacheKey(String id, ComicType type) => '${type.value}:$id';

  bool isInitialized = false;

  Future<void> init() async {
    if (isInitialized) {
      return;
    }
    _generation++;
    _cachedHistoryIds = null;
    cachedHistories.clear();
    final opened = openUserDatabase(
      "${App.dataPath}/history.db",
      columns: const {
        'history': {
          'id',
          'title',
          'subtitle',
          'cover',
          'time',
          'type',
          'ep',
          'page',
          'readEpisode',
          'max_page',
        },
        'image_favorites': {'id', 'title', 'source_key', 'image_favorites_ep'},
      },
      prepare: _prepare,
    );
    _db = opened.db;
    location = opened.location;

    notifyListeners();
    ImageFavoriteManager().init();
    isInitialized = true;
  }

  static void _prepare(Database db) {
    try {
      db.execute('PRAGMA journal_mode = WAL;');
    } catch (_) {}
    db.execute("""
        create table if not exists history  (
          id text,
          title text,
          subtitle text,
          cover text,
          time int,
          type int,
          ep int,
          page int,
          readEpisode text,
          max_page int,
          chapter_group int,
          primary key (id, type)
        );
      """);

    var columns = db.select("PRAGMA table_info(history);");
    if (!columns.any((element) => element["name"] == "chapter_group")) {
      db.execute("alter table history add column chapter_group int;");
      columns = db.select("PRAGMA table_info(history);");
    }
    final typeCol = columns.where((c) => c["name"] == "type").firstOrNull;
    if (typeCol != null && (typeCol["pk"] as int? ?? 0) == 0) {
      db.execute("BEGIN IMMEDIATE;");
      try {
        db.execute("drop table if exists history_new;");
        db.execute("""
          create table history_new (
            id text,
            title text,
            subtitle text,
            cover text,
            time int,
            type int,
            ep int,
            page int,
            readEpisode text,
            max_page int,
            chapter_group int,
            primary key (id, type)
          );
        """);
        db.execute("""
          insert or replace into history_new (id, title, subtitle, cover, time, type, ep, page, readEpisode, max_page, chapter_group)
          select id, title, subtitle, cover, time, coalesce(type, 0), ep, page, readEpisode, max_page, chapter_group from history;
        """);
        db.execute("drop table history;");
        db.execute("alter table history_new rename to history;");
        db.execute("COMMIT;");
      } catch (_) {
        db.execute("ROLLBACK;");
        rethrow;
      }
    }
  }

  static const _insertHistorySql = """
        insert or replace into history (id, title, subtitle, cover, time, type, ep, page, readEpisode, max_page, chapter_group)
        values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      """;

  static Future<void> _addHistoryAsync(
    DatabaseLocation location,
    History newItem,
  ) {
    return Isolate.run(() {
      final db = location.open();
      try {
        db.execute('PRAGMA busy_timeout = 5000;');
        db.execute(_insertHistorySql, [
          newItem.id,
          newItem.title,
          newItem.subtitle,
          newItem.cover,
          newItem.time.millisecondsSinceEpoch,
          newItem.type.value,
          newItem.ep,
          newItem.page,
          newItem.readEpisode.join(','),
          newItem.maxPage,
          newItem.group
        ]);
      } finally {
        db.dispose();
      }
    });
  }

  final _progress = <String, ({History item, Timer timer})>{};
  Future<void> _writes = Future.value();
  Object? _writeError;

  /// Coalesce updates per comic. The manager owns the timers so backups,
  /// app backgrounding and reader disposal can all drain the same queue.
  void scheduleProgress(History item) {
    final key = _cacheKey(item.id, item.type);
    _progress.remove(key)?.timer.cancel();
    final timer = Timer(const Duration(seconds: 1), () {
      final pending = _progress.remove(key);
      if (pending != null) addHistoryAsync(pending.item);
    });
    _progress[key] = (item: item, timer: timer);
  }

  Future<void> flushProgress() async {
    do {
      for (final update in _progress.values.toList()) {
        update.timer.cancel();
        addHistoryAsync(update.item);
      }
      _progress.clear();
      final pending = _writes;
      await pending;
      if (identical(pending, _writes) && _progress.isEmpty) break;
    } while (true);
    if (_writeError != null) throw StateError('Could not save reading progress');
  }

  Future<void> addHistoryAsync(History newItem) {
    final gen = _generation;
    final write = _writes.then((_) async {
      if (!isInitialized || gen != _generation) return;
      await _addHistoryAsync(location, newItem);
      _writeError = null;
      _recordWrite(newItem, gen);
    });
    _writes = write.catchError((Object error, StackTrace stack) {
      _writeError = error;
      Log.error('History', error, stack);
    });
    return write;
  }

  void _recordWrite(History newItem, int gen) {
    if (!isInitialized || gen != _generation) return;
    final key = _cacheKey(newItem.id, newItem.type);
    if (_cachedHistoryIds == null) {
      updateCache();
    } else {
      _cachedHistoryIds![key] = true;
    }
    cachedHistories[key] = newItem;
    if (cachedHistories.length > 10) {
      cachedHistories.remove(cachedHistories.keys.first);
    }
    notifyListeners();
  }

  /// add history. if exists, update time.
  ///
  /// This function would be called when user start reading.
  void addHistory(History newItem) {
    _db.execute(_insertHistorySql, [
      newItem.id,
      newItem.title,
      newItem.subtitle,
      newItem.cover,
      newItem.time.millisecondsSinceEpoch,
      newItem.type.value,
      newItem.ep,
      newItem.page,
      newItem.readEpisode.join(','),
      newItem.maxPage,
      newItem.group
    ]);
    _recordWrite(newItem, _generation);
  }

  void _cancelPendingProgress([String? key]) {
    if (key != null) {
      _progress.remove(key)?.timer.cancel();
      return;
    }
    for (final update in _progress.values) {
      update.timer.cancel();
    }
    _progress.clear();
  }

  void clearHistory() {
    _cancelPendingProgress();
    _db.execute("delete from history;");
    updateCache();
    notifyListeners();
  }

void clearUnfavoritedHistory() {
  _db.execute('BEGIN TRANSACTION;');
  try {
    final idAndTypes = _db.select("""
      select id, type from history;
    """);
    for (var element in idAndTypes) {
      final id = element["id"] as String;
      final type = ComicType(element["type"] as int);
      if (!LocalFavoritesManager().isExist(id, type)) {
        _db.execute("""
          delete from history
          where id == ? and type == ?;
        """, [id, type.value]);
      }
    }
    _db.execute('COMMIT;');
  } catch (e) {
    _db.execute('ROLLBACK;');
    rethrow;
  }
  updateCache();
  notifyListeners();
}

  void remove(String id, ComicType type) async {
    _cancelPendingProgress(_cacheKey(id, type));
    _db.execute("""
      delete from history
      where id == ? and type == ?;
    """, [id, type.value]);
    updateCache();
    notifyListeners();
  }

  void updateCache() {
    _cachedHistoryIds = {};
    var res = _db.select("""
        select id, type from history;
      """);
    for (var element in res) {
      final id = element["id"] as String;
      final type = ComicType((element["type"] as num?)?.toInt() ?? 0);
      _cachedHistoryIds![_cacheKey(id, type)] = true;
    }
    for (var key in cachedHistories.keys.toList()) {
      if (!_cachedHistoryIds!.containsKey(key)) {
        cachedHistories.remove(key);
      }
    }
  }

  History? find(String id, ComicType type) {
    if (_cachedHistoryIds == null) {
      updateCache();
    }
    final key = _cacheKey(id, type);
    if (!_cachedHistoryIds!.containsKey(key)) {
      return null;
    }
    if (cachedHistories.containsKey(key)) {
      return cachedHistories[key];
    }

    var res = _db.select("""
      select * from history
      where id == ? and type == ?;
    """, [id, type.value]);
    if (res.isEmpty) {
      return null;
    }
    return History.fromRow(res.first);
  }

  List<History> getAll() {
    var res = _db.select("""
      select * from history
      order by time DESC;
    """);
    return res.map((element) => History.fromRow(element)).toList();
  }

  /// 获取最近阅读的漫画
  List<History> getRecent() {
    var res = _db.select("""
      select * from history
      order by time DESC
      limit 20;
    """);
    return res.map((element) => History.fromRow(element)).toList();
  }

  /// 获取历史记录的数量
  int count() {
    var res = _db.select("""
      select count(*) from history;
    """);
    return res.first[0] as int;
  }

  void close() {
    for (final update in _progress.values) {
      update.timer.cancel();
    }
    _progress.clear();
    _generation++;
    final wasInitialized = isInitialized;
    isInitialized = false;
    _cachedHistoryIds = null;
    cachedHistories.clear();
    if (wasInitialized) {
      _db.dispose();
    }
  }

  Future<void> closeAsync() async {
    await flushProgress();
    close();
  }

  void batchDeleteHistories(List<ComicID> histories) {
    if (histories.isEmpty) return;
    for (final history in histories) {
      _cancelPendingProgress(_cacheKey(history.id, history.type));
    }
    _db.execute('BEGIN TRANSACTION;');
    try {
      for (var history in histories) {
        _db.execute("""
          delete from history
          where id == ? and type == ?;
        """, [history.id, history.type.value]);
      }
      _db.execute('COMMIT;');
    } catch (e) {
      _db.execute('ROLLBACK;');
      rethrow;
    }
    updateCache();
    notifyListeners();
  }

  /// Refresh history info from comic source.
  /// Fetches the latest cover, title and subtitle from the source.
  /// Keeps the reading progress (ep, page, etc.).
  Future<bool> refreshHistoryInfo(History history) async {
    if (history.sourceKey == 'local') {
      // Local comics don't need refresh
      return false;
    }

    return await _refreshSingleHistory(history);
  }

  /// Internal method to refresh a single history
  /// Retries up to 3 times on failure with 2 second delay between retries
  Future<bool> _refreshSingleHistory(History history) async {
    var comicSource = ComicSource.find(history.sourceKey);
    if (comicSource == null || comicSource.loadComicInfo == null) {
      return false;
    }

    int retries = 3;
    while (true) {
      try {
        var res = await comicSource.loadComicInfo!(history.id);
        if (res.error) {
          await Future.delayed(const Duration(seconds: 2));
          retries--;
          if (retries == 0) {
            return false;
          }
          continue;
        }

        var comicDetails = res.data;
        // The comic may have been read or removed while the source answered.
        final current = find(history.id, history.type);
        if (current == null) return false;
        history = current;
        // Update history info while keeping reading progress
        var updatedHistory = History.fromMap({
          'type': history.type.value,
          'time': history.time.millisecondsSinceEpoch,
          'title': comicDetails.title,
          'subtitle': comicDetails.subTitle ?? '',
          'cover': comicDetails.cover,
          'ep': history.ep,
          'page': history.page,
          'id': history.id,
          'readEpisode': history.readEpisode.toList(),
          'max_page': history.maxPage,
        });
        updatedHistory.group = history.group;

        addHistory(updatedHistory);
        return true;
      } catch (e, s) {
        Log.error("History", "Exception while refreshing history info: $e\n$s");
        await Future.delayed(const Duration(seconds: 2));
        retries--;
        if (retries == 0) {
          return false;
        }
      }
    }
  }

  /// Refresh all histories from comic sources.
  /// Returns a stream with progress updates.
  /// From e0ea449c.
  Stream<RefreshProgress> refreshAllHistoriesStream() {
    // Cancelling the subscription stops the refresh, not only its reporting.
    var cancelled = false;
    var controller = StreamController<RefreshProgress>(
      onCancel: () => cancelled = true,
    );
    _refreshAllHistoriesBase(controller, () => cancelled);
    return controller.stream;
  }

  void _refreshAllHistoriesBase(
    StreamController<RefreshProgress> controller,
    bool Function() isCancelled,
  ) async {
    var histories = getAll();
    int total = histories.length;
    int current = 0;
    int success = 0;
    int failed = 0;
    int skipped = 0;

    controller.add(RefreshProgress(total, current, success, failed, skipped));

    var historiesToRefresh = <History>[];
    for (var history in histories) {
      if (history.sourceKey == 'local') {
        skipped++;
        current++;
        controller.add(RefreshProgress(total, current, success, failed, skipped));
        continue;
      }
      historiesToRefresh.add(history);
    }

    total = historiesToRefresh.length;
    current = 0;
    controller.add(RefreshProgress(total, current, success, failed, skipped));

    var channel = Channel<History>(10);

    () async {
      var c = 0;
      for (var history in historiesToRefresh) {
        if (isCancelled()) break;
        await channel.push(history);
        c++;
        if (c % 5 == 0) {
          var delay = c % 100 + 1;
          if (delay > 10) {
            delay = 10;
          }
          await Future.delayed(Duration(seconds: delay));
        }
      }
      channel.close();
    }();

    var updateFutures = <Future>[];
    for (var i = 0; i < 5; i++) {
      var f = () async {
        while (true) {
          var history = await channel.pop();
          if (history == null) {
            break;
          }
          // Drain what is queued so the producer is not left waiting.
          if (isCancelled()) continue;
          var result = await _refreshSingleHistory(history);
          current++;
          if (result) {
            success++;
          } else {
            failed++;
          }
          controller.add(
            RefreshProgress(total, current, success, failed, skipped),
          );
        }
      }();
      updateFutures.add(f);
    }

    await Future.wait(updateFutures);

    notifyListeners();
    controller.close();
  }
}

class RefreshProgress {
  final int total;
  final int current;
  final int success;
  final int failed;
  final int skipped;

  RefreshProgress(
    this.total,
    this.current,
    this.success,
    this.failed,
    this.skipped,
  );
}
