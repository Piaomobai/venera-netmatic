import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/headless/cli.dart';
import 'package:venera_netmatic/headless/service_queue.dart';
import 'package:venera_netmatic/headless/policy.dart'
    show defaultExecutionTimeout;
import 'package:venera_netmatic/headless/credentials.dart';

Future<void> waitDone(ServiceRequest request) async {
  for (var i = 0; i < 200; i++) {
    if (!['queued', 'running'].contains(request.state)) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Request did not finish');
}

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('service-queue-');
  });
  tearDown(() => directory.delete(recursive: true));

  test(
    'login secrets stay in memory and are discarded on cancellation',
    () async {
      final release = Completer<void>();
      final queue = ServiceQueue(
        directory: directory.path,
        execute: (request, _, _) async {
          if (request.command == 'downloads run') await release.future;
          return const CliResult(null);
        },
      );
      await queue.submit(['downloads', 'run']);
      final login = await queue.submit(
        ['sources', 'login', 'picacg'],
        credentials: SourceCredentials.parse({
          'username': 'private-account',
          'password': 'private-password',
        }),
      );
      final journal = await File(
        '${directory.path}/service_requests.json',
      ).readAsString();
      expect(journal, isNot(contains('private-account')));
      expect(journal, isNot(contains('private-password')));
      expect(login.request.credentials, isNotNull);
      await queue.cancel(login.id);
      expect(login.request.credentials, isNull);
      release.complete();
      await queue.shutdown();
    },
  );

  test(
    'queued login is not replayed after a crash without its credentials',
    () async {
      final release = Completer<void>();
      final queue = ServiceQueue(
        directory: directory.path,
        execute: (_, _, _) async {
          await release.future;
          return const CliResult(null);
        },
      );
      await queue.submit(['downloads', 'run']);
      final login = await queue.submit(
        ['sources', 'login', 'picacg'],
        credentials: SourceCredentials.parse({
          'username': 'private-account',
          'password': 'private-password',
        }),
      );
      final restored = ServiceQueue(
        directory: directory.path,
        execute: (_, _, _) async {
          fail('A recovered login must not execute');
        },
      );
      await restored.load();
      final record = restored.records[login.id]!;
      expect(record.state, 'interrupted');
      expect(record.result?.code, 'interrupted');
      expect(record.request.credentials, isNull);
      await restored.shutdown();
      await queue.cancel(login.id);
      release.complete();
      await queue.shutdown();
    },
  );

  test('secrets reach the command but never the journal', () async {
    final release = Completer<void>();
    final seen = <Object?>[];
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (request, _, _) async {
        if (request.command == 'downloads run') await release.future;
        if (request.command == 'libraries add') seen.add(request.secrets);
        return const CliResult(null);
      },
    );
    await queue.submit(['downloads', 'run']);
    final add = await queue.submit(
      ['libraries', 'add', 'komga', 'Home', 'http://nas'],
      secrets: {'apiKey': 'private-key'},
    );
    final journal = await File(
      '${directory.path}/service_requests.json',
    ).readAsString();
    expect(journal, isNot(contains('private-key')));

    // After a crash it must not run again without the key.
    final restored = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async => fail('Must not execute'),
    );
    await restored.load();
    expect(restored.records[add.id]!.state, 'interrupted');
    await restored.shutdown();

    release.complete();
    await waitDone(add);
    expect(seen, [
      {'apiKey': 'private-key'},
    ]);
    expect(add.request.secrets, isNull);
    await queue.shutdown();
  });

  test('a webhook address is only accepted as a secret', () {
    expect(
      () => ServiceQueue.validate([
        'notify',
        'set',
        '--webhook',
        'https://api.telegram.org/botTOKEN',
      ]),
      throwsA(
        isA<CliException>().having(
          (e) => e.message,
          'message',
          contains('secrets'),
        ),
      ),
    );
    ServiceQueue.validate(['notify', 'set', '--disabled']);
    expect(secretCommands, contains('notify set'));
  });

  test('login accepts its account as secrets', () async {
    final seen = <String?>[];
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (request, _, _) async {
        seen.add(request.credentials?.method);
        return const CliResult(null);
      },
    );
    await waitDone(
      await queue.submit(
        ['sources', 'login', 'picacg'],
        secrets: {
          'cookies': ['value'],
        },
      ),
    );
    expect(seen, ['cookies']);
    await queue.shutdown();
  });

  test('secrets are refused where they do not belong', () async {
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async => fail('Must not execute'),
    );
    Future<String> code(
      List<String> args, {
      Object? secrets,
      String? key,
    }) async {
      try {
        await queue.submit(args, secrets: secrets, idempotencyKey: key);
      } on CliException catch (e) {
        return e.code;
      }
      return 'accepted';
    }

    const login = ['sources', 'login', 'picacg'];
    const account = {'username': 'u', 'password': 'p'};
    expect(await code(['nas', 'list'], secrets: account), 'invalid_arguments');
    expect(
      await code(login, secrets: account, key: 'retry-1'),
      'invalid_arguments',
    );
    expect(await code(login, secrets: {'token': 'x'}), 'invalid_credentials');
    expect(await code(login, secrets: 'text'), 'invalid_credentials');
    expect(await code(login), 'credentials_required');
    expect(queue.records, isEmpty);
    await queue.shutdown();
  });

  test('a damaged journal record does not stop the worker loading', () async {
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async => const CliResult(null),
    );
    final done = await queue.submit(['downloads', 'list']);
    await waitDone(done);
    await queue.shutdown();
    final file = File('${directory.path}/service_requests.json');
    final records = jsonDecode(await file.readAsString()) as List;
    records.add({'id': 'broken', 'args': 'not-a-list'});
    await file.writeAsString(jsonEncode(records));
    final restored = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async => const CliResult(null),
    );
    await restored.load();
    expect(restored.records.keys, [done.id]);
    await restored.shutdown();

    await file.writeAsString('{not json');
    final empty = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async => const CliResult(null),
    );
    await empty.load();
    expect(empty.records, isEmpty);
    expect(
      directory.listSync().map((e) => e.path).any(
        (p) => p.contains('service_requests.json.corrupt-'),
      ),
      isTrue,
    );
    await empty.shutdown();
  });

  test('generic command submission cannot read credential files or stdin', () {
    for (final args in [
      ['sources', 'login', 'picacg'],
      ['sources', 'login', 'picacg', '--credentials-file', '/private/secret'],
      ['sources', 'login', 'picacg', '--credentials-stdin'],
    ]) {
      expect(() => ServiceQueue.validate(args), throwsA(isA<CliException>()));
    }
  });

  test(
    'storage failure is not hidden by a simultaneous cancellation',
    () async {
      final queue = ServiceQueue(
        directory: directory.path,
        execute: (_, control, _) async {
          control.cancelled = true;
          throw const CliException(
            'persistence_failed',
            'Could not clear stored session.',
          );
        },
      );
      final request = await queue.submit(['sources', 'logout', 'picacg']);
      await waitDone(request);
      expect(request.result?.code, 'persistence_failed');
      await queue.shutdown();
    },
  );

  test(
    'expired login drops credentials without executing or changing the session',
    () async {
      final release = Completer<void>();
      var logins = 0;
      final queue = ServiceQueue(
        directory: directory.path,
        policy: const ServiceQueuePolicy(
          queryQueueTimeout: Duration(milliseconds: 40),
        ),
        execute: (request, _, _) async {
          if (request.command == 'downloads run') await release.future;
          if (request.command == 'sources login') logins++;
          return const CliResult(null);
        },
      );
      await queue.submit(['downloads', 'run']);
      final login = await queue.submit(
        ['sources', 'login', 'picacg'],
        credentials: SourceCredentials.parse({
          'username': 'account',
          'password': 'password',
        }),
      );
      await waitDone(login);
      expect(login.result?.code, 'queue_timeout');
      expect(login.request.credentials, isNull);
      expect(logins, 0);
      release.complete();
      await queue.shutdown();
    },
  );

  test(
    'live reads share the worker while transfers remain serialized',
    () async {
      final started = Completer<void>();
      final release = Completer<void>();
      final queue = ServiceQueue(
        directory: directory.path,
        execute: (request, _, _) async {
          if (request.command == 'downloads run') {
            started.complete();
            await release.future;
          }
          return const CliResult(null);
        },
      );
      final transfer = await queue.submit(['downloads', 'run']);
      await started.future;
      final query = await queue.submit(['library', 'list']);
      await waitDone(query);
      expect(transfer.state, 'running');
      expect(query.state, 'completed');
      release.complete();
      await waitDone(transfer);
      await queue.shutdown();
    },
  );

  test('import blocks queries until its exclusive mutation settles', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    var queried = false;
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (request, _, _) async {
        if (request.command == 'webdav down') {
          started.complete();
          await release.future;
        }
        if (request.command == 'library list') queried = true;
        return const CliResult(null);
      },
    );
    final write = await queue.submit(['webdav', 'down']);
    await started.future;
    final read = await queue.submit(['library', 'list']);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(read.state, 'queued');
    expect(queried, isFalse);
    release.complete();
    await waitDone(write);
    await waitDone(read);
    expect(queried, isTrue);
    await queue.shutdown();
  });

  test('queued cancellation never executes its mutation', () async {
    final release = Completer<void>();
    var executed = false;
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (request, _, _) async {
        if (request.command == 'webdav down') await release.future;
        if (request.command == 'scheduler delete') executed = true;
        return const CliResult(null);
      },
    );
    final first = await queue.submit(['webdav', 'down']);
    final pending = await queue.submit(['scheduler', 'delete', 'task']);
    await queue.cancel(pending.id);
    expect(pending.state, 'cancelled');
    release.complete();
    await waitDone(first);
    expect(executed, isFalse);
    await queue.shutdown();
  });

  test('restart preserves results and literal arguments', () async {
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (request, _, _) async => CliResult(request.arguments),
    );
    final original = await queue.submit(['search', 's', '--', '--literal']);
    await waitDone(original);
    await queue.shutdown();
    final restored = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async => const CliResult(null),
    );
    await restored.load();
    expect(restored.records[original.id]!.request.arguments, [
      's',
      '--literal',
    ]);
    expect(restored.records[original.id]!.state, 'completed');
    await restored.shutdown();
  });

  test('the API cannot override data paths or launch nested daemons', () {
    for (final args in [
      ['library', 'list', '--data-dir', '/other'],
      ['scheduler', 'serve'],
      ['service', 'serve', '--socket', '/other'],
      ['--headless', 'help'],
    ]) {
      expect(() => ServiceQueue.validate(args), throwsA(isA<CliException>()));
    }
  });

  test('shutdown preserves queued writes for the next owner', () async {
    final started = Completer<void>();
    final released = Completer<void>();
    final queue = ServiceQueue(
      directory: directory.path,
      onCancel: (_) => released.complete(),
      execute: (_, control, _) async {
        started.complete();
        await released.future;
        control.check();
        return const CliResult(null);
      },
    );
    final active = await queue.submit(['downloads', 'run']);
    await started.future;
    final pending = await queue.submit(['scheduler', 'delete', 'task']);
    await queue.shutdown();
    expect(active.state, 'cancelled');
    expect(pending.state, 'queued');
    final executed = <String>[];
    final restored = ServiceQueue(
      directory: directory.path,
      execute: (request, _, _) async {
        executed.add(request.command);
        return const CliResult(null);
      },
    );
    await restored.load();
    restored.start();
    await waitDone(restored.records[pending.id]!);
    expect(executed, ['scheduler delete']);
    expect(restored.records[active.id]!.state, 'cancelled');
    await restored.shutdown();
  });

  test(
    'oversized source errors cannot exceed the IPC response bound',
    () async {
      final queue = ServiceQueue(
        directory: directory.path,
        execute: (_, _, _) async {
          throw CliException(
            'source_error',
            List.filled(1024 * 1024, 'x').join(),
          );
        },
      );
      final request = await queue.submit(['search', 'source', 'query']);
      await waitDone(request);
      expect(request.state, 'failed');
      expect(request.result!.code, 'result_too_large');
      expect(request.result!.message.length, lessThan(100));
      await queue.shutdown();
    },
  );

  test('a page image of the largest allowed size is returned', () async {
    // comic image passes pages of up to 1200 KiB through, as base64.
    final base64 = List.filled(1200 * 1024 ~/ 3 * 4, 'A').join();
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async => CliResult({
        'image': {'mimeType': 'image/jpeg', 'base64': base64},
      }),
    );
    final request = await queue.submit(['comic', 'image', 'source', '1']);
    await waitDone(request);
    expect(request.result!.code, isNull, reason: request.result!.message);
    // The gateway reads at most 2 MiB for one response.
    expect(
      utf8.encode(jsonEncode(request.publicJson())).length,
      lessThan(2 * 1024 * 1024),
    );
    await queue.shutdown();
  });

  test('queries bypass pending writes while a transfer is running', () async {
    final release = Completer<void>();
    final started = Completer<void>();
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (request, _, _) async {
        if (request.command == 'downloads run') {
          started.complete();
          await release.future;
        }
        return const CliResult(null);
      },
    );
    final active = await queue.submit(['downloads', 'run']);
    await started.future;
    final write = await queue.submit(['scheduler', 'delete', 'task']);
    final read = await queue.submit(['search', 'source', 'query']);
    await waitDone(read);
    expect(active.state, 'running');
    expect(write.state, 'queued');
    expect(read.state, 'completed');
    release.complete();
    await waitDone(write);
    await queue.shutdown();
  });

  test('foreground writes overtake queued NAS transfers', () async {
    final release = Completer<void>();
    final started = Completer<void>();
    final order = <String>[];
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (request, _, _) async {
        order.add(request.command);
        if (request.command == 'downloads run') {
          started.complete();
          await release.future;
        }
        return const CliResult(null);
      },
    );
    await queue.submit(['downloads', 'run']);
    await started.future;
    final nas = await queue.submit(['nas', 'upload', 'nas']);
    final foreground = await queue.submit(['scheduler', 'delete', 'task']);
    release.complete();
    await waitDone(nas);
    await waitDone(foreground);
    expect(order, ['downloads run', 'scheduler delete', 'nas upload']);
    await queue.shutdown();
  });

  test('slow NAS queries leave query slots available for search', () async {
    final release = Completer<void>();
    var activeNas = 0;
    var maxNas = 0;
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (request, _, _) async {
        if (request.command == 'nas library') {
          activeNas++;
          if (activeNas > maxNas) maxNas = activeNas;
          await release.future;
          activeNas--;
        }
        return const CliResult(null);
      },
    );
    final nas = <ServiceRequest>[];
    for (var i = 0; i < 4; i++) {
      nas.add(await queue.submit(['nas', 'library', 'nas']));
    }
    final search = await queue.submit(['search', 'source', 'query']);
    await waitDone(search);
    expect(search.state, 'completed');
    expect(maxNas, 1);
    expect(nas.where((r) => r.state == 'queued'), hasLength(3));
    release.complete();
    for (final request in nas) {
      await waitDone(request);
    }
    await queue.shutdown();
  });

  test(
    'exclusive changes eventually drain readers without starvation',
    () async {
      final firstRead = Completer<void>();
      final releaseRead = Completer<void>();
      final writerStarted = Completer<void>();
      final releaseWrite = Completer<void>();
      var reads = 0;
      final queue = ServiceQueue(
        directory: directory.path,
        policy: const ServiceQueuePolicy(
          exclusiveGrace: Duration(milliseconds: 20),
          queryBurstLimit: 1000,
        ),
        execute: (request, _, _) async {
          if (request.command == 'library list' && reads++ == 0) {
            firstRead.complete();
            await releaseRead.future;
          }
          if (request.command == 'webdav down') {
            writerStarted.complete();
            await releaseWrite.future;
          }
          return const CliResult(null);
        },
      );
      await queue.submit(['library', 'list']);
      await firstRead.future;
      final writer = await queue.submit(['webdav', 'down']);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final laterRead = await queue.submit(['library', 'list']);
      expect(laterRead.state, 'queued');
      releaseRead.complete();
      await writerStarted.future;
      expect(laterRead.state, 'queued');
      expect(writer.state, 'running');
      releaseWrite.complete();
      await waitDone(laterRead);
      await queue.shutdown();
    },
  );

  test(
    'expired queued writes never execute and their failure is durable',
    () async {
      final release = Completer<void>();
      final started = Completer<void>();
      var executed = false;
      final queue = ServiceQueue(
        directory: directory.path,
        policy: const ServiceQueuePolicy(
          commandQueueTimeout: Duration(milliseconds: 40),
        ),
        execute: (request, _, _) async {
          if (request.command == 'downloads run') {
            started.complete();
            await release.future;
          } else {
            executed = true;
          }
          return const CliResult(null);
        },
      );
      // Only the pending mutation is under test. A slow journal flush
      // during a concurrent build must not expire the blocking job first.
      await queue.submit(['downloads', 'run', '--queue-timeout', '30']);
      await started.future;
      final pending = await queue.submit(['scheduler', 'delete', 'task']);
      await waitDone(pending);
      expect(pending.state, 'failed');
      expect(pending.result!.code, 'queue_timeout');
      expect(pending.result!.exitCode, 124);
      expect(executed, isFalse);
      release.complete();
      await queue.shutdown();
      final journal =
          jsonDecode(
                await File(
                  '${directory.path}/service_requests.json',
                ).readAsString(),
              )
              as List;
      expect(
        journal.singleWhere((r) => r['id'] == pending.id)['result']['code'],
        'queue_timeout',
      );
    },
  );

  test(
    'queue deadlines survive shutdown and expire before restart execution',
    () async {
      final started = Completer<void>();
      final release = Completer<void>();
      final queue = ServiceQueue(
        directory: directory.path,
        policy: const ServiceQueuePolicy(
          commandQueueTimeout: Duration(milliseconds: 150),
        ),
        onCancel: (_) {
          if (!release.isCompleted) release.complete();
        },
        execute: (_, control, _) async {
          started.complete();
          await release.future;
          control.check();
          return const CliResult(null);
        },
      );
      // Only the pending mutation is under test. A slow journal flush
      // during a concurrent build must not expire the blocking job first.
      await queue.submit(['downloads', 'run', '--queue-timeout', '30']);
      await started.future;
      final pending = await queue.submit(['scheduler', 'delete', 'task']);
      await queue.shutdown();
      await Future<void>.delayed(const Duration(milliseconds: 180));
      var executed = false;
      final restored = ServiceQueue(
        directory: directory.path,
        execute: (_, _, _) async {
          executed = true;
          return const CliResult(null);
        },
      );
      await restored.load();
      restored.start();
      expect(restored.records[pending.id]!.result!.code, 'queue_timeout');
      expect(executed, isFalse);
      await restored.shutdown();
    },
  );

  test('explicit queue timeout overrides the query default', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final queue = ServiceQueue(
      directory: directory.path,
      policy: const ServiceQueuePolicy(
        queryQueueTimeout: Duration(milliseconds: 20),
      ),
      execute: (request, _, _) async {
        if (request.command == 'webdav down') {
          started.complete();
          await release.future;
        }
        return const CliResult(null);
      },
    );
    await queue.submit(['webdav', 'down']);
    await started.future;
    final query = await queue.submit([
      'library',
      'list',
      '--queue-timeout',
      '1',
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(query.state, 'queued');
    release.complete();
    await waitDone(query);
    expect(query.state, 'completed');
    await queue.shutdown();
  });

  test('execution timeout interrupts a stalled cancellable read', () async {
    final never = Completer<void>();
    final queue = ServiceQueue(
      directory: directory.path,
      policy: const ServiceQueuePolicy(
        executionTimeout: Duration(milliseconds: 30),
      ),
      execute: (request, control, _) async {
        if (request.command == 'search') await control.wait(never.future);
        return const CliResult(null);
      },
    );
    final query = await queue.submit(['search', 'source', 'query']);
    await waitDone(query);
    expect(query.result!.code, 'timeout');
    expect(query.result!.exitCode, 124);
    final next = await queue.submit(['library', 'list']);
    await waitDone(next);
    expect(next.state, 'completed');
    never.complete();
    await queue.shutdown();
  });

  test('timed out writes retain their slot until safe completion', () async {
    final release = Completer<void>();
    final started = Completer<void>();
    var firstSettled = false;
    var overlap = false;
    final queue = ServiceQueue(
      directory: directory.path,
      policy: const ServiceQueuePolicy(
        executionTimeout: Duration(milliseconds: 20),
      ),
      execute: (request, _, _) async {
        if (request.command == 'downloads run') {
          started.complete();
          await release.future;
          firstSettled = true;
        } else {
          overlap = !firstSettled;
        }
        return const CliResult(null);
      },
    );
    final first = await queue.submit(['downloads', 'run']);
    await started.future;
    final second = await queue.submit(['scheduler', 'delete', 'task']);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(first.state, 'running');
    expect(first.control.timedOut, isTrue);
    expect(second.state, 'queued');
    release.complete();
    await waitDone(second);
    expect(first.result!.code, 'timeout');
    expect(overlap, isFalse);
    await queue.shutdown();
  });

  test(
    'aged NAS writes regain a turn ahead of newer foreground writes',
    () async {
      final release = Completer<void>();
      final started = Completer<void>();
      final order = <String>[];
      final queue = ServiceQueue(
        directory: directory.path,
        policy: const ServiceQueuePolicy(
          writerAging: Duration(milliseconds: 80),
        ),
        execute: (request, _, _) async {
          order.add(request.command);
          if (request.command == 'downloads run') {
            started.complete();
            await release.future;
          }
          return const CliResult(null);
        },
      );
      await queue.submit(['downloads', 'run']);
      await started.future;
      final nas = await queue.submit(['nas', 'upload', 'nas']);
      await Future<void>.delayed(const Duration(milliseconds: 110));
      final fresh = await queue.submit(['scheduler', 'delete', 'task']);
      release.complete();
      await waitDone(fresh);
      await waitDone(nas);
      expect(order, ['downloads run', 'nas upload', 'scheduler delete']);
      await queue.shutdown();
    },
  );
  test('background saturation reserves admission slots for queries', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final queue = ServiceQueue(
      directory: directory.path,
      policy: const ServiceQueuePolicy(
        maxPending: 8,
        reservedInteractivePending: 2,
        maxBackgroundPending: 4,
      ),
      execute: (request, _, _) async {
        if (request.command == 'webdav down') {
          started.complete();
          await release.future;
        }
        return const CliResult(null);
      },
    );
    await queue.submit(['webdav', 'down']);
    await started.future;
    for (var i = 0; i < 4; i++) {
      await queue.submit(['nas', 'upload', 'nas']);
    }
    await expectLater(
      queue.submit(['nas', 'upload', 'nas']),
      throwsA(isA<CliException>().having((e) => e.code, 'code', 'queue_full')),
    );
    final query = await queue.submit(['search', 'source', 'q']);
    expect(query.state, 'queued');
    release.complete();
    await waitDone(query);
    expect(query.state, 'completed');
    await queue.shutdown();
  });
  test('stop reason survives a simultaneous transport failure', () async {
    final started = Completer<void>();
    final fail = Completer<void>();
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async {
        started.complete();
        await fail.future;
        throw StateError('transport closed');
      },
    );
    final request = await queue.submit(['downloads', 'run']);
    await started.future;
    await queue.cancel(request.id);
    fail.complete();
    await waitDone(request);
    expect(request.state, 'cancelled');
    expect(request.result!.code, 'cancelled');
    expect(request.result!.exitCode, 130);
    await queue.shutdown();
  });
  test('coalesced drain keys survive completion and restart', () async {
    final release = Completer<void>();
    var executions = 0;
    ServiceQueue create() => ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async {
        executions++;
        await release.future;
        return const CliResult(null);
      },
    );
    final queue = create();
    const args = ['downloads', 'run'];
    final requests = await Future.wait([
      for (final key in ['key-a', 'key-b', 'key-c', 'key-b'])
        queue.submit(args, idempotencyKey: key),
    ]);
    final first = requests.first;
    expect(requests.map((r) => r.id).toSet(), {first.id});
    expect(jsonEncode(first.publicJson()), isNot(contains('key-b')));
    final journal = await File(
      '${directory.path}/service_requests.json',
    ).readAsString();
    expect(journal, contains('key-b'));
    release.complete();
    await waitDone(first);
    expect((await queue.submit(args, idempotencyKey: 'key-b')).id, first.id);
    await queue.shutdown();

    final restored = create();
    await restored.load();
    restored.start();
    for (final key in ['key-a', 'key-b', 'key-c']) {
      final same = await restored.submit(args, idempotencyKey: key);
      expect(same.id, first.id);
      expect(same.state, 'completed');
    }
    await expectLater(
      restored.submit(['downloads', 'list'], idempotencyKey: 'key-b'),
      throwsA(
        isA<CliException>().having(
          (e) => e.code,
          'code',
          'idempotency_conflict',
        ),
      ),
    );
    await restored.shutdown();
    expect(executions, 1);
  });

  test('a failed alias journal write is never acknowledged', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async {
        started.complete();
        await release.future;
        return const CliResult(null);
      },
    );
    const args = ['downloads', 'run'];
    final first = await queue.submit(args);
    await started.future;
    final blocked = await Directory(
      '${directory.path}/service_requests.json.tmp',
    ).create();
    await expectLater(
      queue.submit(args, idempotencyKey: 'retry'),
      throwsA(isA<FileSystemException>()),
    );
    expect(jsonEncode(first.privateJson()), isNot(contains('retry')));
    await blocked.delete();
    expect((await queue.submit(args, idempotencyKey: 'retry')).id, first.id);
    expect(jsonEncode(first.privateJson()), contains('retry'));
    release.complete();
    await waitDone(first);
    await queue.shutdown();
  });

  test('all scan options select the same worker slots and budgets', () {
    for (final args in [
      ['search', 's', 'q'],
      ['categories', 'get', 's', 'c'],
      ['tags', 'search', 's', 'n', 't'],
    ]) {
      for (final (extra, heavy) in [
        (<String>[], false),
        (['--start', 'current'], false),
        (['--start', 'auto'], true),
        (['--start', 'input'], true),
        (['--scan-pages', '3'], true),
        (['--scan-budget', '10'], true),
        (['--offset', '3'], true),
        (['--limit', '1'], true),
      ]) {
        final request = ServiceQueue.validate([
          ...args,
          '--filter',
          '["x"]',
          ...extra,
        ]);
        expect(ServiceRequest('test', request).isHeavy, heavy);
        expect(
          defaultExecutionTimeout(request.command, options: request.options),
          Duration(minutes: heavy ? 6 : 1),
        );
      }
    }
  });

  test('duplicate download drains reuse the same accepted request', () async {
    final release = Completer<void>();
    var executions = 0;
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async {
        executions++;
        await release.future;
        return const CliResult(null);
      },
    );
    final requests = await Future.wait(
      List.generate(20, (_) => queue.submit(['downloads', 'run'])),
    );
    expect(requests.map((r) => r.id).toSet(), hasLength(1));
    expect(requests.first.executionTimeout, isNull);
    expect(requests.first.summary()['timeoutMs'], isNull);
    release.complete();
    await waitDone(requests.first);
    expect(executions, 1);
    final next = await queue.submit(['downloads', 'run']);
    expect(next.id, isNot(requests.first.id));
    await waitDone(next);
    await queue.shutdown();
  });

  test(
    'enqueue-only submissions leave query slots available during a transfer',
    () async {
      final transferRelease = Completer<void>();
      final enqueueRelease = Completer<void>();
      var activeEnqueues = 0;
      var maxEnqueues = 0;
      final live = ServiceQueue(
        directory: directory.path,
        execute: (request, _, _) async {
          if (request.command == 'downloads run') await transferRelease.future;
          if (request.command == 'downloads add') {
            activeEnqueues++;
            if (activeEnqueues > maxEnqueues) maxEnqueues = activeEnqueues;
            await enqueueRelease.future;
            activeEnqueues--;
          }
          return const CliResult(null);
        },
      );
      final transfer = await live.submit(['downloads', 'run']);
      for (var i = 0; i < 5; i++) {
        await live.submit([
          'downloads',
          'add',
          'fixture',
          '$i',
          '--enqueue-only',
        ]);
      }
      final query = await live.submit(['search', 'fixture', 'q']);
      await waitDone(query);
      expect(query.state, 'completed');
      expect(transfer.state, 'running');
      expect(maxEnqueues, 1);
      enqueueRelease.complete();
      transferRelease.complete();
      await live.shutdown();
    },
  );

  test(
    'identical source queries share one execution and recent result',
    () async {
      var runs = 0;
      final release = Completer<void>();
      final queue = ServiceQueue(
        directory: directory.path,
        execute: (request, _, _) async {
          runs++;
          await release.future;
          return const CliResult({'items': []});
        },
      );
      final first = await queue.submit(['search', 'source', 'query']);
      final same = await queue.submit([
        'search',
        'source',
        'query',
        '--timeout',
        '30',
      ]);
      final other = await queue.submit(['search', 'source', 'other']);
      expect(same.id, first.id);
      expect(other.id, isNot(first.id));
      release.complete();
      await waitDone(first);
      await waitDone(other);
      final again = await queue.submit(['search', 'source', 'query']);
      expect(again.id, isNot(first.id), reason: '默认不复用已完成的结果');
      await waitDone(again);
      expect(runs, 3);
      final journal = await File(
        '${directory.path}/service_requests.json',
      ).readAsString();
      expect(journal, isNot(contains('"items"')), reason: '查询结果只保存在内存中');
      await queue.shutdown();
    },
  );

  test('completed results are reused only when the cache is enabled', () async {
    var runs = 0;
    final queue = ServiceQueue(
      directory: directory.path,
      policy: const ServiceQueuePolicy(resultCacheTtl: Duration(seconds: 60)),
      execute: (_, _, _) async {
        runs++;
        return const CliResult({'items': []});
      },
    );
    final first = await queue.submit(['search', 'source', 'query']);
    await waitDone(first);
    final again = await queue.submit(['search', 'source', 'query']);
    expect(again.id, first.id);
    expect(runs, 1);
    expect(
      ServiceQueuePolicy.fromEnvironment({
        'VENERA_RESULT_CACHE_SECONDS': '30',
      }).resultCacheTtl,
      const Duration(seconds: 30),
    );
    expect(
      ServiceQueuePolicy.fromEnvironment({}).resultCacheTtl,
      Duration.zero,
    );
    await queue.shutdown();
  });

  test(
    'idempotency keys return the accepted request or reject reuse',
    () async {
      final queue = ServiceQueue(
        directory: directory.path,
        execute: (_, _, _) async => const CliResult(null),
      );
      final first = await queue.submit([
        'downloads',
        'add',
        'source',
        'comic',
        '--enqueue-only',
      ], idempotencyKey: 'add-1');
      final retry = await queue.submit([
        'downloads',
        'add',
        'source',
        'comic',
        '--enqueue-only',
      ], idempotencyKey: 'add-1');
      expect(retry.id, first.id);
      await expectLater(
        queue.submit(['downloads', 'run'], idempotencyKey: 'add-1'),
        throwsA(
          isA<CliException>().having(
            (e) => e.code,
            'code',
            'idempotency_conflict',
          ),
        ),
      );
      await waitDone(first);
      await queue.shutdown();
      final restored = ServiceQueue(
        directory: directory.path,
        execute: (_, _, _) async => const CliResult(null),
      );
      await restored.load();
      restored.start();
      final replay = await restored.submit([
        'downloads',
        'add',
        'source',
        'comic',
        '--enqueue-only',
      ], idempotencyKey: 'add-1');
      expect(replay.id, first.id, reason: '重启后仍识别同一个幂等键');
      await restored.shutdown();
    },
  );

  test('expired query results keep their exit code across restarts', () async {
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async => const CliResult({'total': 0}),
    );
    queue.start();
    final request = await queue.submit(['library', 'list']);
    await waitDone(request);
    await queue.shutdown();
    for (var restart = 0; restart < 3; restart++) {
      final restored = ServiceQueue(
        directory: directory.path,
        execute: (_, _, _) async => const CliResult(null),
      );
      await restored.load();
      final item = restored.records[request.id]!.publicJson();
      expect(item['state'], 'completed', reason: 'restart $restart');
      expect(item['resultExpired'], isTrue, reason: 'restart $restart');
      expect(item['exitCode'], 0, reason: 'restart $restart');
      // A later journal write must keep the exit code for the next restart.
      restored.start();
      await waitDone(await restored.submit(['jobs', 'list']));
      await restored.shutdown();
    }
  });

  test('long scans leave query slots for ordinary searches', () async {
    final release = Completer<void>();
    final started = <String>[];
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (request, _, _) async {
        started.add(request.arguments.join(' '));
        if (request.command == 'multi-search') await release.future;
        return const CliResult(null);
      },
    );
    final scans = [
      for (var i = 0; i < 3; i++) await queue.submit(['multi-search', 'tag$i']),
    ];
    final search = await queue.submit(['search', 'source', 'query']);
    await waitDone(search);
    expect(started.where((e) => e.startsWith('tag')).length, 2);
    expect(scans.last.state, 'queued');
    release.complete();
    for (final r in scans) {
      await waitDone(r);
    }
    await queue.shutdown();
  });

  test('internal records do not evict recent API results', () async {
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async => const CliResult(null),
      policy: const ServiceQueuePolicy(terminalRecordLimit: 3),
    );
    final api = await queue.submit(['library', 'list']);
    await waitDone(api);
    for (var i = 0; i < 6; i++) {
      final r = await queue.submit([
        'scheduler',
        'rundue',
        '--max-tasks',
        '1',
      ], origin: 'scheduler');
      await waitDone(r);
    }
    expect(queue.records.containsKey(api.id), isTrue);
    expect(
      queue.records.values.where((r) => r.origin == 'scheduler').length,
      lessThanOrEqualTo(4),
    );
    await queue.shutdown();
  });

  test('a new query does not join one that is being cancelled', () async {
    final release = Completer<void>();
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async {
        await release.future;
        return const CliResult(null);
      },
    );
    final retries = <ServiceRequest>[];
    for (final args in [
      ['search', 's', 'q'],
      ['downloads', 'run'],
    ]) {
      final first = await queue.submit(args);
      expect(first.state, 'running');
      await queue.cancel(first.id);
      // Still running until its cleanup settles.
      final retry = await queue.submit(args);
      expect(retry.id, isNot(first.id), reason: args.join(' '));
      retries.add(retry);
    }
    release.complete();
    for (final retry in retries) {
      await waitDone(retry);
      expect(retry.state, 'completed');
    }
    await queue.shutdown();
  });

  test('a journal that is not UTF-8 does not stop the worker loading', () async {
    final file = File('${directory.path}/service_requests.json');
    // Cut in the middle of a multi-byte character.
    await file.writeAsBytes([...utf8.encode('[{"args":["search","'), 0xe5]);
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async => const CliResult(null),
    );
    await queue.load();
    expect(queue.records, isEmpty);
    expect(
      directory.listSync().where((e) => e.path.contains('.json.corrupt-')),
      hasLength(1),
    );
    await queue.shutdown();
  });

  test('a request running during a crash reports why it stopped', () async {
    final release = Completer<void>();
    final queue = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async {
        await release.future;
        return const CliResult(null);
      },
    );
    final running = await queue.submit(['search', 's', 'q']);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final restored = ServiceQueue(
      directory: directory.path,
      execute: (_, _, _) async => fail('Interrupted work must not rerun'),
    );
    await restored.load();
    final json = restored.records[running.id]!.publicJson();
    expect(json['state'], 'interrupted');
    expect((json['result'] as Map?)?['code'], 'interrupted');
    expect(json['exitCode'], 1);
    await restored.shutdown();
    release.complete();
    await queue.shutdown();
  });
}
