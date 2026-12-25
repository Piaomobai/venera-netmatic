import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera_netmatic/components/startup_screen.dart';
import 'package:venera_netmatic/foundation/log.dart';
import 'package:venera_netmatic/utils/startup_trace.dart';

void main() {
  setUp(() {
    Log.clear();
    StartupTrace.begin();
  });

  testWidgets('a quick start shows nothing', (tester) async {
    final screens = <Widget>[];
    final ready = await initWithStartupScreen(() async {}, show: screens.add);
    expect(ready, isTrue);
    expect(screens, isEmpty);
  });

  testWidgets('a failed start shows the error', (tester) async {
    final screens = <Widget>[];
    final ready = await initWithStartupScreen(
      () async => throw StateError('broken database'),
      show: screens.add,
    );
    expect(ready, isFalse);
    expect(screens, hasLength(1));
    await tester.pumpWidget(screens.single);
    expect(find.textContaining('broken database'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a stuck start names the step, then may still finish', (
    tester,
  ) async {
    final screens = <Widget>[];
    final stuck = Completer<void>();
    bool? ready;
    unawaited(
      initWithStartupScreen(
        () => StartupTrace.track('local library', stuck.future),
        show: screens.add,
      ).then((value) => ready = value),
    );
    await tester.pump(const Duration(seconds: 16));
    expect(screens, hasLength(1));
    expect(startupReport(), contains('waiting for: local library'));
    stuck.complete();
    await tester.pump();
    expect(ready, isTrue);
  });

  test('steps are appended to the log file', () async {
    final folder = await Directory.systemTemp.createTemp('startup');
    addTearDown(() => folder.delete(recursive: true));
    final file = File('${folder.path}/venera-startup.log')
      ..writeAsStringSync('native: launched\n');
    StartupTrace.begin(file: file);
    await StartupTrace.track('settings', Future.value());
    await expectLater(
      StartupTrace.track('history', Future<void>.error('no access')),
      throwsA('no access'),
    );
    final text = file.readAsStringSync();
    expect(text, startsWith('native: launched\n'));
    expect(text, contains('settings: done'));
    expect(text, contains('history: failed: no access'));
    expect(StartupTrace.pending, isEmpty);
  });
}
