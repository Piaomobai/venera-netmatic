import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:venera_netmatic/foundation/app.dart';
import 'package:venera_netmatic/foundation/appdata.dart';
import 'package:venera_netmatic/foundation/comic_source/comic_source.dart';
import 'package:venera_netmatic/foundation/comic_type.dart';
import 'package:venera_netmatic/foundation/favorites.dart';
import 'package:venera_netmatic/foundation/history.dart';
import 'package:venera_netmatic/foundation/local.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/headless/cli.dart';
import 'package:venera_netmatic/headless/commands.dart';
import 'package:venera_netmatic/headless/download_queue.dart';
import 'package:venera_netmatic/headless/jobs.dart';
import 'package:venera_netmatic/network/download.dart';

/// A queued comic that finishes when the test says so.
class FakeDownload extends DownloadTask {
  FakeDownload(this.id, this.queue);
  @override
  final String id;
  final List<DownloadTask> queue;
  Completer<void> run = Completer<void>();
  bool running = false;
  int starts = 0;

  void finish() {
    queue.remove(this);
    running = false;
    run.complete();
  }

  @override
  ComicType get comicType => ComicType.local;
  @override
  Future<void> get settled => run.future;
  @override
  bool get isError => false;
  @override
  bool get isPaused => !running;
  @override
  String get title => id;
  @override
  String? get cover => null;
  @override
  String get message => '';
  @override
  int get speed => 0;
  @override
  double get progress => 0;
  @override
  void resume() {
    if (run.isCompleted) run = Completer<void>();
    running = true;
    starts++;
  }

  @override
  void pause() {
    running = false;
    notifyListeners();
    if (!run.isCompleted) run.complete();
  }

  @override
  void cancel() => pause();
  @override
  Map<String, dynamic> toJson() => {'id': id, if (held) 'held': true};
  @override
  LocalComic toLocalComic() => throw UnimplementedError();
}

class FakeSource implements ComicSource {
  @override
  String get key => 'hold-test';
  @override
  Future<void> ensureInitialized() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> until(bool Function() condition) async {
  for (var i = 0; i < 300 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue);
}

void main() {
  group('queue runner', () {
    late Directory temp;
    late CliJobs jobs;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('headless-hold-');
      jobs = CliJobs(temp.path);
      Log.isMuted = true;
    });
    tearDown(() => temp.delete(recursive: true));

    CliDownloadQueue runner(List<DownloadTask> tasks) => CliDownloadQueue(
      tasks: () => tasks,
      flush: () async {},
      jobs: jobs,
      control: CliControl(),
      report: (_) {},
    );

    test('skips paused comics and follows the current order', () async {
      final tasks = <DownloadTask>[];
      final a = FakeDownload('a', tasks);
      final b = FakeDownload('b', tasks)..held = true;
      final c = FakeDownload('c', tasks);
      final d = FakeDownload('d', tasks);
      tasks.addAll([a, b, c, d]);
      final done = runner(tasks).drain();
      await until(() => a.running);
      // Moved in front of c while a is downloading.
      tasks
        ..remove(d)
        ..insert(1, d);
      a.finish();
      await until(() => d.running);
      expect(c.starts, 0);
      d.finish();
      await until(() => c.running);
      c.finish();
      final result = await done;
      expect(result.exitCode, 0);
      expect((result.data as Map)['completed'], 3);
      expect((result.data as Map)['paused'], 1);
      expect(b.starts, 0);
      expect(tasks, [b]);
    });

    test('a comic paused while downloading stops without failing', () async {
      final tasks = <DownloadTask>[];
      final a = FakeDownload('a', tasks);
      final b = FakeDownload('b', tasks);
      tasks.addAll([a, b]);
      final done = runner(tasks).drain();
      await until(() => a.running);
      a.held = true;
      await until(() => b.running);
      expect(a.running, isFalse);
      b.finish();
      final result = await done;
      expect(result.exitCode, 0);
      final states = [
        for (final job in (result.data as Map)['jobs'] as List)
          '${job['comicId']}:${job['state']}',
      ];
      expect(states, ['a:paused', 'b:completed']);
      expect(jobs.all.last['errorCode'], 'paused_by_user');
    });

    test('a comic unpaused before the queue ends is downloaded', () async {
      final tasks = <DownloadTask>[];
      final a = FakeDownload('a', tasks);
      final b = FakeDownload('b', tasks);
      tasks.addAll([a, b]);
      final done = runner(tasks).drain();
      await until(() => a.running);
      a.held = true;
      await until(() => b.running);
      a.held = false;
      b.finish();
      await until(() => a.running);
      a.finish();
      final result = await done;
      expect((result.data as Map)['completed'], 2);
      expect(tasks, isEmpty);
    });
  });

  group('commands', () {
    late Directory temp;
    late LocalManager local;

    Future<CliResult> run(List<String> args) => cliGuard(
      () => HeadlessCommands(
        CliRequest.parse(args),
        CliControl(),
        CliJobs(temp.path),
        (_) {},
      ).execute(),
    );

    Future<File> image(String path, [int bytes = 100]) async {
      final file = File(path);
      await file.create(recursive: true);
      await file.writeAsBytes(List.filled(bytes, 1));
      return file;
    }

    setUpAll(() async {
      temp = await Directory.systemTemp.createTemp('headless-library-');
      App.dataPath = App.cachePath = temp.path;
      App.isInitialized = true;
      App.isHeadless = true;
      Log.isMuted = true;
      local = LocalManager();
      await local.openLibrary();
      await appdata.init();
      await LocalFavoritesManager().init();
      await HistoryManager().init();
      local.autoStartDownloads = false;
    });

    tearDownAll(() async {
      HistoryManager().close();
      App.isHeadless = false;
      await temp.delete(recursive: true);
    });

    String source(String name) => p.join(temp.path, 'incoming', name);

    test('import, measure, export checks and delete', () async {
      await image(p.join(source('One'), '1.jpg'), 100);
      await image(p.join(source('One'), '2.jpg'), 200);
      var result = await run(['library', 'import', source('One')]);
      expect(result.exitCode, 0, reason: result.message);
      final one = ((result.data as Map)['imported'] as List).single as Map;
      expect(one['title'], 'One');
      expect(p.isWithin(local.path, one['directory'] as String), isTrue);

      // The same comic again changes nothing.
      result = await run(['library', 'import', source('One')]);
      expect(result.status, 'skipped');

      // A folder of folders is not guessed.
      await image(p.join(source('many'), 'Two', 'ch1', '1.jpg'), 1000);
      await image(p.join(source('many'), 'Two', 'ch2', '1.jpg'), 2000);
      result = await run(['library', 'import', source('many')]);
      expect(result.code, 'invalid_arguments');
      result = await run([
        'library',
        'import',
        source('many'),
        '--type',
        'folders',
      ]);
      expect(result.exitCode, 0, reason: result.message);
      final two = ((result.data as Map)['imported'] as List).single as Map;
      expect(two['chapters'], 2);

      result = await run(['library', 'size']);
      final size = result.data as Map;
      expect(size['libraryBytes'], 3300);
      expect((size['items'] as List).map((e) => e['bytes']), [3000, 300]);
      result = await run(['library', 'size', 'local', '${two['id']}']);
      expect(
        ((result.data as Map)['chapters'] as List).map((e) => e['bytes']),
        [1000, 2000],
      );

      result = await run([
        'library',
        'export',
        'local',
        '${one['id']}',
        '--output',
        p.join(temp.path, 'appdata.json'),
      ]);
      expect(result.code, 'invalid_arguments');
      final taken = await image(p.join(temp.path, 'taken.cbz'));
      result = await run([
        'library',
        'export',
        'local',
        '${one['id']}',
        '--output',
        taken.path,
      ]);
      expect(result.code, 'already_exists');
      expect(await taken.length(), 100);

      final directory = two['directory'] as String;
      result = await run([
        'library',
        'delete',
        'local',
        '${two['id']}',
        '--chapters',
        '["ch1"]',
      ]);
      expect(result.code, 'confirmation_required');
      expect(Directory(p.join(directory, 'ch1')).existsSync(), isTrue);
      result = await run([
        'library',
        'delete',
        'local',
        '${two['id']}',
        '--chapters',
        '["ch1"]',
        '--yes',
      ]);
      expect(result.exitCode, 0, reason: result.message);
      // Gone when the command returns: a one-shot process exits right after.
      expect(Directory(p.join(directory, 'ch1')).existsSync(), isFalse);
      expect(Directory(p.join(directory, 'ch2')).existsSync(), isTrue);

      result = await run([
        'library',
        'delete',
        'local',
        '${two['id']}',
        '--yes',
      ]);
      expect((result.data as Map)['removed'], isTrue);
      expect(Directory(directory).existsSync(), isFalse);

      result = await run([
        'library',
        'delete',
        'local',
        '${one['id']}',
        '--keep-files',
        '--yes',
      ]);
      expect((result.data as Map)['removed'], isTrue);
      expect((result.data as Map)['directoryExists'], isTrue);

      // The kept files come back with restore.
      result = await run(['library', 'restore']);
      expect(
        ((result.data as Map)['imported'] as List).map((e) => e['title']),
        ['One'],
      );
      expect(local.count, 1);
    });

    test('one unreadable comic does not stop the others', () async {
      final many = source('mixed');
      for (final name in ['A', 'B', 'C', 'D']) {
        await image(p.join(many, name, 'ch1', '1.jpg'));
      }
      Future<void> mode(String mode, String path) =>
          Process.run('chmod', [mode, path]);
      // B cannot be listed; C can, but its page cannot be copied.
      final folder = p.join(many, 'B', 'ch1');
      final file = p.join(many, 'C', 'ch1', '1.jpg');
      await mode('000', folder);
      await mode('000', file);
      try {
        if (await Directory(
          folder,
        ).list().isEmpty.then((_) => true, onError: (_) => false)) {
          markTestSkipped('Root reads files whatever their permissions.');
          return;
        }
        final result = await run([
          'library',
          'import',
          many,
          '--type',
          'folders',
        ]);
        expect(result.code, 'partial_failure', reason: result.message);
        final data = result.data as Map;
        expect((data['imported'] as List).map((e) => e['title']).toSet(), {
          'A',
          'D',
        });
        expect((data['failed'] as List).map((e) => e['path']).toSet(), {
          p.join(many, 'B'),
          p.join(many, 'C'),
        });
        expect(Directory(p.join(local.path, 'C')).existsSync(), isFalse);
      } finally {
        await mode('755', folder);
        await mode('644', file);
      }
    }, skip: Platform.isWindows);

    test('history clear needs --yes and can keep favorites', () async {
      History entry(String id) => History.fromMap({
        'type': ComicType.local.value,
        'time': DateTime.now().millisecondsSinceEpoch,
        'title': id,
        'subtitle': '',
        'cover': '',
        'ep': 1,
        'page': 1,
        'id': id,
        'readEpisode': <String>[],
      });
      HistoryManager().addHistory(entry('kept'));
      HistoryManager().addHistory(entry('other'));
      LocalFavoritesManager().createFolder('saved');
      LocalFavoritesManager().addComic(
        'saved',
        FavoriteItem(
          id: 'kept',
          name: 'kept',
          coverPath: '',
          author: '',
          type: ComicType.local,
          tags: [],
        ),
      );
      var result = await run(['history', 'clear']);
      expect(result.code, 'confirmation_required');
      expect(HistoryManager().length, 2);
      result = await run(['history', 'clear', '--unfavorited', '--yes']);
      expect((result.data as Map)['removed'], 1);
      expect(HistoryManager().getAll().single.id, 'kept');
      result = await run(['history', 'clear', '--yes']);
      expect(HistoryManager().length, 0);
    });

    test('queue pause, move and restart', () async {
      final tasks = local.downloadingTasks;
      final a = FakeDownload('a', tasks);
      final b = FakeDownload('b', tasks);
      final c = FakeDownload('c', tasks);
      tasks.addAll([a, b, c]);
      addTearDown(tasks.clear);

      var result = await run(['downloads', 'pause', 'local', 'b']);
      expect(result.exitCode, 0, reason: result.message);
      expect(((result.data as Map)['task'] as Map)['state'], 'paused');
      expect(b.held, isTrue);
      final file = File(p.join(temp.path, 'downloading_tasks.json'));
      expect(await file.readAsString(), contains('"held":true'));
      result = await run(['downloads', 'pause', 'local', 'b']);
      expect(result.status, 'skipped');
      result = await run(['downloads', 'unpause', 'local', 'b']);
      expect(b.held, isFalse);

      result = await run(['downloads', 'move', 'local', 'c', 'top']);
      expect(tasks.map((t) => t.id), ['c', 'a', 'b']);
      await run(['downloads', 'move', 'local', 'c', 'down']);
      expect(tasks.map((t) => t.id), ['a', 'c', 'b']);
      await run(['downloads', 'move', 'local', 'a', '99']);
      expect(tasks.map((t) => t.id), ['c', 'b', 'a']);
      result = await run(['downloads', 'move', 'local', 'a', 'first']);
      expect(result.code, 'invalid_arguments');
      result = await run(['downloads', 'pause', 'local', 'missing']);
      expect(result.code, 'not_found');
    });

    test('pause stops a running download at once', () async {
      final tasks = local.downloadingTasks;
      final a = FakeDownload('a', tasks);
      tasks.add(a);
      addTearDown(tasks.clear);
      final done = CliDownloadQueue(
        tasks: () => tasks,
        flush: () async {},
        jobs: CliJobs(temp.path),
        control: CliControl(),
        report: (_) {},
      ).drain();
      await until(() => a.running);
      final paused = run(['downloads', 'pause', 'local', 'a']);
      await until(() => a.held);
      expect(a.running, isFalse);
      // Unpaused before the queue has looked at it again: not a failure.
      a.held = false;
      await paused;
      await until(() => a.starts == 2);
      a.finish();
      final result = await done;
      expect(result.exitCode, 0, reason: result.message);
      expect((result.data as Map)['completed'], 1);
    });

    test('a queued comic keeps its pause after a restart', () {
      ComicSourceManager().add(FakeSource());
      addTearDown(() => ComicSourceManager().remove('hold-test'));
      final task = ArchiveDownloadTask(
        'https://example.invalid/book.zip',
        ComicDetails.fromJson({
          'title': 'Book',
          'cover': '',
          'tags': <String, List<String>>{},
          'sourceKey': 'hold-test',
          'comicId': 'book',
        }),
      )..held = true;
      expect(DownloadTask.fromJson(task.toJson())!.held, isTrue);
      task.held = false;
      expect(task.toJson().containsKey('held'), isFalse);
    });
  });

  test('new commands validate their arguments before running', () {
    for (final args in [
      ['library', 'size', 'local'],
      ['nas', 'upload', 'id', 'local'],
      ['library', 'export', 'local', '1', '--format', 'rar'],
      ['library', 'import', '/x', '--type', 'zip'],
      ['image-favorites', 'remove', 'a', 'b', '--page', '0'],
    ]) {
      expect(
        () => CliRequest.parse(args),
        throwsA(isA<CliException>()),
        reason: '$args',
      );
    }
    expect(CliRequest.parse(['nas', 'upload', 'id']).arguments, ['id']);
    expect(CliRequest.parse(['nas', 'upload', 'id', 'local', '1']).arguments, [
      'id',
      'local',
      '1',
    ]);
  });
}
