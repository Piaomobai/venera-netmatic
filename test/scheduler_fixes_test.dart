import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/follow_updates.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/foundation/scheduler/cron.dart';
import 'package:venera_netmatic/foundation/scheduler/engine.dart';
import 'package:venera_netmatic/foundation/scheduler/schedule.dart';
import 'package:venera_netmatic/foundation/scheduler/source_failure_guard.dart';
import 'package:venera_netmatic/foundation/scheduler/store.dart';
import 'package:venera_netmatic/foundation/scheduler/task.dart';
import 'package:venera_netmatic/foundation/scheduler/tasks/incremental_download.dart';
import 'package:venera_netmatic/foundation/scheduler/tasks/ranking_monitor.dart';
import 'package:venera_netmatic/init.dart';
import 'package:venera_netmatic/pages/scheduler/task_editor_page.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';
import 'package:venera_netmatic/utils/translations.dart';

class _Source implements ComicSource {
  _Source(this.key);

  @override
  final String key;
  @override
  String get name => key;

  final calls = <String>[];

  /// Error returned by every request, or null to succeed.
  String? error;

  /// Completed by the test to let a request return.
  Completer<void>? gate;

  @override
  LoadComicFunc get loadComicInfo => (id) async {
    calls.add(id);
    await gate?.future;
    if (error != null) return Res.error(error!);
    return Res(
      ComicDetails.fromJson({
        'title': id,
        'cover': '',
        'tags': <String, dynamic>{},
        'comicId': id,
        'sourceKey': key,
      }),
    );
  };

  @override
  CategoryData get categoryData => CategoryData(
    title: name,
    categories: const [],
    enableRankingPage: true,
    key: key,
  );

  @override
  CategoryComicsData get categoryComicsData => CategoryComicsData(
    load: (_, _, _, _) async => const Res([]),
    rankingData: RankingData(
      {'day': 'Day', 'week': 'Week'},
      (option, _) async {
        calls.add(option);
        return error == null ? const Res([]) : Res.error(error!);
      },
      null,
    ),
  );

  @override
  Future<void> ensureInitialized() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Runner extends SchedulableRunner {
  int runCount = 0;
  bool fail = false;
  Completer<void>? gate;

  @override
  String get typeKey => 'recorder';
  @override
  String get displayName => 'Recorder';
  @override
  String get description => 'Test runner';
  @override
  Map<String, dynamic> defaultConfig() => const {};

  @override
  Future<TaskRunOutcome> run(TaskRunContext context) async {
    runCount++;
    if (gate != null) await context.wait(gate!.future);
    if (fail) throw StateError('failed');
    return const TaskRunOutcome(success: true);
  }
}

TaskDefinition _task({
  ScheduleSpec? schedule,
  Map<String, dynamic> config = const {},
  String typeKey = 'recorder',
  Map<String, dynamic>? lastSummary,
}) => TaskDefinition(
  id: 'task',
  typeKey: typeKey,
  name: 'task',
  schedule:
      schedule ?? ScheduleSpec.everyInterval(const Duration(minutes: 30)),
  config: config,
  createdAt: DateTime(2026),
  lastSummary: lastSummary,
);

TaskRunContext _context(TaskDefinition task, {bool Function()? isCancelled}) =>
    TaskRunContext(
      task: task,
      log: (_) {},
      isCancelled: isCancelled ?? () => false,
      reportProgress: ({progress, message}) {},
    );

void main() {
  final store = SchedulerStore();
  final engine = SchedulerEngine();
  late Directory root;
  var databases = 0;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('scheduler-fixes-');
    App.dataPath = App.cachePath = root.path;
    App.isHeadless = true;
    App.isInitialized = true;
    Log.isMuted = true;
    AppTranslation.translations = {'zh_CN': {}, 'zh_TW': {}};
    await appdata.init();
    await LocalManager().openLibrary();
    LocalManager().autoStartDownloads = false;
    await LocalFavoritesManager().init();
  });

  tearDownAll(() async {
    engine.close();
    store.close();
    LocalManager().dispose();
    LocalFavoritesManager().close();
    await root.delete(recursive: true);
  });

  Future<_Runner> start({bool startTimer = false}) async {
    TaskRunnerRegistry.clear();
    final runner = _Runner();
    TaskRunnerRegistry.register(runner);
    engine.close();
    await engine.init(
      databasePath: '${root.path}/scheduler_${databases++}.db',
      startTimer: startTimer,
    );
    return runner;
  }

  TaskDefinition create([ScheduleSpec? schedule]) => engine.createTask(
    typeKey: 'recorder',
    name: 'task',
    schedule:
        schedule ?? ScheduleSpec.everyInterval(const Duration(minutes: 30)),
  )!;

  void makeDue(String id) => engine.updateTask(
    engine
        .findTask(id)!
        .copyWith(
          nextRunAt: DateTime.now().subtract(const Duration(minutes: 1)),
        ),
  );

  String favourites(String folder, _Source source, int count) {
    ComicSourceManager().add(source);
    final manager = LocalFavoritesManager();
    manager.createFolder(folder);
    for (var i = 0; i < count; i++) {
      manager.addComic(
        folder,
        FavoriteItem(
          id: '${source.key}-$i',
          name: '$i',
          coverPath: '',
          author: '',
          type: ComicType(source.key.hashCode),
          tags: const [],
        ),
      );
    }
    manager.prepareTableForFollowUpdates(folder, false);
    return folder;
  }

  test('a rate limited ranking scan cools the source down for everyone', () async {
    final throttle = SourceRequestThrottle.instance..resetForTesting();
    addTearDown(throttle.resetForTesting);
    final ranking = RankingData(
      const {'day': 'Day'},
      (option, page) async => const Res.error('HTTP 429'),
      null,
    );
    final scan = await RankingMonitorRunner.scanOption(
      ranking,
      'day',
      3,
      sourceKey: 'limited',
    );
    expect(scan.error, contains('429'));
    expect(throttle.cooldownRemaining('limited'), greaterThan(Duration.zero));
  });

  test('a damaged scheduler database is set aside', () async {
    final directory = await Directory.systemTemp.createTemp('scheduler-db-');
    addTearDown(() => directory.delete(recursive: true));
    final path = '${directory.path}/scheduler.db';
    File(path).writeAsStringSync('this is not a database ' * 100);
    final store = SchedulerStore();
    addTearDown(store.close);
    store.open(path);
    expect(store.loadTasks(), isEmpty);
    expect(File('$path.corrupt').existsSync(), isTrue);
  });

  group('schedules', () {
    test('next run is never in the past around a clock change', () {
      // Meaningful in a zone with daylight saving, e.g.
      // TZ=America/New_York flutter test test/scheduler_fixes_test.dart
      var checked = DateTime.utc(2027);
      while (checked.year == 2027) {
        final after = checked.add(const Duration(hours: 1));
        if (checked.toLocal().timeZoneOffset !=
            after.toLocal().timeZoneOffset) {
          for (var minute = -180; minute <= 180; minute += 7) {
            final now = after.add(Duration(minutes: minute)).toLocal();
            for (final expression in ['* * * * *', '*/30 * * * *']) {
              final next = CronExpression.parse(expression).next(now)!;
              expect(next.isAfter(now), isTrue, reason: '$expression $now');
            }
            final next = _task().computeNextRun(now);
            expect(next.difference(now).inMinutes, inInclusiveRange(29, 30));
          }
        }
        checked = after;
      }
    });

    test('a cron slot in the skipped hour runs once the clocks jump', () {
      // Meaningful in a zone with daylight saving, like the test above.
      var checked = DateTime.utc(2027);
      while (checked.year == 2027) {
        final after = checked.add(const Duration(minutes: 30));
        final gap =
            after.toLocal().timeZoneOffset - checked.toLocal().timeZoneOffset;
        if (gap > Duration.zero) {
          final wall = checked.add(checked.toLocal().timeZoneOffset);
          final skippedHour = (wall.hour + (wall.minute + 30) ~/ 60) % 24;
          final next = CronExpression.parse(
            '15 $skippedHour * * *',
          ).next(after.toLocal().subtract(const Duration(hours: 3)))!;
          expect(next.toUtc(), after);
        }
        checked = after;
      }
    });

    test('a step day-of-month narrows a weekday like Vixie cron', () {
      final cron = CronExpression.parse('0 0 */2 * MON');
      // 2027-03-01 is a Monday and an odd day; the 3rd is a Wednesday, the
      // 8th an even Monday, the 15th an odd Monday.
      expect(cron.next(DateTime(2027, 3, 1)), DateTime(2027, 3, 15));
      expect(
        CronExpression.parse('0 0 */2 * *').next(DateTime(2027, 3, 1)),
        DateTime(2027, 3, 3),
      );
    });

    test('cron waits the minimum interval after a run', () {
      final task = _task(schedule: ScheduleSpec.cron('* * * * *'));
      final now = DateTime(2027, 3, 1, 10, 0, 30);
      expect(
        task.computeNextRun(now, afterRun: true),
        DateTime(2027, 3, 1, 10, 5),
      );
      expect(task.computeNextRun(now), DateTime(2027, 3, 1, 10, 1));
    });

    test('a spent retry budget is renewed for the next scheduled run', () {
      const retry = TaskRetryPolicy(maxAttempts: 3);
      final now = DateTime(2027);
      bool retries(int failures) =>
          _task()
              .copyWith(retry: retry, consecutiveFailures: failures)
              .computeRetryRun(now) !=
          null;
      expect([for (var i = 1; i <= 6; i++) retries(i)], [
        true, true, false, true, true, false, //
      ]);
    });

    test('a huge or zero retry setting cannot create a tight loop', () {
      final retry = TaskRetryPolicy.fromJson({
        'maxAttempts': 1000000,
        'initialDelaySeconds': -5,
        'backoffMultiplier': 0,
      });
      expect(retry.maxAttempts, 10);
      expect(retry.delayBeforeAttempt(2), const Duration(seconds: 30));
    });

    test('a huge interval is rejected instead of overflowing', () {
      for (final seconds in [1e18, 1e300, 400 * 86400]) {
        final json = {'type': 'interval', 'intervalSeconds': seconds};
        expect(ScheduleSpec.fromJson(json), isNull);
        expect(ScheduleSpec.jsonError(json), isNotNull);
      }
    });
  });

  group('engine', () {
    test('deleting a running task stops it', () async {
      final runner = await start();
      runner.gate = Completer<void>();
      final task = create();
      final run = engine.runNow(task.id);
      engine.deleteTask(task.id);
      expect(engine.isCancelRequested, isTrue);
      await run.timeout(const Duration(seconds: 5));
      expect(engine.isExecuting, isFalse);
    });

    test('stopping a run keeps the cursor and is not a failure', () async {
      final runner = await start();
      runner.gate = Completer<void>();
      final task = create();
      engine.updateTask(task.copyWith(lastSummary: {'nextCursor': 7}));
      final run = engine.runNow(task.id);
      engine.requestCancel();
      await run;
      final stopped = engine.findTask(task.id)!;
      expect(stopped.lastState, TaskRunState.cancelled);
      expect(stopped.consecutiveFailures, 0);
      expect(stopped.lastSummary, {'nextCursor': 7});

      runner
        ..gate = null
        ..fail = true;
      await engine.runNow(task.id);
      expect(engine.findTask(task.id)!.lastSummary, {'nextCursor': 7});
    });

    test('a slot saved while the clock was wrong is rescheduled', () async {
      await start();
      final task = create();
      engine.updateTask(
        task.copyWith(
          nextRunAt: DateTime.now().add(const Duration(days: 400)),
        ),
      );
      await engine.runDueTasks();
      expect(
        engine.findTask(task.id)!.nextRunAt!.difference(DateTime.now()),
        lessThan(const Duration(minutes: 31)),
      );
      // A legitimately distant slot is left alone.
      final monthly = create(
        ScheduleSpec.monthly(dayOfMonth: 31, hour: 0, minute: 0),
      );
      await engine.runDueTasks();
      expect(engine.findTask(monthly.id)!.nextRunAt, monthly.nextRunAt);
    });

    test('run on start skips a task that only just ran', () async {
      await start();
      final task = engine.createTask(
        typeKey: 'recorder',
        name: 'task',
        runOnStart: true,
        schedule: ScheduleSpec.everyInterval(const Duration(hours: 1)),
      )!;
      await engine.runNow(task.id);
      final path = SchedulerStore().path!;
      engine.close();
      await engine.init(databasePath: path, startTimer: false);
      expect(engine.findTask(task.id)!.isDue, isFalse);
    });

    test('a backgrounded mobile app starts no task', () async {
      engine.isBackgrounded = () => true;
      addTearDown(() => engine.isBackgrounded = () => false);
      final runner = await start(startTimer: true);
      makeDue(create().id);
      await Future<void>.delayed(
        SchedulerEngine.initialCheckDelay + const Duration(seconds: 1),
      );
      expect(runner.runCount, 0);
    });

    testWidgets('saving the editor keeps what a run wrote meanwhile', (
      tester,
    ) async {
      late TaskDefinition snapshot;
      late DateTime nextRun;
      await tester.runAsync(() async {
        await start();
        snapshot = create();
      });
      nextRun = DateTime.now().add(const Duration(minutes: 12));
      // What a scheduled run records while the editor is open.
      engine.updateTask(
        snapshot.copyWith(
          lastRunAt: DateTime.now(),
          nextRunAt: nextRun,
          lastState: TaskRunState.success,
          lastSummary: {'nextCursor': 9},
        ),
      );
      tester.view.physicalSize = const Size(1000, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(home: TaskEditorPage(existing: snapshot)),
      );
      await tester.tap(find.byKey(const Key('task-save')));
      await tester.pump();
      final saved = engine.findTask(snapshot.id)!;
      expect(saved.lastSummary, {'nextCursor': 9});
      expect(saved.lastState, TaskRunState.success);
      expect(saved.nextRunAt, nextRun);
    });
  });

  group('failing sources', () {
    test('the guard blocks on a rate limit or repeated failures', () {
      final guard = SourceFailureGuard();
      for (var i = 0; i < 20; i++) {
        expect(guard.failed('a', 'HTTP 404 not found'), isFalse);
      }
      for (var i = 0; i < 4; i++) {
        expect(guard.failed('a', 'Login expired'), isFalse);
      }
      expect(guard.failed('a', 'Login expired'), isTrue);
      expect(guard.rateLimited, isFalse);
      expect(guard.failed('b', 'Invalid status code: 429'), isTrue);
      expect(guard.rateLimited, isTrue);
    });

    Future<TaskRunOutcome> download(
      String folder, {
      bool Function()? isCancelled,
      int? cursor,
    }) => IncrementalDownloadRunner().run(
      _context(
        _task(
          typeKey: 'incrementalDownload',
          config: {'favoriteFolder': folder, 'throttleMs': 0},
          lastSummary: cursor == null ? null : {'nextCursor': cursor},
        ),
        isCancelled: isCancelled,
      ),
    );

    test('a rate limit stops the download run after one request', () async {
      final source = _Source('limited')..error = '429 Too Many Requests';
      final folder = favourites('limited', source, 8);
      final outcome = await download(folder, cursor: 3);
      expect(source.calls, hasLength(1));
      expect(outcome.requestRetry, isFalse);
      // The comics that were not asked about are next.
      expect(outcome.summary!['nextCursor'], 4);
    });

    test('an expired login stops the download run early', () async {
      final source = _Source('expired')..error = 'Login expired';
      final folder = favourites('expired', source, 8);
      final outcome = await download(folder);
      expect(source.calls, hasLength(5));
      expect(outcome.summary!['nextCursor'], 5);
    });

    test('a stopped download run reports where it got to', () async {
      final source = _Source('stopped');
      final folder = favourites('stopped', source, 8);
      try {
        await download(folder, isCancelled: () => source.calls.length == 3);
        fail('not cancelled');
      } on TaskCancelledException catch (e) {
        expect(e.summary!['nextCursor'], 2);
      }
    });

    test('a rate limit stops the ranking scan of that source', () async {
      final source = _Source('ranked')..error = 'HTTP 429';
      ComicSourceManager().add(source);
      final outcome = await RankingMonitorRunner().run(
        _context(
          _task(
            typeKey: 'rankingMonitor',
            config: {
              'sources': ['ranked'],
              'optionsBySource': {
                'ranked': ['day', 'week'],
              },
              'throttleMs': 0,
            },
          ),
        ),
      );
      expect(outcome.success, isFalse);
      expect(source.calls, ['day']);
    });

    test('follow updates neither retries nor keeps asking', () async {
      final source = _Source('followed')..error = '429 Too Many Requests';
      final folder = favourites('followed', source, 40);
      final last = await updateFolder(folder, false).last;
      // At most the requests already in flight on the five workers.
      expect(source.calls.length, lessThanOrEqualTo(5));
      expect(last.errors, 40);
      // The ten-minute background check leaves the source alone.
      source.calls.clear();
      await updateFolder(folder, false).drain<void>();
      expect(source.calls, isEmpty);
    });

    test('cancelling follow updates stops the requests', () async {
      final source = _Source('cancelled')..gate = Completer<void>();
      final folder = favourites('cancelled', source, 40);
      final subscription = updateFolder(folder, true).listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await subscription.cancel();
      final started = source.calls.length;
      source.gate!.complete();
      await Future<void>.delayed(const Duration(seconds: 7));
      expect(source.calls, hasLength(started));
    });
  });

  group('files', () {
    test('unreadable settings are copied before being replaced', () async {
      final directory = await root.createTemp('settings');
      File('${directory.path}/appdata.json').writeAsStringSync('{broken');
      File('${directory.path}/appdata.json.bak').writeAsStringSync('{"a":1}');
      await preserveUnreadableSettings(directory.path);
      final copies = directory
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('.unreadable-'))
          .map((f) => f.readAsStringSync());
      expect(copies, unorderedEquals(['{broken', '{"a":1}']));
    });

    test('logs.txt is rotated once it is large', () async {
      Log.isMuted = false;
      final limit = Log.maxFileLength;
      Log.maxFileLength = 2000;
      addTearDown(() {
        Log.maxFileLength = limit;
        Log.isMuted = true;
      });
      for (var i = 0; i < 40; i++) {
        Log.info('test', '$i ${'x' * 100}');
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(File('${root.path}/logs.txt.old').existsSync(), isTrue);
      expect(File('${root.path}/logs.txt').lengthSync(), lessThan(3000));
    });
  });

  test('the store is the one the engine uses', () {
    expect(store.isOpen, isTrue);
  });
}
