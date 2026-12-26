import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/process_lock.dart';
import 'package:venera_netmatic/headless/cli.dart';
import 'package:venera_netmatic/headless/help.dart';
import 'package:venera_netmatic/headless/service.dart';
import 'package:venera_netmatic/headless/jobs.dart';

void main() {
  test('parses global options, Unicode queries and literal arguments', () {
    final request = CliRequest.parse([
      '--headless',
      '--json',
      '--data-dir',
      '/tmp/profile',
      'search',
      'source',
      '--',
      '--中文',
    ]);
    expect(request.command, 'search');
    expect(request.arguments, ['source', '--中文']);
    expect(request.json, isTrue);
    expect(request.options['data-dir'], '/tmp/profile');
  });

  test('supports the existing single-subscription syntax', () {
    final request = CliRequest.parse([
      '--headless',
      'updatesubscribe',
      '--update-comic-by-id-type',
      'id',
      'source',
    ]);
    expect(request.arguments, ['id', 'source']);
  });

  test('round-trips valued options whose value begins with double dashes', () {
    final parsed = CliRequest.parse(['library', 'list', '--query=--help']);
    final reparsed = CliRequest.parse(parsed.toArguments());
    expect(reparsed.command, 'library list');
    expect(reparsed.options['query'], '--help');
  });

  for (final args in <List<String>>[
    [],
    ['unknown'],
    ['search', 's'],
    ['search', 's', 'q', '--page', '0'],
    ['search', 's', 'q', '--queue-timeout', '0'],
    ['search', 's', 'q', '--queue-timeout', '-1'],
    ['search', 's', 'q', '--queue-timeout', '86401'],
    ['search', 's', 'q', '--page', '1', '--page', '2'],
    ['tags', 'search', 's', 'Tags'],
    ['tags', 'search', 's', 'Tags', 'tag', '--page', '0'],
    ['tags', 'search', 's', 'Tags', 'tag', '--page', '1', '--cursor', 'next'],
    ['tags', 'search', 's', 'Tags', 'tag', '--options', '{}'],
    ['tags', 'search', 's', 'Tags', 'tag', '--param', 'a'],
    ['nas', 'upload'],
    ['updatesubscribe', '--update-comic-by-id-type', 'id'],
    ['scheduler', 'create', 'nasSync', '--config', '[]'],
    ['library', 'list', '--password', 'secret'],
    ['search', 's', 'q', '--scan-pages', '3'],
    ['search', 's', 'q', '--scan-budget', '30'],
    ['search', 's', 'q', '--filter', '["a"]', '--scan-pages', '101'],
    ['search', 's', 'q', '--filter', '["a"]', '--scan-budget', '0'],
    ['search', 's', 'q', '--filter', '["a"]', '--start', 'first'],
    ['multi-search', 'a', '--start', 'current'],
    ['multi-search', '--search-id', 'x', '--resume', 'x'],
    ['comic', 'chapters', 's', 'id', '--with-description'],
  ]) {
    test('invalid syntax is rejected before bootstrap: $args', () {
      expect(
        () => CliRequest.parse(args),
        throwsA(isA<CliException>().having((e) => e.exitCode, 'exit', 2)),
      );
    });
  }

  test('failure produces a nonzero exit and structured error', () async {
    final result = await cliGuard(
      () async => throw const CliException('sync_failed', 'offline'),
    );
    expect(result.exitCode, 1);
    expect(jsonDecode(jsonEncode(result.toJson()))['code'], 'sync_failed');
    expect(result.status, 'error');
  });

  test('error results say whether a retry may succeed', () async {
    final limited = await cliGuard(
      () async => throw const CliException(
        'rate_limited',
        'Too many requests',
        retryAfter: Duration(seconds: 30),
      ),
    );
    expect(limited.toJson()['retryable'], isTrue);
    expect(limited.toJson()['retryAfterMs'], 30000);
    final missing = await cliGuard(
      () async =>
          throw const CliException('source_error', 'HTTP 404 not found'),
    );
    expect(missing.toJson()['retryable'], isFalse);
    final flaky = await cliGuard(
      () async => throw const CliException('source_error', 'HTTP 503'),
    );
    expect(flaky.toJson()['retryable'], isTrue);
    expect(const CliResult({}).toJson().containsKey('retryable'), isFalse);
  });

  test('unsupported options list the valid ones', () {
    expect(
      () => CliRequest.parse(['comic', 'get', 's', 'id', '--page', '1']),
      throwsA(
        isA<CliException>().having(
          (e) => e.message,
          'message',
          contains('--with-description'),
        ),
      ),
    );
  });

  test('scan options are accepted with --filter', () {
    final request = CliRequest.parse([
      'categories',
      'get',
      's',
      'c',
      '--filter',
      '["a"]',
      '--scan-pages',
      '20',
      '--scan-budget',
      '60',
      '--start',
      'auto',
      '--limit',
      '10',
    ]);
    expect(request.options['scan-budget'], '60');
    final multi = CliRequest.parse(['multi-search', '--resume', 'abc']);
    expect(multi.arguments, isEmpty);
  });

  test('help describes one command with its options', () {
    final data = helpData(
      CliRequest.parse(['help', 'categories', 'get']),
      service: true,
    );
    expect(data['command'], 'categories get');
    expect(data['description'], isNotEmpty);
    final options = {for (final o in data['options'] as List) o['name']: o};
    expect(options.keys, containsAll(['--filter', '--scan-pages', '--page']));
    expect(options['--scan-pages']['type'], 'integer');
    expect(
      (data['globalOptions'] as List).map((o) => o['name']),
      contains('--queue-timeout'),
    );
    expect(
      () => helpData(
        CliRequest.parse(['help', 'service', 'serve']),
        service: true,
      ),
      throwsA(isA<CliException>()),
    );
  });

  test('help over the service shows secrets, not credential files', () {
    for (final command in secretCommands.keys) {
      Map<String, dynamic> help(bool service) => helpData(
        CliRequest.parse(['help', ...command.split(' ')]),
        service: service,
      );
      List<Object?> names(Map<String, dynamic> data) => [
        for (final o in data['options'] as List) (o as Map)['name'],
      ];
      expect(names(help(true)), isNot(contains('--credentials-file')));
      expect(names(help(true)), isNot(contains('--credentials-stdin')));
      expect((help(true)['secrets'] as Map)['json'], secretCommands[command]);
      expect(names(help(false)), contains('--credentials-file'));
      expect(help(false)['secrets'], isNull);
    }
    final all = helpData(CliRequest.parse(['help']), service: true);
    for (final entry in all['commands'] as List) {
      expect(
        (entry['options'] as List).toSet().intersection(localOnlyOptions),
        isEmpty,
        reason: entry['command'] as String,
      );
      expect(
        entry['secrets'] != null,
        secretCommands.containsKey(entry['command']),
      );
    }
  });

  test('nas unlock accepts only the confirmation flag', () {
    final request = CliRequest.parse(['nas', 'unlock', 'nas-id', '--yes']);
    expect(request.command, 'nas unlock');
    expect(request.options.containsKey('yes'), isTrue);
    expect(CliRequest.parse(['nas', 'lock', 'nas-id']).command, 'nas lock');
    expect(
      () => CliRequest.parse(['nas', 'lock', 'nas-id', '--yes']),
      throwsA(isA<CliException>()),
    );
  });

  test('every command and option has help text', () {
    for (final entry in CliRequest.specs.entries) {
      if (entry.key == 'downloads step') continue; // internal
      expect(commandSummaries[entry.key], isNotNull, reason: entry.key);
      for (final option in entry.value.$3) {
        expect(optionHelp[option], isNotNull, reason: '${entry.key} --$option');
      }
    }
  });

  test('service TCP endpoints must be loopback', () {
    expect(HeadlessService.parseTcpEndpoint('tcp://127.0.0.1:8765')?.$2, 8765);
    expect(HeadlessService.parseTcpEndpoint('tcp://[::1]:8765'), isNotNull);
    expect(HeadlessService.parseTcpEndpoint('tcp://localhost:9000'), isNotNull);
    expect(HeadlessService.parseTcpEndpoint('tcp://0.0.0.0:8765'), isNull);
    expect(HeadlessService.parseTcpEndpoint('tcp://192.168.1.2:8765'), isNull);
    expect(HeadlessService.parseTcpEndpoint('tcp://127.0.0.1'), isNull);
    expect(HeadlessService.parseTcpEndpoint('/tmp/worker.sock'), isNull);
  });

  test('IPC token is created once and reused', () async {
    final temp = await Directory.systemTemp.createTemp('venera-ipc-');
    try {
      final path = '${temp.path}/ipc-token';
      final first = await HeadlessService.loadOrCreateIpcToken(path);
      expect(first.length, greaterThanOrEqualTo(32));
      expect(await HeadlessService.loadOrCreateIpcToken(path), first);
      if (!Platform.isWindows) {
        final mode = (await File(path).stat()).mode & 0x1ff;
        expect(mode, 0x180);
      }
      await File(path).writeAsString('short');
      await expectLater(
        HeadlessService.loadOrCreateIpcToken(path),
        throwsA(isA<CliException>()),
      );
    } finally {
      await temp.delete(recursive: true);
    }
  });

  test('unexpected errors and timeouts are terminal errors', () async {
    expect((await cliGuard(() async => throw StateError('bad'))).exitCode, 1);
    expect(
      (await cliGuard(() async => throw TimeoutException('slow'))).exitCode,
      124,
    );
  });

  test(
    'journal survives restart and marks abandoned active jobs interrupted',
    () async {
      final temp = await Directory.systemTemp.createTemp('headless-jobs-');
      try {
        final jobs = CliJobs(temp.path);
        final id = await jobs.create('download', {
          'sourceKey': 's',
          'comicId': '1',
        });
        await jobs.update(id, 'running');
        final restored = CliJobs(temp.path);
        await restored.load();
        expect(restored.find(id)!['state'], 'interrupted');
        expect(restored.pendingDownload('s', '1'), id);
        await restored.update(id, 'completed');
        final finished = CliJobs(temp.path);
        await finished.load();
        expect(finished.find(id)!['state'], 'completed');
        expect(finished.pendingDownload('s', '1'), isNull);
      } finally {
        await temp.delete(recursive: true);
      }
    },
  );

  test('job journal keeps active jobs and the latest 200 finished', () async {
    final temp = await Directory.systemTemp.createTemp('headless-jobs-');
    try {
      final jobs = CliJobs(temp.path);
      final active = await jobs.create('download', {'n': -1});
      await jobs.update(active, 'running');
      final finished = <String>[];
      for (var i = 0; i < 205; i++) {
        final id = await jobs.create('sync', {'n': i});
        await jobs.update(id, i.isEven ? 'failed' : 'completed');
        finished.add(id);
      }
      final restored = CliJobs(temp.path);
      await restored.load();
      expect(restored.find(active), isNotNull);
      expect(restored.find(finished.first), isNull);
      expect(restored.find(finished[4]), isNull);
      expect(restored.find(finished[5]), isNotNull);
      expect(restored.find(finished.last)!['state'], 'failed');
      expect(jobs.find(finished.first), isNull);
    } finally {
      await temp.delete(recursive: true);
    }
  });

  test(
    'OS lock excludes a second process and is reusable after release',
    () async {
      final temp = await Directory.systemTemp.createTemp('venera-lock-');
      AppProcessLock? lock;
      try {
        final config = File('.dart_tool/package_config.json').absolute;
        final packages =
            jsonDecode(await config.readAsString())['packages'] as List;
        final flutter = packages.firstWhere((e) => e['name'] == 'flutter');
        final flutterPackage = Directory.fromUri(
          config.uri.resolve(flutter['rootUri']),
        );
        final sdk = flutterPackage.parent.parent.path;
        final dart =
            '$sdk/bin/cache/dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}';
        lock = await AppProcessLock.acquire(temp.path);
        await expectLater(
          AppProcessLock.acquire(temp.path),
          throwsA(isA<AppBusyException>()),
        );
        final busy = await Process.run(dart, [
          'test/fixtures/process_lock_probe.dart',
          temp.path,
        ]);
        expect(busy.exitCode, 3, reason: '${busy.stderr}');
        expect(busy.stdout, contains('busy'));
        await lock.close();
        final free = await Process.run(dart, [
          'test/fixtures/process_lock_probe.dart',
          temp.path,
        ]);
        expect(free.exitCode, 0, reason: '${free.stderr}');
        expect(free.stdout, contains('acquired'));
      } finally {
        await lock?.close();
        await temp.delete(recursive: true);
      }
    },
  );

  test('a filter that is not a JSON array is rejected before any request', () {
    for (final args in [
      ['search', 's', 'q', '--filter', '全彩'],
      ['tags', 'search', 's', 'n', 't', '--filter=[1]'],
      ['categories', 'get', 's', 'c', '--filter', '{}'],
    ]) {
      expect(
        () => CliRequest.parse(args),
        throwsA(
          isA<CliException>().having((e) => e.message, 'message',
              contains('--filter must be a JSON array')),
        ),
      );
    }
  });

  test('a misspelled option is named in the error', () {
    for (final args in [
      // Without a value this used to read as "Missing value".
      ['comic', 'get', 's', '1', '--with-descripton'],
      // Here it swallows a positional argument.
      ['comic', 'get', '--with-descripton', 's', '1'],
    ]) {
      expect(
        () => CliRequest.parse(args),
        throwsA(
          isA<CliException>().having((e) => e.message, 'message',
              contains('Unsupported option --with-descripton for comic get')),
        ),
      );
    }
    expect(
      () => CliRequest.parse(['search', 's', 'q', '--page']),
      throwsA(
        isA<CliException>().having(
            (e) => e.message, 'message', 'Missing value for --page.'),
      ),
    );
  });

  test('a damaged job journal is set aside instead of failing forever', () async {
    final temp = await Directory.systemTemp.createTemp('headless-jobs-');
    try {
      final file = File('${temp.path}/headless_jobs.json');
      for (final contents in <List<int>>[
        '[{"id":'.codeUnits,
        [0xff, 0xfe, 0x00],
        '{"not":"a list"}'.codeUnits,
      ]) {
        await file.writeAsBytes(contents);
        final jobs = CliJobs(temp.path);
        await jobs.load();
        expect(jobs.all, isEmpty);
        expect(await file.exists(), isFalse);
      }
      expect(
        temp.listSync().where((e) => e.path.contains('.json.corrupt-')),
        isNotEmpty,
      );
    } finally {
      await temp.delete(recursive: true);
    }
  });
}
