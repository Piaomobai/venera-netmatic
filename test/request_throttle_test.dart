import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/foundation/res.dart';
import 'package:venera_netmatic/utils/request_throttle.dart';

void main() {
  final throttle = SourceRequestThrottle.instance;

  setUp(() {
    final interval = throttle.interval;
    final cooldown = throttle.rateLimitCooldown;
    throttle.interval = Duration.zero;
    throttle.rateLimitCooldown = const Duration(milliseconds: 50);
    addTearDown(() {
      throttle.interval = interval;
      throttle.rateLimitCooldown = cooldown;
      throttle.resetForTesting();
    });
  });

  test(
    'non-cancellable timeout reserves only that source until settled',
    () async {
      final lateResponse = Completer<Res<int>>();
      var calls = 0;
      Future<Res<int>> request() {
        calls++;
        return lateResponse.future;
      }

      final slow = throttle.run(
        'slow',
        request,
        maxRetries: 1,
        requestTimeout: const Duration(milliseconds: 10),
      );
      final queued = throttle.run('slow', request);
      expect((await throttle.run('fast', () async => const Res(2))).data, 2);
      expect((await slow).errorMessage, contains('timed out'));
      expect((await queued).errorMessage, contains('busy'));
      expect(calls, 1);
      expect(throttle.snapshot()['slow']!['waitingForTimedOutRequest'], true);
      lateResponse.completeError(StateError('discard this error'));
      await Future<void>.delayed(Duration.zero);
      expect(throttle.snapshot()['slow']!['waitingForTimedOutRequest'], false);
      expect((await throttle.run('slow', () async => const Res(3))).data, 3);
      expect(throttle.snapshot()['slow']!['pending'], 0);
    },
  );

  test('a timed-out request that never settles frees its source', () async {
    final maxDrain = throttle.maxDrain;
    throttle.maxDrain = const Duration(milliseconds: 50);
    addTearDown(() => throttle.maxDrain = maxDrain);
    final never = Completer<Res<int>>();
    final slow = throttle.run(
      'stuck',
      () => never.future,
      maxRetries: 0,
      requestTimeout: const Duration(milliseconds: 10),
    );
    expect((await slow).errorMessage, contains('timed out'));
    expect(
      (await throttle.run('stuck', () async => const Res(1))).errorMessage,
      contains('busy'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(throttle.snapshot()['stuck']!['waitingForTimedOutRequest'], false);
    expect((await throttle.run('stuck', () async => const Res(4))).data, 4);
  });

  test(
    'cancelled work cannot start before or after waiting in the queue',
    () async {
      var cancelled = false;
      final release = Completer<Res<int>>();
      final first = throttle.run('s', () => release.future);
      var calls = 0;
      Future<Res<int>> next() => throttle.run(
        's',
        () async => Res(++calls),
        isCancelled: () => cancelled,
      );
      final second = next();
      cancelled = true;
      expect((await next()).errorMessage, 'Cancelled');
      release.complete(const Res(1));
      await first;
      expect((await second).errorMessage, 'Cancelled');
      expect(calls, 0);
      expect(throttle.snapshot()['s']!['requests'], 1);
      expect(throttle.snapshot()['s']!['pending'], 0);
    },
  );

  test('cancellation during cooldown skips the callback', () async {
    await throttle.run(
      's',
      () async => const Res<int>.error('429'),
      maxRetries: 0,
    );
    var cancelled = false;
    var started = false;
    final request = throttle.run('s', () async {
      started = true;
      return const Res(2);
    }, isCancelled: () => cancelled);
    await Future<void>.delayed(Duration.zero);
    cancelled = true;
    expect((await request).errorMessage, 'Cancelled');
    expect(started, false);
    expect(throttle.snapshot()['s']!['pending'], 0);
  });
}
